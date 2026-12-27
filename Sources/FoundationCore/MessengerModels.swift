import CryptoKit
import Foundation

public struct RoomReadReceiptRecord: Hashable, Sendable {
  public let agentID: String
  public let readAt: Int64

  public init(agentID: String, readAt: Int64) {
    self.agentID = agentID
    self.readAt = readAt
  }

  public init(_ value: JSONValue) throws {
    agentID = try value.requiredString("agent_id")
    readAt = try value.requiredInteger("read_at")
  }
}

public struct RoomReplyPreviewRecord: Hashable, Sendable {
  public let id: String
  public let senderID: String
  public let body: String
  public let attachmentCount: Int

  public init(id: String, senderID: String, body: String, attachmentCount: Int = 0) {
    self.id = id
    self.senderID = senderID
    self.body = body
    self.attachmentCount = attachmentCount
  }

  public init(_ value: JSONValue) throws {
    id = try value.requiredString("id")
    senderID = try value.requiredString("sender_id")
    body = value["body"]?.string ?? ""
    attachmentCount = Int(value["attachment_count"]?.integer ?? 0)
  }
}

public struct RoomRecord: Identifiable, Hashable, Sendable {
  public let id: String
  public let kind: String
  public let name: String
  public let projectID: String
  public let memberIDs: [String]
  public let addedMemberIDs: [String]
  public let createdBy: String
  public let createdAt: Int64
  public let updatedAt: Int64
  public let lastMessageAt: Int64
  public let lastMessageID: String
  public let lastMessagePreview: String
  public let lastSenderID: String
  public let revision: Int64
  public let unreadCount: Int
  public let mentionCount: Int
  public let lastReadAt: Int64
  public let raw: JSONValue

  public init(_ value: JSONValue) throws {
    id = try value.requiredString("id")
    kind = try value.requiredString("kind")
    guard ["direct", "group", "project"].contains(kind) else {
      throw CLIFailure.protocolError("Unsupported room kind: \(kind)")
    }
    name = value["name"]?.string ?? ""
    projectID = value["project_id"]?.string ?? ""
    memberIDs = value["member_ids"]?.array?.compactMap(\.string) ?? []
    addedMemberIDs = value["added_member_ids"]?.array?.compactMap(\.string) ?? []
    createdBy = value["created_by"]?.string ?? ""
    createdAt = value["created_at"]?.integer ?? 0
    updatedAt = value["updated_at"]?.integer ?? 0
    lastMessageAt = value["last_message_at"]?.integer ?? 0
    lastMessageID = value["last_message_id"]?.string ?? ""
    lastMessagePreview = value["last_message_preview"]?.string ?? ""
    lastSenderID = value["last_sender_id"]?.string ?? ""
    revision = value["revision"]?.integer ?? 1
    unreadCount = Int(value["unread_count"]?.integer ?? 0)
    mentionCount = Int(value["mention_count"]?.integer ?? 0)
    lastReadAt = value["last_read_at"]?.integer ?? 0
    raw = value
  }

  public static func directRoomID(_ first: String, _ second: String) -> String {
    let pair = first <= second ? "\(first):\(second)" : "\(second):\(first)"
    let digest = SHA256.hash(data: Data(("direct-room:" + pair).utf8))
      .map { String(format: "%02x", $0) }.joined()
    return "room_" + String(digest.prefix(32))
  }

  public static func projectRoomID(_ projectID: String) -> String {
    let digest = SHA256.hash(data: Data(("project-room:" + projectID).utf8))
      .map { String(format: "%02x", $0) }.joined()
    return "room_" + String(digest.prefix(32))
  }

  public func directPeerID(actorID: String?) -> String? {
    guard kind == "direct", let actorID else { return nil }
    return memberIDs.first { $0 != actorID }
  }

