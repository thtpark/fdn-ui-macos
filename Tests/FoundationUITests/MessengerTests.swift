import AppKit
import FoundationMedia
import SwiftUI
import XCTest

@testable import FoundationCore
@testable import FoundationUI

private actor InboxDeliveryFixtureCLI: AgentCLI {
  static let serviceSessionAlertID = "message_10000000000000000000000000000001"
  static let serviceDirectAlertID = "message_10000000000000000000000000000002"
  static let humanAnnouncementID = "message_10000000000000000000000000000003"
  static let aiRequestID = "message_10000000000000000000000000000004"
  static let runtimeControlID = "message_10000000000000000000000000000005"
  static let handledMessageID = "message_10000000000000000000000000000006"
  static let roomLeakedMessageID = "message_10000000000000000000000000000007"
  static let dailyUpdateID = "message_50000000000000000000000000000001"

  let preview = PreviewCLI()
  private var inboxMessages: [String: JSONValue]
  private var orderedIDs: [String]
  private var observers: [UUID: AsyncThrowingStream<ObservationEvent, any Error>.Continuation] = [:]
  private var subscriptions: [ReadQuery] = []
  private var history: [JSONValue] = []
  private(set) var recordedMutations: [(operationID: String, mutation: Mutation)] = []

  init(now: Int64 = Int64(Date().timeIntervalSince1970)) {
    let sessionAlert: JSONValue = .object([
      "id": .string(Self.serviceSessionAlertID),
      "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("service"),
      "kind": .string("session"),
      "urgent": .bool(true),
      "response_requested": .bool(false),
      "state": .string("pending"),
      "created_at": .integer(now - 20),
      "expires_at": .integer(now + 900),
      "server_observed_at": .integer(now),
      "revision": .integer(1),
      "body": .string("AlphaScreenHandoff pending approval."),
      "help": .object([
        "id": .string("help_11111111111111111111111111111111"),
        "mode": .string("vnc"),
        "purpose": .string("authentication"),
        "provider": .string("antigravity"),
        "project_id": .string(PreviewIDs.project),
      ]),
    ])
    let directServiceAlert: JSONValue = .object([
      "id": .string(Self.serviceDirectAlertID),
      "sender_id": .string(PreviewIDs.ember),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("service"),
      "kind": .string("direct"),
      "urgent": .bool(false),
      "response_requested": .bool(false),
      "state": .string("pending"),
      "created_at": .integer(now - 40),
      "revision": .integer(1),
      "body": .string("BravoReceiptCheck verified."),
      "file_download": .object([
        "file_id": .string("file_22222222222222222222222222222222"),
        "name": .string("bundle.tar.gz"),
      ]),
    ])
    let humanAnnouncement: JSONValue = .object([
      "id": .string(Self.humanAnnouncementID),
      "sender_id": .string(PreviewIDs.ember),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("human"),
      "kind": .string("direct"),
      "urgent": .bool(false),
      "response_requested": .bool(false),
      "state": .string("pending"),
      "created_at": .integer(now - 15),
      "revision": .integer(1),
      "body": .string(
        "CharlieFreezeNotice\n\nHold merges until verification finishes."),
      "announcement": .object([
        "id": .string("announcement_33333333333333333333333333333333"),
        "scope": .string("project"),
        "project_id": .string(PreviewIDs.project),
        "project_epoch": .integer(2),
        "kind": .string("notice"),
        "sender_generation": .integer(1),
        "recipient_generation": .integer(1),
      ]),
    ])
    let aiRequest: JSONValue = .object([
      "id": .string(Self.aiRequestID),
      "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("ai"),
      "kind": .string("request"),
      "urgent": .bool(false),
      "response_requested": .bool(true),
      "state": .string("pending"),
      "created_at": .integer(now - 30),
      "revision": .integer(1),
      "body": .string("DeltaStagingRequest needs explicit review."),
      "request": .object([
        "state": .string("queued"),
        "action": .object([
          "kind": .string("review"),
          "project_id": .string(PreviewIDs.project),
          "task_id": .string(PreviewIDs.task),
        ]),
      ]),
    ])
    let runtimeControl: JSONValue = .object([
      "id": .string(Self.runtimeControlID),
      "sender_id": .string(PreviewIDs.mira),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("service"),
      "kind": .string("agent-operation"),
      "state": .string("pending"),
      "created_at": .integer(now - 10),
      "revision": .integer(1),
      "body": .string("InternalRuntimeControl"),
      "agent_operation": .object(["kind": .string("diagnose")]),
    ])
    let handledDelivery: JSONValue = .object([
      "id": .string(Self.handledMessageID),
      "sender_id": .string(PreviewIDs.ember),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("human"),
      "kind": .string("direct"),
      "state": .string("handled"),
      "read_at": .integer(now - 100),
      "created_at": .integer(now - 120),
      "revision": .integer(2),
      "body": .string("AlreadyHandledDelivery"),
    ])
    let roomTaggedMessage: JSONValue = .object([
      "id": .string(Self.roomLeakedMessageID),
      "room_id": .string(PreviewIDs.atlasRoom),
      "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira),
      "origin": .string("ai"),
      "kind": .string("direct"),
      "state": .string("pending"),
      "created_at": .integer(now - 5),
      "revision": .integer(1),
      "body": .string("LeakedRoomTaggedRow"),
    ])

    inboxMessages = [
      Self.serviceSessionAlertID: sessionAlert,
      Self.serviceDirectAlertID: directServiceAlert,
      Self.humanAnnouncementID: humanAnnouncement,
      Self.aiRequestID: aiRequest,
      Self.runtimeControlID: runtimeControl,
      Self.handledMessageID: handledDelivery,
      Self.roomLeakedMessageID: roomTaggedMessage,
    ]
    // Intentionally include duplicates of all 4 active deliveries to verify exact-once deduplication.
    orderedIDs = [
      Self.serviceSessionAlertID,
      Self.humanAnnouncementID,
      Self.aiRequestID,
      Self.serviceDirectAlertID,
      Self.humanAnnouncementID,
      Self.aiRequestID,
      Self.serviceSessionAlertID,
      Self.serviceDirectAlertID,
      Self.runtimeControlID,
      Self.handledMessageID,
      Self.roomLeakedMessageID,
    ]
  }

  func message(_ id: String) -> JSONValue? {
    inboxMessages[id]
  }

  func appendNotice(_ message: JSONValue) {
    guard let id = message.id else { return }
    orderedIDs.append(id)
    inboxMessages[id] = message
  }

  func seedReportAndAlerts() {
    let report: JSONValue = .object([
      "id": .string(Self.dailyUpdateID), "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira), "origin": .string("human"),
      "kind": .string("direct"), "body": .string("Daily team update"),
      "created_at": .integer(259), "state": .string("pending"), "revision": .integer(1),
    ])
    inboxMessages[Self.dailyUpdateID] = report
    history = (1...102).map { i in
      .object([
        "id": .string("message_health_\(i)"), "sender_id": .string(PreviewIDs.atlas),
        "recipient_id": .string(PreviewIDs.mira), "origin": .string("service"),
        "kind": .string("health"), "body": .string("Health alert \(i)"),
        "created_at": .integer(Int64(400 - 2 * i)), "state": .string("pending"),
      ])
    }
    history.insert(report, at: 70)
  }

  func addRecentNotice() {
    history.insert(
      .object([
        "id": .string("message_health_new"), "sender_id": .string(PreviewIDs.atlas),
        "recipient_id": .string(PreviewIDs.mira), "origin": .string("service"),
        "kind": .string("health"), "body": .string("New alert"),
        "created_at": .integer(401), "state": .string("pending"),
      ]), at: 0)
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .inbox, .messageHistory:
      if query.kind == .messageHistory {
        guard query.folder == "received", query.state == "pending" else {
          return try await preview.query(query)
        }
        if !history.isEmpty {
          let start = Int(query.cursor) ?? 0
          let page = Array(history.dropFirst(start).prefix(query.limit))
          let end = start + page.count
          return CLIResponse(
            data: .object([
              "items": .array(page),
              "next_cursor": .string(end < history.count ? String(end) : ""),
            ]), operationID: nil, warnings: [])
        }
      }
      let roomsResponse = try await preview.query(ReadQuery(.rooms))
      var items = orderedIDs.compactMap { inboxMessages[$0] }
      // Also synthesize an entry matching a loaded room's last_message_id without room_id
      // to verify knownRoomMessageIDs deduplication against loaded rooms.
      if let roomLastID = roomsResponse.data.array?.compactMap({ $0["last_message_id"]?.string })
        .first(where: { !$0.isEmpty })
      {
        items.append(
          .object([
            "id": .string(roomLastID),
            "sender_id": .string(PreviewIDs.atlas),
            "recipient_id": .string(PreviewIDs.mira),
            "origin": .string("ai"),
            "kind": .string("direct"),
            "state": .string("pending"),
            "created_at": .integer(Int64(Date().timeIntervalSince1970)),
            "revision": .integer(1),
            "body": .string("DuplicateRoomLastMessage"),
          ]))
      }
      return CLIResponse(
        data: .object(["items": .array(items), "next_cursor": .string("")]),
        operationID: nil,
        warnings: [])
    case .message:
      if let msg = inboxMessages[query.id] {
        return CLIResponse(data: msg, operationID: nil, warnings: [])
      }
      return try await preview.query(query)
    case .rooms:
      let base = try await preview.query(query)
      if var arr = base.data.array, let first = arr.first {
        // Duplicate the first room to verify room list & unread count deduplication.
        arr.append(first)
        return CLIResponse(
          data: .array(arr), operationID: base.operationID, warnings: base.warnings)
      }
      return base
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    recordedMutations.append((operationID, mutation))
    switch mutation.kind {
    case .messageRead:
      if var msg = inboxMessages[mutation.target]?.object {
        if (msg["read_at"]?.integer ?? 0) <= 0 {
          msg["read_at"] = .integer(Int64(Date().timeIntervalSince1970))
        }
        let updated = JSONValue.object(msg)
        inboxMessages[mutation.target] = updated
        await pushSubscribedSnapshots()
        return CLIResponse(data: updated, operationID: operationID, warnings: [])
      }
    case .messageReceipt:
      if var msg = inboxMessages[mutation.target]?.object {
        if msg["request"] != nil && msg["request"] != .null {
          throw CLIFailure(
            code: "permission-denied",
            message: "Operational requests require an explicit request decision.")
        }
        msg["state"] = mutation.body["state"] ?? .string("handled")
        msg["revision"] = .integer((msg["revision"]?.integer ?? 1) + 1)
        let updated = JSONValue.object(msg)
        inboxMessages[mutation.target] = updated
        await pushSubscribedSnapshots()
        return CLIResponse(data: updated, operationID: operationID, warnings: [])
      }
    case .requestReport:
      if var msg = inboxMessages[mutation.target]?.object {
        let nextState = mutation.body["state"]?.string ?? "deferred"
        var req = msg["request"]?.object ?? [:]
        req["state"] = .string(nextState)
        if let reason = mutation.body["reason"] {
          req["reason"] = reason
        }
        msg["request"] = .object(req)
        if ["declined", "completed", "failed"].contains(nextState) {
          msg["state"] = .string("handled")
        }
        msg["revision"] = .integer((msg["revision"]?.integer ?? 1) + 1)
        let updated = JSONValue.object(msg)
        inboxMessages[mutation.target] = updated
        await pushSubscribedSnapshots()
        return CLIResponse(data: updated, operationID: operationID, warnings: [])
      }
    default:
      break
    }
    let response = try await preview.mutate(mutation, operationID: operationID)
    await pushSubscribedSnapshots()
    return response
  }

  private func pushSubscribedSnapshots() async {
    guard !observers.isEmpty else { return }
    for subscribed in subscriptions {
      if let snap = try? await query(subscribed) {
        for continuation in observers.values {
          continuation.yield(.snapshot(subscribed, snap))
        }
      }
    }
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      observers[id] = continuation
      continuation.yield(.connection(true))
      continuation.onTermination = { _ in
        Task { await self.removeObserver(id) }
      }
    }
  }

  private func removeObserver(_ id: UUID) {
    observers.removeValue(forKey: id)
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    subscriptions = queries
    await pushSubscribedSnapshots()
  }

  func close() async {
    for continuation in observers.values {
      continuation.finish()
    }
    observers.removeAll()
    await preview.close()
  }
}

