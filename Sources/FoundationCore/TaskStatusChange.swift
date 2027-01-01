import Foundation

public enum TaskStatusChange {
  public static func availableStatuses(for task: JSONValue) -> [String] {
    let archivedAt = task["archived_at"] ?? .null
    guard (task["active_run"] ?? .null) == .null,
      archivedAt == .null || archivedAt == .integer(0),
      task["archived"]?.boolean != true
    else { return [] }

    let hasWait = (task["waiting"] ?? .null) != .null
    let managed = !(task["management_key"]?.string ?? "").isEmpty
    return EditorDraft.ordinaryStatuses(from: task["status"]?.string ?? "").filter { status in
      if hasWait && status == "todo" { return false }
      return !managed || status == "paused" || status == "cancelled"
    }
  }

  public static func changedFields(from original: JSONValue, to current: JSONValue) -> [String] {
    let before = original.object ?? [:]
    let after = current.object ?? [:]
    return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
  }

  /// The same rule applies when reopening a draft and when sending the first proposal.
  public static func canRefresh(from reviewed: JSONValue, to current: JSONValue) -> Bool {
    guard let revision = reviewed["revision"]?.integer, revision > 0,
      let latest = current["revision"]?.integer, latest > revision,
      (current["waiting"] ?? .null) == .null
    else { return false }
    return changedFields(from: reviewed, to: current).allSatisfy { field in
      guard ["revision", "updated_at", "discussion_generation"].contains(field),
        let old = reviewed[field]?.integer, let new = current[field]?.integer
      else { return false }
      return new >= old
    }
  }

  /// Build the first proposal from the task fetched by submit. Changes to unknown fields
  /// require review. The server still checks this exact revision and recorded blockers.
  static func prepare(_ mutation: Mutation, reviewed: JSONValue, current: JSONValue?) throws
    -> Mutation
  {
    guard mutation.kind == .taskChange, mutation.body["kind"]?.string == "status",
      mutation.body.object?.count == 3, mutation.body["reason"]?.string != nil,
      mutation.localFilePath == nil, mutation.inspectionID == nil,
      let status = mutation.body["status"]?.string,
      let revision = mutation.revision, revision > 0,
      reviewed["id"]?.string == mutation.target, reviewed["revision"]?.integer == revision
    else { throw CLIFailure.invalid("Choose a status for the reviewed task.") }

    let conflict = CLIFailure(
      code: "conflict",
      message: "This task changed. Review the latest task before changing its status.")
    guard let current, current["id"]?.string == mutation.target,
      let latest = current["revision"]?.integer, latest >= revision,
      availableStatuses(for: current).contains(status)
    else { throw conflict }
    if reviewed == current { return mutation }

    guard canRefresh(from: reviewed, to: current) else { throw conflict }
    return Mutation(.taskChange, target: mutation.target, body: mutation.body, revision: latest)
  }
}
