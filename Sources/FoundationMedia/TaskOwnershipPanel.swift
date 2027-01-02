import FoundationCore
import SwiftUI

public struct CompletionCreationFields: View {
  let model: AppModel
  @Binding var draft: EditorDraft

  public init(model: AppModel, draft: Binding<EditorDraft>) {
    self.model = model
    _draft = draft
  }

  public var body: some View {
    let eligible =
      !draft.repetitive && draft.project != "project_adhoc"
      && model.managesProject(draft.project)
    if eligible || draft.completionMode != nil {
      CompletionPicker(
        model: model,
        mode: Binding(
          get: { draft.completionMode ?? .collaborative },
          set: { draft.completionMode = $0 == .collaborative ? nil : $0 }),
        owner: $draft.assignee, eligible: eligible)
      if !eligible && draft.completionMode != nil {
        Text("Switch to Collaborative or select a non-recurring task in a project you manage.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

private struct CompletionPicker: View {
  let model: AppModel
  @Binding var mode: CompletionMode
  @Binding var owner: String
  let eligible: Bool

  var body: some View {
    Picker("Completion", selection: $mode) {
      ForEach(CompletionMode.allCases, id: \.self) { choice in
        Text(choice.title).tag(choice).disabled(choice != .collaborative && !eligible)
      }
    }
    .accessibilityIdentifier("task-completion-mode")
    if mode == .finishIt {
      let choices = model.agents.filter {
        $0["active"]?.boolean == true && $0["banned"]?.boolean != true
      }
      Picker("Owner", selection: $owner) {
        Text("Choose owner").tag("")
        if !owner.isEmpty && !choices.contains(where: { $0.id == owner }) {
          Text(model.name(for: owner)).tag(owner)
        }
        ForEach(choices, id: \.id) { agent in
          Text(agent["name"]?.string ?? model.name(for: agent.id)).tag(agent.id ?? "")
        }
      }.accessibilityIdentifier("task-completion-owner")
    }
    if mode != .collaborative {
      Text(mode.explanation).font(.callout).foregroundStyle(.secondary)
    }
  }
}

struct TaskOwnershipPanel: View {
  let model: AppModel
  let task: JSONValue
  let enabled: Bool
  @Environment(\.entityLinks) private var links
  @State private var editor: OwnershipEdit?

  private var state: TaskOwnership { .init(task) }
  private var projectID: String { task["project_id"]?.string ?? "" }
  private var project: JSONValue? {
    model.resource(ReadQuery(.project, id: projectID)).value
      ?? model.projects.first(where: { $0.id == projectID })
  }
  private var leader: Bool {
    project?["archived"]?.boolean == false
      && (model.actor?.founder == true
        || project?["delegates"]?.array?.contains(.string(model.actor?.id ?? "")) == true)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if state.isSupport {
        linkedParent
      } else if state.mode != .collaborative || state.owner != nil || state.open && leader {
        modeAndActions
      }
      if let suggestion = state.recommendation, leader {
        Label(suggestion, systemImage: "arrow.triangle.2.circlepath").font(.callout)
      }
      if !state.requests.isEmpty {
        requests
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .sheet(item: $editor) { OwnershipSheet(model: model, edit: $0) }
    .task(id: projectID) {
      if !projectID.isEmpty && project == nil {
        await model.load(ReadQuery(.project, id: projectID))
      }
    }
  }

  @ViewBuilder private var modeAndActions: some View {
    HStack {
      Label(
        state.mode?.title ?? task["completion_mode"]?.string ?? "Completion",
        systemImage: state.mode == .finishIt ? "flag.fill" : "person.2"
      ).font(.headline)
      Spacer()
      if leader && state.canChangeMode {
        if state.mode == .collaborative {
          Button("Finish it") { editor = .init(task, .mode(.finishIt)) }
            .buttonStyle(.borderedProminent)
            .disabled(!enabled || model.writing)
            .accessibilityIdentifier("task-finish-it")
        }
        Menu {
          ForEach(CompletionMode.allCases, id: \.self) { mode in
            if mode != state.mode {
              Button(mode.title) { editor = .init(task, .mode(mode)) }
            }
          }
        } label: {
          Label("Change mode", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
        }
        .fixedSize().disabled(!enabled || model.writing)
        .accessibilityIdentifier("task-mode-menu")
      }
    }
    if let owner = state.owner {
      LabeledContent("Owner") { EntityLink(owner, title: model.name(for: owner)) }
    }
    if state.mode == .finishIt {
      let delegates = project?["delegates"]?.array?.compactMap(\.string) ?? []
      if !delegates.isEmpty {
        LabeledContent(
          "Coordinated by", value: delegates.map { model.name(for: $0) }.joined(separator: ", "))
      }
      if state.canRequestSupport && (leader || state.owner == model.actor?.id) {
        Button("Request support…", systemImage: "person.badge.plus") {
          editor = .init(task, .support)
        }
        .disabled(!enabled || model.writing)
        .accessibilityIdentifier("task-request-support")
      }
    } else if state.mode == .reviewOnly {
      Text(CompletionMode.reviewOnly.explanation).font(.callout).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var linkedParent: some View {
    if let parent = task["support_for"]?["task_id"]?.string {
      Label(task["support_for"]?["capability"]?.string ?? "Support", systemImage: "person.2")
        .font(.headline)
      EntityLink(parent, title: "Open parent task")
      if let owner = task["support_for"]?["owner_id"]?.string {
        LabeledContent("Outcome owner") { EntityLink(owner, title: model.name(for: owner)) }
      }
      if let reason = task["support_for"]?["escalation"]?.string {
        Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      if task["support_for"]?["priority_override"]?.boolean == true {
        Text("Priority set independently").font(.caption).foregroundStyle(.secondary)
        if leader && state.idle {
          Button("Follow parent priority…") { editor = .init(task, .inheritPriority) }
            .disabled(!enabled || model.writing)
        }
      } else {
        Text("Priority follows parent task").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var requests: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(
        state.pending.isEmpty ? "Support history" : "Waiting for support",
        systemImage: state.pending.isEmpty ? "checkmark.circle" : "hourglass"
      ).font(.headline)
      ForEach(Array(state.requests.enumerated()), id: \.offset) { _, request in
        if let id = request["task_id"]?.string {
          let capability = request["capability"]?.string ?? "Support"
          let outcome = request["outcome"]?.string ?? ""
          HStack {
            Text(verbatim: capability).font(.subheadline.weight(.semibold))
            Spacer()
            if let priority = TaskPriorityLevel(task: request) {
              Text(priority.label).font(.caption.bold())
              if request["priority_override"]?.boolean == true {
                Text("Override").font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          EntityLink(id, title: outcome.isEmpty ? "Support task" : outcome)
          if !outcome.isEmpty && showsSeparateOutcome(for: id, outcome: outcome) {
            Text(verbatim: outcome)
          }
          HStack {
            TaskStateLabel(status: request["status"]?.string ?? "")
            Text(request["assignee_id"]?.string.map { model.name(for: $0) } ?? "Awaiting delegate")
              .foregroundStyle(.secondary)
          }.font(.callout)
          if let escalation = request["escalation"]?.string, !escalation.isEmpty {
            Label(escalation, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          }
          if let evidence = request["evidence"]?.string, !evidence.isEmpty {
            DisclosureGroup("Evidence") {
              Text(verbatim: evidence).textSelection(.enabled)
            }
          }
          if leader && state.canRequestSupport
            && !["done", "in-progress", "completed"].contains(request["status"]?.string ?? "")
            && (request["escalation"]?.string?.isEmpty == false
              || ["cancelled", "wont-do"].contains(request["status"]?.string ?? ""))
          {
            Button("Dismiss request…", role: .destructive) { editor = .init(task, .dismiss(id)) }
              .disabled(!enabled || model.writing)
          }
        }
      }
    }
    .font(.callout)
    .accessibilityIdentifier("task-support-requests")
  }

  private func showsSeparateOutcome(for id: String, outcome: String) -> Bool {
    guard let links, let reference = EntityReference(id: id) else { return false }
    return (try? links.model.referenceTitle(reference)) != outcome
  }
}

/// A sheet always operates on the snapshot the user opened, even if observations arrive meanwhile.
struct OwnershipEdit: Identifiable {
  enum Action {
    case mode(CompletionMode)
    case support
    case dismiss(String)
    case inheritPriority
    case route(Int?)
  }
  let id = UUID()
  let basis: JSONValue
  let action: Action

  init(_ basis: JSONValue, _ action: Action) {
    self.basis = basis
    self.action = action
  }
}

struct OwnershipSheet: View {
  let model: AppModel
  let edit: OwnershipEdit
  @Environment(\.dismiss) private var dismiss
  @State private var mode: CompletionMode
  @State private var owner: String
  @State private var capability: String
  @State private var agents: [String]
  @State private var automatic: Bool
  @State private var outcome = ""
  @State private var criteria = ""
  @State private var reason = ""
  @State private var failure: String?
  @State private var remove = false
  @State private var sending = false

  init(model: AppModel, edit: OwnershipEdit) {
    self.model = model
    self.edit = edit
    var initial: CompletionMode = .collaborative
    if case .mode(let proposed) = edit.action { initial = proposed }
    _mode = State(initialValue: initial)
    _owner = State(
      initialValue: edit.basis["assignee_id"]?.string
        ?? edit.basis["coordination"]?["owner_id"]?.string ?? "")
    var route: JSONValue?
    if case .route(let index?) = edit.action,
      let routes = edit.basis["support_routes"]?.array, routes.indices.contains(index)
    {
      route = routes[index]
    }
    _capability = State(initialValue: route?["capability"]?.string ?? "")
    _agents = State(initialValue: route?["agent_ids"]?.array?.compactMap(\.string) ?? [])
    _automatic = State(initialValue: route?["automatic"]?.boolean == true)
  }

  private var unchangedMode: Bool {
    guard case .mode = edit.action else { return false }
    return TaskOwnership(edit.basis).mode == mode
  }

  private var title: String {
    switch edit.action {
    case .mode: mode.title
    case .support: "Request support"
    case .dismiss: "Dismiss support"
    case .inheritPriority: "Follow parent priority"
    case .route: remove ? "Remove route" : "Save route"
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(edit.basis["title"]?.string ?? edit.basis["name"]?.string ?? "").font(.headline)
          fields
        }.disabled(sending)
        if let failure {
          Section { Text(verbatim: failure).foregroundStyle(.red).textSelection(.enabled) }
        }
      }
      .formStyle(.grouped)
      .navigationTitle(title)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.disabled(sending)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(title) { publish() }
            .disabled(sending || model.writing || !model.manualAvailable || unchangedMode)
        }
      }
    }
    #if os(macOS)
      .frame(minWidth: 470, minHeight: 400)
    #endif
    .interactiveDismissDisabled(sending || failure != nil)
    .task {
      await model.load(.init(.agents))
    }
  }

  @ViewBuilder private var fields: some View {
    switch edit.action {
    case .mode:
      CompletionPicker(model: model, mode: $mode, owner: $owner, eligible: true)
      Text("The updated specification will need readiness approval. Priority stays unchanged.")
        .font(.callout).foregroundStyle(.secondary)
    case .support:
      let routes =
        model.projects.first { $0.id == edit.basis["project_id"]?.string }?["support_routes"]?.array
        ?? []
      if !routes.isEmpty {
        Menu("Choose a configured capability") {
          ForEach(routes.compactMap { $0["capability"]?.string }, id: \.self) { label in
            Button(label) { capability = label }
          }
        }
      }
      TextField("Required capability", text: $capability)
      TextField("Requested outcome", text: $outcome, axis: .vertical)
      TextField("Acceptance criteria", text: $criteria, axis: .vertical)
      Text(
        "The owner waits for accepted support. Project delegates coordinate the work at the parent priority."
      )
      .font(.callout).foregroundStyle(.secondary)
    case .dismiss(let id):
      Text(
        "Remove the dependency on \(id) and cancel any remaining work on this request. This does not accept a result."
      )
      TextField("Reason for dismissal", text: $reason, axis: .vertical)
    case .inheritPriority:
      Text("Clear this override and follow future priority changes on the parent task.")
    case .route(let index):
      if index != nil { Toggle("Remove this route", isOn: $remove) }
      if !remove {
        TextField("Capability", text: $capability)
        Toggle("Automatically schedule eligible agents", isOn: $automatic)
        if automatic {
          Text(
            "The available agent with the lightest workload is scheduled first. Selection order breaks ties."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
        Text("Eligible agents").font(.headline)
        let eligible = model.agents.filter {
          $0["active"]?.boolean == true && $0["banned"]?.boolean != true
        }.compactMap(\.id)
        let all = agents + eligible.filter { !agents.contains($0) }
        ForEach(all, id: \.self) { id in
          Toggle(
            model.name(for: id),
            isOn: Binding(
              get: { agents.contains(id) },
              set: { on in
                agents.removeAll { $0 == id }
                if on { agents.append(id) }
              }))
        }
      }
    }
  }

  private func publish() {
    sending = true
    Task {
      defer { sending = false }
      do {
        let state = TaskOwnership(edit.basis)
        let mutation: Mutation
        switch edit.action {
        case .mode:
          mutation = try state.changeMode(mode, owner: owner)
        case .support:
          mutation = try state.request(
            capability: capability, outcome: outcome, acceptance: criteria)
        case .inheritPriority:
          mutation = try state.inheritPriority()
        case .dismiss(let id):
          mutation = try state.dismiss(id, reason: reason)
        case .route(let index):
          mutation = try SupportRoutes.change(
            project: edit.basis, replacing: index, capability: capability,
            agents: agents, automatic: automatic, remove: remove)
        }
        _ = try await model.perform(mutation)
        dismiss()
      } catch {
        failure = error.localizedDescription
      }
    }
  }
}
