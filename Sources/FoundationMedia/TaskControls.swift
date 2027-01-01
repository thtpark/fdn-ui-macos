import FoundationCore
import SwiftUI

public struct TaskFilterToolbar: View {
  let model: AppModel
  @Binding var filters: TaskFilters

  public init(model: AppModel, filters: Binding<TaskFilters>) {
    self.model = model
    _filters = filters
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        TextField("Search loaded tasks", text: $filters.search)
          .textFieldStyle(.roundedBorder).frame(minWidth: 150, maxWidth: 260)
          .accessibilityIdentifier("task-search")
        TaskFilterFields(model: model, filters: $filters)
      }
      VStack(alignment: .leading, spacing: 8) {
        TextField("Search loaded tasks", text: $filters.search)
          .textFieldStyle(.roundedBorder).accessibilityIdentifier("task-search")
        ScrollView(.horizontal) {
          HStack(spacing: 10) { TaskFilterFields(model: model, filters: $filters) }
        }.scrollIndicators(.hidden)
      }
    }.controlSize(.small).accessibilityElement(children: .contain)
      .accessibilityIdentifier("task-filter-toolbar")
  }
}

private struct TaskFilterFields: View {
  let model: AppModel
  @Binding var filters: TaskFilters

  var body: some View {
    Picker(
      "Project",
      selection: Binding(
        get: { filters.project }, set: { filters.selectProject($0) }
      )
    ) {
      Text("All projects").tag("")
      ForEach(model.projects, id: \.id) { project in
        Text(project["name"]?.string ?? project.id ?? "Project").tag(project.id ?? "")
      }
    }.labelsHidden().fixedSize().accessibilityLabel("Project")
      .accessibilityIdentifier("task-project-filter")
    Picker(
      "Assignee",
      selection: Binding(
        get: { filters.mine ? "@me" : filters.assignee },
        set: {
          filters.mine = $0 == "@me"
          filters.assignee = filters.mine ? "" : $0
        })
    ) {
      Text("All assignees").tag("")
      Text("Me").tag("@me")
      ForEach(model.agents, id: \.id) { agent in
        Text(agent["name"]?.string ?? agent.id ?? "Agent").tag(agent.id ?? "")
      }
    }.labelsHidden().fixedSize().accessibilityLabel("Assignee")
      .accessibilityIdentifier("task-assignee-filter")
    Picker("Status", selection: $filters.status) {
      Text("All statuses").tag("")
      ForEach(TaskPresentation.statuses, id: \.self) { status in
        Text(TaskPresentation.statusLabel(status)).tag(status)
      }
    }.labelsHidden().fixedSize().accessibilityLabel("Status")
      .accessibilityIdentifier("task-status-filter")
    if model.supportsTaskCoordination {
      TaskCoordinationFilters(model: model, filters: $filters)
    }
    SavedTaskFilterMenu(model: model, filters: $filters)
  }
}

public struct TaskCoordinationFilters: View {
  let model: AppModel
  @Binding var filters: TaskFilters

  public init(model: AppModel, filters: Binding<TaskFilters>) {
    self.model = model
    self._filters = filters
  }

  public var body: some View {
    Picker(
      "Outcome owner",
      selection: Binding(
        get: { filters.owner ?? "" }, set: { filters.owner = $0.isEmpty ? nil : $0 }
      )
    ) {
      Text("All owners").tag("")
      if let owner = filters.owner, !model.agents.contains(where: { $0.id == owner }) {
        Text(model.name(for: owner)).tag(owner)
      }
      ForEach(model.agents, id: \.id) { agent in
        Text(model.name(for: agent.id)).tag(agent.id ?? "")
      }
    }.labelsHidden().fixedSize().accessibilityLabel("Outcome owner")
      .accessibilityIdentifier("task-owner-filter")
    HStack(spacing: 4) {
      if filters.dependsOn != nil { Text("Depends on").foregroundStyle(.secondary) }
      TaskSelection(
        model: model, kind: .filter, project: filters.project,
        selection: Binding(
          get: { filters.dependsOn.map { [$0] } ?? [] }, set: { filters.dependsOn = $0.first }
        )
      ).frame(maxWidth: 200)
    }
    .accessibilityIdentifier("task-dependency-filter")
  }
}

