import FoundationCore
import SwiftUI

struct TaskCoordinationSection: View {
  let model: AppModel
  let task: JSONValue
  let actionsEnabled: Bool
  @State private var editing: CoordinationBasis?
  @State private var expanded = false

  var body: some View {
    let project = task["project_id"]?.string ?? ""
    let policy = TaskCoordination(task)
    let pending = Set(TaskCoordination.pending(task))
    let checksPrerequisites =
      ["draft", "backlogged", "todo", "paused"].contains(task["status"]?.string)
      && (task["active_run"] ?? .null) == .null
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Coordination").font(.headline)
        Spacer()
        if model.managesProject(project), TaskCoordination.canEdit(task) {
          Button("Edit coordination") {
            let epoch = model.projects.first { $0.id == project }?["epoch"]?.integer
            editing = CoordinationBasis(
              task: task, projectEpoch: model.actor?.founder == true ? epoch : nil)
          }
          .disabled(!actionsEnabled || !model.manualAvailable || model.writing)
          .accessibilityIdentifier("task-coordinate")
        }
      }
      if !policy.owner.isEmpty {
        HStack {
          Text("Outcome owner").foregroundStyle(.secondary)
          EntityLink(policy.owner, title: model.name(for: policy.owner))
        }
      }
      if !policy.escalateTo.isEmpty {
        HStack {
          Text("Escalate after \(policy.minutes) min to").foregroundStyle(.secondary)
          EntityLink(policy.escalateTo, title: model.name(for: policy.escalateTo))
        }
        if let sent = task["escalated_at"]?.integer, sent > 0 {
          Text("Escalated \(Date(timeIntervalSince1970: Double(sent)), style: .relative) ago")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if policy.dependencies.isEmpty {
        Text("No prerequisites").foregroundStyle(.secondary)
      } else {
        Text(
          pending.isEmpty
            ? (checksPrerequisites ? "Prerequisites met" : "Prerequisites")
            : "Blocked by \(pending.count) of \(policy.dependencies.count) prerequisites"
        )
        .font(.subheadline.bold())
        ForEach(policy.dependencies, id: \.self) { id in
          HStack {
            if checksPrerequisites || pending.contains(id) {
              Image(systemName: pending.contains(id) ? "hourglass" : "checkmark.circle")
                .foregroundStyle(pending.contains(id) ? Color.orange : Color.green)
                .accessibilityLabel(pending.contains(id) ? "Waiting" : "Met")
            }
            EntityLink(id)
          }
        }
      }
      if let id = task.id {
        DisclosureGroup("Dependent tasks", isExpanded: $expanded) {
          if expanded {
            DependentTasks(model: model, query: ReadQuery(.tasks, project: project, dependsOn: id))
          }
        }
      }
    }
    .sheet(item: $editing) { basis in
      CoordinationEditor(model: model, task: basis.task, projectEpoch: basis.projectEpoch)
    }
  }

  private struct CoordinationBasis: Identifiable {
    let id = UUID()
    let task: JSONValue
    let projectEpoch: Int64?
  }
}

private struct DependentTasks: View {
  let model: AppModel
  let query: ReadQuery

