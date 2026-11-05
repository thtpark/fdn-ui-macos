import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class SelfMessageTests: XCTestCase {
  func testPolicyRejectsSelfEvenForRestoredOrDirectMutations() async throws {
    let preview = PreviewCLI()
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    for recipient in [actor.id, PreviewIDs.atlas] {
      let mutation = Mutation(
        .messageSend,
        body: .object([
          "recipient_id": .string(recipient), "body": .string("A deliberate message."),
          "origin": .string("human"), "kind": .string("direct"),
        ]))
      if recipient == actor.id {
        XCTAssertThrowsError(
          try HumanWritePolicy.check(mutation, actor: actor, binding: binding)
        ) {
          XCTAssertEqual(($0 as? CLIFailure)?.code, "invalid")
        }
      } else {
        XCTAssertNoThrow(try HumanWritePolicy.check(mutation, actor: actor, binding: binding))
      }
    }
  }

  func testRepliesKeepTheOtherPartyAndLegacySelfThreadsCannotReply() {
    for (sender, recipient, expected) in [
      (PreviewIDs.mira, PreviewIDs.atlas, Optional(PreviewIDs.atlas)),
      (PreviewIDs.atlas, PreviewIDs.mira, Optional(PreviewIDs.atlas)),
      (PreviewIDs.mira, PreviewIDs.mira, nil),
      (PreviewIDs.atlas, PreviewIDs.ember, nil),
    ] {
      let basis = JSONValue.object([
        "id": .string("message_fixture"), "sender_id": .string(sender),
        "recipient_id": .string(recipient),
      ])
      XCTAssertEqual(
        MessageConversation.otherParty(basis, actorID: PreviewIDs.mira), expected)
      XCTAssertEqual(
        EditorDraft(request: .init(.reply, basis: basis), actorID: PreviewIDs.mira).recipient,
        expected ?? "")
    }
  }
}
