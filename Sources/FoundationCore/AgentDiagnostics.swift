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
      ["diagnostics", "session-recovery", "runtime-reset", "native-restart", "local-model-init"]
        .contains(kind),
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
    self.value = value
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

  public var recoverableSessionFence: RecoverableSessionFence? {
    guard let fence = recoverableFence,
      let sessionID = fence["session_id"]?.string, !sessionID.isEmpty,
      let digest = fence["fingerprint"]?.string, !digest.isEmpty,
      let sessionState = fence["session_state"]?.string, !sessionState.isEmpty
    else { return nil }
    return RecoverableSessionFence(
      inspectionID: id, targetID: targetID, sessionID: sessionID, fenceDigest: digest,
      sessionState: sessionState)
  }

  public func remainingSeconds(elapsed: TimeInterval = 0) -> TimeInterval {
    TimeInterval((value["expires_at"]?.integer ?? 0) - (value["server_observed_at"]?.integer ?? 0))
      - max(0, elapsed)
  }

  public var explanation: String {
    switch state {
    case "queued":
      "Accepted and waiting for its independent receiver. No diagnostic, reset or restart has completed."
    case "checking": "The target is processing this exact control. Completion is not yet verified."
    case "refreshed":
      "Fresh inspection recorded. Provider readiness and work progress remain separate observations."
    case "recovered":
      "The exact proven closed-session fence was retired. Other work and retry fences remain."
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

public struct RecoverableSessionFence: Equatable, Sendable {
  public let inspectionID: String
  public let targetID: String
  public let sessionID: String
  public let fenceDigest: String
  public let sessionState: String

  public init(
    inspectionID: String, targetID: String, sessionID: String, fenceDigest: String,
    sessionState: String
  ) {
    self.inspectionID = inspectionID
    self.targetID = targetID
    self.sessionID = sessionID
    self.fenceDigest = fenceDigest
    self.sessionState = sessionState
  }
}

public struct SessionRecoveryConfirmation: Equatable, Sendable {
  public let targetID: String
  public let targetName: String
  public let inspectionID: String
  public let sessionID: String
  public let fenceDigest: String
  public var reason: String

  public init(
    targetID: String, targetName: String, inspectionID: String, sessionID: String,
    fenceDigest: String, reason: String = ""
  ) {
    self.targetID = targetID
    self.targetName = targetName
    self.inspectionID = inspectionID
    self.sessionID = sessionID
    self.fenceDigest = fenceDigest
    self.reason = reason
  }
}
