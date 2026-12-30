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
  }

  private let model: AppModel
  private let open: (String, String) -> Void
  private let section: Section
  private let target: String
  private let closeSession: ((JSONValue) -> Void)?
  @State private var changingInput: String?
  @State private var delegate = ""
  @State private var hours = 1
  @State private var reason = ""
  @State private var desktop = false
  @State private var failure: String?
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
        unavailableReason: screenUnavailableReason))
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
  }

  public var body: some View {
    let state = presentation
    VStack(alignment: .leading, spacing: 14) {
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      if state.showsResources {
        if let error = model.resource(sessionsQuery).failure {
          Text(error).foregroundStyle(.red)
        }
        if !sessions.isEmpty {
          Text("Shared sessions").font(.headline)
          ForEach(sessions, id: \.id) { activeSession($0) }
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

  private func activeSession(_ session: JSONValue) -> some View {
    let granted = session["input_granted"]?.boolean == true
    let requested = !(session["input_requested_by"]?.string ?? "").isEmpty
    let busy = changingInput == session.id
    let owned = session["requester_id"]?.string == model.actor?.id
    let state = granted ? "Control enabled" : requested ? "Waiting for handoff" : "View only"
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label(
          session["mode"]?.string == "vnc" ? "Screen" : "Terminal",
          systemImage: session["mode"]?.string == "vnc" ? "display" : "terminal")
        Text("· " + model.name(for: session["requester_id"]?.string)).foregroundStyle(.secondary)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Text(busy ? "Updating…" : state).font(.callout.weight(.medium))
      }
      if let expiry = session["expires_at"]?.integer, expiry > 0 {
        Text("Expires \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted())").font(
          .caption)
      }
      HStack {
        Button(granted ? "Release control" : requested ? "Cancel request" : "Request control") {
          Task { await input(session, release: requested || granted) }
        }.disabled(!available || model.writing || changingInput != nil)
        if owned, let closeSession {
          Button("Disconnect…") { closeSession(session) }.disabled(model.writing)
        }
        Spacer()
      }
      DisclosureGroup("Session details") {
        Text(session.id ?? "").textSelection(.enabled).font(.caption.monospaced())
      }.font(.caption).foregroundStyle(.secondary)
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
      ForEach(
        model.resource(ReadQuery(.grants)).items.filter {
          $0["purpose"]?.string == "sharing" && $0["target_id"]?.string == target
            && $0["active"]?.boolean == true
        }, id: \.id
      ) { grant in
        HStack {
          Text(
            "Approval for \(model.name(for: grant["requester_id"]?.string)) - expires \(grant["expires_at"]?.integer.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted() } ?? "unknown")"
          )
          .font(.caption)
          Button("Revoke") { Task { await revoke(grant) } }.disabled(!available || model.writing)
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
    } catch { failure = error.localizedDescription }
  }
  private func input(_ session: JSONValue, release: Bool) async {
    guard changingInput == nil else { return }
    changingInput = session.id
    defer { changingInput = nil }
    do {
      _ = try await model.perform(
        Mutation(
          release ? .sharingReleaseInput : .sharingInput, target: session.id ?? "",
          revision: session["revision"]?.integer))
    } catch { failure = error.localizedDescription }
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
  private func revoke(_ grant: JSONValue) async {
    do {
      _ = try await model.perform(
        Mutation(
          .sharingRevoke, target: grant.id ?? "",
          body: .object([
            "reason": .string("Founder revoked this sharing approval")
          ]), revision: grant["revision"]?.integer))
    } catch { failure = error.localizedDescription }
  }
}
