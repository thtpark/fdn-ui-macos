import Foundation

public enum CompletionMode: String, CaseIterable, Codable, Sendable {
  case collaborative
  case finishIt = "finish-it"
  case reviewOnly = "review-only"

  public var title: String {
    switch self {
    case .collaborative: "Collaborative"
    case .finishIt: "Finish it"
    case .reviewOnly: "Review only"
    }
  }

  public var explanation: String {
    switch self {
    case .collaborative: "Use normal assignments and handoffs."
    case .finishIt: "The owner stays responsible through acceptance. Delegates coordinate help."
    case .reviewOnly: "Assess the work without using tools or changing the deliverable."
    }
  }
}

/// Read the durable task snapshot. Never infer acceptance from an assignee's report.
public struct TaskOwnership: Sendable {
  public let task: JSONValue

  public init(_ task: JSONValue) {
    self.task = task
  }

  public var mode: CompletionMode? {
    CompletionMode(rawValue: task["completion_mode"]?.string ?? "collaborative")
  }

  public var owner: String? { task["coordination"]?["owner_id"]?.string }
  public var requests: [JSONValue] { task["support_requests"]?.array ?? [] }
  public var pending: [JSONValue] { requests.filter { $0["status"]?.string != "done" } }
  public var isSupport: Bool { task["support_for"]?["task_id"]?.string != nil }

  public var open: Bool {
    ["draft", "backlogged", "todo", "paused", "in-progress"].contains(task["status"]?.string ?? "")
      && task["repetitive"]?.boolean != true && task["management_key"]?.string == nil
      && task["project_id"]?.string != "project_adhoc" && (task["archived_at"]?.integer ?? 0) == 0
  }

  public var idle: Bool { open && (task["active_run"] == nil || task["active_run"] == .null) }

  public var canRequestSupport: Bool {
    idle && mode == .finishIt && owner != nil && task["assignee_id"]?.string == owner
      && (task["waiting"] == nil || task["waiting"] == .null)
      && task["unsafe_retry"]?.boolean != true
  }

  public func helpers(in roster: [JSONValue], project: JSONValue) -> [JSONValue] {
    guard let link = task["support_for"], let capability = link["capability"]?.string,
      let owner = link["owner_id"]?.string, project.id == task["project_id"]?.string
    else { return [] }
    let route = project["support_routes"]?.array?.first {
      $0["capability"]?.string?.caseInsensitiveCompare(capability) == .orderedSame
    }
    return roster.filter { agent in
      guard let id = agent.id, id != owner, agent["active"]?.boolean == true,
        agent["banned"]?.boolean != true
      else { return false }
      return route == nil || route?["agent_ids"]?.array?.contains(.string(id)) == true
    }
  }

  public var canChangeMode: Bool {
    idle && mode != nil && !isSupport && pending.isEmpty
      && (task["waiting"] == nil || task["waiting"] == .null)
      && task["unsafe_retry"]?.boolean != true && task["recovery_run_id"]?.string == nil
      && (task["failures"]?.integer ?? 0) == 0
  }

  public var recommendation: String? {
    guard open, !isSupport, mode == .collaborative else { return nil }
    let handoffs = task["handoff_count"]?.integer ?? 0
    let revisions = task["rework_count"]?.integer ?? 0
    guard handoffs >= 2 || revisions >= 2 else { return nil }
    return
      "\(handoffs) handoffs and \(revisions) rework requests. Consider one owner through acceptance."
  }

  public func changeMode(_ mode: CompletionMode, owner: String) throws -> Mutation {
    guard canChangeMode, mode != self.mode else {
      throw CLIFailure.invalid("Select an open task without an active run.")
    }
    var fields: [String: JSONValue] = ["completion_mode": .string(mode.rawValue)]
    if mode == .finishIt {
      guard EntityReference(id: owner)?.kind == .agent else {
        throw CLIFailure.invalid("Choose an accountable owner.")
      }
      fields["agent_id"] = .string(owner)
    }
    return try change("completion-mode", fields, "Set completion mode to \(mode.title).")
  }

  public func request(capability: String, outcome: String, acceptance: String) throws -> Mutation {
    guard canRequestSupport else {
      throw CLIFailure.invalid("Choose an idle task with an accountable owner.")
    }
    let support: JSONValue = .object([
      "capability": try Self.capability(capability),
      "outcome": try Self.required(outcome, name: "Outcome", limit: 512),
      "acceptance_criteria": try Self.required(
        acceptance, name: "Acceptance criteria", limit: 8192),
    ])
    return try change(
      "request-support", ["support_request": support], "Request help through project delegates.")
  }

  public func dismiss(_ id: String, reason: String) throws -> Mutation {
    guard canRequestSupport,
      let request = pending.first(where: { $0["task_id"]?.string == id }),
      !["completed", "in-progress"].contains(request["status"]?.string ?? ""),
      request["escalation"]?.string?.isEmpty == false
        || ["cancelled", "wont-do"].contains(request["status"]?.string ?? "")
    else { throw CLIFailure.invalid("Select an escalated or cancelled request.") }
    return try change("dismiss-support", ["support_task_id": .string(id)], reason)
  }

