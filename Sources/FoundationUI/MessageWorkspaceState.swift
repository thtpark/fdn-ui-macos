import Foundation
import FoundationCore
import Observation

/// Owned by one workspace window and replaced when its identity changes.
@MainActor @Observable
final class MessageWorkspaceState {
  enum Filter: String, CaseIterable {
    case all = "All"
    case attention = "Needs you"
    case unread = "Unread"
  }
  var filter: Filter = .all
  var search = ""
  var openedContact: String?
  @ObservationIgnored private var drafts: [String: MessageDraft] = [:]

  func draft(for id: String) -> MessageDraft {
    if let draft = drafts[id] { return draft }
    let draft = MessageDraft()
    drafts[id] = draft
    return draft
  }
}

@MainActor @Observable
final class MessageDraft {
  var text = ""
  var reply: RoomMessageRecord?
  var files: [FileAttachment] = []
  var uploading = false
  var error: String?
  var pending: String?
  var replyingPrivately = false
  var sentPrivately: String?

  func beginSending() {
    pending = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if pending?.isEmpty == true { pending = files.map(\.name).joined(separator: ", ") }
    error = nil
  }

  func finishSending(error failure: String? = nil) {
    if failure == nil {
      text = ""
      files = []
      reply = nil
    }
    pending = nil
    error = failure
  }
}

/// Only the presentation is grouped. Deliveries retain their individual routing and controls.
struct MessageLane: Identifiable {
  let id: String
  let peer: String?
  var room: RoomRecord?
  var entries: [InboxEntry] = []
  var attentionIDs = Set<String>()
  var needsAttention: Bool { !attentionIDs.isEmpty || (room?.mentionCount ?? 0) > 0 }
  var unread: Int { (room?.unreadCount ?? 0) + entries.filter(\.isUnread).count }
  var latest: Int64 {
    max(room?.sortTimestamp ?? 0, entries.map(\.date).max() ?? 0)
  }

  static func grouped(
    rooms: [RoomRecord], entries: [InboxEntry], actorID: String?, captured: Date?,
    now: Date = Date(), matching: (JSONValue) -> Bool = { _ in true }
  ) -> [MessageLane] {
    var rows: [String: MessageLane] = [:]
    for room in rooms {
      let peer = room.directPeerID(actorID: actorID)
      let key = peer ?? room.id
      rows[key] = MessageLane(id: key, peer: peer, room: room)
    }
    // Match a whole group so a search for the original reason also keeps its later transitions.
    for entry in entries where entry.records.contains(where: matching) {
      let item = entry.latest
      let id = entry.id
      guard !id.isEmpty else { continue }
      let peer = MessageConversation.otherParty(item, actorID: actorID)
      let key = peer ?? id
      if rows[key] == nil { rows[key] = MessageLane(id: key, peer: peer) }
      rows[key]?.entries.append(entry)
      if entry.health?.active ?? needsResponse(item, captured: captured, now: now) {
        rows[key]?.attentionIDs.insert(id)
      }
    }
    return rows.values.map { lane in
      var sorted = lane
      sorted.entries.sort { left, right in
        let a = lane.attentionIDs.contains(left.id)
        let b = lane.attentionIDs.contains(right.id)
        if a != b { return a }
        if a {
          let leftExpiry = left.latest["expires_at"]?.integer ?? 0
          let rightExpiry = right.latest["expires_at"]?.integer ?? 0
          let x = leftExpiry > 0 ? leftExpiry : Int64.max
          let y = rightExpiry > 0 ? rightExpiry : Int64.max
          if x != y { return x < y }
        }
        return left.date == right.date ? left.id < right.id : left.date > right.date
      }
      return sorted
    }.sorted {
      if $0.needsAttention != $1.needsAttention { return $0.needsAttention }
      if $0.latest != $1.latest { return $0.latest > $1.latest }
      return $0.id < $1.id
    }
  }

  static func needsResponse(_ item: JSONValue, captured: Date?, now: Date) -> Bool {
    if let state = item["state"]?.string, !["pending", "deferred"].contains(state) { return false }
    if let expiry = item["expires_at"]?.integer, expiry > 0 {
      if let captured, let server = item["server_observed_at"]?.integer, server > 0 {
        if TimeInterval(expiry - server) <= max(0, now.timeIntervalSince(captured)) { return false }
      } else if TimeInterval(expiry) <= now.timeIntervalSince1970 {
        return false
      }
    }
    if InboxPartition.isProtectedAlert(item) {
      if let captured, let help = try? HumanHelp(message: item, capturedAt: captured) {
        return help.live(at: now)
      }
      return ["authentication", "permission", "session"].contains(item["kind"]?.string ?? "")
        || item["urgent"]?.boolean == true || item["response_requested"]?.boolean == true
    }
    if InboxPartition.isOperationalRequest(item) {
      return !["completed", "declined", "failed", "cancelled", "expired"].contains(
        item["request"]?["state"]?.string ?? "")
    }
    return item["response_requested"]?.boolean == true || item["urgent"]?.boolean == true
  }
}

enum MessageTimelineItem: Identifiable {
  case room(RoomMessageRecord)
  case delivery(InboxEntry)
  var id: String {
    switch self {
    case .room(let message): message.id
    case .delivery(let entry): entry.id
    }
  }
  var date: Int64 {
    switch self {
    case .room(let message): message.createdAt
    case .delivery(let entry): entry.date
    }
  }

  func contains(_ messageID: String) -> Bool {
    switch self {
    case .room(let message): message.id == messageID
    case .delivery(let entry): entry.contains(messageID)
    }
  }

  static func merge(_ rooms: [RoomMessageRecord], _ deliveries: [InboxEntry]) -> [Self] {
    guard !deliveries.isEmpty else { return rooms.map(Self.room) }
    return (rooms.map(Self.room) + deliveries.map(Self.delivery)).sorted {
      $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date
    }
  }
}
