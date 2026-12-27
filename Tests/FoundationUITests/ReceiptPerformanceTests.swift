import Foundation
import XCTest

@testable import FoundationCore

private func fixtureMessage(_ id: String) -> JSONValue {
  .object([
    "id": .string(id), "sender_id": .string(PreviewIDs.atlas),
    "room_id": .string(PreviewIDs.atlasRoom), "kind": .string("chat"),
    "body": .string("Test"), "created_at": .integer(1),
  ])
}

private actor ReceiptProbe: AgentCLI {
  private let preview = PreviewCLI()
  private var blocked = true
  private(set) var reads: [ReadQuery] = []
  private(set) var writes: [Mutation] = []

  func clear() {
    reads.removeAll()
    writes.removeAll()
  }
  func release() { blocked = false }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    reads.append(query)
    return try await preview.query(query)
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    writes.append(mutation)
    guard mutation.kind == .roomMessageRead else { throw CLIFailure.invalid("Unexpected mutation") }
    while blocked { try await Task.sleep(for: .milliseconds(1)) }
    return CLIResponse(
      data: fixtureMessage(mutation.target), operationID: operationID, warnings: [])
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async { await preview.close() }
}

@MainActor
final class ReceiptPerformanceTests: XCTestCase {
  func testVisibleReceiptsLeaveControlsAvailableAndDoNotReloadHistory() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let probe = ReceiptProbe()
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root), client: probe)
    app.setVisible(true)
    await app.connect()
    XCTAssertTrue(app.manualAvailable)
    app.section = .messages
    app.selectedRoomID = PreviewIDs.atlasRoom
    app.activeQueries = [
      ReadQuery(.rooms), app.inboxQuery, ReadQuery(.room, id: PreviewIDs.atlasRoom),
      ReadQuery(.roomMessages, id: PreviewIDs.atlasRoom),
    ]
    for query in app.activeQueries { await app.load(query) }
    await probe.clear()
    let records = try (1...10).map {
      try RoomMessageRecord(fixtureMessage("room_message_" + String(format: "%032d", $0)))
    }
    let first = Task { await app.acknowledgeDisplayedRoomMessage(records[0]) }
    let deadline = ContinuousClock.now + .seconds(3)
    while await probe.writes.isEmpty && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(app.hasActiveBackgroundWork)
    XCTAssertFalse(app.writing)
    XCTAssertTrue(app.manualAvailable)
    await probe.release()
    await first.value
    for message in records.dropFirst() { await app.acknowledgeDisplayedRoomMessage(message) }
    let writes = await probe.writes
    let reads = await probe.reads
    XCTAssertEqual(writes.map(\.target), records.map(\.id))
    XCTAssertEqual(reads.filter { $0.kind == .status }.count, records.count)
    XCTAssertEqual(reads.filter { $0.kind == .identity }.count, records.count)
    XCTAssertEqual(reads.count, 2 * records.count, "History size must not scale the receipt cost")
    XCTAssertFalse(app.hasActiveBackgroundWork)
    await probe.clear()
    for message in records { await app.acknowledgeDisplayedRoomMessage(message) }
    let secondReads = await probe.reads
    let secondWrites = await probe.writes
    XCTAssertTrue(secondReads.isEmpty && secondWrites.isEmpty)
    await app.shutdown()
  }

  func testSessionsHasAPrimaryDestinationAndKeepsMessageCountsLive() async {
    XCTAssertEqual(WorkspaceSection.sessions.primaryDestination, .sessions)
    XCTAssertFalse(WorkspaceSection.sessions.isAccountSection)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root), client: PreviewCLI())
    model.setVisible(true)
    await model.connect()
    model.section = .sessions
    model.activeQueries = []
    let queries = model.requestedSubscriptions()
    XCTAssertTrue(queries.contains(ReadQuery(.rooms)))
    XCTAssertTrue(queries.contains(model.inboxQuery))
    await model.shutdown()
  }
}
