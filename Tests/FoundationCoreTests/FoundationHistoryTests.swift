import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class FoundationHistoryTests: XCTestCase {
  func testCommandAndObserverUseTheSameBounds() throws {
    let query = ReadQuery(.serverHistory, start: "0.3.93", end: "0.3.95")
    XCTAssertFalse(query.subscribable)
    XCTAssertEqual(
      try query.arguments(), ["history", "--server", "--from", "0.3.93", "--to", "0.3.95"])
    let frame = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(query))
    XCTAssertEqual(try ReadQuery(observed: frame), query)
    XCTAssertEqual(try ReadQuery(.foundationHistory).arguments(), ["history"])
    XCTAssertEqual(
      try ReadQuery(.foundationHistory, start: "v0.3.94-dev", end: "").arguments(),
      ["history", "--from", "0.3.94"])
    for invalid in ["--server", " 0.3.94", "0.3.094", "0.3.94\n", "3.94", "0.3.94\u{0}"] {
      XCTAssertThrowsError(try ReadQuery(.foundationHistory, start: invalid).arguments())
    }
  }

  func testOnlyLocalHistoryWorksOfflineAndTheRangeIsExclusiveOfTheStart() async throws {
    let model = AppModel(preview: true)
    let remote = ReadQuery(.serverHistory)
    await model.loadOffline(remote)
    XCTAssertNotNil(model.resource(remote).failure)
    let local = ReadQuery(.foundationHistory)
    await model.loadOffline(local)
    let raw = try XCTUnwrap(model.resource(local).value)
    try local.validate(raw)
    let report = try FoundationVersionHistory(data: raw)
    let filtered = try report.entries(after: "0.3.93", through: "0.3.94")
    XCTAssertEqual(filtered.map(\.version), ["0.3.94"])
    XCTAssertTrue(filtered.first?.migrations?.first?.contains("SQL17") == true)
    XCTAssertTrue(try report.entries(after: "0.3.95", through: "0.3.95").isEmpty)
    XCTAssertThrowsError(try report.entries(after: "0.3.95", through: "0.3.94"))
    XCTAssertThrowsError(try report.entries(after: "0.3.92", through: ""))
    XCTAssertThrowsError(try ReadQuery(.serverHistory, end: "0.3.94").validate(raw))
    await model.connect()
    defer { model.disconnect() }
    await model.load(remote)
    XCTAssertEqual(model.resource(remote).value, raw)
  }

  func testRejectIncompleteAndDuplicateEntries() async throws {
    let query = ReadQuery(.foundationHistory)
    let raw = try await PreviewCLI().query(query).data
    var object = try XCTUnwrap(raw.object)
    var entries = try XCTUnwrap(raw["entries"]?.array)
    object["entries"] = .array(Array(entries.dropLast()))
    XCTAssertThrowsError(try query.validate(.object(object)))
    entries.append(try XCTUnwrap(entries.last))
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
        ["--json", "--non-interactive", "--timeout", "30", "history", "--from", "0.3.94"])
      XCTAssertTrue(invocation.input.isEmpty)
      let data = try FoundationVersionHistory.preview(start: "0.3.94", end: nil)
      let envelope = JSONValue.object(["ok": .bool(true), "data": data, "warnings": .array([])])
      return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
    }
  }
#endif
