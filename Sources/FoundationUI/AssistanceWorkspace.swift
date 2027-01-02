import FoundationCore
import FoundationMedia
import SwiftUI

private struct AssistanceConnection: Identifiable {
  let id = UUID()
  let grant: JSONValue
  let provider: String
  var autoConnect = false
}

private struct WorkerSSHLoginRequest: Identifiable {
  let id = UUID()
  let agentID: String
  let additionProposal: Proposal
  let provider: String
}

struct AssistanceAgentPane: View {
  let model: AppModel
  let targetID: String
  @Binding var tab: AssistanceTab
  let sessions: [JSONValue]
  let permissions: [JSONValue]
  @State private var authorization = AssistanceAuthorization()
  @State private var screenID = ""
  @State private var failure: String?
  @State private var connection: AssistanceConnection?
  @State private var sshLogin: WorkerSSHLoginRequest?
  @State private var closing: JSONValue?
  @State private var revoking: JSONValue?
  @State private var revocationReason = ""
  @State private var reviewing = false
  @State private var catalogRevision = 0
  @State private var creatingRoom = false
  @State private var reviewingHelp = false
  @State private var authorizing = false

  private var target: JSONValue? { model.agents.first { $0.id == targetID } }
  private var permittedTarget: Bool {
    targetID != model.actor?.id && target?["active"]?.boolean == true
  }
  private var founder: Bool { model.actor?.founder == true }
  private var screens: [JSONValue] { target?["screens"]?.array ?? [] }
  private var screen: JSONValue? { screens.first { $0.id == screenID } }
  private var grants: [JSONValue] {
    permissions.filter { SessionRoster.matches($0, provider: authorization.provider) }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: "desktopcomputer").font(.title3).foregroundStyle(Color.foundationAccent)
        Text(model.name(for: targetID)).font(.headline).lineLimit(1)
        Spacer()
        if permittedTarget { messageButton }
      }.padding(.horizontal, 22).padding(.vertical, 15).background(.background)
      Divider()
      Picker("Session tools", selection: $tab) {
        ForEach(AssistanceTab.allCases, id: \.self) { section in
          Text(section.rawValue).tag(section)
        }
      }
      .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 430)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.top, 18)
      .accessibilityIdentifier("session-tools")
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let failure { ErrorNotice(message: failure) }
          switch tab {
          case .live: live
          case .signIn: signIn
          case .access: access
          }
        }
        .frame(maxWidth: 770, alignment: .leading)
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
      }.id(tab)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: model.pendingAssistanceProvider, initial: true) { _, requested in
      guard authorization.target.isEmpty || requested != nil else { return }
      let choice = requested ?? target?["preferences"]?["provider"]?.string ?? "codex"
      authorization = AssistanceAuthorization(target: targetID)
      authorization.provider =
        ["codex", "copilot", "antigravity"].contains(choice) ? choice : "codex"
      if requested != nil {
        tab = .signIn
        model.pendingAssistanceProvider = nil
      }
    }
    .onChange(of: screenID) { _, _ in
      authorization.application = ""
      authorization.desktopFallback = false
    }
    .onChange(of: authorization.provider) { _, _ in
      reviewing = false
      failure = nil
      authorization.reason = ""
      authorization.application = ""
      authorization.desktopFallback = false
      screenID = ""
    }
    .sheet(item: $connection, onDismiss: { catalogRevision += 1 }) { item in
      AssistanceViewer(
        model: model, grant: item.grant, provider: item.provider, autoConnect: item.autoConnect)
    }
    .sheet(item: $sshLogin, onDismiss: { catalogRevision += 1 }) { req in
      WorkerSSHProviderSignInSheet(model: model, request: req)
    }
    .alert(
      "Revoke this persistent assistance grant?",
      isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
    ) {
      TextField("Non-secret revocation reason", text: $revocationReason)
      Button("Revoke grant", role: .destructive) {
        if let grant = revoking { Task { await revoke(grant) } }
      }.disabled(revocationReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("Cancel", role: .cancel) { revoking = nil }
    } message: {
      Text(
        "Live access closes on the next permission check. Future connections require new authorization."
      )
    }
    .confirmationDialog(
      "Close this exact live session?",
      isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })
    ) {
      if let session = closing,
        let id = session.id,
        let current = liveSession(matching: id),
        Self.canDisconnect(current, model: model)
      {
        Button("Close session", role: .destructive) { Task { await close(current) } }
      }
      Button("Cancel", role: .cancel) { closing = nil }
    } message: {
      Text(
        "Closing disconnects this session. Any persistent permission stays active. Native cleanup may still be pending."
      )
    }
    .onChange(of: sessions) { _, _ in
      dismissRetiredClosingCandidateIfNeeded()
    }
    .onChange(of: model.resource(.init(.sharingSessions, id: targetID)).items) { _, _ in
      dismissRetiredClosingCandidateIfNeeded()
    }
  }

  private var messageButton: some View {
    let direct = RoomRecord.directRoomID(model.actor?.id ?? "", targetID)
    let inConversation =
      model.selectedRoomID == direct
      || (model.selectedMessageID.flatMap {
        id in
        let item =
          model.resource(.init(.message, id: id)).value
          ?? model.resource(model.inboxQuery).items.first { $0.id == id }
        return MessageConversation.otherParty(item, actorID: model.actor?.id)
      } == targetID && model.selectedRoomID == nil)
    let exists = model.resource(.init(.rooms)).items.contains { $0.id == direct }
    return Button {
      if inConversation {
        model.section = .messages
      } else if exists {
        model.selectedMessageID = nil
        model.selectedRoomID = direct
        model.section = .messages
      } else {
        creatingRoom = true
        Task {
          defer { creatingRoom = false }
          do { _ = try await model.openDirectRoom(with: targetID) } catch {
            failure = error.localizedDescription
          }
        }
      }
    } label: {
      if creatingRoom {
        ProgressView().controlSize(.small)
      } else {
        Label(
          inConversation ? "Back to message" : "Message",
          systemImage: inConversation ? "chevron.left" : "bubble.left")
      }
    }.disabled(creatingRoom || (!inConversation && !exists && !model.manualAvailable))
  }

  private var pendingSignIn: HumanHelp? {
    let inbox = model.resource(model.inboxQuery)
    guard let captured = inbox.capturedAt else { return nil }
    for message in inbox.items where message["sender_id"]?.string == targetID {
      guard message["recipient_id"]?.string == model.actor?.id,
        let request = try? HumanHelp(message: message, capturedAt: captured),
        request.purpose == "authentication", request.live()
      else { continue }
      return request
    }
    return nil
  }

  @ViewBuilder private var live: some View {
    let sharingIDs = Set(
      model.resource(.init(.sharingSessions, id: targetID)).items.compactMap(\.id))
    let others = sessions.filter { session in
      !(founder && permittedTarget && sharingIDs.contains(session.id ?? ""))
    }
    if founder && permittedTarget, let request = pendingSignIn {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        if request.live(at: context.date) {
          WorkspaceCard {
            HStack {
              VStack(alignment: .leading, spacing: 5) {
                Label("Sign-in requested", systemImage: "key").font(.headline)
                Text(
                  [
                    providerDisplayName(request.provider),
                    request.mode == "vnc" ? "Protected screen" : "Protected terminal",
                  ]
                  .filter { !$0.isEmpty }.joined(separator: " · ")
                )
                .foregroundStyle(.secondary)
              }
              Spacer()
              if reviewingHelp { ProgressView().controlSize(.small) }
              Button("Review sign-in…") {
                reviewingHelp = true
                Task {
                  defer { reviewingHelp = false }
                  await model.beginHumanHelp(request.message)
                }
              }.buttonStyle(.borderedProminent)
                .disabled(reviewingHelp || !model.manualAvailable || model.preview)
            }
          }
        }
      }
    }
    if let error = model.resource(.init(.sessions)).failure { ErrorNotice(message: error) }
    if !others.isEmpty {
      WorkspaceCard {
        Text("Current sessions").font(.headline)
        ForEach(others, id: \.id) { session in
          let sid = (session.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let effectiveState = SharingSessionPolicy.effectiveState(of: session)
          let retired = SharingSessionPolicy.isRetired(session, treatEmptyStateAsRetired: true)
          HStack {
            let mode = session["mode"]?.string == "vnc" ? "Screen" : "Terminal"
            Label(mode, systemImage: mode == "Screen" ? "display" : "terminal")
            Text(session["provider"]?.string ?? session["purpose"]?.string ?? "").foregroundStyle(
              .secondary)
            StateBadge(text: effectiveState.isEmpty ? "unknown" : effectiveState)
            Spacer()
            if Self.showsDisconnectButton(for: session, actorID: model.actor?.id) {
              Button("Disconnect…") { beginClosing(session) }
                .disabled(!Self.canDisconnect(session, model: model))
                .accessibilityIdentifier(
                  sid.isEmpty
                    ? "assistance-session-disconnect"
                    : "assistance-session-disconnect-\(sid)")
            }
          }
          if let expiry = session["expires_at"]?.integer {
            Text(
              expiry > 0
                ? "\(effectiveState == "expired" ? "Expired" : "Expires") \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted())"
                : ((session["grant_id"]?.string ?? "").isEmpty
                  ? "Until closed or revoked" : "Expired")
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          if retired {
            Text(
              SharingSessionPolicy.retiredExplanation(
                for: effectiveState.isEmpty ? "unknown" : effectiveState)
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          JSONInspector(value: session, title: "Session details")
        }
      }
    }
    if founder && permittedTarget {
      WorkspaceCard {
        SharingReview(
          model: model, target: targetID, section: .live, closeSession: { beginClosing($0) }
        ) { agent, mode in
          SharingWindowPresenter.shared.present(model: model, target: agent, mode: mode)
        }
      }
    } else if others.isEmpty {
      Text("No live sessions.").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var signIn: some View {
    if permittedTarget {
      WorkspaceCard {
        HStack {
          Text("Provider sign-in").font(.headline)
          Spacer()
          Picker("Provider", selection: $authorization.provider) {
            Text("Codex").tag("codex")
            Text("Copilot").tag("copilot")
            Text("Antigravity CLI").tag("antigravity")
          }.labelsHidden().frame(maxWidth: 180).disabled(model.writing)
        }
        if founder {
          SessionCatalog(model: model, target: targetID, provider: authorization.provider)
            .id(catalogRevision)
          Button("Request sign-in check…") {
            model.editor = EditorRequest(
              .signInRequest, target: targetID,
              basis: .object(["provider": .string(authorization.provider)]))
          }.disabled(!model.founderAgentControlsAvailable)
          if let ssh = directSSHAdditionProposal(for: targetID) {
            DisclosureGroup("Local network setup") {
              Button("Install & sign in via SSH…") {
                sshLogin = WorkerSSHLoginRequest(
                  agentID: targetID, additionProposal: ssh, provider: authorization.provider)
              }.disabled(model.writing || model.preview)
            }
          }
        }
      }
      WorkspaceCard {
        Text("Protected connections").font(.headline)
        if !model.manualAvailable && !model.writing {
          Text("Connecting requires a current manual-mode session.").foregroundStyle(.secondary)
        }
        if let failure = model.resource(.init(.grants)).failure {
          ErrorNotice(message: failure)
        } else if model.resource(.init(.grants)).value == nil {
          ProgressView("Checking permissions…").controlSize(.small)
        } else {
          if grants.isEmpty {
            Text("No sign-in permission for this provider.").foregroundStyle(.secondary)
          }
          ForEach(grants, id: \.id) { grant in grantRow(grant, opening: true) }
          if founder {
            DisclosureGroup("Review new access", isExpanded: $reviewing) {
              grantForm.padding(.top, 12).disabled(model.writing)
            }.accessibilityIdentifier("review-assistance-access")
          }
        }
      }
    } else {
      Text("Select an active agent to sign in.").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var access: some View {
    if founder {
      WorkspaceCard {
        Text("Founder viewing").font(.headline)
        Label("View selected resources without a time limit", systemImage: "eye")
        Text("Taking control requires a separate handoff.").font(.callout).foregroundStyle(
          .secondary)
      }
    }
    WorkspaceCard {
      Text("Sign-in permissions").font(.headline)
      ResourceContent(state: model.resource(.init(.grants))) { _ in
        if permissions.isEmpty {
          Text("No active sign-in permissions.").foregroundStyle(.secondary)
        }
        ForEach(permissions, id: \.id) { grant in grantRow(grant, opening: false) }
      }
    }
    if founder && permittedTarget {
      WorkspaceCard {
        SharingReview(model: model, target: targetID, section: .access) { _, _ in }
      }
    }
  }

  private func grantRow(_ grant: JSONValue, opening: Bool) -> some View {
    let screen = grant["mode"]?.string == "vnc"
    let bound = grant["provider"]?.string ?? ""
    let label = bound.isEmpty ? "Any supported provider" : providerDisplayName(bound)
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(label, systemImage: screen ? "display" : "terminal").fontWeight(.medium)
        Spacer()
        if opening {
          Button(screen ? "Open screen" : "Open protected terminal") {
            connection = AssistanceConnection(
              grant: grant, provider: authorization.provider, autoConnect: true)
          }.buttonStyle(.borderedProminent).disabled(!model.manualAvailable || model.preview)
        } else if founder {
          Button("Revoke…") {
            revocationReason = ""
            revoking = grant
          }
          .disabled(!model.founderAdministrationAvailable)
        }
      }
      if let project = grant["project_id"]?.string, !project.isEmpty {
        Text("Project · " + model.name(for: project))
      }
      if screen {
        Text(
          [grant["screen_id"]?.string, grant["application_id"]?.string].compactMap { $0 }.joined(
            separator: " · "))
        if grant["desktop_fallback"]?.boolean == true {
          Label("Whole-desktop capture authorized", systemImage: "exclamationmark.shield")
            .foregroundStyle(.orange)
        }
      }
      Text("Access until revoked · 5 minutes per connection").font(.caption).foregroundStyle(
        .secondary)
      JSONInspector(value: grant, title: "Permission details")
    }.padding(.vertical, 4)
  }

  private var grantForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("\(model.name(for: targetID)) · \(providerDisplayName(authorization.provider))")
        .fontWeight(.medium)
      Picker("Client", selection: $authorization.mode) {
        Text("Built-in terminal (tmux)").tag("tmux")
        Text("Built-in VNC").tag("vnc")
      }.pickerStyle(.segmented)
      if authorization.mode == "vnc" {
        Picker("Advertised screen", selection: $screenID) {
          Text("Choose a real screen").tag("")
          ForEach(screens, id: \.id) { value in
            Text(value["name"]?.string ?? value.id ?? "Screen").tag(value.id ?? "")
          }
        }
        Picker("Configured application", selection: $authorization.application) {
          Text("Choose an application").tag("")
          ForEach(screen?["applications"]?.array?.compactMap(\.string) ?? [], id: \.self) { app in
            Text(app).tag(app)
          }
        }
        if screen?["scope"]?.string == "desktop" {
          Toggle(
            "Explicitly authorize whole-desktop fallback for this screen",
            isOn: $authorization.desktopFallback)
        }
        if screens.isEmpty {
          Text(
            "This agent has no advertised screen. VNC cannot be created on a headless target. Use tmux or have an authorized OS operator configure a real screen/backend."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
      }
      TextField("Intentional non-secret reason", text: $authorization.reason).textFieldStyle(
        .roundedBorder)
      Text(
        "Authorization lasts until revoked. Open each 5-minute connection separately."
      )
      .font(.callout).foregroundStyle(.secondary)
      Button {
        authorizing = true
        Task {
          defer { authorizing = false }
          await authorize()
        }
      } label: {
        if authorizing {
          HStack {
            ProgressView().controlSize(.small)
            Text("Authorizing…")
          }
        } else {
          Text("Authorize access")
        }
      }
      .buttonStyle(.borderedProminent)
      .disabled(
        authorizing || !model.founderAdministrationAvailable || authorization.target != targetID
          || model.preview
          || authorization.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          || (authorization.mode == "vnc"
            && (screen == nil || authorization.application.isEmpty
              || (screen?["scope"]?.string == "desktop" && !authorization.desktopFallback)))
      )
    }
  }

  private func authorize() async {
    do {
      guard let requester = model.actor?.id else { throw CLIFailure.invalid("Connect first.") }
      var draft = authorization
      draft.screen = screen
      let proposal = try await model.perform(draft.mutation(requester: requester))
      if proposal.state == .accepted {
        reviewing = false
        authorization.reason = ""
      }
    } catch { failure = error.localizedDescription }
  }

  private func providerDisplayName(_ id: String) -> String {
    switch id {
    case "antigravity": "Antigravity CLI"
    case "copilot": "GitHub Copilot"
    case "codex": "OpenAI Codex"
    default: id
    }
  }

  private func directSSHAdditionProposal(for agentID: String) -> Proposal? {
    guard !agentID.isEmpty else { return nil }
    return model.proposals.first { proposal in
      guard proposal.mutation.kind == .agentAdd,
        proposal.state == .accepted,
        proposal.result?["identity"]?["agent_id"]?.string == agentID
      else { return false }
      let draft = AgentAdditionDraft.from(mutation: proposal.mutation)
      return !draft.host.isEmpty && !draft.user.isEmpty && !draft.viaFoundation
    }
  }

  static func showsDisconnectButton(for session: JSONValue, actorID: String?) -> Bool {
    let requester = (session["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let actor = (actorID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return !actor.isEmpty && requester == actor
      && !SharingSessionPolicy.isRetired(session, treatEmptyStateAsRetired: true)
  }

  static func canDisconnect(_ session: JSONValue, model: AppModel) -> Bool {
    guard showsDisconnectButton(for: session, actorID: model.actor?.id), !model.writing else {
      return false
    }
    let isFounder = model.actor?.founder == true
    return model.manualAvailable || (isFounder && session["purpose"]?.string == "sharing")
  }

  private func liveSession(matching id: String) -> JSONValue? {
    let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let sharingResource = model.resource(.init(.sharingSessions, id: targetID))
    if let found = sharingResource.items.first(where: {
      ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
    }) {
      return found
    }
    let allSessionsResource = model.resource(.init(.sessions))
    if let found = allSessionsResource.items.first(where: {
      ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
    }) {
      return found
    }
    if let found = sessions.first(where: {
      ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
    }) {
      return found
    }
    if sharingResource.value != nil || allSessionsResource.value != nil {
      return nil
    }
    return nil
  }

  private func beginClosing(_ session: JSONValue) {
    guard let id = session.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return
    }
    let current = liveSession(matching: id) ?? session
    guard Self.canDisconnect(current, model: model) else { return }
    failure = nil
    closing = current
  }

  private func dismissRetiredClosingCandidateIfNeeded() {
    guard let candidate = closing else { return }
    guard let id = candidate.id,
      let current = liveSession(matching: id),
      Self.showsDisconnectButton(for: current, actorID: model.actor?.id)
    else {
      closing = nil
      return
    }
    closing = current
  }

  private func close(_ session: JSONValue) async {
    defer { closing = nil }
    guard let id = session.id,
      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let current = liveSession(matching: id),
      Self.canDisconnect(current, model: model)
    else {
      return
    }
    do {
      _ = try await model.perform(
        Mutation(
          .sessionClose, target: id, body: .object(["action": .string("close")]),
          revision: current["revision"]?.integer))
    } catch { failure = error.localizedDescription }
  }
  private func revoke(_ grant: JSONValue) async {
    defer { revoking = nil }
    do {
      _ = try await model.perform(
        Mutation(
          .assistanceRevoke, target: grant.id ?? "",
          body: .object(["reason": .string(revocationReason)]), revision: grant["revision"]?.integer
        ))
    } catch { failure = error.localizedDescription }
  }
}

private struct WorkerSSHProviderSignInSheet: View {
  let model: AppModel
  let request: WorkerSSHLoginRequest
  @State private var terminal = ProtectedTerminalSession()
  @State private var failure: String?
  @State private var completed = false
  @Environment(\.dismiss) private var dismiss

  private var agentName: String { model.name(for: request.agentID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageHeading(
        title: "Install & sign in \(request.provider) on \(agentName)",
        subtitle: "Protected SSH terminal — credentials are never stored in app drafts or logs"
      ) {}
      if let failure { ErrorNotice(message: failure) }
      if completed {
        WorkspaceCard {
          HStack {
            Label(
              "\(request.provider) setup finished on \(agentName). Check the latest model options.",
              systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
            Spacer()
            Button("Set provider & model defaults...") {
              let basis = model.agents.first { $0.id == request.agentID }
              dismiss()
              model.editor = EditorRequest(.preferences, target: request.agentID, basis: basis)
            }
            .buttonStyle(.borderedProminent)
          }
        }
      }
      ScrollView {
        ProtectedSessionContent(session: terminal)
      }
      Divider()
      HStack {
        if terminal.running {
          ProgressView().controlSize(.small)
          if request.provider == "codex" {
            Text(LocalProviderTerminalRequest.codexLoginHelp).font(.caption)
          } else if request.provider == "antigravity" {
            Text("After SSH connects, choose 1 for GEMINI_API_KEY or 2 for Google OAuth.")
              .font(.caption)
          } else {
            Text("After SSH connects, follow the device sign-in instructions.").font(.caption)
          }
          Spacer()
          Button("Stop", role: .destructive) { terminal.cancel() }
        } else {
          Button("Close") {
            terminal.erase()
            dismiss()
          }
          .keyboardShortcut(.cancelAction)
          if !completed {
            Button("Retry") { Task { await start() } }
          }
          Spacer()
          if completed {
            Button("Done") {
              terminal.erase()
              dismiss()
            }
            .buttonStyle(.borderedProminent)
          }
        }
      }
    }
    .padding(24)
    .frame(minWidth: 760, idealWidth: 960, minHeight: 540, idealHeight: 680)
    .interactiveDismissDisabled(terminal.running)
    .task { await start() }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  private func start() async {
    failure = nil
    completed = false
    terminal.erase()
    do {
      try await terminal.runRemoteWorkerProviderLogin(
        additionProposal: request.additionProposal, provider: request.provider)
      completed = true
      await model.load(ReadQuery(.agents))
      model.showSuccess(
        "\(request.provider) setup finished on \(agentName). Check the latest model options."
      )
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }
}

struct AssistanceViewer: View {
  let model: AppModel
  let grant: JSONValue
  let provider: String
  var helpMessageID: String?
  var autoConnect = false
  @State private var terminal = ProtectedTerminalSession()
  @State private var started = false
  @State private var failure: String?
  @State private var result: JSONValue?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageHeading(
        title: grant["mode"]?.string == "vnc" ? "Protected VNC" : "Protected terminal",
        subtitle:
          "\(model.name(for: grant["target_id"]?.string)) / \(grant["purpose"]?.string ?? "assistance") / 5-minute connection"
      ) {}
      if let failure { ErrorNotice(message: failure) }
      if grant["desktop_fallback"]?.boolean == true {
        Label(
          "Whole-desktop capture was explicitly authorized for this grant.",
          systemImage: "exclamationmark.shield"
        ).foregroundStyle(.orange)
      }
      if provider == "codex", grant["mode"]?.string == "tmux" {
        Text(LocalProviderTerminalRequest.codexLoginHelp)
          .font(.callout).foregroundStyle(.secondary)
      }
      if started {
        ScrollView { ProtectedSessionContent(session: terminal) }
      } else {
        Text(
          "This explicitly opens the retained grant. The unattended target prepares its owned session. Enter credentials only in the terminal or protected browser. No login output is captured as structured CLI data."
        )
        Text(
          "Completing a login command or closing a viewer does not prove provider authentication. Inspect fresh diagnostics afterwards. Automation mode, work-slot and task/spending fences remain independent."
        )
        .foregroundStyle(.secondary)
        Spacer()
      }
      if let result {
        JSONInspector(value: result, title: "Observed session closure (not proof of sign-in)")
      }
      Divider()
      HStack {
        if terminal.running {
          Spacer()
          Button("Disconnect") { terminal.disconnect() }
        } else {
          Button("Close") {
            terminal.erase()
            dismiss()
          }.disabled(model.writing)
          if started {
            Button("Inspect retained session") { Task { await inspect() } }.disabled(model.writing)
          }
          Spacer()
          if !started {
            Button("Connect") { Task { await open() } }.buttonStyle(.borderedProminent)
              .disabled(!model.manualAvailable || model.preview)
          }
        }
      }
    }
    .padding(24).frame(minWidth: 850, idealWidth: 1150, minHeight: 650, idealHeight: 850)
    .interactiveDismissDisabled(terminal.running || model.writing)
    .task { if autoConnect && !started { await open() } }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  private func open() async {
    do {
      var body: [String: JSONValue] = [
        "provider": .string(
          grant["provider"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? provider),
        "mode": grant["mode"] ?? .string(""),
        "purpose": grant["purpose"] ?? .string("authentication"),
      ]
      if let helpMessageID { body["help_message_id"] = .string(helpMessageID) }
      if grant["mode"]?.string == "vnc" {
        guard let assets = Bundle.main.url(forResource: "noVNC", withExtension: nil),
          FileManager.default.fileExists(atPath: assets.appendingPathComponent("core/rfb.js").path)
        else {
          throw CLIFailure(
            code: "prerequisite",
            message:
              "The built app has no bundled trusted VNC assets. Rebuild the app with its pinned viewer dependencies."
          )
        }
        body["assets_dir"] = .string(assets.path)
      }
      let mutation = Mutation(.assistanceOpen, target: grant.id ?? "", body: .object(body))
      let settings = model.settings
      let session = terminal
      if grant["mode"]?.string == "tmux" { session.terminal.prepareForRemoteTerminal() }
      started = true
      let proposal = try await model.perform(mutation) { operation in
        try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
      result = proposal.result
    } catch {
      started = terminal.operationID != nil
      failure = error.localizedDescription
    }
  }
  private func inspect() async {
    guard let id = terminal.operationID,
      let proposal = model.proposals.first(where: { $0.id == id })
    else {
      failure = "No assistance operation was dispatched."
      return
    }
    do { result = try await model.inspectProtected(proposal) } catch {
      failure = error.localizedDescription
    }
  }
}
