import Foundation

extension AppModel {
  public var supportsTaskCoordination: Bool {
    preview || TaskCoordination.supported(by: version?["version"]?.string)
  }
}

extension ReadQuery {
  public func matchesCoordination(_ task: JSONValue) -> Bool {
    let policy = task["coordination"]
    if let owner, policy?["owner_id"]?.string != owner { return false }
    if let dependsOn, policy?["depends_on"]?.array?.contains(.string(dependsOn)) != true {
      return false
    }
    return true
  }
}

/// One complete coordination policy. Foundation owns graph validation and derives the pending set.
public struct TaskCoordination: Codable, Hashable, Sendable {
  public var owner = ""
  public var dependencies: [String] = []
  public var escalateTo = ""
  public var minutes = ""

  public init(_ task: JSONValue? = nil) {
    guard let policy = task?["coordination"] else { return }
    owner = policy["owner_id"]?.string ?? ""
    dependencies = policy["depends_on"]?.array?.compactMap(\.string) ?? []
    escalateTo = policy["escalate_to"]?.string ?? ""
    if let delay = policy["escalate_after_minutes"]?.integer { minutes = String(delay) }
  }

  public var isEmpty: Bool { owner.isEmpty && dependencies.isEmpty && escalateTo.isEmpty }

  public static func supported(by version: String?) -> Bool {
    guard let version, version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
      return false
    }
    return version.compare("0.3.98", options: .numeric) != .orderedAscending
  }

  public static func canEdit(_ task: JSONValue) -> Bool {
    guard let project = task["project_id"]?.string, !project.isEmpty, project != "project_adhoc",
      task["repetitive"]?.boolean != true, (task["management_key"]?.string ?? "").isEmpty,
      (task["archived_at"]?.integer ?? 0) == 0, task["archived"]?.boolean != true,
      ["draft", "todo", "backlogged", "paused", "completed"].contains(task["status"]?.string),
      (task["active_run"] ?? .null) == .null
    else { return false }
    // Never replace a newer policy with a partial projection understood by this client.
    if let original = task["coordination"], original != .null {
      return (try? validatePolicy(original, taskID: task.id)) != nil
    }
    return true
  }

  public static func canChangeDependencies(_ task: JSONValue) -> Bool {
    canEdit(task) && (task["last_run_id"]?.string ?? "").isEmpty
      && (task["waiting"] ?? .null) == .null && task["unsafe_retry"]?.boolean != true
      && (task["result"] ?? .null) == .null && (task["attempts"]?.integer ?? 0) == 0
      && (task["recovery_run_id"]?.string ?? "").isEmpty
  }

  public static func canSelect(_ task: JSONValue, project: String, excluding: String?) -> Bool {
    guard let id = task.id, EntityReference(id: id)?.kind == .task, id != excluding,
      project.isEmpty || task["project_id"]?.string == project, task["repetitive"]?.boolean != true,
      let status = task["status"]?.string
    else { return false }
    if status == "done" { return true }
    return !["cancelled", "wont-do"].contains(status)
      && (task["archived_at"]?.integer ?? 0) == 0 && task["archived"]?.boolean != true
  }

  public static func pending(_ task: JSONValue) -> [String] {
    task["pending_dependencies"]?.array?.compactMap(\.string) ?? []
  }

  public func fields() throws -> JSONValue {
    var fields: [String: JSONValue] = [:]
    if !owner.isEmpty { fields["owner_id"] = .string(owner) }
    if !dependencies.isEmpty {
      fields["depends_on"] = .array(dependencies.sorted().map(JSONValue.string))
    }
    if !escalateTo.isEmpty {
      guard let delay = Int64(minutes), (1...525600).contains(delay) else {
        throw CLIFailure.invalid("Choose an escalation delay from 1 to 525,600 minutes.")
      }
      fields["escalate_to"] = .string(escalateTo)
      fields["escalate_after_minutes"] = .integer(delay)
    }
    let policy = JSONValue.object(fields)
    try Self.validatePolicy(policy, taskID: nil)
    return policy
  }

  public func mutation(task: JSONValue, reason: String, projectEpoch: Int64? = nil) throws
    -> Mutation
  {
    guard let id = task.id, Self.canEdit(task) else {
      throw CLIFailure.invalid("Refresh the task and check that it is eligible for coordination.")
    }
    let old = Self(task)
    if Set(old.dependencies) != Set(dependencies) && !Self.canChangeDependencies(task) {
      throw CLIFailure.invalid("Change prerequisites before execution and after resolving holds.")
    }
    guard try fields() != old.fields() else {
      throw CLIFailure.invalid("Change the owner, prerequisites or escalation before saving.")
    }
    var body: [String: JSONValue] = [
      "kind": .string("coordinate"), "coordination": try fields(), "reason": .string(reason),
    ]
    if let projectEpoch { body["project_epoch"] = .integer(projectEpoch) }
    let change = Mutation(
      .taskChange, target: id, body: .object(body), revision: task["revision"]?.integer)
    try change.validate()
    return change
  }

  static func checkReplacement(_ mutation: Mutation, task: JSONValue, project: JSONValue) throws {
    if let epoch = mutation.body["project_epoch"], epoch != project["epoch"] {
      throw CLIFailure(
        code: "conflict",
        message: "The project changed. Review the current delegation and escalation recipient.")
    }
    let next = Self(mutation.body)
    if Set(Self(task).dependencies) != Set(next.dependencies), !canChangeDependencies(task) {
      throw CLIFailure.invalid("Change prerequisites before execution and after resolving holds.")
    }
  }

  public static func validate(_ mutation: Mutation, supported: Bool) throws {
    guard mutation.kind == .taskCreate || mutation.kind == .taskChange else { return }
    let body = mutation.body
    if let parent = body["parent_id"] {
      guard mutation.kind == .taskCreate, body["project_id"]?.string != "project_adhoc",
        let id = parent.string, EntityReference(id: id)?.kind == .task
      else { throw CLIFailure.invalid("Choose a parent in this project.") }
    }
    if mutation.kind == .taskChange, body["kind"]?.string != "edit",
      body["input_file_ids"] != nil || body["publication_version_ids"] != nil
    {
      throw CLIFailure.invalid("Change input files and publication pins in a task edit.")
    }
    if let files = body["input_file_ids"] {
      try checkIDs(files, kind: .file)
    }
    if let versions = body["publication_version_ids"] {
      try checkIDs(versions, kind: .publicationVersion)
    }
    let change = mutation.kind == .taskChange && body["kind"]?.string == "coordinate"
    guard change || body["coordination"] != nil else { return }
    guard supported else {
      throw CLIFailure.invalid(
        "Update Foundation and the CLI to 0.3.98 or later to coordinate work.")
    }
    guard let policy = body["coordination"] else {
      throw CLIFailure.invalid("Supply the complete coordination policy.")
    }
    if mutation.kind == .taskCreate {
      guard body["repetitive"]?.boolean != true, let project = body["project_id"]?.string,
        !project.isEmpty, project != "project_adhoc"
      else {
        throw CLIFailure.invalid("Choose an ordinary project task for coordination.")
      }
    } else {
      guard change, EntityReference(id: mutation.target)?.kind == .task,
        (mutation.revision ?? 0) > 0,
        body["project_epoch"] == nil || (body["project_epoch"]?.integer ?? 0) > 0,
        Set(body.object?.keys.map { $0 } ?? []).isSubset(of: [
          "kind", "coordination", "reason", "project_epoch",
        ])
      else { throw CLIFailure.invalid("Review the current task before replacing coordination.") }
    }
    try validatePolicy(policy, taskID: mutation.target)
  }

  private static func validatePolicy(_ policy: JSONValue, taskID: String?) throws {
    guard let object = policy.object,
      Set(object.keys).isSubset(of: [
        "owner_id", "depends_on", "escalate_to", "escalate_after_minutes",
      ])
    else { throw CLIFailure.invalid("This coordination policy needs a newer app.") }
    if let owner = policy["owner_id"] {
      guard let id = owner.string, EntityReference(id: id)?.kind == .agent else {
        throw CLIFailure.invalid("Select an active outcome owner.")
      }
    }
    if let tasks = policy["depends_on"] {
      try checkIDs(tasks, kind: .task)
      if let taskID, tasks.array?.contains(.string(taskID)) == true {
        throw CLIFailure.invalid("A task cannot depend on itself.")
      }
    }
    if policy["escalate_to"] != nil || policy["escalate_after_minutes"] != nil {
      guard let recipient = policy["escalate_to"]?.string,
        EntityReference(id: recipient)?.kind == .agent,
        let delay = policy["escalate_after_minutes"]?.integer, (1...525600).contains(delay)
      else {
        throw CLIFailure.invalid("Choose a Founder or delegate and a valid escalation delay.")
      }
    }
  }

  private static func checkIDs(_ list: JSONValue, kind: EntityReference.Kind) throws {
    guard let values = list.array, values.count <= 32, Set(values).count == values.count,
      values.allSatisfy({ EntityReference(id: $0.string ?? "")?.kind == kind })
    else { throw CLIFailure.invalid("Select up to 32 distinct \(kind.title.lowercased()) IDs.") }
  }
}
