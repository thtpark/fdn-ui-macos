import FoundationCore
import SwiftUI

public struct TaskDetailContent<ScrollBackground: View>: View {
  let model: AppModel
  let id: String
  let actionsEnabled: Bool
  let showHistory: Bool
  let showTechnical: Bool
  let scrollBackground: ScrollBackground
  @Binding var activityFilter: TaskActivityFilter
  @State private var historyExpanded = false
  @State private var technicalExpanded = false
  @Environment(\.dynamicTypeSize) private var typeSize

  public init(
    model: AppModel, id: String, activityFilter: Binding<TaskActivityFilter>, actionsEnabled: Bool,
    showHistory: Bool = false, showTechnical: Bool = false,
    @ViewBuilder scrollBackground: () -> ScrollBackground = { EmptyView() }
  ) {
    self.model = model
    self.id = id
    self.actionsEnabled = actionsEnabled
    self.showHistory = showHistory
    self.showTechnical = showTechnical
    self.scrollBackground = scrollBackground()
    _activityFilter = activityFilter
    _historyExpanded = State(initialValue: showHistory)
    _technicalExpanded = State(initialValue: showTechnical)
  }

  public var body: some View {
    let state = model.resource(ReadQuery(.task, id: id))
    GeometryReader { geometry in
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            TaskReadStatus(state: state)
            if let task = state.value {
              TaskDetailHeading(model: model, task: task, id: id, actionsEnabled: actionsEnabled)
              if geometry.size.width >= 700 && !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 24) {
                  TaskMainColumn(
                    model: model, task: task, id: id, activityFilter: $activityFilter,
                    actionsEnabled: actionsEnabled)
                  Divider()
                  TaskMetadataInspector(
                    model: model, task: task, id: id, actionsEnabled: actionsEnabled
                  )
                  .frame(width: 230)
                }
              } else {
                DisclosureGroup("Details & actions") {
                  TaskMetadataInspector(
                    model: model, task: task, id: id, actionsEnabled: actionsEnabled
                  )
                  .padding(.top, 12)
                }.accessibilityIdentifier("task-inspector")
                TaskMainColumn(
                  model: model, task: task, id: id, activityFilter: $activityFilter,
                  actionsEnabled: actionsEnabled)
              }
              Divider()
              DisclosureGroup("Revision history", isExpanded: $historyExpanded) {
                if historyExpanded {
                  TaskHistoryRecords(model: model, taskID: id).padding(.top, 12)
                }
              }.accessibilityIdentifier("task-history-disclosure")
              DisclosureGroup("Technical details", isExpanded: $technicalExpanded) {
                if technicalExpanded {
                  VStack(alignment: .leading, spacing: 12) {
                    LabeledContent(
                      "Specification generation", value: task["spec_generation"]?.display ?? "?")
                    LabeledContent(
                      "Result generation", value: task["result_generation"]?.display ?? "?")
                    LabeledContent("Revision", value: task["revision"]?.display ?? "?")
                    TaskRecordDisclosure(value: task, title: "Raw JSON")
                  }.font(.callout).padding(.top, 12)
                }
              }.accessibilityIdentifier("task-technical-disclosure")
            }
          }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .background(scrollBackground)
        }.onChange(of: activityFilter) { _, _ in proxy.scrollTo("task-activity", anchor: .top) }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .safeAreaInset(edge: .top, spacing: 0) {
        if let task = state.value { TaskStatusBanner(task: task) }
      }
      .onChange(of: showHistory) { _, value in if value { historyExpanded = true } }
      .onChange(of: showTechnical) { _, value in if value { technicalExpanded = true } }
  }
}

private struct TaskDetailHeading: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let actionsEnabled: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 8) {
        EntityText(task["title"]?.string ?? "Untitled task").font(.title2.bold())
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
      }.frame(maxWidth: .infinity, alignment: .leading)
      TaskEditorButton(
        model: model, title: "Edit details", symbol: "pencil",
        request: .init(.taskEdit, target: id, basis: task), enabled: actionsEnabled)
    }
  }
}

private struct TaskMainColumn: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  @Binding var activityFilter: TaskActivityFilter
  let actionsEnabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Description").font(.headline)
        AttachmentContent(model: model, record: task, field: "description")
      }
      VStack(alignment: .leading, spacing: 12) {
        Text("Acceptance criteria").font(.headline)
        AttachmentContent(
          model: model, record: task, field: "acceptance_criteria", showFiles: false)
      }
      if let result = task["result"], result != .null {
        TaskResultSection(result: result)
      }
      Divider()
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: $activityFilter,
        actionsEnabled: actionsEnabled
      )
      .id("task-activity")
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct TaskResultSection: View {
  let result: JSONValue
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Result").font(.headline)
      MarkdownContent(result["summary"]?.string ?? "No summary recorded.")
      if let evidence = result["evidence"]?.array, !evidence.isEmpty {
        DisclosureGroup("Result evidence") {
          MarkdownContent(evidence.compactMap(\.string).joined(separator: "\n\n"))
        }.font(.callout)
      }
    }
  }
}

