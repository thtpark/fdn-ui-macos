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

  private func unauthenticatedModelsReport(
    agentID: String = "agent_target",
    auth: String,
    models: [String] = ["unauth-model-a"],
    problemCode: String? = nil,
    modelProblem: String? = nil
  ) -> JSONValue {
    var provider: [String: JSONValue] = [
      "provider": .string("copilot"),
      "authentication": .string(auth),
      "observed_at": .integer(11000),
      "models": .array(models.map(JSONValue.string)),
    ]
    if let problemCode { provider["problem_code"] = .string(problemCode) }
    if let modelProblem { provider["model_problem"] = .string(modelProblem) }
    return .object([
      "agent_id": .string(agentID),
      "server_observed_at": .integer(1020),
      "computers": .array([
        .object([
          "binding_id": .string(agentID),
          "device_name": .string("Target computer"),
          "generation": .integer(2),
          "received_at": .integer(1000),
          "stale": .bool(false),
          "observation": .object([
            "version": .integer(1),
            "observed_at": .integer(11000),
            "providers": .array([.object(provider)]),
          ]),
        ])
      ]),
    ])
  }

  func
    testReadQueryModelOptionsValidationRejectsMismatchesAndUnauthenticatedModelsWhilePreservingEnvironment()
    async throws
  {
    let query = ReadQuery(.modelOptions, id: "agent_target")
    XCTAssertNoThrow(try query.validate(report()))

    // Agent mismatches and empty query target IDs must fail with an explicit protocol error.
    for mismatched in [
      unauthenticatedModelsReport(
        agentID: "agent_other", auth: "authenticated", models: ["model-a"]),
      unauthenticatedModelsReport(agentID: "", auth: "authenticated", models: ["model-a"]),
      .object(["server_observed_at": .integer(1020), "computers": .array([])]),
    ] {
      XCTAssertThrowsError(try query.validate(mismatched)) { error in
        let failure = error as? CLIFailure
        XCTAssertEqual(failure?.code, "incompatible")
        XCTAssertEqual(failure?.message, "Model options lack the exact agent and server clock.")
      }
    }
    XCTAssertThrowsError(
      try ReadQuery(.modelOptions).validate(
        unauthenticatedModelsReport(agentID: "", auth: "authenticated", models: ["model-a"]))
    ) { error in
      XCTAssertEqual((error as? CLIFailure)?.code, "incompatible")
    }

    // Any unauthenticated or problem-flagged provider attributing models must fail explicitly.
    for invalid in [
      unauthenticatedModelsReport(auth: "unknown"),
      unauthenticatedModelsReport(auth: "login-required"),
      unauthenticatedModelsReport(auth: "credentials-present-unverified"),
      unauthenticatedModelsReport(auth: "credentials-rejected"),
      unauthenticatedModelsReport(auth: "signed-in"),
      unauthenticatedModelsReport(auth: "sign-in-required"),
      unauthenticatedModelsReport(
        auth: "authenticated", models: ["model-a"], problemCode: "prerequisite"),
      unauthenticatedModelsReport(
        auth: "authenticated", models: ["model-a"], modelProblem: "catalog-failed"),
    ] {
      XCTAssertThrowsError(try query.validate(invalid)) { error in
        let failure = error as? CLIFailure
        XCTAssertEqual(failure?.code, "incompatible")
        XCTAssertEqual(failure?.message, "Model catalog contradicts authentication or its budget.")
      }
    }

    // Valid environment reads (system observations without provider catalogs) remain accepted.
    let preview = PreviewCLI()
    let envQuery = ReadQuery(.environment, id: PreviewIDs.atlas)
    let envResponse = try await preview.query(envQuery)
    XCTAssertNoThrow(try envQuery.validate(envResponse.data))
    XCTAssertThrowsError(
      try ReadQuery(.environment, id: PreviewIDs.mira).validate(envResponse.data))
    XCTAssertThrowsError(try ReadQuery(.environment).validate(envResponse.data))
  }

  func testSharedAppModelValidatesModelOptionsBeforeDisplayingOrCachingChoices() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationModelOptionsValidation-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }

    let cli = MutableModelOptionsCLI()
    let model = AppModel(
      preview: true,
      settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root.appendingPathComponent("private")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    defer { Task { await model.shutdown() } }

    let target = PreviewIDs.atlas
    let query = ReadQuery(.modelOptions, id: target)
    let envQuery = ReadQuery(.environment, id: target)

    // 1. Valid authenticated catalog is accepted across readModelOptions, load, and observations.
    let validCatalog = try await PreviewCLI().query(query).data
    await cli.setModelOptions(validCatalog)
    let direct = try await model.readModelOptions(target)
    XCTAssertEqual(direct.agentID, target)
    XCTAssertEqual(direct.providers(on: target).map(\.id), ["copilot", "local"])

    await model.load(query, fresh: true)
    XCTAssertNotNil(model.resource(query).value)
    XCTAssertNil(model.resource(query).failure)

    // Valid environment read remains intact and cached cleanly.
    await model.load(envQuery, fresh: true)
    XCTAssertEqual(model.resource(envQuery).value?["agent_id"]?.string, target)
    XCTAssertNil(model.resource(envQuery).failure)

    // 2. Agent mismatch is rejected with an explicit error and clears any cached choices.
    let mismatchCatalog = unauthenticatedModelsReport(
      agentID: PreviewIDs.mira, auth: "authenticated", models: ["model-a"])
    await cli.setModelOptions(mismatchCatalog)
    do {
      _ = try await model.readModelOptions(target)
      XCTFail("Expected agent mismatch to throw")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "incompatible")
      XCTAssertTrue(failure.localizedDescription.contains("exact agent"))
    }
    await model.load(query, fresh: true)
    XCTAssertNil(model.resource(query).value)
    XCTAssertEqual(
      model.resource(query).failure,
      "incompatible: Model options lack the exact agent and server clock.")

    // 3. Restore valid catalog, then verify unauthenticated-provider models are rejected on load & observation.
    await cli.setModelOptions(validCatalog)
    await model.load(query, fresh: true)
    XCTAssertNotNil(model.resource(query).value)
    XCTAssertNil(model.resource(query).failure)

    let unauthenticatedCatalog = unauthenticatedModelsReport(
      agentID: target, auth: "login-required", models: ["leaked-unauth-model"])
    await cli.setModelOptions(unauthenticatedCatalog)
    do {
      _ = try await model.readModelOptions(target)
      XCTFail("Expected unauthenticated provider models to throw")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "incompatible")
      XCTAssertTrue(failure.localizedDescription.contains("contradicts authentication"))
    }
    await model.load(query, fresh: true)
    XCTAssertNil(model.resource(query).value)
    XCTAssertEqual(
      model.resource(query).failure,
      "incompatible: Model catalog contradicts authentication or its budget.")

    // Re-cache valid catalog and push a corrupt observation snapshot: must clear cache and surface error.
    await cli.setModelOptions(validCatalog)
    await model.load(query, fresh: true)
    XCTAssertNotNil(model.resource(query).value)
    await cli.emitSnapshot(query: query, data: unauthenticatedCatalog)
    for _ in 0..<20 where model.resource(query).value != nil {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertNil(model.resource(query).value)
    XCTAssertEqual(
      model.resource(query).failure,
      "incompatible: Model catalog contradicts authentication or its budget.")

    // Re-cache valid catalog and verify stream-terminating incompatible errors (e.g. mobile EmbeddedCLI) also clear cache.
    await cli.setModelOptions(validCatalog)
    await model.load(query, fresh: true)
    XCTAssertNotNil(model.resource(query).value)
    await cli.failStream(
      CLIFailure.protocolError("Model options lack the exact agent and server clock."))
    for _ in 0..<20 where model.resource(query).value != nil {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertNil(model.resource(query).value)
    XCTAssertEqual(
      model.resource(query).failure,
      "incompatible: Model options lack the exact agent and server clock.")

    // Environment read still succeeds after model-options rejections.
    await model.load(envQuery, fresh: true)
    XCTAssertEqual(model.resource(envQuery).value?["agent_id"]?.string, target)
    XCTAssertNil(model.resource(envQuery).failure)
  }

  #if os(macOS)
    func testLocalCLIDirectAndRunReadValidateModelOptionsAndPreserveEnvironment() async throws {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "FoundationLocalCLIModelOptions-\(UUID().uuidString)")
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }

      let failObserve = dir.appendingPathComponent("agent-cli-stub")
      try Data("#!/bin/sh\nexit 1\n".utf8).write(to: failObserve)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: failObserve.path)

      let preview = PreviewCLI()
      let validModelOptions = try await preview.query(
        ReadQuery(.modelOptions, id: PreviewIDs.atlas)
      ).data
      let validEnvironment = try await preview.query(
        ReadQuery(.environment, id: PreviewIDs.atlas)
      ).data
      let invalidMismatch = unauthenticatedModelsReport(
        agentID: PreviewIDs.mira, auth: "authenticated", models: ["model-a"])
      let invalidUnauth = unauthenticatedModelsReport(
        agentID: PreviewIDs.atlas, auth: "unknown", models: ["leaked-model"])

      let runner = StubModelOptionsRunner(payload: validModelOptions)
      let client = LocalCLI(settings: .init(executable: failObserve.path), runner: runner)

      // Valid model-options passes both query and runRead.
      let validQueryResp = try await client.query(ReadQuery(.modelOptions, id: PreviewIDs.atlas))
      XCTAssertEqual(validQueryResp.data["agent_id"]?.string, PreviewIDs.atlas)
      let validRunReadResp = try await client.runRead(
        arguments: ["agent", "model-options", PreviewIDs.atlas])
      XCTAssertEqual(validRunReadResp.data["agent_id"]?.string, PreviewIDs.atlas)

      // Agent mismatch rejected by both query and runRead.
      await runner.setPayload(invalidMismatch)
      do {
        _ = try await client.query(ReadQuery(.modelOptions, id: PreviewIDs.atlas))
        XCTFail("Expected LocalCLI.query to reject mismatched agent_id")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "incompatible")
      }
      do {
        _ = try await client.runRead(arguments: ["agent", "model-options", PreviewIDs.atlas])
        XCTFail("Expected LocalCLI.runRead to reject mismatched agent_id")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "incompatible")
      }

      // Unauthenticated provider claiming models rejected by both query and runRead.
      await runner.setPayload(invalidUnauth)
      do {
        _ = try await client.query(ReadQuery(.modelOptions, id: PreviewIDs.atlas))
        XCTFail("Expected LocalCLI.query to reject unauthenticated provider models")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "incompatible")
      }
      do {
        _ = try await client.runRead(arguments: ["agent", "model-options", PreviewIDs.atlas])
        XCTFail("Expected LocalCLI.runRead to reject unauthenticated provider models")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "incompatible")
      }

      // Valid environment reads remain accepted by both query and runRead.
      await runner.setPayload(validEnvironment)
      let envResp = try await client.query(ReadQuery(.environment, id: PreviewIDs.atlas))
      XCTAssertEqual(envResp.data["agent_id"]?.string, PreviewIDs.atlas)
      let envRunRead = try await client.runRead(
        arguments: ["agent", "environment", PreviewIDs.atlas])
      XCTAssertEqual(envRunRead.data["agent_id"]?.string, PreviewIDs.atlas)
      await client.close()
    }

    func
      testRealObserverSessionAndLocalCLIClearCachedModelOptionsOnInvalidSnapshotsWhilePreservingEnvironment()
      async throws
    {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "FoundationRealObserverModelOptions-\(UUID().uuidString)")
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }

      let target = PreviewIDs.atlas
      let actorID = PreviewIDs.mira
      let modelQuery = ReadQuery(.modelOptions, id: target)
      let envQuery = ReadQuery(.environment, id: target)
      let preview = PreviewCLI()

      let validModelOptions = try await preview.query(modelQuery).data
      let validEnvironment = try await preview.query(envQuery).data
      let mismatchCatalog = unauthenticatedModelsReport(
        agentID: PreviewIDs.mira, auth: "authenticated", models: ["mismatched-model"])
      let unauthenticatedCatalog = unauthenticatedModelsReport(
        agentID: target, auth: "login-required", models: ["leaked-unauth-model"])

      var updatedEnvFields = validEnvironment.object ?? [:]
      let refreshedObservedAt = (validEnvironment["server_observed_at"]?.integer ?? 1000) + 120
      updatedEnvFields["server_observed_at"] = .integer(refreshedObservedAt)
      let refreshedEnvironment = JSONValue.object(updatedEnvFields)

      let responsesURL = dir.appendingPathComponent("responses.json")
      let pushFramesURL = dir.appendingPathComponent("push_frames.jsonl")
      let subscribedURL = dir.appendingPathComponent("subscribed.json")
      let scriptURL = dir.appendingPathComponent("agent-cli-observer-fixture")

      var initialResponses: [String: JSONValue] = [
        "identity::": try await preview.query(ReadQuery(.identity)).data,
        "status::": try await preview.query(ReadQuery(.status)).data,
        "agent:\(actorID):": try await preview.query(ReadQuery(.agent, id: actorID)).data,
        "agent:\(target):": try await preview.query(ReadQuery(.agent, id: target)).data,
        "agents::": try await preview.query(ReadQuery(.agents)).data,
        "projects::": try await preview.query(ReadQuery(.projects)).data,
        "rooms::": try await preview.query(ReadQuery(.rooms)).data,
        "inbox::": try await preview.query(ReadQuery(.inbox)).data,
        "sessions::": try await preview.query(ReadQuery(.sessions)).data,
        "work::": try await preview.query(ReadQuery(.work)).data,
        "taskSummary::": try await preview.query(ReadQuery(.taskSummary)).data,
        "tasks::": try await preview.query(ReadQuery(.tasks, assignee: actorID)).data,
        "mentions::": try await preview.query(ReadQuery(.mentions)).data,
        "note::company": try await preview.query(ReadQuery(.note, scope: "company")).data,
        "note:\(actorID):agent": try await preview.query(
          ReadQuery(.note, id: actorID, scope: "agent")
        ).data,
        "modelOptions:\(target):": validModelOptions,
        "environment:\(target):": validEnvironment,
      ]
      try JSONValue.object(initialResponses).encoded().write(to: responsesURL, options: .atomic)
      try Data().write(to: pushFramesURL)

      let observerPython = """
        #!/usr/bin/env python3
        import json, os, sys, threading, time

        root = os.path.dirname(os.path.abspath(__file__))
        responses_path = os.path.join(root, "responses.json")
        push_path = os.path.join(root, "push_frames.jsonl")
        sub_path = os.path.join(root, "subscribed.json")
        out_lock = threading.Lock()
        running = True

        def emit(frame):
            line = json.dumps(frame, separators=(",", ":")) + "\\n"
            with out_lock:
                sys.stdout.write(line)
                sys.stdout.flush()

        def load_responses():
            with open(responses_path, "r", encoding="utf-8") as fh:
                return json.load(fh)

        def query_key(q):
            return f"{q.get('kind','')}:{q.get('id','')}:{q.get('scope','')}"

        def tail_pushed_frames():
            offset = 0
            pending = ""
            while running:
                try:
                    with open(push_path, "r", encoding="utf-8") as fh:
                        fh.seek(offset)
                        chunk = fh.read()
                        offset = fh.tell()
                    if chunk:
                        pending += chunk
                        while "\\n" in pending:
                            line, pending = pending.split("\\n", 1)
                            if line.strip():
                                with out_lock:
                                    sys.stdout.write(line + "\\n")
                                    sys.stdout.flush()
                except Exception:
                    pass
                time.sleep(0.01)

        emit({
            "protocol": 1,
            "stream": "observe_fixture",
            "type": "ready",
            "data": {"api_version": 2, "schema_version": 2}
        })

        tailer = threading.Thread(target=tail_pushed_frames, daemon=True)
        tailer.start()

        subscribed_keys = set()
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            req = json.loads(raw)
            op = req.get("op")
            req_id = req.get("id", "")
            if op == "get":
                q = req.get("query") or {}
                responses = load_responses()
                key = query_key(q)
                if key in responses:
                    emit({"protocol": 1, "stream": "observe_fixture", "type": "result", "id": req_id, "data": responses[key]})
                else:
                    emit({"protocol": 1, "stream": "observe_fixture", "type": "result", "id": req_id, "error": {"code": "not-found", "message": key}})
            elif op == "subscribe":
                queries = req.get("queries") or []
                responses = load_responses()
                new_keys = set()
                to_emit = []
                for q in queries:
                    k = query_key(q)
                    new_keys.add(k)
                    if k not in subscribed_keys and k in responses:
                        to_emit.append((q, responses[k]))
                subscribed_keys = new_keys
                tmp = sub_path + ".tmp"
                with open(tmp, "w", encoding="utf-8") as fh:
                    json.dump(sorted(list(subscribed_keys)), fh)
                os.replace(tmp, sub_path)
                emit({"protocol": 1, "stream": "observe_fixture", "type": "result", "id": req_id, "data": {"subscribed": len(queries)}})
                for q, payload in to_emit:
                    emit({"protocol": 1, "stream": "observe_fixture", "type": "snapshot", "query": q, "data": payload})
        running = False
        """
      try Data(observerPython.utf8).write(to: scriptURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

      func appendPushedSnapshot(query: ReadQuery, data: JSONValue) throws {
        let encodedQuery = try JSONDecoder().decode(
          JSONValue.self, from: JSONEncoder().encode(query))
        let frame = JSONValue.object([
          "protocol": .integer(1),
          "stream": .string("observe_fixture"),
          "type": .string("snapshot"),
          "query": encodedQuery,
          "data": data,
        ])
        let line = try frame.encoded() + Data([10])
        let handle = try FileHandle(forWritingTo: pushFramesURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
      }

      let offlineRunner = OfflinePreviewBootstrapRunner()
      let localCLI = LocalCLI(settings: .init(executable: scriptURL.path), runner: offlineRunner)
      let model = AppModel(
        preview: true,
        settings: .init(executable: scriptURL.path),
        privateStore: PrivateStore(root: dir.appendingPathComponent("private")),
        client: localCLI)
      model.setVisible(true)
      await model.connect()
      XCTAssertTrue(model.connected)

      // 1. Subscribe to both modelOptions and environment through real LocalCLI + ObserverSession stdio frames.
      model.retainObservation(modelQuery)
      model.retainObservation(envQuery)

      for _ in 0..<80
      where model.resource(modelQuery).value == nil || model.resource(envQuery).value == nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      let initialCached = try XCTUnwrap(model.resource(modelQuery).value)
      let parsedInitial = try AuthenticatedModelOptions(
        initialCached, agentID: target,
        requestStartedUptime: ProcessInfo.processInfo.systemUptime)
      XCTAssertEqual(parsedInitial.providers(on: target).map(\.id), ["copilot", "local"])
      XCTAssertNil(model.resource(modelQuery).failure)
      XCTAssertEqual(model.resource(envQuery).value?["agent_id"]?.string, target)
      XCTAssertNil(model.resource(envQuery).failure)
      XCTAssertTrue(model.observingReady)
      XCTAssertNil(model.watchError)

      // Wait until the real observer process confirms both subscriptions are active.
      for _ in 0..<60 {
        if let subData = try? Data(contentsOf: subscribedURL),
          let subText = String(data: subData, encoding: .utf8),
          subText.contains("modelOptions:\(target):"),
          subText.contains("environment:\(target):")
        {
          break
        }
        try await Task.sleep(for: .milliseconds(25))
      }

      // 2. Deliver an agent-mismatched snapshot frame over real ObserverSession stdio:
      //    must clear cached choices, record explicit incompatible error, and keep stream & environment alive.
      try appendPushedSnapshot(query: modelQuery, data: mismatchCatalog)
      for _ in 0..<80 where model.resource(modelQuery).value != nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertNil(model.resource(modelQuery).value)
      XCTAssertEqual(
        model.resource(modelQuery).failure,
        "incompatible: Model options lack the exact agent and server clock.")
      XCTAssertTrue(model.observingReady, "Invalid model-options snapshot must not kill observer")
      XCTAssertNil(model.watchError)
      XCTAssertEqual(model.resource(envQuery).value?["agent_id"]?.string, target)
      XCTAssertNil(model.resource(envQuery).failure)

      // 3. Re-cache a valid snapshot on the same unbroken observer stream, then deliver an unauthenticated-provider snapshot.
      try appendPushedSnapshot(query: modelQuery, data: validModelOptions)
      for _ in 0..<80 where model.resource(modelQuery).value == nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertNotNil(model.resource(modelQuery).value)
      XCTAssertNil(model.resource(modelQuery).failure)

      try appendPushedSnapshot(query: modelQuery, data: unauthenticatedCatalog)
      for _ in 0..<80 where model.resource(modelQuery).value != nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertNil(model.resource(modelQuery).value)
      XCTAssertEqual(
        model.resource(modelQuery).failure,
        "incompatible: Model catalog contradicts authentication or its budget.")
      XCTAssertTrue(model.observingReady, "Unauthenticated catalog snapshot must not kill observer")
      XCTAssertNil(model.watchError)

      // 4. Verify unrelated environment observations and reads remain live on the same ObserverSession.
      try appendPushedSnapshot(query: envQuery, data: refreshedEnvironment)
      for _ in 0..<80
      where model.resource(envQuery).value?["server_observed_at"]?.integer != refreshedObservedAt {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertEqual(
        model.resource(envQuery).value?["server_observed_at"]?.integer, refreshedObservedAt)
      XCTAssertNil(model.resource(envQuery).failure)
      let queriedEnv = try await localCLI.query(envQuery)
      XCTAssertEqual(queriedEnv.data["agent_id"]?.string, target)

      // 5. Re-cache a valid catalog, then verify readModelOptions rejection over live ObserverSession also clears cached choices.
      try appendPushedSnapshot(query: modelQuery, data: validModelOptions)
      for _ in 0..<80 where model.resource(modelQuery).value == nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertNotNil(model.resource(modelQuery).value)

      initialResponses["modelOptions:\(target):"] = unauthenticatedCatalog
      try JSONValue.object(initialResponses).encoded().write(to: responsesURL, options: .atomic)
      do {
        _ = try await model.readModelOptions(target)
        XCTFail("Expected readModelOptions over ObserverSession to reject unauthenticated models")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "incompatible")
        XCTAssertEqual(failure.message, "Model catalog contradicts authentication or its budget.")
      }
      XCTAssertNil(model.resource(modelQuery).value)
      XCTAssertEqual(
        model.resource(modelQuery).failure,
        "incompatible: Model catalog contradicts authentication or its budget.")
      XCTAssertTrue(model.observingReady)
      XCTAssertEqual(
        model.resource(envQuery).value?["server_observed_at"]?.integer, refreshedObservedAt)
      XCTAssertNil(model.resource(envQuery).failure)

      await model.shutdown()
    }
  #endif
}

