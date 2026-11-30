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
  @State private var pendingAdditionStatus: [String: JSONValue] = [:]
  @Environment(\.dismiss) private var dismiss

  init(model: AppModel, initialDraft: AgentAdditionDraft = .init()) {
    self.model = model
    _draft = State(initialValue: initialDraft)
  }

  private var unresolvedAdditionProposal: Proposal? {
    model.proposals.first {
      $0.mutation.kind == .agentAdd && [.prepared, .sending, .uncertain].contains($0.state)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      PageHeading(title: "Add agent") {}
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let failure { ErrorNotice(message: failure) }
          if !started, let unresolved = unresolvedAdditionProposal {
            unresolvedBanner(unresolved)
          } else if !started, let prior = priorInstalledUnenrolledTarget {
            WorkspaceCard {
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text("Interrupted ~/.foundation directory may still exist on \(draft.host)")
                    .font(.subheadline.weight(.semibold))
                  Text(
                    "If you have not removed /Users/\(draft.user)/.foundation from the earlier interrupted run (\(prior.proposal.id)), click Remove first so pre-installation succeeds."
                  )
                  .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove aborted ~/.foundation") {
                  Task { await cleanUpPriorAndReset(prior.proposal, statusData: prior.status) }
                }
                .disabled(model.writing || model.preview)
              }
            }
          }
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
            "Respond only in the protected terminal. You will only be asked for the SSH password once."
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
              if let prior = priorInstalledUnenrolledTarget {
                Button("Remove aborted ~/.foundation & retry") {
                  Task { await cleanUpPriorAndReset(prior.proposal, statusData: prior.status) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.writing)
              }
              Button("Edit form & retry") {
                terminal.erase()
                result = nil
                failure = nil
                started = false
              }
              .disabled(model.writing)
            } else if let current = currentPendingActivationProposal, let result {
              Button("Complete activation & start services") {
                Task { await completeActivation(current, statusData: result) }
              }
              .buttonStyle(.borderedProminent)
              .disabled(model.writing)
            } else if let current = currentUnenrolledProposal, let result {
              Button("Clean up target ~/.foundation & retry") {
                Task { await cleanUpAndRetire(current, statusData: result) }
              }
              .buttonStyle(.borderedProminent)
              .disabled(model.writing)
            }
          }
          Spacer()
          if !started {
            Button("Install & enroll") { Task { await add() } }
              .buttonStyle(.borderedProminent)
              .disabled(
                !acknowledged || !model.founderAdministrationAvailable || model.preview
                  || unresolvedAdditionProposal != nil)
          }
        }
      }
    }
    .padding(24).frame(minWidth: 760, idealWidth: 1040, minHeight: 660, idealHeight: 820)
    .interactiveDismissDisabled(terminal.running || model.writing)
    .task { await loadExistingUnresolvedAddition() }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  @ViewBuilder
  private func unresolvedBanner(_ proposal: Proposal) -> some View {
    let status = pendingAdditionStatus[proposal.id] ?? proposal.result
    let previousDraft = AgentAdditionDraft.from(mutation: proposal.mutation)
    let isUnenrolled = status.map(AppModel.isUnenrolledAdditionAttempt) ?? false
    WorkspaceCard {
      VStack(alignment: .leading, spacing: 10) {
        Text(
          "Previous attempt for \(previousDraft.name.isEmpty ? "agent" : previousDraft.name) (\(previousDraft.user)@\(previousDraft.host)) did not finish"
        )
        .font(.headline)
        if isUnenrolled, let status {
          Text(
            "Files were unpacked into ~/.foundation before enrollment completed, and no identity was registered on Foundation yet. Clean up that unenrolled ~/.foundation directory once (or confirm you already removed it) so you can install cleanly."
          )
          .font(.callout).foregroundStyle(.secondary)
          HStack(spacing: 12) {
            Button("Clean up target ~/.foundation & retry") {
              Task { await cleanUpAndRetire(proposal, statusData: status) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.writing || model.preview)

            Button("I already removed ~/.foundation — dismiss") {
              Task { await retireOnly(proposal) }
            }
            .disabled(model.writing)
          }
        } else if let status,
          status["installed"]?.boolean == true,
          status["enrolled"]?.boolean == true,
          status["connected"]?.boolean != true
        {
          Text(
            "\(previousDraft.name.isEmpty ? "The agent" : previousDraft.name) is already installed and registered on Foundation, and only needs step [6/6] (connecting to Foundation's reachable SSH endpoint and starting its native LaunchAgents)."
          )
          .font(.callout).foregroundStyle(.secondary)
          HStack(spacing: 12) {
            Button("Complete activation & start services") {
              Task { await completeActivation(proposal, statusData: status) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.writing || model.preview)

            Button("Re-check connection") {
              Task { await loadExistingUnresolvedAddition() }
            }
            .disabled(model.writing)
          }
        } else {
          Text(
            "Inspect operation \(proposal.id) to verify whether enrollment already completed before starting another installation."
          )
          .font(.callout).foregroundStyle(.secondary)
          Button("Inspect previous operation") {
            Task { await loadExistingUnresolvedAddition() }
          }
          .disabled(model.writing)
        }
      }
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
    return AppModel.isVerifiedPreInstallAdditionStop(result)
  }

  private var currentUnenrolledProposal: Proposal? {
    guard let result, AppModel.isUnenrolledAdditionAttempt(result),
      let id = terminal.operationID
    else { return nil }
    return model.proposals.first {
      $0.id == id && [.prepared, .sending, .uncertain].contains($0.state)
    }
  }

  private var currentPendingActivationProposal: Proposal? {
    guard let result,
      result["installed"]?.boolean == true,
      result["enrolled"]?.boolean == true,
      result["connected"]?.boolean != true,
      let id = terminal.operationID
    else { return nil }
    return model.proposals.first {
      $0.id == id && [.prepared, .sending, .uncertain].contains($0.state)
    }
  }

  private func completeActivation(_ proposal: Proposal, statusData: JSONValue) async {
    failure = nil
    terminal.erase()
    started = true
    do {
      try await terminal.completeRegisteredAdditionActivation(
        settings: model.settings, proposal: proposal, statusData: statusData)
      let verified = try await model.inspectProtected(proposal)
      result = verified
      await model.load(ReadQuery(.agents))
      let name = AgentAdditionDraft.from(mutation: proposal.mutation).name
      model.showSuccess("\(name.isEmpty ? "Agent" : name) is activated, running, and connected!")
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  private var priorInstalledUnenrolledTarget: (proposal: Proposal, status: JSONValue)? {
    for candidate in model.proposals where candidate.mutation.kind == .agentAdd {
      let candidateDraft = AgentAdditionDraft.from(mutation: candidate.mutation)
      guard candidateDraft.host == draft.host, candidateDraft.user == draft.user,
        let status = pendingAdditionStatus[candidate.id] ?? candidate.result,
        status["installed"]?.boolean == true
          || !(status["uncertain_native_stage"]?.string ?? "").isEmpty,
        AppModel.isUnenrolledAdditionAttempt(status)
      else { continue }
      return (candidate, status)
    }
    return nil
  }

  private func cleanUpPriorAndReset(_ proposal: Proposal, statusData: JSONValue) async {
    failure = nil
    terminal.erase()
    started = true
    do {
      try await terminal.cleanUnenrolledAdditionTarget(
        settings: model.settings, proposal: proposal, statusData: statusData)
      if [.prepared, .sending, .uncertain].contains(proposal.state) {
        try await model.retireUnenrolledAdditionProposal(
          proposal,
          reason:
            "Verified unenrolled ~/.foundation removed on target; retired aborted proposal \(proposal.id)."
        )
      }
      terminal.erase()
      result = nil
      started = false
      model.showSuccess(
        "Removed aborted ~/.foundation on \(draft.host). Ready to install & enroll.")
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  private func loadExistingUnresolvedAddition() async {
    guard !model.preview, let unresolved = unresolvedAdditionProposal else { return }
    if draft.name.isEmpty && draft.host.isEmpty && draft.user.isEmpty {
      draft = AgentAdditionDraft.from(mutation: unresolved.mutation)
    }
    if let inspected = try? await model.inspectProtected(unresolved) {
      pendingAdditionStatus[unresolved.id] = inspected
    }
  }

  private func cleanUpAndRetire(_ proposal: Proposal, statusData: JSONValue) async {
    failure = nil
    terminal.erase()
    started = true
    do {
      try await terminal.cleanUnenrolledAdditionTarget(
        settings: model.settings, proposal: proposal, statusData: statusData)
      try await model.retireUnenrolledAdditionProposal(
        proposal,
        reason:
          "Verified unenrolled ~/.foundation removed on target; retired aborted proposal \(proposal.id)."
      )
      if draft.name.isEmpty && draft.host.isEmpty && draft.user.isEmpty {
        draft = AgentAdditionDraft.from(mutation: proposal.mutation)
      }
      terminal.erase()
      result = nil
      started = false
      model.showSuccess(
        "Cleaned up aborted ~/.foundation on \(draft.host). Ready to install & enroll.")
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  private func retireOnly(_ proposal: Proposal) async {
    failure = nil
    do {
      try await model.retireUnenrolledAdditionProposal(
        proposal,
        reason:
          "Founder confirmed unenrolled target ~/.foundation was removed; retired aborted proposal \(proposal.id)."
      )
      if draft.name.isEmpty && draft.host.isEmpty && draft.user.isEmpty {
        draft = AgentAdditionDraft.from(mutation: proposal.mutation)
      }
      result = nil
      started = false
    } catch {
      failure = error.localizedDescription
    }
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
