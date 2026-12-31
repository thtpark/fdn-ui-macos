import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class FoundationHistoryTests: XCTestCase {
  func testCommandAndObserverUseTheSameBounds() throws {
    let query = ReadQuery(
      .serverHistory, cursor: "h1.40.abc", limit: 6, start: "0.3.93",
      end: "0.3.95", view: .releases, search: "0.3.")
    XCTAssertFalse(query.subscribable)
    XCTAssertEqual(
      try query.arguments(),
      [
        "history", "--server", "--from", "0.3.93", "--to", "0.3.95", "--view", "releases",
        "--search", "0.3.", "--limit", "6", "--cursor", "h1.40.abc",
      ])
    let frame = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(query))
    XCTAssertEqual(try ReadQuery(observed: frame), query)
    XCTAssertEqual(try ReadQuery(.foundationHistory).arguments(), ["history", "--limit", "50"])
    XCTAssertEqual(
      try ReadQuery(.foundationHistory, start: "v0.3.94-dev", end: "").arguments(),
      ["history", "--from", "0.3.94", "--limit", "50"])
    for invalid in ["--server", " 0.3.94", "0.3.094", "0.3.94\n", "3.94", "0.3.94\u{0}"] {
      XCTAssertThrowsError(try ReadQuery(.foundationHistory, start: invalid).arguments())
    }
    XCTAssertThrowsError(try ReadQuery(.serverHistory, limit: 101).arguments())
    XCTAssertThrowsError(try ReadQuery(.serverHistory, cursor: "a\n").arguments())
    XCTAssertThrowsError(try ReadQuery(.serverHistory, search: "--server").arguments())
  }

  func testOlderSavedQueriesRoundTripWithoutNewHistoryFields() throws {
    let query = ReadQuery(.tasks, project: "project-id", limit: 25)
    let encoded = try JSONEncoder().encode(query)
    let raw = try JSONDecoder().decode(JSONValue.self, from: encoded)
    XCTAssertNil(raw["search"])
    XCTAssertNil(raw["view"])
    XCTAssertEqual(try JSONDecoder().decode(ReadQuery.self, from: encoded), query)
    XCTAssertEqual(try ReadQuery(observed: raw), query)
  }

  func testOnlyLocalHistoryWorksOfflineAndTheRangeIsExclusiveOfTheStart() async throws {
    let model = AppModel(preview: true)
    let remote = ReadQuery(.serverHistory)
    await model.loadOffline(remote)
    XCTAssertNotNil(model.resource(remote).failure)
    let q = ReadQuery(.foundationHistory, start: "0.3.93", end: "0.3.94")
    let page = try await model.historyPage(q)
    XCTAssertEqual(page.entries.map(\.version), ["0.3.94"])
    XCTAssertTrue(page.entries.first?.migrations?.first?.contains("SQL17") == true)
    XCTAssertTrue(page.partial)
    let empty = try await model.historyPage(
      .init(.foundationHistory, start: "0.3.95", end: "0.3.95"))
    XCTAssertTrue(empty.entries.isEmpty)
    XCTAssertNil(model.resource(q).value)
    await model.connect()
    defer { model.disconnect() }
    let server = try await model.historyPage(remote)
    XCTAssertFalse(server.partial)
    XCTAssertEqual(server.total, 3)
  }

  func testPagersSuggestionsAndOfflineCacheAreBounded() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PrivateStore(root: root)
    let model = AppModel(preview: true, privateStore: store)
    await model.connect()
    let identity = try XCTUnwrap(model.binding)
    let q = ReadQuery(.serverHistory, limit: 2, view: .releases)
    let first = try await model.historyPage(q)
    XCTAssertEqual(first.entries.map(\.version), ["0.3.95", "0.3.94"])
    let next = try await model.historyPage(
      .init(
        .serverHistory,
        cursor: XCTUnwrap(first.nextCursor), limit: 2, view: .releases))
    XCTAssertEqual(next.entries.map(\.version), ["0.3.93"])
    XCTAssertNil(next.nextCursor)
    let matches = try await model.historyPage(.init(.serverHistory, limit: 6, search: "0.3.94"))
    XCTAssertEqual(matches.entries.map(\.version), ["0.3.94"])
    let saved = await model.savedHistory()
    XCTAssertEqual(saved.map(\.report), [next, first], "suggestions should never be cached")
    for limit in 3...17 {
      _ = try await model.historyPage(.init(.serverHistory, limit: limit, view: .impact))
    }
    model.disconnect()
    let offline = AppModel(
      preview: true, settings: model.settings, privateStore: PrivateStore(root: root))
    let pages = await offline.savedHistory()
    XCTAssertEqual(pages.count, 12)
    XCTAssertEqual(pages.first?.report.entries.map(\.version), ["0.3.95", "0.3.94"])
    let other = ConnectionSettings(executable: "/different/agent-cli")
    let different = await store.savedHistory(settings: other, binding: identity)
    XCTAssertTrue(different.isEmpty)
    let newBinding = try IdentityBinding(
      .object([
        "instance_id": .string("another"), "agent_id": .string(identity.agentID),
        "generation": .integer(1),
      ]))
    let scoped = await store.savedHistory(settings: model.settings, binding: newBinding)
    XCTAssertTrue(scoped.isEmpty)
    try await store.bindHistory(settings: model.settings, binding: newBinding)
    let reset = await offline.savedHistory()
    XCTAssertTrue(reset.isEmpty)
  }

  func testRejectIncompleteAndDuplicateEntries() async throws {
    let query = ReadQuery(.foundationHistory)
    let raw = try await PreviewCLI().query(query).data
    XCTAssertThrowsError(try ReadQuery(.foundationHistory, end: "0.3.94").validate(raw))
    XCTAssertThrowsError(try ReadQuery(.foundationHistory, view: .impact).validate(raw))
    XCTAssertThrowsError(try ReadQuery(.foundationHistory, limit: 1).validate(raw))
    var object = try XCTUnwrap(raw.object)
    var entries = try XCTUnwrap(raw["entries"]?.array)
    object["entries"] = .array(Array(entries.dropLast()))
    XCTAssertThrowsError(try query.validate(.object(object)))
    entries.append(try XCTUnwrap(entries.last))
    object["total"] = .integer(4)
    object["entries"] = .array(entries)
    XCTAssertThrowsError(try query.validate(.object(object)))
  }

  #if os(macOS)
    func testOfflineReadUsesConfiguredCLIWithoutStartingAnObserver() async throws {
      let client = LocalCLI(
        settings: .init(executable: "/fixture/agent-cli"), runner: HistoryRunner())
      let q = ReadQuery(.foundationHistory, start: "0.3.94")
      let result = try await client.query(q)
      XCTAssertEqual(try FoundationVersionHistory(data: result.data).entries.count, 1)
      await client.close()
    }
  #endif
}

#if os(macOS)
  private struct HistoryRunner: ProcessRunning {
    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      XCTAssertEqual(
        invocation.arguments,
        [
          "--json", "--non-interactive", "--timeout", "30", "history", "--from", "0.3.94",
          "--limit", "50",
        ])
      XCTAssertTrue(invocation.input.isEmpty)
      let data = try FoundationVersionHistory.preview(.init(.foundationHistory, start: "0.3.94"))
      let envelope = JSONValue.object(["ok": .bool(true), "data": data, "warnings": .array([])])
      return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
    }
  }
#endif