private actor MutableModelOptionsCLI: AgentCLI {
  private let preview = PreviewCLI()
  private var overrideModelOptions: JSONValue?
  private var continuation: AsyncThrowingStream<ObservationEvent, any Error>.Continuation?

  func setModelOptions(_ value: JSONValue?) {
    overrideModelOptions = value
  }

  func emitSnapshot(query: ReadQuery, data: JSONValue) {
    continuation?.yield(.snapshot(query, CLIResponse(data: data, operationID: nil, warnings: [])))
  }

  func failStream(_ error: any Error) {
    continuation?.finish(throwing: error)
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .modelOptions, let overrideModelOptions {
      return CLIResponse(data: overrideModelOptions, operationID: nil, warnings: [])
    }
    return try await preview.query(query)
  }

  func runRead(arguments: [String]) async throws -> CLIResponse {
    if arguments.prefix(2) == ["agent", "model-options"], let overrideModelOptions {
      return CLIResponse(data: overrideModelOptions, operationID: nil, warnings: [])
    }
    return try await preview.runRead(arguments: arguments)
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { cont in
      self.continuation = cont
      cont.yield(.connection(true))
    }
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }

  func close() async {
    continuation?.finish()
    continuation = nil
    await preview.close()
  }
}

#if os(macOS)
  private actor OfflinePreviewBootstrapRunner: ProcessRunning {
    private let preview = PreviewCLI()
    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      let response: CLIResponse
      if invocation.arguments.contains("--version") {
        response = try await preview.query(ReadQuery(.version))
      } else if invocation.arguments.contains("help") {
        response = try await preview.query(ReadQuery(.help))
      } else {
        response = try await preview.runRead(arguments: invocation.arguments)
      }
      let envelope = JSONValue.object([
        "ok": .bool(true),
        "data": response.data,
        "warnings": .array([]),
      ])
      return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
    }
  }

  private actor StubModelOptionsRunner: ProcessRunning {
    private var payload: JSONValue
    init(payload: JSONValue) { self.payload = payload }
    func setPayload(_ value: JSONValue) { payload = value }
    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      let envelope = JSONValue.object([
        "ok": .bool(true),
        "data": payload,
        "warnings": .array([]),
      ])
      return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
    }
  }
#endif
