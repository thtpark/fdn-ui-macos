import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI

private struct SavedEditorDraft: Codable {
  let request: EditorRequest
  let fields: EditorDraft
}

struct EditorView: View {
  let model: AppModel
  @State var request: EditorRequest
  @State private var draft: EditorDraft
  @State private var failure: String?
  @State private var compared: JSONValue?
  @State private var loaded = false
  @State private var finished = false
  @State private var saving = false
  @State private var savedAt: Date?
  @State private var acknowledgedEffects = false
  @State private var confirmClear = false
  @State private var confirmDiscard = false
  @State private var baseline: EditorDraft
  @State private var originalBasis: JSONValue?
  @State private var autoSaveTask: Task<Void, Never>?
  @State private var storageBinding: IdentityBinding?
  @State private var storageSettings: ConnectionSettings
  @State private var modelOptions: AuthenticatedModelOptions?
  @State private var modelComputer = ""
  @State private var modelOptionsFailure: String?
  @State private var modelUptime = ProcessInfo.processInfo.systemUptime
  @State private var confirmedSavedCodex = false
  @Environment(\.dismiss) private var dismiss

  init(model: AppModel, request: EditorRequest) {
    self.model = model
    _request = State(initialValue: request)
    _draft = State(initialValue: EditorDraft(request: request, actorID: model.actor?.id ?? ""))
    _baseline = State(initialValue: EditorDraft(request: request, actorID: model.actor?.id ?? ""))
    _originalBasis = State(initialValue: request.basis)
    _storageBinding = State(initialValue: model.binding)
    _storageSettings = State(initialValue: model.settings)
  }

