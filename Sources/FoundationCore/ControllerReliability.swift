/// Presentation only. Only the server can classify a stall or authorize recovery.
/// In particular, never compare the worker's clocks with the server's or the device's.
public struct ControllerNotice: Equatable, Sendable {
  public let title: String
  public let detail: String
  public let nextAction: String?
  public let incidentSince: Int64?
  public let lastActionAt: Int64?

  public init?(_ record: AgentDiagnosticsRecord, saved: Bool) {
    let value = record.value
    guard ["blocked", "unknown"].contains(value["state"]?.string ?? ""),
      let reason = value["reason"]?.string
    else { return nil }

    let explanation: String
    switch reason {
    case "controller-stalled":
      title = "Controller stall reported"
      explanation =
        "The worker may still be sending heartbeats. Check what already took effect before repeating work."
    case "controller-error":
      title = "Controller error"
      explanation = "Check the failed step before repeating any work."
    case "invocation-uncertain", "unreconciled-claim":
      title = "Work outcome unknown"
      explanation =
        "Check what already happened before another attempt. Repeating work could duplicate changes."
    case "report-pending":
      title = "Report pending"
      explanation =
        "Work may already be complete. Check delivery of the original report before running anything again."
    case "provider-reply-invalid":
      title = "Reply could not be applied"
      explanation =
        "Review the previous work and any changes it made before requesting a new reply."
    case "phase-deadline-exceeded", "work-progress-stale":
      title = "Work progress uncertain"
      explanation =
        "Check the current step and any changes already made. A heartbeat alone cannot confirm progress."
    default:
      return nil
    }

    if saved || value["stale"]?.boolean != false {
      detail = "Earlier observation. Refresh diagnostics to check the current state before acting."
      nextAction = nil
    } else if value["mode"]?.string == "manual" {
      detail = "The agent is in manual mode. Review its previous work before resuming automation."
      nextAction = nil
    } else {
      detail = explanation
      // Keep server guidance, including any attempt count, intact. Never parse it for commands.
      nextAction = value["next_action"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    let incident = value["incident"]
    incidentSince =
      incident?["kind"]?.string == reason && incident?["state"]?.string == "active"
      ? incident?["since"]?.integer : nil
    lastActionAt = value["health"]?["last_action_at"]?.integer
  }
}

/// A task can require inspection while its assignee continues other work.
public enum TaskRetryNotice: Equatable, Sendable {
  case review, inspecting, waiting

  public init?(_ task: JSONValue) {
    guard task["status"]?.string == "paused", (task["archived_at"]?.integer ?? 0) == 0,
      task["repetitive"]?.boolean != true,
      task["retry_approval"] == nil || task["retry_approval"] == .null
    else { return nil }

    let waiting = task["waiting"]
    let unsafe = task["unsafe_retry"]?.boolean == true
    guard waiting?["kind"]?.string == "retry" || ((waiting == nil || waiting == .null) && unsafe)
    else { return nil }
    if let run = task["active_run"], run != .null {
      guard run["kind"]?.string == "recovery" else { return nil }
      self = .inspecting
    } else {
      self = unsafe ? .review : .waiting
    }
  }

  public var title: String {
    switch self {
    case .review: "Task needs reconciliation"
    case .inspecting: "Task inspection in progress"
    case .waiting: "Task awaiting retry"
    }
  }

  public var detail: String {
    switch self {
    case .review:
      "Check the previous run for changes before retrying this task. The assignee may still be handling other work."
    case .inspecting:
      "Wait for the inspection result. The previous run may already have made changes."
    case .waiting:
      "Review the last run and the task’s retry policy. This pause alone does not indicate an agent failure."
    }
  }
}
