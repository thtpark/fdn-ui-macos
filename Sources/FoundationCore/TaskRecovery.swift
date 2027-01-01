import Foundation

/// Decisions are bound to one task revision. The app never turns an elapsed
/// deadline into evidence of process exit or turns a review into acceptance.
public enum TaskRecovery {
  public enum Action: String, CaseIterable, Sendable, Identifiable {
    case recoveryReview = "recovery-review"
    case retryApproval = "retry-approve"
    case requeue = "requeue-verification"
    case release
    case policy
    case retryPolicy = "retry-policy"
    case revert

    public var id: String { rawValue }

    public var revisesSpecification: Bool {
      self == .policy || self == .retryPolicy || self == .revert
    }
  }

  public static let retries: ClosedRange<Int64> = 0...10
  public static let backoff: ClosedRange<Int64> = 1...86_400
  public static let approverLimit = 32

  public static func requiresIndependence(_ task: JSONValue) -> Bool {
    task["project_id"]?.string == "project_foundation" || (task["source"] ?? .null) != .null
      || (task["result_source"] ?? .null) != .null || task["build_id"]?.string?.isEmpty == false
  }

  /// Restrict editable policies to complete projections understood by this client.
  /// Replacing an unfamiliar policy would discard settings introduced later.
  private static func knownPolicy(_ task: JSONValue, action: Action) -> Bool {
    let policy = task[action == .policy ? "policy" : "retry_policy"]
    if action == .retryPolicy {
      return policy?.object?.count == 2 && policy?["max_retries"]?.integer != nil
        && policy?["backoff_seconds"]?.integer != nil
    }
    guard policy?.object?.count == 3, policy?["independent_readiness"]?.boolean != nil,
      policy?["independent_verification"]?.boolean != nil, let actors = policy?["required_actors"]
    else { return false }
    return actors == .null || actors.array?.allSatisfy { $0.string != nil } == true
  }

  public static func exhausted(_ task: JSONValue) -> Bool {
    guard let failures = task["failures"]?.integer,
      let limit = task["retry_policy"]?["max_retries"]?.integer
    else { return false }
    return failures > limit
  }

  public static func available(
    task: JSONValue, project: JSONValue, actor: AgentSnapshot
  ) -> [Action] {
    guard actor.active, let projectID = project.id, projectID == task["project_id"]?.string,
      project["archived"]?.boolean == false, (task["archived_at"]?.integer ?? 0) == 0,
      task["archived"]?.boolean != true, let taskID = task["id"]?.string,
      EntityReference(id: taskID)?.kind == .task, (task["revision"]?.integer ?? 0) > 0
    else { return [] }
    let authority =
      actor.founder || ProjectDelegation.Role.delegate.members(project).contains(actor.id)
    if let active = task["active_run"], active != .null {
      return authority && active["id"]?.string != nil ? [.release] : []
    }
    guard (task["management_key"]?.string ?? "").isEmpty else { return [] }
    let status = task["status"]?.string
    let required = task["policy"]?["required_actors"]?.array ?? []
    let named = required.isEmpty || required.contains(.string(actor.id))
    let independent = actor.id != task["assignee_id"]?.string
    let reviewer = authority || ProjectDelegation.Role.verifier.members(project).contains(actor.id)
    let unsafe = task["unsafe_retry"]?.boolean == true
    let wait = task["waiting"]?["kind"]?.string
    let spec = task["spec_generation"]?.integer
    var choices: [Action] = []
    if status == "completed", wait == "verification", named, independent, reviewer,
      task["repetitive"]?.boolean == false, task["unsafe_retry"]?.boolean == false,
      (task["retry_approval"] ?? .null) == .null, (task["verification"] ?? .null) == .null,
      (task["result_generation"]?.integer ?? 0) > 0, (spec ?? 0) > 0,
      task["result"]?["spec_generation"]?.integer == spec, let last = task["last_run_id"]?.string,
      task["result"]?["run_id"]?.string == last, (project["epoch"]?.integer ?? 0) > 0
    {
      choices.append(.requeue)
    }
    guard authority else { return choices }
    if unsafe, named, independent || task["policy"]?["independent_readiness"]?.boolean == false,
      status == "paused" || status == "todo", (spec ?? 0) > 0, task["last_run_id"]?.string != nil,
      (task["retry_approval"] ?? .null) == .null, !exhausted(task),
      (task["pending_dependencies"]?.array ?? []).isEmpty
    {
      if status == "paused", wait == "retry", task["recovery_run_id"]?.string != nil,
        (1..<3).contains(task["recovery_attempts"]?.integer ?? 0),
        task["readiness"]?["spec_generation"]?.integer == spec,
        let epoch = project["epoch"]?.integer,
        task["readiness"]?["project_epoch"]?.integer == epoch,
        task["workspace_ref"]?.string?.isEmpty == false
      {
        choices.append(.recoveryReview)
      }
      choices.append(.retryApproval)
    }
    if ["draft", "backlogged", "todo", "paused", "completed", "done"].contains(status ?? "") {
      if knownPolicy(task, action: .policy) { choices.append(.policy) }
      if knownPolicy(task, action: .retryPolicy) { choices.append(.retryPolicy) }
      choices.append(.revert)
    }
    return choices
  }

