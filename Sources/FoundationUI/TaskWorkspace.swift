import FoundationCore
import FoundationMedia
import SwiftUI

struct TaskWorkspace: View {
  @Bindable var model: AppModel
  private var query: ReadQuery {
    ReadQuery(
      .tasks, project: model.taskFilters.project,
      assignee: model.taskFilters.mine ? model.actor?.id ?? "" : "",
      status: model.taskFilters.status,
      archived: model.taskFilters.archived)
  }
  private var filtered: [JSONValue] {
    model.resource(query).items.filter {
      model.taskFilters.search.isEmpty
        || ($0["title"]?.string ?? "").localizedCaseInsensitiveContains(model.taskFilters.search)
        || ($0.id ?? "").localizedCaseInsensitiveContains(model.taskFilters.search)
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("Tasks").font(.title2.bold())
          Spacer()
          ManualButton(
            title: "New", symbol: "plus", model: model, request: EditorRequest(.taskCreate))
        }
        TextField("Filter loaded tasks", text: $model.taskFilters.search).textFieldStyle(
          .roundedBorder)
        Picker("Project", selection: $model.taskFilters.project) {
          Text("All projects").tag("")
          ForEach(Array(model.projects.enumerated()), id: \.offset) { _, project in
            Text(project["name"]?.string ?? "Name not supplied").tag(project.id ?? "")
          }
        }
        Picker("Status", selection: $model.taskFilters.status) {
          Text("All statuses").tag("")
          ForEach(
            [
              "draft", "backlogged", "todo", "paused", "in-progress", "completed", "done",
              "wont-do", "cancelled",
            ], id: \.self
          ) { Text($0).tag($0) }
        }
        Toggle("Assigned to me", isOn: $model.taskFilters.mine)
        Toggle("Include archived", isOn: $model.taskFilters.archived)
        ResourceContent(state: model.resource(query)) { _ in
          Text("\(model.resource(query).items.count) loaded / current filter").font(.caption)
            .foregroundStyle(.secondary)
        }
        List(selection: $model.selectedTaskID) {
          ForEach(Array(filtered.enumerated()), id: \.offset) { _, task in
            VStack(alignment: .leading, spacing: 9) {
              Text(task["title"]?.string ?? "Title not supplied").font(.headline)
              Text(model.name(for: task["project_id"]?.string)).font(.caption).foregroundStyle(
                .secondary)
              StateBadge(text: task["status"]?.string ?? "unknown")
              if task["status"]?.string == "completed" {
                Text("Awaiting verification").font(.caption).foregroundStyle(.secondary)
              }
            }.padding(.vertical, 10).tag(task.id ?? "")
          }
        }.listStyle(.plain)
        if model.resource(query).nextCursor != nil {
          Button("Load more") { Task { await model.load(query, more: true) } }.disabled(
            model.resource(query).loading)
        }
        if model.resource(query).value != nil && filtered.isEmpty {
          Text("No loaded tasks match these filters.").font(.callout).foregroundStyle(.secondary)
        }
      }.padding(20).frame(minWidth: 250, idealWidth: 290, maxWidth: 340)
        .background(.background)
      Divider()
      if let id = model.selectedTaskID {
        TaskDetailView(model: model, id: id, listQuery: query)
      } else {
        ContentUnavailableView(
          "Choose a task", systemImage: "checklist",
          description: Text(
            "Instructions, criteria, discussion, runs, history and technical details stay together."
          )
        ).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: query) {
      model.activeQueries = [query]
      await model.load(query)
    }
  }
}

private enum TaskTab: String, CaseIterable {
  case overview = "Overview"
  case comments = "Comments"
  case worklogs = "Worklogs"
  case runs = "Runs & result"
  case history = "History"
  case technical = "Technical"
}