  var body: some View {
    let resource = model.resource(query)
    VStack(alignment: .leading, spacing: 8) {
      ForEach(resource.items, id: \.id) { item in
        HStack {
          EntityLink(item.id, title: item["title"]?.string)
          if TaskCoordination.pending(item).contains(query.dependsOn ?? "") {
            Text("Waiting on this task").font(.caption).foregroundStyle(.orange)
          } else {
            Text(item["status"]?.string ?? "").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      if resource.items.isEmpty, !resource.loading, resource.failure == nil {
        Text("No dependent tasks found").foregroundStyle(.secondary)
      }
      TaskLookupPaging(model: model, query: query)
    }.task(id: query) { await model.load(query, fresh: true) }
  }
}

private struct CoordinationEditor: View {
  let model: AppModel
  let task: JSONValue
  let projectEpoch: Int64?
  @Environment(\.dismiss) private var dismiss
  @State private var policy: TaskCoordination
  @State private var reason = ""
  @State private var problem: String?
  @State private var saving = false

  init(model: AppModel, task: JSONValue, projectEpoch: Int64?) {
    self.projectEpoch = projectEpoch
    self.model = model
    self.task = task
    _policy = State(initialValue: TaskCoordination(task))
  }

  var body: some View {
    let original = TaskCoordination(task)
    let canChange = TaskCoordination.canChangeDependencies(task)
    VStack(alignment: .leading, spacing: 16) {
      Text("Edit coordination").font(.title2.bold())
      Text(task["title"]?.string ?? "Task").lineLimit(2)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TaskCoordinationFields(
            model: model, project: task["project_id"]?.string ?? "",
            taskID: task.id, canChange: canChange, policy: $policy)
          if !original.isEmpty, canChange || original.dependencies.isEmpty {
            Button("Remove coordination", role: .destructive) { policy = TaskCoordination() }
              .disabled(policy.isEmpty)
          }
          if Set(policy.dependencies) != Set(original.dependencies) {
            Label(
              "Changing prerequisites resets clarity and readiness decisions.",
              systemImage: "exclamationmark.triangle"
            )
            .font(.callout).foregroundStyle(.orange)
          }
          TextField("Reason for change", text: $reason, axis: .vertical)
            .lineLimit(2...5).textFieldStyle(.roundedBorder)
          if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save changes") {
          saving = true
          Task {
            defer { saving = false }
            do {
              let mutation = try policy.mutation(
                task: task, reason: reason, projectEpoch: projectEpoch)
              _ = try await model.perform(mutation)
              dismiss()
            } catch { problem = error.localizedDescription }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(
          model.writing || !model.manualAvailable
            || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (try? policy.fields()) == (try? original.fields()))
      }
    }
    .padding(20).disabled(saving).interactiveDismissDisabled(saving)
    #if os(macOS)
      .frame(minWidth: 500, idealWidth: 550, minHeight: 460, idealHeight: 560)
    #endif
  }
}

private struct TaskCoordinationFields: View {
  let model: AppModel
  let project: String
  var taskID: String?
  var canChange = true
  @Binding var policy: TaskCoordination

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if model.managesProject(project) {
        agentPicker("Outcome owner", selection: $policy.owner, escalation: false)
        Text(
          policy.owner.isEmpty
            ? "If you add prerequisites or an escalation, you own the outcome by default."
            : "The owner follows the outcome. The assignee carries out the work."
        )
        .font(.caption).foregroundStyle(.secondary)
        agentPicker("Escalate to", selection: $policy.escalateTo, escalation: true)
        if !policy.escalateTo.isEmpty {
          LabeledContent("Delay in minutes") {
            TextField("1–525,600", text: $policy.minutes).frame(maxWidth: 120)
              .textFieldStyle(.roundedBorder)
          }
          Text("Foundation notifies this person if the task keeps waiting for that long.")
            .font(.caption).foregroundStyle(.secondary)
        }
      } else if taskID == nil, let actor = model.actor {
        Toggle(
          "Own this outcome",
          isOn: Binding(
            get: { policy.owner == actor.id || !policy.dependencies.isEmpty },
            set: { policy.owner = $0 ? actor.id : "" })
        )
        .disabled(!policy.dependencies.isEmpty)
        if !policy.dependencies.isEmpty {
          Text("Adding prerequisites makes you the initial outcome owner.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Text("Prerequisites").font(.subheadline.bold())
      TaskSelection(
        model: model, kind: .prerequisite(taskID), project: project, selection: $policy.dependencies
      )
      .disabled(!canChange)
      if !canChange {
        Text("Prerequisites are locked after execution or while a hold is active.")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text("Foundation waits for every prerequisite to reach Done before work can start.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }.padding(.top, 6)
  }

  private func agentPicker(_ title: String, selection: Binding<String>, escalation: Bool)
    -> some View
  {
    let delegates = model.projects.first { $0.id == project }?["delegates"]?.array ?? []
    let agents = model.agents.filter {
      $0["active"]?.boolean == true && $0["banned"]?.boolean != true
        && (!escalation || $0["founder"]?.boolean == true
          || delegates.contains(.string($0.id ?? "")))
    }
    return Picker(title, selection: selection) {
      if escalation || selection.wrappedValue.isEmpty || taskID == nil {
        Text(escalation ? "Off" : "Automatic").tag("")
      }
      if !selection.wrappedValue.isEmpty
        && !agents.contains(where: { $0.id == selection.wrappedValue })
      {
        Text(model.name(for: selection.wrappedValue) + " (unavailable)").tag(selection.wrappedValue)
      }
      ForEach(agents, id: \.id) { agent in
        Text(model.name(for: agent.id)).tag(agent.id ?? "")
      }
    }
  }
}

public struct TaskPlanningFields: View {
  let model: AppModel
  @Binding var draft: EditorDraft
  let request: EditorRequest

  public init(model: AppModel, draft: Binding<EditorDraft>, request: EditorRequest) {
    self.model = model
    self._draft = draft
    self.request = request
  }

  public var body: some View {
    if request.kind == .taskCreate, draft.project != "project_adhoc" {
      if !draft.repetitive && model.supportsTaskCoordination {
        DisclosureGroup("Coordination and prerequisites") {
          TaskCoordinationFields(
            model: model, project: draft.project,
            policy: Binding(
              get: { draft.taskCoordination ?? TaskCoordination() },
              set: { draft.taskCoordination = $0 }))
        }
      } else if !draft.repetitive {
        Text("Task coordination requires Foundation and the CLI at version 0.3.98 or later.")
          .font(.caption).foregroundStyle(.secondary)
      }
      DisclosureGroup("Parent task") {
        TaskSelection(
          model: model, kind: .parent, project: draft.project,
          selection: Binding(
            get: { draft.parentTaskID.map { [$0] } ?? [] }, set: { draft.parentTaskID = $0.first }))
      }
    }
    DisclosureGroup("Input files and pinned publications") {
      VStack(alignment: .leading, spacing: 10) {
        Text("Select files the assignee can read and pin specific publication versions as inputs.")
          .font(.caption).foregroundStyle(.secondary)
        TaskSelection(
          model: model, kind: .file, project: draft.project,
          selection: Binding(
            get: {
              draft.inputFileIDs ?? request.basis?["input_files"]?.array?.compactMap(\.id) ?? []
            },
            set: { draft.inputFileIDs = $0 }))
        TaskSelection(
          model: model, kind: .version, project: draft.project,
          selection: Binding(
            get: {
              draft.publicationVersionIDs ?? request.basis?["publication_pins"]?.array?.compactMap {
                $0["version_id"]?.string
              } ?? []
            },
            set: { draft.publicationVersionIDs = $0 }))
      }.padding(.top, 6)
    }
  }
}
