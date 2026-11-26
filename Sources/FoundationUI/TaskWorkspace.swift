import FoundationCore
import FoundationMedia
import SwiftUI

struct TaskWorkspace: View {
  @Bindable var model: AppModel
  @AppStorage("foundation.tasks.viewMode") private var viewMode = TaskViewMode.list.rawValue
  private var query: ReadQuery { model.taskFilters.query(actorID: model.actor?.id) }

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 14) {
          Text("Tasks").font(.title2.bold())
          if model.resource(query).value != nil {
            Text("\(model.taskFilters.matching(model.resource(query).items).count) loaded")
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Picker("Task view", selection: $viewMode) {
            ForEach(TaskViewMode.allCases, id: \.self) { mode in
              Label(
                mode.rawValue, systemImage: mode == .board ? "rectangle.split.3x1" : "list.bullet"
              )
              .tag(mode.rawValue)
            }
          }.pickerStyle(.segmented).frame(width: 170).accessibilityIdentifier("task-view-mode")
          ManualButton(
            title: "New task", symbol: "plus", model: model, request: EditorRequest(.taskCreate))
        }
        TaskFilterToolbar(model: model, filters: $model.taskFilters)
      }.padding(16).background(.bar)
      Divider()
      if let id = model.selectedTaskID {
        HSplitView {
          TaskResultsPane(model: model, query: query, viewMode: viewMode)
            .frame(minWidth: 290, idealWidth: 340, maxWidth: 420)
          VStack(spacing: 0) {
            HStack {
              Text("Issue").font(.caption).foregroundStyle(.secondary)
              Spacer()
              Button {
                model.selectedTaskID = nil
              } label: {
                Label("Close issue", systemImage: "xmark")
              }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Close issue")
            }.padding(.horizontal, 20).padding(.vertical, 8)
            TaskDetailView(model: model, id: id, listQuery: query)
          }.frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        TaskResultsPane(model: model, query: query, viewMode: viewMode)
      }
    }.task(id: query) {
      if let id = model.selectedTaskID {
        let activityFilter: TaskActivityFilter =
          switch model.taskTab {
          case "Comments": .comments
          case "Worklogs": .worklogs
          case "Runs & result": .runs
          default: .all
          }
        let historyQueries = model.taskTab == "History" ? [ReadQuery(.taskHistory, id: id)] : []
        model.activeQueries =
          [query, ReadQuery(.task, id: id)] + activityFilter.queries(taskID: id) + historyQueries
      } else {
        model.activeQueries = [query]
      }
      await model.load(query)
    }.onChange(of: model.selectedTaskID) { _, value in
      if value == nil { model.activeQueries = [query] }
    }
  }
}

private struct TaskResultsPane: View {
  @Bindable var model: AppModel
  let query: ReadQuery
  let viewMode: String

  var body: some View {
    let state = model.resource(query)
    let tasks = model.taskFilters.matching(state.items)
    VStack(spacing: 0) {
      ResourceContent(state: state) { _ in EmptyView() }.padding(.horizontal, 16)
      if viewMode == TaskViewMode.board.rawValue {
        TaskBoardView(tasks: tasks) { task in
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

struct TaskDetailView: View {
  let model: AppModel
  let id: String
  let listQuery: ReadQuery
  private var query: ReadQuery { ReadQuery(.task, id: id) }
  private var activity: Binding<TaskActivityFilter> {
    Binding(
      get: {
        switch model.taskTab {
        case "Comments": .comments
        case "Worklogs": .worklogs
        case "Runs & result": .runs
        default: .all
        }
      },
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
    let historyQueries = model.taskTab == "History" ? [ReadQuery(.taskHistory, id: id)] : []
    let observed =
      [listQuery, query] + activity.wrappedValue.queries(taskID: id) + historyQueries
    TaskDetailContent(
      model: model, id: id, activityFilter: activity, actionsEnabled: model.manualAvailable,
      showHistory: model.taskTab == "History", showTechnical: model.taskTab == "Technical"
    ) {
      NativeScrollMemory(model: model, key: "task:\(id):\(model.taskTab)")
    }.id(id)
      .task(id: observed) {
        model.activeQueries = observed
        for resource in observed.dropFirst() { await model.load(resource) }
      }
  }
}
