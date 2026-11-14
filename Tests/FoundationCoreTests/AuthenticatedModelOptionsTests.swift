import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class AuthenticatedModelOptionsTests: XCTestCase {
  private func report(
    auth: String = "authenticated", stale: Bool = false,
    generation: Int64 = 2, received: Int64 = 1000
  ) -> JSONValue {
    .object([
      "agent_id": .string("agent_target"), "server_observed_at": .integer(1020),
      "computers": .array([
        .object([
          "binding_id": .string("agent_target"), "device_name": .string("Target computer"),
          "generation": .integer(generation), "received_at": .integer(received),
          "stale": .bool(stale),
          "observation": .object([
            "version": .integer(1), "observed_at": .integer(11000),
            "providers": .array([
              .object([
                "provider": .string("copilot"), "authentication": .string(auth),
                "observed_at": .integer(11000),
                "models": .array(
                  auth == "authenticated" ? [.string("model-a"), .string("model-b")] : []),
              ]),
              .object([
                "provider": .string("codex"),
                "authentication": .string("credentials-present-unverified"),
                "observed_at": .integer(11000), "models": .array([]),
              ]),
            ]),
          ]),
        ])
      ]),
    ])
  }

  func testOnlyAuthenticatedModelOptionsOnTheSelectedComputerAreOffered() throws {
    let options = try AuthenticatedModelOptions(
      report(), agentID: "agent_target", requestStartedUptime: 100)
    XCTAssertEqual(options.providers(on: "agent_target", uptime: 100).map(\.id), ["copilot"])
    XCTAssertEqual(
      options.providers(on: "agent_target", uptime: 100).first?.models, ["model-a", "model-b"])
    let binding = try options.binding(
      for: "agent_target", provider: "copilot", model: "model-a", uptime: 101)
    XCTAssertEqual(binding["binding_id"]?.string, "agent_target")
    XCTAssertEqual(binding["generation"]?.integer, 2)
    XCTAssertThrowsError(
      try options.binding(
        for: "agent_target", provider: "codex", model: "", uptime: 101))
    XCTAssertThrowsError(
      try options.binding(
        for: "another-computer", provider: "copilot", model: "model-a", uptime: 101))
    XCTAssertThrowsError(
      try options.binding(
        for: "agent_target", provider: "copilot", model: "unknown-model", uptime: 101))
  }

  func testSignedOutUnverifiedAndStaleReportsNeverBecomeChoices() throws {
    for auth in [
      "login-required", "credentials-present-unverified", "unknown", "signed-in",
      "credentials-rejected",
    ] {
      let options = try AuthenticatedModelOptions(
        report(auth: auth), agentID: "agent_target", requestStartedUptime: 100)
      XCTAssertTrue(options.providers(on: "agent_target", uptime: 100).isEmpty, auth)
    }
    let stale = try AuthenticatedModelOptions(
      report(stale: true), agentID: "agent_target", requestStartedUptime: 100)
    XCTAssertTrue(stale.providers(on: "agent_target", uptime: 100).isEmpty)
    let fresh = try AuthenticatedModelOptions(
      report(), agentID: "agent_target", requestStartedUptime: 100)
    XCTAssertTrue(fresh.providers(on: "agent_target", uptime: 171).isEmpty)
    XCTAssertTrue(fresh.providers(on: "agent_target", uptime: 99).isEmpty)
    XCTAssertThrowsError(
      try AuthenticatedModelOptions(
        report(generation: 0), agentID: "agent_target", requestStartedUptime: 100))
    XCTAssertThrowsError(
      try AuthenticatedModelOptions(
        report(), agentID: "agent_other", requestStartedUptime: 100))
  }

  func testExplicitAgentModelRequestIsAnOrdinaryPrivateRequestNotApproval() throws {
    let request = EditorRequest(.modelRequest, target: "agent_target")
    let draft = EditorDraft(request: request, actorID: "agent_founder")
    let mutation = try draft.mutation(for: request)
    XCTAssertEqual(mutation.kind, .messageSend)
    XCTAssertEqual(mutation.body["recipient_id"]?.string, "agent_target")
    XCTAssertEqual(mutation.body["response_requested"]?.boolean, true)
    XCTAssertEqual(mutation.body["kind"]?.string, "direct")
    XCTAssertTrue(draft.body.contains("Do not change task-specific"))
    XCTAssertNil(mutation.body["approval"])
    XCTAssertEqual(
      try ReadQuery(.modelOptions, id: "agent_target").arguments(),
      ["agent", "model-options", "agent_target"])
  }

  func testAuthenticatedPreferenceMutationPinsTheComputerGeneration() throws {
    let basis = JSONValue.object([
      "id": .string("agent_target"), "preferences": .object(["revision": .integer(4)]),
    ])
    let request = EditorRequest(.preferences, target: "agent_target", basis: basis)
    var draft = EditorDraft(request: request, actorID: "agent_founder")
    draft.provider = "antigravity"
    draft.model = "gemini-fixture"
    draft.reason = "Choose the authenticated CLI model."
    draft.catalogBinding = .object([
      "binding_id": .string("agent_target"), "generation": .integer(2),
    ])
    let mutation = try draft.mutation(for: request)
    XCTAssertEqual(mutation.body["catalog"], draft.catalogBinding)
    XCTAssertEqual(mutation.body["provider"]?.string, "antigravity")
    XCTAssertEqual(mutation.revision, 4)
  }

  func testSelfMayChangePreferredDefaultsButNotAnotherActorsDefaults() async throws {
    let preview = PreviewCLI(founder: false)
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let mutation = Mutation(
      .agentPreferences, target: actor.id,
      body: .object([
        "provider": .string("copilot"), "model": .string("model-a"),
        "reason": .string("Choose my next-call model."),
      ]), revision: 1)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        mutation, actor: actor, binding: binding, basis: actor.raw))
    let other = Mutation(
      .agentPreferences, target: PreviewIDs.atlas, body: mutation.body, revision: mutation.revision)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        other, actor: actor, binding: binding, basis: actor.raw))
  }
}