private struct SavedTaskFilterMenu: View {
  let model: AppModel
  @Binding var filters: TaskFilters
  @AppStorage private var savedData: Data
  @State private var saving = false
  @State private var name = ""

  init(model: AppModel, filters: Binding<TaskFilters>) {
    self.model = model
    _filters = filters
    _savedData = AppStorage(
      wrappedValue: Data(), "foundation.tasks.filters.\(model.actor?.id ?? "offline")",
      store: model.preview ? UserDefaults(suiteName: "FoundationTaskPreview") : .standard)
  }

  var body: some View {
    let saved = (try? JSONDecoder().decode([SavedTaskFilter].self, from: savedData)) ?? []
    Menu {
      Button("My tasks", systemImage: "person.crop.circle") { filters = TaskFilters() }
      Button("All tasks", systemImage: "checklist") {
        filters = TaskFilters()
        filters.mine = false
      }
      Button("Awaiting verification", systemImage: "checkmark.shield") {
        filters = TaskFilters()
        filters.mine = false
        filters.status = "completed"
      }
      if !saved.isEmpty {
        Divider()
        ForEach(saved) { item in
          Button {
            filters = item.filters
          } label: {
            Label(item.name, systemImage: filters == item.filters ? "checkmark" : "bookmark")
          }.disabled(item.filters.hasCoordinationFilter && !model.supportsTaskCoordination)
        }
        Menu("Delete saved filter", systemImage: "trash") {
          ForEach(saved) { item in
            Button(item.name, role: .destructive) { persist(saved.filter { $0.id != item.id }) }
          }
        }
      }
      Divider()
      Toggle("Include archived", isOn: $filters.archived)
      Button("Save current filter...", systemImage: "bookmark.badge.plus") {
        name = ""
        saving = true
      }
    } label: {
      Label(
        saved.first { $0.filters == filters }?.name ?? "Filters",
        systemImage: "line.3.horizontal.decrease")
    }.fixedSize().accessibilityIdentifier("task-saved-filters")
      .alert("Save filter", isPresented: $saving) {
        TextField("Filter name", text: $name)
        Button("Cancel", role: .cancel) {}
        Button("Save") {
          let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
          var updated = saved
          if let index = updated.firstIndex(where: { $0.name == trimmed }) {
            updated[index].filters = filters
          } else {
            updated.append(SavedTaskFilter(name: trimmed, filters: filters))
          }
          persist(updated)
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
  }

  private func persist(_ filters: [SavedTaskFilter]) {
    do { savedData = try JSONEncoder().encode(filters) } catch {
      model.notice = "The filter could not be saved: \(error.localizedDescription)"
    }
  }
}

public struct TaskIssueRow: View {
  let title: String
  let key: String
  let status: String
  let project: String
  let assignee: String
  let priority: String
  let updatedAt: Int64?
  let pending: Int

  public init(task: JSONValue, project: String, assignee: String) {
    title = task["title"]?.string ?? "Untitled task"
    key = task.id ?? "Unknown key"
    status = task["status"]?.string ?? ""
    priority = task["priority"]?.display ?? "?"
    pending = TaskCoordination.pending(task).count
    updatedAt = task["updated_at"]?.integer
    self.project = project
    self.assignee = assignee
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        Text(pending == 0 ? "Task" : "Blocked by \(pending)").font(.caption)
          .foregroundStyle(pending == 0 ? Color.secondary : Color.orange)
          .lineLimit(1).truncationMode(.middle).frame(width: 100, alignment: .leading)
        EntityText(title).font(.subheadline.weight(.semibold)).lineLimit(1)
          .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
        TaskStateLabel(status: status).frame(width: 150, alignment: .leading)
        Text(project).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .frame(width: 100, alignment: .leading)
        Label(assignee, systemImage: "person.crop.circle").font(.caption).foregroundStyle(
          .secondary
        )
        .lineLimit(1).frame(width: 100, alignment: .leading)
        Label("P\(priority)", systemImage: "flag").font(.caption).frame(width: 40)
        if let updatedAt, updatedAt > 0 {
          let date = Date(timeIntervalSince1970: Double(updatedAt))
          Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).frame(width: 90, alignment: .trailing)
            .help("Updated \(date.formatted())").accessibilityLabel("Updated \(date.formatted())")
        } else {
          Text("No update time").font(.caption).foregroundStyle(.secondary)
            .frame(width: 90, alignment: .trailing)
        }
      }.frame(minWidth: 900, minHeight: 44)
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text(pending == 0 ? "Task" : "Blocked by \(pending)").font(.caption)
            .foregroundStyle(pending == 0 ? Color.secondary : Color.orange)
            .lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          Label("P\(priority)", systemImage: "flag").font(.caption).help("Priority \(priority)")
        }
        EntityText(title).font(.subheadline.weight(.semibold)).lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 10) {
          Text(project).lineLimit(1)
          Spacer(minLength: 0)
          Label(assignee, systemImage: "person.crop.circle").lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          TaskStateLabel(status: status)
          Spacer(minLength: 0)
          if let updatedAt, updatedAt > 0 {
            let date = Date(timeIntervalSince1970: Double(updatedAt))
            Text(date, style: .relative).font(.caption2).foregroundStyle(.secondary)
              .lineLimit(1).help("Updated \(date.formatted())")
              .accessibilityLabel("Updated \(date.formatted())")
          } else {
            Text("No update time").font(.caption2).foregroundStyle(.secondary)
          }
        }
      }
    }.padding(.vertical, 6).help(key).accessibilityElement(children: .combine)
  }
}

