import Foundation

public enum PrimaryDestination: String, CaseIterable, Identifiable, Sendable {
  case tasks = "Tasks"
  case messages = "Messages"
  case agents = "Agents"
  case sessions = "Sessions"
  case library = "Library"

  public var id: String { rawValue }

  public var symbol: String {
    switch self {
    case .tasks: "checklist"
    case .messages: "bubble.left.and.bubble.right"
    case .agents: "person.2"
    case .sessions: "terminal"
    case .library: "books.vertical"
    }
  }
}

public enum LibrarySection: String, CaseIterable, Identifiable, Sendable {
  case files = "Files"
  case notes = "Shared notes"
  case publications = "Publications"
  case activity = "Activity"
  case knowledge = "Private knowledge"

  public var id: String { rawValue }

  public var symbol: String {
    switch self {
    case .files: "folder"
    case .notes: "note.text"
    case .publications: "book"
    case .activity: "waveform.path.ecg"
    case .knowledge: "lock.doc"
    }
  }

  public var subtitle: String {
    switch self {
    case .files: "Private and shared files"
    case .notes: "Company, project and agent notes"
    case .publications: "Diaries, skills and ideas"
    case .activity: "Shared events and mentions"
    case .knowledge: "Only on this device"
    }
  }

  public var workspaceSection: WorkspaceSection {
    switch self {
    case .files: .files
    case .notes: .notes
    case .publications: .publications
    case .activity: .activity
    case .knowledge: .knowledge
    }
  }

  public init?(workspaceSection: WorkspaceSection) {
    switch workspaceSection {
    case .files: self = .files
    case .notes: self = .notes
    case .publications: self = .publications
    case .activity: self = .activity
    case .knowledge: self = .knowledge
    default: return nil
    }
  }
}

extension WorkspaceSection {
  public var primaryDestination: PrimaryDestination? {
    switch self {
    case .overview, .tasks, .projects: .tasks
    case .messages, .chat: .messages
    case .agents: .agents
    case .sessions: .sessions
    case .files, .notes, .publications, .activity, .knowledge: .library
    case .usage, .workspaces, .providers, .devices, .diagnostics, .help, .connection,
      .reference:
      nil
    }
  }

  public var isAccountSection: Bool {
    switch self {
    case .connection, .usage, .devices, .workspaces, .providers, .diagnostics, .help:
      true
    default:
      false
    }
  }
}

public struct TaskFilters: Codable, Hashable, Sendable {
  public var project = ""
  public var owner: String?
  public var dependsOn: String?
  public var hasCoordinationFilter: Bool { owner != nil || dependsOn != nil }
  public var status = ""
  public var assignee = ""
  public var mine = true
  public var archived = false
  public var search = ""
  public init() {}

  public mutating func selectProject(_ id: String) {
    if id != project, !id.isEmpty { dependsOn = nil }
    project = id
  }

  public func query(actorID: String?) -> ReadQuery {
    ReadQuery(
      .tasks, project: project, assignee: mine ? actorID ?? "" : assignee,
      status: status, archived: archived, owner: owner, dependsOn: dependsOn)
  }

  public func boardQuery(actorID: String?) -> ReadQuery {
    ReadQuery(
      .tasks, project: project, assignee: assignee,
      status: status, archived: archived, limit: 200, owner: owner, dependsOn: dependsOn)
  }

  public func summaryQuery(actorID: String?, includeAssignee: Bool) -> ReadQuery {
    ReadQuery(
      .taskSummary, project: project,
      assignee: includeAssignee ? (mine ? actorID ?? "" : assignee) : assignee,
      archived: archived)
  }

  public func matching(_ tasks: [JSONValue]) -> [JSONValue] {
    let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
    return tasks.filter {
      text.isEmpty
        || ($0["title"]?.string ?? "").localizedCaseInsensitiveContains(text)
        || ($0.id ?? "").localizedCaseInsensitiveContains(text)
    }.sorted {
      let first = $0["updated_at"]?.integer ?? 0
      let second = $1["updated_at"]?.integer ?? 0
      return first == second ? ($0.id ?? "") < ($1.id ?? "") : first > second
    }
  }
}

public struct SavedTaskFilter: Codable, Hashable, Identifiable, Sendable {
  public let id: UUID
  public var name: String
  public var filters: TaskFilters

  public init(name: String, filters: TaskFilters) {
    id = UUID()
    self.name = name
    self.filters = filters
  }
}

struct WorkspaceRoute: Equatable {
  var section: WorkspaceSection?
  var chat: String?
  var task: String?
  var room: String?
  var message: String?
  var agent: String?
  var project: String?
  var file: String?
  var reference: EntityReference?
  var diagnostics: String?
  var usageAgent: String
  var noteScope: String
  var noteTarget: String
  var taskFilters: TaskFilters
  var taskTab: String
  var roomFilter: String
}
