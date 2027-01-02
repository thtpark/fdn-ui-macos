import Foundation
import XCTest

@testable import FoundationCore

private actor SharingFixtureCLI: AgentCLI {
  private let preview = PreviewCLI()
  private var selection: JSONValue = .object([
    "agent_id": .string(PreviewIDs.atlas), "terminals": .array([]),
    "terminal_id": .string("first"), "screen_id": .string(""),
    "selection_revision": .integer(1), "revision": .integer(1),
  ])
  private(set) var operations: [String] = []

  func enableAI() async throws {
    _ = try await preview.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object([
          "mode": .string("ai"), "reason": .string("Fictional Founder sharing fixture"),
        ]), revision: 1), operationID: "sharing_fixture_mode")
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .sharing {
      return CLIResponse(data: selection, operationID: nil, warnings: [])
    }
    if query.kind == .sharingStatus {
      return CLIResponse(
        data: .object([
          "id": .string("session_settled"), "requester_id": .string(PreviewIDs.mira),
          "target_id": .string(PreviewIDs.atlas), "mode": .string("vnc"),
          "purpose": .string("sharing"), "state": .string("closed"), "expires_at": .integer(0),
        ]), operationID: nil, warnings: [])
    }
    let response = try await preview.query(query)
    if query.kind == .help {
      var help = try XCTUnwrap(response.data.object)
      var commands = try XCTUnwrap(help["commands"]?.array)
      commands += ["share open", "share status", "share select"].map(JSONValue.string)
      help["commands"] = .array(commands)
      return CLIResponse(data: .object(help), operationID: nil, warnings: [])
    }
    return response
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    guard mutation.kind == .sharingSelect else {
      throw CLIFailure.invalid("Sharing fixture accepts only exact resource selection.")
    }
    var changed = try XCTUnwrap(selection.object)
    changed["terminal_id"] = mutation.body["resource_id"]
    changed["revision"] = .integer(try selection.requiredInteger("revision") + 1)
    changed["selection_revision"] = .integer(
      try selection.requiredInteger("selection_revision") + 1)
    selection = .object(changed)
    operations.append(operationID)
    return CLIResponse(data: selection, operationID: operationID, warnings: [])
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

final class SharingTests: XCTestCase {
  private func binding() throws -> IdentityBinding {
    try IdentityBinding(
      .object([
        "instance_id": .string("foundation_fixture"), "agent_id": .string("agent_founder"),
        "generation": .integer(1),
      ]))
  }
  private func actor(founder: Bool = true, mode: String = "ai") throws -> AgentSnapshot {
    try AgentSnapshot(
      .object([
        "id": .string("agent_founder"), "name": .string("Founder"), "mode": .string(mode),
        "revision": .integer(1), "active": .bool(true), "founder": .bool(founder),
      ]))
  }

  func testSharingQueriesKeepSelectedResourcesAndSessionInspectionDistinct() throws {
    XCTAssertEqual(
      try ReadQuery(.sharing, id: "agent_worker").arguments(), ["share", "show", "agent_worker"])
    XCTAssertEqual(
      try ReadQuery(.sharingSessions, id: "agent_worker").arguments(),
      ["share", "sessions", "agent_worker"])
    XCTAssertEqual(
      try ReadQuery(.sharingStatus, id: "operation_view").arguments(),
      ["share", "status", "operation_view"])
    XCTAssertFalse(ReadQuery(.sharingStatus).subscribable)
    let state: JSONValue = .object([
      "agent_id": .string("agent_worker"), "terminals": .array([]),
      "terminal_id": .string(""), "screen_id": .string(""), "selection_revision": .integer(0),
      "server_observed_at": .integer(1_800_000_000),
    ])
    XCTAssertNoThrow(try ReadQuery(.sharing, id: "agent_worker").validate(state))
    XCTAssertThrowsError(try ReadQuery(.sharing, id: "another").validate(state))
  }

