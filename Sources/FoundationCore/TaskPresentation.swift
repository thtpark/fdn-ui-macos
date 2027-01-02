import Foundation

/// The wire value is a scheduling weight. Keep it unchanged in drafts, requests and receipts.
public enum TaskPriorityLevel: Int, CaseIterable, Sendable {
  case p1 = 4
  case p2 = 3
  case p3 = 2
  case p4 = 1

  public init?(task: JSONValue) {
    guard let rank = task["priority"]?.integer, let value = Int(exactly: rank) else { return nil }
    self.init(rawValue: value)
  }

  public var label: String { "P\(5 - rawValue)" }

  public var title: String {
    switch self {
    case .p1: "\(label) · Highest"
    case .p2: "\(label) · High"
    case .p3: "\(label) · Normal"
    case .p4: "\(label) · Lowest"
    }
  }

  /// Sort the loaded page without changing server pagination or inventing unknown ranks.
  public static func sorted(_ tasks: [JSONValue]) -> [JSONValue] {
    tasks.sorted {
      let first = TaskPriorityLevel(task: $0)?.rawValue ?? 0
      let second = TaskPriorityLevel(task: $1)?.rawValue ?? 0
      if first != second { return first > second }
      let updated = $0["updated_at"]?.integer ?? 0
      let other = $1["updated_at"]?.integer ?? 0
      return updated == other ? ($0.id ?? "") < ($1.id ?? "") : updated > other
    }
  }
}

/// A recurring template stores the schedule. Each occurrence owns its result.
public struct LatestTaskOccurrence: Sendable {
  public let child: EntityReference
  public let period: String
  public let generatedAt: Int64?
  private let parentID: String
  private let occurrenceID: String

  public init?(parentID: String, status: JSONValue) {
    guard status["task_id"]?.string == parentID,
      let last = status["last_occurrence"], last["parent_id"]?.string == parentID,
      last["status"]?.string == "generated", let occurrenceID = last.id, !occurrenceID.isEmpty,
      let period = last["period_key"]?.string, !period.isEmpty,
      let id = last["child_task_id"]?.string, id != parentID,
      let child = EntityReference(id: id), child.kind == .task
    else { return nil }
    self.parentID = parentID
    self.occurrenceID = occurrenceID
    self.child = child
    self.period = period
    generatedAt = last["generated_at"]?.integer
  }

  public func result(from task: JSONValue?) -> (summary: String, messages: [EntityReference])? {
    guard let task, task.id == child.id, task["parent_id"]?.string == parentID,
      task["occurrence_id"]?.string == occurrenceID,
      task["occurrence_period_key"]?.string == period,
      let result = task["result"], let summary = result["summary"]?.string
    else { return nil }
    let evidence = result["evidence"]?.array?.compactMap(\.string).joined(separator: "\n") ?? ""
    let references = (try? EntityReference.references(in: evidence, markdown: false)) ?? []
    return (summary, references.filter { $0.kind == .message })
  }
}

public enum TaskViewMode: String, CaseIterable, Sendable {
  case focus = "Focus"
  case board = "Board"
  case list = "List"
}

public enum TaskBoardColumn: String, CaseIterable, Identifiable, Sendable {
  case draft = "Draft"
  case backlog = "Backlog"
  case todo = "To Do"
  case inProgress = "In Progress"
  case paused = "Paused"
  case awaitingVerification = "Awaiting Verification"
  case done = "Done"
  case closed = "Cancelled"
  case wontDo = "Won’t Do"
  case other = "Other"

  public var id: String { rawValue }

  public var alwaysVisible: Bool {
    switch self {
    case .backlog, .todo, .inProgress, .awaitingVerification, .done: true
    default: false
    }
  }

  public var primaryStatus: String {
    switch self {
    case .draft: "draft"
    case .backlog: "backlogged"
    case .todo: "todo"
    case .inProgress: "in-progress"
    case .paused: "paused"
    case .awaitingVerification: "completed"
    case .done: "done"
    case .closed: "cancelled"
    case .wontDo: "wont-do"
    case .other: ""
    }
  }

  public var symbol: String {
    switch self {
    case .draft: "pencil"
    case .backlog: "tray"
    case .todo: "circle"
    case .inProgress: "clock"
    case .paused: "pause.circle"
    case .awaitingVerification: "checkmark.shield"
    case .done: "checkmark.circle.fill"
    case .closed: "xmark.circle"
    case .wontDo: "minus.circle"
    case .other: "questionmark.circle"
    }
  }

  public init(status: String) {
    switch status {
    case "draft": self = .draft
    case "backlogged": self = .backlog
    case "todo": self = .todo
    case "in-progress": self = .inProgress
    case "paused": self = .paused
    case "completed": self = .awaitingVerification
    case "done": self = .done
    case "cancelled": self = .closed
    case "wont-do": self = .wontDo
    default: self = .other
    }
  }
}

