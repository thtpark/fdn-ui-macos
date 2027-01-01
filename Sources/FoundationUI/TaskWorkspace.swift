import FoundationCore
import FoundationMedia
import SwiftUI

struct TaskWorkspace: View {
  @Bindable var model: AppModel
  @AppStorage("foundation.tasks.viewMode") private var viewMode = TaskViewMode.focus.rawValue

  private var resolvedMode: TaskViewMode {
    TaskViewMode(rawValue: viewMode) ?? .focus
  }

  private var listQuery: ReadQuery { model.taskFilters.query(actorID: model.actor?.id) }
  private var boardQuery: ReadQuery { model.taskFilters.boardQuery(actorID: model.actor?.id) }
  private var summaryQuery: ReadQuery {
    model.taskFilters.summaryQuery(
      actorID: model.actor?.id, includeAssignee: resolvedMode == .list)
  }
  private var awaitingQuery: ReadQuery {
    ReadQuery(
      .tasks, project: model.taskFilters.project, status: "completed",
      archived: model.taskFilters.archived)
  }
  private var assignedQuery: ReadQuery {
    ReadQuery(
      .tasks, project: model.taskFilters.project, assignee: model.actor?.id ?? "",
      archived: model.taskFilters.archived)
  }
  private var listQueries: [ReadQuery] {
    switch resolvedMode {
    case .focus: [awaitingQuery, assignedQuery, ReadQuery(.mentions), summaryQuery]
    case .board:
      model.taskFilters.hasCoordinationFilter ? [boardQuery] : [boardQuery, summaryQuery]
    case .list: model.taskFilters.hasCoordinationFilter ? [listQuery] : [listQuery, summaryQuery]
    }
  }

  private struct ReadPlan: Equatable {
    let section: WorkspaceSection?
    let task: ReadQuery?
    let activity: [ReadQuery]
    let lists: [ReadQuery]

    var observed: [ReadQuery] { [task].compactMap { $0 } + activity + lists }
  }

  private var readPlan: ReadPlan {
    let task = model.selectedTaskID.map { ReadQuery(.task, id: $0) }
    return ReadPlan(
      section: model.section, task: task,
      activity: task.map { TaskActivityFilter(tab: model.taskTab).queries(taskID: $0.id) } ?? [],
      lists: listQueries)
  }

  private var currentSummary: TaskSummaryRecord {
    // Foundation's task summary cannot filter by owner or prerequisite.
    if resolvedMode == .focus || !model.taskFilters.hasCoordinationFilter,
      let raw = model.resource(summaryQuery).value
    {
      return TaskSummaryRecord(raw)
    }
    let fallbackItems: [JSONValue] =
      resolvedMode == .board
      ? model.resource(boardQuery).items
      : model.resource(listQuery).items
    return TaskSummaryRecord.fromLoadedTasks(
      model.taskFilters.hasCoordinationFilter
        ? model.taskFilters.matching(fallbackItems) : fallbackItems,
      projectID: model.taskFilters.project,
      assigneeID: resolvedMode == .list && model.taskFilters.mine
        ? (model.actor?.id ?? "") : model.taskFilters.assignee,
      includeArchived: model.taskFilters.archived)
  }

  private var selectedProjectName: String {
    model.taskFilters.project.isEmpty
      ? "All projects" : model.name(for: model.taskFilters.project)
  }

