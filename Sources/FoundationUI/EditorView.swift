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
      && (model.manualAvailable
        || (request.kind == .messageRead && model.messageReadAvailable)
        || (request.kind == .mode && draft.choice == "manual" && model.actor?.founder == true))
      && (!needsEffectAcknowledgement || acknowledgedEffects)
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
          Text(request.kind.title).font(.title2.weight(.semibold))
          Text(
            request.kind == .knowledge
              ? "Private to this computer" : "Explicit human action through the local CLI"
          )
          .font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        StateBadge(text: "Draft")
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
          if !model.manualAvailable && request.kind != .mode && request.kind != .messageRead {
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
          if needsReason { field("Intentional non-secret reason", text: $draft.reason) }
          if let revision = request.basis?["revision"]?.integer {
            Text(
              "Based on revision \(revision). A stale revision conflicts; it is never silently replaced."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          if needsEffectAcknowledgement {
            Toggle(
              "I reviewed the exact context and understand the effects described above.",
              isOn: $acknowledgedEffects)
          }
          if let basis = request.basis {
            JSONInspector(value: basis, title: "Original reviewed context and basis revision")
          }
          if failure != nil {
            Button("Inspect current record without changing this proposal") {
              Task { await compareCurrent() }
            }
          }
          if let compared {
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
          Text(
            "No offline sending or automatic write retries. An interrupted action retains its exact operation and input for explicit reconciliation."
          )
          .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
      }.disabled(!loaded || saving || model.writing)
      Divider()
      HStack(spacing: 14) {
        if saving || model.writing { ProgressView().controlSize(.small) }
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
        Button("Publish / apply") {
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
    .confirmationDialog("Explicitly clear this shared document?", isPresented: $confirmClear) {
      Button("Publish empty content", role: .destructive) { Task { await submit() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "This publishes content: \"\" at the reviewed revision. It is not a missing or null field.")
    }
  }

  @ViewBuilder private var fields: some View {
    switch request.kind {
    case .signInRequest:
      Text("Request a fresh sign-in check for \(model.name(for: request.target))").font(.headline)
      Picker("Provider", selection: $draft.provider) {
        Text("Codex").tag("codex")
        Text("Copilot").tag("copilot")
      }
      Picker("Project scope", selection: $draft.project) {
        Text("No project (Founder bootstrap)").tag("")
        ForEach(model.projects.compactMap(\.id), id: \.self) { id in
          Text(model.name(for: id)).tag(id)
        }
      }
      Text(
        "Founder-only protected request, valid for 15 minutes. This asks the unattended target to check authentication; it does not start login, inference, change mode or renew a grant. Open authorized assistance separately in Sessions & assistance."
      ).font(.callout).foregroundStyle(.secondary)
    case .message, .reply: messageFields
    case .messageRead:
      Text(
        "Explicitly assert that you finished reading this message. Selection, delivery, a reply and disposition do not set read_at. This does not mark it handled or approve a task."
      )
    case .messageReceipt:
      choice(
        "Disposition",
        options: ["handled", "deferred", "stale"]
          + (request.basis?["state"]?.string == "deferred" ? ["pending"] : []))
      Text("This changes disposition, not the explicit read receipt or task approval.")
        .foregroundStyle(.secondary)
    case .requestReport:
      choice(
        "Actual request state",
        options: ["accepted", "deferred", "declined", "executing", "completed", "failed"])
      Text(
        "Report only actual evidence. This form starts no tools, inference, task execution or external action."
      ).foregroundStyle(.orange)
    case .taskCreate, .taskEdit: taskFields
    case .taskAssign:
      agentPicker("Assignee", selection: $draft.assignee)
      providerFields
    case .taskProvider: providerFields
    case .taskWorkspace:
      field("Existing opaque authorized local workspace reference", text: $draft.body)
      Text(
        "Assignment does not grant tool permission. Only the assignee may bind its existing authorized reference."
      ).foregroundStyle(.secondary)
    case .taskStatus:
      choice(
        "Ordinary next status",
        options: EditorDraft.ordinaryStatuses(from: request.basis?["status"]?.string ?? ""))
      Text(
        "In-progress, completed and done require their dedicated controller/result/verification operations."
      ).foregroundStyle(.secondary)
    case .taskApprove:
      Text(
        "Approve only this exact specification after reviewing instructions, acceptance criteria, current discussion, assignment/workspace, provider, blockers and policy. The server rechecks readiness and current authority."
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
      multiline(
        request.kind == .worklog
          ? "Intentional shared summary (no raw terminal transcript)" : "Shared comment body",
        text: $draft.body)
      Text(
        "Mentions use @{Name} or @{AGENT_ID}. Unknown/ambiguous names are resolved or rejected by the CLI, not guessed by the UI. A comment is not approval."
      )
      .font(.caption).foregroundStyle(.secondary)
      if request.kind == .commentEdit {
        Text("Creator-only edit with the exact body revision.").foregroundStyle(.secondary)
      }
      if let parent = request.basis?["task_id"]?.string, parent == request.target {
        Text("Reply to entry \(request.basis?.id ?? "unknown").").font(.caption).foregroundStyle(
          .secondary)
      }
    case .note: noteFields
    case .publicationCreate, .publicationEdit:
      field("Publication title", text: $draft.title)
      if request.kind == .publicationCreate {
        Picker(
          "Kind",
          selection: Binding(
            get: { draft.publicationKind ?? "diary" }, set: { draft.publicationKind = $0 })
        ) {
          ForEach(["file", "diary", "skill", "idea"], id: \.self) { Text($0.capitalized).tag($0) }
        }
        Picker(
          "Metadata scope (all contents remain team-readable)",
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
      multiline("Deliberate team-readable Markdown", text: $draft.body, height: 280)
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
        "Publication is explicit. Shared skills are not automatically installed; references are not fetched; private local knowledge remains independent."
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
      field("Concise non-secret team-visible status", text: $draft.body)
      Text(
        "\(draft.body.unicodeScalars.count) / 160 Unicode characters. One line. Explicit empty text restores automatic activity. Never include private paths, messages or credentials."
      ).font(.caption).foregroundStyle(.secondary)
    case .mode:
      choice("Authoritative target mode", options: ["manual", "ai"])
      Text(
        "Only Founder may pause/resume. This is agent-wide across enrolled Founder devices, not a local UI edit switch. Pausing changes no identity, task approval or retry authority and is not proof that native work stopped. Resuming can allow already-approved AI work."
      )
      .foregroundStyle(.orange)
    case .preferences:
      providerFields
      Text(
        "Changes configured reply preferences, not another agent's required execution provider/model. This local command has no server replay receipt."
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
    }
  }

  private var messageFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      agentPicker("Recipient", selection: $draft.recipient).disabled(request.kind == .reply)
      multiline("Private message", text: $draft.body)
      HStack {
        Toggle("Urgent", isOn: $draft.urgent)
        Toggle("Request a response", isOn: $draft.responseRequested)
      }
      Text(
        "A response is requested by default. In AI mode, the recipient's AI generates the reply under its authentication, work-slot and safety gates. In manual mode, a human replies. Turn this off when no response is needed; it grants no task approval or external permission."
      )
      .font(.caption).foregroundStyle(.secondary)
      Text("\(draft.body.utf8.count) / 32,768 UTF-8 bytes").font(.caption).foregroundStyle(
        .secondary)
    }
  }
  private var taskFields: some View {
    VStack(alignment: .leading, spacing: 20) {
      if request.kind == .taskCreate {
        Picker("Project", selection: $draft.project) {
          Text("Choose project").tag("")
          ForEach(Array(model.projects.enumerated()), id: \.offset) { _, project in
            Text(project["name"]?.string ?? "Unknown name").tag(project.id ?? "")
          }
        }
      }
      field("Title (up to 512 UTF-8 bytes)", text: $draft.title)
      multiline("Complete instructions", text: $draft.description)
      multiline("Measurable acceptance criteria", text: $draft.criteria)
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
          "Execution-affecting edits invalidate prior approval. Review all current fields before publishing; the UI never synthesizes protected task state."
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
      multiline("Complete Markdown document", text: $draft.body, height: 280)
      Text(
        "\(draft.body.utf8.count) / 65,536 UTF-8 bytes. Explicit empty content clears the document. References are not fetched."
      ).font(.caption).foregroundStyle(.secondary)
      Text(
        "Applies to the next new invocation. Does not approve tasks, cancel pinned calls, alter mode or reset retry/recovery fences."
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
      Picker("Provider", selection: $draft.provider) {
        Text("Copilot").tag("copilot")
        Text("Codex").tag("codex")
      }
      field("Explicit model (empty leaves provider selection)", text: $draft.model)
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
    [
      .taskEdit, .taskAssign, .taskProvider, .taskWorkspace, .taskStatus, .taskApprove, .taskVerify,
      .taskStop, .taskWithdraw, .taskArchive, .note, .projectEdit, .mode, .requestReport,
      .signInRequest,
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
        request.basis = value.request.basis
        model.editor?.basis = value.request.basis
        draft = value.fields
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
      let mutation = try draft.mutation(for: request)
      _ = try await model.perform(mutation, draftKey: storageKey)
      finished = true
      try await model.privateStore.deleteDraft(key: storageKey, binding: binding)
      dismiss()
    } catch { failure = error.localizedDescription }
    saving = false
  }
  private func compareCurrent() async {
    do { compared = try await model.inspectBasis(draft.mutation(for: request)) } catch {
      failure = error.localizedDescription
    }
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
