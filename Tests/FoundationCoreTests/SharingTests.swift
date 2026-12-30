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
}
