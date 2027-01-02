import Foundation

public struct AgentDiagnosticsRecord: Codable, Hashable, Sendable, Identifiable {
  public let value: JSONValue
  public let capturedAt: Date
  public var id: String { value["agent_id"]?.string ?? "" }
  public var name: String { value["name"]?.string ?? id }

  public init(_ value: JSONValue, agentID: String, capturedAt: Date = Date()) throws {
    guard value["agent_id"]?.string == agentID,
      value["name"]?.string?.isEmpty == false,
      ["ai", "manual"].contains(value["mode"]?.string ?? ""),
      value["state"]?.string?.isEmpty == false, value["stale"]?.boolean != nil,
      (value["observed_at"]?.integer ?? 0) > 0, (value["last_seen"]?.integer ?? -1) >= 0,
      (value["pending_replies"]?.integer ?? -1) >= 0,
      value["reason"]?.string != nil, value["next_action"]?.string != nil
    else {
      throw CLIFailure.protocolError(
        "Agent diagnostics lack the exact agent, state or observation clocks.")
    }
    if let health = value["health"], health != .null {
      guard health.object != nil, health["version"]?.integer == 1,
        health["phase"]?.string != nil, health["authentication"]?.string != nil,
        (health["observed_at"]?.integer ?? 0) > 0,
        (health["pending_reports"]?.integer ?? -1) >= 0,
        health["problems"] == .null || health["problems"]?.array != nil
      else { throw CLIFailure.protocolError("The diagnostic health observation is incomplete.") }
    }
    self.value = value
    self.capturedAt = capturedAt
  }
}

public struct AgentControlOperation: Sendable {
  public static let recoveryWarning =
    "Foundation checks this worker and chooses a safe action. It may request a fresh AI review that uses credits, clear a proven closed session, reset the idle runtime or restart native services. Existing holds and approvals stay in place."
  private static let recoveryKinds: Set<String> = [
    "diagnostics", "session-recovery", "idle-reset", "native-restart", "work-recovery",
  ]

  private static func validReference(_ ref: String?) -> Bool {
    guard let ref, ref.utf8.count == 64 else { return false }
    return ref.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  public let value: JSONValue
  public var id: String { value["id"]?.string ?? "" }
  public var targetID: String { value["target_id"]?.string ?? "" }
  public var kind: String { value["kind"]?.string ?? "" }
  public var state: String { value["state"]?.string ?? "" }
  public var terminal: Bool { !["queued", "checking"].contains(state) }

  public init(_ value: JSONValue) throws {
    let kind = value["kind"]?.string ?? ""
    let expectedTTL: Int64 = kind == "local-model-init" ? 3600 : 900
    guard value["version"]?.integer == 1, value["id"]?.string?.isEmpty == false,
      value["target_id"]?.string?.isEmpty == false, value["requester_id"]?.string?.isEmpty == false,
      Self.recoveryKinds.contains(kind) || kind == "local-model-init" || kind == "runtime-reset",
      [
        "queued", "checking", "refreshed", "recovered", "reset", "restarted", "initialized",
        "rejected", "operator-required", "expired",
      ]
      .contains(value["state"]?.string ?? ""),
      (value["revision"]?.integer ?? 0) > 0, (value["created_at"]?.integer ?? 0) > 0,
      (value["expires_at"]?.integer ?? 0) - (value["created_at"]?.integer ?? 0) == expectedTTL,
      (value["server_observed_at"]?.integer ?? 0) > 0,
      (value["requester_generation"]?.integer ?? 0) > 0,
      (value["target_generation"]?.integer ?? 0) > 0
    else {
      throw CLIFailure.protocolError(
        "Agent operation lacks its exact scope, state or server deadline.")
    }
    if let result = value["result"], result != .null {
      guard result["code"]?.string?.isEmpty == false,
        ["ai", "manual"].contains(result["mode_at_check"]?.string ?? ""),
        result["automation_may_resume"]?.boolean != nil,
        (result["captured_at"]?.integer ?? -1) >= 0
      else { throw CLIFailure.protocolError("Agent operation result is incomplete.") }
    }
    if kind == "runtime-reset" && value["expected_fence"] != nil {
      throw CLIFailure.protocolError("An explicit runtime reset cannot carry a recovery reference.")
    }
    if kind == "work-recovery" || kind == "idle-reset" {
      guard value["session_id"] == nil, value["local_model"] == nil,
        Self.validReference(value["expected_fence"]?.string)
      else { throw CLIFailure.protocolError("Recovery requires a valid work reference.") }
      let state = value["state"]?.string ?? ""
      let code = value["result"]?["code"]?.string
      let completed = kind == "idle-reset" ? "reset" : "recovered"
      let success = kind == "idle-reset" ? code == "runtime-reset"
        : (code == "work-rechecked" || code == "review-authorized")
      guard ["queued", "checking", completed, "rejected", "operator-required", "expired"].contains(state),
        (state == completed) == success,
        ["queued", "checking"].contains(state) == (code == nil)
      else { throw CLIFailure.protocolError("The work recovery reference or outcome is invalid.") }
      if state == completed {
        guard let result = value["result"], result["mode_at_check"]?.string == "ai",
          (result["captured_at"]?.integer ?? 0) > 0,
          result["observation"]?["work_slot"]?.string == "free",
          result["observation"]?["session_fence"] == nil
        else { throw CLIFailure.protocolError("Work recovery lacks a clear worker observation.") }
      }
    }
    self.value = value
  }

  // A server-selected action must have the matching scope and completion evidence.
  // In particular a plain manual reset cannot stand in for a guarded idle reset.
  private var validRecoveryAction: Bool {
    guard Self.recoveryKinds.contains(kind), value["local_model"] == nil else { return false }
    let ref = value["expected_fence"]?.string
    if kind == "session-recovery" {
      guard value["session_id"]?.string?.isEmpty == false, Self.validReference(ref)
      else { return false }
    } else {
      guard value["session_id"] == nil,
        (ref != nil) == ["idle-reset", "work-recovery"].contains(kind)
      else { return false }
    }
    let result = value["result"]
    let code = result?["code"]?.string
    let observed = result?["observation"]
    switch (kind, state) {
    case (_, "queued"), (_, "checking"): return code == nil
    case (_, "expired"): return code == "operation-expired"
    case (_, "rejected"), (_, "operator-required"): return code != nil
    case ("work-recovery", "recovered"), ("idle-reset", "reset"): return true  // Checked in init.
    case ("diagnostics", "refreshed"):
      return code == "observations-collected" && observed != nil
    case ("native-restart", "restarted"):
      return code == "native-services-restarted" && result?["native_runtime"]?["services_running"]?.boolean == true
    case ("session-recovery", "recovered"):
      let fence = observed?["session_fence"]
      return code == "session-recovered" && observed?["work_slot"]?.string == "free"
        && fence?["session_id"] == value["session_id"] && fence?["fingerprint"]?.string == ref
        && fence?["cleanup_proven"]?.boolean == true && fence?["recovery_state"]?.string == "recoverable"
    default: return false
    }
  }

  func matches(_ mutation: Mutation, requester: String) -> Bool {
    guard targetID == mutation.target, value["requester_id"]?.string == requester else { return false }
    switch mutation.kind {
    case .recoverAgent:
      return validRecoveryAction && value["reason"] == mutation.body["reason"]
    case .diagnosticRefresh: return kind == "diagnostics"
    case .sessionRepair: return kind == "session-recovery"
    case .runtimeReset: return kind == "runtime-reset"
    case .nativeRestart: return kind == "native-restart"
    case .localModelInit: return kind == "local-model-init"
    default: return false
    }
  }

  public var recoverableFence: JSONValue? {
    let result = value["result"]
    let fence = result?["observation"]?["session_fence"]
    guard kind == "diagnostics", state == "refreshed",
      result?["code"]?.string == "observations-collected",
      (result?["captured_at"]?.integer ?? 0) >= (value["created_at"]?.integer ?? 0),
      (result?["captured_at"]?.integer ?? 0) < (value["expires_at"]?.integer ?? 0),
      result?["observation"]?["work_slot"]?.string == "free",
      fence?["cleanup_proven"]?.boolean == true, fence?["recovery_state"]?.string == "recoverable",
      ["denied", "revoked", "closed", "expired", "failed"].contains(
        fence?["session_state"]?.string ?? ""),
      fence?["session_id"]?.string?.isEmpty == false,
      fence?["fingerprint"]?.string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression)
        != nil
    else { return nil }
    return fence
  }

