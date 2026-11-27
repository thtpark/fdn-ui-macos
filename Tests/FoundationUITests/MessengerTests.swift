import FoundationMedia
import XCTest

@testable import FoundationCore
@testable import FoundationUI

@MainActor
final class MessengerTests: XCTestCase {
  private func makeModel() -> (AppModel, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationMessengerTests-\(UUID().uuidString)")
    let app = AppModel(preview: true, privateStore: PrivateStore(root: dir))
    app.setVisible(true)
    return (app, dir)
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
}