public struct TaskStateLabel: View {
  let status: String
  public init(status: String) { self.status = status }

  public var body: some View {
    Label(TaskPresentation.statusLabel(status), systemImage: symbol)
      .font(.caption.weight(.medium)).foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var symbol: String {
    switch status {
    case "completed": "checkmark.shield"
    case "done": "checkmark.circle.fill"
    case "in-progress": "play.circle"
    case "paused": "pause.circle"
    case "cancelled", "wont-do": "xmark.circle"
    default: "circle.dashed"
    }
  }

  private var color: Color {
    switch status {
    case "completed", "paused": .orange
    case "done": .green
    case "in-progress": .blue
    case "cancelled", "wont-do": .secondary
    default: .secondary
    }
  }
}

public struct TaskStatusSummaryStrip: View {
  let summary: TaskSummaryRecord
  let selectedColumn: TaskBoardColumn?
  let compactGrid: Bool
  let onSelect: (TaskBoardColumn) -> Void

  public init(
    summary: TaskSummaryRecord,
    selectedColumn: TaskBoardColumn? = nil,
    compactGrid: Bool = false,
    onSelect: @escaping (TaskBoardColumn) -> Void
  ) {
    self.summary = summary
    self.selectedColumn = selectedColumn
    self.compactGrid = compactGrid
    self.onSelect = onSelect
  }