  public func remainingSeconds(elapsed: TimeInterval = 0) -> TimeInterval {
    TimeInterval((value["expires_at"]?.integer ?? 0) - (value["server_observed_at"]?.integer ?? 0))
      - max(0, elapsed)
  }

  public var recoveryStatus: String {
    guard kind == "work-recovery", state == "recovered" else { return state }
    return value["result"]?["code"]?.string == "review-authorized"
      ? "Review authorized" : "Eligibility checked"
  }

  public var explanation: String {
    switch state {
    case "queued":
      "Queued. Waiting for the target to process this request."
    case "checking": "The target is checking this request. Awaiting its result."
    case "refreshed":
      "Fresh inspection recorded. Provider readiness and work progress remain separate observations."
    case "recovered" where kind == "work-recovery":
      value["result"]?["code"]?.string == "review-authorized"
        ? "A fresh review is authorized. Check the worker’s progress to verify it runs."
        : "The worker rechecked eligibility. Work may still be waiting for a prerequisite."
    case "recovered":
      "The closed session was cleared. Other work and retry limits remain in place."
    case "reset" where kind == "idle-reset":
      "The idle runtime was reset. Check subsequent progress to verify work resumes."
    case "reset":
      "Owned runtime activity was reset. Identity, sign-in, mode, journals and retry budgets were preserved."
    case "restarted":
      "Native identity and worker services were verified after restart. Only unchanged verified prior mode may be restored."
    case "initialized":
      "Local model runtime and weights were verified and published to authenticated model options."
    case "operator-required":
      "Evidence or native effects remain uncertain. Do not force-clear fences or repeat the action."
    case "expired":
      kind == "local-model-init"
        ? "The fixed 60-minute local model initialization window expired. No successful initialization is implied."
        : "The fixed 15-minute control expired. No successful action is implied."
    default: "The operation was rejected. Inspect its result code and current prerequisites."
    }
  }
}

public struct AgentDiagnosticsCache: Codable, Sendable {
  public let settings: ConnectionSettings
  public let binding: IdentityBinding
  public let actor: JSONValue
  public var records: [AgentDiagnosticsRecord]
  public var operations: [JSONValue] = []

  public func validate() throws {
    try settings.validate()
    let current = try AgentSnapshot(actor)
    guard current.id == binding.agentID, current.active, binding.generation > 0,
      Set(records.map(\.id)).count == records.count,
      records.allSatisfy({ current.founder || $0.id == current.id })
    else {
      throw CLIFailure.protocolError("Saved diagnostics are outside their original identity scope.")
    }
    for record in records {
      _ = try AgentDiagnosticsRecord(
        record.value, agentID: record.id, capturedAt: record.capturedAt)
    }
    for value in operations {
      let operation = try AgentControlOperation(value)
      guard value["requester_id"]?.string == current.id || operation.targetID == current.id else {
        throw CLIFailure.protocolError(
          "Saved operation is outside the original diagnostic authority.")
      }
    }
  }
}