  public func inheritPriority() throws -> Mutation {
    guard task["support_for"]?["priority_override"]?.boolean == true else {
      throw CLIFailure.invalid("Choose a support task with its own priority.")
    }
    return try change("inherit-priority", [:], "Resume following the parent task’s priority.")
  }

  static func validateChange(_ kind: String, mutation: Mutation) throws {
    let fields = mutation.body
    var keys: Set<String> = ["reason", "kind"]
    switch kind {
    case "completion-mode":
      guard let mode = CompletionMode(rawValue: fields["completion_mode"]?.string ?? "") else {
        throw CLIFailure.invalid("Select a completion mode.")
      }
      keys.insert("completion_mode")
      if mode == .finishIt, let agent = fields["agent_id"]?.string,
        EntityReference(id: agent)?.kind == .agent
      {
        keys.insert("agent_id")
      }
    case "request-support":
      keys.insert("support_request")
      guard let support = fields["support_request"], support.object?.count == 3 else {
        throw CLIFailure.invalid(
          "Provide the requested capability, outcome and acceptance criteria.")
      }
      _ = try capability(support["capability"]?.string ?? "")
      _ = try required(support["outcome"]?.string ?? "", name: "Outcome", limit: 512)
      _ = try required(
        support["acceptance_criteria"]?.string ?? "", name: "Acceptance criteria", limit: 8192)
    case "dismiss-support":
      guard EntityReference(id: fields["support_task_id"]?.string ?? "")?.kind == .task else {
        throw CLIFailure.invalid("Choose a valid support task.")
      }
      keys.insert("support_task_id")
    case "inherit-priority": break
    default: return
    }
    guard fields.object?.count == keys.count, fields.object?.keys.allSatisfy(keys.contains) == true,
      EntityReference(id: mutation.target)?.kind == .task, (mutation.revision ?? 0) > 0
    else { throw CLIFailure.invalid("Review the task revision and change one decision at a time.") }
  }

  private func change(_ kind: String, _ fields: [String: JSONValue], _ reason: String) throws
    -> Mutation
  {
    guard let id = task.id, let revision = task["revision"]?.integer else {
      throw CLIFailure.invalid("Refresh the task before making changes.")
    }
    var body = fields
    body["kind"] = .string(kind)
    body["reason"] = try Self.required(reason, name: "Reason", limit: 8192)
    let mutation = Mutation(.taskChange, target: id, body: .object(body), revision: revision)
    try mutation.validate()
    return mutation
  }

  fileprivate static func capability(_ value: String) throws -> JSONValue {
    guard value.rangeOfCharacter(from: CharacterSet(charactersIn: "\t\r\n")) == nil else {
      throw CLIFailure.invalid("Provide a capability on one line.")
    }
    return try required(value, name: "Capability", limit: 128)
  }

  fileprivate static func required(_ value: String, name: String, limit: Int) throws -> JSONValue {
    let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, cleaned.utf8.count <= limit, !cleaned.contains("\0") else {
      throw CLIFailure.invalid("\(name) is required and can use up to \(limit) UTF-8 bytes.")
    }
    return .string(cleaned)
  }
}

/// Replace one route in the reviewed project revision. Preserve untouched routes byte-for-field,
/// including unknown fields introduced by newer clients.
public enum SupportRoutes {
  public static func change(
    project: JSONValue, replacing index: Int?, capability: String, agents: [String],
    automatic: Bool, remove: Bool = false
  ) throws -> Mutation {
    guard let id = project.id, let revision = project["revision"]?.integer,
      project["archived"]?.boolean == false, id != "project_adhoc"
    else { throw CLIFailure.invalid("Refresh the active project.") }
    var routes = project["support_routes"]?.array ?? []
    if let index {
      guard routes.indices.contains(index),
        let keys = routes[index].object?.keys,
        Set(keys).isSubset(of: ["capability", "agent_ids", "automatic"])
      else { throw CLIFailure.invalid("Refresh the project or update the app to edit this route.") }
      routes.remove(at: index)
    }
    if !remove {
      let label = try TaskOwnership.capability(capability)
      guard !agents.isEmpty, agents.count <= 32, routes.count < 64,
        Set(agents).count == agents.count,
        agents.allSatisfy({ EntityReference(id: $0)?.kind == .agent }),
        !routes.contains(where: {
          $0["capability"]?.string?.lowercased() == label.string?.lowercased()
        })
      else { throw CLIFailure.invalid("Choose eligible agents and a unique capability.") }
      routes.insert(
        .object([
          "capability": label, "agent_ids": .array(agents.map(JSONValue.string)),
          "automatic": .bool(automatic),
        ]), at: index ?? routes.count)
    } else if index == nil {
      throw CLIFailure.invalid("Choose a route to remove.")
    }
    let mutation = Mutation(
      .projectChange, target: id,
      body: .object([
        "support_routes": .array(routes),
        "reason": .string(remove ? "Remove support route." : "Update capability routing."),
      ]), revision: revision)
    try mutation.validate()
    return mutation
  }
}
