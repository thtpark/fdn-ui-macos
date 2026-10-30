import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ObserverSessionTests: XCTestCase {
  func testActualGoObserverDuplexReadsSubscriptionsAndShutdown() async throws {
    guard let executable = ProcessInfo.processInfo.environment["FOUNDATION_OBSERVER_FIXTURE"] else {
      if ProcessInfo.processInfo.environment["FOUNDATION_REQUIRE_CONTRACT_FIXTURES"] == "1" {
        XCTFail(
          "Release checks require FOUNDATION_OBSERVER_FIXTURE; this test must not be skipped.")
        return
      }
      throw XCTSkip("Set FOUNDATION_OBSERVER_FIXTURE to the isolated Go observer fixture.")
    }
    let session = ObserverSession(settings: .init(executable: executable))
    let response = try await session.query(ReadQuery(.task, id: "task_a"))
    XCTAssertEqual(response.data["id"]?.string, "task_a")
    XCTAssertEqual(response.data["title"]?.string, "Synthetic observed task")
    let stream = await session.events()
    let snapshots = Task { () throws -> Set<String> in
      var found = Set<String>()
      for try await event in stream {
        if case .snapshot(let query, let response) = event {
          XCTAssertEqual(response.data["id"]?.string, query.id)
          found.insert(query.id)
          if found.count == 2 { break }
        }
      }
      return found
    }
    try await session.subscribe([ReadQuery(.task, id: "task_a"), ReadQuery(.task, id: "task_b")])
    let found = try await snapshots.value
    XCTAssertEqual(found, ["task_a", "task_b"])
    let second = try await session.query(ReadQuery(.task, id: "task_b"))
    XCTAssertEqual(second.data["revision"]?.integer, 1)
    await session.close()
    let started = await session.started
    XCTAssertFalse(started)
  }
}
