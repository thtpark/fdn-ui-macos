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
