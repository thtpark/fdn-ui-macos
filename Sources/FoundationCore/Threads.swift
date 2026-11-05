public struct MessageConversation: Identifiable {
  public let id: String
  public let original: JSONValue?
  public let messages: [JSONValue]

  public var latest: JSONValue? { messages.last }
  public var urgent: Bool { messages.contains { $0["urgent"]?.boolean == true } }
  public var unacknowledged: Int {
    messages.filter { ($0["read_at"]?.integer ?? 0) <= 0 }.count
  }

  public static func rootID(_ message: JSONValue) -> String? {
    if let thread = message["thread_id"]?.string, !thread.isEmpty { return thread }
    return message.id
  }

  public static func otherParty(_ message: JSONValue?, actorID: String?) -> String? {
    guard let actorID, let sender = message?["sender_id"]?.string,
      let recipient = message?["recipient_id"]?.string, sender != recipient
    else { return nil }
    if sender == actorID { return recipient }
    return recipient == actorID ? sender : nil
  }

  public static func group(
    _ messages: [JSONValue], original: (String) -> JSONValue?
  ) -> [MessageConversation] {
    let records = Dictionary(
      messages.compactMap { message in message.id.map { ($0, message) } },
      uniquingKeysWith: { _, latest in latest })
    let grouped = Dictionary(grouping: messages) { rootID($0) ?? "" }
    return grouped.compactMap { id, values in
      guard !id.isEmpty else { return nil }
      return MessageConversation(
        id: id, original: records[id] ?? original(id), messages: chronological(values))
    }.sorted {
      let left = $0.latest?["created_at"]?.integer ?? 0
      let right = $1.latest?["created_at"]?.integer ?? 0
      return left == right ? $0.id < $1.id : left > right
    }
  }
}

public struct CommentThread: Identifiable {
  public let id: String
  public let original: JSONValue?
  public let comments: [JSONValue]
  public let loadedCount: Int
  public var replies: [JSONValue] { comments.filter { $0.id != id } }
}

public struct TaskDiscussion {
  public let threads: [CommentThread]
  public let worklogs: [JSONValue]
  public let contextIDs: [String]
  public let missingAncestorIDs: [String]
  public let issues: [String]

  public init(taskID: String, entries: [JSONValue], ancestor: (String) -> JSONValue?) {
    var known = Dictionary(
      entries.compactMap { entry in entry.id.map { ($0, entry) } },
      uniquingKeysWith: { _, latest in latest })
    var origins: [String: JSONValue] = [:]
    var groups: [String: [String: JSONValue]] = [:]
    var counts: [String: Int] = [:]
    var missing = Set<String>()
    var context = Set<String>()
    var problems = Set<String>()
    for entry in entries {
      guard ["comment", "worklog"].contains(entry["kind"]?.string ?? "") else {
        problems.insert("An unsupported discussion entry kind was returned.")
        continue
      }
      guard entry["kind"]?.string == "comment" else { continue }
      var current = entry
      var path: [JSONValue] = []
      var visited = Set<String>()
      var rootID: String?
      var original: JSONValue?
      while true {
        guard let id = current.id, current["task_id"]?.string == taskID else {
          problems.insert("A comment ancestor is incomplete or belongs to a different task.")
          break
        }
        guard visited.insert(id).inserted else {
          problems.insert("A comment reply cycle was returned; its thread cannot be displayed.")
          break
        }
        path.append(current)
        guard let parentID = current["parent_id"]?.string, !parentID.isEmpty else {
          rootID = id
          original = current
          break
        }
        if known[parentID] == nil { context.insert(parentID) }
        guard let parent = known[parentID] ?? ancestor(parentID) else {
          missing.insert(parentID)
          rootID = parentID
          break
        }
        guard parent.id == parentID else {
          problems.insert("A comment lookup returned a different entry than requested.")
          break
        }
        known[parentID] = parent
        current = parent
      }
      guard let rootID else { continue }
      if let original { origins[rootID] = original }
      counts[rootID, default: 0] += 1
      for comment in path where comment["kind"]?.string == "comment" {
        if let id = comment.id { groups[rootID, default: [:]][id] = comment }
      }
    }
    threads = groups.map { id, values in
      CommentThread(
        id: id, original: origins[id], comments: chronological(Array(values.values)),
        loadedCount: counts[id, default: 0])
    }.sorted {
      let left =
        $0.original?["created_at"]?.integer ?? $0.comments.first?["created_at"]?.integer ?? 0
      let right =
        $1.original?["created_at"]?.integer ?? $1.comments.first?["created_at"]?.integer ?? 0
      return left == right ? $0.id < $1.id : left < right
    }
    worklogs = chronological(entries.filter { $0["kind"]?.string == "worklog" })
    contextIDs = context.sorted()
    missingAncestorIDs = missing.sorted()
    issues = problems.sorted()
  }
}

public func chronological(_ records: [JSONValue]) -> [JSONValue] {
  var unique: [String: JSONValue] = [:]
  for record in records {
    if let id = record.id { unique[id] = record }
  }
  return unique.values.sorted {
    let left = $0["created_at"]?.integer ?? 0
    let right = $1["created_at"]?.integer ?? 0
    return left == right ? ($0.id ?? "") < ($1.id ?? "") : left < right
  }
}
