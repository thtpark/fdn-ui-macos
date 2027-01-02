import Foundation
import XCTest

@testable import FoundationCore
@testable import FoundationUI

private actor LostAcknowledgementCLI: AgentCLI {
  let preview = PreviewCLI()
  private var loseNext: Bool
  private let omitReaders: Bool
  private(set) var operations: [String] = []
  init(loseNext: Bool = true, omitReaders: Bool = false) {
    self.loseNext = loseNext
    self.omitReaders = omitReaders
  }
  func query(_ query: ReadQuery) async throws -> CLIResponse { try await preview.query(query) }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    operations.append(operationID)
    let result = try await preview.mutate(mutation, operationID: operationID)
    if loseNext {
      loseNext = false
      throw CLIFailure(
        code: "unavailable", message: "Fixture lost the accepted response", retryable: true)
    }
    if omitReaders, var record = result.data.object, record["trigger"] == .string("tools") {
      record["trigger"] = .string("schedule")
      record["tools"] = nil
      return CLIResponse(data: .object(record), operationID: result.operationID, warnings: [])
    }
    return CLIResponse(data: result.data, operationID: result.operationID, warnings: [])
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
}

@MainActor
final class AppModelTests: XCTestCase {
  private var temporary: URL!
  override func setUp() async throws { try createFixture() }
  override func tearDown() async throws { try removeFixture() }
  private func createFixture() throws {
    temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationModelTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  private func removeFixture() throws { try FileManager.default.removeItem(at: temporary) }
  private func model(client: (any AgentCLI)? = nil) -> AppModel {
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: temporary.appendingPathComponent("state")), client: client)
    app.setVisible(true)
    return app
  }
  private var directMessage: Mutation {
    Mutation(
      .messageSend,
      body: .object([
        "recipient_id": .string(PreviewIDs.atlas),
        "body": .string("An intentional fixture message"),
        "origin": .string("human"), "kind": .string("direct"), "response_requested": .bool(false),
      ]))
  }

  func testConnectionAndBackgroundFetchingDoNotMarkMessagesRead() async throws {
    let app = model()
    await app.connect()
    await app.load(ReadQuery(.inbox))
    XCTAssertTrue(app.connected)
    XCTAssertTrue(app.manualAvailable)
    XCTAssertFalse(app.messageRecipients.contains { $0.id == app.actor?.id })
    XCTAssertTrue(app.messageRecipients.allSatisfy { $0["active"]?.boolean == true })
    let message = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    let id = try XCTUnwrap(message.id)
    await app.load(ReadQuery(.message, id: id))
    await app.load(ReadQuery(.thread, id: id))
    XCTAssertNil(app.resource(ReadQuery(.message, id: id)).value?["read_at"])
    XCTAssertTrue(app.proposals.isEmpty)
    XCTAssertNil(app.resource(ReadQuery(.provider)).value)
    XCTAssertNil(app.resource(ReadQuery(.inventoryRefresh)).value)
    // Ember owns the paused checklist and has asked Mira for clarification.
    XCTAssertEqual(app.resource(ReadQuery(.tasks, assignee: PreviewIDs.mira)).items.count, 2)
    XCTAssertNil(app.resource(ReadQuery(.tasks, assignee: PreviewIDs.mira)).nextCursor)
    await app.shutdown()
  }

  func testFreshAuthoritativeModeRejectsWriteWithoutCreatingProposal() async throws {
    let transport = PreviewCLI()
    let app = model(client: transport)
    await app.connect()
    _ = try await transport.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Fixture external Founder change")]
        ), revision: 1), operationID: "external_mode")
    do {
      _ = try await app.perform(directMessage)
      XCTFail("Expected fresh ai gate")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    XCTAssertEqual(app.actor?.mode, "ai")
    XCTAssertFalse(app.manualAvailable)
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }

  func testLostAckPersistsAndExactReplayDoesNotDuplicate() async throws {
    let transport = LostAcknowledgementCLI()
    let app = model(client: transport)
    await app.connect()
    let sent = ReadQuery(.messageHistory, folder: "sent", limit: 200)
    let initial = try await transport.query(sent).data["items"]?.array?.count
    do {
      _ = try await app.perform(directMessage)
      XCTFail("Expected an unknown outcome")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let proposal = try XCTUnwrap(app.unresolved.first)
    XCTAssertEqual(proposal.state, .uncertain)
    XCTAssertEqual(proposal.mutation, directMessage)
    let saved = try await app.privateStore.proposals(binding: XCTUnwrap(app.binding))
    XCTAssertEqual(saved.first?.id, proposal.id)
    do {
      _ = try await app.perform(directMessage)
      XCTFail("An uncertain action must not get a replacement operation.")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    let before = try await transport.query(sent).data["items"]?.array?.count
    try await app.replay(proposal)
    let after = try await transport.query(sent).data["items"]?.array?.count
    let operations = await transport.operations
    XCTAssertEqual(before, try XCTUnwrap(initial) + 1)
    XCTAssertEqual(before, after)
    XCTAssertEqual(operations, [proposal.id, proposal.id])
    XCTAssertTrue(app.unresolved.isEmpty)
    XCTAssertEqual(app.proposals.first?.state, .accepted)
    await app.shutdown()
  }

  func testStaleNoteConflictRetainsOriginalBasisAndNoReplacementOperation() async throws {
    let transport = PreviewCLI()
    let app = model(client: transport)
    await app.connect()
    _ = try await transport.mutate(
      Mutation(
        .noteSet,
        body: .object([
          "scope": .string("company"), "content": .string("Newer version"),
          "reason": .string("External edit"),
        ]), revision: 8), operationID: "external_note")
    let mutation = Mutation(
      .noteSet,
      body: .object([
        "scope": .string("company"), "content": .string("Retained old draft"),
        "reason": .string("Reviewed old version"),
      ]), revision: 8)
    do {
      _ = try await app.perform(mutation)
      XCTFail("Expected stale note conflict")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "conflict") }
    XCTAssertTrue(app.proposals.isEmpty)
    XCTAssertEqual(mutation.revision, 8)
    XCTAssertEqual(mutation.body["content"]?.string, "Retained old draft")
    await app.shutdown()
  }

  func testDisplayedIncomingMessageAutomaticallyMarksReadWithoutHandlingOrProviderChecks()
    async throws
  {
    let app = model(client: LostAcknowledgementCLI(loseNext: false))
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let message = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    let id = try XCTUnwrap(message.id)
    await app.acknowledgeDisplayedMessage(message)
    let marked = try XCTUnwrap(app.resource(ReadQuery(.message, id: id)).value)
    XCTAssertGreaterThan(try marked.requiredInteger("read_at"), 0)
    XCTAssertEqual(marked["state"], message["state"])
    XCTAssertEqual(marked["revision"], message["revision"])
    XCTAssertEqual(marked["response_requested"], message["response_requested"])
    await app.acknowledgeDisplayedMessage(message)
    XCTAssertEqual(
      app.proposals.count, 1, "A stale rendered row must not submit another acknowledgement.")
    XCTAssertEqual(app.proposals.first?.mutation.kind, .messageRead)
    XCTAssertNil(app.notice, "Automatic reading must not open a success alert for every message.")
    XCTAssertNil(app.resource(ReadQuery(.provider)).value)
    XCTAssertNil(app.resource(ReadQuery(.inventoryRefresh)).value)
    await app.shutdown()
  }

  func testDisplayedMessagesQueueBehindOneWriterAndEachGetTheirOwnReceipt() async throws {
    let app = model()
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let messages = Array(app.resource(ReadQuery(.inbox)).items.prefix(3))
    XCTAssertEqual(messages.count, 3)
    await withTaskGroup(of: Void.self) { group in
      for message in messages {
        group.addTask { await app.acknowledgeDisplayedMessage(message) }
      }
    }
    XCTAssertEqual(app.proposals.count, messages.count)
    XCTAssertTrue(
      app.proposals.allSatisfy { $0.state == .accepted && $0.mutation.kind == .messageRead })
    for message in messages {
      let id = try XCTUnwrap(message.id)
      XCTAssertGreaterThan(
        app.resource(ReadQuery(.message, id: id)).value?["read_at"]?.integer ?? 0, 0)
    }
    await app.shutdown()
  }

  func testHiddenSentReadAndProtectedMessagesDoNotAutomaticallyAcknowledge() async throws {
    let transport = PreviewCLI()
    let app = model(client: transport)
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let incoming = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    let sentPage = try await transport.query(ReadQuery(.messageHistory, folder: "sent")).data
    let sent = try XCTUnwrap(sentPage["items"]?.array?.first)
    await app.acknowledgeDisplayedMessage(sent)
    var alreadyRead = try XCTUnwrap(incoming.object)
    alreadyRead["read_at"] = .integer(123)
    await app.acknowledgeDisplayedMessage(.object(alreadyRead))
    var protected = try XCTUnwrap(incoming.object)
    protected["kind"] = .string("agent-operation")
    await app.acknowledgeDisplayedMessage(.object(protected))
    protected["kind"] = .string("direct")
    protected["agent_operation"] = .object([:])
    await app.acknowledgeDisplayedMessage(.object(protected))
    app.setVisible(false)
    await app.acknowledgeDisplayedMessage(incoming)
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }

  func testAutomaticReadWorksInAIWithoutAuthorizingPublishingOrChangingMode() async throws {
    let transport = PreviewCLI()
    let app = model(client: transport)
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let incoming = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    _ = try await transport.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Fixture Founder enables AI")]),
        revision: 1), operationID: "external_ai")
    await app.acknowledgeDisplayedMessage(incoming)
    XCTAssertEqual(app.actor?.mode, "ai")
    XCTAssertFalse(app.manualAvailable)
    XCTAssertEqual(app.proposals.count, 1)
    XCTAssertEqual(app.proposals.first?.state, .accepted)
    do {
      _ = try await app.perform(directMessage)
      XCTFail("Read acknowledgement must not authorize human publishing in AI mode.")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    XCTAssertEqual(app.proposals.count, 1)
    await app.shutdown()
  }

  func testAutomaticReadLostAckSurvivesReconnectionWithoutAutomaticReplay() async throws {
    let transport = LostAcknowledgementCLI()
    var app = model(client: transport)
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let incoming = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    await app.acknowledgeDisplayedMessage(incoming)
    let proposal = try XCTUnwrap(app.unresolved.first)
    XCTAssertEqual(proposal.mutation.kind, .messageRead)
    XCTAssertEqual(proposal.state, .uncertain)
    XCTAssertTrue(app.notice?.contains("not automatically retried") == true)
    await app.acknowledgeDisplayedMessage(incoming)
    await app.shutdown()
    app = model(client: transport)
    await app.connect()
    await app.acknowledgeDisplayedMessage(incoming)
    let beforeReplay = await transport.operations
    XCTAssertEqual(beforeReplay, [proposal.id])
    _ = try await transport.preview.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Fixture Founder enables AI")]),
        revision: 1), operationID: "external_ai_before_read_replay")
    try await app.replay(proposal)
    let afterReplay = await transport.operations
    XCTAssertEqual(afterReplay, [proposal.id, proposal.id])
    XCTAssertTrue(app.unresolved.isEmpty)
    XCTAssertEqual(app.actor?.mode, "ai")
    await app.shutdown()
  }

  func testConsecutiveHumanRepliesKeepTheOtherRecipientAndDefaultResponseRequirement() async throws
  {
    let app = model()
    await app.connect()
    await app.load(ReadQuery(.inbox))
    var parent = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    let recipient = try parent.requiredString("sender_id")
    let thread = MessageConversation.rootID(parent)
    for turn in 1...3 {
      let request = EditorRequest(.reply, target: try parent.requiredString("id"), basis: parent)
      var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
      XCTAssertEqual(draft.recipient, recipient)
      XCTAssertNotEqual(draft.recipient, PreviewIDs.mira)
      draft.body = "Consecutive human turn \(turn)"
      if turn == 3 { draft.responseRequested = false }
      let mutation = try draft.mutation(for: request)
      let proposal = try await app.perform(mutation)
      let sent = try XCTUnwrap(proposal.result)
      XCTAssertEqual(sent["recipient_id"]?.string, recipient)
      XCTAssertEqual(sent["sender_id"]?.string, PreviewIDs.mira)
      XCTAssertEqual(sent["reply_to_id"], parent["id"])
      XCTAssertEqual(sent["thread_id"]?.string, thread)
      XCTAssertEqual(sent["response_requested"]?.boolean, turn != 3)
      parent = sent
    }
    await app.shutdown()
  }

  func testExplicitReadIsIndependentFromDisposition() async throws {
    let app = model()
    await app.connect()
    await app.load(ReadQuery(.inbox))
    let message = try XCTUnwrap(app.resource(ReadQuery(.inbox)).items.first)
    let id = try XCTUnwrap(message.id)
    _ = try await app.perform(Mutation(.messageRead, target: id))
    await app.load(ReadQuery(.message, id: id))
    XCTAssertNotNil(app.resource(ReadQuery(.message, id: id)).value?["read_at"]?.integer)
    XCTAssertEqual(app.resource(ReadQuery(.message, id: id)).value?["state"]?.string, "pending")
    await app.shutdown()
  }

  func testManualDraftShapesDefaultsAndReplyReferences() throws {
    let newMessage = EditorRequest(.message)
    var draft = EditorDraft(request: newMessage, actorID: PreviewIDs.mira)
    XCTAssertTrue(draft.responseRequested)
    draft.body = "Hello"
    draft.recipient = PreviewIDs.atlas
    let message = try draft.mutation(for: newMessage)
    XCTAssertEqual(message.body["response_requested"]?.boolean, true)
    XCTAssertEqual(message.body["origin"]?.string, "human")
    XCTAssertEqual(message.body["kind"]?.string, "direct")
    XCTAssertNil(message.body["attachment_ids"], "Omit an empty optional attachment list.")
    draft.responseRequested = false
    XCTAssertEqual(try draft.mutation(for: newMessage).body["response_requested"]?.boolean, false)
    let restored = try JSONDecoder().decode(EditorDraft.self, from: JSONEncoder().encode(draft))
    XCTAssertFalse(
      restored.responseRequested,
      "An existing opt-out draft must not be changed by the new default.")
    let originalMessage = JSONValue.object([
      "id": .string("message_parent"), "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira), "response_requested": .bool(false),
    ])
    let messageReply = EditorRequest(.reply, target: "message_parent", basis: originalMessage)
    var replyDraft = EditorDraft(request: messageReply, actorID: PreviewIDs.mira)
    XCTAssertTrue(
      replyDraft.responseRequested, "A new human reply uses the default, not the parent's opt-out.")
    replyDraft.body = "A new human conversational turn"
    let replyMutation = try replyDraft.mutation(for: messageReply)
    XCTAssertEqual(replyMutation.body["response_requested"]?.boolean, true)
    XCTAssertEqual(replyMutation.body["reply_to_id"]?.string, "message_parent")
    XCTAssertNil(
      replyMutation.body["attachment_ids"], "Unattached replies must work with the deployed CLI.")
    replyDraft.attachmentIDs = ["file_reviewed"]
    let attachedReply = try replyDraft.mutation(for: messageReply)
    XCTAssertEqual(attachedReply.body["attachment_ids"]?.array, [.string("file_reviewed")])
    XCTAssertEqual(attachedReply.body["reply_to_id"]?.string, "message_parent")
    replyDraft.attachmentIDs = []
    XCTAssertNil(try replyDraft.mutation(for: messageReply).body["attachment_ids"])
    let parent: JSONValue = .object([
      "id": .string("entry_parent"), "task_id": .string(PreviewIDs.task), "revision": .integer(2),
    ])
    let reply = EditorRequest(.comment, target: PreviewIDs.task, basis: parent)
    var comment = EditorDraft(request: reply, actorID: PreviewIDs.mira)
    comment.body = "An actual reply"
    XCTAssertEqual(try comment.mutation(for: reply).body["parent_id"]?.string, "entry_parent")
    comment.body = String(repeating: "a", count: 65_536)
    XCTAssertNoThrow(try comment.mutation(for: reply))
    comment.body.append("a")
    XCTAssertThrowsError(try comment.mutation(for: reply))
    XCTAssertFalse(EditorDraft.ordinaryStatuses(from: "completed").contains("done"))
    let task = EditorRequest(.taskCreate)
    var taskDraft = EditorDraft(request: task, actorID: PreviewIDs.mira)
    taskDraft.title = "Clear task"
    taskDraft.project = PreviewIDs.project
    XCTAssertNoThrow(try taskDraft.mutation(for: task))
  }

  func testQuitFlushesCurrentDraftAndDoesNotHidePersistenceFailure() async throws {
    let app = model()
    await app.connect()
    var flushed = false
    app.setDraftFlusher {
      flushed = true
      throw CLIFailure(code: "storage", message: "Fixture disk failure")
    }
    let refused = await app.shutdown()
    XCTAssertFalse(refused)
    XCTAssertTrue(flushed)
    XCTAssertTrue(app.connected)
    XCTAssertTrue(app.notice?.contains("Quit was stopped") == true)
    app.setDraftFlusher(nil)
    let stopped = await app.shutdown()
    XCTAssertTrue(stopped)
    XCTAssertFalse(app.connected)
  }

  func testSubscriptionsRespectSelectedPrivateViewsAndHiddenWindows() async throws {
    let app = model()
    await app.connect()
    app.section = .messages
    let rooms = ReadQuery(.rooms, scope: "group")
    let room = ReadQuery(.room, id: PreviewIDs.groupRoom)
    let roomMsgs = ReadQuery(.roomMessages, id: PreviewIDs.groupRoom)
    app.activeQueries = [rooms, room, roomMsgs]
    let selected = app.requestedSubscriptions()
    XCTAssertTrue(selected.contains(rooms))
    XCTAssertTrue(selected.contains(room))
    XCTAssertTrue(selected.contains(roomMsgs))
    // Sidebar counts still follow all rooms when the list is filtered.
    XCTAssertTrue(selected.contains(ReadQuery(.rooms)))
    XCTAssertFalse(selected.contains(ReadQuery(.roomMessages, id: PreviewIDs.atlasRoom)))
    app.setVisible(false)
    XCTAssertTrue(app.requestedSubscriptions().isEmpty)
    await app.shutdown()
  }

  func testBackRestoresEntityTabAndFiltersAndRespectsEditorCancellation() async throws {
    let app = model()
    await app.connect()
    app.section = .tasks
    app.selectedTaskID = PreviewIDs.task
    app.taskFilters.search = "onboarding"
    app.taskTab = "Comments"
    try await Task.sleep(for: .milliseconds(20))
    app.section = .messages
    app.roomFilter = "group"
    app.selectedRoomID = PreviewIDs.groupRoom
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(app.canGoBack)
    app.goBack()
    XCTAssertEqual(app.section, .tasks)
    XCTAssertEqual(app.selectedTaskID, PreviewIDs.task)
    XCTAssertEqual(app.taskTab, "Comments")
    app.taskTab = "Worklogs"
    try await Task.sleep(for: .milliseconds(20))
    app.goBack()
    XCTAssertEqual(app.taskTab, "Comments")
    XCTAssertEqual(app.taskFilters.search, "onboarding")
    var closeRequests = 0
    app.editor = EditorRequest(.message)
    app.setEditorCancellation { closeRequests += 1 }
    app.goBack()
    XCTAssertEqual(closeRequests, 1)
    XCTAssertEqual(app.section, .tasks)
    app.editor = nil
    app.setEditorCancellation(nil)
    await app.shutdown()
  }

  func testBackWorksBeforeAConnectionIsEstablished() async throws {
    let app = model()
    app.section = .help
    try await Task.sleep(for: .milliseconds(20))
    app.section = .connection
    try await Task.sleep(for: .milliseconds(20))
    app.goBack()
    XCTAssertEqual(app.section, .help)
    app.goBack()
    XCTAssertEqual(app.section, .overview)
    await app.shutdown()
  }

  func testHistoricalPagingRetainsHandledAndSentMessagesWithoutReading() async throws {
    let transport = PreviewCLI()
    let app = model(client: transport)
    await app.connect()
    let received = ReadQuery(.messageHistory, folder: "received", limit: 25)
    await app.load(received)
    await app.load(received, more: true)
    XCTAssertEqual(app.resource(received).items.count, 50)
    let ids = Set(app.resource(received).items.compactMap(\.id))
    await app.load(received, more: true)
    XCTAssertEqual(app.resource(received).items.count, 72)
    XCTAssertNil(app.resource(received).nextCursor)
    XCTAssertEqual(Set(app.resource(received).items.compactMap(\.id)).intersection(ids), ids)
    XCTAssertTrue(app.resource(received).items.contains { $0["state"]?.string == "handled" })
    let sent = ReadQuery(.messageHistory, folder: "sent")
    await app.load(sent)
    XCTAssertEqual(app.resource(sent).items.count, 50)
    await app.load(sent, more: true)
    XCTAssertEqual(app.resource(sent).items.count, 72)
    XCTAssertNil(app.resource(sent).nextCursor)
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }

  func testExpandedPreviewMergesInboxThreadAndDiscussionPages() async throws {
    let preview = PreviewCLI()
    let app = model(client: preview)
    await app.connect()
    let inbox = ReadQuery(.inbox)
    await app.load(inbox)
    XCTAssertEqual(app.resource(inbox).items.count, 50)
    XCTAssertNotNil(app.resource(inbox).nextCursor)
    await app.load(inbox, more: true)
    XCTAssertEqual(app.resource(inbox).items.count, 56)
    XCTAssertEqual(Set(app.resource(inbox).items.compactMap(\.id)).count, 56)
    XCTAssertNil(app.resource(inbox).nextCursor)
    let selected = try XCTUnwrap(app.resource(inbox).items.first)
    let thread = ReadQuery(.threadPage, id: try selected.requiredString("id"))
    await app.load(thread)
    XCTAssertEqual(app.resource(thread).items.count, 50)
    await app.load(thread, more: true)
    XCTAssertEqual(app.resource(thread).items.count, 60)
    XCTAssertNil(app.resource(thread).nextCursor)
    let discussion = ReadQuery(.discussion, id: PreviewIDs.task)
    await app.load(discussion)
    XCTAssertEqual(app.resource(discussion).items.count, 50)
    await app.load(discussion, more: true)
    XCTAssertEqual(app.resource(discussion).items.count, 60)
    XCTAssertEqual(Set(app.resource(discussion).items.compactMap(\.id)).count, 60)
    XCTAssertNil(app.resource(discussion).nextCursor)
    let message = try await preview.query(
      ReadQuery(.message, id: try selected.requiredString("id")))
    XCTAssertNil(message.data["read_at"])
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }

  func testConversationOriginsResolveOutsideMailboxWithoutAcknowledgingMessages() async throws {
    let preview = PreviewCLI()
    let app = model(client: preview)
    await app.connect()
    let received = ReadQuery(.messageHistory, folder: "received")
    await app.load(received)
    let before = app.resource(received).value
    XCTAssertEqual(app.conversations(received).count, 4)
    XCTAssertTrue(app.conversations(received).contains { $0.original == nil })
    await app.loadConversationOrigins(received)
    XCTAssertTrue(app.conversations(received).allSatisfy { $0.original?.id == $0.id })
    XCTAssertEqual(app.resource(received).value, before)
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }

  func testCommentAncestorsResolveAcrossPagesAndRefreshEditedOrigins() async throws {
    let preview = PreviewCLI()
    let app = model(client: preview)
    await app.connect()
    let page = try await preview.query(ReadQuery(.discussion, id: PreviewIDs.task, limit: 200)).data
    let entries = try XCTUnwrap(page["items"]?.array)
    let query = ReadQuery(.discussion, id: PreviewIDs.task)
    app.resource(query).value = .object(["items": .array(Array(entries.suffix(10)))])
    XCTAssertFalse(app.discussion(PreviewIDs.task).missingAncestorIDs.isEmpty)
    await app.loadCommentAncestors(PreviewIDs.task)
    let discussion = app.discussion(PreviewIDs.task)
    XCTAssertTrue(discussion.missingAncestorIDs.isEmpty)
    XCTAssertEqual(discussion.threads.count, 2)
    XCTAssertEqual(discussion.worklogs.count, 5)
    let original = try XCTUnwrap(
      discussion.threads.first { $0.original?["kind"]?.string == "comment" }?.original)
    XCTAssertFalse(app.resource(query).items.contains { $0.id == original.id })
    let id = try original.requiredString("id")
    let edit = Mutation(
      .commentEdit, target: id,
      body: .object(["body": .string("Fresh original comment outside the loaded page.")]),
      revision: try original.requiredInteger("revision"))
    _ = try await preview.mutate(edit, operationID: "external_original_edit")
    await app.loadCommentAncestors(PreviewIDs.task, refresh: true)
    XCTAssertEqual(
      app.discussion(PreviewIDs.task).threads.first { $0.id == id }?.original?["body"],
      edit.body["body"])
    app.editor = EditorRequest(.commentEdit, target: id, basis: original)
    let basis = try await app.inspectBasis(edit)
    XCTAssertEqual(basis?["body"], edit.body["body"])
    XCTAssertEqual(basis?["revision"]?.integer, try original.requiredInteger("revision") + 1)
    XCTAssertTrue(app.proposals.isEmpty)
    app.editor = nil
    await app.shutdown()
  }

  func
    testLiveObservationsSurviveVisibilityTransitionsAndPropagateAcrossListAndDetailWithoutManualRefresh()
    async throws
  {
    let preview = PreviewCLI()
    let app = model(client: preview)
    await app.connect()
    app.section = .tasks
    app.taskFilters.mine = false
    let listQuery = app.taskFilters.query(actorID: app.actor?.id)
    let detailQuery = ReadQuery(.task, id: PreviewIDs.task)
    app.selectedTaskID = PreviewIDs.task
    app.activeQueries = [listQuery, detailQuery]
    await app.load(listQuery)
    await app.load(detailQuery)

    // Simulate rapid window hide/deminiaturize transition that previously raced closingClient with watchTask.
    app.setVisible(false)
    app.setVisible(true)
    for _ in 0..<50 where !app.observingReady {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(app.observingReady)

    // External update on the task updates BOTH the detail view and list view automatically without manual refresh.
    let currentRev = try XCTUnwrap(app.resource(detailQuery).value?["revision"]?.integer)
    _ = try await preview.mutate(
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object([
          "kind": .string("edit"),
          "title": .string("Auto-refreshed live task title"),
          "reason": .string("Verify automatic live UI update"),
        ]),
        revision: currentRev),
      operationID: "external_live_task_update")

    for _ in 0..<50
    where app.resource(detailQuery).value?["title"]?.string != "Auto-refreshed live task title" {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(
      app.resource(detailQuery).value?["title"]?.string, "Auto-refreshed live task title")
    XCTAssertEqual(
      app.resource(listQuery).items.first(where: { $0.id == PreviewIDs.task })?["title"]?.string,
      "Auto-refreshed live task title")

    await app.shutdown()
  }
}

