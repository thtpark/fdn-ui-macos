import Foundation

public enum TaskViewMode: String, CaseIterable, Sendable {
  case list = "List"
  case board = "Board"
}

public enum TaskBoardColumn: String, CaseIterable, Identifiable, Sendable {
  case backlog = "Backlog"
  case todo = "To Do"
  case inProgress = "In Progress"
  case awaitingVerification = "Awaiting Verification"
  case done = "Done"
  case closed = "Closed"
  case other = "Other"

  public var id: String { rawValue }

  public init(status: String) {
    switch status {
    case "draft", "backlogged": self = .backlog
    case "todo": self = .todo
    case "in-progress", "paused": self = .inProgress
    case "completed": self = .awaitingVerification
    case "done": self = .done
    case "cancelled", "wont-do": self = .closed
    default: self = .other
    }
  }
}

public enum TaskActivityFilter: String, CaseIterable, Identifiable, Sendable {
  case all = "All activity"
  case comments = "Comments"
  case worklogs = "Worklogs"
  case runs = "Runs"

  public var id: String { rawValue }

  public func queries(taskID: String) -> [ReadQuery] {
    switch self {
    case .all: [ReadQuery(.discussion, id: taskID), ReadQuery(.runs, id: taskID)]
    case .comments, .worklogs: [ReadQuery(.discussion, id: taskID)]
    case .runs: [ReadQuery(.runs, id: taskID)]
    }
  }
}

public struct TaskActivityEvent: Identifiable, Sendable {
  public let record: JSONValue
  public let kind: TaskActivityFilter
  public let timestamp: Int64
  public var id: String { "\(kind.rawValue):\(record.id ?? "")" }
}

public enum TaskPresentation {
  public static let statuses = [
    "draft", "backlogged", "todo", "in-progress", "paused", "completed", "done",
    "wont-do", "cancelled",
  ]

  public static func statusLabel(_ status: String) -> String {
    switch status {
    case "draft": "Draft"
    case "backlogged": "Backlog"
    case "todo": "To Do"
    case "in-progress": "In Progress"
    case "paused": "Paused"
    case "completed": "Awaiting Verification"
    case "done": "Done"
    case "wont-do": "Won't Do"
    case "cancelled": "Cancelled"
    default: status.isEmpty ? "Unknown" : status
    }
  }

  public static func timeline(
    discussion: [JSONValue], runs: [JSONValue], filter: TaskActivityFilter = .all
  ) -> [TaskActivityEvent] {
    let entries = discussion.compactMap { record -> TaskActivityEvent? in
      guard record.id != nil else { return nil }
      let kind: TaskActivityFilter
      switch record["kind"]?.string {
      case "comment": kind = .comments
      case "worklog": kind = .worklogs
      default: return nil
      }
      return TaskActivityEvent(
        record: record, kind: kind, timestamp: record["created_at"]?.integer ?? 0)
    }
    let executions = runs.compactMap { record -> TaskActivityEvent? in
      guard record.id != nil else { return nil }
      let finished = record["finished_at"]?.integer ?? 0
      return TaskActivityEvent(
        record: record, kind: .runs,
        timestamp: finished > 0 ? finished : record["started_at"]?.integer ?? 0)
    }
    return (entries + executions).filter { filter == .all || $0.kind == filter }.sorted {
      $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp > $1.timestamp
    }
  }
}