  private var columns: [TaskBoardColumn] {
    TaskBoardColumn.allCases.filter { column in
      column != .other
        && (column.alwaysVisible || selectedColumn == column || summary.count(for: column) > 0)
    }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if compactGrid {
        LazyVGrid(
          columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
          spacing: 8
        ) {
          ForEach(columns) { column in
            summaryCard(column)
          }
        }
      } else {
        HStack(spacing: 8) {
          ScrollView(.horizontal) {
            HStack(spacing: 8) {
              ForEach(columns) { column in
                summaryPill(column)
              }
            }
          }.scrollIndicators(.hidden)
          Text(summary.isAuthoritative ? "\(summary.total) total" : "\(summary.total) loaded")
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
    }
    .accessibilityIdentifier("task-status-summary")
  }

  private func summaryPill(_ column: TaskBoardColumn) -> some View {
    let active = selectedColumn == column
    let count = summary.count(for: column)
    return Button {
      onSelect(column)
    } label: {
      HStack(spacing: 6) {
        Text(column.rawValue)
          .font(.caption.weight(active ? .semibold : .medium))
          .lineLimit(1)
        Text(count, format: .number)
          .font(.caption.monospacedDigit().weight(.semibold))
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(
            active ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14),
            in: Capsule())
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
      .foregroundStyle(active ? Color.accentColor : .primary)
      .background(
        active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06),
        in: RoundedRectangle(cornerRadius: 8))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("task-summary-\(column.id)")
  }

  private func summaryCard(_ column: TaskBoardColumn) -> some View {
    let active = selectedColumn == column
    let count = summary.count(for: column)
    return Button {
      onSelect(column)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Image(systemName: column.symbol)
            .font(.caption)
            .foregroundStyle(active ? Color.accentColor : .secondary)
          Spacer(minLength: 4)
          Text(count, format: .number)
            .font(.title3.weight(.semibold).monospacedDigit())
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        Text(column.rawValue)
          .font(.caption.weight(.medium))
          .foregroundStyle(active ? Color.accentColor : .secondary)
          .lineLimit(1)
      }
      .padding(10)
      .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
      .background(
        active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07),
        in: RoundedRectangle(cornerRadius: 10)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(active ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("task-summary-\(column.id)")
  }
}

public struct TaskBoardView<Content: View>: View {
  let tasks: [JSONValue]
  let summary: TaskSummaryRecord?
  let content: (JSONValue) -> Content

  public init(
    tasks: [JSONValue], summary: TaskSummaryRecord? = nil,
    @ViewBuilder content: @escaping (JSONValue) -> Content
  ) {
    self.tasks = tasks
    self.summary = summary
    self.content = content
  }

  public var body: some View {
    let grouped = Dictionary(grouping: tasks) {
      TaskBoardColumn(status: $0["status"]?.string ?? "")
    }
    let columns = TaskBoardColumn.allCases.filter { column in
      if column.alwaysVisible { return true }
      return grouped[column] != nil || (summary?.count(for: column) ?? 0) > 0
    }
    GeometryReader { geo in
      let count = max(columns.count, 1)
      let spacing: CGFloat = 12
      let padding: CGFloat = 24
      let computed = (geo.size.width - padding - spacing * CGFloat(count - 1)) / CGFloat(count)
      let laneWidth = max(210, min(320, computed))
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: spacing) {
          ForEach(columns) { column in
            TaskBoardLane(
              column: column, tasks: grouped[column] ?? [],
              totalCount: summary?.count(for: column), laneWidth: laneWidth, content: content)
          }
        }.padding(12)
      }
    }.accessibilityIdentifier("task-board")
  }
}

private struct TaskBoardLane<Content: View>: View {
  let column: TaskBoardColumn
  let tasks: [JSONValue]
  let totalCount: Int?
  let laneWidth: CGFloat
  let content: (JSONValue) -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text(column.rawValue).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        if let totalCount, totalCount > tasks.count {
          Text("\(tasks.count) / \(totalCount)")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        } else {
          Text(totalCount ?? tasks.count, format: .number)
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }.frame(minHeight: 34)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(tasks, id: \.id) { task in
            content(task).padding(10).frame(maxWidth: .infinity, alignment: .leading)
              .background(.background, in: RoundedRectangle(cornerRadius: 6))
          }
          if tasks.isEmpty {
            Text("No tasks").font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
          }
        }
      }
    }.padding(10).frame(width: laneWidth).frame(maxHeight: .infinity, alignment: .top)
      .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityIdentifier("task-column-\(column.id)")
  }
}