  public static func nextAttempt(_ task: JSONValue, for action: Action) -> Int64? {
    let key = action == .retryApproval ? "attempts" : "recovery_attempts"
    guard let count = task[key]?.integer, count > 0, count < Int64.max else { return nil }
    return count + 1
  }

  /// The runs API sorts by opaque ID. Never take the last array element
  /// as a proxy for the most recent verification claim.
  public static func evidence(
    for action: Action, task: JSONValue, project: JSONValue, records: [JSONValue]
  ) -> [JSONValue] {
    guard let id = task["id"]?.string else { return [] }
    if action == .revert {
      let fields = ["title", "description", "acceptance_criteria", "priority", "importance"]
      return records.filter { record in
        guard record["source_id"]?.string == id, let snapshot = record["snapshot"],
          snapshot["id"]?.string == id, snapshot["project_id"] == task["project_id"],
          (record["sequence"]?.integer ?? 0) > 0, fields.allSatisfy({ snapshot[$0] != nil })
        else { return false }
        return fields.contains { snapshot[$0] != task[$0] }
      }
    }
    let runs = records.filter { $0["task_id"]?.string == id }
    let latest = runs.compactMap { $0["started_at"]?.integer }.max()
    if action == .recoveryReview {
      let related = runs.filter {
        $0["kind"]?.string == "recovery" && $0["source_run_id"] == task["last_run_id"]
          && $0["state"]?.string != "not-started"
      }
      guard related.count == 1 else { return [] }
    }
    return runs.filter { run in
      guard let runID = run["id"]?.string, EntityReference(id: runID)?.kind == .run else {
        return false
      }
      let finished = run["finished_at"]?.integer ?? 0
      let state = run["state"]?.string ?? ""
      if action == .release {
        return task["active_run"]?["id"]?.string == runID && state == "running" && finished == 0
          && task["active_run"]?["agent_id"] == run["agent_id"]
      }
      guard finished > 0, run["spec_generation"] == task["spec_generation"] else { return false }
      switch action {
      case .retryApproval:
        return task["last_run_id"]?.string == runID
          && (run["kind"]?.string ?? "execution") == "execution"
          && run["agent_id"] == task["assignee_id"] && run["attempt"] == task["attempts"]
      case .recoveryReview:
        return task["recovery_run_id"]?.string == runID && run["kind"]?.string == "recovery"
          && run["source_run_id"] == task["last_run_id"] && run["agent_id"] == task["assignee_id"]
          && run["project_epoch"] == project["epoch"]
          && (run["discussion_generation"]?.integer ?? 0) == task["discussion_generation"]?.integer
          && ["failed", "paused"].contains(state) && run["checkpoint"]?.string?.isEmpty == false
      case .requeue:
        guard let latest, run["started_at"]?.integer == latest,
          run["kind"]?.string == "verification",
          run["result_generation"] == task["result_generation"],
          run["project_epoch"] == project["epoch"],
          (run["decision"]?.string ?? "").isEmpty,
          ["stopped", "failed", "paused", "interrupted"].contains(state),
          finished <= (task["waiting"]?["since"]?.integer ?? 0)
        else { return false }
        // The server independently verifies the exact latest claim and
        // any intervening Founder question and direct answers.
        return (run["discussion_generation"]?.integer ?? 0)
          == task["discussion_generation"]?.integer
          || (state == "paused" && task["waiting"]?["question_ids"]?.array?.count == 1)
      default: return false
      }
    }
  }

