import Foundation
import XCTest

@testable import FoundationCore

private actor AdministrationFixtureCLI: AgentCLI {
  let preview = PreviewCLI()
  private var completed = false
  private(set) var inspections = 0
  private(set) var writes = 0
  func completeAddition() { completed = true }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .additionStatus {
      inspections += 1
      return CLIResponse(
        data: .object([
          "operation_id": .string(query.id), "installed": .bool(true),
          "enrolled": .bool(true), "connected": .bool(completed), "mode": .string("ai"),
        ]), operationID: nil, warnings: [])
    }
    return try await preview.query(query)
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    writes += 1
    return try await preview.mutate(mutation, operationID: operationID)
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
}

@MainActor
final class AdministrationTests: XCTestCase {
  private var directory: URL!
  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationAdministration-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  override func tearDown() async throws { try FileManager.default.removeItem(at: directory) }

  func testFounderAdministrationAndWorkerDenialUseFreshAuthority() async throws {
    for founder in [true, false] {
      let cli = PreviewCLI(founder: founder)
      let model = AppModel(
        preview: true, settings: .init(executable: "/preview"),
        privateStore: PrivateStore(
          root: directory.appendingPathComponent(founder ? "founder" : "worker")),
        client: cli)
      model.setVisible(true)
      await model.connect()
      XCTAssertTrue(model.connected)
      XCTAssertEqual(model.founderAdministrationAvailable, founder)
      let mutation = Mutation(
        .signInRequest, target: PreviewIDs.atlas,
        body: .object([
          "provider": .string("copilot"), "reason": .string("Intentional fixture sign-in check"),
        ]))
      if founder {
        let proposal = try await model.perform(mutation)
        XCTAssertEqual(
          try proposal.mutation.arguments(),
          ["agent", "request-sign-in", PreviewIDs.atlas, "--input", "-"])
        let expiry = try XCTUnwrap(proposal.result?["expires_at"]?.integer)
        XCTAssertTrue((899...901).contains(expiry - Int64(Date().timeIntervalSince1970)))
        XCTAssertEqual(proposal.result?["response_requested"]?.boolean, false)

        // Founder can also request sign-in while Founder itself is in AI mode.
        _ = try await model.perform(
          Mutation(
            .mode, target: PreviewIDs.mira,
            body: .object(["mode": .string("ai"), "reason": .string("Switch Founder to AI mode")]),
            revision: 1))
        XCTAssertFalse(model.manualAvailable)
        XCTAssertTrue(model.founderAgentControlsAvailable)
        let aiModeProposal = try await model.perform(
          Mutation(
            .signInRequest, target: PreviewIDs.atlas,
            body: .object([
              "provider": .string("antigravity"),
              "reason": .string("Switch Antigravity account to API key while in AI mode"),
            ])))
        XCTAssertEqual(aiModeProposal.state, .accepted)

        let preselectedDraft = EditorDraft(
          request: EditorRequest(
            .signInRequest, target: PreviewIDs.atlas,
            basis: .object([
              "id": .string(PreviewIDs.atlas), "revision": .integer(4),
              "preferences": .object(["provider": .string("antigravity")]),
            ])),
          actorID: PreviewIDs.mira)
        XCTAssertEqual(preselectedDraft.provider, "antigravity")
      } else {
        do {
          _ = try await model.perform(mutation)
          XCTFail("Worker must not issue Founder controls")
        } catch { XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied") }
        XCTAssertTrue(model.proposals.isEmpty)
      }
      await model.shutdown()
    }
  }

  func testProtectedInvocationHasNoCaptureFlagsAndNoCredentialFields() throws {
    var draft = AgentAdditionDraft()
    draft.name = "NewAgent"
    draft.host = "192.0.2.10"
    draft.user = "existing_user"
    draft.identityFile = "/private/own-ssh-key"
    let mutation = try draft.mutation()
    let invocation = try ProtectedInvocation(
      settings: .init(executable: "/installed/agent-cli", configuration: "/private/agent.json"),
      mutation: mutation, operationID: "op_fixture")
    XCTAssertFalse(invocation.arguments.contains("--json"))
    XCTAssertFalse(invocation.arguments.contains("--non-interactive"))
    XCTAssertTrue(invocation.arguments.contains("agent"))
    XCTAssertTrue(invocation.arguments.contains("add"))
    XCTAssertFalse(invocation.arguments.contains("--via-foundation"))
    XCTAssertEqual(invocation.operationID, "op_fixture")
    XCTAssertFalse(mutation.exactReplaySupported)
    XCTAssertEqual(
      Set(try XCTUnwrap(mutation.body.object).keys),
      ["name", "host", "user", "port", "identity_file"])
    draft.user = "root"
    XCTAssertThrowsError(try draft.mutation())
    draft.user = "worker"
    draft.host = "192.0.2.1; command"
    XCTAssertThrowsError(try draft.mutation())
    draft.host = "192.0.2.1"
    draft.port = "65536"
    XCTAssertThrowsError(try draft.mutation())
  }

  func testAgentAdditionFoundationRelayIsExplicitAndRetained() throws {
    var draft = AgentAdditionDraft()
    draft.name = "RelayAgent"
    draft.host = "192.0.2.10"
    draft.user = "worker"
    draft.viaFoundation = true
    let mutation = try draft.mutation()
    XCTAssertEqual(mutation.body["via_foundation"]?.boolean, true)
    let invocation = try ProtectedInvocation(
      settings: .init(executable: "/installed/agent-cli"), mutation: mutation,
      operationID: "add_relay_fixture")
    XCTAssertEqual(invocation.arguments.filter { $0 == "--via-foundation" }.count, 1)
    XCTAssertFalse(invocation.arguments.contains("--json"))
    XCTAssertFalse(invocation.arguments.contains("--non-interactive"))
    XCTAssertFalse(mutation.exactReplaySupported)
    var fields = try XCTUnwrap(mutation.body.object)
    fields["via_foundation"] = .string("true")
    XCTAssertThrowsError(try Mutation(.agentAdd, body: .object(fields)).validate())
    draft.viaFoundation = false
    XCTAssertNil(try draft.mutation().body["via_foundation"])
    XCTAssertFalse(try draft.mutation().arguments().contains("--via-foundation"))
  }

  func testVNCRequiresRealScreenApplicationAndExplicitDesktopFallback() throws {
    var draft = AssistanceAuthorization(target: PreviewIDs.atlas)
    draft.mode = "vnc"
    draft.reason = "Human graphical sign-in"
    XCTAssertThrowsError(try draft.mutation(requester: PreviewIDs.mira))
    draft.screen = .object([
      "id": .string("screen-1"), "name": .string("Actual advertised display"),
      "scope": .string("desktop"), "width": .integer(1920), "height": .integer(1080),
      "applications": .array([.string("browser")]),
    ])
    draft.application = "browser"
    XCTAssertThrowsError(try draft.mutation(requester: PreviewIDs.mira))
    draft.desktopFallback = true
    let mutation = try draft.mutation(requester: PreviewIDs.mira)
    XCTAssertEqual(mutation.body["screen_id"]?.string, "screen-1")
    XCTAssertEqual(mutation.body["application_id"]?.string, "browser")
    XCTAssertEqual(mutation.body["desktop_fallback"]?.boolean, true)
    XCTAssertEqual(mutation.body["purpose"]?.string, "authentication")
    draft.application = "arbitrary-shell"
    XCTAssertThrowsError(try draft.mutation(requester: PreviewIDs.mira))
  }

  func testRetainedNativeOutcomeReconcilesOnlyByReadWithoutReplay() async throws {
    let client = AdministrationFixtureCLI()
    let binding = try IdentityBinding(try await client.query(ReadQuery(.identity)).data)
    let settings = ConnectionSettings(executable: "/preview-only")
    let store = PrivateStore(root: directory.appendingPathComponent("retained"))
    var draft = AgentAdditionDraft()
    draft.name = "FixtureAgent"
    draft.host = "192.0.2.1"
    draft.user = "worker"
    var original = Proposal(binding: binding, settings: settings, mutation: try draft.mutation())
    original.state = .uncertain
    try await store.save(original)
    let model = AppModel(preview: true, settings: settings, privateStore: store, client: client)
    model.setVisible(true)
    await model.connect()
    XCTAssertEqual(model.unresolved.count, 1)
    _ = try await model.inspectProtected(original)
    XCTAssertEqual(model.unresolved.count, 1)
    await client.completeAddition()
    _ = try await model.inspectProtected(original)
    XCTAssertTrue(model.unresolved.isEmpty)
    XCTAssertEqual(model.proposals.first?.id, original.id)
    XCTAssertEqual(model.proposals.first?.state, .accepted)
    let reads = await client.inspections
    let writes = await client.writes
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(writes, 0)
    await model.shutdown()
  }

  func testPreInstallStageCreatedAdditionReconcilesCleanlyWhilePartialInstallStaysFenced()
    async throws
  {
    actor PreInstallAdditionCLI: AgentCLI {
      let preview = PreviewCLI()
      var stage = "created"
      var installed = false
      func query(_ query: ReadQuery) async throws -> CLIResponse {
        if query.kind == .additionStatus {
          return CLIResponse(
            data: .object([
              "operation_id": .string(query.id),
              "stage": .string(stage),
              "installed": .bool(installed),
              "enrolled": .bool(false),
              "connected": .bool(false),
              "uncertain_native_stage": .string(""),
            ]), operationID: nil, warnings: [])
        }
        return try await preview.query(query)
      }
      func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
        try await preview.mutate(mutation, operationID: operationID)
      }
      func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
        await preview.watch(since: since)
      }
      func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
        await preview.observations()
      }
      func setSubscriptions(_ queries: [ReadQuery]) async throws {
        try await preview.setSubscriptions(queries)
      }
      func close() async { await preview.close() }
      func markInstalled() {
        stage = "installed"
        installed = true
      }
    }

    let cli = PreInstallAdditionCLI()
    let binding = try IdentityBinding(try await cli.query(ReadQuery(.identity)).data)
    let settings = ConnectionSettings(executable: "/preview-only")
    let store = PrivateStore(root: directory.appendingPathComponent("preinstall-reconcile"))
    var draft = AgentAdditionDraft()
    draft.name = "MacAgent"
    draft.host = "192.168.86.37"
    draft.user = "macagent"
    let mutation = try draft.mutation()

    // 1. Uncertain proposal at stage="created" (installed=false) auto-reconciles to .rejected on next perform!
    var stale = Proposal(binding: binding, settings: settings, mutation: mutation)
    stale.state = .uncertain
    try await store.save(stale)

    let model = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    model.setVisible(true)
    await model.connect()
    XCTAssertEqual(model.unresolved.count, 1)

    let freshAttempt = try await model.perform(mutation) { opID in
      CLIResponse(
        data: .object([
          "operation_id": .string(opID), "stage": .string("connected"),
          "installed": .bool(true), "enrolled": .bool(true), "connected": .bool(true),
        ]), operationID: opID, warnings: [])
    }
    XCTAssertEqual(freshAttempt.state, .accepted)
    XCTAssertEqual(
      model.proposals.first(where: { $0.id == stale.id })?.state, .rejected,
      "Verified stage=created no-op proposal must reconcile to .rejected.")

    // 2. Partial installation (installed=true, connected=false) MUST remain fenced and block replacement!
    await cli.markInstalled()
    var partial = Proposal(binding: binding, settings: settings, mutation: mutation)
    partial.state = .uncertain
    try await store.save(partial)
    model.disconnect()
    await model.connect()
    XCTAssertEqual(model.unresolved.count, 1)

    do {
      _ = try await model.perform(mutation) { opID in
        CLIResponse(data: .object([:]), operationID: opID, warnings: [])
      }
      XCTFail("Partial installation must not be replaced by a new addition attempt.")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite")
    }

    // 3. Explicit Founder retirement after target ~/.foundation cleanup retires unenrolled partial!
    XCTAssertEqual(AgentAdditionDraft.from(mutation: mutation), draft)
    try await model.retireUnenrolledAdditionProposal(
      partial, reason: "Verified unenrolled ~/.foundation removed on target")
    XCTAssertEqual(model.proposals.first(where: { $0.id == partial.id })?.state, .rejected)
    XCTAssertTrue(model.unresolved.isEmpty)

    await model.shutdown()
  }

  func testAssistanceGrantCanBeExplicitlyRevokedWithoutOpeningLogin() async throws {
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("grants")))
    model.setVisible(true)
    await model.connect()
    var draft = AssistanceAuthorization(target: PreviewIDs.atlas)
    draft.reason = "A human terminal assistance scope"
    let grant = try await model.perform(draft.mutation(requester: PreviewIDs.mira))
    let id = try XCTUnwrap(grant.result?.id)
    let result = try await model.perform(
      Mutation(
        .assistanceRevoke, target: id, body: .object(["reason": .string("End assistance")]),
        revision: 1))
    XCTAssertEqual(result.result?["active"]?.boolean, false)
    XCTAssertEqual(result.result?["revision"]?.integer, 2)
    XCTAssertNil(model.resource(ReadQuery(.provider)).value)
    await model.shutdown()
  }

  func testRetainedGrantOpeningRechecksRequesterAndExactProviderScope() throws {
    let identity = try IdentityBinding(
      .object([
        "instance_id": .string("foundation_preview"), "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("device_preview_mac"), "generation": .integer(1),
      ]))
    let actor = try AgentSnapshot(
      .object([
        "id": .string(PreviewIDs.mira), "name": .string("Mira"), "mode": .string("manual"),
        "revision": .integer(1), "active": .bool(true), "founder": .bool(true),
      ]))
    let mutation = Mutation(
      .assistanceOpen, target: "grant_fixture",
      body: .object([
        "mode": .string("tmux"), "provider": .string("codex"),
      ]))
    let grant = JSONValue.object([
      "id": .string("grant_fixture"), "requester_id": .string(PreviewIDs.mira),
      "target_id": .string(PreviewIDs.atlas), "mode": .string("tmux"),
      "purpose": .string("authentication"), "provider": .string("copilot"), "active": .bool(true),
    ])
    XCTAssertThrowsError(
      try HumanWritePolicy.check(mutation, actor: actor, binding: identity, basis: grant))
  }
}