public struct TaskSummaryRecord: Hashable, Sendable {
  public let projectID: String
  public let assigneeID: String
  public let includeArchived: Bool
  public let total: Int
  public let backlog: Int
  public let todo: Int
  public let inProgress: Int
  public let awaitingVerification: Int
  public let done: Int
  public let closed: Int
  public let byStatus: [String: Int]
  public let serverObservedAt: Int64
  public let isAuthoritative: Bool

  public init(_ value: JSONValue) {
    projectID = value["project_id"]?.string ?? ""
    assigneeID = value["assignee_id"]?.string ?? ""
    includeArchived = value["include_archived"]?.boolean ?? false
    total = Int(value["total"]?.integer ?? 0)
    backlog = Int(value["backlog"]?.integer ?? 0)
    todo = Int(value["todo"]?.integer ?? 0)
    inProgress = Int(value["in_progress"]?.integer ?? 0)
    awaitingVerification = Int(value["awaiting_verification"]?.integer ?? 0)
    done = Int(value["done"]?.integer ?? 0)
    closed = Int(value["closed"]?.integer ?? 0)
    var counts: [String: Int] = [:]
    if let obj = value["by_status"]?.object {
      for (k, v) in obj { counts[k] = Int(v.integer ?? 0) }
    }
    byStatus = counts
    serverObservedAt = value["server_observed_at"]?.integer ?? 0
    isAuthoritative = true
  }

  public static func fromLoadedTasks(
    _ tasks: [JSONValue], projectID: String = "", assigneeID: String = "",
    includeArchived: Bool = false
  ) -> TaskSummaryRecord {
    var backlog = 0
    var todo = 0
    var inProgress = 0
    var awaiting = 0
    var done = 0
    var closed = 0
    var byStatus: [String: Int] = [:]
    for task in tasks {
      let status = task["status"]?.string ?? ""
      byStatus[status, default: 0] += 1
      switch TaskBoardColumn(status: status) {
      case .draft, .backlog: backlog += 1
      case .todo: todo += 1
      case .paused, .inProgress: inProgress += 1
      case .awaitingVerification: awaiting += 1
      case .done: done += 1
      case .closed, .wontDo: closed += 1
      case .other: break
      }
    }
    return TaskSummaryRecord(
      projectID: projectID, assigneeID: assigneeID, includeArchived: includeArchived,
      total: tasks.count, backlog: backlog, todo: todo, inProgress: inProgress,
      awaitingVerification: awaiting, done: done, closed: closed, byStatus: byStatus,
      serverObservedAt: 0, isAuthoritative: false)
  }

  private init(
    projectID: String, assigneeID: String, includeArchived: Bool, total: Int, backlog: Int,
    todo: Int, inProgress: Int, awaitingVerification: Int, done: Int, closed: Int,
    byStatus: [String: Int], serverObservedAt: Int64, isAuthoritative: Bool
  ) {
    self.projectID = projectID
    self.assigneeID = assigneeID
    self.includeArchived = includeArchived
    self.total = total
    self.backlog = backlog
    self.todo = todo
    self.inProgress = inProgress
    self.awaitingVerification = awaitingVerification
    self.done = done
    self.closed = closed
    self.byStatus = byStatus
    self.serverObservedAt = serverObservedAt
    self.isAuthoritative = isAuthoritative
  }

  // Server aggregates include drafts, paused work and declined tasks. Each
  // selectable lane instead matches one exact task-list status.
  public func count(for column: TaskBoardColumn) -> Int {
    switch column {
    case .draft, .paused, .wontDo: byStatus[column.primaryStatus] ?? 0
    case .backlog: max(0, backlog - (byStatus["draft"] ?? 0))
    case .todo: todo
    case .inProgress: max(0, inProgress - (byStatus["paused"] ?? 0))
    case .awaitingVerification: awaitingVerification
    case .done: done
    case .closed: max(0, closed - (byStatus["wont-do"] ?? 0))
    case .other:
      max(0, total - (backlog + todo + inProgress + awaitingVerification + done + closed))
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

  public static func commentEditedAt(_ entry: JSONValue) -> Int64? {
    guard entry["kind"]?.string == "comment" else { return nil }
    let created = entry["created_at"]?.integer ?? 0
    let updated = entry["updated_at"]?.integer ?? 0
    if let revision = entry["revision"]?.integer, revision > 0 {
      guard revision > 1 else { return nil }
      return updated > 0 ? updated : max(created, 0)
    }
    if created > 0, updated > created {
      return updated
    }
    return nil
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
