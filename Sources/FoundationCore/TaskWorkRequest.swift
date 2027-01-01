import Foundation

/// A human may ask the current assignee about one task. No execution or approval is granted.
public enum TaskWorkRequest {
  public static func mutation(task: JSONValue, message: String) throws -> Mutation {
    guard let id = task.id, let project = task["project_id"], let assignee = task["assignee_id"],
      (task["archived_at"]?.integer ?? 0) == 0, task["archived"]?.boolean != true
    else { throw CLIFailure.invalid("Choose an assigned, unarchived task.") }
    let mutation = Mutation(
      .messageSend, target: id,
      body: .object([
        "origin": .string("human"), "kind": .string("request"), "recipient_id": assignee,
        "body": .string(message), "response_requested": .bool(true),
        "request": .object(["kind": .string("work"), "task_id": .string(id), "project_id": project]
        ),
      ]), reviewedTaskRevision: task["revision"]?.integer)
    try mutation.validate()
    return mutation
  }

  static func validate(_ mutation: Mutation) throws {
    let body = mutation.body
    guard body["origin"]?.string == "human", body["kind"]?.string == "request",
      body["response_requested"]?.boolean == true, body.object?.count == 6,
      EntityReference(id: body["recipient_id"]?.string ?? "")?.kind == .agent,
      let action = body["request"], action.object?.count == 3,
      action["kind"]?.string == "work", action["task_id"]?.string == mutation.target,
      EntityReference(id: mutation.target)?.kind == .task,
      EntityReference(id: action["project_id"]?.string ?? "")?.kind == .project,
      mutation.revision == nil, (mutation.reviewedTaskRevision ?? 0) > 0
    else { throw CLIFailure.invalid("Review one assigned project task before requesting work.") }
  }

  static func check(
    _ mutation: Mutation, actor: AgentSnapshot, basis: JSONValue?, project: JSONValue?
  ) throws {
    guard mutation.body["kind"]?.string == "request" else { return }
    try validate(mutation)
    guard let project, project.id == mutation.body["request"]?["project_id"]?.string,
      project["archived"]?.boolean == false,
      actor.founder || project["delegates"]?.array?.contains(.string(actor.id)) == true
    else {
      throw CLIFailure(
        code: "permission-denied", message: "Requesting work requires current project authority.")
    }
    guard let task = basis, task.id == mutation.target, task["project_id"]?.string == project.id,
      task["revision"]?.integer == mutation.reviewedTaskRevision,
      task["assignee_id"] == mutation.body["recipient_id"],
      (task["archived_at"]?.integer ?? 0) == 0, task["archived"]?.boolean != true
    else {
      throw CLIFailure(
        code: "conflict",
        message: "The task changed. Review the current task and assignee before sending.")
    }
  }
}
