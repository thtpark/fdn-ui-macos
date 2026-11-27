import FoundationCore
import FoundationMedia
import SwiftUI

private struct AssistanceConnection: Identifiable {
  let id = UUID()
  let grant: JSONValue
  let provider: String
}

private struct SharingConnection: Identifiable {
  let id = UUID()
  let target: String
  let mode: String
}

struct AssistanceWorkspace: View {
  let model: AppModel
  @State private var authorization = AssistanceAuthorization()
  @State private var screenID = ""
  @State private var failure: String?
  @State private var connection: AssistanceConnection?
  @State private var sharing: SharingConnection?
  @State private var closing: JSONValue?
  @State private var revoking: JSONValue?
  @State private var revocationReason = ""
  private let queries = [ReadQuery(.agents), ReadQuery(.grants), ReadQuery(.sessions)]
  private var target: JSONValue? { model.agents.first { $0.id == authorization.target } }
  private var screens: [JSONValue] { target?["screens"]?.array ?? [] }
  private var screen: JSONValue? { screens.first { $0.id == screenID } }
  private var grants: [JSONValue] {
    model.resource(ReadQuery(.grants)).items.filter {
      $0["active"]?.boolean == true && $0["requester_id"]?.string == model.actor?.id
        && $0["purpose"]?.string == "authentication"
        && (authorization.target.isEmpty || $0["target_id"]?.string == authorization.target)
        && (($0["provider"]?.string ?? "").isEmpty
          || $0["provider"]?.string == authorization.provider)
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: "Sharing & protected help") {}
        if model.actor?.founder == true {
          WorkspaceCard {
            SharingReview(model: model, target: model.selectedAgentID ?? "") { target, mode in
              sharing = SharingConnection(target: target, mode: mode)
            }
          }
        }
        if let failure { ErrorNotice(message: failure) }
        WorkspaceCard {
          HStack {
            Text("Agent").font(.headline)
            Picker("Agent", selection: $authorization.target) {
              Text("Choose an agent").tag("")
              ForEach(
                model.agents.filter { $0.id != model.actor?.id && $0["active"]?.boolean == true },
                id: \.id
              ) { value in Text(value["name"]?.string ?? "Agent").tag(value.id ?? "") }
            }.labelsHidden().frame(maxWidth: 350)
            Picker("Provider", selection: $authorization.provider) {
              Text("Codex").tag("codex")
              Text("Copilot").tag("copilot")
              Text("Antigravity CLI").tag("antigravity")
            }.frame(maxWidth: 240)
          }
          if model.actor?.founder == true {
            Button("Request sign-in...") {
              model.editor = EditorRequest(
                .signInRequest, target: authorization.target,
                basis: .object(["provider": .string(authorization.provider)]))
            }
            .disabled(authorization.target.isEmpty || !model.founderAgentControlsAvailable)
            Text(
              "A new request expires after 15 minutes. The agent issues a fresh sign-in handoff notice even if already signed in (to switch accounts or API keys), without starting login, inference or changing mode."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
        }
        if model.actor?.founder == true { grantForm }
        WorkspaceCard {
          Text("Your retained authentication grants").font(.headline)
          ResourceContent(state: model.resource(ReadQuery(.grants))) { _ in
            if grants.isEmpty {
              Text(
                "No matching active grant. A message or sign-in request is not assistance authorization."
              )
              .foregroundStyle(.secondary)
            }
            ForEach(grants, id: \.id) { grant in
              VStack(alignment: .leading, spacing: 10) {
                HStack {
                  Label(
                    model.name(for: grant["target_id"]?.string),
                    systemImage: grant["mode"]?.string == "vnc" ? "display" : "terminal")
                  StateBadge(text: grant["mode"]?.string ?? "unknown")
                  Spacer()
                  Button(grant["mode"]?.string == "vnc" ? "Open VNC" : "Open terminal") {
                    connection = AssistanceConnection(
                      grant: grant, provider: authorization.provider)
                  }.disabled(!model.manualAvailable || model.preview)
                  if model.actor?.founder == true {
                    Button("Revoke...") {
                      revocationReason = ""
                      revoking = grant
                    }
                    .disabled(!model.founderAdministrationAvailable)
                  }
                }
                Text(
                  "Persistent until revoked. Each explicitly opened connection lasts at most 5 minutes; reconnecting does not require another grant."
                )
                .font(.caption).foregroundStyle(.secondary)
                if grant["desktop_fallback"]?.boolean == true {
                  Label("Authorized whole-desktop capture", systemImage: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                }
                JSONInspector(
                  value: grant, title: "Exact requester, target, provider and screen scope")
              }.padding(.vertical, 8)
            }
          }
        }
        WorkspaceCard {
          Text("Current party-scoped sessions").font(.headline)
          ResourceContent(state: model.resource(ReadQuery(.sessions))) { _ in
            ForEach(model.resource(ReadQuery(.sessions)).items, id: \.id) { session in
              HStack {
                VStack(alignment: .leading) {
                  Text(model.name(for: session["target_id"]?.string)).font(.headline)
                  Text("\(session["mode"]?.string ?? "?") / \(session["state"]?.string ?? "?")")
                    .font(.caption)
                  if let expiry = session["expires_at"]?.integer {
                    Text("Expires \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted())")
                      .font(.caption)
                  }
                }
                Spacer()
                if session["requester_id"]?.string == model.actor?.id {
                  Button("Close session...") { closing = session }.disabled(!model.manualAvailable)
                }
                JSONInspector(value: session, title: "Session details")
              }
            }
          }
        }
        Text(
          "Only actual advertised screens with configured applications can use VNC. Headless workers use the terminal/device-code flow. Both viewers stay in this app; VNC uses the existing SSH/mTLS relay and an ephemeral loopback-only browser with clipboard sharing disabled."
        )
        .font(.callout).foregroundStyle(.secondary)
        if !model.manualAvailable {
          ErrorNotice(
            message:
              "Fresh authoritative manual mode is required for human administration. Founder can pause from agent details; a pause is not proof that existing work has stopped."
          )
        }
      }.padding(28).frame(maxWidth: 1250, alignment: .leading).frame(maxWidth: .infinity)
    }
    .task {
      model.activeQueries = queries
      for query in queries { await model.load(query) }
      authorization.target =
        model.selectedAgentID.flatMap { $0 == model.actor?.id ? nil : $0 } ?? ""
      if let preferred = target?["preferences"]?["provider"]?.string,
        ["codex", "copilot", "antigravity"].contains(preferred)
      {
        authorization.provider = preferred
      }
    }
    .onChange(of: authorization.target) { _, _ in
      screenID = ""
      authorization.application = ""
      authorization.desktopFallback = false
      if let preferred = target?["preferences"]?["provider"]?.string,
        ["codex", "copilot", "antigravity"].contains(preferred)
      {
        authorization.provider = preferred
      }
    }
    .onChange(of: screenID) { _, _ in
      authorization.application = ""
      authorization.desktopFallback = false
    }
    .sheet(item: $connection) { item in
      AssistanceViewer(model: model, grant: item.grant, provider: item.provider)
    }
    .sheet(item: $sharing) { item in
      SharingViewer(model: model, target: item.target, mode: item.mode)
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
        "Current live access closes on authority recheck. This grant cannot reopen; a future connection requires new explicit Founder authorization."
      )
    }
    .confirmationDialog(
      "Close this exact live session?",
      isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })
    ) {
      if let session = closing {
        Button("Close session", role: .destructive) { Task { await close(session) } }
      }
      Button("Cancel", role: .cancel) { closing = nil }
    } message: {
      Text(
        "This ends this human connection, not its persistent grant. Native cleanup may remain pending; no task, retry fence or provider authentication is reset."
      )
    }
  }

  private var grantForm: some View {
    WorkspaceCard {
      Text("Authorize a new assistance scope").font(.headline)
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
            "This agent has no advertised screen. VNC cannot be created on a headless target; use tmux or have an authorized OS operator configure a real screen/backend."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
      }
      TextField("Intentional non-secret reason", text: $authorization.reason).textFieldStyle(
        .roundedBorder)
      Text(
        "Authorizes only this enrolled requester, target, client, provider and optional screen/application. No timed expiry: the grant remains active until Founder revokes it. Opening a connection is a separate explicit action."
      )
      .font(.callout).foregroundStyle(.secondary)
      Button("Authorize assistance") { Task { await authorize() } }
        .disabled(!model.founderAdministrationAvailable || authorization.target.isEmpty)
    }
  }

  private func authorize() async {
    do {
      guard let requester = model.actor?.id else { throw CLIFailure.invalid("Connect first.") }
      var draft = authorization
      draft.screen = screen
      let proposal = try await model.perform(draft.mutation(requester: requester))
      if proposal.state == .accepted { await model.load(ReadQuery(.grants)) }
    } catch { failure = error.localizedDescription }
  }
  private func close(_ session: JSONValue) async {
    defer { closing = nil }
    do {
      _ = try await model.perform(
        Mutation(
          .sessionClose, target: session.id ?? "", body: .object(["action": .string("close")]),
          revision: session["revision"]?.integer))
      await model.load(ReadQuery(.sessions))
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
      await model.load(ReadQuery(.grants))
      await model.load(ReadQuery(.sessions))
    } catch { failure = error.localizedDescription }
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
      if started {
        ScrollView { ProtectedSessionContent(session: terminal) }
      } else {
        Text(
          "This explicitly opens the retained grant. The unattended target prepares its owned session. Enter credentials only in the terminal or protected browser; no login output is captured as structured CLI data."
        )
        Text(
          "Completing a login command or closing a viewer does not prove provider authentication. Inspect fresh diagnostics afterwards; automation mode, work-slot and task/spending fences remain independent."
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
      started = true
      let proposal = try await model.perform(mutation) { operation in
        try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
      result = proposal.result
      await model.load(ReadQuery(.sessions))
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
