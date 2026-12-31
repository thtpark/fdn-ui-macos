import Foundation

/// Only the human operations window can supply a local checkout. No shell,
/// arbitrary flags, AI command expansion or write operations on this path.
public enum OperationsRead: Sendable, Equatable {
  case fleet, capabilities
  case policy(URL)
  case assessment(URL, String)
  case sources(String)
  case products(String)
  case releases(String, String)
  case build(String)

  public func arguments() throws -> [String] {
    func identifier(_ id: String) throws -> String {
      guard !id.isEmpty, !id.hasPrefix("-"), !id.contains("\0"), id.utf8.count <= 256 else {
        throw CLIFailure.invalid("Select an identifier from the current catalog.")
      }
      return id
    }
    func folder(_ url: URL) throws -> String {
      guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0"),
        url.host == nil || url.host == "" || url.host == "localhost"
      else { throw CLIFailure.invalid("Select a local checkout.") }
      return url.path
    }
    func page(_ cursor: String) throws -> [String] {
      guard !cursor.hasPrefix("-"), !cursor.contains("\0"), cursor.utf8.count <= 8192 else {
        throw CLIFailure.protocolError("Invalid catalog cursor.")
      }
      return ["--limit", "50"] + (cursor.isEmpty ? [] : ["--cursor", cursor])
    }
    switch self {
    case .fleet: return ["upgrade", "fleet", "--details"]
    case .capabilities: return ["protocol"]
    case .policy(let url): return try ["release", "policy", "--root", folder(url)]
    case .assessment(let url, let id):
      return try ["release", "check", "--root", folder(url), "--product", identifier(id)]
    case .sources(let cursor): return try ["repository", "list"] + page(cursor)
    case .products(let cursor): return try ["software", "list"] + page(cursor)
    case .releases(let id, let cursor):
      return try ["release", "list", "--product", identifier(id)] + page(cursor)
    case .build(let id): return try ["build", "show", identifier(id)]
    }
  }

  public func validate(_ data: JSONValue) throws {
    let invalid = CLIFailure.protocolError("The CLI returned an incomplete or unrelated report.")
    switch self {
    case .fleet:
      guard let rows = data.array else { throw invalid }
      var seen = Set<String>()
      for row in rows {
        guard let id = row["context_key"]?.string, !id.isEmpty, seen.insert(id).inserted,
          row["state"]?.string?.isEmpty == false
        else { throw invalid }
      }
    case .capabilities:
      guard data["release"]?.string != nil, data["profile"]?.string != nil else { throw invalid }
    case .policy:
      guard let products = data["products"]?.array, !products.isEmpty,
        products.allSatisfy({ $0.id?.isEmpty == false })
      else { throw invalid }
    case .assessment(_, let id):
      guard data["product"]?.string == id, data["version"]?.string?.isEmpty == false,
        data["automated_checks"]?.string == "passed", data["review_required"]?.boolean != nil
      else { throw invalid }
      if let evidence = data["client_compatibility"] {
        guard evidence["product"] == data["product"], evidence["version"] == data["version"],
          let changes = evidence["changes"]?.array, !changes.isEmpty,
          changes.allSatisfy({ $0["clients"]?.array?.isEmpty == false })
        else { throw invalid }
      }
    case .build(let id):
      guard data.id == id else { throw invalid }
    case .sources, .products, .releases:
      guard let rows = data["items"]?.array, rows.allSatisfy({ $0.id?.isEmpty == false }),
        data["next_cursor"] == nil || data["next_cursor"]?.string != nil
      else { throw invalid }
      if case .releases(let product, _) = self,
        !rows.allSatisfy({ $0["manifest"]?["product_id"]?.string == product })
      {
        throw invalid
      }
    }
  }
}

