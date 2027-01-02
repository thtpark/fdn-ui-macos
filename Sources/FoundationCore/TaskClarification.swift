/// Presents the current clarification wait. Only the assignee can decide whether
/// the linked replies are sufficient and clear the wait.
public struct TaskClarification: Sendable {
  public struct Context: Codable, Equatable, Sendable {
    let wait: JSONValue?
    let assignee: String?
    let specification: Int64?

    init(task: JSONValue) {
      wait = task["waiting"]
      assignee = task["assignee_id"]?.string
      specification = task["spec_generation"]?.integer
    }
  }

  public struct Question: Identifiable, Sendable {
    public let id: String
    public let entry: JSONValue?
    public let answer: JSONValue?
    public let canAnswer: Bool
    public let respondentIDs: [String]
  }

  public let questions: [Question]
  public var allAnswered: Bool { questions.allSatisfy { $0.answer != nil } }

  public init?(task: JSONValue, entries: [JSONValue], actorID: String) {
    guard let taskID = task["id"]?.string, !taskID.isEmpty,
      task["status"]?.string == "paused", (task["archived_at"]?.integer ?? 0) == 0,
      task["archived"]?.boolean != true,
      let wait = task["waiting"], wait["kind"]?.string == "clarification",
      let ids = Self.ids(wait["question_ids"]), let requested = Self.ids(wait["requested_ids"])
    else { return nil }

    // An individually fetched entry may overlap a discussion page. A stale
    // copy of a reply must not count if the latest edit no longer qualifies.
    let questionIDs = Set(ids)
    var comments: [String: JSONValue] = [:]
    for entry in entries {
      guard entry["task_id"]?.string == taskID, entry["kind"]?.string == "comment",
        let id = entry["id"]?.string, !id.isEmpty,
        questionIDs.contains(id) || questionIDs.contains(entry["parent_id"]?.string ?? "")
      else { continue }
      if let known = comments[id], Self.version(known) > Self.version(entry) { continue }
      comments[id] = entry
    }
    let replies = Dictionary(grouping: comments.values) { $0["parent_id"]?.string ?? "" }
    questions = ids.map { id in
      guard let question = comments[id], let author = question["author_id"]?.string,
        !author.isEmpty, let updated = question["updated_at"]?.integer, updated > 0,
        question["body"]?.string?.contains(where: { !$0.isWhitespace }) == true
      else {
        return Question(id: id, entry: nil, answer: nil, canAnswer: false, respondentIDs: [])
      }
      // requested_ids covers the entire wait. Mentions specify who can
      // answer each individual question, even when it has no question mark.
      let mentions = Set(question["mentions"]?.array?.compactMap(\.string) ?? [])
      let respondents = requested.filter { $0 != author && mentions.contains($0) }
      let answer = replies[id]?.filter { reply in
        guard let sender = reply["author_id"]?.string, respondents.contains(sender),
          reply["body"]?.string?.contains(where: { !$0.isWhitespace }) == true,
          let time = reply["updated_at"]?.integer
        else { return false }
        // Only the server can order an edit and a reply in the same second.
        return time > updated || (time == updated && question["generation"]?.integer == 1)
      }.max { Self.recency($0) < Self.recency($1) }
      return Question(
        id: id, entry: question, answer: answer,
        canAnswer: answer == nil && respondents.contains(actorID), respondentIDs: respondents)
    }
  }

  private static func ids(_ value: JSONValue?) -> [String]? {
    guard let values = value?.array, (1...32).contains(values.count) else { return nil }
    var seen = Set<String>()
    var result: [String] = []
    for value in values {
      guard let id = value.string, !id.isEmpty else { return nil }
      if seen.insert(id).inserted { result.append(id) }
    }
    return result
  }

  private static func version(_ entry: JSONValue) -> (Int64, Int64) {
    (entry["generation"]?.integer ?? 0, entry["updated_at"]?.integer ?? 0)
  }

  private static func recency(_ entry: JSONValue) -> (Int64, Int64, String) {
    (entry["updated_at"]?.integer ?? 0, entry["created_at"]?.integer ?? 0, entry.id ?? "")
  }
}
