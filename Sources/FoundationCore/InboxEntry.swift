import Foundation

/// A presentation entry only. Reads and protected actions always target the original delivery.
public struct InboxEntry: Identifiable, Equatable, Sendable {
  /// Stable UI identity across history pages. Never use this as a mutation target.
  public let id: String
  public let records: [JSONValue]
  public let health: HealthSummary?

  public var latest: JSONValue { records[records.count - 1] }
  public var date: Int64 { latest["created_at"]?.integer ?? 0 }
  public let isUnread: Bool

  public func contains(_ messageID: String) -> Bool { records.contains { $0.id == messageID } }

  public struct HealthSummary: Equatable, Sendable {
    public let reason: String
    public let taskID: String?
    public let replySettled: Bool
    public let active: Bool
    public let occurrences: Int
  }

  private init(_ record: JSONValue) {
    id = record.id ?? ""
    records = [record]
    isUnread = InboxPartition.isUnread(record)
    health = nil
  }

  private init(key: HealthNotice.Key, records: [JSONValue], notices: [String: HealthNotice]) {
    self.records = records.sorted {
      let x = $0["created_at"]?.integer ?? 0
      let y = $1["created_at"]?.integer ?? 0
      if x != y { return x < y }
      if $0["urgent"] != $1["urgent"] { return $0["urgent"]?.boolean == true }
      return ($0.id ?? "") < ($1.id ?? "")
    }
    id = key.presentationID
    isUnread = records.contains(where: InboxPartition.isUnread)
    let occurrences = records.reduce(0) { $0 + ($1["urgent"]?.boolean == true ? 1 : 0) }
    let transitions = records.count - occurrences
    let active = occurrences > transitions
    let lastReason = notices[self.records.last?.id ?? ""]?.key.reason
    health = HealthSummary(
      reason: key.reason, taskID: key.scope.taskID,
      replySettled: !active && lastReason == "reply-request-settled",
      active: active, occurrences: occurrences)
  }

  /// Pair transitions by episode first. A state change alone doesn't prove an overdue
  /// reply was sent. Only identical original causes with the same start and scope coalesce.
  public static func grouped(_ items: [JSONValue]) -> [InboxEntry] {
    var openings: [HealthNotice.Episode: HealthNotice.Key] = [:]
    var notices: [String: HealthNotice] = [:]
    for item in items {
      guard let id = item.id, let notice = HealthNotice(item) else { continue }
      notices[id] = notice
      if notice.active { openings[notice.episode] = notice.key }
    }
    var groups: [HealthNotice.Key: [JSONValue]] = [:]
    var entries: [InboxEntry] = []
    for item in items {
      guard let notice = notices[item.id ?? ""], let key = openings[notice.episode] else {
        entries.append(Self(item))
        continue
      }
      groups[key, default: []].append(item)
    }
    for (key, records) in groups {
      entries.append(Self(key: key, records: records, notices: notices))
    }
    return entries.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
  }
}

/// Foundation 0.3.88 supplies these fields only in the server-authored health body.
/// Unknown formats and messages carrying actions keep their original cards.
private struct HealthNotice {
  struct Scope: Hashable {
    let sender: String
    let recipient: String
    let since: String
    let taskID: String?
  }

  struct Episode: Hashable {
    let scope: Scope
    let incident: String
  }

  struct Key: Hashable {
    let scope: Scope
    let reason: String
    let action: String

    var presentationID: String {
      ["health", scope.sender, scope.recipient, scope.since, scope.taskID ?? "", reason, action]
        .joined(separator: "|")
    }
  }

  let episode: Episode
  let key: Key
  let active: Bool

  private static let pattern = try? NSRegularExpression(
    pattern: #"^Foundation server health observation for ([\w-]+): "#
      + #"(active incident|observed recovery or transition) \((incident_[a-f0-9]{32})\)\. "#
      + #"Reason: ([\w-]+)\. Next authorized action: (.+?)\. "#
      + #"Since (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ); observed \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\. "#
      + #"This is a server-origin observation, not a verified AI reply or permission to change "#
      + #"work, mode, sign-in or recovery\.(?: Current task scope: (task_[a-f0-9]{32})\.)?"#
      + #"(?: The earlier cause is no longer the current observed condition; "#
      + #"retained fences and results still require their normal authority\.)?$"#)

  init?(_ item: JSONValue) {
    guard item["kind"]?.string == "health", item["origin"]?.string == "service",
      item["response_requested"]?.boolean == false, let urgent = item["urgent"]?.boolean,
      let recipient = item["recipient_id"]?.string, !recipient.isEmpty,
      let sender = item["sender_id"]?.string, !sender.isEmpty,
      (item["created_at"]?.integer ?? 0) > 0,
      ["help", "authentication_refresh", "agent_operation", "file_download", "attachments",
        "request", "request_update", "announcement", "expires_at", "room_id", "task_id",
        "project_id", "reply_to_id"].allSatisfy({ item[$0] == nil || item[$0] == .null }),
      let body = item["body"]?.string, body.utf8.count <= 4096,
      let match = Self.pattern?.firstMatch(in: body, range: NSRange(body.startIndex..., in: body))
    else { return nil }
    func field(_ index: Int) -> String? {
      Range(match.range(at: index), in: body).map { String(body[$0]) }
    }
    guard field(1) == sender, (field(2) == "active incident") == urgent,
      let incident = field(3), let reason = field(4), let action = field(5), let since = field(6)
    else { return nil }
    let scope = Scope(sender: sender, recipient: recipient, since: since, taskID: field(7))
    episode = Episode(scope: scope, incident: incident)
    key = Key(scope: scope, reason: reason, action: action)
    active = urgent
  }
}