  public static func mutation(
    _ action: Action, task: JSONValue, project: JSONValue, actor: AgentSnapshot, reason: String,
    records: [JSONValue] = [], selected: JSONValue? = nil, acknowledged: Bool = false,
    policy: JSONValue? = nil
  ) throws -> Mutation {
    guard let id = task["id"]?.string,
      available(task: task, project: project, actor: actor).contains(action)
    else { throw CLIFailure.invalid("Review the current task and project permissions.") }
    var fields: [String: JSONValue] = [
      "kind": .string(action.rawValue),
      "reason": .string(reason.trimmingCharacters(in: .whitespacesAndNewlines)),
    ]
    if !action.revisesSpecification || task["unsafe_retry"]?.boolean == true {
      guard acknowledged else {
        throw CLIFailure.invalid("Inspect the previous work and confirm the effects first.")
      }
    }
    if action != .policy && action != .retryPolicy {
      guard let selected,
        evidence(for: action, task: task, project: project, records: records).contains(selected)
      else { throw CLIFailure.invalid("Select the exact current evidence.") }
      if action == .revert {
        fields["history_sequence"] = selected["sequence"]
      } else {
        fields["run_id"] = selected["id"]
      }
    }
    switch action {
    case .policy: fields["policy"] = policy
    case .retryPolicy: fields["retry_policy"] = policy
    case .retryApproval, .recoveryReview:
      fields["spec_generation"] = task["spec_generation"]
      fields["attempt"] = nextAttempt(task, for: action).map(JSONValue.integer)
    case .requeue:
      fields["spec_generation"] = task["spec_generation"]
      fields["result_generation"] = task["result_generation"]
      fields["project_epoch"] = project["epoch"]
      fields["external_effects_inspected"] = .bool(true)
    case .release: fields["stopped_acknowledged"] = .bool(true)
    case .revert: break
    }
    let change = Mutation(
      .taskChange, target: id, body: .object(fields), revision: task["revision"]?.integer)
    try change.validate()
    try authorize(change, task: task, project: project, actor: actor)
    return change
  }

  /// Validate typed actions even for callers outside the SwiftUI editor.
  static func validate(_ mutation: Mutation) throws {
    let body = mutation.body
    guard let action = Action(rawValue: body["kind"]?.string ?? "") else { return }
    let invalid = CLIFailure.invalid("Review all required fields for this task decision.")
    guard (mutation.revision ?? 0) > 0, EntityReference(id: mutation.target)?.kind == .task,
      let reason = body["reason"]?.string,
      !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      reason.utf8.count <= 8192, !reason.contains("\0"), mutation.localFilePath == nil,
      mutation.inspectionID == nil, mutation.reviewedTaskRevision == nil
    else { throw invalid }
    func exact(_ fields: String...) -> Bool {
      Set(body.object?.keys.map { $0 } ?? []) == Set(["kind", "reason"] + fields)
    }
    let run = EntityReference(id: body["run_id"]?.string ?? "")?.kind == .run
    let spec = (body["spec_generation"]?.integer ?? 0) > 0
    switch action {
    case .retryApproval, .recoveryReview:
      guard exact("run_id", "spec_generation", "attempt"), run, spec,
        (body["attempt"]?.integer ?? 0) > 1
      else { throw invalid }
    case .requeue:
      guard
        exact(
          "run_id", "spec_generation", "result_generation", "project_epoch",
          "external_effects_inspected"),
        run, spec, (body["result_generation"]?.integer ?? 0) > 0,
        (body["project_epoch"]?.integer ?? 0) > 0,
        body["external_effects_inspected"]?.boolean == true
      else { throw invalid }
    case .release:
      guard exact("run_id", "stopped_acknowledged"), run,
        body["stopped_acknowledged"]?.boolean == true
      else { throw invalid }
    case .revert:
      guard exact("history_sequence"), (body["history_sequence"]?.integer ?? 0) > 0 else {
        throw invalid
      }
    case .policy:
      guard exact("policy"), let policy = body["policy"], policy.object?.count == 3,
        policy["independent_readiness"]?.boolean != nil,
        policy["independent_verification"]?.boolean != nil,
        let actors = policy["required_actors"]?.array, actors.count <= approverLimit,
        Set(actors).count == actors.count,
        actors.allSatisfy({ EntityReference(id: $0.string ?? "")?.kind == .agent })
      else { throw invalid }
    case .retryPolicy:
      guard exact("retry_policy"), let policy = body["retry_policy"], policy.object?.count == 2,
        let limit = policy["max_retries"]?.integer, retries.contains(limit),
        let seconds = policy["backoff_seconds"]?.integer, backoff.contains(seconds)
      else { throw invalid }
    }
  }