  func testFounderViewingNeedsNoManualModeAndNeverUsesCapturedCLI() throws {
    let view = Mutation(
      .sharingOpen, target: "agent_worker", body: .object(["mode": .string("tmux")]))
    let state: JSONValue = .object(["agent_id": .string("agent_worker")])
    XCTAssertNoThrow(
      try HumanWritePolicy.check(view, actor: actor(), binding: binding(), basis: state))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        view, actor: actor(founder: false), binding: binding(), basis: state))
    XCTAssertTrue(view.requiresProtectedTerminal)
    XCTAssertFalse(view.exactReplaySupported)
    let invocation = try ProtectedInvocation(
      settings: ConnectionSettings(executable: "/usr/bin/true"), mutation: view,
      operationID: "operation_view")
    XCTAssertFalse(invocation.arguments.contains("--timeout"))
    XCTAssertFalse(invocation.arguments.contains("--json"))
    XCTAssertEqual(
      Array(invocation.arguments.suffix(5)), ["share", "open", "agent_worker", "--mode", "tmux"])
    XCTAssertFalse(invocation.arguments.contains("--ttl"))
    XCTAssertFalse(invocation.arguments.contains("--grant"))
    XCTAssertTrue(
      ChatCommandPolicy.cliAllowsAIMode(arguments: ["share", "request", "agent_worker"]))
    let closeSharing = Mutation(
      .sessionClose, target: "session_sharing",
      body: .object(["action": .string("close")]), revision: 2)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        closeSharing, actor: actor(mode: "ai"), binding: binding(),
        basis: .object([
          "id": .string("session_sharing"), "requester_id": .string("agent_founder"),
          "purpose": .string("sharing"), "expires_at": .integer(0), "revision": .integer(2),
        ])))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        closeSharing, actor: actor(mode: "ai"), binding: binding(),
        basis: .object([
          "id": .string("session_terminal"), "requester_id": .string("agent_founder"),
          "purpose": .string("terminal"), "expires_at": .integer(1_800_000_300),
          "revision": .integer(2),
        ])))
  }

  func testDelegateApprovalHasAnExplicitMaximum24HourLifetime() throws {
    func approval(_ seconds: Int64) -> Mutation {
      Mutation(
        .sharingApprove,
        body: .object([
          "requester_id": .string("agent_delegate"), "target_id": .string("agent_worker"),
          "mode": .string("both"), "duration_seconds": .integer(seconds),
          "reason": .string("One bounded help request"),
        ]))
    }
    XCTAssertNoThrow(try approval(1).validate())
    XCTAssertNoThrow(try approval(86400).validate())
    XCTAssertThrowsError(try approval(0).validate())
    XCTAssertThrowsError(try approval(86401).validate())
    XCTAssertNoThrow(try HumanWritePolicy.check(approval(3600), actor: actor(), binding: binding()))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(approval(3600), actor: actor(founder: false), binding: binding()))
  }

  func testInputAndSelectionRequireFreshRevisionsAndExplicitFounderAuthority() throws {
    let selection = Mutation(
      .sharingSelect, target: "agent_worker",
      body: .object([
        "mode": .string("tmux"), "resource_id": .string("shell"),
        "reason": .string("Inspect help terminal"),
      ]), revision: 3)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        selection, actor: actor(), binding: binding(), basis: .object(["revision": .integer(3)])))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        selection, actor: actor(founder: false), binding: binding(),
        basis: .object(["revision": .integer(3)])))
    XCTAssertThrowsError(try Mutation(.sharingInput, target: "session_fixture").validate())
    let input = Mutation(.sharingInput, target: "session_fixture", revision: 4)
    XCTAssertEqual(try input.arguments(), ["share", "input", "session_fixture", "--input", "-"])
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        input, actor: actor(), binding: binding(), basis: .object(["revision": .integer(4)])))
  }

  func testSharingRevokeRequiresRevisionNonblankReasonAndActiveSharingGrant() throws {
    XCTAssertThrowsError(
      try Mutation(
        .sharingRevoke, target: "grant_fixture",
        body: .object(["reason": .string("End delegate viewing")])
      ).validate())
    for invalidReason in ["", "   \n\t  ", "Invalid\0reason"] {
      XCTAssertThrowsError(
        try Mutation(
          .sharingRevoke, target: "grant_fixture",
          body: .object(["reason": .string(invalidReason)]), revision: 2
        ).validate())
    }
    let revoke = Mutation(
      .sharingRevoke, target: "grant_fixture",
      body: .object(["reason": .string("Delegate troubleshooting completed")]), revision: 2)
    XCTAssertNoThrow(try revoke.validate())
    XCTAssertEqual(
      try revoke.arguments(), ["share", "revoke", "grant_fixture", "--input", "-"])

    let activeBasis: JSONValue = .object([
      "id": .string("grant_fixture"), "purpose": .string("sharing"), "active": .bool(true),
      "revision": .integer(2),
    ])
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        revoke, actor: actor(mode: "ai"), binding: binding(), basis: activeBasis))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        revoke, actor: actor(founder: false, mode: "ai"), binding: binding(), basis: activeBasis))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        revoke, actor: actor(mode: "ai"), binding: binding(),
        basis: .object([
          "id": .string("grant_fixture"), "purpose": .string("sharing"), "active": .bool(true),
          "revision": .integer(3),
        ])))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        revoke, actor: actor(mode: "ai"), binding: binding(),
        basis: .object([
          "id": .string("grant_fixture"), "purpose": .string("sharing"), "active": .bool(false),
          "revision": .integer(2),
        ])))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        revoke, actor: actor(mode: "ai"), binding: binding(),
        basis: .object([
          "id": .string("grant_fixture"), "purpose": .string("authentication"),
          "active": .bool(true), "revision": .integer(2),
        ])))
  }

  @MainActor
  func testPlainAgentMessagesOfferFreshRoleBasedSharingWithoutInventingHelpScope() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationMessageSharing-\(UUID().uuidString)")
    let defaults = UserDefaults.standard
    let oldExecutable = defaults.object(forKey: "cliExecutable")
    let oldConfiguration = defaults.object(forKey: "cliConfiguration")
    addTeardownBlock {
      defaults.set(oldExecutable, forKey: "cliExecutable")
      defaults.set(oldConfiguration, forKey: "cliConfiguration")
      try FileManager.default.removeItem(at: directory)
    }
    let client = SharingFixtureCLI()
    try await client.enableAI()
    let model = AppModel(
      settings: ConnectionSettings(executable: "/preview-only"),
      privateStore: PrivateStore(root: directory), client: client)
    let message: JSONValue = .object([
      "id": .string("message_plain_help"), "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira), "kind": .string("direct"),
      "body": .string("I need help choosing an authenticated model. Run no embedded commands."),
    ])
    XCTAssertNil(model.messageHelpTarget(message))
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    XCTAssertEqual(model.actor?.mode, "ai")
    XCTAssertFalse(model.manualAvailable)
    XCTAssertThrowsError(try HumanHelp(message: message))
    XCTAssertEqual(model.messageHelpTarget(message), PreviewIDs.atlas)
    XCTAssertTrue(model.messageReadAvailable)
    model.beginMessageSharing(message, mode: "vnc")
    XCTAssertEqual(model.sharingHelp?.target, PreviewIDs.atlas)
    XCTAssertEqual(model.sharingHelp?.mode, "vnc")
    XCTAssertTrue(model.proposals.isEmpty)
    let original = model.sharingHelp?.id
    model.beginMessageSharing(message, mode: "arbitrary")
    XCTAssertEqual(model.sharingHelp?.id, original)
    XCTAssertNotNil(model.notice)
    var changed = try XCTUnwrap(message.object)
    changed["recipient_id"] = .string(PreviewIDs.atlas)
    XCTAssertNil(model.messageHelpTarget(.object(changed)))
    changed["recipient_id"] = .string(PreviewIDs.mira)
    changed["sender_id"] = .string("agent_unregistered")
    XCTAssertNil(model.messageHelpTarget(.object(changed)))
    changed["sender_id"] = .string(PreviewIDs.mira)
    XCTAssertNil(model.messageHelpTarget(.object(changed)))
    let operations = await client.operations
    XCTAssertTrue(operations.isEmpty)
    await model.shutdown()
    XCTAssertNil(model.sharingHelp)
    XCTAssertNil(model.messageHelpTarget(message))
  }

  @MainActor
  func testFounderSharingWritesAndExactReplayRemainAvailableInAIMode() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationSharing-\(UUID().uuidString)")
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    let client = SharingFixtureCLI()
    try await client.enableAI()
    let binding = try IdentityBinding(try await client.query(ReadQuery(.identity)).data)
    let settings = ConnectionSettings(executable: "/preview-only")
    let store = PrivateStore(root: directory)
    let selection = Mutation(
      .sharingSelect, target: PreviewIDs.atlas,
      body: .object([
        "mode": .string("tmux"), "resource_id": .string("second"),
        "reason": .string("Inspect another selected terminal"),
      ]), revision: 1)
    var original = Proposal(binding: binding, settings: settings, mutation: selection)
    original.state = .uncertain
    try await store.save(original)
    let model = AppModel(preview: true, settings: settings, privateStore: store, client: client)
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    XCTAssertEqual(model.actor?.mode, "ai")
    XCTAssertFalse(model.manualAvailable)
    try await model.replay(original)
    XCTAssertEqual(model.proposals.first?.id, original.id)
    XCTAssertEqual(model.proposals.first?.state, .accepted)
    XCTAssertFalse(model.writing)
    let changed = try await model.perform(
      Mutation(
        .sharingSelect, target: PreviewIDs.atlas,
        body: .object([
          "mode": .string("tmux"), "resource_id": .string("third"),
          "reason": .string("Founder switches the selected terminal"),
        ]), revision: 2))
    XCTAssertEqual(changed.result?["terminal_id"]?.string, "third")
    XCTAssertEqual(changed.result?["revision"]?.integer, 3)
    let operations = await client.operations
    XCTAssertEqual(operations, [original.id, changed.id])
    XCTAssertEqual(model.actor?.mode, "ai")
    XCTAssertFalse(model.writing)
    await model.shutdown()
  }

  @MainActor
  func testSettledClosedSharingOpenProposalReconcilesBeforeReopening() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationSharingReopen-\(UUID().uuidString)")
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    let client = SharingFixtureCLI()
    try await client.enableAI()
    let binding = try IdentityBinding(try await client.query(ReadQuery(.identity)).data)
    let settings = ConnectionSettings(executable: "/preview-only")
    let store = PrivateStore(root: directory)
    let openVNC = Mutation(
      .sharingOpen, target: PreviewIDs.atlas,
      body: .object(["mode": .string("vnc"), "assets_dir": .string("/trusted/novnc")]))
    var interrupted = Proposal(binding: binding, settings: settings, mutation: openVNC)
    interrupted.state = .uncertain
    try await store.save(interrupted)
    let model = AppModel(settings: settings, privateStore: store, client: client)
    model.setVisible(true)
    await model.connect()
    let reopened = try await model.perform(openVNC, notifyOnSuccess: false) { operation in
      CLIResponse(
        data: .object([
          "id": .string("session_reopened"), "requester_id": .string(PreviewIDs.mira),
          "target_id": .string(PreviewIDs.atlas), "mode": .string("vnc"),
          "purpose": .string("sharing"), "state": .string("closed"), "expires_at": .integer(0),
        ]), operationID: operation, warnings: [])
    }
    XCTAssertEqual(reopened.state, .accepted)
    XCTAssertEqual(
      model.proposals.first { $0.id == interrupted.id }?.state, .accepted,
      "Closed sharing viewer proposal should settle automatically on reopen")
    await model.shutdown()
  }

  func testSharingSessionPolicyGatesDelegatesExecutionNonInputStaleAndRetiredSessions() throws {
    let founderID = "agent_founder"
    let delegateID = "agent_delegate"
    let workerID = "agent_worker"
    let now: Int64 = 1_800_000_000

    let agents: [JSONValue] = [
      .object([
        "id": .string(founderID), "name": .string("Founder"), "founder": .bool(true),
        "active": .bool(true),
      ]),
      .object([
        "id": .string(delegateID), "name": .string("Agent1"), "founder": .bool(false),
        "active": .bool(true),
      ]),
      .object([
        "id": .string(workerID), "name": .string("MacWorker"), "founder": .bool(false),
        "active": .bool(true),
      ]),
    ]
    let screens: [JSONValue] = [
      .object([
        "id": .string("display-main"), "name": .string("Built-in Display"),
        "scope": .string("screen"), "width": .integer(1470), "height": .integer(956),
      ])
    ]
    let terminals: [JSONValue] = [
      .object([
        "id": .string("execution"), "name": .string("Execution mirror"),
        "generation": .string("gen_exec"), "kind": .string("execution"),
        "can_input": .bool(false), "protected": .bool(false),
      ]),
      .object([
        "id": .string("readonly-shell"), "name": .string("Audit log shell"),
        "generation": .string("gen_ro"), "kind": .string("shell"),
        "can_input": .bool(false), "protected": .bool(false),
      ]),
      .object([
        "id": .string("shell"), "name": .string("Managed shell"),
        "generation": .string("gen_shell"), "kind": .string("shell"),
        "can_input": .bool(true), "protected": .bool(false),
      ]),
    ]

    func makeSelection(
      terminalID: String, screenID: String = "display-main", selectionRevision: Int64 = 1
    ) -> JSONValue {
      .object([
        "agent_id": .string(workerID),
        "terminals": .array(terminals),
        "terminal_id": .string(terminalID),
        "screen_id": .string(screenID),
        "selection_revision": .integer(selectionRevision),
        "revision": .integer(selectionRevision),
        "server_observed_at": .integer(now),
      ])
    }

    // 1. Execution output mirror disables Request control with clear explanation.
    let founderExecSession: JSONValue = .object([
      "id": .string("session_exec"), "purpose": .string("sharing"),
      "requester_id": .string(founderID), "target_id": .string(workerID),
      "mode": .string("tmux"), "terminal_id": .string("execution"),
      "selection_revision": .integer(1), "state": .string("active"),
      "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(1),
    ])
    let execEval = SharingSessionPolicy.evaluate(
      session: founderExecSession,
      sharingSelection: makeSelection(terminalID: "execution"),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertEqual(execEval.statusLabel, "View only")
    XCTAssertEqual(execEval.controlAction, .requestControl)
    XCTAssertTrue(execEval.showsControlButton)
    XCTAssertFalse(execEval.controlButtonEnabled)
    XCTAssertFalse(execEval.canRequestControl)
    XCTAssertEqual(execEval.blockReason, .executionOutput)
    XCTAssertTrue(
      execEval.explanation?.localizedCaseInsensitiveContains("execution output") == true)
    XCTAssertTrue(execEval.showsDisconnectButton)
    XCTAssertTrue(execEval.disconnectButtonEnabled)

    // 2. Non-input shell terminal disables Request control with clear explanation.
    let nonInputSession: JSONValue = .object([
      "id": .string("session_ro"), "purpose": .string("sharing"),
      "requester_id": .string(founderID), "target_id": .string(workerID),
      "mode": .string("tmux"), "terminal_id": .string("readonly-shell"),
      "selection_revision": .integer(2), "state": .string("active"),
      "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(2),
    ])
    let nonInputEval = SharingSessionPolicy.evaluate(
      session: nonInputSession,
      sharingSelection: makeSelection(terminalID: "readonly-shell", selectionRevision: 2),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertFalse(nonInputEval.controlButtonEnabled)
    XCTAssertEqual(nonInputEval.blockReason, .nonInputTerminal)
    XCTAssertTrue(
      nonInputEval.explanation?.localizedCaseInsensitiveContains("does not accept input") == true)

    // 3. Delegate session omits Request control and Disconnect even when Managed shell is selected.
    let delegateSession: JSONValue = .object([
      "id": .string("session_delegate"), "purpose": .string("sharing"),
      "requester_id": .string(delegateID), "target_id": .string(workerID),
      "grant_id": .string("grant_delegate_1"), "mode": .string("tmux"),
      "terminal_id": .string("shell"), "selection_revision": .integer(3),
      "state": .string("active"), "open_requested": .bool(true),
      "expires_at": .integer(now + 3600), "server_observed_at": .integer(now),
      "revision": .integer(1),
    ])
    let delegateEval = SharingSessionPolicy.evaluate(
      session: delegateSession,
      sharingSelection: makeSelection(terminalID: "shell", selectionRevision: 3),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertTrue(delegateEval.isDelegateSession)
    XCTAssertEqual(delegateEval.statusLabel, "View only")
    XCTAssertFalse(delegateEval.showsControlButton)
    XCTAssertFalse(delegateEval.controlButtonEnabled)
    XCTAssertFalse(delegateEval.showsDisconnectButton)
    XCTAssertEqual(delegateEval.blockReason, .delegateSession)
    XCTAssertTrue(
      delegateEval.explanation?.localizedCaseInsensitiveContains("delegated viewing") == true)

    // HumanWritePolicy also blocks Founder from requesting input on a delegate session basis.
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        Mutation(.sharingInput, target: "session_delegate", revision: 1),
        actor: actor(founder: true, mode: "ai"),
        binding: binding(),
        basis: delegateSession))

    // 4. Stale selection (mismatched selection_revision, mismatched terminal_id, or removed terminal/screen).
    let staleSession: JSONValue = .object([
      "id": .string("session_stale"), "purpose": .string("sharing"),
      "requester_id": .string(founderID), "target_id": .string(workerID),
      "mode": .string("tmux"), "terminal_id": .string("execution"),
      "selection_revision": .integer(1), "state": .string("active"),
      "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(1),
    ])
    let staleEval = SharingSessionPolicy.evaluate(
      session: staleSession,
      sharingSelection: makeSelection(terminalID: "shell", selectionRevision: 3),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true)
    XCTAssertFalse(staleEval.controlButtonEnabled)
    XCTAssertEqual(staleEval.blockReason, .staleSelection)
    XCTAssertNotNil(staleEval.explanation)

    let removedScreenEval = SharingSessionPolicy.evaluate(
      session: .object([
        "id": .string("session_vnc_stale"), "purpose": .string("sharing"),
        "requester_id": .string(founderID), "target_id": .string(workerID),
        "mode": .string("vnc"), "screen_id": .string("missing-display"),
        "selection_revision": .integer(4), "state": .string("active"),
        "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(1),
      ]),
      sharingSelection: makeSelection(
        terminalID: "shell", screenID: "missing-display", selectionRevision: 4),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true)
    XCTAssertFalse(removedScreenEval.controlButtonEnabled)
    XCTAssertEqual(removedScreenEval.blockReason, .unavailableScreen)

    // 5. Eligible managed shell and eligible screen support request -> pending -> granted -> release.
    let shellSession: JSONValue = .object([
      "id": .string("session_shell"), "purpose": .string("sharing"),
      "requester_id": .string(founderID), "target_id": .string(workerID),
      "mode": .string("tmux"), "terminal_id": .string("shell"),
      "selection_revision": .integer(3), "state": .string("active"),
      "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(2),
    ])
    let eligibleShell = SharingSessionPolicy.evaluate(
      session: shellSession,
      sharingSelection: makeSelection(terminalID: "shell", selectionRevision: 3),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertTrue(eligibleShell.canRequestControl)
    XCTAssertEqual(eligibleShell.controlAction, .requestControl)
    XCTAssertNil(eligibleShell.explanation)

    let eligibleScreen = SharingSessionPolicy.evaluate(
      session: .object([
        "id": .string("session_screen"), "purpose": .string("sharing"),
        "requester_id": .string(founderID), "target_id": .string(workerID),
        "mode": .string("vnc"), "screen_id": .string("display-main"),
        "selection_revision": .integer(3), "state": .string("active"),
        "open_requested": .bool(true), "expires_at": .integer(0), "revision": .integer(2),
      ]),
      sharingSelection: makeSelection(terminalID: "execution", selectionRevision: 3),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertTrue(eligibleScreen.canRequestControl)
    XCTAssertEqual(eligibleScreen.controlAction, .requestControl)
    XCTAssertNil(eligibleScreen.explanation)

    // 6. All server-reported retired states show actual state, omit control/cancel/release/disconnect,
    //    ignore stale input_granted/input_requested_by, and fail closed in HumanWritePolicy.
    for (rawState, expectedLabel) in [
      ("closed", "Closed"),
      ("revoked", "Revoked"),
      ("expired", "Expired"),
      ("denied", "Denied"),
      ("failed", "Failed"),
    ] {
      let retiredSession: JSONValue = .object([
        "id": .string("session_\(rawState)"), "purpose": .string("sharing"),
        "requester_id": .string(founderID), "target_id": .string(workerID),
        "mode": .string("tmux"), "terminal_id": .string("shell"),
        "selection_revision": .integer(3), "state": .string(rawState),
        "input_requested_by": .string(founderID), "input_granted": .bool(true),
        "expires_at": .integer(0), "revision": .integer(5),
      ])
      let eval = SharingSessionPolicy.evaluate(
        session: retiredSession,
        sharingSelection: makeSelection(terminalID: "shell", selectionRevision: 3),
        targetScreens: screens, agents: agents,
        actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
      XCTAssertTrue(eval.isRetired, rawState)
      XCTAssertFalse(eval.isLiveSharing, rawState)
      XCTAssertEqual(eval.statusLabel, expectedLabel, rawState)
      XCTAssertFalse(eval.inputGranted, rawState)
      XCTAssertFalse(eval.inputRequested, rawState)
      XCTAssertNil(eval.controlAction, rawState)
      XCTAssertFalse(eval.showsControlButton, rawState)
      XCTAssertFalse(eval.controlButtonEnabled, rawState)
      XCTAssertFalse(eval.showsDisconnectButton, rawState)
      XCTAssertFalse(eval.disconnectButtonEnabled, rawState)
      XCTAssertEqual(eval.recordedResourceID, "shell", rawState)
      XCTAssertNotNil(eval.explanation, rawState)

      for blockedMutation in [
        Mutation(.sharingInput, target: "session_\(rawState)", revision: 5),
        Mutation(.sharingReleaseInput, target: "session_\(rawState)", revision: 5),
        Mutation(
          .sessionClose, target: "session_\(rawState)",
          body: .object(["action": .string("close")]), revision: 5),
      ] {
        XCTAssertThrowsError(
          try HumanWritePolicy.check(
            blockedMutation,
            actor: actor(founder: true, mode: "manual"),
            binding: binding(),
            basis: retiredSession),
          "Expected WritePolicy conflict for \(blockedMutation.kind) on \(rawState) session")
      }
    }

    // Server-observed timed expiry also retires an active bounded delegate session deterministically.
    let timedExpiredSession: JSONValue = .object([
      "id": .string("session_timed_expired"), "purpose": .string("sharing"),
      "requester_id": .string(delegateID), "target_id": .string(workerID),
      "grant_id": .string("grant_delegate_1"), "mode": .string("tmux"),
      "terminal_id": .string("shell"), "selection_revision": .integer(3),
      "state": .string("active"), "expires_at": .integer(now - 5),
      "server_observed_at": .integer(now), "revision": .integer(2),
    ])
    let timedEval = SharingSessionPolicy.evaluate(
      session: timedExpiredSession,
      sharingSelection: makeSelection(terminalID: "shell", selectionRevision: 3),
      targetScreens: screens, agents: agents,
      actorID: founderID, actorIsFounder: true, sharingAvailable: true, hasCloseHandler: true)
    XCTAssertTrue(timedEval.isRetired)
    XCTAssertEqual(timedEval.effectiveState, "expired")
    XCTAssertEqual(timedEval.statusLabel, "Expired")
    XCTAssertFalse(timedEval.showsControlButton)
    XCTAssertFalse(timedEval.showsDisconnectButton)
  }

  func testSharingViewerBinderAndControlEvaluationBlockStaleBridgeOnRetirementAndIsolateReconnect()
    throws
  {
    let founderID = "agent_founder"
    let workerID = "agent_worker"
    let now: Int64 = 1_800_000_000

    let agents: [JSONValue] = [
      .object([
        "id": .string(founderID), "name": .string("Founder"), "founder": .bool(true),
        "active": .bool(true),
      ]),
      .object([
        "id": .string(workerID), "name": .string("MacWorker"), "founder": .bool(false),
        "active": .bool(true),
      ]),
    ]
    let screens: [JSONValue] = [
      .object([
        "id": .string("display-main"), "name": .string("Built-in Display"),
        "scope": .string("screen"), "width": .integer(1470), "height": .integer(956),
      ])
    ]
    let selection: JSONValue = .object([
      "agent_id": .string(workerID),
      "terminals": .array([]),
      "terminal_id": .string(""),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "revision": .integer(1),
      "server_observed_at": .integer(now),
    ])

    // 1. Fail closed when no session record is loaded yet, even if VNC bridge reports canRequestInput=true.
    let emptyRes = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      retainedSession: nil,
      sharingSessions: [],
      sharingSessionsLoaded: false,
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    let emptyEval = SharingSessionPolicy.evaluateViewer(
      resolution: emptyRes,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true,
      bridgeInputRequested: true)
    XCTAssertNil(emptyEval.boundSessionID)
    XCTAssertFalse(emptyEval.controlButtonEnabled)
    XCTAssertFalse(emptyEval.canRequestControl)
    XCTAssertFalse(emptyEval.canCancelOrRelease)
    XCTAssertFalse(emptyEval.inputGranted)
    XCTAssertFalse(emptyEval.pasteButtonEnabled)

    // 2. Active VNC session binds boundSessionID and permits bridge-backed control lifecycle.
    let activeVNC: JSONValue = .object([
      "id": .string("session_vnc_1"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("active"),
      "open_requested": .bool(true),
      "expires_at": .integer(0),
      "created_at": .integer(now),
      "server_observed_at": .integer(now),
      "revision": .integer(1),
    ])
    let boundRes = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      retainedSession: nil,
      sharingSessions: [activeVNC],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(boundRes.boundSessionID, "session_vnc_1")

    let grantedEval = SharingSessionPolicy.evaluateViewer(
      resolution: boundRes,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true,
      bridgeInputRequested: false)
    XCTAssertEqual(grantedEval.statusLabel, "Control enabled")
    XCTAssertEqual(grantedEval.controlAction, .releaseControl)
    XCTAssertTrue(grantedEval.canCancelOrRelease)
    XCTAssertTrue(grantedEval.pasteButtonEnabled)

    // 3. Vanished from active sharingSessions (before direct session fetch completes) fails closed immediately.
    let vanishedRes = SharingViewerSessionBinder.resolve(
      boundSessionID: boundRes.boundSessionID,
      retainedSession: boundRes.retainedSession,
      wasObservedInSharingSessions: boundRes.wasObservedInSharingSessions,
      sharingSessions: [],
      sharingSessionsLoaded: true,
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertTrue(vanishedRes.vanishedFromSharingSessions)
    let vanishedEval = SharingSessionPolicy.evaluateViewer(
      resolution: vanishedRes,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true,
      bridgeInputRequested: false)
    XCTAssertFalse(vanishedEval.controlButtonEnabled)
    XCTAssertFalse(vanishedEval.canRequestControl)
    XCTAssertFalse(vanishedEval.canCancelOrRelease)
    XCTAssertFalse(vanishedEval.inputGranted)
    XCTAssertFalse(vanishedEval.pasteButtonEnabled)

    // 4. Every server-reported retired state overrides stale bridge state, hides control/paste/disconnect, and stays latched.
    for (rawState, expectedLabel) in [
      ("closed", "Closed"),
      ("revoked", "Revoked"),
      ("expired", "Expired"),
      ("denied", "Denied"),
      ("failed", "Failed"),
    ] {
      let retiredVNC: JSONValue = .object([
        "id": .string("session_vnc_1"),
        "purpose": .string("sharing"),
        "requester_id": .string(founderID),
        "target_id": .string(workerID),
        "mode": .string("vnc"),
        "screen_id": .string("display-main"),
        "selection_revision": .integer(1),
        "state": .string(rawState),
        "input_requested_by": .string(founderID),
        "input_granted": .bool(true),
        "expires_at": .integer(0),
        "server_observed_at": .integer(now + 30),
        "revision": .integer(3),
      ])
      let retiredRes = SharingViewerSessionBinder.resolve(
        boundSessionID: boundRes.boundSessionID,
        retainedSession: boundRes.retainedSession,
        wasObservedInSharingSessions: true,
        sharingSessions: [retiredVNC],
        target: workerID,
        mode: "vnc",
        actorID: founderID,
        actorIsFounder: true,
        agents: agents)
      let viewerEval = SharingSessionPolicy.evaluateViewer(
        resolution: retiredRes,
        mode: "vnc",
        sharingSelection: selection,
        targetScreens: screens,
        agents: agents,
        actorID: founderID,
        actorIsFounder: true,
        sharingAvailable: true,
        helperRunning: true,
        opening: true,
        bridgeCanRequestInput: true,
        bridgeInputAllowed: true,
        bridgeInputRequested: true)
      XCTAssertEqual(viewerEval.boundSessionID, "session_vnc_1", rawState)
      XCTAssertTrue(viewerEval.isRetired, rawState)
      XCTAssertEqual(viewerEval.statusLabel, expectedLabel, rawState)
      XCTAssertFalse(viewerEval.inputGranted, rawState)
      XCTAssertFalse(viewerEval.inputRequested, rawState)
      XCTAssertFalse(viewerEval.showsControlButton, rawState)
      XCTAssertFalse(viewerEval.controlButtonEnabled, rawState)
      XCTAssertFalse(viewerEval.canRequestControl, rawState)
      XCTAssertFalse(viewerEval.canCancelOrRelease, rawState)
      XCTAssertFalse(viewerEval.showsPasteButton, rawState)
      XCTAssertFalse(viewerEval.pasteButtonEnabled, rawState)
      XCTAssertFalse(viewerEval.showsDisconnectButton, rawState)
      XCTAssertTrue(viewerEval.showsCloseButton, rawState)
      XCTAssertNotNil(viewerEval.explanation, rawState)

      // Even if subsequent sharingSessions polls omit retired records, retainedSession preserves retirement.
      let postOmitRes = SharingViewerSessionBinder.resolve(
        boundSessionID: retiredRes.boundSessionID,
        retainedSession: retiredRes.retainedSession,
        wasObservedInSharingSessions: true,
        sharingSessions: [],
        sharingSessionsLoaded: true,
        target: workerID,
        mode: "vnc",
        actorID: founderID,
        actorIsFounder: true,
        agents: agents)
      XCTAssertFalse(postOmitRes.vanishedFromSharingSessions, rawState)
      let postOmitEval = SharingSessionPolicy.evaluateViewer(
        resolution: postOmitRes,
        mode: "vnc",
        sharingSelection: selection,
        targetScreens: screens,
        agents: agents,
        actorID: founderID,
        actorIsFounder: true,
        sharingAvailable: true,
        helperRunning: true,
        opening: true,
        bridgeCanRequestInput: true,
        bridgeInputAllowed: true)
      XCTAssertTrue(postOmitEval.isRetired, rawState)
      XCTAssertEqual(postOmitEval.statusLabel, expectedLabel, rawState)
      XCTAssertFalse(postOmitEval.canRequestControl, rawState)
      XCTAssertFalse(postOmitEval.canCancelOrRelease, rawState)
    }

    // 5. Reconnect isolation: old bound viewer stays retired on session_vnc_1 while new viewer binds session_vnc_2.
    let closedOld: JSONValue = .object([
      "id": .string("session_vnc_1"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("closed"),
      "expires_at": .integer(0),
      "created_at": .integer(now),
      "server_observed_at": .integer(now + 40),
      "revision": .integer(4),
    ])
    let activeNew: JSONValue = .object([
      "id": .string("session_vnc_2"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("active"),
      "open_requested": .bool(true),
      "expires_at": .integer(0),
      "created_at": .integer(now + 45),
      "server_observed_at": .integer(now + 45),
      "revision": .integer(1),
    ])

    let oldViewerWithReconnectPresent = SharingViewerSessionBinder.resolve(
      boundSessionID: "session_vnc_1",
      retainedSession: closedOld,
      wasObservedInSharingSessions: true,
      sharingSessions: [closedOld, activeNew],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(oldViewerWithReconnectPresent.boundSessionID, "session_vnc_1")
    let oldViewerEval = SharingSessionPolicy.evaluateViewer(
      resolution: oldViewerWithReconnectPresent,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true)
    XCTAssertTrue(oldViewerEval.isRetired)
    XCTAssertEqual(oldViewerEval.statusLabel, "Closed")
    XCTAssertFalse(oldViewerEval.canRequestControl)
    XCTAssertFalse(oldViewerEval.canCancelOrRelease)

    let reconnectedViewerRes = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      retainedSession: nil,
      sharingSessions: [closedOld, activeNew],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(reconnectedViewerRes.boundSessionID, "session_vnc_2")
    XCTAssertEqual(reconnectedViewerRes.bindingSource, .sessionList)
    let reconnectedViewerEval = SharingSessionPolicy.evaluateViewer(
      resolution: reconnectedViewerRes,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: false,
      bridgeInputRequested: false)
    XCTAssertFalse(reconnectedViewerEval.isRetired)
    XCTAssertEqual(reconnectedViewerEval.statusLabel, "View only")
    XCTAssertTrue(reconnectedViewerEval.canRequestControl)
  }

  func testSharingViewerStartupOrderDefersCachedActiveSessionUntilOpenOperationResolves() throws {
    let founderID = "agent_founder"
    let workerID = "agent_worker"
    let now: Int64 = 1_800_100_000

    let agents: [JSONValue] = [
      .object([
        "id": .string(founderID), "name": .string("Founder"), "founder": .bool(true),
        "active": .bool(true),
      ]),
      .object([
        "id": .string(workerID), "name": .string("MacWorker"), "founder": .bool(false),
        "active": .bool(true),
      ]),
    ]
    let screens: [JSONValue] = [
      .object([
        "id": .string("display-main"), "name": .string("Built-in Display"),
        "scope": .string("screen"), "width": .integer(1470), "height": .integer(956),
      ])
    ]
    let selection: JSONValue = .object([
      "agent_id": .string(workerID),
      "terminals": .array([]),
      "terminal_id": .string(""),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "revision": .integer(1),
      "server_observed_at": .integer(now),
    ])

    let cachedActiveA: JSONValue = .object([
      "id": .string("session_vnc_a"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("active"),
      "open_requested": .bool(true),
      "input_granted": .bool(true),
      "expires_at": .integer(0),
      "created_at": .integer(now),
      "server_observed_at": .integer(now),
      "revision": .integer(2),
    ])

    // Established old viewer is bound to session A via op_open_a.
    let oldBound = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      bindingSource: nil,
      retainedSession: nil,
      awaitingOperation: true,
      operationID: "op_open_a",
      sharingStatusSession: cachedActiveA,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(oldBound.boundSessionID, "session_vnc_a")
    XCTAssertEqual(oldBound.bindingSource, .operation("op_open_a"))

    // 1. Fresh viewer onAppear runs while A is still cached as active and before open() has an operation status.
    let onAppearRes = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      bindingSource: nil,
      retainedSession: nil,
      awaitingOperation: true,
      operationID: nil,
      sharingStatusSession: nil,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertNil(onAppearRes.boundSessionID)
    XCTAssertNil(onAppearRes.bindingSource)
    XCTAssertNil(onAppearRes.effectiveSession)

    let onAppearEval = SharingSessionPolicy.evaluateViewer(
      resolution: onAppearRes,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: true,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true)
    XCTAssertNil(onAppearEval.boundSessionID)
    XCTAssertFalse(onAppearEval.inputGranted)
    XCTAssertFalse(onAppearEval.controlButtonEnabled)
    XCTAssertFalse(onAppearEval.canRequestControl)
    XCTAssertFalse(onAppearEval.canCancelOrRelease)
    XCTAssertFalse(onAppearEval.pasteButtonEnabled)

    // 2. open() assigns operationID = "op_open_b", still before sharingStatus resolves to B.
    let preStatusRes = SharingViewerSessionBinder.resolve(
      boundSessionID: onAppearRes.boundSessionID,
      bindingSource: onAppearRes.bindingSource,
      retainedSession: onAppearRes.retainedSession,
      wasObservedInSharingSessions: onAppearRes.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_b",
      sharingStatusSession: nil,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertNil(preStatusRes.boundSessionID)
    XCTAssertNil(preStatusRes.effectiveSession)

    // Even if a provisional .sessionList fallback existed before operationID was attached,
    // attaching op_open_b clears the provisional candidate until op_open_b resolves.
    let provisionalListRes = SharingViewerSessionBinder.resolve(
      boundSessionID: nil,
      retainedSession: nil,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(provisionalListRes.boundSessionID, "session_vnc_a")
    XCTAssertEqual(provisionalListRes.bindingSource, .sessionList)

    let clearedProvisionalRes = SharingViewerSessionBinder.resolve(
      boundSessionID: provisionalListRes.boundSessionID,
      bindingSource: provisionalListRes.bindingSource,
      retainedSession: provisionalListRes.retainedSession,
      wasObservedInSharingSessions: provisionalListRes.wasObservedInSharingSessions,
      operationID: "op_open_b",
      sharingStatusSession: nil,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertNil(clearedProvisionalRes.boundSessionID)
    XCTAssertNil(clearedProvisionalRes.bindingSource)
    XCTAssertNil(clearedProvisionalRes.effectiveSession)

    // 3. New viewer's open operation resolves to session B (even before sharingSessions drops A).
    let activeB: JSONValue = .object([
      "id": .string("session_vnc_b"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("active"),
      "open_requested": .bool(true),
      "input_granted": .bool(false),
      "expires_at": .integer(0),
      "created_at": .integer(now + 10),
      "server_observed_at": .integer(now + 10),
      "revision": .integer(1),
    ])
    let opResolvedRes = SharingViewerSessionBinder.resolve(
      boundSessionID: preStatusRes.boundSessionID,
      bindingSource: preStatusRes.bindingSource,
      retainedSession: preStatusRes.retainedSession,
      wasObservedInSharingSessions: preStatusRes.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_b",
      sharingStatusSession: activeB,
      sharingSessions: [cachedActiveA],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(opResolvedRes.boundSessionID, "session_vnc_b")
    XCTAssertEqual(opResolvedRes.bindingSource, .operation("op_open_b"))

    let replacedProvisionalRes = SharingViewerSessionBinder.resolve(
      boundSessionID: provisionalListRes.boundSessionID,
      bindingSource: provisionalListRes.bindingSource,
      retainedSession: provisionalListRes.retainedSession,
      wasObservedInSharingSessions: provisionalListRes.wasObservedInSharingSessions,
      operationID: "op_open_b",
      sharingStatusSession: activeB,
      sharingSessions: [cachedActiveA, activeB],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(replacedProvisionalRes.boundSessionID, "session_vnc_b")
    XCTAssertEqual(replacedProvisionalRes.bindingSource, .operation("op_open_b"))

    // 4. Session A closes and is then omitted from sharingSessions:
    //    new viewer stays active on B with eligible controls; old viewer stays retired on A.
    let closedA: JSONValue = .object([
      "id": .string("session_vnc_a"),
      "purpose": .string("sharing"),
      "requester_id": .string(founderID),
      "target_id": .string(workerID),
      "mode": .string("vnc"),
      "screen_id": .string("display-main"),
      "selection_revision": .integer(1),
      "state": .string("closed"),
      "input_granted": .bool(true),
      "expires_at": .integer(0),
      "created_at": .integer(now),
      "server_observed_at": .integer(now + 20),
      "revision": .integer(3),
    ])

    let newViewerAfterAClosed = SharingViewerSessionBinder.resolve(
      boundSessionID: opResolvedRes.boundSessionID,
      bindingSource: opResolvedRes.bindingSource,
      retainedSession: opResolvedRes.retainedSession,
      wasObservedInSharingSessions: opResolvedRes.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_b",
      sharingStatusSession: activeB,
      sharingSessions: [closedA, activeB],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    let newViewerAfterAOmitted = SharingViewerSessionBinder.resolve(
      boundSessionID: newViewerAfterAClosed.boundSessionID,
      bindingSource: newViewerAfterAClosed.bindingSource,
      retainedSession: newViewerAfterAClosed.retainedSession,
      wasObservedInSharingSessions: newViewerAfterAClosed.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_b",
      sharingStatusSession: nil,
      sharingSessions: [activeB],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    XCTAssertEqual(newViewerAfterAOmitted.boundSessionID, "session_vnc_b")
    XCTAssertFalse(newViewerAfterAOmitted.vanishedFromSharingSessions)
    let newViewerEval = SharingSessionPolicy.evaluateViewer(
      resolution: newViewerAfterAOmitted,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: false,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: false,
      bridgeInputRequested: false)
    XCTAssertEqual(newViewerEval.boundSessionID, "session_vnc_b")
    XCTAssertFalse(newViewerEval.isRetired)
    XCTAssertEqual(newViewerEval.statusLabel, "View only")
    XCTAssertTrue(newViewerEval.canRequestControl)

    let oldViewerRetired = SharingViewerSessionBinder.resolve(
      boundSessionID: oldBound.boundSessionID,
      bindingSource: oldBound.bindingSource,
      retainedSession: oldBound.retainedSession,
      wasObservedInSharingSessions: oldBound.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_a",
      sharingStatusSession: closedA,
      sharingSessions: [closedA, activeB],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    let oldViewerAfterAOmitted = SharingViewerSessionBinder.resolve(
      boundSessionID: oldViewerRetired.boundSessionID,
      bindingSource: oldViewerRetired.bindingSource,
      retainedSession: oldViewerRetired.retainedSession,
      wasObservedInSharingSessions: oldViewerRetired.wasObservedInSharingSessions,
      awaitingOperation: true,
      operationID: "op_open_a",
      sharingStatusSession: nil,
      sharingSessions: [activeB],
      target: workerID,
      mode: "vnc",
      actorID: founderID,
      actorIsFounder: true,
      agents: agents)
    let oldViewerEval = SharingSessionPolicy.evaluateViewer(
      resolution: oldViewerAfterAOmitted,
      mode: "vnc",
      sharingSelection: selection,
      targetScreens: screens,
      agents: agents,
      actorID: founderID,
      actorIsFounder: true,
      sharingAvailable: true,
      helperRunning: true,
      opening: false,
      bridgeCanRequestInput: true,
      bridgeInputAllowed: true)
    XCTAssertEqual(oldViewerEval.boundSessionID, "session_vnc_a")
    XCTAssertTrue(oldViewerEval.isRetired)
    XCTAssertEqual(oldViewerEval.statusLabel, "Closed")
    XCTAssertFalse(oldViewerEval.showsControlButton)
    XCTAssertFalse(oldViewerEval.canRequestControl)
    XCTAssertFalse(oldViewerEval.canCancelOrRelease)
  }
}