/// The page is a snapshot of visible work. Local worker availability, credentials,
/// budget and workspace readiness are deliberately not inferred from a TODO.
public struct WorkloadItem: Sendable, Identifiable {
  public let task: JSONValue
  public let id: String
  public let worker: String
  public let owner: String
  public let responders: [String]
  public let status: String
  public let running, blocked, ready, overdue, needsRetryReview: Bool
  public let reason: String
  public var review: Bool { status == "completed" }

  public init?(_ task: JSONValue, project: JSONValue?, now: Int64) {
    guard let id = task.id, let status = task["status"]?.string,
      (task["archived_at"]?.integer ?? 0) == 0
    else { return nil }
    self.task = task
    self.id = id
    self.status = status
    let run = task["active_run"]
    running = run?["id"]?.string != nil
    worker = run?["agent_id"]?.string ?? task["assignee_id"]?.string ?? ""
    let policy = task["coordination"]
    owner = policy?["owner_id"]?.string ?? task["assignee_id"]?.string ?? ""
    let waiting = task["waiting"]
    let dependencies = task["pending_dependencies"]?.array ?? []
    let open = !["done", "cancelled", "wont-do"].contains(status)
    let retry = task["retry_approval"]
    let attempts = task["attempts"]?.integer ?? -1
    let validRetry =
      attempts >= 0 && attempts < Int64.max
      && retry?["attempt"]?.integer == attempts + 1
      && (retry?["spec_generation"]?.integer ?? 0) > 0
      && retry?["spec_generation"] == task["spec_generation"]
      && retry?["project_epoch"]?.integer != nil && retry?["project_epoch"] == project?["epoch"]
      && retry?["run_id"]?.string?.isEmpty == false && retry?["run_id"] == task["last_run_id"]
    needsRetryReview = open && !running && task["unsafe_retry"]?.boolean == true && !validRetry
    blocked =
      open && !running
      && (status == "paused" || (waiting ?? .null) != .null
        || !dependencies.isEmpty || needsRetryReview || TaskRecovery.exhausted(task))
    let start = task["coordination_since"]?.integer ?? 0
    let minutes = policy?["escalate_after_minutes"]?.integer ?? 0
    overdue =
      open && !running && status != "in-progress" && project?["archived"]?.boolean == false
      && policy?["escalate_to"]?.string?.isEmpty == false && start > 0 && start <= now
      && minutes > 0
      && (now - start) / 60 >= minutes
    var targets = waiting?["requested_ids"]?.array?.compactMap(\.string) ?? []
    if status == "completed" && targets.isEmpty {
      targets = task["policy"]?["required_actors"]?.array?.compactMap(\.string) ?? []
    }
    if (task["escalated_at"]?.integer ?? 0) > 0, let target = policy?["escalate_to"]?.string,
      !targets.contains(target)
    {
      targets.append(target)
    }
    responders = targets
    if TaskRecovery.exhausted(task) && open && !running {
      reason = "Retry budget exhausted"
    } else if let text = waiting?["reason"]?.string, !text.isEmpty {
      reason = text
    } else if !dependencies.isEmpty {
      reason = "Waiting on \(dependencies.count) prerequisite(s)"
    } else if needsRetryReview {
      reason = "Retry requires review"
    } else if status == "paused" {
      reason = "Paused"
    } else if status == "completed" {
      reason = "Awaiting verification"
    } else if (task["next_attempt_at"]?.integer ?? 0) > now {
      reason = "Retry scheduled"
    } else {
      reason = ""
    }
    let approval = task["readiness"]
    ready =
      status == "todo" && !running && !blocked && !worker.isEmpty
      && task["repetitive"]?.boolean != true && (task["next_attempt_at"]?.integer ?? 0) <= now
      && project?.id == task["project_id"]?.string && project?["archived"]?.boolean == false
      && (approval?["spec_generation"]?.integer ?? 0) > 0
      && approval?["spec_generation"] == task["spec_generation"]
      && approval?["project_epoch"]?.integer != nil
      && approval?["project_epoch"] == project?["epoch"]
  }
}

