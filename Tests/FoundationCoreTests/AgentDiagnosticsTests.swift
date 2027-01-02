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

  private func recheck(_ id: String) -> Mutation {
    Mutation(
      .workRecheck, target: PreviewIDs.atlas,
      body: .object(["reason": .string("Check eligibility"), "recovery_id": .string(id)]))
  }

  func testRecoveryReadAndRecheckRequireExactCurrentFounderOffer() async throws {
    let query = ReadQuery(.workRecovery, id: PreviewIDs.atlas)
    XCTAssertFalse(query.subscribable)
    XCTAssertEqual(try query.arguments(), ["agent", "recovery", PreviewIDs.atlas])
    let data = try await PreviewCLI().query(query).data
    try query.validate(data)
    let report = try WorkRecovery(data, agentID: query.id)
    let item = try XCTUnwrap(report.items.first)
    XCTAssertEqual(item.taskID, PreviewIDs.task)
    XCTAssertEqual(report.observedAt - item.blockedSince, 720)
    XCTAssertEqual(item.attempts, 2)
    XCTAssertEqual(item.waitingCount, 1)
    let request = recheck(item.id)
    XCTAssertTrue(request.exactReplaySupported)
    XCTAssertFalse(request.usesAgentOperation)
    XCTAssertEqual(try request.arguments(), ["agent", "recheck", query.id, "--input", "-"])
    XCTAssertThrowsError(try ReadQuery(.workRecovery, id: PreviewIDs.ember).validate(data))
    func check(_ basis: JSONValue, founder: Bool = true) throws {
      try HumanWritePolicy.check(
        request, actor: actor(founder: founder), binding: binding(), basis: basis)
    }
    try check(data)
    XCTAssertThrowsError(try check(data, founder: false))
    var snapshot = try XCTUnwrap(data.object)
    let entry = try XCTUnwrap(data["items"]?.array?.first)
    for (key, value) in [
      ("stale", JSONValue.bool(true)), ("agent_id", .string(PreviewIDs.ember)),
      ("items", .array([])), ("items", .array([entry, entry])), ("received_at", .integer(0)),
    ] {
      var invalid = snapshot
      invalid[key] = value
      XCTAssertThrowsError(try check(.object(invalid)))
    }
    for (key, value) in [
      ("id", JSONValue.string(String(repeating: "c", count: 64))), ("can_recheck", .bool(false)),
      ("attempts", .integer(-1)), ("state", .string("future-state")),
      ("state", .string("blocked")), ("state", .string("retry-wait")),
      ("next_retry_at", .integer(report.observedAt + 1)),
      ("blocked_since_at", .integer(report.observedAt + 1)),
    ] {
      var changed = try XCTUnwrap(entry.object)
      changed[key] = value
      snapshot["items"] = .array([.object(changed)])
      XCTAssertThrowsError(try check(.object(snapshot)))
    }
    // A worker that has never reported has zero clocks and no eligible operations.
    snapshot["observed_at"] = .integer(0)
    snapshot["received_at"] = .integer(0)
    snapshot["stale"] = .bool(true)
    snapshot["items"] = .array([])
    try query.validate(.object(snapshot))
    XCTAssertThrowsError(try check(.object(snapshot)))
  }

  func testRecoveryLimitsSnapshotsAndRespectsObservedRetryTime() async throws {
    let query = ReadQuery(.workRecovery, id: PreviewIDs.atlas)
    let data = try await PreviewCLI().query(query).data
    var snapshot = try XCTUnwrap(data.object)
    var entry = try XCTUnwrap(data["items"]?.array?.first?.object)
    let observed = try data.requiredInteger("observed_at")
    entry["state"] = .string("retry-wait")
    func report(count: Int, retryAt: Int64) throws -> WorkRecovery {
      entry["next_retry_at"] = .integer(retryAt)
      entry["waiting_count"] = .integer(Int64(count))
      snapshot["items"] = .array(
        (0..<count).map { i in
          entry["id"] = .string(String(format: "%064x", i))
          return .object(entry)
        })
      return try WorkRecovery(.object(snapshot), agentID: query.id)
    }
    let due = try report(count: 32, retryAt: observed)
    let id = try XCTUnwrap(due.items.first?.id)
    XCTAssertTrue(due.permitsRecheck(of: id))
    XCTAssertFalse(try report(count: 1, retryAt: observed + 1).permitsRecheck(of: id))
    XCTAssertThrowsError(try report(count: 33, retryAt: observed))
  }

  func testRecheckRejectsExtraAuthorityAndUnrelatedReceipts() throws {
    let id = String(repeating: "c", count: 64)
    let request = recheck(id)
    XCTAssertThrowsError(try recheck("invalid").validate())
    for (key, value) in [
      ("force", JSONValue.bool(true)), ("reason", .string(String(repeating: "x", count: 513))),
      ("approval", .bool(true)), ("task_id", .string(PreviewIDs.task)),
    ] {
      var body = try XCTUnwrap(request.body.object)
      body[key] = value
      XCTAssertThrowsError(
        try Mutation(.workRecheck, target: request.target, body: .object(body)).validate())
    }
    let receipt: [String: JSONValue] = [
      "state": .string("queued"), "request_id": .string("request_example"),
      "agent_id": .string(request.target), "recovery_id": .string(id),
    ]
    try WorkRecovery.validateReceipt(.object(receipt), for: request)
    for value: JSONValue? in [nil, .string(""), .string("  ")] {
      var wrong = receipt
      wrong["request_id"] = value
      XCTAssertThrowsError(try WorkRecovery.validateReceipt(.object(wrong), for: request))
    }
    for key in ["state", "agent_id", "recovery_id"] {
      var wrong = receipt
      wrong[key] = .string("other")
      XCTAssertThrowsError(try WorkRecovery.validateReceipt(.object(wrong), for: request))
    }
    XCTAssertThrowsError(
      try Mutation.cliCommand(
        arguments: ["agent", "recheck", request.target], input: request.body
      ).validate())
  }

  @MainActor
  func testRecheckPreservesExactQueuedReceiptOutsideLegacyDiagnostics() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WorkRecovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory), client: PreviewCLI())
    model.setVisible(true)
    await model.connect()
    defer { model.disconnect() }
    let query = ReadQuery(.workRecovery, id: PreviewIDs.atlas)
    await model.load(query)
    let data = try XCTUnwrap(model.resource(query).value)
    let id = try XCTUnwrap(try WorkRecovery(data, agentID: query.id).items.first?.id)
    let proposal = try await model.perform(recheck(id))
    XCTAssertEqual(proposal.state, .accepted)
    XCTAssertEqual(proposal.result?["state"]?.string, "queued")
    XCTAssertFalse(try XCTUnwrap(proposal.result?["request_id"]?.string).isEmpty)
    XCTAssertEqual(proposal.result?["recovery_id"]?.string, id)
    XCTAssertEqual(model.diagnosticActions(query.id).first?.id, proposal.id)
    XCTAssertEqual(model.diagnosticOperation(proposal), proposal.result)
  }

  #if os(macOS)
    private actor RecordingRecoveryRunner: ProcessRunning {
      let data: JSONValue
      private(set) var recorded: [[String]] = []
      init(data: JSONValue) { self.data = data }
      func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
        -> ProcessOutput
      {
        recorded.append(invocation.arguments)
        let envelope = JSONValue.object([
          "ok": .bool(true), "data": data, "warnings": .array([]),
        ])
        return ProcessOutput(stdout: try JSONEncoder().encode(envelope), exitStatus: 0)
      }
    }

    func testLocalCLIExecutesWorkRecoveryDirectlyOutsideObserverSession() async throws {
      let query = ReadQuery(.workRecovery, id: PreviewIDs.atlas)
      let payload = try await PreviewCLI().query(query).data
      let runner = RecordingRecoveryRunner(data: payload)
      let client = LocalCLI(
        settings: .init(executable: "/usr/bin/false"), runner: runner)
      let response = try await client.query(query)
      XCTAssertEqual(response.data, payload)
      let calls = await runner.recorded
      XCTAssertEqual(calls.count, 1)
      XCTAssertEqual(calls.first?.suffix(3), ["agent", "recovery", PreviewIDs.atlas])
    }
  #endif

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
