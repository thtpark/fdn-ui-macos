import Foundation
import XCTest

@testable import FoundationCore

private actor ReadProbe: AgentCLI {
  private let preview = PreviewCLI()
  private var blocked = true
  private(set) var reads = 0
  private(set) var subscriptions: [Set<ReadQuery>] = []

  func release() { blocked = false }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .room {
      reads += 1
      while blocked { try await Task.sleep(for: .milliseconds(1)) }
    }
    return try await preview.query(query)
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    throw CLIFailure.invalid("Read-only test")
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    subscriptions.append(Set(queries))
  }
  func close() async { await preview.close() }
}

@MainActor
final class ResourceReadTests: XCTestCase {
  private let room = ReadQuery(.room, id: PreviewIDs.atlasRoom)

  private func withModel(_ check: (AppModel, ReadProbe) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let probe = ReadProbe()
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root), client: probe)
    await app.connect()
    XCTAssertTrue(app.connected)
    do {
      try await check(app, probe)
    } catch {
      await probe.release()
      await app.shutdown()
      throw error
    }
    await app.shutdown()
  }

  private func waitFor(_ ready: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await ready()) {
      guard ContinuousClock.now < deadline else {
        throw CLIFailure.invalid("Timed out waiting for preview read")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func testSharedReadSurvivesSnapshotAndOneCancelledConsumer() async throws {
    try await withModel { app, probe in
      let state = app.resource(room)
      let first = Task { await app.load(room) }
      try await waitFor { await probe.reads == 1 }
      state.loading = false  // A live snapshot was installed during the GET.
      let second = Task { await app.load(room) }
      try await waitFor { state.readWaiters.count == 2 }
      first.cancel()
      try await waitFor { state.readWaiters.count == 1 }
      await probe.release()
      await first.value
      await second.value
      let count = await probe.reads
      XCTAssertEqual(count, 1)
      XCTAssertEqual(state.value?.id, room.id)
      XCTAssertNil(state.readTask)
      XCTAssertNil(state.failure)
    }
  }

  func testOverlappingFreshRequestsShareOneFollowUp() async throws {
    try await withModel { app, probe in
      let first = Task { await app.load(room) }
      try await waitFor { await probe.reads == 1 }
      let refresh = Task { await app.load(room, fresh: true) }
      let another = Task { await app.load(room, fresh: true) }
      try await waitFor { app.resource(room).readWaiters.count == 3 }
      await probe.release()
      await first.value
      await refresh.value
      await another.value
      let count = await probe.reads
      XCTAssertEqual(count, 2)
      XCTAssertFalse(app.resource(room).loading)
    }
  }

  func testSubscriptionSetIsStableAcrossReorderingAndRestoredOnReopen() async throws {
    try await withModel { app, probe in
      let rooms = ReadQuery(.rooms)
      app.setVisible(true)
      try await waitFor { await !probe.subscriptions.isEmpty }
      app.section = .messages
      app.activeQueries = [rooms, room]
      try await waitFor { await probe.subscriptions.last?.contains(self.room) == true }
      let initial = await probe.subscriptions
      app.activeQueries = [room, rooms, room]
      await app.load(rooms)
      let unchanged = await probe.subscriptions
      XCTAssertEqual(initial, unchanged)
      app.setVisible(false)
      await app.waitForDisconnect()
      app.setVisible(true)
      try await waitFor { await probe.subscriptions.count > initial.count }
      let restored = await probe.subscriptions
      XCTAssertEqual(initial.last, restored.last)
    }
  }

  func testPageMergePreservesOrderAndIndependentAnonymousRecords() {
    let state = ResourceState()
    let first = ReadQuery(.roomMessages, id: room.id)
    var more = first
    more.cursor = "older"
    let a: JSONValue = .object(["id": .string("a")])
    let b: JSONValue = .object(["id": .string("b")])
    let changed: JSONValue = .object(["id": .string("a"), "revision": .integer(2)])
    let anonymous: JSONValue = .object(["body": .string("anonymous")])
    state.installPage(
      first, value: .object(["items": .array([a, anonymous, b]), "next_cursor": .string("older")]),
      preservePosition: true)
    state.installPage(
      more, value: .object(["items": .array([changed, anonymous])]), preservePosition: true)
    XCTAssertEqual(state.items, [changed, anonymous, b, anonymous])
    XCTAssertNil(state.nextCursor)
    let newest: JSONValue = .object(["id": .string("new")])
    state.installPage(
      first, value: .object(["items": .array([newest, a])]), preservePosition: true)
    XCTAssertEqual(state.items, [newest, changed, anonymous, b, anonymous])
    XCTAssertNil(state.nextCursor)
  }
}