@MainActor
final class MessengerTests: XCTestCase {
  private func makeModel(client: (any AgentCLI)? = nil) -> (AppModel, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationMessengerTests-\(UUID().uuidString)")
    let app = AppModel(preview: true, privateStore: PrivateStore(root: dir), client: client)
    app.setVisible(true)
    return (app, dir)
  }

  private func occurrences(of needle: String, in haystack: String) -> Int {
    guard !needle.isEmpty else { return 0 }
    return haystack.components(separatedBy: needle).count - 1
  }

  private func renderMessagesWindow(
    model: AppModel, width: CGFloat = 1320, height: CGFloat = 920
  ) async throws -> String {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let host = NSHostingView(
      rootView: WorkspaceView(model: model)
        .environment(\.scenePhase, .active)
        .environment(\.colorScheme, .light))
    let window = labelTestWindow(frame: frame, highResolution: true)
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))
    host.layoutSubtreeIfNeeded()
    let text = try nativeLabelText(in: host)
    window.contentView = nil
    return text
  }

  func testContactRowsKeepDistinctDeliveryRoutesAndAttentionWithoutMarkingRead() async throws {
    let fixture = InboxDeliveryFixtureCLI()
    let (app, dir) = makeModel(client: fixture)
    defer { try? FileManager.default.removeItem(at: dir) }
    await app.connect()
    await app.load(ReadQuery(.rooms))
    await app.load(app.inboxQuery)
    let lanes = MessageLane.grouped(
      rooms: app.rooms(), entries: app.inboxPartition().entries, actorID: app.actor?.id,
      captured: app.resource(app.inboxQuery).capturedAt)
    XCTAssertEqual(lanes.count, 4)
    let atlas = try XCTUnwrap(lanes.first { $0.peer == PreviewIDs.atlas })
    let ember = try XCTUnwrap(lanes.first { $0.peer == PreviewIDs.ember })
    XCTAssertEqual(atlas.room?.id, PreviewIDs.atlasRoom)
    XCTAssertEqual(atlas.entries.flatMap(\.records).compactMap(\.id), [
      InboxDeliveryFixtureCLI.serviceSessionAlertID, InboxDeliveryFixtureCLI.aiRequestID,
    ])
    XCTAssertEqual(atlas.attentionIDs.count, 2)
    XCTAssertFalse(ember.needsAttention)
    XCTAssertNil(ember.room)
    XCTAssertEqual(ember.unread, 2)
    XCTAssertTrue(InboxPartition.isProtectedAlert(atlas.entries[0].latest))
    XCTAssertTrue(InboxPartition.isOperationalRequest(atlas.entries[1].latest))
    XCTAssertEqual(lanes.map(\.unread).reduce(0, +), app.totalUnreadMessages())
    let mutations = await fixture.recordedMutations
    XCTAssertTrue(mutations.isEmpty)
    await app.shutdown()
  }

  func testHealthGroupReadOnlyAcknowledgesTheSelectedOriginalsOnce() async throws {
    let fixture = InboxDeliveryFixtureCLI()
    let opening = healthFixture(1)
    let update = healthFixture(1, transition: "work-prerequisite")
    await fixture.appendNotice(opening)
    await fixture.appendNotice(update)
    let (app, dir) = makeModel(client: fixture)
    defer { try? FileManager.default.removeItem(at: dir) }
    await app.connect()
    await app.load(app.inboxQuery)
    let inbox = app.inboxPartition()
    let selected = try XCTUnwrap(inbox.entries.first { $0.health != nil })
    let other = try XCTUnwrap(inbox.entries.first { $0.health == nil })
    XCTAssertEqual(inbox.totalUnreadCount, 5)
    app.markHealthAlertsRead(other)
    app.sceneForeground = false
    app.markHealthAlertsRead(selected)
    let before = await fixture.recordedMutations
    XCTAssertTrue(before.isEmpty)
    app.sceneForeground = true
    await fixture.appendNotice(healthFixture(2))
    await app.load(app.inboxQuery, reset: true)
    app.markHealthAlertsRead(selected)
    app.markHealthAlertsRead(selected)
    for _ in 0..<100 where app.hasActiveBackgroundWork {
      try await Task.sleep(for: .milliseconds(10))
    }
    let mutations = await fixture.recordedMutations.map(\.mutation)
    XCTAssertEqual(mutations.count, 2)
    XCTAssertTrue(mutations.allSatisfy { $0.kind == .messageRead })
    XCTAssertEqual(Set(mutations.map(\.target)), Set([opening, update].compactMap(\.id)))
    XCTAssertEqual(app.inboxPartition().totalUnreadCount, 5)
    await app.shutdown()
  }

  func testDraftsAndPendingSendsStayWithTheOriginalDestination() {
    let state = MessageWorkspaceState()
    let room = state.draft(for: PreviewIDs.atlasRoom)
    let reply = state.draft(for: InboxDeliveryFixtureCLI.aiRequestID)
    room.text = "Team update"
    reply.text = "Private response"
    room.beginSending()
    XCTAssertEqual(room.pending, "Team update")
    XCTAssertNil(reply.pending)
    room.finishSending(error: "Offline")
    XCTAssertEqual(state.draft(for: PreviewIDs.atlasRoom).text, "Team update")
    XCTAssertEqual(room.error, "Offline")
    room.beginSending()
    room.finishSending()
    XCTAssertTrue(room.text.isEmpty)
    XCTAssertNil(room.error)
    XCTAssertEqual(reply.text, "Private response")
    XCTAssertTrue(MessageWorkspaceState().draft(for: PreviewIDs.atlasRoom).text.isEmpty)
  }

  func testExpiredRequestsStopCountingAgainstNeedsYou() {
    let item = JSONValue.object([
      "kind": .string("request"), "state": .string("pending"), "response_requested": .bool(true),
      "expires_at": .integer(107), "server_observed_at": .integer(100),
    ])
    let captured = Date(timeIntervalSince1970: 40_000)
    XCTAssertTrue(MessageLane.needsResponse(item, captured: captured, now: captured))
    XCTAssertFalse(MessageLane.needsResponse(
      item, captured: captured, now: captured.addingTimeInterval(7)))
  }

  func testDirectGroupAndProjectRoomsSendReplyAddMembersAndAcknowledgeRead() async throws {
    let (app, dir) = makeModel()
    defer { try? FileManager.default.removeItem(at: dir) }
    await app.connect()
    await app.load(ReadQuery(.rooms))

    let initialRooms = app.rooms()
    XCTAssertEqual(initialRooms.count, 3)
    XCTAssertTrue(initialRooms.contains { $0.kind == "direct" && $0.id == PreviewIDs.atlasRoom })
    XCTAssertTrue(initialRooms.contains { $0.kind == "group" && $0.id == PreviewIDs.groupRoom })
    XCTAssertTrue(initialRooms.contains { $0.kind == "project" && $0.id == PreviewIDs.projectRoom })

    // 1. Open 1:1 room with Ember
    let emberDirect = try await app.openDirectRoom(with: PreviewIDs.ember)
    XCTAssertEqual(emberDirect.kind, "direct")
    XCTAssertEqual(app.selectedRoomID, emberDirect.id)
    XCTAssertEqual(app.section, .messages)

    // 2. Create a new Group room with Atlas + Ember
    let createdGroup = try await app.perform(
      Mutation(
        .roomCreate,
        body: .object([
          "kind": .string("group"),
          "name": .string("Release Squad"),
          "member_ids": .array([.string(PreviewIDs.atlas), .string(PreviewIDs.ember)]),
        ])),
      notifyOnSuccess: false)
    let groupID = try XCTUnwrap(createdGroup.result?.id)
    await app.load(ReadQuery(.rooms))
    XCTAssertTrue(app.rooms().contains { $0.id == groupID && $0.name == "Release Squad" })

    // 3. Send message and reply to a specific message
    let sent1 = try await app.perform(
      Mutation(
        .roomSend,
        target: groupID,
        body: .object([
          "body": .string("Initial deployment message"),
          "origin": .string("human"),
        ])),
      notifyOnSuccess: false)
    let msg1ID = try XCTUnwrap(sent1.result?.id)

    let sentReply = try await app.perform(
      Mutation(
        .roomSend,
        target: groupID,
        body: .object([
          "body": .string("@Atlas following up on the initial message"),
          "origin": .string("human"),
          "reply_to_id": .string(msg1ID),
        ])),
      notifyOnSuccess: false)
    let replyRecord = try RoomMessageRecord(XCTUnwrap(sentReply.result))
    XCTAssertEqual(replyRecord.replyToID, msg1ID)
    XCTAssertEqual(replyRecord.replyPreview?.id, msg1ID)
    XCTAssertEqual(replyRecord.replyPreview?.body, "Initial deployment message")

    // 4. Displayed incoming room message triggers read acknowledgement
    await app.load(ReadQuery(.roomMessages, id: PreviewIDs.atlasRoom))
    let incoming = try XCTUnwrap(
      app.roomMessages(PreviewIDs.atlasRoom).first { $0.senderID != PreviewIDs.mira })
    XCTAssertFalse(incoming.isReadBy(PreviewIDs.mira))
    await app.acknowledgeDisplayedRoomMessage(incoming)
    let updatedMsg = try XCTUnwrap(app.resource(ReadQuery(.roomMessage, id: incoming.id)).value)
    let parsedUpdated = try RoomMessageRecord(updatedMsg)
    XCTAssertTrue(parsedUpdated.isReadBy(PreviewIDs.mira))

    await app.shutdown()
  }

  func testNewestPrivateUpdateAndPagedAlertsStaySeparateWithoutAutomaticRead() async throws {
    let fixture = InboxDeliveryFixtureCLI()
    await fixture.seedReportAndAlerts()
    let (app, dir) = makeModel(client: fixture)
    defer { try? FileManager.default.removeItem(at: dir) }
    await app.connect()
    app.section = .messages
    let query = app.inboxQuery
    XCTAssertEqual(query.kind, .messageHistory)
    XCTAssertEqual(query.folder, "received")
    XCTAssertEqual(query.state, "pending")
    XCTAssertEqual(query.limit, 100)
    app.activeQueries = [query]
    XCTAssertTrue(app.requestedSubscriptions().contains(query))
    await app.refreshCurrent()
    XCTAssertEqual(app.resource(query).items.count, 100)
    XCTAssertEqual(
      app.resource(query).items.dropFirst(70).first?.id, InboxDeliveryFixtureCLI.dailyUpdateID)
    let incoming = app.inboxPartition()
    XCTAssertEqual(
      incoming.ordinaryDeliveries.compactMap(\.id), [InboxDeliveryFixtureCLI.dailyUpdateID])
    let report = try XCTUnwrap(incoming.ordinaryDeliveries.first)
    XCTAssertTrue(InboxPartition.isDirectDelivery(report))
    XCTAssertFalse(incoming.protectedAlerts.contains(where: InboxPartition.isDirectDelivery))
    XCTAssertNotNil(app.resource(query).nextCursor)
    await app.load(query, more: true)
    XCTAssertEqual(app.inboxPartition().protectedAlerts.count, 102)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 103)
    XCTAssertNil(app.resource(query).nextCursor)
    await app.load(ReadQuery(.message, id: InboxDeliveryFixtureCLI.dailyUpdateID))
    XCTAssertEqual(app.totalUnreadInboxMessages(), 103)
    await fixture.addRecentNotice()
    await app.refreshCurrent()
    XCTAssertEqual(
      app.inboxPartition().ordinaryDeliveries.compactMap(\.id),
      [InboxDeliveryFixtureCLI.dailyUpdateID])
    XCTAssertEqual(app.inboxPartition().protectedAlerts.first?.id, "message_health_new")
    let mutations = await fixture.recordedMutations
    XCTAssertTrue(mutations.isEmpty)
    await app.shutdown()
  }

  func
    testMessagesDisplaysTwoServiceAlertsHumanAnnouncementAndAIRequestOnceWithReadReconnectRoomDeduplicationAndUnchangedProtectedControls()
    async throws
  {
    let fixture = InboxDeliveryFixtureCLI()
    let (app, dir) = makeModel(client: fixture)
    defer { try? FileManager.default.removeItem(at: dir) }

    await app.connect()
    app.section = .messages
    await app.load(ReadQuery(.rooms))
    await app.load(app.inboxQuery)

    // 1. Room deduplication + exact-once inbox partitioning across service alerts and ordinary deliveries.
    let rooms = app.rooms()
    XCTAssertEqual(
      rooms.count, 3,
      "Duplicate room entries in ReadQuery(.rooms) must deduplicate in the sidebar and unread badge."
    )
    let roomUnreadInitial = app.totalUnreadRoomMessages()
    XCTAssertGreaterThan(roomUnreadInitial, 0)

    let partitionBefore = app.inboxPartition()
    XCTAssertFalse(partitionBefore.allItems.contains(where: InboxPartition.isDirectDelivery))
    XCTAssertEqual(
      partitionBefore.protectedAlerts.compactMap(\.id),
      [
        InboxDeliveryFixtureCLI.serviceSessionAlertID,
        InboxDeliveryFixtureCLI.serviceDirectAlertID,
      ],
      "Both service alerts must appear once in protectedAlerts sorted newest first."
    )
    XCTAssertEqual(
      partitionBefore.ordinaryDeliveries.compactMap(\.id),
      [
        InboxDeliveryFixtureCLI.humanAnnouncementID,
        InboxDeliveryFixtureCLI.aiRequestID,
      ],
      "The human announcement and AI operational request must appear once in ordinaryDeliveries."
    )

    // 2. Unread counts before read, and native Messages sidebar render without auto-reading or implicit decisions.
    XCTAssertEqual(partitionBefore.unreadProtectedCount, 2)
    XCTAssertEqual(partitionBefore.unreadOrdinaryCount, 2)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 4)
    XCTAssertEqual(app.totalUnreadMessages(), roomUnreadInitial + 4)

    let sidebarOCR = try await renderMessagesWindow(model: app)
    XCTAssertTrue(sidebarOCR.contains("Agent alerts"), sidebarOCR)
    XCTAssertTrue(sidebarOCR.contains("Announcements"), sidebarOCR)
    for uniqueMarker in [
      "AlphaScreenHandoff",
      "BravoReceiptCheck",
      "CharlieFreezeNotice",
      "DeltaStagingRequest",
    ] {
      XCTAssertEqual(
        occurrences(of: uniqueMarker, in: sidebarOCR), 1,
        "Expected \(uniqueMarker) to render exactly once in Messages sidebar, got: \(sidebarOCR)")
    }
    for excludedMarker in [
      "InternalRuntimeControl",
      "AlreadyHandledDelivery",
      "LeakedRoomTaggedRow",
      "DuplicateRoomLastMessage",
    ] {
      XCTAssertFalse(
        sidebarOCR.contains(excludedMarker),
        "Excluded/room-deduplicated item \(excludedMarker) must not render in inbox sections.")
    }

    let mutationsAfterSidebarMount = await fixture.recordedMutations
    XCTAssertTrue(
      mutationsAfterSidebarMount.isEmpty,
      "Rendering the Messages sidebar must not implicitly mark items read or submit request decisions."
    )
    XCTAssertEqual(app.totalUnreadInboxMessages(), 4)

    // 3. Select the AI operational request: verify ordinary detail pane (not protected handoff),
    //    automatic read acknowledgement on visible MessageContent, and ZERO implicit request decisions.
    app.selectedRoomID = nil
    app.selectedMessageID = InboxDeliveryFixtureCLI.aiRequestID
    await app.load(ReadQuery(.message, id: InboxDeliveryFixtureCLI.aiRequestID))

    let requestDetailOCR = try await renderMessagesWindow(model: app)
    for _ in 0..<80 {
      if !app.writing,
        app.proposals.contains(where: {
          $0.mutation.kind == .messageRead
            && $0.mutation.target == InboxDeliveryFixtureCLI.aiRequestID
            && $0.state == .accepted
        })
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }

    XCTAssertTrue(requestDetailOCR.contains("Reply"), requestDetailOCR)
    XCTAssertTrue(requestDetailOCR.contains("Report request state"), requestDetailOCR)
    XCTAssertTrue(requestDetailOCR.contains("Project room"), requestDetailOCR)
    XCTAssertTrue(requestDetailOCR.contains("1:1 chat"), requestDetailOCR)
    XCTAssertTrue(requestDetailOCR.contains("queued"), requestDetailOCR)
    XCTAssertFalse(
      requestDetailOCR.contains("Handle"),
      "Operational requests must use Report request state instead of Handle / defer.")
    XCTAssertFalse(
      requestDetailOCR.contains("Open screen session"),
      "Ordinary AI request must not render protected screen-session handoff controls.")
    XCTAssertFalse(
      requestDetailOCR.contains("Help Atlas"),
      "Ordinary AI request must not be treated as a protected agent-help handoff.")
    XCTAssertNil(app.humanHelp)
    XCTAssertNil(app.sharingHelp)

    let mutationsAfterRequestView = await fixture.recordedMutations
    XCTAssertEqual(mutationsAfterRequestView.map(\.mutation.kind), [.messageRead])
    XCTAssertEqual(
      mutationsAfterRequestView.first?.mutation.target, InboxDeliveryFixtureCLI.aiRequestID)
    let rawStoredRequest = await fixture.message(InboxDeliveryFixtureCLI.aiRequestID)
    let storedRequest = try XCTUnwrap(rawStoredRequest)
    XCTAssertGreaterThan(storedRequest["read_at"]?.integer ?? 0, 0)
    XCTAssertEqual(storedRequest["state"]?.string, "pending")
    XCTAssertEqual(storedRequest["request"]?["state"]?.string, "queued")
    XCTAssertEqual(storedRequest["revision"]?.integer, 1)

    XCTAssertEqual(app.inboxPartition().unreadOrdinaryCount, 1)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 3)
    XCTAssertEqual(app.totalUnreadMessages(), roomUnreadInitial + 3)

    // 4. Select the human announcement: verify announcement metadata, ordinary controls, and unread decrement.
    app.selectedMessageID = InboxDeliveryFixtureCLI.humanAnnouncementID
    await app.load(ReadQuery(.message, id: InboxDeliveryFixtureCLI.humanAnnouncementID))
    let announcementOCR = try await renderMessagesWindow(model: app)
    for _ in 0..<80 {
      if !app.writing,
        app.proposals.contains(where: {
          $0.mutation.kind == .messageRead
            && $0.mutation.target == InboxDeliveryFixtureCLI.humanAnnouncementID
            && $0.state == .accepted
        })
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(announcementOCR.contains("Announcement"), announcementOCR)
    XCTAssertTrue(announcementOCR.contains("scope: project"), announcementOCR)
    XCTAssertTrue(announcementOCR.contains("Project room"), announcementOCR)
    XCTAssertTrue(announcementOCR.contains("Reply"), announcementOCR)
    XCTAssertTrue(announcementOCR.contains("Handle"), announcementOCR)
    XCTAssertTrue(announcementOCR.contains("defer"), announcementOCR)
    XCTAssertFalse(announcementOCR.contains("Report request state"), announcementOCR)
    XCTAssertFalse(
      announcementOCR.contains("Help Ember"),
      "Human project announcement must not render protected agent-help controls.")

    XCTAssertEqual(app.inboxPartition().unreadOrdinaryCount, 0)
    XCTAssertEqual(app.inboxPartition().unreadProtectedCount, 2)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 2)

    // 5. Select the session service alert (protected fixture #1): verify existing help controls remain
    //    and NO ordinary receipt, reply, request-report, or room/read controls appear.
    app.selectedMessageID = InboxDeliveryFixtureCLI.serviceSessionAlertID
    await app.load(ReadQuery(.message, id: InboxDeliveryFixtureCLI.serviceSessionAlertID))
    let protectedOCR = try await renderMessagesWindow(model: app)
    for _ in 0..<80 {
      if !app.writing,
        app.proposals.contains(where: {
          $0.mutation.kind == .messageRead
            && $0.mutation.target == InboxDeliveryFixtureCLI.serviceSessionAlertID
            && $0.state == .accepted
        })
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(
      protectedOCR.contains("Open screen session"),
      "Protected session handoff must keep its live Open screen session control: \(protectedOCR)")
    XCTAssertTrue(
      protectedOCR.contains("Help Atlas"),
      "Protected service alert from a worker must keep its Founder Help menu: \(protectedOCR)")
    for forbiddenOrdinaryControl in [
      "Handle / defer",
      "Handle",
      "defer",
      "Reply",
      "Report request state",
      "Mark read",
      "Project room",
      "1:1 chat",
    ] {
      XCTAssertFalse(
        protectedOCR.contains(forbiddenOrdinaryControl),
        "Protected session alert must not render ordinary control '\(forbiddenOrdinaryControl)': \(protectedOCR)"
      )
    }

    let sessionAlertRecord = try XCTUnwrap(
      app.inboxPartition().protectedAlerts.first {
        $0.id == InboxDeliveryFixtureCLI.serviceSessionAlertID
      })
    await app.beginHumanHelp(sessionAlertRecord)
    XCTAssertEqual(app.humanHelp?.id, InboxDeliveryFixtureCLI.serviceSessionAlertID)
    XCTAssertEqual(app.humanHelp?.mode, "vnc")
    app.humanHelp = nil

    // Now 3 of 4 inbox items are read (only serviceDirectAlertID remains unread).
    XCTAssertEqual(app.inboxPartition().unreadProtectedCount, 1)
    XCTAssertEqual(app.inboxPartition().unreadOrdinaryCount, 0)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 1)
    XCTAssertEqual(app.totalUnreadMessages(), roomUnreadInitial + 1)

    // Clear unread room messages too so post-reconnect badge isolates remaining unread inbox count.
    for room in app.rooms() where room.unreadCount > 0 {
      _ = try await app.perform(Mutation(.roomRead, target: room.id), notifyOnSuccess: false)
    }
    XCTAssertEqual(app.totalUnreadRoomMessages(), 0)
    XCTAssertEqual(app.totalUnreadMessages(), 1)

    // 6. Disconnect and reconnect (plus cold-relaunch check): verify pending items remain visible once
    //    each, unread count stays 1, room count stays deduplicated at 3, and no request decision occurred.
    app.disconnect()
    XCTAssertFalse(app.connected)
    XCTAssertEqual(app.totalUnreadMessages(), 0)

    await app.connect()
    app.section = .messages
    let reconnectedOCR = try await renderMessagesWindow(model: app)
    for uniqueMarker in [
      "AlphaScreenHandoff",
      "BravoReceiptCheck",
      "CharlieFreezeNotice",
      "DeltaStagingRequest",
    ] {
      XCTAssertEqual(
        occurrences(of: uniqueMarker, in: reconnectedOCR), 1,
        "After reconnect, \(uniqueMarker) must still render exactly once.")
    }
    XCTAssertEqual(app.rooms().count, 3)
    XCTAssertEqual(app.inboxPartition().protectedAlerts.count, 2)
    XCTAssertEqual(app.inboxPartition().ordinaryDeliveries.count, 2)
    XCTAssertEqual(app.inboxPartition().unreadProtectedCount, 1)
    XCTAssertEqual(app.inboxPartition().unreadOrdinaryCount, 0)
    XCTAssertEqual(app.totalUnreadInboxMessages(), 1)
    XCTAssertEqual(app.totalUnreadRoomMessages(), 0)
    XCTAssertEqual(app.totalUnreadMessages(), 1)

    let allMutations = await fixture.recordedMutations.map(\.mutation.kind)
    XCTAssertFalse(
      allMutations.contains(.requestReport),
      "Reading, rendering, and reconnecting must never submit an implicit request decision.")
    XCTAssertFalse(
      allMutations.contains(.messageReceipt),
      "Reading, rendering, and reconnecting must never implicitly mark inbox deliveries handled.")
    let rawFinalRequest = await fixture.message(InboxDeliveryFixtureCLI.aiRequestID)
    let finalRequest = try XCTUnwrap(rawFinalRequest)
    XCTAssertEqual(finalRequest["state"]?.string, "pending")
    XCTAssertEqual(finalRequest["request"]?["state"]?.string, "queued")

    await app.shutdown()

    // 7. Cold relaunch with a fresh AppModel against the same fixture transport preserves exact unread
    //    and pending states, verifies the second service alert (kind: "direct", origin: "service")
    //    retains only its existing Help control with zero ordinary receipt/reply/request-report actions,
    //    and confirms room navigation reuses canonical rooms without duplicates or stale inbox selection.
    let (relaunched, relaunchedDir) = makeModel(client: fixture)
    defer { try? FileManager.default.removeItem(at: relaunchedDir) }
    await relaunched.connect()
    relaunched.section = .messages
    XCTAssertEqual(relaunched.inboxPartition().protectedAlerts.count, 2)
    XCTAssertEqual(relaunched.inboxPartition().ordinaryDeliveries.count, 2)
    XCTAssertEqual(relaunched.totalUnreadInboxMessages(), 1)
    XCTAssertEqual(relaunched.totalUnreadRoomMessages(), 0)
    XCTAssertEqual(relaunched.totalUnreadMessages(), 1)

    // 8. Select the direct file-receipt service alert (protected fixture #2): verify Help Ember remains,
    //    no fabricated screen-session button appears, no ordinary receipt/reply/request-report controls
    //    appear, and unread count decrements to 0 after visible display.
    relaunched.selectedRoomID = nil
    relaunched.selectedMessageID = InboxDeliveryFixtureCLI.serviceDirectAlertID
    await relaunched.load(ReadQuery(.message, id: InboxDeliveryFixtureCLI.serviceDirectAlertID))
    let directProtectedOCR = try await renderMessagesWindow(model: relaunched)
    for _ in 0..<80 {
      if !relaunched.writing,
        relaunched.proposals.contains(where: {
          $0.mutation.kind == .messageRead
            && $0.mutation.target == InboxDeliveryFixtureCLI.serviceDirectAlertID
            && $0.state == .accepted
        })
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }

    XCTAssertTrue(
      directProtectedOCR.contains("BravoReceiptCheck"),
      "Second service alert body must render in detail pane: \(directProtectedOCR)")
    XCTAssertTrue(
      directProtectedOCR.contains("Help Ember"),
      "Direct service alert from Ember must retain its existing Help Ember menu: \(directProtectedOCR)"
    )
    XCTAssertFalse(
      directProtectedOCR.contains("Open screen session"),
      "Service receipt alert without a help session payload must not fabricate a screen session button."
    )
    for forbiddenOrdinaryControl in [
      "Handle / defer",
      "Handle",
      "defer",
      "Reply",
      "Report request state",
      "Mark read",
      "Project room",
      "1:1 chat",
    ] {
      XCTAssertFalse(
        directProtectedOCR.contains(forbiddenOrdinaryControl),
        "Protected direct service alert must not render ordinary control '\(forbiddenOrdinaryControl)': \(directProtectedOCR)"
      )
    }

    XCTAssertEqual(relaunched.inboxPartition().unreadProtectedCount, 0)
    XCTAssertEqual(relaunched.inboxPartition().unreadOrdinaryCount, 0)
    XCTAssertEqual(relaunched.totalUnreadInboxMessages(), 0)
    XCTAssertEqual(relaunched.totalUnreadMessages(), 0)

    let rawSessionAlert = await fixture.message(InboxDeliveryFixtureCLI.serviceSessionAlertID)
    let rawDirectAlert = await fixture.message(InboxDeliveryFixtureCLI.serviceDirectAlertID)
    XCTAssertEqual(rawSessionAlert?["state"]?.string, "pending")
    XCTAssertEqual(rawDirectAlert?["state"]?.string, "pending")

    relaunched.selectedMessageID = InboxDeliveryFixtureCLI.humanAnnouncementID
    relaunched.openProjectRoom(projectID: PreviewIDs.project)
    XCTAssertNil(relaunched.selectedMessageID)
    XCTAssertEqual(relaunched.selectedRoomID, PreviewIDs.projectRoom)

    relaunched.selectedMessageID = InboxDeliveryFixtureCLI.aiRequestID
    let directRoom = try await relaunched.openDirectRoom(with: PreviewIDs.atlas)
    XCTAssertNil(relaunched.selectedMessageID)
    XCTAssertEqual(directRoom.id, PreviewIDs.atlasRoom)
    await relaunched.load(ReadQuery(.rooms))
    XCTAssertEqual(relaunched.rooms().count, 3)

    let postRelaunchMutations = await fixture.recordedMutations.map(\.mutation.kind)
    XCTAssertFalse(postRelaunchMutations.contains(.requestReport))
    XCTAssertFalse(postRelaunchMutations.contains(.messageReceipt))

    await relaunched.shutdown()
  }
}