private struct TaskMetadataInspector: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let actionsEnabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Details").font(.headline)
      TaskStateLabel(status: task["status"]?.string ?? "")
      TaskMetadataField(
        title: "Assignee", value: model.name(for: task["assignee_id"]?.string),
        referenceID: task["assignee_id"]?.string)
      TaskMetadataField(
        title: "Project", value: model.name(for: task["project_id"]?.string),
        referenceID: task["project_id"]?.string)
      HStack(alignment: .top, spacing: 24) {
        TaskMetadataField(title: "Priority", value: "P\(task["priority"]?.display ?? "?")")
        TaskMetadataField(title: "Importance", value: task["importance"]?.display ?? "?")
      }
      TaskMetadataField(title: "Provider", value: task["provider"]?.string ?? "Not selected")
      TaskMetadataField(title: "Model", value: task["model"]?.string ?? "Provider default")
      let workspaceRef = (task["workspace_ref"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      TaskMetadataField(
        title: "Workspace",
        value: workspaceRef.isEmpty ? "Managed by assignee" : workspaceRef)
      if let waiting = task["waiting"], waiting != .null {
        TaskMetadataField(title: "Waiting", value: waiting["kind"]?.string ?? "Blocked")
      }
      if let parent = task["parent_id"]?.string, !parent.isEmpty {
        TaskMetadataField(title: "Parent", value: parent, referenceID: parent)
      }
      if let related = task["related_task_id"]?.string, !related.isEmpty {
        TaskMetadataField(
          title: "Related task", value: model.name(for: related), referenceID: related)
      }
      if let incident = task["incident_id"]?.string, !incident.isEmpty {
        TaskMetadataField(title: "Health incident", value: incident)
      }
      if task["repetitive"]?.boolean == true {
        Label("Repetitive parent", systemImage: "repeat").font(.caption).foregroundStyle(.secondary)
      }
      TaskTimestamp(seconds: task["updated_at"]?.integer, label: "Updated")
      TaskTimestamp(seconds: task["created_at"]?.integer, label: "Created")
      Divider()
      TaskInspectorActions(model: model, task: task, id: id, enabled: actionsEnabled)
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("task-metadata")
  }
}

private struct TaskMetadataField: View {
  let title: String
  let value: String
  var referenceID: String? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Group {
        if let referenceID {
          EntityLink(referenceID, title: value)
        } else {
          EntityText(value)
        }
      }.font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }.accessibilityElement(children: referenceID == nil ? .combine : .contain)
  }
}

private struct TaskInspectorActions: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let enabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if task["status"]?.string == "completed" {
        Button("Verify result", systemImage: "checkmark.shield") {
          model.editor = .init(.taskVerify, target: id, basis: task)
        }.disabled(!independentAllowed(verification: true))
      }
      Menu("Assignment & provider", systemImage: "person.crop.circle") {
        action("Assign...", .taskAssign)
        action("Provider / model...", .taskProvider)
        #if os(macOS)
          if task["assignee_id"]?.string == model.actor?.id {
            action("Override local workspace...", .taskWorkspace)
          }
        #endif
      }
      Menu("State & approval", systemImage: "checkmark.circle") {
        action(
          "Change status...", .taskStatus,
          allowed: !EditorDraft.ordinaryStatuses(from: task["status"]?.string ?? "").isEmpty)
        action(
          "Approve specification...", .taskApprove, allowed: independentAllowed(verification: false)
        )
        Divider()
        action("Request stop...", .taskStop)
        action("Withdraw decisions...", .taskWithdraw)
        action(
          "Archive task...", .taskArchive,
          allowed: ["done", "wont-do", "cancelled"].contains(task["status"]?.string ?? "")
            && (task["active_run"] == nil || task["active_run"] == .null))
      }
    }.disabled(!enabled).accessibilityIdentifier("task-actions")
  }

  private func action(_ title: String, _ kind: EditorKind, allowed: Bool = true) -> some View {
    Button(title) { model.editor = .init(kind, target: id, basis: task) }.disabled(!allowed)
  }

  private func independentAllowed(verification: Bool) -> Bool {
    let key = verification ? "independent_verification" : "independent_readiness"
    return task["policy"]?[key]?.boolean != true || task["assignee_id"]?.string != model.actor?.id
  }
}

private struct TaskHistoryRecords: View {
  let model: AppModel
  let taskID: String
  private var query: ReadQuery { ReadQuery(.taskHistory, id: taskID) }

  var body: some View {
    let state = model.resource(query)
    let snapshots = (state.value?.array ?? []).compactMap { record -> TaskHistorySnapshot? in
      guard let sequence = record["sequence"]?.integer else { return nil }
      return TaskHistorySnapshot(id: sequence, record: record)
    }
    VStack(alignment: .leading, spacing: 14) {
      TaskReadStatus(state: state)
      ForEach(snapshots) { snapshot in
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(snapshot.record["action"]?.string ?? "Change").font(.subheadline.bold())
            Spacer()
            TaskTimestamp(seconds: snapshot.record["created_at"]?.integer)
          }
          Text(model.name(for: snapshot.record["actor_id"]?.string)).font(.caption).foregroundStyle(
            .secondary)
          if let reason = snapshot.record["reason"]?.string { MarkdownContent(reason) }
          TaskRecordDisclosure(value: snapshot.record, title: "Snapshot JSON")
        }
        Divider()
      }
      if state.value != nil && snapshots.isEmpty {
        Text("No revisions.").foregroundStyle(.secondary)
      }
    }.task(id: taskID) { await model.load(query) }
      .onAppear { model.retainObservation(query) }
      .onDisappear { model.releaseObservation(query) }
  }
}

private struct TaskHistorySnapshot: Identifiable {
  let id: Int64
  let record: JSONValue
}
