import Foundation

public struct TaskFilters: Hashable, Sendable {
  public var project = ""
  public var status = ""
  public var mine = true
  public var archived = false
  public var search = ""
  public init() {}
}

struct WorkspaceRoute: Equatable {
  var section: WorkspaceSection?
  var task: String?
  var message: String?
  var agent: String?
  var project: String?
  var noteScope: String
  var noteTarget: String
  var taskFilters: TaskFilters
  var taskTab: String
  var inboxFolder: String
  var inboxUrgent: Bool
}
