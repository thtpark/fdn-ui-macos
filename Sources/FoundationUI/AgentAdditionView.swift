import AppKit
import FoundationCore
import SwiftUI

struct AgentAdditionView: View {
  let model: AppModel
  @State private var draft: AgentAdditionDraft
  @State private var terminal = ProtectedTerminalSession()
  @State private var acknowledged = false
  @State private var started = false
  @State private var result: JSONValue?
  @State private var failure: String?
  @Environment(\.dismiss) private var dismiss

  init(model: AppModel, initialDraft: AgentAdditionDraft = .init()) {
    self.model = model
    _draft = State(initialValue: initialDraft)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      PageHeading(title: "Add agent") {}
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let failure { ErrorNotice(message: failure) }
          if !started {
            form
          } else {
            ProtectedSessionContent(session: terminal)
          }
          if let result {
            JSONInspector(value: result, title: "Actual retained installation and enrollment state")
            Text(
              "New agents start in AI mode by default. Provider authentication, workspace tool permission and task readiness remain separate."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      Divider()
      HStack {
        if terminal.running {
          ProgressView().controlSize(.small)
          Text(
            "Respond only in the protected terminal. Verify the SSH host key before trusting it."
          ).font(.caption)
          Spacer()
          Button("Stop adding agent", role: .destructive) { terminal.cancel() }
        } else {
          Button("Close") {
            terminal.erase()
            dismiss()
          }.keyboardShortcut(.cancelAction)
            .disabled(model.writing)
          if started {
            Button("Inspect retained result") { Task { await inspect() } }.disabled(model.writing)
            if canResetPreInstallAttempt {
              Button("Edit form & retry") {
                terminal.erase()
                result = nil
                failure = nil
                started = false
              }
              .disabled(model.writing)
            }
          }
          Spacer()
          if !started {
            Button("Install & enroll") { Task { await add() } }
              .buttonStyle(.borderedProminent)
              .disabled(!acknowledged || !model.founderAdministrationAvailable || model.preview)
          }
        }
      }
    }
    .padding(24).frame(minWidth: 760, idealWidth: 1040, minHeight: 660, idealHeight: 820)
    .interactiveDismissDisabled(terminal.running || model.writing)
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 16) {
      if model.preview {
        Text("Preview shows this form but never connects over SSH or enrolls an identity.")
          .foregroundStyle(.secondary)
      } else if !model.availableCommands.contains("agent add") {
        ErrorNotice(
          message:
            "This action requires an agent-cli with agent add/add-status support (Foundation 0.3.15 or newer). Upgrade the local CLI separately; connecting the app does not upgrade it."
        )
      }
      TextField("Agent name", text: $draft.name)
      HStack {
        TextField("IP address", text: $draft.host)
        TextField("SSH port", text: $draft.port).frame(width: 100)
      }
      TextField("Existing SSH username (not root)", text: $draft.user)
      Toggle("Connect through Foundation", isOn: $draft.viaFoundation)
        .disabled(!model.availableCommands.contains("agent add-relay"))
      Text(
        draft.viaFoundation
          ? "Foundation must be able to reach this IP and SSH port. Worker SSH authentication and host-key verification stay on this Founder computer; there is no direct-connection fallback."
          : "This IP and SSH port must be reachable directly from this Founder computer. Foundation-routed SSH requires compatible Foundation 0.3.39 CLI, server and identity proxies."
      )
      .font(.callout).foregroundStyle(.secondary)
      HStack {
        TextField("Optional SSH private-key file", text: $draft.identityFile)
        Button("Choose key...") {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = false
          panel.canChooseFiles = true
          panel.showsHiddenFiles = true
          if panel.runModal() == .OK, let url = panel.url { draft.identityFile = url.path }
        }
      }
      Text(
        "Use an existing key/SSH agent, or enter the SSH password/passphrase when the protected terminal asks. Credentials never become command arguments, drafts or saved transcripts."
      )
      .font(.callout).foregroundStyle(.secondary)
      Text(
        "The CLI checks the target OS, account, HOME and native user manager; verifies the published package matching the server; installs Foundation; generates fresh keys on that computer; registers the signed public request as Founder; and verifies its identity and runner services."
      )
      .font(.callout)
      Text(
        "Existing Foundation state is never adopted or replaced. No sudo, new OS account, desktop installation, provider installation or automatic recovery is performed. Linux needs an existing user manager; macOS needs that user's GUI login domain."
      )
      .font(.callout).foregroundStyle(.secondary)
      Toggle(
        "I authorize installation and enrollment on this computer under the specified existing OS account.",
        isOn: $acknowledged)
    }.textFieldStyle(.roundedBorder)
  }

  private func add() async {
    do {
      guard model.actor?.founder == true else {
        throw CLIFailure(code: "permission-denied", message: "Only Founder may add an agent.")
      }
      if draft.viaFoundation && !model.availableCommands.contains("agent add-relay") {
        throw CLIFailure(
          code: "prerequisite",
          message:
            "The selected CLI does not support Foundation-routed SSH. Upgrade it separately; the route will not fall back to direct SSH."
        )
      }
      let mutation = try draft.mutation()
      try mutation.validate()
      started = true
      let settings = model.settings
      let session = terminal
      let proposal = try await model.perform(mutation) { operation in
        try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
      result = proposal.result
      await model.load(ReadQuery(.agents))
    } catch {
      started = terminal.operationID != nil
      failure = error.localizedDescription
      if let id = terminal.operationID,
        let proposal = model.proposals.first(where: { $0.id == id }),
        let inspected = try? await model.inspectProtected(proposal)
      {
        result = inspected
      }
    }
  }

  private var canResetPreInstallAttempt: Bool {
    guard let result else { return false }
    let stage = result["stage"]?.string ?? ""
    let installed = result["installed"]?.boolean == true
    let enrolled = result["enrolled"]?.boolean == true
    let uncertain = result["uncertain_native_stage"]?.string ?? ""
    return stage == "created" && !installed && !enrolled && uncertain.isEmpty
  }

  private func inspect() async {
    guard let id = terminal.operationID,
      let proposal = model.proposals.first(where: { $0.id == id })
    else {
      failure = "No dispatched addition operation exists. Nothing can be retried from this form."
      return
    }
    do { result = try await model.inspectProtected(proposal) } catch {
      failure = error.localizedDescription
    }
  }
}