  public func displayTitle(actorID: String?, nameFor: (String?) -> String) -> String {
    switch kind {
    case "direct":
      if let peer = directPeerID(actorID: actorID) {
        return nameFor(peer)
      }
      return memberIDs.first.map { nameFor($0) } ?? "Direct Message"
    case "project":
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
      return projectID.isEmpty ? "Project Room" : nameFor(projectID)
    default:
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
      let others = memberIDs.filter { $0 != actorID }.map { nameFor($0) }
      return others.isEmpty ? "Group Chat" : others.joined(separator: ", ")
    }
  }

  public func subtitle(actorID: String?, nameFor: (String?) -> String) -> String {
    switch kind {
    case "direct":
      return "1:1 Direct"
    case "project":
      return "Project room · \(memberIDs.count) members"
    default:
      let names = memberIDs.map { nameFor($0) }
      return "\(memberIDs.count) members · " + names.prefix(4).joined(separator: ", ")
    }
  }

  public var symbol: String {
    switch kind {
    case "direct": "person.fill"
    case "project": "folder.fill"
    default: "person.3.fill"
    }
  }

  public var sortTimestamp: Int64 {
    max(lastMessageAt, updatedAt)
  }
}

public struct RoomMessageRecord: Identifiable, Hashable, Sendable {
  public let id: String
  public let roomID: String
  public let roomKind: String
  public let projectID: String
  public let senderID: String
  public let body: String
  public let origin: String
  public let kind: String
  public let urgent: Bool
  public let responseRequested: Bool
  public let replyToID: String?
  public let replyPreview: RoomReplyPreviewRecord?
  public let mentions: [String]
  public let targetAgentIDs: [String]
  public let attachments: [FileAttachment]
  public let readBy: [RoomReadReceiptRecord]
  public let createdAt: Int64
  public let revision: Int64
  public let raw: JSONValue

  public init(_ value: JSONValue) throws {
    id = try value.requiredString("id")
    roomID = try value.requiredString("room_id")
    roomKind = value["room_kind"]?.string ?? ""
    projectID = value["project_id"]?.string ?? ""
    senderID = try value.requiredString("sender_id")
    body = value["body"]?.string ?? ""
    origin = value["origin"]?.string ?? "human"
    kind = value["kind"]?.string ?? "chat"
    urgent = value["urgent"]?.boolean ?? false
    responseRequested = value["response_requested"]?.boolean ?? false
    let reply = value["reply_to_id"]?.string ?? ""
    replyToID = reply.isEmpty ? nil : reply
    if let previewValue = value["reply_preview"], previewValue != .null {
      replyPreview = try RoomReplyPreviewRecord(previewValue)
    } else {
      replyPreview = nil
    }
    mentions = value["mentions"]?.array?.compactMap(\.string) ?? []
    targetAgentIDs = value["target_agent_ids"]?.array?.compactMap(\.string) ?? []
    attachments = try FileAttachment.references(in: value)
    readBy = try (value["read_by"]?.array ?? []).map(RoomReadReceiptRecord.init)
    createdAt = value["created_at"]?.integer ?? 0
    revision = value["revision"]?.integer ?? 1
    raw = value
  }

  public func isOutgoing(actorID: String?) -> Bool {
    guard let actorID else { return false }
    return senderID == actorID
  }

  public func isReadBy(_ agentID: String) -> Bool {
    readBy.contains { $0.agentID == agentID && $0.readAt > 0 }
  }
}

public struct InboxPartition: Equatable, Sendable {
  public let protectedAlerts: [JSONValue]
  public let ordinaryDeliveries: [JSONValue]
  public let entries: [InboxEntry]

  public init(protectedAlerts: [JSONValue] = [], ordinaryDeliveries: [JSONValue] = []) {
    self.protectedAlerts = protectedAlerts
    self.ordinaryDeliveries = ordinaryDeliveries
    entries = InboxEntry.grouped(protectedAlerts + ordinaryDeliveries)
  }

