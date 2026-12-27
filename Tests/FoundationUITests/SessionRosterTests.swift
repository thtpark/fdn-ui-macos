import FoundationCore
import XCTest

@testable import FoundationUI

final class SessionRosterTests: XCTestCase {
  private func agent(_ id: String, active: Bool = true) -> JSONValue {
    .object(["id": .string(id), "active": .bool(active)])
  }

  private func grant(
    _ id: String, target: String = "one", actor: String = "me", provider: String = "codex",
    active: Bool = true, purpose: String = "authentication"
  ) -> JSONValue {
    .object([
      "id": .string(id), "active": .bool(active), "purpose": .string(purpose),
      "requester_id": .string(actor), "target_id": .string(target), "provider": .string(provider),
    ])
  }

  func testPreferExplicitTargetThenLiveSessionWithoutDuplicatingInputLeases() {
    let session: JSONValue = .object([
      "id": .string("parent"), "target_id": .string("two"), "purpose": .string("sharing"),
      "state": .string("active"),
    ])
    let lease: JSONValue = .object([
      "id": .string("lease"), "target_id": .string("two"), "purpose": .string("sharing-input"),
      "parent_session_id": .string("parent"),
    ])
    let roster = SessionRoster(
      agents: [agent("me"), agent("one"), agent("two"), agent("retired", active: false)],
      actor: "me", sessions: [session, lease], grants: [])
    XCTAssertEqual(roster.ids, ["one", "two"])
    XCTAssertEqual(roster.initialSelection("one"), "one")
    XCTAssertEqual(roster.initialSelection(nil), "two")
    XCTAssertEqual(roster.sessions["two"], [session])
    XCTAssertNil(roster.sessions["one"])
  }

  func testPermissionsBoundToRequesterTargetAndProviderAndRetainedForRevocation() {
    let grants = [
      grant("mine"), grant("revoked", active: false), grant("someone-else", actor: "other"),
      grant("delegation", purpose: "sharing"), grant("other-provider", provider: "copilot"),
      grant("retired-agent", target: "retired"),
    ]
    let roster = SessionRoster(
      agents: [agent("me"), agent("one"), agent("two")], actor: "me", sessions: [], grants: grants)
    XCTAssertEqual(roster.ids, ["one", "two", "retired"])
    XCTAssertEqual(roster.permissions["one"]?.map(\.id), ["mine", "other-provider"])
    XCTAssertEqual(
      roster.permissions["one"]?.filter {
        SessionRoster.matches($0, provider: "codex")
      }.map(\.id), ["mine"])
    XCTAssertEqual(roster.permissions["retired"]?.map(\.id), ["retired-agent"])
    XCTAssertNil(roster.permissions["two"])
    XCTAssertTrue(SessionRoster(agents: [], actor: nil, sessions: [], grants: grants).ids.isEmpty)
  }
}
