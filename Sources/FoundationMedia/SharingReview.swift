import FoundationCore
import SwiftUI

public struct SharingReview: View {
  private let model: AppModel
  private let open: (String, String) -> Void
  public enum Section { case live, access, viewer }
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
    guard selectedScreenID.isEmpty, model.resource(sharingQuery).value != nil else { return nil }
    return
      "No verified screen is published by this agent. As the user owning that computer, enable a loopback VNC server (macOS System Settings → General → Sharing → Screen Sharing → VNC password on 127.0.0.1:5900, or Linux Xtigervnc) and add a verified screens entry in agent.json."
  }
  private var available: Bool {
    model.connected && model.actor?.founder == true && !model.preview
      && model.availableCommands.contains("share open")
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
    VStack(alignment: .leading, spacing: 14) {
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      if section != .access {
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
          resourceRow(terminal: true)
          Divider()
          resourceRow(terminal: false)
          if selection["protected"]?.boolean == true {
            Label("Credential protection on · Founder only", systemImage: "lock.shield")
          } else if available {
            Text("Protect the resource before entering credentials.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      if section != .live { delegateAccess }
      if !available {
        Text("Viewing requires a Founder connection with sharing support.")
          .font(.callout).foregroundStyle(.secondary)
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

  private func resourceRow(terminal: Bool) -> some View {
    let choices = terminal ? terminals : screens
    let id = terminal ? selectedTerminalID : selectedScreenID
    let mode = terminal ? "tmux" : "vnc"
    let name = choices.first(where: { $0.id == id })?["name"]?.string ?? id
    let reason = terminal ? terminalUnavailableReason : screenUnavailableReason
    let protected = selection["protected"]?.boolean == true
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Image(systemName: terminal ? "terminal" : "display")
          .font(.title2).foregroundStyle(.tint).frame(width: 32)
        VStack(alignment: .leading, spacing: 3) {
          Text(terminal ? "Terminal" : "Screen").fontWeight(.medium)
          if id.isEmpty {
            Text(terminal ? "No terminal selected" : "No display selected").foregroundStyle(
              .secondary)
          } else {
            Text(
              terminal && !terminalBackendLabel.isEmpty ? "\(name) · \(terminalBackendLabel)" : name
            )
            .lineLimit(2).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 4)
        if section == .live && !id.isEmpty {
          Button(terminal ? "View terminal" : "View screen") { open(target, mode) }
            .disabled(!available || model.resource(sharingQuery).failure != nil)
        }
        if available {
          Menu {
            Text(terminal ? "Select terminal" : "Select screen")
            ForEach(choices, id: \.id) { item in
              Button {
                if let selected = item.id {
                  Task { await select(mode, selected, protect: protected) }
                }
              } label: {
                let label = item["name"]?.string ?? item.id ?? "Unknown"
                if item.id == id { Label(label, systemImage: "checkmark") } else { Text(label) }
              }
            }
            if !id.isEmpty {
              Divider()
              Button(
                protected
                  ? "Allow approved viewers after checking safety" : "Protect for credential entry"
              ) {
                Task { await select(mode, id, protect: !protected) }
              }
            }
          } label: {
            if id.isEmpty {
              Text(terminal ? "Choose terminal…" : "Choose screen…")
            } else {
              Image(systemName: "ellipsis.circle")
            }
          }
          .menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel(terminal ? "Terminal options" : "Screen options")
          .disabled(model.writing || (id.isEmpty && choices.isEmpty))
        }
      }
      if let reason {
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
    do {
      _ = try await model.perform(
        Mutation(
          .sharingSelect, target: target,
          body: .object([
            "mode": .string(mode), "resource_id": .string(id), "protected": .bool(protect),
            "reason": .string("Founder selected the resource to inspect"),
          ]), revision: selection["revision"]?.integer))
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