extension AppModelTests {
  func testResponsibilityWithDowngradedReaderReceiptRemainsUnresolved() async throws {
    let transport = LostAcknowledgementCLI(loseNext: false, omitReaders: true)
    let app = model(client: transport)
    await app.connect()
    let create = EditorRequest(.responsibilityCreate)
    var draft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    draft.title = "Monitor capacity"
    draft.body = "Identify shortages."
    draft.assignee = PreviewIDs.atlas
    draft.project = PreviewIDs.project
    draft.responsibility?.trigger = "tools"
    draft.responsibility?.readerNames = "capacity"
    let mutation = try draft.mutation(for: create)
    do {
      _ = try await app.perform(mutation)
      XCTFail("A mismatched receipt cannot confirm the reviewed responsibility.")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "incompatible")
    }
    let proposal = try XCTUnwrap(app.unresolved.first)
    XCTAssertEqual(proposal.state, .uncertain)
    XCTAssertEqual(proposal.mutation, mutation)
    let operations = await transport.operations
    XCTAssertEqual(operations, [proposal.id])
    await app.shutdown()
  }

  func testFounderCanCreateReassignPauseAndResumeWithFreshBasis() async throws {
    let app = model()
    await app.connect()
    app.section = .agents
    let all = ReadQuery(.responsibilities, limit: 25)
    let atlas = ReadQuery(.responsibilities, assignee: PreviewIDs.atlas, limit: 25)
    app.activeQueries = [all, atlas]
    await app.refreshCurrent()
    let original = try XCTUnwrap(app.resource(atlas).items.first)
    let id = try XCTUnwrap(original.id)
    let initial = EditorRequest(
      .responsibilityCreate, basis: .object(["project_id": .string(PreviewIDs.project)]))
    var create = EditorDraft(request: initial, actorID: PreviewIDs.mira)
    create.title = "Assess outstanding reviews"
    create.body = "Check the project for pending review requests."
    create.assignee = PreviewIDs.ember
    _ = try await app.perform(create.mutation(for: initial))
    XCTAssertEqual(app.resource(all).items.count, 2)
    let edit = EditorRequest(.responsibilityEdit, target: id, basis: original)
    var change = EditorDraft(request: edit, actorID: PreviewIDs.mira)
    change.assignee = PreviewIDs.ember
    change.responsibility?.paused = true
    let pause = try change.mutation(for: edit)
    _ = try await app.perform(pause)
    XCTAssertTrue(app.resource(atlas).items.isEmpty)
    let current = try XCTUnwrap(app.resource(all).items.first { $0.id == id })
    XCTAssertEqual(current["paused"], .bool(true))
    XCTAssertEqual(current["history"], original["history"])
    do {
      _ = try await app.perform(pause)
      XCTFail("A stale edit must stop before dispatch.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "conflict")
    }
    let resume = EditorRequest(.responsibilityEdit, target: id, basis: current)
    var next = EditorDraft(request: resume, actorID: PreviewIDs.mira)
    next.responsibility?.paused = false
    _ = try await app.perform(next.mutation(for: resume))
    XCTAssertEqual(app.resource(all).items.first { $0.id == id }?["paused"], .bool(false))
    await app.shutdown()
  }

  func testNonFounderCannotEditResponsibilities() async throws {
    let app = model(client: PreviewCLI(founder: false))
    await app.connect()
    let create = EditorRequest(.responsibilityCreate)
    var draft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    draft.title = "Review the queue"
    draft.body = "Find reviews that are waiting."
    draft.assignee = PreviewIDs.atlas
    draft.project = PreviewIDs.project
    do {
      _ = try await app.perform(draft.mutation(for: create))
      XCTFail("Only Founder can set standing assignments.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "permission-denied")
    }
    XCTAssertTrue(app.proposals.isEmpty)
    await app.shutdown()
  }
}
