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
  var deliveries: [JSONValue] = []
  var attentionIDs = Set<String>()
  var needsAttention: Bool { !attentionIDs.isEmpty || (room?.mentionCount ?? 0) > 0 }
  var unread: Int { (room?.unreadCount ?? 0) + deliveries.filter(InboxPartition.isUnread).count }
  var latest: Int64 {
    max(room?.sortTimestamp ?? 0, deliveries.map { $0["created_at"]?.integer ?? 0 }.max() ?? 0)
  }

  static func grouped(
    rooms: [RoomRecord], deliveries: [JSONValue], actorID: String?, captured: Date?,
    now: Date = Date()
  ) -> [MessageLane] {
    var rows: [String: MessageLane] = [:]
    for room in rooms {
      let peer = room.directPeerID(actorID: actorID)
      let key = peer ?? room.id
      rows[key] = MessageLane(id: key, peer: peer, room: room)
    }
    for item in deliveries {
      guard let id = item.id else { continue }
      let peer = MessageConversation.otherParty(item, actorID: actorID)
      let key = peer ?? id
      if rows[key] == nil { rows[key] = MessageLane(id: key, peer: peer) }
      rows[key]?.deliveries.append(item)
      if needsResponse(item, captured: captured, now: now) { rows[key]?.attentionIDs.insert(id) }
    }
    return rows.values.map { lane in
      var sorted = lane
      sorted.deliveries.sort { left, right in
        let a = lane.attentionIDs.contains(left.id ?? "")
        let b = lane.attentionIDs.contains(right.id ?? "")
        if a != b { return a }
        if a {
          let leftExpiry = left["expires_at"]?.integer ?? 0
          let rightExpiry = right["expires_at"]?.integer ?? 0
          let x = leftExpiry > 0 ? leftExpiry : Int64.max
          let y = rightExpiry > 0 ? rightExpiry : Int64.max
          if x != y { return x < y }
        }
        let x = left["created_at"]?.integer ?? 0
        let y = right["created_at"]?.integer ?? 0
        return x == y ? (left.id ?? "") < (right.id ?? "") : x > y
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
  case delivery(JSONValue)
  var id: String {
    switch self {
    case .room(let message): message.id
    case .delivery(let message): message.id ?? ""
    }
  }
  var date: Int64 {
    switch self {
    case .room(let message): message.createdAt
    case .delivery(let message): message["created_at"]?.integer ?? 0
    }
  }

  static func merge(_ rooms: [RoomMessageRecord], _ deliveries: [JSONValue]) -> [Self] {
    guard !deliveries.isEmpty else { return rooms.map(Self.room) }
    return (rooms.map(Self.room) + deliveries.map(Self.delivery)).sorted {
      $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date
    }
  }
}
