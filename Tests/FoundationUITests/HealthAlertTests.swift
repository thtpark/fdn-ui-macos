import Foundation
import XCTest

@testable import FoundationCore
@testable import FoundationUI

// Match the deployed server envelope, including a different reason on the second message.
func healthFixture(
  _ index: Int, transition: String? = nil, sender: String = PreviewIDs.atlas,
  recipient: String = PreviewIDs.mira, since: String = "2026-12-26T05:05:05Z",
  reason: String = "reply-overdue", action: String = "Inspect reply scheduling.", task: String? = nil,
  extra: [String: JSONValue] = [:]
) -> JSONValue {
  let active = transition == nil
  let id = String(format: "incident_%032x", index)
  let label = active ? "active incident" : "observed recovery or transition"
  let created: Int64 = 1_798_308_000 + Int64(index * 30 + (active ? 0 : 15))
  let observed = Date(timeIntervalSince1970: Double(created)).ISO8601Format()
  var body = "Foundation server health observation for \(sender): \(label) (\(id)). "
    + "Reason: \(transition ?? reason). Next authorized action: \(action). "
    + "Since \(since); observed \(observed). This is a server-origin observation, "
    + "not a verified AI reply or permission to change work, mode, sign-in or recovery."
  if let task { body += " Current task scope: \(task)." }
  if !active {
    body += " The earlier cause is no longer the current observed condition; "
      + "retained fences and results still require their normal authority."
  }
  let fields: [String: JSONValue] = [
    "id": .string("message_health_\(index)_\(active ? "open" : "transition")"),
    "sender_id": .string(sender), "recipient_id": .string(recipient),
    "origin": .string("service"), "kind": .string("health"), "urgent": .bool(active),
    "response_requested": .bool(false), "created_at": .integer(created),
    "state": .string("pending"), "revision": .integer(1), "body": .string(body),
  ]
  return .object(fields.merging(extra) { _, value in value })
}

final class HealthAlertTests: XCTestCase {
  func testRepeatedOverduePairsBecomeOneEntryAndPreserveEveryOriginalID() throws {
    let notices = (0..<36).flatMap {
      [healthFixture($0), healthFixture($0, transition: "work-prerequisite")]
    }
    let inbox = InboxPartition.partition(notices.reversed() + [notices[0]], actorID: PreviewIDs.mira)
    XCTAssertEqual(inbox.protectedAlerts.count, 72)
    XCTAssertEqual(inbox.entries.count, 1)
    XCTAssertEqual(inbox.unreadProtectedCount, 1)
    XCTAssertEqual(inbox.totalUnreadCount, 1)
    let entry = try XCTUnwrap(inbox.entries.first)
    XCTAssertEqual(entry.records, notices)
    XCTAssertEqual(entry.health?.occurrences, 36)
    XCTAssertEqual(entry.health?.active, false)
    XCTAssertEqual(entry.health?.replySettled, false)
    XCTAssertEqual(entry.date, notices.last?["created_at"]?.integer)
    let lanes = MessageLane.grouped(
      rooms: [], entries: inbox.entries, actorID: PreviewIDs.mira, captured: nil,
      matching: { $0.id == notices[4].id })
    XCTAssertEqual(lanes.first?.unread, 1)
    XCTAssertEqual(lanes.first?.needsAttention, false)
    XCTAssertEqual(lanes.first?.entries.first?.records.count, 72)
    let timeline = MessageTimelineItem.merge([], inbox.entries)
    XCTAssertEqual(timeline.count, 1)
    XCTAssertTrue(timeline[0].contains(try XCTUnwrap(notices[60].id)))
  }

