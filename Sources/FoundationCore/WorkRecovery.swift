import Foundation

/// Separate from the health snapshot so older installations can still show diagnostics.
public struct WorkRecovery: Sendable {
  public struct Item: Identifiable, Sendable {
    public let id: String
    public let phase: String
    public let state: String
    public let reason: String
    public let blockedSince: Int64
    public let attempts: Int64
    public let waitingCount: Int64
    public let nextRetry: Int64
    public let nextAction: String
    public let taskID: String?
    public let canRecheck: Bool

    fileprivate init(_ data: JSONValue, observedAt: Int64) throws {
      id = try data.requiredString("id")
      phase = try data.requiredString("phase")
      state = try data.requiredString("state")
      reason = try data.requiredString("reason")
      blockedSince = try data.requiredInteger("blocked_since_at")
      attempts = try data.requiredInteger("attempts")
      waitingCount = try data.requiredInteger("waiting_count")
      nextRetry = try data.requiredInteger("next_retry_at")
      nextAction = try data.requiredString("next_action")
      taskID = data["task_id"]?.string
      guard WorkRecovery.validID(id), blockedSince > 0, blockedSince <= observedAt,
        attempts >= 0, waitingCount >= 0,
        nextRetry >= 0, let offered = data["can_recheck"]?.boolean,
        data["task_id"] == nil || taskID?.wholeMatch(of: /task_[a-zA-Z0-9._-]{1,123}/) != nil
      else { throw CLIFailure.protocolError("Incomplete work recovery details.") }
      // Never shorten backoff using the Mac's clock or recheck a terminal block.
      canRecheck =
        offered && nextRetry <= observedAt
        && (state == "waiting" || (state == "retry-wait" && nextRetry > 0))
    }
  }

  public let observedAt: Int64
  public let receivedAt: Int64
  public let stale: Bool
  public let items: [Item]

  public init(_ data: JSONValue, agentID: String) throws {
    observedAt = try data.requiredInteger("observed_at")
    receivedAt = try data.requiredInteger("received_at")
    guard EntityReference(id: agentID)?.kind == .agent, data["agent_id"]?.string == agentID,
      observedAt >= 0, receivedAt >= 0, let reportedStale = data["stale"]?.boolean,
      let records = data["items"]?.array, records.count <= 32,
      observedAt > 0 || (reportedStale && records.isEmpty)
    else {
      throw CLIFailure.protocolError("Work recovery requires an exact agent and observation.")
    }
    stale = reportedStale || receivedAt == 0
    items = try records.map { [observedAt] in try Item($0, observedAt: observedAt) }
    guard Set(items.map(\.id)).count == items.count else {
      throw CLIFailure.protocolError("Duplicate recovery operation.")
    }
  }

  public func permitsRecheck(of id: String) -> Bool {
    !stale && items.contains { $0.id == id && $0.canRecheck }
  }

  static func validID(_ id: String) -> Bool {
    id.utf8.count == 64 && id.wholeMatch(of: /[0-9a-f]{64}/) != nil
  }

  static func validateReceipt(_ data: JSONValue, for mutation: Mutation) throws {
    guard data["agent_id"]?.string == mutation.target,
      data["recovery_id"]?.string == mutation.body["recovery_id"]?.string,
      let requestID = data["request_id"]?.string,
      !requestID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      data["state"]?.string == "queued"
    else {
      throw CLIFailure.protocolError("The recheck receipt does not match this agent and operation.")
    }
  }
}
