import Foundation
import XCTest

@testable import FoundationCore

private actor DiagnosticLostResponseCLI: AgentCLI {
  let preview = PreviewCLI()
  var lose = true
  private(set) var ids: [String] = []
  func query(_ query: ReadQuery) async throws -> CLIResponse { try await preview.query(query) }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    ids.append(operationID)
    let result = try await preview.mutate(mutation, operationID: operationID)
    if lose {
      lose = false
      throw CLIFailure(code: "unavailable", message: "Fixture lost the accepted control response.")
    }
    return result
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

private actor SyntheticSessionRecoveryCLI: AgentCLI {
  struct FenceConfig: Sendable {
    var sessionID: String
    var digest: String
    var cleanupProven: Bool = true
    var workSlot: String = "free"
    var sessionState: String = "closed"
  }

  let preview = PreviewCLI()
  private var clock: Int64 = 1_800_000_000
  private var sequence = 0
  private var nextFence: FenceConfig?
  private var operations: [String: JSONValue] = [:]
  private var founderEnabled = true
  private var pauseOperationQuery = false
  private var pausedContinuation: CheckedContinuation<Void, Never>?
  private(set) var mutations: [Mutation] = []

  var repairMutations: [Mutation] {
    mutations.filter { $0.kind == .sessionRepair }
  }

  func configureNextDiagnostic(fence: FenceConfig?) {
    nextFence = fence
  }

  func setFounder(_ founder: Bool) {
    founderEnabled = founder
  }

  func setPauseOnOperationQuery(_ pause: Bool) {
    pauseOperationQuery = pause
    if !pause, let cont = pausedContinuation {
      pausedContinuation = nil
      cont.resume()
    }
  }

  func advanceClock(by seconds: Int64) {
    clock += seconds
    for (id, value) in operations {
      guard case .object(var fields) = value else { continue }
      fields["server_observed_at"] = .integer(clock)
      if let expires = fields["expires_at"]?.integer, clock >= expires,
        ["queued", "checking"].contains(fields["state"]?.string ?? "")
      {
        fields["state"] = .string("expired")
      }
      operations[id] = .object(fields)
    }
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .operation {
      if pauseOperationQuery {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          pausedContinuation = cont
        }
      }
      if var op = operations[query.id], case .object(var fields) = op {
        fields["server_observed_at"] = .integer(clock)
        op = .object(fields)
        operations[query.id] = op
        return CLIResponse(data: op, operationID: nil, warnings: [])
      }
    }
    if query.kind == .status && !founderEnabled {
      var resp = try await preview.query(query)
      if case .object(var root) = resp.data, case .object(var agent) = root["agent"] {
        agent["founder"] = .bool(false)
        root["agent"] = .object(agent)
        resp = CLIResponse(
          data: .object(root), operationID: resp.operationID, warnings: resp.warnings)
      }
      return resp
    }
    return try await preview.query(query)
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try mutation.validate()
    mutations.append(mutation)
    guard founderEnabled else {
      throw CLIFailure(
        code: "permission-denied", message: "Only Founder may submit protected agent controls.")
    }
    if [.diagnosticRefresh, .sessionRepair, .runtimeReset, .nativeRestart].contains(mutation.kind) {
      sequence += 1
      clock += 2
      let hex = String(format: "%032x", sequence)
      let opID = "agent_operation_\(hex)"
      let created = clock
      let expires = created + 900
      let op: JSONValue
      switch mutation.kind {
      case .diagnosticRefresh:
        var observation: [String: JSONValue] = [
          "work_slot": .string(nextFence?.workSlot ?? "free")
        ]
        if let fence = nextFence {
          observation["session_fence"] = .object([
            "session_id": .string(fence.sessionID),
            "fingerprint": .string(fence.digest),
            "cleanup_proven": .bool(fence.cleanupProven),
            "session_state": .string(fence.sessionState),
            "recovery_state": .string(
              fence.cleanupProven && fence.sessionState != "active"
                ? "recoverable" : "cleanup-unproven"),
          ])
        }
        op = .object([
          "version": .integer(1), "id": .string(opID), "revision": .integer(2),
          "kind": .string("diagnostics"), "state": .string("refreshed"),
          "requester_id": .string(PreviewIDs.mira), "target_id": .string(mutation.target),
          "requester_generation": .integer(1), "target_generation": .integer(1),
          "reason": mutation.body["reason"] ?? .string("Founder requested fresh diagnostics"),
          "created_at": .integer(created), "expires_at": .integer(expires),
          "server_observed_at": .integer(created + 1),
          "result": .object([
            "code": .string("observations-collected"),
            "captured_at": .integer(created + 1),
            "mode_at_check": .string("ai"),
            "automation_may_resume": .bool(nextFence == nil),
            "observation": .object(observation),
          ]),
        ])
      case .sessionRepair:
        nextFence = nil
        op = .object([
          "version": .integer(1), "id": .string(opID), "revision": .integer(2),
          "kind": .string("session-recovery"), "state": .string("recovered"),
          "requester_id": .string(PreviewIDs.mira), "target_id": .string(mutation.target),
          "requester_generation": .integer(1), "target_generation": .integer(1),
          "reason": mutation.body["reason"] ?? .string("Recover closed session"),
          "created_at": .integer(created), "expires_at": .integer(expires),
          "server_observed_at": .integer(created + 1),
          "result": .object([
            "code": .string("session-fence-retired"),
            "captured_at": .integer(created + 1),
            "mode_at_check": .string("ai"),
            "automation_may_resume": .bool(true),
          ]),
        ])
      default:
        let kind = mutation.kind == .runtimeReset ? "runtime-reset" : "native-restart"
        op = .object([
          "version": .integer(1), "id": .string(opID), "revision": .integer(1),
          "kind": .string(kind), "state": .string("queued"),
          "requester_id": .string(PreviewIDs.mira), "target_id": .string(mutation.target),
          "requester_generation": .integer(1), "target_generation": .integer(1),
          "reason": mutation.body["reason"] ?? .string("Control"),
          "created_at": .integer(created), "expires_at": .integer(expires),
          "server_observed_at": .integer(created),
        ])
      }
      operations[opID] = op
      return CLIResponse(data: op, operationID: operationID, warnings: [])
    }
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
final class AgentDiagnosticsModelTests: XCTestCase {
  private func fixture(client: (any AgentCLI)? = nil) -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AgentDiagnosticsModel-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, settings: .init(executable: "/fixture/agent-cli"),
      privateStore: PrivateStore(root: root), client: client)
    model.setVisible(true)
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    return model
  }

  func testSavedPerAgentDiagnosticsSurviveDisconnectAndOfflineReopenWithoutControlAuthority()
    async throws
  {
    let model = fixture()
    await model.connect()
    await model.load(ReadQuery(.diagnostics, id: PreviewIDs.atlas))
    let saved = try XCTUnwrap(model.cachedDiagnostics(PreviewIDs.atlas))
    XCTAssertTrue(
      model.proposals.isEmpty,
      "Reading diagnostics must not submit a control or read acknowledgement.")
    model.openAgentDiagnostics(PreviewIDs.atlas)
    XCTAssertEqual(model.section, .diagnostics)
    model.disconnect()
    XCTAssertEqual(model.selectedDiagnosticsAgentID, PreviewIDs.atlas)
    XCTAssertEqual(model.cachedDiagnostics(PreviewIDs.atlas), saved)
    XCTAssertFalse(model.founderAgentControlsAvailable)
    let reopened = AppModel(
      preview: true, settings: model.settings, privateStore: model.privateStore)
    await reopened.loadDiagnosticCache()
    XCTAssertEqual(reopened.cachedDiagnostics(PreviewIDs.atlas), saved)
    XCTAssertFalse(reopened.founderAgentControlsAvailable)
    reopened.settings = .init(executable: "/other/agent-cli")
    XCTAssertNil(reopened.cachedDiagnostics(PreviewIDs.atlas))
  }

  func testUncertainResetCannotBeReplacedAndExactReplayKeepsTheSameOperationInAIMode() async throws
  {
    let client = DiagnosticLostResponseCLI()
    let model = fixture(client: client)
    await model.connect()
    _ = try await client.preview.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Fixture Founder mode")]),
        revision: 1),
      operationID: "fixture-founder-ai")
    await model.load(ReadQuery(.status))
    let reset = Mutation(
      .runtimeReset, target: PreviewIDs.atlas,
      body: .object(["reason": .string("Reset the retained runtime")]))
    do {
      _ = try await model.perform(reset)
      XCTFail("Expected an uncertain original submission")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let original = try XCTUnwrap(model.unresolved.first)
    do {
      _ = try await model.perform(
        Mutation(
          .runtimeReset, target: PreviewIDs.atlas,
          body: .object(["reason": .string("A different reason")])))
      XCTFail("A new reason must not replace an uncertain reset")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    try await model.replay(original)
    let ids = await client.ids
    XCTAssertEqual(ids, [original.id, original.id])
    XCTAssertTrue(model.unresolved.isEmpty)
    let accepted = try XCTUnwrap(model.diagnosticActions(PreviewIDs.atlas).first)
    let operation = try AgentControlOperation(try XCTUnwrap(model.diagnosticOperation(accepted)))
    XCTAssertEqual(operation.state, "queued")
    XCTAssertEqual(model.actor?.mode, "ai")
    model.disconnect()
    XCTAssertEqual(model.diagnosticActions(PreviewIDs.atlas).first?.id, accepted.id)
  }

  func testDiagnosticsRouteAndBackKeepTheOriginalAgentSelection() async throws {
    let model = fixture()
    await model.connect()
    model.section = .agents
    model.selectedAgentID = PreviewIDs.atlas
    model.openAgentDiagnostics(PreviewIDs.atlas)
    XCTAssertEqual(model.selectedDiagnosticsAgentID, PreviewIDs.atlas)
    model.goBack()
    XCTAssertEqual(model.section, .agents)
    XCTAssertEqual(model.selectedAgentID, PreviewIDs.atlas)
  }

  func testSessionRecoveryRetiresAfterRepairOrNilFenceDiagnosticWithoutFallingBackToOlderTTL()
    async throws
  {
    let client = SyntheticSessionRecoveryCLI()
    let model = fixture(client: client)
    await model.connect()
    await model.load(ReadQuery(.diagnostics, id: PreviewIDs.atlas))

    let sessionA = "session_11111111111111111111111111111111"
    let digestA = String(repeating: "a", count: 64)
    await client.configureNextDiagnostic(
      fence: .init(sessionID: sessionA, digest: digestA))

    let diag1Proposal = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    let diag1ID = try XCTUnwrap(diag1Proposal.result?["id"]?.string)

    let eligible = try XCTUnwrap(model.freshRecoverableFence(PreviewIDs.atlas))
    XCTAssertEqual(eligible.targetID, PreviewIDs.atlas)
    XCTAssertEqual(eligible.inspectionID, diag1ID)
    XCTAssertEqual(eligible.sessionID, sessionA)
    XCTAssertEqual(eligible.fenceDigest, digestA)

    let confirmation = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    XCTAssertEqual(confirmation.targetID, PreviewIDs.atlas)
    XCTAssertEqual(confirmation.targetName, "Atlas")
    XCTAssertEqual(confirmation.inspectionID, diag1ID)
    XCTAssertEqual(confirmation.sessionID, sessionA)
    XCTAssertEqual(confirmation.fenceDigest, digestA)

    let repairProposal = try await model.confirmSessionRecovery(
      PreviewIDs.atlas, reason: "Retire proven closed terminal fence")
    XCTAssertEqual(repairProposal.state, .accepted)
    let sentRepairsAfterFirst = await client.repairMutations
    XCTAssertEqual(sentRepairsAfterFirst.count, 1)
    XCTAssertEqual(sentRepairsAfterFirst[0].target, PreviewIDs.atlas)
    XCTAssertEqual(sentRepairsAfterFirst[0].inspectionID, diag1ID)
    XCTAssertEqual(sentRepairsAfterFirst[0].body["session_id"]?.string, sessionA)
    XCTAssertEqual(sentRepairsAfterFirst[0].body["expected_fence"]?.string, digestA)

    // Immediately after recovery (while diag1 still has >14 min TTL remaining), recovery is retired.
    XCTAssertGreaterThan(
      model.diagnosticRemainingSeconds(try XCTUnwrap(diag1Proposal.result)), 800)
    XCTAssertNil(model.freshRecoverableDiagnostic(PreviewIDs.atlas))
    XCTAssertNil(model.freshRecoverableFence(PreviewIDs.atlas))
    XCTAssertNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas))
    XCTAssertThrowsError(try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas))

    // Post-repair fresh diagnostic with nil session_fence must NOT fall back to older diag1.
    _ = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    XCTAssertNil(model.freshRecoverableDiagnostic(PreviewIDs.atlas))
    XCTAssertNil(model.freshRecoverableFence(PreviewIDs.atlas))

    // Both duplicate confirmSessionRecovery and direct perform(.sessionRepair) against diag1 send zero writes.
    do {
      _ = try await model.confirmSessionRecovery(PreviewIDs.atlas, reason: "Duplicate attempt")
      XCTFail("Expected duplicate confirmation to be rejected")
    } catch {}
    do {
      _ = try await model.perform(
        Mutation(
          .sessionRepair, target: PreviewIDs.atlas,
          body: .object([
            "reason": .string("Direct stale replay"),
            "session_id": .string(sessionA),
            "expected_fence": .string(digestA),
          ]),
          inspectionID: diag1ID))
      XCTFail("Expected stale diagnostic repair to be rejected without writes")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite")
    }
    let totalRepairs = await client.repairMutations
    XCTAssertEqual(totalRepairs.count, 1, "No duplicate or stale repair writes may be dispatched.")
  }

  func testOpenConfirmationInvalidatesOnNilFenceNewerFenceExpiryOrAuthorityLossWithZeroWrites()
    async throws
  {
    let client = SyntheticSessionRecoveryCLI()
    let model = fixture(client: client)
    await model.connect()
    await model.load(ReadQuery(.diagnostics, id: PreviewIDs.atlas))

    // 1. Open confirmation invalidated by newer nil-fence diagnostic even without a repair.
    let session1 = "session_22222222222222222222222222222222"
    let digest1 = String(repeating: "b", count: 64)
    await client.configureNextDiagnostic(fence: .init(sessionID: session1, digest: digest1))
    let diagA = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    let diagAID = try XCTUnwrap(diagA.result?["id"]?.string)
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    model.updateSessionRecoveryReason("Prepared before refresh", for: PreviewIDs.atlas)
    XCTAssertNotNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas))

    await client.configureNextDiagnostic(fence: nil)
    _ = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    XCTAssertNil(model.freshRecoverableFence(PreviewIDs.atlas))
    XCTAssertNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas))
    XCTAssertTrue(model.openSessionRecoveryConfirmations.isEmpty)
    XCTAssertEqual(model.notice, "The exact diagnostic is no longer eligible for recovery.")

    do {
      _ = try await model.confirmSessionRecovery(PreviewIDs.atlas, reason: "Stale open sheet")
      XCTFail("Invalidated confirmation must not submit")
    } catch {}
    do {
      _ = try await model.perform(
        Mutation(
          .sessionRepair, target: PreviewIDs.atlas,
          body: .object([
            "reason": .string("Use superseded diagA"),
            "session_id": .string(session1),
            "expected_fence": .string(digest1),
          ]),
          inspectionID: diagAID))
      XCTFail("Superseded diagnostic must not submit")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite")
    }

    // 2. Open confirmation invalidated when a newer diagnostic reports a different session/fence digest.
    let session2 = "session_33333333333333333333333333333333"
    let digest2 = String(repeating: "c", count: 64)
    await client.configureNextDiagnostic(fence: .init(sessionID: session2, digest: digest2))
    _ = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    let conf2 = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    XCTAssertEqual(conf2.fenceDigest, digest2)

    let session3 = "session_44444444444444444444444444444444"
    let digest3 = String(repeating: "d", count: 64)
    await client.configureNextDiagnostic(fence: .init(sessionID: session3, digest: digest3))
    _ = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    // Old confirmation for digest2 must be invalidated automatically, while fresh fence is digest3.
    XCTAssertNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas))
    XCTAssertEqual(model.freshRecoverableFence(PreviewIDs.atlas)?.fenceDigest, digest3)

    // 3. TTL expiry invalidates open confirmation and blocks writes.
    let startInstant = ContinuousClock.now
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas, at: startInstant)
    let expiredInstant = startInstant.advanced(by: .seconds(901))
    let invalidated = model.invalidateStaleSessionRecoveryConfirmations(at: expiredInstant)
    XCTAssertEqual(invalidated, [PreviewIDs.atlas])
    XCTAssertNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas, at: expiredInstant))

    // Reopen before server clock expiry, then expire on the server before confirm dispatch.
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    await client.advanceClock(by: 905)
    do {
      _ = try await model.confirmSessionRecovery(PreviewIDs.atlas, reason: "Expired on server")
      XCTFail("Server-expired diagnostic must not dispatch a repair write")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite")
    }

    let repairs = await client.repairMutations
    XCTAssertEqual(repairs.count, 0, "Zero repair writes should occur across all invalidations.")
  }

  func testMismatchedCancelledNonFounderAndUnprovenRecoveryRequestsPerformZeroWrites()
    async throws
  {
    let client = SyntheticSessionRecoveryCLI()
    let model = fixture(client: client)
    await model.connect()
    await model.load(ReadQuery(.diagnostics, id: PreviewIDs.atlas))

    // Unproven cleanup, occupied work slot, or active session never produce a recoverable fence.
    for badFence in [
      SyntheticSessionRecoveryCLI.FenceConfig(
        sessionID: "session_bad1", digest: String(repeating: "1", count: 64), cleanupProven: false),
      SyntheticSessionRecoveryCLI.FenceConfig(
        sessionID: "session_bad2", digest: String(repeating: "2", count: 64), workSlot: "occupied"),
      SyntheticSessionRecoveryCLI.FenceConfig(
        sessionID: "session_bad3", digest: String(repeating: "3", count: 64), sessionState: "active"
      ),
    ] {
      await client.configureNextDiagnostic(fence: badFence)
      let badDiag = try await model.perform(
        Mutation(
          .diagnosticRefresh, target: PreviewIDs.atlas,
          body: .object(["reason": .string("Founder requested fresh diagnostics")])),
        notifyOnSuccess: false)
      let badID = try XCTUnwrap(badDiag.result?["id"]?.string)
      XCTAssertNil(model.freshRecoverableFence(PreviewIDs.atlas))
      XCTAssertThrowsError(try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas))
      do {
        _ = try await model.perform(
          Mutation(
            .sessionRepair, target: PreviewIDs.atlas,
            body: .object([
              "reason": .string("Attempt unproven recovery"),
              "session_id": .string(badFence.sessionID),
              "expected_fence": .string(badFence.digest),
            ]),
            inspectionID: badID))
        XCTFail("Unproven or active fence must be rejected")
      } catch {}
    }

    // Valid fresh diagnostic for mismatch, cancellation, and Founder authority checks.
    let validSession = "session_55555555555555555555555555555555"
    let validDigest = String(repeating: "e", count: 64)
    await client.configureNextDiagnostic(
      fence: .init(sessionID: validSession, digest: validDigest))
    let validDiag = try await model.perform(
      Mutation(
        .diagnosticRefresh, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Founder requested fresh diagnostics")])),
      notifyOnSuccess: false)
    let validID = try XCTUnwrap(validDiag.result?["id"]?.string)

    // Mismatched target, session_id, expected_fence, or inspectionID -> zero writes.
    for mismatched in [
      Mutation(
        .sessionRepair, target: PreviewIDs.ember,
        body: .object([
          "reason": .string("Wrong target"),
          "session_id": .string(validSession),
          "expected_fence": .string(validDigest),
        ]),
        inspectionID: validID),
      Mutation(
        .sessionRepair, target: PreviewIDs.atlas,
        body: .object([
          "reason": .string("Wrong session"),
          "session_id": .string("session_wrong"),
          "expected_fence": .string(validDigest),
        ]),
        inspectionID: validID),
      Mutation(
        .sessionRepair, target: PreviewIDs.atlas,
        body: .object([
          "reason": .string("Wrong fence digest"),
          "session_id": .string(validSession),
          "expected_fence": .string(String(repeating: "f", count: 64)),
        ]),
        inspectionID: validID),
      Mutation(
        .sessionRepair, target: PreviewIDs.atlas,
        body: .object([
          "reason": .string("Wrong inspection"),
          "session_id": .string(validSession),
          "expected_fence": .string(validDigest),
        ]),
        inspectionID: "agent_operation_00000000000000000000000000000000"),
    ] {
      do {
        _ = try await model.perform(mismatched)
        XCTFail("Mismatched request must fail without writes")
      } catch {}
    }

    // Cancelled before confirm -> zero writes.
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    model.cancelSessionRecoveryConfirmation(PreviewIDs.atlas)
    XCTAssertNil(model.openSessionRecoveryConfirmation(for: PreviewIDs.atlas))
    do {
      _ = try await model.confirmSessionRecovery(PreviewIDs.atlas, reason: "After cancel")
      XCTFail("Cancelled confirmation must not submit")
    } catch {}

    // Mid-flight cancel while basis inspection is awaiting -> zero writes.
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    await client.setPauseOnOperationQuery(true)
    let inFlight = Task { @MainActor in
      try await model.confirmSessionRecovery(PreviewIDs.atlas, reason: "Cancelled mid-flight")
    }
    try await Task.sleep(for: .milliseconds(40))
    model.cancelSessionRecoveryConfirmation(PreviewIDs.atlas)
    await client.setPauseOnOperationQuery(false)
    do {
      _ = try await inFlight.value
      XCTFail("Mid-flight cancelled confirmation must not dispatch a write")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "cancelled")
    }

    // Non-Founder denial -> invalidates open confirmation and sends zero writes.
    _ = try model.beginSessionRecoveryConfirmation(PreviewIDs.atlas)
    await client.setFounder(false)
    await model.load(ReadQuery(.status))
    do {
      _ = try await model.perform(
        Mutation(
          .sessionRepair, target: PreviewIDs.atlas,
          body: .object([
            "reason": .string("Non-Founder attempt"),
            "session_id": .string(validSession),
            "expected_fence": .string(validDigest),
          ]),
          inspectionID: validID))
      XCTFail("Non-Founder must be denied")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied")
    }

    let repairs = await client.repairMutations
    XCTAssertEqual(repairs.count, 0, "Zero repair writes may occur for invalid/cancelled requests.")
  }
}