  public var allItems: [JSONValue] {
    protectedAlerts + ordinaryDeliveries
  }

  public var unreadProtectedCount: Int {
    totalUnreadCount - unreadOrdinaryCount
  }

  public var unreadOrdinaryCount: Int {
    ordinaryDeliveries.filter(Self.isUnread).count
  }

  public var totalUnreadCount: Int {
    entries.filter(\.isUnread).count
  }

  public static func isRuntimeControl(_ message: JSONValue) -> Bool {
    let kind = (message["kind"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if kind == "agent-operation" { return true }
    if let op = message["agent_operation"], op != .null { return true }
    return false
  }

  public static func isRoomMessage(
    _ message: JSONValue, roomMessageIDs: Set<String> = []
  ) -> Bool {
    if let roomID = message["room_id"]?.string?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !roomID.isEmpty
    {
      return true
    }
    if let id = message.id?.trimmingCharacters(in: .whitespacesAndNewlines),
      !id.isEmpty,
      roomMessageIDs.contains(id)
    {
      return true
    }
    return false
  }

  public static func isProtectedAlert(_ message: JSONValue) -> Bool {
    guard !isRuntimeControl(message) else { return false }
    let kind = (message["kind"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let origin = (message["origin"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if [
      "authentication", "authentication-refresh", "authentication-control",
      "permission", "session", "health",
    ].contains(kind) {
      return true
    }
    if origin == "service" {
      return true
    }
    if let help = message["help"], help != .null {
      return true
    }
    if let refresh = message["authentication_refresh"], refresh != .null {
      return true
    }
    if let receipt = message["file_download"], receipt != .null {
      return true
    }
    return false
  }

  public static func isUnread(_ message: JSONValue) -> Bool {
    (message["read_at"]?.integer ?? 0) <= 0
  }

  public static func isAnnouncement(_ message: JSONValue) -> Bool {
    if let announcement = message["announcement"], announcement != .null {
      return true
    }
    return false
  }

  public static func isOperationalRequest(_ message: JSONValue) -> Bool {
    let kind = (message["kind"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if kind == "request" { return true }
    if let req = message["request"], req != .null { return true }
    return false
  }

  // Direct deliveries have their own message IDs and receipts, independent
  // of the one-to-one room. Announcements can also carry kind "direct".
  public static func isDirectDelivery(_ message: JSONValue) -> Bool {
    message["kind"]?.string == "direct" && !isProtectedAlert(message)
      && !isAnnouncement(message) && !isOperationalRequest(message)
      && (message["request_update"] == nil || message["request_update"] == .null)
      && !isRuntimeControl(message) && !isRoomMessage(message)
  }

  public static func categoryTitle(for message: JSONValue) -> String {
    let kind = (message["kind"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if isProtectedAlert(message) {
      switch kind {
      case "authentication", "authentication-refresh", "authentication-control":
        return "Sign-in alert"
      case "permission":
        return "Permission alert"
      case "session":
        return "Session handoff"
      case "health":
        return "Health alert"
      default:
        if let receipt = message["file_download"], receipt != .null {
          return "File receipt"
        }
        return "Service alert"
      }
    }
    if isAnnouncement(message) {
      return "Announcement"
    }
    if isOperationalRequest(message) {
      return "Request"
    }
    if kind == "request-update"
      || (message["request_update"] != nil && message["request_update"] != .null)
    {
      return "Request update"
    }
    return "Direct"
  }

  public static func symbol(for message: JSONValue) -> String {
    let kind = (message["kind"]?.string ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if isProtectedAlert(message) {
      switch kind {
      case "authentication", "authentication-refresh", "authentication-control":
        return "key.fill"
      case "permission":
        return "lock.shield.fill"
      case "session":
        return "rectangle.connected.to.line.below"
      case "health":
        return "bolt.heart.fill"
      default:
        return "exclamationmark.triangle.fill"
      }
    }
    if isAnnouncement(message) {
      return "megaphone.fill"
    }
    if isOperationalRequest(message) {
      return "tray.full.fill"
    }
    if kind == "request-update" {
      return "checkmark.message.fill"
    }
    return "envelope.fill"
  }

  public static func projectID(for message: JSONValue) -> String? {
    let candidates: [String?] = [
      message["announcement"]?["project_id"]?.string,
      message["request"]?["action"]?["project_id"]?.string,
      message["project_id"]?.string,
      message["help"]?["project_id"]?.string,
      message["authentication_refresh"]?["project_id"]?.string,
    ]
    for candidate in candidates {
      if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmed.isEmpty
      {
        return trimmed
      }
    }
    return nil
  }

  public static func taskID(for message: JSONValue) -> String? {
    let candidates: [String?] = [
      message["request"]?["action"]?["task_id"]?.string,
      message["task_id"]?.string,
    ]
    for candidate in candidates {
      if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmed.isEmpty
      {
        return trimmed
      }
    }
    return nil
  }

  public static func headlineAndPreview(
    for message: JSONValue
  ) -> (headline: String?, preview: String) {
    let rawBody = (message["body"]?.string ?? "")
      .replacingOccurrences(
        of: #"!\[([^\]\r\n]*)\]\(foundation-file://file_[0-9a-f]{32}\)"#,
        with: "[$1]",
        options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)

    if rawBody.isEmpty {
      let attachmentCount = message["attachments"]?.array?.count ?? 0
      if attachmentCount == 1,
        let name = message["attachments"]?.array?.first?["name"]?.string,
        !name.isEmpty
      {
        return (nil, "Shared \(name)")
      }
      if attachmentCount > 1 {
        return (nil, "Shared \(attachmentCount) attachments")
      }
      return (nil, "No message text")
    }

    if isAnnouncement(message) {
      let parts = rawBody.components(separatedBy: "\n\n")
      let firstLine =
        parts.first?
        .components(separatedBy: .newlines)
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let remainder = parts.dropFirst()
        .joined(separator: " ")
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      if !firstLine.isEmpty && !remainder.isEmpty {
        return (firstLine, remainder)
      }
    }

    let collapsed =
      rawBody
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return (nil, collapsed)
  }

  public static func partition(
    _ items: [JSONValue], actorID: String?, roomMessageIDs: Set<String> = []
  ) -> InboxPartition {
    let normalizedActor = actorID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var seenIDs = Set<String>()
    var protectedAlerts: [JSONValue] = []
    var ordinaryDeliveries: [JSONValue] = []

    for item in items {
      guard !isRuntimeControl(item) else { continue }
      if let state = item["state"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
        !state.isEmpty, state != "pending"
      {
        continue
      }
      if !normalizedActor.isEmpty,
        let recipient = item["recipient_id"]?.string?
          .trimmingCharacters(in: .whitespacesAndNewlines),
        !recipient.isEmpty,
        recipient != normalizedActor
      {
        continue
      }
      guard !isRoomMessage(item, roomMessageIDs: roomMessageIDs) else { continue }
      guard let id = item.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
        continue
      }
      guard seenIDs.insert(id).inserted else { continue }

      if isProtectedAlert(item) {
        protectedAlerts.append(item)
      } else {
        ordinaryDeliveries.append(item)
      }
    }

    let sortNewestFirst: (JSONValue, JSONValue) -> Bool = { left, right in
      let leftTime = left["created_at"]?.integer ?? 0
      let rightTime = right["created_at"]?.integer ?? 0
      if leftTime != rightTime { return leftTime > rightTime }
      return (left.id ?? "") > (right.id ?? "")
    }

    protectedAlerts.sort(by: sortNewestFirst)
    ordinaryDeliveries.sort(by: sortNewestFirst)

    return InboxPartition(
      protectedAlerts: protectedAlerts,
      ordinaryDeliveries: ordinaryDeliveries)
  }
}
