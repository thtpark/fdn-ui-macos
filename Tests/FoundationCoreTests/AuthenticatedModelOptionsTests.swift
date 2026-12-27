import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class AuthenticatedModelOptionsTests: XCTestCase {
  private func report(
    auth: String = "authenticated", stale: Bool = false,
    generation: Int64 = 2, received: Int64 = 1000,
    codexAuth: String = "credentials-present-unverified", suggestions: [String]? = nil,
    codexProblem: Bool = false
  ) -> JSONValue {
    var codex: [String: JSONValue] = [
      "provider": .string("codex"), "authentication": .string(codexAuth),
      "observed_at": .integer(11000), "models": .array([]),
    ]
    if let suggestions { codex["suggested_models"] = .array(suggestions.map(JSONValue.string)) }
    if codexProblem { codex["model_problem"] = .string("unavailable") }
    return .object([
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
              .object(codex),
            ]),
          ]),
        ])
      ]),
    ])
  }

  func testSavedCodexOnOlderWorkerAllowsOnlyFounderProviderDefault() throws {
    let id = "agent_target"
    let options = try AuthenticatedModelOptions(report(), agentID: id, requestStartedUptime: 100)
    let choice = try XCTUnwrap(
      options.savedCodex(on: id, target: id, founder: true, editor: .preferences, uptime: 101))
    XCTAssertEqual(choice.models, [])
    XCTAssertNil(try choice.binding(model: ""))
    XCTAssertThrowsError(try choice.binding(model: "unreported"))
    XCTAssertNil(
      options.savedCodex(on: id, target: id, founder: false, editor: .preferences, uptime: 101))
    XCTAssertNil(
      options.savedCodex(on: id, target: id, founder: true, editor: .taskProvider, uptime: 101))
    XCTAssertNil(
      options.savedCodex(on: id, target: id, founder: true, editor: .taskAssign, uptime: 101))
    let request = EditorRequest(
      .preferences, target: id,
      basis: .object([
        "id": .string(id), "preferences": .object(["revision": .integer(6)]),
      ]))
    var draft = EditorDraft(request: request, actorID: "agent_founder")
    draft.provider = "copilot"
    draft.model = "model-b"
    draft.selectProvider("codex")
    draft.reason = "Use the saved Codex login for future requests."
    draft.catalogBinding = try choice.binding(model: draft.model)
    let write = try draft.mutation(for: request)
    XCTAssertEqual(write.revision, 6)
    XCTAssertEqual(write.body["provider"]?.string, "codex")
    XCTAssertEqual(write.body["model"]?.string, "")
    XCTAssertNil(write.body["catalog"])
  }

  func testSavedCodexSuggestionsAreSeparateAndRequireAnExplicitBinding() throws {
    let id = "agent_target"
    let options = try AuthenticatedModelOptions(
      report(suggestions: ["model-c", "model-d"]), agentID: id, requestStartedUptime: 100)
    XCTAssertEqual(options.providers(on: id, uptime: 100).map(\.id), ["copilot"])
    XCTAssertThrowsError(
      try options.binding(for: id, provider: "codex", model: "model-c", uptime: 100))
    for editor in [EditorKind.preferences, .taskAssign, .taskProvider] {
      let choice = try XCTUnwrap(
        options.savedCodex(on: id, target: id, founder: true, editor: editor, uptime: 101))
      XCTAssertEqual(choice.models, ["model-c", "model-d"])
      for model in ["", "model-c"] {
        let binding = try XCTUnwrap(choice.binding(model: model))
        XCTAssertEqual(binding["binding_id"]?.string, id)
        XCTAssertEqual(binding["generation"]?.integer, 2)
        XCTAssertEqual(binding["allow_unverified_codex"]?.boolean, true)
      }
      XCTAssertThrowsError(try choice.binding(model: "model-a"))
      XCTAssertNil(
        options.savedCodex(on: id, target: id, founder: false, editor: editor, uptime: 101))
      XCTAssertNil(
        options.savedCodex(on: id, target: id, founder: true, editor: editor, uptime: 171))
      XCTAssertNil(
        options.savedCodex(on: id, target: id, founder: true, editor: editor, uptime: 99))
      XCTAssertNil(
        options.savedCodex(on: id, target: "another", founder: true, editor: editor, uptime: 101))
      XCTAssertNil(
        options.savedCodex(on: "another", target: id, founder: true, editor: editor, uptime: 101))
    }
  }

  func testCodexSuggestionsRejectContradictionsAndExpiredReports() throws {
    let id = "agent_target"
    for invalid in [
      report(codexAuth: "login-required", suggestions: ["model-c"]),
      report(codexAuth: "authenticated", suggestions: ["model-c"]),
      report(suggestions: ["model-c"], codexProblem: true),
      report(suggestions: ["model-c", "model-c"]), report(suggestions: ["bad model"]),
      report(suggestions: ["sk-fixture"]), report(suggestions: ["https://example.invalid"]),
      report(suggestions: ["model-c\n"]), report(suggestions: []),
    ] {
      XCTAssertThrowsError(
        try AuthenticatedModelOptions(invalid, agentID: id, requestStartedUptime: 100))
    }
    for value in [
      report(stale: true), report(received: 900), report(received: 1021),
      report(codexAuth: "login-required"), report(codexAuth: "credentials-rejected"),
      report(codexAuth: "unknown"), report(codexProblem: true),
    ] {
      let options = try AuthenticatedModelOptions(value, agentID: id, requestStartedUptime: 100)
      XCTAssertNil(
        options.savedCodex(on: id, target: id, founder: true, editor: .preferences, uptime: 100))
    }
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

  func testFourProviderCatalogWithLocalQwen38ModelAndPreferenceIsAccepted() throws {
    let fourProviderReport: JSONValue = .object([
      "agent_id": .string("agent_target"), "server_observed_at": .integer(1020),
      "computers": .array([
        .object([
          "binding_id": .string("agent_target"), "device_name": .string("GPU worker"),
          "generation": .integer(3), "received_at": .integer(1000),
          "stale": .bool(false),
          "observation": .object([
            "version": .integer(1), "observed_at": .integer(11000),
            "providers": .array([
              .object([
                "provider": .string("codex"), "authentication": .string("login-required"),
                "observed_at": .integer(11000), "models": .array([]),
              ]),
              .object([
                "provider": .string("copilot"), "authentication": .string("authenticated"),
                "observed_at": .integer(11000), "models": .array([.string("gpt-5")]),
              ]),
              .object([
                "provider": .string("antigravity"), "authentication": .string("login-required"),
                "observed_at": .integer(11000), "models": .array([]),
              ]),
              .object([
                "provider": .string("local"), "authentication": .string("authenticated"),
                "version": .string("0.40.16"), "observed_at": .integer(11000),
                "models": .array([.string("qwen3.8:27b-q8_0")]),
              ]),
            ]),
          ]),
        ])
      ]),
    ])
    let options = try AuthenticatedModelOptions(
      fourProviderReport, agentID: "agent_target", requestStartedUptime: 100)
    let eligible = options.providers(on: "agent_target", uptime: 100)
    XCTAssertEqual(eligible.map(\.id), ["copilot", "local"])
    XCTAssertEqual(eligible.last?.name, "Local")
    XCTAssertEqual(eligible.last?.models, ["qwen3.8:27b-q8_0"])
    let binding = try options.binding(
      for: "agent_target", provider: "local", model: "qwen3.8:27b-q8_0", uptime: 101)
    XCTAssertEqual(binding["generation"]?.integer, 3)

    let basis = JSONValue.object([
      "id": .string("agent_target"), "preferences": .object(["revision": .integer(2)]),
    ])
    let request = EditorRequest(.preferences, target: "agent_target", basis: basis)
    var draft = EditorDraft(request: request, actorID: "agent_founder")
    draft.provider = "local"
    draft.model = "qwen3.8:27b-q8_0"
    draft.reason = "Use verified local Qwen 3.8 27B Q8 weights."
    draft.catalogBinding = binding
    let mutation = try draft.mutation(for: request)
    XCTAssertEqual(mutation.body["provider"]?.string, "local")
    XCTAssertEqual(mutation.body["model"]?.string, "qwen3.8:27b-q8_0")
    XCTAssertNoThrow(try mutation.validate())
    XCTAssertEqual(
      try ReadQuery(.provider, id: "local").arguments(),
      ["provider", "status", "--provider", "local"])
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