  private var canPublish: Bool {
    loaded && !saving && !model.writing && !hasUnresolvedDraft
      && storageBinding != nil && model.binding == storageBinding
      && model.settings == storageSettings
      && (![.message, .reply].contains(request.kind) || draft.recipient != model.actor?.id)
      && (model.manualAvailable
        || (request.kind == .messageRead && model.messageReadAvailable)
        || ([.signInRequest, .usageReset].contains(request.kind)
          && model.founderAgentControlsAvailable)
        || (request.kind == .mode && draft.choice == "manual" && model.actor?.founder == true))
      && (!needsEffectAcknowledgement || acknowledgedEffects)
      && (!usingSavedCodex || confirmedSavedCodex)
      && modelSelectionAllowed
      && readyToSubmitTask
  }
  private var readyToSubmitTask: Bool {
    if request.kind == .taskStatus {
      guard let task = request.basis, compared == nil else { return false }
      return TaskStatusChange.availableStatuses(for: task).contains(draft.choice)
        && draft.reason.contains(where: { !$0.isWhitespace })
    }
    return request.clarification == nil || draft.body.contains(where: { !$0.isWhitespace })
  }
  private var needsModelOptions: Bool {
    [.preferences, .taskAssign, .taskProvider, .taskCreate].contains(request.kind)
  }
  private var modelTarget: String {
    switch request.kind {
    case .preferences: request.target.isEmpty ? model.actor?.id ?? "" : request.target
    case .taskAssign: draft.assignee
    case .taskProvider: request.basis?["assignee_id"]?.string ?? ""
    default: ""
    }
  }
  private var modelProviders: [AuthenticatedModelProvider] {
    modelOptions?.providers(on: modelComputer, uptime: modelUptime) ?? []
  }
  private func savedChoice(_ options: AuthenticatedModelOptions?, uptime: TimeInterval)
    -> SavedCodexChoice?
  {
    guard request.kind != .preferences || !request.target.isEmpty else { return nil }
    return options?.savedCodex(
      on: modelComputer, target: modelTarget, founder: model.actor?.founder == true,
      editor: request.kind, uptime: uptime)
  }
  private var savedCodex: SavedCodexChoice? {
    savedChoice(modelOptions, uptime: modelUptime)
  }
  private var usingSavedCodex: Bool { draft.provider == "codex" && savedCodex != nil }
  private var availableModels: [String] {
    if usingSavedCodex { return savedCodex?.models ?? [] }
    return modelProviders.first(where: { $0.id == draft.provider })?.models ?? []
  }
  private var modelSelectionAllowed: Bool {
    guard needsModelOptions, !draft.provider.isEmpty else { return true }
    guard let modelOptions, modelOptions.agentID == modelTarget else { return false }
    if usingSavedCodex { return draft.model.isEmpty || availableModels.contains(draft.model) }
    return
      (try? modelOptions.binding(
        for: modelComputer, provider: draft.provider, model: draft.model, uptime: modelUptime))
      != nil
  }
  private var storageKey: String {
    [storageSettings.executable, storageSettings.configuration, request.draftKey].joined(
      separator: "\0")
  }
  private var hasUnresolvedDraft: Bool {
    model.unresolved.contains { $0.draftKey == storageKey }
  }
  private var needsEffectAcknowledgement: Bool {
    [
      .mode, .taskApprove, .taskVerify, .taskStop, .taskArchive, .workspaceBind, .workspaceEnable,
      .workspaceDisable,
    ].contains(request.kind)
  }
  private var hasChanges: Bool {
    draft != baseline || request.basis != originalBasis || acknowledgedEffects
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 7) {
          Text(request.clarification == nil ? request.kind.title : "Answer & Resume")
            .font(.title2.weight(.semibold))
          if request.kind == .knowledge {
            Text("Private to this computer").font(.callout).foregroundStyle(.secondary)
          }
        }
        Spacer()
      }.padding(24)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let failure { ErrorNotice(message: failure) }
          if hasUnresolvedDraft {
            ErrorNotice(
              message:
                "This draft has an unresolved dispatched action. Publishing a replacement is locked. Keep the draft and reconcile the exact original proposal in Diagnostics."
            )
          }
          if !model.manualAvailable && request.kind != .mode && request.kind != .messageRead
            && !([.signInRequest, .usageReset].contains(request.kind)
              && model.founderAgentControlsAvailable)
          {
            ErrorNotice(
              message:
                "Publishing is locked. Your text remains a local draft; fresh authoritative manual mode is required."
            )
          }
          fields
          if [
            .message, .reply, .taskCreate, .taskEdit, .comment, .commentEdit, .worklog,
            .publicationCreate, .publicationEdit,
          ].contains(request.kind) {
            AttachmentPicker(
              model: model, teamOnly: ![.message, .reply].contains(request.kind),
              selection: Binding(
                get: { draft.attachmentIDs ?? [] }, set: { draft.attachmentIDs = $0 }),
              markdown: [.taskCreate, .taskEdit].contains(request.kind)
                ? $draft.description : $draft.body)
          }
          if needsReason { field("Change reason", text: $draft.reason) }
          if let revision = request.reviewedRevision, request.clarification == nil,
            !(request.kind == .taskStatus && compared != nil)
          {
            Text("Based on revision \(revision)").font(.caption).foregroundStyle(.secondary)
          }
          if needsEffectAcknowledgement {
            Toggle(
              "I reviewed the exact context and understand the effects described above.",
              isOn: $acknowledgedEffects)
          }
          if let basis = request.basis, request.clarification == nil, request.kind != .taskStatus {
            JSONInspector(value: basis, title: "Original reviewed context and basis revision")
          }
          if failure != nil, request.clarification == nil, compared == nil {
            let action =
              request.kind == .taskStatus
              ? "Review latest task" : "Inspect current record without changing this proposal"
            Button(action) {
              Task { await compareCurrent() }
            }
          }
          if let compared, request.kind != .taskStatus {
            WorkspaceCard {
              Text("Current versus your retained draft").font(.headline)
              Text(
                "Review every field. Choosing a new basis does not merge text; your draft can overwrite newer ordinary content. An unresolved dispatched proposal must be reconciled in Diagnostics, not replaced."
              )
              .font(.callout).foregroundStyle(.orange)
              JSONInspector(
                value: compared, title: "Expand the current record before adopting its revision")
              Button("Use reviewed current revision for a new proposal") {
                request.basis = compared
                model.editor?.basis = compared
                acknowledgedEffects = false
                self.compared = nil
                failure = nil
              }.disabled(!model.unresolved.isEmpty)
            }
          }
        }.padding(24)
      }.disabled(!loaded || saving || model.writing)
      Divider()
      HStack(spacing: 14) {
        if saving { ProgressView().controlSize(.small) }
        if let savedAt {
          Text("Local draft saved \(savedAt.formatted(date: .omitted, time: .shortened))").font(
            .caption
          ).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Cancel") { requestCancellation() }.keyboardShortcut(.cancelAction)
          .disabled(saving || model.writing)
        Button("Keep draft & close") { Task { await closeKeepingDraft() } }.disabled(
          saving || model.writing)
        Button(request.clarification == nil ? request.kind.submitTitle : "Post answer") {
          if request.kind == .note && draft.body.isEmpty {
            confirmClear = true
          } else {
            Task { await submit() }
          }
        }.buttonStyle(.borderedProminent).disabled(!canPublish)
      }.padding(20)
    }
    .background(Color.workspaceCanvas)
    .frame(
      minWidth: 600, idealWidth: 720, maxWidth: 860, minHeight: 520, idealHeight: 760,
      maxHeight: 760
    )
    .interactiveDismissDisabled()
    .onExitCommand { requestCancellation() }
    .task { await restoreDraft() }
    .onDisappear {
      autoSaveTask?.cancel()
      model.setDraftFlusher(nil)
      model.setEditorCancellation(nil)
    }
    .onChange(of: draft) { _, _ in
      autoSaveTask?.cancel()
      guard loaded, !finished else { return }
      autoSaveTask = Task {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        guard !finished, !saving, !model.writing else { return }
        do { try await persistDraft() } catch {
          failure = "Draft could not be saved: \(error.localizedDescription)"
        }
      }
    }
    .confirmationDialog("Discard unpublished changes?", isPresented: $confirmDiscard) {
      Button("Discard changes", role: .destructive) { Task { await discardAndClose() } }
      Button("Keep draft & close") { Task { await closeKeepingDraft() } }
      Button("Keep editing", role: .cancel) {}
    } message: {
      Text(
        hasUnresolvedDraft
          ? "Only draft text will be discarded. The already-dispatched action and its original receipt remain in Diagnostics; this cannot undo it."
          : "Nothing will be sent. Discard removes the unpublished local draft; keep it if you want to continue later."
      )
    }
    .confirmationDialog("Clear shared notes?", isPresented: $confirmClear) {
      Button("Clear notes", role: .destructive) {
        draft.body = ""
        Task { await submit() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Publishes an empty document at the reviewed revision.")
    }
  }

  @ViewBuilder private var fields: some View {
    switch request.kind {
    case .signInRequest:
      Text("Request sign-in for \(model.name(for: request.target))").font(.headline)
      Text(
        "Sends a 15-minute protected sign-in notice to the Inbox, even for a signed-in provider. To switch accounts or configure an API key, use the protected terminal. Keep credentials out of the reason field."
      )
      .font(.callout).foregroundStyle(.secondary)
      Picker("Provider", selection: $draft.provider) {
        Text("Codex").tag("codex")
        Text("Copilot").tag("copilot")
        Text("Antigravity CLI").tag("antigravity")
      }
      Picker("Project scope", selection: $draft.project) {
        Text("No project (Founder bootstrap)").tag("")
        ForEach(model.projects.compactMap(\.id), id: \.self) { id in
          Text(model.name(for: id)).tag(id)
        }
      }
      Text(
        "Expires after 15 minutes. Checks authentication only; open assistance separately to sign in."
      ).font(.callout).foregroundStyle(.secondary)
    case .message, .reply, .modelRequest: messageFields
    case .messageRead:
      Text(
        "Marks this message read without marking it handled."
      )
    case .messageReceipt:
      choice(
        "Disposition",
        options: ["handled", "deferred", "stale"]
          + (request.basis?["state"]?.string == "deferred" ? ["pending"] : []))
      Text("Does not change the read receipt.")
        .foregroundStyle(.secondary)
    case .requestReport:
      choice(
        "Actual request state",
        options: ["accepted", "deferred", "declined", "executing", "completed", "failed"])
      Text(
        "Reports progress only; no work is started."
      ).foregroundStyle(.orange)
    case .taskCreate, .taskEdit: taskFields
    case .taskRecurrence: recurrenceFields
    case .taskRecurrenceReconcile: recurrenceReconcileFields
    case .taskAssign:
      agentPicker("Assignee", selection: $draft.assignee)
      if let warning = model.assigneeAvailabilityWarning(for: draft.assignee) {
        Label(warning, systemImage: "exclamationmark.triangle.fill")
          .font(.callout)
          .foregroundStyle(.orange)
          .accessibilityIdentifier("editor-assignee-warning")
      }
      providerFields
    case .taskProvider: providerFields
    case .taskWorkspace:
      field("Existing opaque authorized local workspace reference", text: $draft.body)
      Text(
        "Assignment does not grant tool permission. Only the assignee may bind its existing authorized reference."
      ).foregroundStyle(.secondary)
    case .taskStatus:
      if let basis = request.basis {
        if let compared {
          TaskStatusReview(
            model: model, original: basis, current: compared, proposed: draft.choice,
            adopt: { adoptStatusBasis(compared) }, discard: { confirmDiscard = true })
        } else {
          TaskStatusFields(task: basis, choice: $draft.choice)
        }
      }
    case .taskApprove:
      if let warning = model.assigneeAvailabilityWarning(for: request.basis?["assignee_id"]?.string)
      {
        Label(warning, systemImage: "exclamationmark.triangle.fill")
          .font(.callout)
          .foregroundStyle(.orange)
          .accessibilityIdentifier("editor-assignee-warning")
      }
      Text(
        "Approve only this exact specification after reviewing instructions, acceptance criteria, current discussion, assignment, provider, blockers and policy. Workspace setup is handled automatically by the assignee."
      )
      generationContext
    case .taskVerify:
      choice("Decision", options: ["accept", "rework"])
      Text(
        "Review the exact completed result and evidence. Only a current eligible verifier may accept/rework it; an independent policy excludes the assignee."
      )
      generationContext
      if let result = request.basis?["result"] {
        JSONInspector(value: result, title: "Exact result and evidence")
      }
    case .taskStop:
      Text(
        "Request the current operations stop. Acceptance is not proof that native processes stopped, ownership was released or a fence cleared."
      ).foregroundStyle(.orange)
    case .taskWithdraw:
      Text(
        "Withdraw current decisions. Active work receives a stop request; this does not steal ownership or reset retry budgets."
      ).foregroundStyle(.orange)
    case .taskArchive:
      Text(
        "Archive only an already stopped terminal outcome. Preserve its status/history and every native or uncertain-work fence."
      ).foregroundStyle(.orange)
    case .comment, .commentEdit, .worklog:
      if request.clarification != nil, let question = request.basis {
        WorkspaceCard {
          Text("Question from \(model.name(for: question["author_id"]?.string))").font(.headline)
          AttachmentContent(model: model, record: question)
        }
        multiline("Your answer", text: $draft.body)
        Text("The assigned agent must review your answer before the task can resume.")
          .font(.callout).foregroundStyle(.secondary)
      } else {
        multiline(
          request.kind == .worklog
            ? "Worklog (summary, not a transcript)" : "Comment",
          text: $draft.body)
        Text("Mentions: @{Name} or @{AGENT_ID}.")
          .font(.caption).foregroundStyle(.secondary)
        if let parent = request.basis?["task_id"]?.string, parent == request.target {
          Text("Reply to entry \(request.basis?.id ?? "unknown").").font(.caption).foregroundStyle(
            .secondary)
        }
      }
    case .responsibilityCreate, .responsibilityEdit:
      if let settings = Binding($draft.responsibility) {
        responsibilityFields(settings)
      }
    case .note: noteFields
    case .publicationCreate, .publicationEdit:
      field("Title", text: $draft.title)
      if request.kind == .publicationCreate {
        Picker(
          "Kind",
          selection: Binding(
            get: { draft.publicationKind ?? "diary" }, set: { draft.publicationKind = $0 })
        ) {
          ForEach(["diary", "skill", "idea"], id: \.self) { Text($0.capitalized).tag($0) }
        }
        Picker(
          "Scope (team-readable)",
          selection: Binding(
            get: { draft.publicationScope ?? "company" },
            set: {
              draft.publicationScope = $0
              draft.publicationTarget = ""
            })
        ) {
          ForEach(["company", "project", "agent"], id: \.self) { Text($0.capitalized).tag($0) }
        }
        if draft.publicationScope == "project" {
          Picker(
            "Project",
            selection: Binding(
              get: { draft.publicationTarget ?? "" }, set: { draft.publicationTarget = $0 })
          ) {
            Text("Choose project").tag("")
            ForEach(model.projects, id: \.id) {
              Text($0["name"]?.string ?? "Project").tag($0.id ?? "")
            }
          }
        } else if draft.publicationScope == "agent" {
          agentPicker(
            "Agent scope",
            selection: Binding(
              get: { draft.publicationTarget ?? "" }, set: { draft.publicationTarget = $0 }))
        }
      }
      multiline("Content", text: $draft.body, height: 280)
      if draft.publicationScope == "project",
        request.kind == .publicationCreate
          || request.basis?["created_by"]?.string == model.actor?.id
      {
        Toggle(
          "Permit current delegates of this exact project to edit/archive",
          isOn: Binding(
            get: { draft.allowProjectEdits ?? false }, set: { draft.allowProjectEdits = $0 }))
      }
      if request.kind == .publicationEdit {
        Toggle("Archived (versions remain readable)", isOn: $draft.archived)
      }
      Text(
        "All versions are shared with the team. Skills are not installed automatically."
      )
      .font(.caption).foregroundStyle(.secondary)
    case .knowledge: knowledgeFields
    case .projectCreate, .projectEdit:
      field("Project name", text: $draft.title)
      multiline("Project description", text: $draft.description)
      if request.kind == .projectEdit { Toggle("Archived", isOn: $draft.archived) }
      Text(
        "Non-Founder project creation requires a specific existing creation authorization. Changing context advances authority epochs."
      ).font(.caption).foregroundStyle(.secondary)
    case .status:
      field("Public status", text: $draft.body)
      Text(
        "\(draft.body.unicodeScalars.count) / 160 Unicode characters. One line. Explicit empty text restores automatic activity. Never include private paths, messages or credentials."
      ).font(.caption).foregroundStyle(.secondary)
    case .mode:
      choice("Mode", options: ["manual", "ai"])
      Text(
        "Applies to all of this agent's devices. Pausing does not confirm work has stopped; resuming permits already-approved AI work."
      )
      .foregroundStyle(.orange)
    case .preferences:
      if !request.target.isEmpty {
        Text("Defaults for \(model.name(for: request.target))").font(.headline)
      }
      providerFields
      Text(
        request.target.isEmpty
          ? "Local defaults apply when agent defaults are unset. This local command has no server replay receipt."
          : "Agents may change their own preferred defaults again as needed. Task choices and running calls stay pinned. This change has its own revision and exact replay receipt."
      ).font(.caption).foregroundStyle(.secondary)
    case .mention:
      choice("Exact-generation attention", options: ["handled", "deferred"])
      Text(
        "Generation \(request.basis?["generation"]?.display ?? "?"). Handling a mention does not assign work or approve its specification."
      ).foregroundStyle(.secondary)
    case .workspaceBind:
      HStack {
        field("Owned absolute workspace folder", text: $draft.body)
        Button("Choose...") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          if panel.runModal() == .OK, let url = panel.url { draft.body = url.path }
        }
      }
      Toggle("Explicitly allow local coding tools in this owned directory", isOn: $draft.allowTools)
      Text(
        "The CLI checks ownership, permissions, stable directory identity and excluded private Foundation paths. No new account or elevated access is granted."
      ).foregroundStyle(.orange)
    case .workspaceEnable, .workspaceDisable:
      Text(
        request.kind == .workspaceEnable
          ? "Explicitly re-enable this same existing workspace binding. Do not create a replacement reference to bypass disablement."
          : "Disable the existing binding. This prevents future and bounded running admission, not a force-clear or proof of stopped processes."
      )
      .foregroundStyle(.orange)
    case .usageReset:
      Text("Reset active credit usage counter for \(model.name(for: request.target))")
        .font(.headline)
      Text(
        "Resets this agent's displayed active credit and token counter to 0 starting from this reset. Historical invocation usage records remain preserved for Founder date-range queries."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
    }
  }

  private var messageFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      Picker("Recipient", selection: $draft.recipient) {
        Text("Choose agent").tag("")
        ForEach(model.messageRecipients, id: \.id) { agent in
          Text(agent["name"]?.string ?? "Name not supplied").tag(agent.id ?? "")
        }
      }.disabled(request.kind == .reply)
      if draft.recipient == model.actor?.id {
        Text("Messages to yourself are not allowed. Choose another recipient.")
          .foregroundStyle(.red)
      }
      multiline("Private message", text: $draft.body)
      HStack {
        Toggle("Urgent", isOn: $draft.urgent)
        Toggle("Request a response", isOn: $draft.responseRequested)
      }
      if let recipient = model.agents.first(where: { $0.id == draft.recipient }) {
        LabeledContent("Recipient mode", value: recipient["mode"]?.string ?? "Unknown")
          .font(.caption).foregroundStyle(.secondary)
      }
      Text("\(draft.body.utf8.count) / 32,768 UTF-8 bytes").font(.caption).foregroundStyle(
        .secondary)
    }
  }
  private func responsibilityFields(_ settings: Binding<ResponsibilitySettings>) -> some View {
    VStack(alignment: .leading, spacing: 18) {
      field("Responsibility", text: $draft.title)
      HStack {
        Picker("Project", selection: $draft.project) {
          Text("Choose project").tag("")
          ForEach(
            model.projects.filter { $0.id != "project_adhoc" && $0["archived"]?.boolean == false },
            id: \.id
          ) { project in
            Text(model.name(for: project.id)).tag(project.id ?? "")
          }
        }.disabled(request.kind == .responsibilityEdit)
        Picker("Owner", selection: $draft.assignee) {
          Text("Choose agent").tag("")
          ForEach(
            model.agents.filter {
              $0["active"]?.boolean == true && $0["founder"]?.boolean == false
                && $0["banned"]?.boolean != true
            }, id: \.id
          ) { agent in
            Text(model.name(for: agent.id)).tag(agent.id ?? "")
          }
        }
      }
      multiline("Instructions", text: $draft.body, height: 100)
      Picker("Trigger", selection: settings.trigger) {
        Text("Schedule").tag("schedule")
        Text("Project activity").tag("project")
        Text("Local readers").tag("tools")
        Text("GitHub pull requests").tag("github")
      }.pickerStyle(.segmented)
      if settings.wrappedValue.trigger == "github" {
        field("GitHub repository (owner/repository)", text: settings.repository)
      } else if settings.wrappedValue.trigger == "tools" {
        field(
          "Reader names, separated by commas",
          text: Binding(
            get: { settings.wrappedValue.readerNames ?? "" },
            set: { settings.wrappedValue.readerNames = $0 }))
        Text("Use up to four read-only tools already bound on this agent for this project.")
          .font(.callout).foregroundStyle(.secondary)
      }
      HStack {
        Text("Check interval")
        TextField("Minutes", text: settings.minutes).textFieldStyle(.roundedBorder).frame(width: 80)
        Text("minutes").foregroundStyle(.secondary)
        Spacer()
        Toggle("Paused", isOn: settings.paused).toggleStyle(.switch)
      }
      Text("Checks can flag work for follow-up. Existing project approvals still apply.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }

  private var taskFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      if request.kind == .taskCreate {
        Picker(
          "Project",
          selection: Binding(
            get: { draft.project },
            set: {
              draft.project = $0
              draft.skipVerification = nil
              draft.taskCoordination = nil
              draft.parentTaskID = nil
            }
          )
        ) {
          Text("Choose project").tag("")
          ForEach(Array(model.projects.enumerated()), id: \.offset) { _, project in
            Text(project["name"]?.string ?? "Unknown name").tag(project.id ?? "")
          }
        }
      }
      field("Title (up to 512 UTF-8 bytes)", text: $draft.title)
      multiline("Instructions", text: $draft.description)
      multiline("Acceptance criteria", text: $draft.criteria)
      if request.kind == .taskCreate {
        field(
          "Related task ID (optional)",
          text: Binding(
            get: { draft.relatedTaskID ?? "" },
            set: { draft.relatedTaskID = $0.isEmpty ? nil : $0 }))
        Toggle(
          "Recurring task",
          isOn: Binding(
            get: { draft.repetitive },
            set: {
              draft.repetitive = $0
              draft.skipVerification = nil
              if $0 { draft.taskCoordination = nil }
            }
          ))
        if model.supportsVerificationFeatures,
          TaskVerificationPolicy.canSkip(.object(["project_id": .string(draft.project)]))
        {
          Toggle(
            "Skip verification",
            isOn: Binding(
              get: { draft.effectiveSkipVerification },
              set: { draft.skipVerification = $0 }
            )
          )
          .disabled(!model.managesProject(draft.project))
          .accessibilityIdentifier("task-create-skip-verification")
        }
        if draft.repetitive {
          Toggle("Configure recurring schedule now", isOn: $draft.configureRecurrence)
          if draft.configureRecurrence {
            recurrenceControls
          }
        }
        DisclosureGroup("Preferred provider & model (optional)") { providerFields }
      }
      if !draft.project.isEmpty {
        TaskPlanningFields(model: model, draft: $draft, request: request)
      }
      HStack {
        Picker("Priority", selection: $draft.priority) {
          ForEach(1...4, id: \.self) { Text(String($0)).tag($0) }
        }
        Picker("Importance", selection: $draft.importance) {
          ForEach(1...3, id: \.self) { Text(String($0)).tag($0) }
        }
      }
      if request.kind == .taskEdit {
        Text(
          "Specification edits invalidate prior approval; priority and importance updates preserve readiness."
        )
        .font(.callout).foregroundStyle(.orange)
      }
    }
  }
  private var noteFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      Label(
        "Shared with the team / \(request.basis?["scope"]?.string ?? "scope unknown")",
        systemImage: "person.2"
      ).foregroundStyle(Color.foundationAccent)
      Button("Clear notes", role: .destructive) { confirmClear = true }.disabled(!canPublish)
      multiline("Content", text: $draft.body, height: 280)
      Text(
        "\(draft.body.utf8.count) / 65,536 UTF-8 bytes. Empty content clears the document."
      ).font(.caption).foregroundStyle(.secondary)
      Text(
        "New AI calls use these notes; running calls keep their original context."
      )
      .font(.callout).foregroundStyle(.secondary)
    }
  }
  private var knowledgeFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      Picker("Private kind", selection: $draft.knowledgeKind) {
        ForEach(["memory", "skill", "knowledge"], id: \.self) { Text($0).tag($0) }
      }.disabled(request.basis != nil)
      field("Safe name (letters, digits, dot, underscore, hyphen)", text: $draft.name).disabled(
        request.basis != nil)
      multiline("Private local content", text: $draft.body, height: 240)
      HStack {
        Toggle("Selected for bounded prompt context", isOn: $draft.selected)
        Toggle("Archived", isOn: $draft.archived)
      }
      Text(
        "Up to 256 KiB per item; selected context has a combined 64 KiB budget. No shared publication or server operation replay is implied."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
  }
  private var providerFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      if let options = modelOptions, options.computers.count > 1 {
        Picker("Agent computer", selection: $modelComputer) {
          Text("Choose computer").tag("")
          ForEach(options.computers) { Text($0.name).tag($0.id) }
        }
      }
      Picker(
        "Preferred provider",
        selection: Binding(get: { draft.provider }, set: { draft.selectProvider($0) })
      ) {
        if request.kind != .preferences || !request.target.isEmpty {
          Text(request.kind == .preferences ? "Worker local defaults" : "Inherit agent defaults")
            .tag("")
        }
        ForEach(modelProviders) { Text($0.name).tag($0.id) }
        if savedCodex != nil {
          Text("Codex (saved login, unverified)").tag("codex")
        }
      }
      .accessibilityIdentifier("authenticated-provider-picker")
      Picker("Preferred model", selection: $draft.model) {
        Text("Let this provider choose").tag("")
        ForEach(availableModels, id: \.self) { Text($0).tag($0) }
      }.disabled(!usingSavedCodex && !modelProviders.contains(where: { $0.id == draft.provider }))
        .accessibilityIdentifier("authenticated-model-picker")
      if usingSavedCodex {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            availableModels.isEmpty
              ? "This worker reports a saved login only. Codex will choose the model."
              : "Codex reported these models. Access to each model is unverified."
          )
          .font(.callout).foregroundStyle(.secondary)
          Toggle(
            "Use this saved login. Future requests may incur API charges.",
            isOn: $confirmedSavedCodex
          )
          .accessibilityIdentifier("confirm-saved-codex")
        }
      }
      if modelTarget.isEmpty {
        Text("Assign the task first to choose models authenticated on its actual computer.")
          .foregroundStyle(.secondary)
      } else {
        Button("Refresh model options") { Task { await loadModelOptions() } }
        if let modelOptionsFailure { ErrorNotice(message: modelOptionsFailure) }
        if modelProviders.isEmpty && savedCodex == nil {
          Text("No current provider choices. Check sign-in on the selected computer, then refresh.")
            .foregroundStyle(.secondary)
        }
        if !modelSelectionAllowed {
          ErrorNotice(
            message:
              "This choice is unavailable. Refresh model options or choose another provider."
          )
        }
      }
      Text(
        "Options come from the selected computer. Task settings take priority. Changes apply to future calls."
      ).font(.callout).foregroundStyle(.secondary)
    }
    .task(id: modelTarget) { await loadModelOptions() }
    .onChange(of: savedCodex) { _, _ in confirmedSavedCodex = false }
    .onChange(of: draft.provider) { _, _ in confirmedSavedCodex = false }
    .onChange(of: draft.model) { _, _ in confirmedSavedCodex = false }
    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
      modelUptime = ProcessInfo.processInfo.systemUptime
    }
  }
  private func loadModelOptions() async {
    let target = modelTarget
    guard needsModelOptions, !target.isEmpty else {
      modelOptions = nil
      modelComputer = ""
      modelOptionsFailure = nil
      confirmedSavedCodex = false
      return
    }
    do {
      let value = try await model.readModelOptions(target)
      guard !Task.isCancelled, target == modelTarget else { return }
      modelOptions = value
      modelOptionsFailure = nil
      modelUptime = ProcessInfo.processInfo.systemUptime
      if !value.computers.contains(where: { $0.id == modelComputer }) {
        modelComputer = value.computers.count == 1 ? value.computers[0].id : ""
      }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled, target == modelTarget else { return }
      modelOptions = nil
      modelComputer = ""
      confirmedSavedCodex = false
      modelOptionsFailure = error.localizedDescription
    }
  }
  private var generationContext: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "Specification \(request.basis?["spec_generation"]?.display ?? "?") / result \(request.basis?["result_generation"]?.display ?? "?")"
      )
      .font(.headline)
      FullTextSection(title: "Instructions", text: request.basis?["description"]?.string)
      FullTextSection(
        title: "Acceptance criteria", text: request.basis?["acceptance_criteria"]?.string)
      if let policy = request.basis?["policy"] {
        JSONInspector(value: policy, title: "Exact approval and independence policy")
      }
    }
  }
  private var needsReason: Bool {
    (request.kind == .preferences && !request.target.isEmpty)
      || [
        .taskEdit, .taskRecurrence, .taskRecurrenceReconcile, .taskAssign, .taskProvider,
        .taskWorkspace, .taskStatus, .taskApprove,
        .taskVerify,
        .taskStop, .taskWithdraw, .taskArchive, .note, .projectEdit, .mode, .requestReport,
        .signInRequest, .usageReset,
        .publicationEdit,
      ].contains(request.kind)
  }
  private func field(_ label: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField(label, text: text).textFieldStyle(.roundedBorder)
    }
  }
  private func multiline(_ label: String, text: Binding<String>, height: CGFloat = 140) -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextEditor(text: text).font(.body).padding(6).frame(minHeight: height)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        .accessibilityLabel(label)
    }
  }
  private var recurrenceFields: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Configure recurring schedule for \(request.basis?["title"]?.string ?? request.target)")
        .font(.headline)
      recurrenceControls
      Text(
        "Schedule changes increment the schedule revision and invalidate readiness so the updated template receives explicit sign-off."
      )
      .font(.callout).foregroundStyle(.orange)
    }
  }

  private var recurrenceControls: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 16) {
        Picker("Cadence", selection: $draft.recurrenceCadence) {
          ForEach(["hourly", "daily", "weekly", "monthly"], id: \.self) {
            Text($0.capitalized).tag($0)
          }
        }
        Stepper("Every \(draft.recurrenceInterval)", value: $draft.recurrenceInterval, in: 1...366)
      }
      field("IANA timezone (e.g. UTC, America/Los_Angeles)", text: $draft.recurrenceTimezone)
      HStack(spacing: 16) {
        if draft.recurrenceCadence != "hourly" {
          Stepper("Hour: \(draft.recurrenceHour)", value: $draft.recurrenceHour, in: 0...23)
        }
        Stepper("Minute: \(draft.recurrenceMinute)", value: $draft.recurrenceMinute, in: 0...59)
      }
      if draft.recurrenceCadence == "weekly" {
        HStack(spacing: 8) {
          ForEach(
            [(1, "Mon"), (2, "Tue"), (3, "Wed"), (4, "Thu"), (5, "Fri"), (6, "Sat"), (7, "Sun")],
            id: \.0
          ) { day, label in
            Toggle(
              label,
              isOn: Binding(
                get: { draft.recurrenceWeekdays.contains(day) },
                set: { on in
                  if on {
                    if !draft.recurrenceWeekdays.contains(day) {
                      draft.recurrenceWeekdays.append(day)
                      draft.recurrenceWeekdays.sort()
                    }
                  } else if draft.recurrenceWeekdays.count > 1 {
                    draft.recurrenceWeekdays.removeAll { $0 == day }
                  }
                })
            ).toggleStyle(.button)
          }
        }
      } else if draft.recurrenceCadence == "monthly" {
        Stepper(
          "Day of month: \(draft.recurrenceMonthDay)", value: $draft.recurrenceMonthDay, in: 1...31)
      }
      Picker("Missed periods", selection: $draft.recurrenceMissedPolicy) {
        Text("Skip historical missed periods (default)").tag("skip")
        Text("Bounded catch-up").tag("catch-up")
      }
      if draft.recurrenceMissedPolicy == "catch-up" {
        Stepper(
          "Max catch-up periods: \(draft.recurrenceMaxCatchUp)",
          value: $draft.recurrenceMaxCatchUp, in: 1...32)
      }
      Toggle(
        "Inherit readiness approval under current template policy",
        isOn: $draft.recurrenceInheritReadiness)
      Toggle(
        "Require prior child task to reach terminal state first",
        isOn: $draft.recurrenceRequirePriorTerminal)
      Toggle("Pause schedule", isOn: $draft.recurrencePaused)
    }
  }

  private var recurrenceReconcileFields: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Reconcile restored recurring template").font(.headline)
      Text(
        "After restoring from an encrypted backup, verify whether any period already produced external side effects before clearing the reconcile_required fence."
      )
      .font(.callout).foregroundStyle(.orange)
      DatePicker(
        "Effective from (UTC)",
        selection: Binding(
          get: { Date(timeIntervalSince1970: TimeInterval(draft.reconcileEffectiveFromAt)) },
          set: { draft.reconcileEffectiveFromAt = Int64($0.timeIntervalSince1970) }),
        displayedComponents: [.date, .hourAndMinute])
      multiline(
        "Skip period keys (optional, comma or newline separated, e.g. daily:2026-12-02)",
        text: $draft.reconcileSkipPeriodKeys, height: 90)
    }
  }

  private func choice(_ label: String, options: [String]) -> some View {
    Picker(label, selection: $draft.choice) { ForEach(options, id: \.self) { Text($0).tag($0) } }
  }
  private func agentPicker(_ label: String, selection: Binding<String>) -> some View {
    Picker(label, selection: selection) {
      Text("Choose agent").tag("")
      ForEach(Array(model.agents.enumerated()), id: \.offset) { _, agent in
        Text(agent["name"]?.string ?? "Name not supplied").tag(agent.id ?? "")
      }
    }
  }

  private func restoreDraft() async {
    guard let binding = storageBinding else {
      failure = "Connect before writing."
      return
    }
    do {
      if let saved = try await model.privateStore.draft(key: storageKey, binding: binding) {
        guard !Task.isCancelled, !finished else { return }
        let value = try JSONDecoder().decode(SavedEditorDraft.self, from: saved.encoded())
        guard value.request.kind == request.kind, value.request.target == request.target else {
          throw CLIFailure.invalid("The saved draft belongs to a different action.")
        }
        draft = value.fields
        if request.clarification != nil {
          guard request.basis?.id == value.request.basis?.id else {
            throw CLIFailure.invalid("The saved reply belongs to a different question.")
          }
          if request.basis != value.request.basis
            || request.clarification != value.request.clarification
          {
            failure = "Review the current question before posting your saved reply."
          }
        } else {
          request.basis = value.request.basis
          model.editor?.basis = value.request.basis
          if request.kind == .taskStatus, let basis = request.basis {
            if !TaskStatusChange.availableStatuses(for: basis).contains(draft.choice) {
              draft.choice = ""
            }
            if let latest = originalBasis, latest != basis,
              (latest["revision"]?.integer ?? 0) >= (basis["revision"]?.integer ?? 0),
              !TaskStatusChange.canRefresh(from: basis, to: latest)
            {
              compared = latest
            }
          }
        }
        savedAt = Date()
      }
      guard !Task.isCancelled, !finished else { return }
      loaded = true
      model.setDraftFlusher { try await persistDraft() }
      model.setEditorCancellation { requestCancellation() }
    } catch { failure = "Cannot safely open this local draft: \(error.localizedDescription)" }
  }
  private func persistDraft() async throws {
    guard let binding = storageBinding else {
      throw CLIFailure.invalid("The draft's original local identity scope is unavailable.")
    }
    let bytes = try JSONEncoder().encode(SavedEditorDraft(request: request, fields: draft))
    let value = try JSONDecoder().decode(JSONValue.self, from: bytes)
    try await model.privateStore.saveDraft(value, key: storageKey, binding: binding)
    savedAt = Date()
  }
  private func closeKeepingDraft() async {
    saving = true
    autoSaveTask?.cancel()
    if let autoSaveTask { await autoSaveTask.value }
    do {
      try await persistDraft()
      finished = true
      dismiss()
    } catch { failure = error.localizedDescription }
    saving = false
  }
  private func submit() async {
    guard canPublish, let binding = storageBinding else { return }
    saving = true
    failure = nil
    autoSaveTask?.cancel()
    if let autoSaveTask { await autoSaveTask.value }
    do {
      try await persistDraft()
      if needsModelOptions, !draft.provider.isEmpty {
        guard let modelOptions else {
          throw CLIFailure.invalid("Read current authenticated model options before publishing.")
        }
        if usingSavedCodex, let choice = savedCodex {
          // Re-read before the older provider-only preference write, which has
          // no server-side binding. Never silently downgrade a pinned choice.
          let current = try await model.readModelOptions(modelTarget)
          guard confirmedSavedCodex, draft.provider == "codex",
            savedChoice(current, uptime: ProcessInfo.processInfo.systemUptime) == choice
          else {
            throw CLIFailure.invalid("Codex options changed. Refresh and confirm the login again.")
          }
          draft.catalogBinding = try choice.binding(model: draft.model)
        } else {
          draft.catalogBinding = try modelOptions.binding(
            for: modelComputer, provider: draft.provider, model: draft.model)
        }
      } else {
        draft.catalogBinding = nil
      }
      let mutation = try draft.mutation(for: request)
      if request.kind == .taskStatus, let task = request.basis {
        _ = try await model.performTaskStatus(mutation, reviewedTask: task, draftKey: storageKey)
      } else if request.clarification != nil {
        _ = try await model.performClarificationAnswer(
          mutation, request: request, draftKey: storageKey)
      } else {
        _ = try await model.perform(mutation, draftKey: storageKey)
      }
      finished = true
      try await model.privateStore.deleteDraft(key: storageKey, binding: binding)
      if request.kind == .signInRequest {
        model.selectedAgentID = request.target
        model.pendingAssistanceProvider = draft.provider
        model.section = .sessions
        model.showSuccess(
          "Sign-in check requested for \(model.name(for: request.target)) (\(draft.provider)). Open a sign-in terminal below to complete authentication."
        )
      } else if request.kind == .usageReset {
        model.showSuccess(
          "Reset credit usage counter for \(model.name(for: request.target)). Historical date-range records are preserved."
        )
      }
      dismiss()
    } catch let fault as CLIFailure where fault.code == "conflict" && request.kind == .taskStatus {
      failure = fault.message
      if !hasUnresolvedDraft { await compareCurrent() }
    } catch { failure = error.localizedDescription }
    saving = false
  }
  private func compareCurrent() async {
    do {
      let latest = try await model.inspectBasis(draft.mutation(for: request))
      if request.kind == .taskStatus {
        guard let latest, latest.id == request.target, latest != request.basis else { return }
        failure = nil
      }
      compared = latest
    } catch {
      failure = error.localizedDescription
    }
  }

  private func adoptStatusBasis(_ current: JSONValue) {
    guard !hasUnresolvedDraft, current.id == request.target else { return }
    if !TaskStatusChange.availableStatuses(for: current).contains(draft.choice) {
      draft.choice = ""
    }
    request.basis = current
    model.editor?.basis = current
    compared = nil
    failure = nil
  }

  private func requestCancellation() {
    guard !saving, !model.writing else { return }
    if !loaded {
      finished = true
      dismiss()
      return
    }
    if hasChanges { confirmDiscard = true } else { Task { await discardAndClose() } }
  }
  private func discardAndClose() async {
    guard let binding = storageBinding else {
      failure = "The draft's original local identity scope is unavailable."
      return
    }
    saving = true
    finished = true
    autoSaveTask?.cancel()
    if let autoSaveTask { await autoSaveTask.value }
    do {
      try await model.privateStore.deleteDraft(key: storageKey, binding: binding)
      model.setDraftFlusher(nil)
      dismiss()
    } catch {
      finished = false
      failure = "Draft could not be discarded: \(error.localizedDescription)"
    }
    saving = false
  }
}