  func testOpeningOnlyReopensAttentionAndSettlementDoesNotImplyAnAIReply() throws {
    let initial = [healthFixture(1), healthFixture(1, transition: "within-phase-deadline")]
    let repeated = initial + [healthFixture(2)]
    let entries = InboxEntry.grouped(repeated)
    XCTAssertEqual(entries.first?.health?.active, true)
    let lanes = MessageLane.grouped(rooms: [], entries: entries, actorID: PreviewIDs.mira, captured: nil)
    XCTAssertEqual(lanes.first?.attentionIDs.count, 1)
    let latest = healthFixture(2, transition: "reply-request-settled")
    let final = InboxEntry.grouped(repeated + [latest])
    XCTAssertEqual(final.first?.health?.replySettled, true)
    XCTAssertEqual(final.first?.health?.active, false)
    XCTAssertEqual(final.first?.id, entries.first?.id)
    XCTAssertEqual(final.first?.id, InboxEntry.grouped([healthFixture(2), latest]).first?.id)
    let lone = InboxEntry.grouped([latest])
    XCTAssertEqual(lone.first?.latest, latest)
    XCTAssertNil(lone.first?.health)
    XCTAssertEqual(lone.first?.isUnread, true)
    XCTAssertFalse(MessageLane.needsResponse(latest, captured: nil, now: Date()))
  }

  func testScopesCausesAndActionableMessagesStaySeparateAndSortDeterministically() {
    let messages = [
      healthFixture(0), healthFixture(1, sender: PreviewIDs.ember),
      healthFixture(2, recipient: PreviewIDs.ember),
      healthFixture(3, since: "2026-12-26T05:05:06Z"), healthFixture(4, reason: "heartbeat-missing"),
      healthFixture(5, action: "New intervention required."), healthFixture(6, task: PreviewIDs.task),
      healthFixture(7, extra: ["help": .object([:])]),
      healthFixture(8, extra: ["kind": .string("permission")]),
      healthFixture(9, extra: ["kind": .string("authentication")]),
      healthFixture(10, extra: ["origin": .string("human"), "kind": .string("direct")]),
      healthFixture(11, extra: ["response_requested": .bool(true)]),
      healthFixture(12, extra: ["body": .string("Unknown health format")]),
      healthFixture(6, transition: "work-prerequisite"),
    ]
    let entries = InboxEntry.grouped(messages)
    XCTAssertEqual(entries.count, messages.count)
    XCTAssertEqual(entries, InboxEntry.grouped(messages.reversed()))
    XCTAssertEqual(entries.map(\.date), entries.map(\.date).sorted(by: >))
    XCTAssertEqual(entries.filter { $0.health != nil }.count, 7)
    XCTAssertEqual(entries.filter { $0.health?.taskID == PreviewIDs.task }.count, 1)
  }

  @MainActor
  func testCachedGroupsInvalidateOnReadPageRoomAndIdentityChanges() throws {
    let state = ResourceState()
    let opening = healthFixture(1)
    let update = healthFixture(1, transition: "work-prerequisite")
    func inbox(_ actorID: String = PreviewIDs.mira, rooms: Set<String> = []) -> InboxPartition {
      state.inboxPartition(actorID: actorID, roomIDs: rooms)
    }
    state.value = .array([update])
    XCTAssertEqual(inbox().unreadProtectedCount, 1)
    state.value = .array([update, opening])
    XCTAssertEqual(inbox().entries.first?.records.count, 2)
    XCTAssertTrue(inbox(PreviewIDs.ember).entries.isEmpty)
    XCTAssertEqual(inbox(rooms: [try XCTUnwrap(opening.id)]).entries.first?.records.count, 1)
    XCTAssertEqual(inbox().entries.first?.records.count, 2)
    let read: [String: JSONValue] = ["read_at": .integer(1_798_309_000)]
    state.value = .array([healthFixture(1, extra: read), update])
    XCTAssertEqual(inbox().totalUnreadCount, 1)
    state.value = .array([healthFixture(1, extra: read),
                          healthFixture(1, transition: "work-prerequisite", extra: read)])
    XCTAssertEqual(inbox().totalUnreadCount, 0)
  }
}
