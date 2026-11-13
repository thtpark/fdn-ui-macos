import Foundation
import XCTest

@testable import FoundationCore

final class AgentDiagnosticsTests: XCTestCase {
  private let now: Int64 = 1_800_000_000

  private func diagnostic(_ id: String = PreviewIDs.atlas) -> JSONValue {
    .object([
      "agent_id": .string(id), "name": .string("Atlas"), "mode": .string("ai"),
      "state": .string("offline"), "stale": .bool(true), "last_seen": .integer(now - 600),
      "observed_at": .integer(now), "pending_replies": .integer(3),
      "reason": .string("heartbeat-missing"),
      "next_action": .string("Inspect the native services."),
    ])
  }

  private func operation(
    slot: String = "free", cleanup: Bool = true, session: String = "closed",
    target: String = PreviewIDs.atlas, observed: Int64? = nil
  ) -> JSONValue {
    .object([
      "version": .integer(1), "id": .string("agent_operation_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
      "revision": .integer(3), "requester_id": .string(PreviewIDs.mira),
      "target_id": .string(target),
      "requester_generation": .integer(1), "target_generation": .integer(1),
      "kind": .string("diagnostics"), "state": .string("refreshed"),
      "created_at": .integer(now), "expires_at": .integer(now + 900),
      "server_observed_at": .integer(observed ?? now + 10),
      "result": .object([
        "code": .string("observations-collected"), "captured_at": .integer(now + 5),
        "mode_at_check": .string("ai"), "automation_may_resume": .bool(false),
        "observation": .object([
          "work_slot": .string(slot),
          "session_fence": .object([
            "session_id": .string("session_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
            "fingerprint": .string(String(repeating: "c", count: 64)),
            "cleanup_proven": .bool(cleanup), "session_state": .string(session),
            "recovery_state": .string(
              cleanup && session == "closed" ? "recoverable" : "cleanup-unproven"),
          ]),
        ]),
      ]),
    ])
  }

  private func actor(founder: Bool, mode: String = "ai") throws -> AgentSnapshot {
    try AgentSnapshot(
      .object([
        "id": .string(PreviewIDs.mira), "name": .string("Mira"), "founder": .bool(founder),
        "active": .bool(true), "mode": .string(mode), "revision": .integer(1),
      ]))
  }

  private func binding() throws -> IdentityBinding {
    try IdentityBinding(
      .object([
        "instance_id": .string("instance_fixture"), "agent_id": .string(PreviewIDs.mira),
        "generation": .integer(1),
      ]))
  }

  func testDiagnosticShapeRetainsOfflineStaleAndMissingHealthInsteadOfInventingReadiness() throws {
    let record = try AgentDiagnosticsRecord(diagnostic(), agentID: PreviewIDs.atlas)
    XCTAssertEqual(record.value["state"]?.string, "offline")
    XCTAssertEqual(record.value["stale"]?.boolean, true)
    XCTAssertNil(record.value["health"])
    XCTAssertThrowsError(try AgentDiagnosticsRecord(diagnostic(), agentID: PreviewIDs.ember))
    XCTAssertThrowsError(
      try ReadQuery(.diagnostics, id: PreviewIDs.atlas).validate(
        .object([
          "agent_id": .string(PreviewIDs.atlas)
        ])))
  }

  func testFounderControlsWorkInAIOrManualButNeverGrantDelegateOrSelfAuthority() throws {
    for kind in [Mutation.Kind.diagnosticRefresh, .runtimeReset, .nativeRestart] {
      let mutation = Mutation(
        kind, target: PreviewIDs.atlas,
        body: .object([
          "reason": .string(
            kind == .diagnosticRefresh
              ? "Founder requested fresh diagnostics" : "Restore the exact native runtime")
        ]))
      for mode in ["ai", "manual"] {
        XCTAssertNoThrow(
          try HumanWritePolicy.check(
            mutation, actor: actor(founder: true, mode: mode), binding: binding()))
        XCTAssertThrowsError(
          try HumanWritePolicy.check(
            mutation, actor: actor(founder: false, mode: mode), binding: binding()))
      }
      XCTAssertTrue(mutation.exactReplaySupported)
      XCTAssertFalse(mutation.requiresProtectedTerminal)
    }
  }

  func testRecoveryRequiresExactUnexpiredCurrentTargetAndProvenTerminalFence() throws {
    let value = operation()
    let observed = try AgentControlOperation(value)
    let fence = try XCTUnwrap(observed.recoverableFence)
    let mutation = Mutation(
      .sessionRepair, target: PreviewIDs.atlas,
      body: .object([
        "reason": .string("Recover this exact proven closed session"),
        "session_id": fence["session_id"] ?? .null,
        "expected_fence": fence["fingerprint"] ?? .null,
      ]), inspectionID: observed.id)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        mutation, actor: actor(founder: true), binding: binding(), basis: value))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mutation, actor: actor(founder: true), binding: binding(),
        basis: operation(observed: now + 900)))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mutation, actor: actor(founder: true), binding: binding(),
        basis: operation(target: PreviewIDs.ember)))
    for bad in [
      operation(slot: "occupied"), operation(cleanup: false), operation(session: "active"),
    ] {
      XCTAssertNil(try AgentControlOperation(bad).recoverableFence)
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          mutation, actor: actor(founder: true), binding: binding(), basis: bad))
    }
    XCTAssertEqual(observed.remainingSeconds(elapsed: 891), -1)
    XCTAssertEqual(try mutation.arguments(), ["agent", "repair", PreviewIDs.atlas, "--input", "-"])
    XCTAssertNil(
      mutation.body["inspection_id"],
      "The private source reference must not alter the server request body.")
  }

  func testNativeAndRuntimeControlsRejectForcePathsProofAndUnknownFields() throws {
    for key in ["force", "command", "path", "cleanup_proven", "mode", "identity_file"] {
      for kind in [Mutation.Kind.runtimeReset, .nativeRestart] {
        XCTAssertThrowsError(
          try Mutation(
            kind, target: PreviewIDs.atlas,
            body: .object([
              "reason": .string("No arbitrary native authority"), key: .bool(true),
            ])
          ).validate())
      }
    }
    XCTAssertThrowsError(
      try Mutation(
        .runtimeReset, target: PreviewIDs.atlas,
        body: .object([
          "reason": .string("")
        ])
      ).validate())
    XCTAssertThrowsError(
      try Mutation(
        .nativeRestart, target: PreviewIDs.atlas,
        body: .object(["reason": .string("Valid reason")]), revision: 1
      ).validate())
    XCTAssertThrowsError(try ReadQuery(.operation, id: "different-request").validate(operation()))
  }

  func testCacheIsPrivateConnectionScopedAndRetainsOnlyPermittedAgentRecords() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AgentDiagnosticCache-\(UUID().uuidString)")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    let store = PrivateStore(root: root)
    let settings = ConnectionSettings(
      executable: "/fixture/agent-cli", configuration: "/fixture/agent.json")
    let record = try AgentDiagnosticsRecord(diagnostic(), agentID: PreviewIDs.atlas)
    let cache = AgentDiagnosticsCache(
      settings: settings, binding: try binding(), actor: try actor(founder: true).raw,
      records: [record])
    try await store.saveDiagnostics(cache)
    let loaded = try await store.diagnostics(settings: settings)
    XCTAssertEqual(loaded?.records, [record])
    let different = try await store.diagnostics(
      settings: ConnectionSettings(executable: "/other/agent-cli"))
    XCTAssertNil(different)
    let file = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
    let permissions =
      try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(permissions?.intValue, 0o600)
    let restricted = AgentDiagnosticsCache(
      settings: settings, binding: try binding(),
      actor: try actor(founder: false, mode: "manual").raw, records: [record])
    do {
      try await store.saveDiagnostics(restricted)
      XCTFail("A non-Founder cache exposed another agent's diagnostics.")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "incompatible") }
  }
}