  var body: some View {
    let plan = readPlan
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          Text("Tasks").font(.title2.bold())
          Menu {
            Button {
              model.taskFilters.selectProject("")
            } label: {
              Label(
                "All projects",
                systemImage: model.taskFilters.project.isEmpty ? "checkmark" : "folder")
            }
            if !model.projects.isEmpty {
              Divider()
              ForEach(model.projects, id: \.id) { project in
                let projectID = project.id ?? ""
                Button {
                  model.taskFilters.selectProject(projectID)
                } label: {
                  Label(
                    project["name"]?.string ?? projectID,
                    systemImage: model.taskFilters.project == projectID ? "checkmark" : "folder")
                }
              }
            }
            Divider()
            Button("Manage projects…", systemImage: "folder.badge.gearshape") {
              model.section = .projects
            }
            Button("New project…", systemImage: "folder.badge.plus") {
              model.editor = EditorRequest(.projectCreate)
            }
            .disabled(!model.manualAvailable)
          } label: {
            Label(selectedProjectName, systemImage: "folder")
          }
          .fixedSize()
          .accessibilityIdentifier("tasks-project-menu")

          Spacer()

          Picker("Task view", selection: $viewMode) {
            Text(TaskViewMode.focus.rawValue).tag(TaskViewMode.focus.rawValue)
            Text(TaskViewMode.board.rawValue).tag(TaskViewMode.board.rawValue)
            Text(TaskViewMode.list.rawValue).tag(TaskViewMode.list.rawValue)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(width: 230)
          .accessibilityIdentifier("task-view-mode")

          ManualButton(
            title: "New task", symbol: "plus", model: model, request: EditorRequest(.taskCreate))
        }

        if resolvedMode == .board || resolvedMode == .list {
          TaskStatusSummaryStrip(
            summary: currentSummary,
            selectedColumn: model.taskFilters.status.isEmpty
              ? nil : TaskBoardColumn(status: model.taskFilters.status),
            compactGrid: false
          ) { column in
            if resolvedMode == .board {
              model.taskFilters.status = column.primaryStatus
              model.taskFilters.mine = false
              viewMode = TaskViewMode.list.rawValue
            } else {
              if !model.taskFilters.status.isEmpty
                && TaskBoardColumn(status: model.taskFilters.status) == column
              {
                model.taskFilters.status = ""
              } else {
                model.taskFilters.status = column.primaryStatus
              }
            }
          }
        }

        if resolvedMode != .focus && model.taskFilters.hasCoordinationFilter {
          Text("Counts reflect loaded tasks matching the selected filters.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if resolvedMode == .board && model.supportsTaskCoordination {
          HStack { TaskCoordinationFilters(model: model, filters: $model.taskFilters) }
            .controlSize(.small)
        }
        if resolvedMode == .list {
          TaskFilterToolbar(model: model, filters: $model.taskFilters)
        }
      }.padding(16).background(.bar)
      Divider()

      switch resolvedMode {
      case .focus:
        focusContent
      case .board:
        boardContent
      case .list:
        listContent
      }
    }
    // One owner for subscriptions. A selection doesn't restart list reads,
    // and a filter change doesn't delay or refetch the selected task.
    .onChange(of: plan, initial: true) { _, current in
      guard current.section == .tasks || current.section == .overview else { return }
      model.activeQueries = current.observed
    }
    .task(id: plan.task) {
      if let task = plan.task { await model.load(task) }
    }
    .task(id: plan.activity) {
      for query in plan.activity {
        guard !Task.isCancelled else { return }
        await model.load(query)
      }
    }
    .task(id: plan.lists) {
      for query in plan.lists {
        guard !Task.isCancelled else { return }
        await model.load(query)
      }
    }
  }

  @ViewBuilder private var focusContent: some View {
    let awaiting = model.resource(awaitingQuery).items
    let mentions = model.resource(ReadQuery(.mentions)).items
    let assigned = model.resource(assignedQuery).items.filter { task in
      let status = task["status"]?.string ?? ""
      return !["done", "cancelled", "wont-do", "completed"].contains(status)
    }
    HSplitView {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if awaiting.isEmpty && mentions.isEmpty && assigned.isEmpty
            && model.resource(awaitingQuery).value != nil
            && model.resource(assignedQuery).value != nil
          {
            VStack(spacing: 12) {
              ContentUnavailableView(
                "Nothing in Focus", systemImage: "checkmark.circle",
                description: Text(
                  "No results awaiting verification, pending mentions, or open assignments."))
              HStack(spacing: 12) {
                Button("Open Board") { viewMode = TaskViewMode.board.rawValue }
                  .buttonStyle(.borderedProminent)
                Button("Browse All Tasks") {
                  model.taskFilters.mine = false
                  viewMode = TaskViewMode.list.rawValue
                }
                .buttonStyle(.bordered)
              }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
          } else {
            if !awaiting.isEmpty {
              focusSection("Awaiting verification", count: currentSummary.awaitingVerification) {
                ForEach(awaiting, id: \.id) { task in
                  focusTaskButton(task)
                }
              }
            }
            if !mentions.isEmpty {
              focusSection("Mentions", count: mentions.count) {
                ForEach(Array(mentions.enumerated()), id: \.offset) { _, mention in
                  focusMentionRow(mention)
                }
              }
            }
            if !assigned.isEmpty {
              focusSection("Assigned to me", count: assigned.count) {
                ForEach(assigned, id: \.id) { task in
                  focusTaskButton(task)
                }
              }
            }
          }
        }.padding(16)
      }
      .frame(minWidth: 310, idealWidth: 360, maxWidth: 440)
      .background(.background)
      .accessibilityIdentifier("task-focus-list")

      if let id = model.selectedTaskID {
        detailPane(id: id)
      } else {
        ContentUnavailableView(
          "Select a task", systemImage: "checklist",
          description: Text("Choose an item from Focus to inspect its details and result.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func focusSection<Content: View>(
    _ title: String, count: Int, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title.uppercased())
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer()
        Text(count, format: .number)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }.padding(.horizontal, 6)
      VStack(spacing: 4) { content() }
    }
  }

  private func focusTaskButton(_ task: JSONValue) -> some View {
    let selected = model.selectedTaskID == task.id
    return Button {
      model.selectedTaskID = task.id
    } label: {
      TaskIssueRow(
        task: task, project: model.name(for: task["project_id"]?.string),
        assignee: model.name(for: task["assignee_id"]?.string)
      )
      .padding(.horizontal, 10).padding(.vertical, 4)
      .background(
        selected ? Color.foundationAccent.opacity(0.12) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("task-row-\(task.id ?? "")")
  }

  private func focusMentionRow(_ mention: JSONValue) -> some View {
    let taskID = mention["task_id"]?.string ?? ""
    let entryID = mention["entry_id"]?.string ?? ""
    return HStack(spacing: 10) {
      Button {
        if !taskID.isEmpty { model.selectedTaskID = taskID }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "at").foregroundStyle(Color.foundationAccent)
          VStack(alignment: .leading, spacing: 2) {
            EntityLink(entryID, title: "Pending mention").font(.subheadline.weight(.medium))
            if !taskID.isEmpty {
              Text(model.name(for: taskID)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      ManualButton(
        title: "Handle", symbol: "checkmark", model: model,
        request: EditorRequest(.mention, target: entryID, basis: mention))
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder private var boardContent: some View {
    if let id = model.selectedTaskID {
      HSplitView {
        TaskResultsPane(
          model: model, query: boardQuery, viewMode: TaskViewMode.board.rawValue,
          summary: currentSummary
        )
        .frame(minWidth: 520, maxWidth: .infinity)
        detailPane(id: id)
          .frame(minWidth: 400, idealWidth: 460, maxWidth: 560)
      }
    } else {
      TaskResultsPane(
        model: model, query: boardQuery, viewMode: TaskViewMode.board.rawValue,
        summary: currentSummary)
    }
  }

  @ViewBuilder private var listContent: some View {
    if let id = model.selectedTaskID {
      HSplitView {
        TaskResultsPane(
          model: model, query: listQuery, viewMode: TaskViewMode.list.rawValue,
          summary: currentSummary
        )
        .frame(minWidth: 290, idealWidth: 350, maxWidth: 430)
        detailPane(id: id)
      }
    } else {
      TaskResultsPane(
        model: model, query: listQuery, viewMode: TaskViewMode.list.rawValue,
        summary: currentSummary)
    }
  }

  private func detailPane(id: String) -> some View {
    VStack(spacing: 0) {
      HStack {
        Text("Task").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button {
          model.selectedTaskID = nil
        } label: {
          Label("Close issue", systemImage: "xmark")
        }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Close issue")
      }.padding(.horizontal, 20).padding(.vertical, 8)
      TaskDetailView(model: model, id: id)
    }.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct TaskResultsPane: View {
  @Bindable var model: AppModel
  let query: ReadQuery
  let viewMode: String
  let summary: TaskSummaryRecord

  var body: some View {
    let state = model.resource(query)
    let tasks = model.taskFilters.matching(state.items)
    VStack(spacing: 0) {
      ResourceContent(state: state) { _ in EmptyView() }.padding(.horizontal, 16)
      if viewMode == TaskViewMode.board.rawValue {
        TaskBoardView(tasks: tasks, summary: summary) { task in
          Button {
            model.selectedTaskID = task.id
          } label: {
            TaskIssueRow(
              task: task, project: model.name(for: task["project_id"]?.string),
              assignee: model.name(for: task["assignee_id"]?.string)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .background(Color.accentColor.opacity(model.selectedTaskID == task.id ? 0.1 : 0))
          .accessibilityIdentifier("task-row-\(task.id ?? "")")
        }
      } else {
        List(selection: $model.selectedTaskID) {
          ForEach(tasks, id: \.id) { task in
            TaskIssueRow(
              task: task, project: model.name(for: task["project_id"]?.string),
              assignee: model.name(for: task["assignee_id"]?.string)
            )
            .tag(task.id ?? "").accessibilityIdentifier("task-row-\(task.id ?? "")")
          }
        }.listStyle(.plain).overlay {
          if state.value != nil && tasks.isEmpty {
            ContentUnavailableView("No matching tasks", systemImage: "checklist")
          }
        }.accessibilityIdentifier("task-list")
      }
      if state.nextCursor != nil || state.newerAvailable {
        HStack {
          if state.nextCursor != nil {
            Button("Load more tasks", systemImage: "arrow.down") {
              Task { await model.load(query, more: true) }
            }.disabled(state.loading)
          }
          if state.newerAvailable {
            Button("Show latest tasks", systemImage: "arrow.clockwise") {
              Task { await model.load(query, reset: true) }
            }.disabled(state.loading)
          }
        }.padding(12)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private extension TaskActivityFilter {
  init(tab: String) {
    switch tab {
    case "Comments": self = .comments
    case "Worklogs": self = .worklogs
    case "Runs & result": self = .runs
    default: self = .all
    }
  }
}

struct TaskDetailView: View {
  let model: AppModel
  let id: String
  private var activity: Binding<TaskActivityFilter> {
    Binding(
      get: { TaskActivityFilter(tab: model.taskTab) },
      set: {
        switch $0 {
        case .all: model.taskTab = "Activity"
        case .comments: model.taskTab = "Comments"
        case .worklogs: model.taskTab = "Worklogs"
        case .runs: model.taskTab = "Runs & result"
        }
      })
  }

  var body: some View {
    TaskDetailContent(
      model: model, id: id, activityFilter: activity, actionsEnabled: model.manualAvailable,
      showHistory: model.taskTab == "History", showTechnical: model.taskTab == "Technical"
    ) {
      NativeScrollMemory(model: model, key: "task:\(id):\(model.taskTab)")
    }.id(id)
  }
}
