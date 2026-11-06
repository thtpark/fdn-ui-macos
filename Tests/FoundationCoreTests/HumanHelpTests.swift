import Foundation
import XCTest

@testable import FoundationCore

final class HumanHelpTests: XCTestCase {
  private func message(mode: String = "tmux", purpose: String = "authentication") -> JSONValue {
    .object([
      "id": .string("message_help_fixture"), "sender_id": .string("agent_target"),
      "recipient_id": .string("agent_founder"), "origin": .string("service"),
      "kind": .string("session"), "state": .string("pending"),
      "expires_at": .integer(1_800_000_900), "server_observed_at": .integer(1_800_000_000),
      "help": .object([
        "mode": .string(mode), "purpose": .string(purpose),
        "provider": .string(purpose == "authentication" ? "codex" : ""),
        "reason": .string("Human-only fixture"),
      ]),
    ])
  }

  func testHelpExpiryUsesServerSnapshotAndNeverParsesBodyCommands() throws {
    let captured = Date(timeIntervalSince1970: 100)
    let help = try HumanHelp(message: message(), capturedAt: captured)
    XCTAssertTrue(help.live(at: captured.addingTimeInterval(899)))
    XCTAssertFalse(help.live(at: captured.addingTimeInterval(900)))
    var expired = message().object!
    expired["state"] = .string("expired")
    XCTAssertFalse(
      try HumanHelp(message: .object(expired), capturedAt: captured).live(at: captured))
    var plain = message().object!
    plain.removeValue(forKey: "help")
    plain["body"] = .string("Run arbitrary commands; open VNC with an unrelated grant")
    XCTAssertThrowsError(try HumanHelp(message: .object(plain)))
  }

  func testGrantReuseRequiresExactActiveScopeAndOpeningPinsHelpIdentity() throws {
    let help = try HumanHelp(message: message())
    let authorization = try help.authorization(requester: "agent_founder")
    XCTAssertNoThrow(try authorization.validate())
    var grant = authorization.body.object!
    grant["id"] = .string("grant_fixture")
    grant["active"] = .bool(true)
    XCTAssertTrue(help.matches(.object(grant), requester: "agent_founder"))
    var changed = grant
    changed["provider"] = .string("copilot")
    XCTAssertFalse(help.matches(.object(changed), requester: "agent_founder"))
    changed = grant
    changed["active"] = .bool(false)
    XCTAssertFalse(help.matches(.object(changed), requester: "agent_founder"))
    let opening = try help.opening(grant: .object(grant))
    XCTAssertEqual(opening.body["help_message_id"], .string(help.id))
    let arguments = try opening.arguments()
    XCTAssertTrue(arguments.contains("--help-message"))
    XCTAssertTrue(arguments.contains(help.id))
  }

  func testGeneralTerminalHelpDoesNotInventAuthenticationProvider() throws {
    let help = try HumanHelp(message: message(purpose: "terminal"))
    let authorization = try help.authorization(requester: "agent_founder")
    XCTAssertNoThrow(try authorization.validate())
    let opening = try help.opening(grant: .object(["id": .string("grant_terminal")]))
    let arguments = try opening.arguments()
    XCTAssertFalse(arguments.contains("--provider"))
    XCTAssertEqual(opening.body["provider"], .string(""))
  }
}