  static func authorize(
    _ mutation: Mutation, task: JSONValue, project: JSONValue, actor: AgentSnapshot
  ) throws {
    let body = mutation.body
    guard let action = Action(rawValue: body["kind"]?.string ?? "") else { return }
    guard task["id"]?.string == mutation.target,
      available(task: task, project: project, actor: actor).contains(action)
    else {
      throw CLIFailure(
        code: "permission-denied",
        message: "This action requires current task and project authority.")
    }
    let changed = CLIFailure(
      code: "conflict", message: "This decision no longer matches the task. Review it again.")
    switch action {
    case .retryApproval, .recoveryReview:
      let field = action == .retryApproval ? "last_run_id" : "recovery_run_id"
      guard body["run_id"] == task[field], body["spec_generation"] == task["spec_generation"],
        body["attempt"]?.integer == nextAttempt(task, for: action)
      else { throw changed }
    case .requeue:
      guard body["result_generation"] == task["result_generation"],
        body["spec_generation"] == task["spec_generation"],
        body["project_epoch"] == project["epoch"]
      else { throw changed }
    case .release:
      guard body["run_id"] == task["active_run"]?["id"] else { throw changed }
    case .policy:
      let policy = body["policy"]
      if requiresIndependence(task),
        policy?["independent_readiness"] != .bool(true)
          || policy?["independent_verification"] != .bool(true)
      {
        throw CLIFailure.invalid("This task requires independent approval and verification.")
      }
      let original = task["policy"]
      guard
        policy?["independent_readiness"] != original?["independent_readiness"]
          || policy?["independent_verification"] != original?["independent_verification"]
          || Set(policy?["required_actors"]?.array ?? [])
            != Set(original?["required_actors"]?.array ?? [])
      else { throw CLIFailure.invalid("Change the approval policy first.") }
    case .retryPolicy:
      guard body["retry_policy"] != task["retry_policy"] else {
        throw CLIFailure.invalid("Change the retry policy first.")
      }
    case .revert: break
    }
  }
}

extension TaskRecovery {
  public struct ApprovalDraft: Sendable {
    public var readiness: Bool
    public var verification: Bool
    public var selected: Set<String>

    public init(_ task: JSONValue) {
      readiness = task["policy"]?["independent_readiness"]?.boolean ?? true
      verification = task["policy"]?["independent_verification"]?.boolean ?? true
      selected = Set(task["policy"]?["required_actors"]?.array?.compactMap(\.string) ?? [])
    }

    /// Naming reviewers restricts the existing decision makers. It never grants a role.
    public func candidates(project: JSONValue, agents: [JSONValue]) -> [JSONValue] {
      let roles = Set(
        ProjectDelegation.Role.delegate.members(project)
          + ProjectDelegation.Role.verifier.members(project))
      return agents.filter {
        $0["active"]?.boolean == true && $0["banned"]?.boolean != true
          && ($0["founder"]?.boolean == true || roles.contains($0.id ?? ""))
      }
    }

    public func policy(task: JSONValue, project: JSONValue, agents: [JSONValue]) throws -> JSONValue
    {
      if !selected.isEmpty {
        let available = candidates(project: project, agents: agents).filter {
          selected.contains($0.id ?? "")
        }
        guard selected.count <= approverLimit, selected == Set(available.compactMap(\.id)) else {
          throw CLIFailure.invalid(
            "Choose at most \(approverLimit) active project decision makers.")
        }
        let delegates = ProjectDelegation.Role.delegate.members(project)
        let approvers = available.filter {
          $0["founder"]?.boolean == true || delegates.contains($0.id ?? "")
        }
        let assignee = task["assignee_id"]?.string
        guard approvers.contains(where: { !readiness || $0.id != assignee }) else {
          throw CLIFailure.invalid("Include someone who can approve readiness for this assignee.")
        }
        guard
          available.contains(where: { $0.id != assignee }) || (!verification && !approvers.isEmpty)
        else {
          throw CLIFailure.invalid("Include someone who can verify this assignee’s work.")
        }
      }
      return .object([
        "independent_readiness": .bool(readiness),
        "independent_verification": .bool(verification),
        "required_actors": .array(selected.sorted().map(JSONValue.string)),
      ])
    }
  }
}