public struct WorkloadCounts: Sendable {
  public var running = 0, ready = 0, blocked = 0, reviews = 0, overdue = 0
  public init() {}
  public static func byWorker(_ items: [WorkloadItem]) -> [String: Self] {
    var result = [String: Self]()
    for item in items {
      if item.running { result[item.worker, default: Self()].running += 1 }
      if item.ready { result[item.worker, default: Self()].ready += 1 }
      if item.blocked { result[item.worker, default: Self()].blocked += 1 }
      if item.review { result[item.worker, default: Self()].reviews += 1 }
      if item.overdue { result[item.worker, default: Self()].overdue += 1 }
    }
    return result
  }
}

public enum TaskBatchAction: String, Sendable, CaseIterable {
  case priority = "Priority"
  case assign = "Reassign"
  case archive = "Archive"
  case accept = "Accept results"
  public static let limit = 25
  public func mutations(
    for tasks: [JSONValue], priority: Int, assignee: String, reason: String,
    canVerify: (JSONValue) -> Bool
  ) throws -> [Mutation] {
    guard (1...Self.limit).contains(tasks.count), Set(tasks.compactMap(\.id)).count == tasks.count,
      !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.utf8.count <= 8192
    else {
      throw CLIFailure.invalid("Review up to \(Self.limit) distinct tasks and provide a reason.")
    }
    return try tasks.map { task in
      let invalid = CLIFailure.invalid(
        "Review \(task["title"]?.string ?? "this task") individually before \(rawValue.lowercased())."
      )
      guard let id = task.id, EntityReference(id: id)?.kind == .task,
        let revision = task["revision"]?.integer,
        revision > 0, (task["archived_at"]?.integer ?? 0) == 0,
        (task["active_run"] ?? .null) == .null,
        let status = task["status"]?.string, task["management_key"]?.string == nil
      else { throw invalid }
      var body: [String: JSONValue] = ["reason": .string(reason)]
      let editable = ["draft", "backlogged", "todo", "paused"].contains(status)
      switch self {
      case .priority:
        guard editable, (1...4).contains(priority) else { throw invalid }
        body["kind"] = .string("edit")
        body["priority"] = .integer(Int64(priority))
      case .assign:
        guard editable, EntityReference(id: assignee)?.kind == .agent,
          task["unsafe_retry"]?.boolean != true, task["waiting"]?["kind"]?.string != "retry",
          (task["retry_approval"] ?? .null) == .null,
          (task["attempts"]?.integer ?? 0) == 0, (task["failures"]?.integer ?? 0) == 0,
          (task["next_attempt_at"]?.integer ?? 0) == 0,
          (task["recovery_attempts"]?.integer ?? 0) == 0,
          (task["recovery_run_id"]?.string ?? "").isEmpty,
          (task["last_run_id"]?.string ?? "").isEmpty,
          task["assignee_id"]?.string != assignee,
          task["provider"]?.string?.isEmpty != false, task["model"]?.string?.isEmpty != false,
          task["workspace_ref"]?.string?.isEmpty != false
        else { throw invalid }
        body["kind"] = .string("assign")
        body["agent_id"] = .string(assignee)
        body["provider"] = .string("")
        body["model"] = .string("")
      case .archive:
        guard ["done", "wont-do", "cancelled"].contains(status) else { throw invalid }
        body["kind"] = .string("archive")
      case .accept:
        guard status == "completed", task["waiting"]?["kind"]?.string != "direction",
          canVerify(task), (task["spec_generation"]?.integer ?? 0) > 0,
          (task["result_generation"]?.integer ?? 0) > 0,
          task["result"]?["spec_generation"] == task["spec_generation"],
          task["result"]?["summary"]?.string?.isEmpty == false
        else { throw invalid }
        body["kind"] = .string("verify")
        body["spec_generation"] = task["spec_generation"]
        body["result_generation"] = task["result_generation"]
        body["decision"] = .string("accept")
      }
      let mutation = Mutation(.taskChange, target: id, body: .object(body), revision: revision)
      try mutation.validate()
      return mutation
    }
  }
}
