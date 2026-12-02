import Foundation

public struct TaskFilters: Codable, Hashable, Sendable {
  public var project = ""
  public var status = ""
  public var assignee = ""
  public var mine = true
  public var archived = false
  public var search = ""
  public init() {}

  public func query(actorID: String?) -> ReadQuery {
    ReadQuery(
      .tasks, project: project, assignee: mine ? actorID ?? "" : assignee,
      status: status, archived: archived)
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
