import Foundation

/// Separate from recurring tasks. These settings describe when to evaluate a standing assignment.
public struct ResponsibilitySettings: Codable, Hashable, Sendable {
  public var trigger: String
  public var repository: String
  public var minutes: String
  public var paused: Bool

  init(_ record: JSONValue?) {
    trigger = record?["trigger"]?.string ?? "schedule"
    repository = record?["repository"]?.string ?? ""
    minutes = String(record?["interval_minutes"]?.integer ?? 60)
    paused = record?["paused"]?.boolean ?? false
  }

  func mutation(_ request: EditorRequest, draft: EditorDraft) throws -> Mutation {
    guard let interval = Int64(minutes) else {
      throw CLIFailure.invalid("Enter a whole number of minutes.")
    }
    var fields: [String: JSONValue] = [
      "title": .string(draft.title.trimmingCharacters(in: .whitespacesAndNewlines)),
      "instructions": .string(draft.body), "owner_id": .string(draft.assignee),
      "project_id": .string(draft.project), "paused": .bool(paused),
      "trigger": .string(trigger), "interval_minutes": .integer(interval),
    ]
    let editing = request.kind == .responsibilityEdit
    if editing {
      guard request.basis?.id == request.target, !request.target.isEmpty else {
        throw CLIFailure.invalid("Open the responsibility before editing it.")
      }
      fields["id"] = .string(request.target)
    }
    if trigger == "github" {
      fields["repository"] = .string(repository.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return Mutation(
      .responsibilitySet, target: editing ? request.target : "", body: .object(fields),
      revision: editing ? request.reviewedRevision : 0)
  }

  static func validateMutation(_ mutation: Mutation) throws {
    let body = mutation.body
    guard
      mutation.target.isEmpty
        ? (mutation.revision == 0 && body["id"] == nil)
        : ((mutation.revision ?? 0) > 0 && mutation.target == body["id"]?.string)
    else { throw CLIFailure.invalid("Review the current responsibility and revision.") }
    guard let title = body["title"]?.string,
      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      title.utf8.count <= 160, !title.contains("\0"), title.rangeOfCharacter(from: .newlines) == nil
    else { throw CLIFailure.invalid("Enter a single-line title of up to 160 UTF-8 bytes.") }
    guard let instructions = body["instructions"]?.string,
      !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !instructions.contains("\0"), instructions.utf8.count <= 8192
    else { throw CLIFailure.invalid("Provide instructions of up to 8,192 UTF-8 bytes.") }
    guard body["project_id"]?.string?.isEmpty == false,
      body["project_id"]?.string != "project_adhoc", body["owner_id"]?.string?.isEmpty == false,
      body["paused"]?.boolean != nil,
      ["schedule", "project", "github"].contains(body["trigger"]?.string ?? "")
    else { throw CLIFailure.invalid("Choose a project, owner and trigger.") }
    guard (5...10080).contains(body["interval_minutes"]?.integer ?? 0) else {
      throw CLIFailure.invalid("Choose an interval from 5 through 10,080 minutes.")
    }
    if body["trigger"]?.string == "github" {
      guard let repository = body["repository"]?.string, !repository.hasSuffix("/."),
        !repository.hasSuffix("/.."),
        repository.range(
          of: #"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z"#,
          options: .regularExpression) != nil
      else { throw CLIFailure.invalid("Use owner/repository for the GitHub repository.") }
    }
  }

  static func validateRecord(_ record: JSONValue, query: ReadQuery) throws {
    let id = try record.requiredString("id")
    let owner = try record.requiredString("owner_id")
    let project = try record.requiredString("project_id")
    _ = try record.requiredString("title")
    _ = try record.requiredString("instructions")
    guard query.kind != .responsibility || id == query.id,
      query.assignee.isEmpty || owner == query.assignee,
      query.project.isEmpty || project == query.project,
      (record["revision"]?.integer ?? 0) > 0, record["paused"]?.boolean != nil,
      (5...10080).contains(record["interval_minutes"]?.integer ?? 0),
      ["schedule", "project", "github"].contains(record["trigger"]?.string ?? ""),
      record["trigger"]?.string != "github" || record["repository"]?.string?.isEmpty == false,
      record["history"] == nil || record["history"]?.array != nil
    else {
      throw CLIFailure.protocolError(
        "The responsibility is incomplete or belongs to a different scope.")
    }
  }
}