struct TaskDetailView: View {
  let model: AppModel
  let id: String
  let listQuery: ReadQuery
  @State private var tab = TaskTab.overview
  private var query: ReadQuery { ReadQuery(.task, id: id) }
  private var extraQuery: ReadQuery? {
    switch tab {
    case .comments, .worklogs: ReadQuery(.discussion, id: id)
    case .runs: ReadQuery(.runs, id: id)
    case .history: ReadQuery(.taskHistory, id: id)
    default: nil
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        ResourceContent(state: model.resource(query)) { task in
          PageHeading(
            title: task["title"]?.string ?? "Task title not supplied",
            subtitle:
              "\(model.name(for: task["project_id"]?.string)) / \(model.name(for: task["assignee_id"]?.string))"
          ) {
            ManualButton(
              title: "Edit details", symbol: "pencil", model: model,
              request: EditorRequest(.taskEdit, target: id, basis: task))
          }
          HStack {
            StateBadge(text: task["status"]?.string ?? "unknown")
            if task["status"]?.string == "completed" {
              Text(
                task["policy"]?["independent_verification"]?.boolean == true
                  ? "Awaiting independent verification" : "Awaiting verification"
              ).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(
              "Spec \(task["spec_generation"]?.display ?? "?") / Result \(task["result_generation"]?.display ?? "?") / Revision \(task["revision"]?.display ?? "?")"
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          Picker("Task information", selection: $tab) {
            ForEach(TaskTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
          switch tab {
          case .overview: overview(task)
          case .comments:
            TaskDiscussionView(model: model, taskID: id, task: task, worklogs: false)
          case .worklogs:
            TaskDiscussionView(model: model, taskID: id, task: task, worklogs: true)
          case .runs, .history:
            if let extraQuery {
              WorkspaceCard {
                Text(
                  tab == .history
                    ? "Latest three retained snapshots"
                    : "Execution and independent verification evidence"
                ).font(.headline)
                ResourceContent(state: model.resource(extraQuery)) { value in
                  if let entries = value.array {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                      VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top) {
                          Text(
                            tab == .history
                              ? (entry["action"]?.string ?? "Change")
                              : (entry["kind"]?.string ?? "Run")
                          ).font(.headline)
                          Spacer()
                          EntityTimestamp(
                            seconds: entry[tab == .history ? "created_at" : "started_at"]?.integer,
                            label: tab == .history ? "Recorded" : "Started")
                        }
                        if tab == .runs {
                          HStack {
                            StateBadge(text: entry["state"]?.string ?? "unknown")
                            EntityTimestamp(
                              seconds: entry["finished_at"]?.integer, label: "Finished")
                          }
                          FullTextSection(title: "Summary", text: entry["summary"]?.string)
                        } else {
                          Text(model.name(for: entry["actor_id"]?.string)).font(.callout)
                            .foregroundStyle(.secondary)
                          FullTextSection(title: "Reason", text: entry["reason"]?.string)
                        }
                        JSONInspector(
                          value: entry, title: "Complete " + tab.rawValue.lowercased() + " record")
                      }.padding(.vertical, 10)
                      Divider()
                    }
                    if entries.isEmpty { Text("No records.").foregroundStyle(.secondary) }
                  }
                }
              }
            }
          case .technical:
            WorkspaceCard {
              JSONInspector(value: task, title: "Complete task record - every safe CLI field")
            }
          }
          taskActions(task)
        }
      }.padding(28).background(NativeScrollMemory(model: model, key: "task:\(id):\(tab.rawValue)"))
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .safeAreaInset(edge: .top, spacing: 0) {
        if let task = model.resource(query).value { TaskStatusBanner(task: task) }
      }
      .task(id: id) { await model.load(query) }
      .task(id: extraQuery) {
        model.activeQueries = [listQuery, query] + (extraQuery.map { [$0] } ?? [])
        if let extraQuery { await model.load(extraQuery) }
      }
      .onAppear { tab = TaskTab(rawValue: model.taskTab) ?? .overview }
      .onChange(of: tab) { _, value in model.taskTab = value.rawValue }
      .onChange(of: model.taskTab) { _, value in
        if let next = TaskTab(rawValue: value) { tab = next }
      }
  }
  private func overview(_ task: JSONValue) -> some View {
    VStack(spacing: 20) {
      WorkspaceCard {
        Text("Instructions").font(.headline)
        AttachmentContent(model: model, record: task, field: "description")
      }
      WorkspaceCard {
        Text("Acceptance criteria").font(.headline)
        AttachmentContent(
          model: model, record: task, field: "acceptance_criteria", showFiles: false)
      }
      WorkspaceCard {
        Text("Assignment and execution context").font(.headline)
        LabeledContent("Assignee", value: model.name(for: task["assignee_id"]?.string))
        LabeledContent(
          "Provider / model",
          value:
            "\(task["provider"]?.string ?? "Not selected") / \(task["model"]?.string ?? "Not specified")"
        )
        LabeledContent(
          "Priority / importance",
          value: "\(task["priority"]?.display ?? "?") / \(task["importance"]?.display ?? "?")")
        LabeledContent("Workspace reference", value: task["workspace_ref"]?.string ?? "Not bound")
        ForEach(
          [
            "waiting", "readiness", "clarity", "verification", "active_run", "policy",
            "retry_policy", "result",
          ], id: \.self
        ) { key in
          if let value = task[key], value != .null {
            JSONInspector(
              value: value, title: key.replacingOccurrences(of: "_", with: " ").capitalized)
          }
        }
        JSONInspector(
          value: task, title: "Parent, archive, generations, clocks and all other task fields")
      }
      WorkspaceCard {
        HStack {
          Text("Keep the discussion moving").font(.headline)
          Spacer()
          ManualButton(
            title: "Add comment", symbol: "text.bubble", model: model,
            request: EditorRequest(.comment, target: id, basis: task))
        }
        Text(
          "Comments are shared discussion, not approval. Mentions never assign work or confer authority."
        ).font(.callout).foregroundStyle(.secondary)
      }
    }
  }
  private func taskActions(_ task: JSONValue) -> some View {
    WorkspaceCard {
      Text("Explicit task decisions").font(.headline)
      Text(
        "Ordinary edits can invalidate approval. Completion, independent acceptance and an ordinary status edit are different operations. All authority is rechecked by the CLI/server."
      )
      .font(.callout).foregroundStyle(.secondary)
      ViewThatFits(in: .horizontal) {
        HStack { actions(task) }
        VStack(alignment: .leading) { actions(task) }
      }
    }
  }
  @ViewBuilder private func actions(_ task: JSONValue) -> some View {
    Menu("Assignment & provider") {
      action("Assign...", .taskAssign, task)
      action("Provider / model...", .taskProvider, task)
      action("Authorized workspace...", .taskWorkspace, task)
    }.disabled(!model.manualAvailable)
    Menu("State & approval") {
      action(
        "Ordinary status...", .taskStatus, task,
        enabled: !EditorDraft.ordinaryStatuses(from: task["status"]?.string ?? "").isEmpty)
      action(
        "Approve exact specification...", .taskApprove, task,
        enabled: independentAllowed(task, verification: false))
      action(
        "Verify exact completed result...", .taskVerify, task,
        enabled: task["status"]?.string == "completed"
          && independentAllowed(task, verification: true))
      Divider()
      action("Request stop...", .taskStop, task)
      action("Withdraw current decisions...", .taskWithdraw, task)
      action(
        "Archive stopped terminal task...", .taskArchive, task,
        enabled: ["done", "wont-do", "cancelled"].contains(task["status"]?.string ?? ""))
    }.disabled(!model.manualAvailable)
  }
  private func action(_ label: String, _ kind: EditorKind, _ task: JSONValue, enabled: Bool = true)
    -> some View
  {
    Button(label) { model.editor = EditorRequest(kind, target: id, basis: task) }.disabled(!enabled)
  }
  private func independentAllowed(_ task: JSONValue, verification: Bool) -> Bool {
    let key = verification ? "independent_verification" : "independent_readiness"
    return task["policy"]?[key]?.boolean != true || task["assignee_id"]?.string != model.actor?.id
  }
}
