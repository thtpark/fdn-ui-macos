import FoundationCore
import SwiftUI

public struct SharingReview: View {
  public enum Section: Sendable { case live, access, viewer }

  public enum ProtectionToggle: Equatable, Sendable {
    case protectForCredentialEntry
    case allowApprovedViewers

    public var title: String {
      switch self {
      case .protectForCredentialEntry:
        return "Protect for credential entry"
      case .allowApprovedViewers:
        return "Allow approved viewers after checking safety"
      }
    }

    public var targetProtectedValue: Bool {
      switch self {
      case .protectForCredentialEntry:
        return true
      case .allowApprovedViewers:
        return false
      }
    }
  }

  public struct Choice: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let isSelected: Bool
    public let intrinsicProtected: Bool
  }

  public struct ResourceRowState: Equatable, Sendable {
    public let isTerminal: Bool
    public let mode: String
    public let selectedID: String
    public let subtitle: String
    public let choices: [Choice]
    public let showsViewButton: Bool
    public let viewButtonEnabled: Bool
    public let showsOptionsMenu: Bool
    public let optionsMenuEnabled: Bool
    public let protectionToggle: ProtectionToggle?
    public let unavailableReason: String?
  }

  public struct Presentation: Equatable, Sendable {
    public let available: Bool
    public let showsResources: Bool
    public let showsDelegateAccess: Bool
    public let selectionProtected: Bool
    public let selectedTerminalProtected: Bool
    public let showsFounderOnlyShield: Bool
    public let showsProtectPrompt: Bool
    public let terminal: ResourceRowState
    public let screen: ResourceRowState
    public let sessions: [SharingSessionEvaluation]
  }

  private let model: AppModel
  private let open: (String, String) -> Void
  private let section: Section
  private let target: String
  private let closeSession: ((JSONValue) -> Void)?
  private let injectedInputActions: SharingInputActionController?
  @State private var ownedInputActions = SharingInputActionController()
  @State private var delegate = ""
  @State private var hours = 1
  @State private var reason = ""
  @State private var desktop = false
  @State private var failure: String?
  @State private var revocation: SharingRevocationController
  private var sharingQuery: ReadQuery { ReadQuery(.sharing, id: target) }
  private var sessionsQuery: ReadQuery { ReadQuery(.sharingSessions, id: target) }
  private var selection: JSONValue { model.resource(sharingQuery).value ?? .null }
  private var sessions: [JSONValue] { model.resource(sessionsQuery).items }
  private var terminals: [JSONValue] { selection["terminals"]?.array ?? [] }
  private var screens: [JSONValue] {
    model.agents.first { $0.id == target }?["screens"]?.array ?? []
  }
  private var selectedTerminalID: String {
    let raw = selection["terminal_id"]?.string ?? ""
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private var selectedScreenID: String {
    let raw = selection["screen_id"]?.string ?? ""
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private var terminalChoices: [Choice] {
    terminals.compactMap { item in
      let rawID = (item.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawID.isEmpty else { return nil }
      return Choice(
        id: rawID,
        label: item["name"]?.string ?? rawID,
        isSelected: rawID == selectedTerminalID,
        intrinsicProtected: item["protected"]?.boolean == true)
    }
  }
  private var screenChoices: [Choice] {
    screens.compactMap { item in
      let rawID = (item.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawID.isEmpty else { return nil }
      return Choice(
        id: rawID,
        label: item["name"]?.string ?? rawID,
        isSelected: rawID == selectedScreenID,
        intrinsicProtected: false)
    }
  }
  private var activeScreenID: String {
    screenChoices.first(where: \.isSelected)?.id ?? ""
  }
  private var selectionProtected: Bool {
    selection["protected"]?.boolean == true
  }
  private var selectedTerminalProtected: Bool {
    terminalChoices.first(where: \.isSelected)?.intrinsicProtected == true
  }
  private var terminalBackendLabel: String {
    let raw = selection["terminal_backend"]?.string ?? ""
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private var terminalUnavailableReason: String? {
    let reported = (selection["terminal_status"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    if !reported.isEmpty { return reported }
    guard selectedTerminalID.isEmpty, model.resource(sharingQuery).value != nil else { return nil }
    return
      "This agent has not published a live terminal yet. Ensure agent-service is running as the user owning that computer (0.3.74+ provides a built-in user-owned PTY terminal automatically even without tmux; on older builds install tmux on PATH and run agent-cli share publish)."
  }
  private var screenUnavailableReason: String? {
    let reported = (selection["screen_status"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    if !reported.isEmpty { return reported }
    guard activeScreenID.isEmpty, model.resource(sharingQuery).value != nil else { return nil }
    return
      "No verified screen is published by this agent. As the user owning that computer, enable a loopback VNC server (macOS System Settings → General → Sharing → Screen Sharing → VNC password on 127.0.0.1:5900, or Linux Xtigervnc) and add a verified screens entry in agent.json."
  }
  private var available: Bool {
    model.connected && model.actor?.founder == true && !model.preview
      && model.availableCommands.contains("share open")
  }

  public var presentation: Presentation {
    let terminalChoices = terminalChoices
    let screenChoices = screenChoices
    let terminalID = selectedTerminalID
    let screenID = activeScreenID
    let hasScreens = !screenChoices.isEmpty
    let globalProtected = selectionProtected
    let terminalProtected = terminalChoices.first(where: \.isSelected)?.intrinsicProtected == true
    let shieldVisible = globalProtected || terminalProtected
    let isAvailable = available
    let hasSharingFailure = model.resource(sharingQuery).failure != nil
    let terminalName = terminalChoices.first(where: \.isSelected)?.label ?? terminalID
    let terminalSubtitle: String
    if terminalID.isEmpty {
      terminalSubtitle = "No terminal selected"
    } else if !terminalBackendLabel.isEmpty {
      terminalSubtitle = "\(terminalName) · \(terminalBackendLabel)"
    } else {
      terminalSubtitle = terminalName
    }
    let screenName = screenChoices.first(where: \.isSelected)?.label ?? screenID
    let screenSubtitle = screenID.isEmpty ? "No display selected" : screenName
    let terminalToggle: ProtectionToggle?
    if !isAvailable || terminalID.isEmpty || terminalProtected {
      terminalToggle = nil
    } else {
      terminalToggle = globalProtected ? .allowApprovedViewers : .protectForCredentialEntry
    }
    let screenToggle: ProtectionToggle?
    if !isAvailable || !hasScreens || screenID.isEmpty {
      screenToggle = nil
    } else {
      screenToggle = globalProtected ? .allowApprovedViewers : .protectForCredentialEntry
    }
    let evaluatedSessions = sessions.map {
      sessionEvaluation(for: $0, changingInputSessionID: injectedInputActions?.changingSessionID)
    }
    return Presentation(
      available: isAvailable,
      showsResources: section != .access,
      showsDelegateAccess: section != .live,
      selectionProtected: globalProtected,
      selectedTerminalProtected: terminalProtected,
      showsFounderOnlyShield: shieldVisible,
      showsProtectPrompt: !shieldVisible && isAvailable,
      terminal: ResourceRowState(
        isTerminal: true,
        mode: "tmux",
        selectedID: terminalID,
        subtitle: terminalSubtitle,
        choices: terminalChoices,
        showsViewButton: section == .live && !terminalID.isEmpty,
        viewButtonEnabled: isAvailable && !hasSharingFailure,
        showsOptionsMenu: isAvailable,
        optionsMenuEnabled: !model.writing && (!terminalID.isEmpty || !terminalChoices.isEmpty),
        protectionToggle: terminalToggle,
        unavailableReason: terminalUnavailableReason),
      screen: ResourceRowState(
        isTerminal: false,
        mode: "vnc",
        selectedID: screenID,
        subtitle: screenSubtitle,
        choices: screenChoices,
        showsViewButton: hasScreens && section == .live && !screenID.isEmpty,
        viewButtonEnabled: isAvailable && !hasSharingFailure,
        showsOptionsMenu: hasScreens && isAvailable,
        optionsMenuEnabled: hasScreens && !model.writing,
        protectionToggle: screenToggle,
        unavailableReason: screenUnavailableReason),
      sessions: evaluatedSessions)
  }

  public func sessionEvaluation(
    for session: JSONValue, changingInputSessionID: String? = nil
  ) -> SharingSessionEvaluation {
    SharingSessionPolicy.evaluate(
      session: session,
      sharingSelection: model.resource(sharingQuery).value,
      targetScreens: screens,
      agents: model.agents,
      actorID: model.actor?.id,
      actorIsFounder: model.actor?.founder == true,
      sharingAvailable: available,
      isWriting: model.writing,
      changingInputSessionID: changingInputSessionID,
      hasCloseHandler: closeSession != nil)
  }

  public init(
    model: AppModel, target: String, section: Section,
    closeSession: ((JSONValue) -> Void)? = nil,
    open: @escaping (String, String) -> Void
  ) {
    self.model = model
    self.open = open
    self.target = target
    self.section = section
    self.closeSession = closeSession
    self.injectedInputActions = nil
    _revocation = State(initialValue: SharingRevocationController())
  }

  public init(
    model: AppModel, target: String, section: Section,
    revocation: SharingRevocationController,
    inputActions: SharingInputActionController? = nil,
    closeSession: ((JSONValue) -> Void)? = nil,
    open: @escaping (String, String) -> Void
  ) {
    self.model = model
    self.open = open
    self.target = target
    self.section = section
    self.closeSession = closeSession
    self.injectedInputActions = inputActions
    _revocation = State(initialValue: revocation)
  }

  public var body: some View {
    let actions = injectedInputActions ?? ownedInputActions
    let state = presentation
    VStack(alignment: .leading, spacing: 14) {
      if let activeFailure = failure ?? actions.failure ?? revocation.outerFailure {
        Text(activeFailure).foregroundStyle(.red).textSelection(.enabled)
      }
      if state.showsResources {
        if let error = model.resource(sessionsQuery).failure {
          Text(error).foregroundStyle(.red)
        }
        if !sessions.isEmpty {
          Text("Shared sessions").font(.headline)
          ForEach(sessions, id: \.id) { activeSession($0, actions: actions) }
          Divider()
        }
        Text("Shared resources").font(.headline)
        if let message = model.resource(sharingQuery).failure {
          Text(message).foregroundStyle(.red)
        }
        if model.resource(sharingQuery).value == nil {
          if model.resource(sharingQuery).failure == nil {
            ProgressView("Checking available resources…").controlSize(.small)
          }
        } else {
          resourceRow(state.terminal, selectionProtected: state.selectionProtected)
          Divider()
          resourceRow(state.screen, selectionProtected: state.selectionProtected)
          if state.showsFounderOnlyShield {
            Label("Credential protection on · human Founder only", systemImage: "lock.shield")
              .accessibilityIdentifier("sharing-protected-shield")
          } else if state.showsProtectPrompt {
            Text("Protect the resource before entering credentials.")
              .font(.callout).foregroundStyle(.secondary)
              .accessibilityIdentifier("sharing-protect-prompt")
          }
        }
      }
      if state.showsDelegateAccess { delegateAccess }
      if !state.available {
        Text("Viewing requires a Founder connection with sharing support.")
          .font(.callout).foregroundStyle(.secondary)
          .accessibilityIdentifier("sharing-founder-required")
      }
    }
    .onChange(of: target) { _, _ in
      failure = nil
      actions.reset()
      revocation.resetForTargetChange()
    }
    .sheet(item: $revocation.candidate, onDismiss: { revocation.handleDismiss() }) { candidate in
      SharingRevocationSheet(
        model: model,
        target: target,
        available: state.available,
        controller: revocation,
        candidate: candidate)
    }
    .task(id: target) {
      // The viewer already reads resources and sessions. Subscribe while options
      // are visible so changes take effect immediately after a write.
      guard section == .viewer else { return }
      let grants = ReadQuery(.grants)
      let visible = [grants, sharingQuery, sessionsQuery]
      for query in visible { model.retainObservation(query) }
      defer { for query in visible { model.releaseObservation(query) } }
      await model.load(grants)
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(3600)) } catch { return }
      }
    }
  }

  private func resourceRow(_ row: ResourceRowState, selectionProtected: Bool) -> some View {
    let terminal = row.isTerminal
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Image(systemName: terminal ? "terminal" : "display")
          .font(.title2).foregroundStyle(.tint).frame(width: 32)
        VStack(alignment: .leading, spacing: 3) {
          Text(terminal ? "Terminal" : "Screen").fontWeight(.medium)
          Text(row.subtitle)
            .lineLimit(row.selectedID.isEmpty ? nil : 2)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        if row.showsViewButton {
          Button(terminal ? "View terminal" : "View screen") { open(target, row.mode) }
            .disabled(!row.viewButtonEnabled)
            .accessibilityIdentifier(terminal ? "sharing-view-terminal" : "sharing-view-screen")
        }
        if row.showsOptionsMenu {
          Menu {
            Text(terminal ? "Select terminal" : "Select screen")
            ForEach(row.choices) { item in
              Button {
                Task { await select(row.mode, item.id, protect: selectionProtected) }
              } label: {
                if item.isSelected {
                  Label(item.label, systemImage: "checkmark")
                } else {
                  Text(item.label)
                }
              }
            }
            if let toggle = row.protectionToggle {
              Divider()
              Button(toggle.title) {
                Task {
                  await select(row.mode, row.selectedID, protect: toggle.targetProtectedValue)
                }
              }
              .accessibilityIdentifier(
                terminal ? "sharing-terminal-protect-toggle" : "sharing-screen-protect-toggle")
            }
          } label: {
            if row.selectedID.isEmpty {
              Text(terminal ? "Choose terminal…" : "Choose screen…")
            } else {
              Image(systemName: "ellipsis.circle")
            }
          }
          .menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel(terminal ? "Terminal options" : "Screen options")
          .accessibilityIdentifier(
            terminal ? "sharing-terminal-options" : "sharing-screen-options"
          )
          .disabled(!row.optionsMenuEnabled)
        }
      }
      if let reason = row.unavailableReason {
        DisclosureGroup(terminal ? "Terminal availability" : "Screen availability") {
          Text(reason).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }.font(.caption)
      }
    }
  }

  private func activeSession(
    _ session: JSONValue, actions: SharingInputActionController
  ) -> some View {
    let eval = sessionEvaluation(for: session, changingInputSessionID: actions.changingSessionID)
    let sid = eval.id
    let busy = !sid.isEmpty && actions.changingSessionID == sid && !eval.isRetired
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label(
          eval.mode == "vnc" ? "Screen" : "Terminal",
          systemImage: eval.mode == "vnc" ? "display" : "terminal")
        Text("· " + model.name(for: session["requester_id"]?.string)).foregroundStyle(.secondary)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Text(busy ? "Updating…" : eval.statusLabel)
          .font(.callout.weight(.medium))
          .foregroundStyle(eval.isRetired ? .secondary : .primary)
          .accessibilityIdentifier(
            sid.isEmpty ? "sharing-session-state" : "sharing-session-state-\(sid)")
      }
      if let expiry = session["expires_at"]?.integer, expiry > 0 {
        let prefix = eval.effectiveState == "expired" ? "Expired" : "Expires"
        Text("\(prefix) \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted())")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if eval.showsControlButton || eval.showsDisconnectButton {
        HStack {
          if eval.showsControlButton, let controlAction = eval.controlAction {
            Button(controlAction.buttonTitle) {
              Task { await executeSessionControl(sessionID: sid, actions: actions) }
            }
            .disabled(!eval.controlButtonEnabled)
            .accessibilityIdentifier(
              sid.isEmpty ? "sharing-session-control" : "sharing-session-control-\(sid)")
          }
          if eval.showsDisconnectButton {
            Button("Disconnect…") {
              performSessionDisconnect(sessionID: sid)
            }
            .disabled(!eval.disconnectButtonEnabled)
            .accessibilityIdentifier(
              sid.isEmpty ? "sharing-session-disconnect" : "sharing-session-disconnect-\(sid)")
          }
          Spacer()
        }
      }
      if let explanation = eval.explanation, !explanation.isEmpty {
        Text(explanation)
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier(
            sid.isEmpty ? "sharing-session-reason" : "sharing-session-reason-\(sid)")
      }
      DisclosureGroup("Session details") {
        VStack(alignment: .leading, spacing: 3) {
          Text(session.id ?? "")
            .textSelection(.enabled)
            .font(.caption.monospaced())
          if !eval.recordedResourceID.isEmpty {
            Text(
              "\(eval.mode == "vnc" ? "Display" : "Terminal") · \(eval.recordedResourceID)"
            )
            .textSelection(.enabled)
            .font(.caption)
          }
          Text("State · \(eval.effectiveState)")
            .font(.caption)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .accessibilityIdentifier(
        sid.isEmpty ? "sharing-session-details" : "sharing-session-details-\(sid)")
    }
  }

  private var delegateAccess: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Delegated viewing").font(.headline)
      DisclosureGroup("Approve a viewer for up to 24 hours") {
        VStack(alignment: .leading, spacing: 10) {
          Picker("Approved delegate", selection: $delegate) {
            Text("Choose a delegate").tag("")
            ForEach(
              model.agents.filter {
                $0.id != target && $0["founder"]?.boolean != true && $0["active"]?.boolean == true
              }, id: \.id
            ) { agent in
              Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
            }
          }
          Stepper("Expires \(hours) hour(s) after approval", value: $hours, in: 1...24)
          Toggle("Permit explicitly labelled whole-desktop fallback", isOn: $desktop)
          TextField("Non-secret approval reason", text: $reason)
          Text(
            "Reconnects and target/Founder selection changes do not renew expiry. The delegate cannot select other resources or grant itself input. Protected credential UI is never included."
          )
          .font(.caption).foregroundStyle(.secondary)
          Button("Approve selected-target viewing") { Task { await approve() } }
            .disabled(
              !available || model.writing || delegate.isEmpty
                || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(.top, 8)
      }
      ForEach(activeSharingGrants, id: \.id) { grant in
        let delegateName = model.name(for: grant["requester_id"]?.string)
        let scopeSummary = Self.grantScopeDescription(grant, model: model)
        let expirySummary = Self.grantExpiryDescription(grant)
        let grantID = (grant.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        HStack(alignment: .center, spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Approval for \(delegateName)")
              .font(.callout.weight(.medium))
            Text("\(scopeSummary) · Expires \(expirySummary)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 8)
          Button("Revoke…") {
            failure = nil
            revocation.begin(grant: grant, target: target, available: available, model: model)
          }
          .disabled(!available || model.writing || revocation.isSubmitting)
          .accessibilityIdentifier(
            grantID.isEmpty ? "sharing-revoke-grant" : "sharing-revoke-\(grantID)")
        }
      }
    }
  }

  private func select(_ mode: String, _ id: String, protect: Bool) async {
    failure = nil
    do {
      _ = try await model.perform(
        Mutation(
          .sharingSelect, target: target,
          body: .object([
            "mode": .string(mode), "resource_id": .string(id), "protected": .bool(protect),
            "reason": .string("Founder selected the resource to inspect"),
          ]), revision: selection["revision"]?.integer))
      await model.load(sharingQuery, fresh: true)
      await model.load(sessionsQuery, fresh: true)
    } catch { failure = error.localizedDescription }
  }

  @MainActor
  public func performSessionControl(sessionID: String) async {
    await executeSessionControl(sessionID: sessionID, actions: injectedInputActions)
  }

  @MainActor
  private func executeSessionControl(
    sessionID: String, actions: SharingInputActionController?
  ) async {
    let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, actions?.changingSessionID == nil else { return }
    guard
      let current = sessions.first(where: {
        ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
      })
    else {
      return
    }
    let eval = sessionEvaluation(
      for: current, changingInputSessionID: actions?.changingSessionID)
    guard !eval.isRetired, eval.isLiveSharing, eval.showsControlButton, eval.controlButtonEnabled,
      let action = eval.controlAction
    else {
      return
    }
    actions?.failure = nil
    actions?.changingSessionID = trimmed
    defer { actions?.changingSessionID = nil }
    do {
      _ = try await model.perform(
        Mutation(
          action.releasesInput ? .sharingReleaseInput : .sharingInput,
          target: trimmed,
          revision: current["revision"]?.integer))
      await model.load(sessionsQuery, fresh: true)
    } catch {
      actions?.failure = error.localizedDescription
    }
  }

  @MainActor
  public func performSessionDisconnect(sessionID: String) {
    let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let closeSession else { return }
    guard
      let current = sessions.first(where: {
        ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
      })
    else {
      return
    }
    let eval = sessionEvaluation(
      for: current, changingInputSessionID: injectedInputActions?.changingSessionID)
    guard !eval.isRetired, eval.showsDisconnectButton, eval.disconnectButtonEnabled else {
      return
    }
    closeSession(current)
  }
  private func approve() async {
    do {
      _ = try await model.perform(
        Mutation(
          .sharingApprove,
          body: .object([
            "requester_id": .string(delegate), "target_id": .string(target),
            "mode": .string("both"),
            "duration_seconds": .integer(Int64(hours * 3600)), "desktop_fallback": .bool(desktop),
            "reason": .string(reason),
          ])))
    } catch { failure = error.localizedDescription }
  }
  public struct RevocationCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let revision: Int64
    public let requesterID: String
    public let targetID: String
    public let mode: String
    public let desktopFallback: Bool
    public let projectID: String
    public let expiresAt: Int64?
    public let delegateName: String
    public let targetName: String
    public let scopeDescription: String
    public let expiryDescription: String

    public var gateKey: String { "\(id)@\(revision)" }
  }

  private var activeSharingGrants: [JSONValue] {
    Self.activeSharingGrants(in: model, for: target)
  }

  public static func activeSharingGrants(in model: AppModel, for target: String) -> [JSONValue] {
    model.resource(ReadQuery(.grants)).items.filter {
      $0["purpose"]?.string == "sharing" && $0["target_id"]?.string == target
        && $0["active"]?.boolean == true
    }
  }

  public static func grantScopeDescription(_ grant: JSONValue, model: AppModel) -> String {
    let mode = (grant["mode"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let desktopFallback = grant["desktop_fallback"]?.boolean == true
    let projectID = (grant["project_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let modeText: String
    switch mode {
    case "both":
      modeText = "Terminal and screen"
    case "tmux":
      modeText = "Terminal only"
    case "vnc":
      modeText = "Screen only"
    case "":
      modeText = "Selected resources"
    default:
      modeText = mode
    }
    var parts = [modeText]
    if desktopFallback {
      parts.append("Whole-desktop fallback permitted")
    } else if mode != "tmux" {
      parts.append("No whole-desktop fallback")
    }
    if !projectID.isEmpty {
      parts.append("Project \(model.name(for: projectID))")
    }
    return parts.joined(separator: " · ")
  }

  public static func grantExpiryDescription(_ grant: JSONValue) -> String {
    if let expiry = grant["expires_at"]?.integer, expiry > 0 {
      return Date(timeIntervalSince1970: TimeInterval(expiry)).formatted()
    }
    return "Unknown"
  }

  public static func revocationCandidate(
    for grant: JSONValue, expectedTarget: String, model: AppModel
  ) -> RevocationCandidate? {
    let id = (grant.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let targetID = (grant["target_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !id.isEmpty,
      grant["purpose"]?.string == "sharing",
      grant["active"]?.boolean == true,
      targetID == expectedTarget,
      let revision = grant["revision"]?.integer, revision > 0
    else {
      return nil
    }
    let requesterID = (grant["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let mode = (grant["mode"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let desktopFallback = grant["desktop_fallback"]?.boolean == true
    let projectID = (grant["project_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let expiresAt = grant["expires_at"]?.integer
    let delegateName = requesterID.isEmpty ? "Unknown" : model.name(for: requesterID)
    let targetName = targetID.isEmpty ? "Unknown" : model.name(for: targetID)
    return RevocationCandidate(
      id: id,
      revision: revision,
      requesterID: requesterID,
      targetID: targetID,
      mode: mode,
      desktopFallback: desktopFallback,
      projectID: projectID,
      expiresAt: expiresAt,
      delegateName: delegateName,
      targetName: targetName,
      scopeDescription: grantScopeDescription(grant, model: model),
      expiryDescription: grantExpiryDescription(grant))
  }

  public static func liveGrantMatches(
    _ candidate: RevocationCandidate, expectedTarget: String, model: AppModel
  ) -> Bool {
    guard candidate.targetID == expectedTarget,
      let live = activeSharingGrants(in: model, for: expectedTarget).first(where: {
        ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == candidate.id
      }),
      let current = revocationCandidate(for: live, expectedTarget: expectedTarget, model: model)
    else {
      return false
    }
    return current.id == candidate.id
      && current.revision == candidate.revision
      && current.requesterID == candidate.requesterID
      && current.targetID == candidate.targetID
      && current.mode == candidate.mode
      && current.desktopFallback == candidate.desktopFallback
      && current.projectID == candidate.projectID
      && current.expiresAt == candidate.expiresAt
  }
}

@MainActor
@Observable
public final class SharingInputActionController {
  public fileprivate(set) var changingSessionID: String?
  public fileprivate(set) var failure: String?

  public init() {}

  public func reset() {
    failure = nil
    if changingSessionID == nil {
      changingSessionID = nil
    }
  }
}

@MainActor
@Observable
public final class SharingRevocationController {
  public var candidate: SharingReview.RevocationCandidate?
  public var reason = ""
  public private(set) var sheetFailure: String?
  public private(set) var outerFailure: String?
  public private(set) var isSubmitting = false
  @ObservationIgnored private var completedKey: String?

  public init() {}

  public func hasCompleted(_ candidate: SharingReview.RevocationCandidate) -> Bool {
    completedKey == candidate.gateKey
  }

  public func hasGrantChanged(
    candidate: SharingReview.RevocationCandidate,
    target: String,
    model: AppModel
  ) -> Bool {
    guard !isSubmitting, completedKey != candidate.gateKey else { return false }
    return !SharingReview.liveGrantMatches(candidate, expectedTarget: target, model: model)
  }

  public func canConfirm(
    candidate: SharingReview.RevocationCandidate,
    target: String,
    available: Bool,
    model: AppModel
  ) -> Bool {
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return available
      && !model.writing
      && !isSubmitting
      && completedKey != candidate.gateKey
      && self.candidate?.gateKey == candidate.gateKey
      && !trimmed.isEmpty
      && trimmed.utf8.count <= 8192
      && !trimmed.contains("\0")
      && SharingReview.liveGrantMatches(candidate, expectedTarget: target, model: model)
  }

  public func begin(grant: JSONValue, target: String, available: Bool, model: AppModel) {
    guard available, !model.writing, !isSubmitting else { return }
    guard
      let built = SharingReview.revocationCandidate(
        for: grant, expectedTarget: target, model: model)
    else {
      outerFailure = "Refresh delegated viewing approvals before revoking this grant."
      return
    }
    outerFailure = nil
    sheetFailure = nil
    reason = ""
    completedKey = nil
    candidate = built
  }

  public func cancel() {
    guard !isSubmitting else { return }
    reason = ""
    sheetFailure = nil
    candidate = nil
  }

  public func handleDismiss() {
    guard !isSubmitting else { return }
    reason = ""
    sheetFailure = nil
    candidate = nil
  }

  public func resetForTargetChange() {
    outerFailure = nil
    if !isSubmitting {
      reason = ""
      sheetFailure = nil
      candidate = nil
    }
  }

  public func confirm(
    candidate: SharingReview.RevocationCandidate,
    target: String,
    available: Bool,
    model: AppModel
  ) {
    guard !isSubmitting,
      completedKey != candidate.gateKey,
      !model.writing,
      self.candidate?.gateKey == candidate.gateKey
    else {
      return
    }
    guard available else {
      let message = "Revoking delegated viewing requires an active Founder connection."
      sheetFailure = message
      outerFailure = message
      return
    }
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 8192, !trimmed.contains("\0") else {
      sheetFailure = "Enter a nonblank non-secret revocation reason before confirming."
      return
    }
    guard SharingReview.liveGrantMatches(candidate, expectedTarget: target, model: model) else {
      sheetFailure =
        "This viewing approval changed or is no longer active. Cancel and review the current approvals before revoking."
      return
    }
    isSubmitting = true
    sheetFailure = nil
    outerFailure = nil
    Task { @MainActor in
      await performRevoke(candidate: candidate, reason: trimmed, model: model)
    }
  }

  private func performRevoke(
    candidate: SharingReview.RevocationCandidate,
    reason: String,
    model: AppModel
  ) async {
    do {
      _ = try await model.perform(
        Mutation(
          .sharingRevoke,
          target: candidate.id,
          body: .object(["reason": .string(reason)]),
          revision: candidate.revision))
      completedKey = candidate.gateKey
      await model.load(ReadQuery(.grants), fresh: true)
      isSubmitting = false
      if self.candidate?.gateKey == candidate.gateKey {
        self.reason = ""
        self.sheetFailure = nil
        self.candidate = nil
      }
    } catch {
      let message = error.localizedDescription
      isSubmitting = false
      sheetFailure = message
      outerFailure = message
    }
  }
}

public struct SharingRevocationSheet: View {
  private let model: AppModel
  private let target: String
  private let available: Bool
  @Bindable private var controller: SharingRevocationController
  private let candidate: SharingReview.RevocationCandidate

  public init(
    model: AppModel,
    target: String,
    available: Bool,
    controller: SharingRevocationController,
    candidate: SharingReview.RevocationCandidate
  ) {
    self.model = model
    self.target = target
    self.available = available
    self.controller = controller
    self.candidate = candidate
  }

  private func detailRow(label: String, value: String, identifier: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(label)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Spacer(minLength: 12)
      Text(value)
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .accessibilityIdentifier(identifier)
    }
  }

  public var body: some View {
    let completed = controller.hasCompleted(candidate)
    let grantChanged = controller.hasGrantChanged(
      candidate: candidate, target: target, model: model)
    let canConfirm = controller.canConfirm(
      candidate: candidate, target: target, available: available, model: model)

    VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text("Revoke delegated viewing?")
            .font(.title3.bold())
            .accessibilityIdentifier("sharing-revoke-title")

          Text(
            "Review this viewing approval before revoking. Active delegate viewing closes on the next authority check, and future access requires a new Founder approval."
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

          VStack(alignment: .leading, spacing: 8) {
            detailRow(
              label: "Delegate", value: candidate.delegateName,
              identifier: "sharing-revoke-delegate")
            Divider()
            detailRow(
              label: "Target", value: candidate.targetName,
              identifier: "sharing-revoke-target")
            Divider()
            detailRow(
              label: "Scope", value: candidate.scopeDescription,
              identifier: "sharing-revoke-scope")
            Divider()
            detailRow(
              label: "Expiry", value: candidate.expiryDescription,
              identifier: "sharing-revoke-expiry")
          }
          .padding(12)
          .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

          VStack(alignment: .leading, spacing: 6) {
            Text("Revocation reason")
              .font(.subheadline.weight(.medium))
            TextField("Non-secret revocation reason", text: $controller.reason)
              .textFieldStyle(.roundedBorder)
              .disabled(controller.isSubmitting || completed || grantChanged || !available)
              .accessibilityIdentifier("sharing-revoke-reason")
            Text("Required. Enter an intentional non-secret reason to end this approval.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          if grantChanged {
            Text(
              "This viewing approval changed or is no longer active. Cancel and review the current approvals before revoking."
            )
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityIdentifier("sharing-revoke-changed-error")
          }

          if let sheetFailure = controller.sheetFailure {
            Text(sheetFailure)
              .font(.callout)
              .foregroundStyle(.red)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
              .accessibilityIdentifier("sharing-revoke-error")
          }
        }
        .padding(20)
      }
      .scrollBounceBehavior(.basedOnSize)

      Divider()

      HStack(spacing: 12) {
        Button("Cancel", role: .cancel) {
          controller.cancel()
        }
        .disabled(controller.isSubmitting)
        .accessibilityIdentifier("sharing-revoke-cancel")

        Spacer()

        if controller.isSubmitting {
          ProgressView()
            .controlSize(.small)
        }

        Button("Confirm revocation", role: .destructive) {
          controller.confirm(
            candidate: candidate, target: target, available: available, model: model)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .disabled(!canConfirm)
        .accessibilityIdentifier("sharing-revoke-confirm")
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
    }
    #if os(macOS)
      .background(Color(nsColor: .windowBackgroundColor))
      .frame(minWidth: 460, idealWidth: 480, minHeight: 480, idealHeight: 500)
    #else
      .presentationDetents([.large])
      .presentationDragIndicator(.visible)
    #endif
    .interactiveDismissDisabled(controller.isSubmitting)
  }
}
