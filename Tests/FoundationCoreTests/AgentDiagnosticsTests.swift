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
    for kind in [Mutation.Kind.diagnosticRefresh, .runtimeReset, .nativeRestart, .localModelInit] {
      var body: [String: JSONValue] = [
        "reason": .string(
          kind == .diagnosticRefresh
            ? "Founder requested fresh diagnostics" : "Restore or initialize the exact runtime")
      ]
      if kind == .localModelInit {
        body["model"] = .string("qwen3.8:27b")
        body["quantized"] = .bool(true)
        body["quantization"] = .string("q8_0")
        body["set_preference"] = .bool(true)
      }
      let mutation = Mutation(kind, target: PreviewIDs.atlas, body: .object(body))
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

  func testLocalModelInitOperationUsesOneHourWindowAndValidatesQuantizationOptions() async throws {
    let initOp: JSONValue = .object([
      "version": .integer(1), "id": .string("agent_operation_11111111111111111111111111111111"),
      "revision": .integer(2), "requester_id": .string(PreviewIDs.mira),
      "target_id": .string(PreviewIDs.atlas),
      "requester_generation": .integer(1), "target_generation": .integer(1),
      "kind": .string("local-model-init"), "state": .string("initialized"),
      "created_at": .integer(now), "expires_at": .integer(now + 3600),
      "server_observed_at": .integer(now + 45),
      "local_model": .object([
        "family": .string("qwen3.8:27b"), "model": .string("qwen3.8:27b-q8_0"),
        "quantized": .bool(true), "quantization": .string("q8_0"), "set_preference": .bool(true),
      ]),
      "result": .object([
        "code": .string("local-model-initialized"), "captured_at": .integer(now + 44),
        "mode_at_check": .string("ai"), "automation_may_resume": .bool(true),
        "local_model": .object([
          "family": .string("qwen3.8:27b"), "model": .string("qwen3.8:27b-q8_0"),
          "quantization": .string("q8_0"), "runtime_version": .string("0.40.16"),
          "memory_source": .string("nvidia-vram"),
          "available_memory_bytes": .integer(62_500_000_000),
          "catalog_published": .bool(true), "preference_applied": .bool(true),
        ]),
      ]),
    ])
    let parsed = try AgentControlOperation(initOp)
    XCTAssertEqual(parsed.kind, "local-model-init")
    XCTAssertEqual(parsed.state, "initialized")
    XCTAssertTrue(parsed.terminal)
    XCTAssertTrue(parsed.explanation.contains("Local model runtime"))

    var badTTL = initOp
    if case .object(var dict) = badTTL {
      dict["expires_at"] = .integer(now + 900)
      badTTL = .object(dict)
    }
    XCTAssertThrowsError(try AgentControlOperation(badTTL))

    let valid = Mutation(
      .localModelInit, target: PreviewIDs.atlas,
      body: .object([
        "model": .string("qwen3.8:27b"), "quantized": .bool(true),
        "quantization": .string("auto"), "set_preference": .bool(true),
        "reason": .string("Initialize Qwen 3.8 27B quantized weights"),
      ]))
    XCTAssertEqual(
      try valid.arguments(), ["local-model", "init", PreviewIDs.atlas, "--input", "-"])
    XCTAssertNoThrow(try valid.validate())

    XCTAssertThrowsError(
      try Mutation(
        .localModelInit, target: PreviewIDs.atlas,
        body: .object([
          "model": .string("qwen3.8:27b"), "quantized": .bool(true),
          "quantization": .string("bf16"), "reason": .string("Contradictory quantization"),
        ])
      ).validate())
    XCTAssertThrowsError(
      try Mutation(
        .localModelInit, target: PreviewIDs.atlas,
        body: .object([
          "model": .string("llama3:70b"), "reason": .string("Unsupported model family"),
        ])
      ).validate())

    let preview = PreviewCLI()
    let response = try await preview.mutate(valid, operationID: "op_local_init_preview")
    let previewOp = try AgentControlOperation(response.data)
    XCTAssertEqual(previewOp.kind, "local-model-init")
    XCTAssertEqual(previewOp.state, "queued")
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

  func testRecoveryIsOneReasonOnlyFounderControlForAnActiveAIWorker() throws {
    let mutation = Mutation.recoverAgent(PreviewIDs.atlas)
    let basis: JSONValue = .object([
      "id": .string(PreviewIDs.atlas), "name": .string("Worker"), "mode": .string("ai"),
      "active": .bool(true), "founder": .bool(false), "revision": .integer(1),
    ])
    XCTAssertEqual(try mutation.arguments(), ["agent", "recover-work", PreviewIDs.atlas, "--input", "-"])
    XCTAssertEqual(mutation.body.object?.count, 1)
    XCTAssertTrue(mutation.isAgentControl && mutation.exactReplaySupported)
    for mode in ["manual", "ai"] {
      XCTAssertNoThrow(try HumanWritePolicy.check(
        mutation, actor: actor(founder: true, mode: mode), binding: binding(), basis: basis))
      XCTAssertThrowsError(try HumanWritePolicy.check(
        mutation, actor: actor(founder: false, mode: mode), binding: binding(), basis: basis))
    }
    let invalid: [String: JSONValue] = [
      "id": .string(PreviewIDs.ember), "mode": .string("manual"), "active": .bool(false),
      "founder": .bool(true), "banned": .bool(true),
    ]
    for (field, value) in invalid {
      var fields = try XCTUnwrap(basis.object)
      fields[field] = value
      XCTAssertThrowsError(try HumanWritePolicy.check(
        mutation, actor: actor(founder: true), binding: binding(), basis: .object(fields)))
    }
    for action in [mutation, Mutation.cliCommand(
      arguments: ["agent", "recover-work", PreviewIDs.atlas], input: mutation.body)]
    {
      guard case .requiresConfirmation = ChatCommandPolicy.classifyMutation(action)
      else { return XCTFail("Recovery requires explicit confirmation") }
    }
  }

  func testRecoveryBindsSelectedActionAndSeparatesRecheckFromFreshReview() throws {
    let mutation = Mutation.recoverAgent(PreviewIDs.atlas)
    var fields = try XCTUnwrap(operation().object)
    fields["reason"] = mutation.body["reason"]
    fields["state"] = .string("queued")
    fields.removeValue(forKey: "result")
    for name in ["diagnostics", "native-restart", "idle-reset", "work-recovery"] {
      fields["kind"] = .string(name)
      if ["work-recovery", "idle-reset"].contains(name) {
        fields["expected_fence"] = .string(String(repeating: "c", count: 64))
      }
      let receipt = try AgentControlOperation(.object(fields))
      XCTAssertTrue(receipt.matches(mutation, requester: PreviewIDs.mira))
      XCTAssertFalse(receipt.matches(mutation, requester: PreviewIDs.ember))
      XCTAssertFalse(receipt.matches(.recoverAgent(PreviewIDs.ember), requester: PreviewIDs.mira))
      XCTAssertFalse(receipt.terminal)
    }
    var session = fields
    session["kind"] = .string("session-recovery")
    var scoped = try AgentControlOperation(.object(session))
    XCTAssertFalse(scoped.matches(mutation, requester: PreviewIDs.mira))
    session["session_id"] = .string("closed_session")
    scoped = try AgentControlOperation(.object(session))
    XCTAssertTrue(scoped.matches(mutation, requester: PreviewIDs.mira))
    session["state"] = .string("restarted")
    scoped = try AgentControlOperation(.object(session))
    XCTAssertFalse(scoped.matches(mutation, requester: PreviewIDs.mira))
    var bad = fields
    bad["expected_fence"] = .string("untrusted")
    XCTAssertThrowsError(try AgentControlOperation(.object(bad)))
    fields["state"] = .string("recovered")
    XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
    for code in ["work-rechecked", "review-authorized", "session-recovered"] {
      fields["result"] = .object([
        "code": .string(code), "mode_at_check": .string("ai"),
        "captured_at": .integer(now + 1), "automation_may_resume": .bool(true),
        "observation": .object(["work_slot": .string("free")]),
      ])
      if code == "session-recovered" {
        XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
      } else {
        let receipt = try AgentControlOperation(.object(fields))
        XCTAssertTrue(receipt.terminal)
        XCTAssertTrue(receipt.explanation.contains(code == "work-rechecked" ? "eligibility" : "review"))
        XCTAssertNotEqual(receipt.recoveryStatus, "recovered")
        var busy = try XCTUnwrap(fields["result"]?.object)
        busy["observation"] = .object(["work_slot": .string("occupied")])
        fields["result"] = .object(busy)
        XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
      }
    }
  }

  func testGuardedIdleResetIsDistinctFromManualReset() throws {
    let recovery = Mutation.recoverAgent(PreviewIDs.atlas)
    let manual = Mutation(.runtimeReset, target: PreviewIDs.atlas, body: recovery.body)
    var fields = try XCTUnwrap(operation().object)
    fields["reason"] = recovery.body["reason"]
    fields["state"] = .string("queued")
    fields.removeValue(forKey: "result")
    fields["kind"] = .string("runtime-reset")
    let plain = try AgentControlOperation(.object(fields))
    XCTAssertFalse(plain.matches(recovery, requester: PreviewIDs.mira))
    XCTAssertTrue(plain.matches(manual, requester: PreviewIDs.mira))
    fields["kind"] = .string("idle-reset")
    XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
    fields["expected_fence"] = .string(String(repeating: "e", count: 64))
    fields["state"] = .string("reset")
    fields["result"] = .object([
      "code": .string("runtime-reset"), "mode_at_check": .string("ai"),
      "captured_at": .integer(now + 1), "automation_may_resume": .bool(true),
      "observation": .object(["work_slot": .string("free")]),
    ])
    let idle = try AgentControlOperation(.object(fields))
    XCTAssertTrue(idle.matches(recovery, requester: PreviewIDs.mira))
    XCTAssertFalse(idle.matches(manual, requester: PreviewIDs.mira))
    var invalid = try XCTUnwrap(fields["result"]?.object)
    invalid["mode_at_check"] = .string("manual")
    fields["result"] = .object(invalid)
    XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
    fields["kind"] = .string("runtime-reset")
    XCTAssertThrowsError(try AgentControlOperation(.object(fields)))
  }

  func testNativeAndRuntimeControlsRejectForcePathsProofAndUnknownFields() throws {
    for key in ["force", "command", "path", "cleanup_proven", "mode", "identity_file"] {
      for kind in [Mutation.Kind.runtimeReset, .nativeRestart, .recoverAgent] {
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
