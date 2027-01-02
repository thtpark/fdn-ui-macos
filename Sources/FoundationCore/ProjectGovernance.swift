import Foundation

public enum ProjectDelegation {
  public static func eligible(_ agent: JSONValue, role: Role = .delegate, revoke: Bool = false)
    -> Bool
  {
    guard let id = agent.id, EntityReference(id: id)?.kind == .agent,
      agent["founder"]?.boolean == false
    else { return false }
    if role == .verifier && revoke { return true }
    return agent["active"]?.boolean == true && agent["banned"]?.boolean != true
  }

  public enum Role: String, Sendable {
    case delegate = "delegates"
    case verifier = "verifiers"

    public init(input: JSONValue) {
      self = input["verification_only"]?.boolean == true ? .verifier : .delegate
    }

    public func members(_ project: JSONValue) -> [String] {
      project[rawValue]?.array?.compactMap(\.string) ?? []
    }

    public func permits(_ agentID: String, on project: JSONValue, revoke: Bool) -> Bool {
      members(project).contains(agentID) == revoke
    }

    public func warning(revoke: Bool) -> String {
      if self == .verifier && revoke {
        return
          "Removing this role stops any review that relies on it. Other roles and readiness approvals stay in place."
      }
      return explanation
    }

    public var explanation: String {
      switch self {
      case .delegate:
        "Delegates can assign and approve work. A second delegate can independently review the first delegate’s work. Adding or removing a delegate invalidates existing project approvals."
      case .verifier:
        "Backup verifiers can review other agents’ results. This role grants no authority to assign work or approve it for execution. Other roles and readiness approvals stay in place."
      }
    }
  }

  public static func mutation(
    project: JSONValue, agent: JSONValue, revoke: Bool, role: Role = .delegate
  ) throws -> Mutation {
    guard let projectID = project.id, let agentID = agent.id,
      eligible(agent, role: role, revoke: revoke),
      project["archived"]?.boolean == false, role.permits(agentID, on: project, revoke: revoke)
    else { throw CLIFailure.invalid("Review the project and its current roles.") }
    var input: [String: JSONValue] = ["agent_id": .string(agentID), "revoke": .bool(revoke)]
    if role == .verifier { input["verification_only"] = .bool(true) }
    let change = Mutation(
      .projectDelegate, target: projectID, body: .object(input),
      revision: project["revision"]?.integer)
    try change.validate()
    return change
  }
}

public enum TaskVerificationPolicy {
  public static func canSkip(_ task: JSONValue) -> Bool {
    guard let project = task["project_id"]?.string, !project.isEmpty,
      !["project_adhoc", "project_foundation"].contains(project)
    else { return false }
    return (task["support_for"] ?? .null) == .null
      && (task["source"] ?? .null) == .null && (task["result_source"] ?? .null) == .null
      && (task["build_id"]?.string ?? "").isEmpty
      && (task["policy"]?["required_actors"]?.array ?? []).isEmpty
  }

  public static func skips(_ task: JSONValue) -> Bool {
    canSkip(task) && (task["skip_verification"]?.boolean ?? task["repetitive"]?.boolean ?? false)
  }

  public static func editable(_ task: JSONValue) -> Bool {
    canSkip(task) && (task["management_key"]?.string ?? "").isEmpty
      && ["draft", "backlogged", "todo", "paused"].contains(task["status"]?.string ?? "")
      && (task["archived_at"]?.integer ?? 0) == 0 && (task["attempts"]?.integer ?? 0) == 0
      && (task["last_run_id"]?.string ?? "").isEmpty && (task["active_run"] ?? .null) == .null
      && (task["result"] ?? .null) == .null && (task["result_generation"]?.integer ?? 0) == 0
  }

  public static func mutation(task: JSONValue, skip: Bool) throws -> Mutation {
    guard let id = task.id, editable(task), skips(task) != skip else {
      throw CLIFailure.invalid("Change verification before execution begins.")
    }
    let change = Mutation(
      .taskChange, target: id,
      body: .object([
        "kind": .string("verification-policy"), "skip_verification": .bool(skip),
        "reason": .string(skip ? "Skip result verification." : "Require result verification."),
      ]), revision: task["revision"]?.integer)
    try change.validate()
    return change
  }
}

enum VerificationFeatures {
  static func supported(by version: String?) -> Bool {
    guard let value = version,
      value.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    else { return false }
    return value.compare("0.3.95", options: .numeric) != .orderedAscending
  }

  static func validate(_ mutation: Mutation, supported: Bool) throws {
    if !supported,
      mutation.stdinBody["verification_only"] != nil
        || mutation.stdinBody["skip_verification"] != nil
    {
      throw CLIFailure.invalid("Update Foundation to 0.3.95 or later to configure verification.")
    }
  }
}

extension AppModel {
  public var supportsVerificationFeatures: Bool {
    preview || VerificationFeatures.supported(by: version?["version"]?.string)
  }

  public func canDecide(_ task: JSONValue, verification: Bool) -> Bool {
    guard let actor, let id = task["project_id"]?.string,
      let project = projects.first(where: { $0.id == id }),
      project["archived"]?.boolean == false
    else { return false }
    let ownWork = task["assignee_id"]?.string == actor.id
    let required = task["policy"]?["required_actors"]?.array ?? []
    let independent = verification ? "independent_verification" : "independent_readiness"
    if !required.isEmpty && !required.contains(.string(actor.id)) { return false }
    if ownWork && task["policy"]?[independent]?.boolean == true { return false }
    if managesProject(id) { return true }
    if verification {
      return !ownWork && ProjectDelegation.Role.verifier.members(project).contains(actor.id)
    }
    return id == "project_adhoc" && ownWork && task["created_by"]?.string == actor.id
  }

  public func managesProject(_ id: String) -> Bool {
    guard let actor, let project = projects.first(where: { $0.id == id }),
      project["archived"]?.boolean == false
    else { return false }
    return actor.founder || project["delegates"]?.array?.contains(.string(actor.id)) == true
  }
}
