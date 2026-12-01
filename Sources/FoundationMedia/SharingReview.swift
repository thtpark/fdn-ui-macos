import FoundationCore
import SwiftUI

public struct SharingReview: View {
  private let model: AppModel
  private let open: (String, String) -> Void
  private let allowsOpening: Bool
  @State private var target: String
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
    model: AppModel, target: String = "", allowsOpening: Bool = true,
    open: @escaping (String, String) -> Void
  ) {
    self.model = model
    self.open = open
    self.allowsOpening = allowsOpening
    _target = State(initialValue: target)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Live terminal & screen sharing").font(.headline)
      Text(
        "Founder viewing is permanent (no timed expiry) and does not occupy execution. Enable input inside the viewer for mouse, keyboard, and clipboard control; all bytes pass through Foundation."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      Picker("Target", selection: $target) {
        Text("Choose an agent").tag("")
        ForEach(
          model.agents.filter { $0.id != model.actor?.id && $0["active"]?.boolean == true },
          id: \.id
        ) { agent in
          Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
        }
      }
      if !target.isEmpty {
        if let message = model.resource(sharingQuery).failure {
          Text(message).foregroundStyle(.red)
        }
        HStack {
          Button("View terminal") { open(target, "tmux") }
            .disabled(!available || !allowsOpening || selectedTerminalID.isEmpty)
          Button("View screen") { open(target, "vnc") }
            .disabled(!available || !allowsOpening || selectedScreenID.isEmpty)
        }
        HStack {
          Menu("Select terminal") {
            ForEach(terminals, id: \.id) { terminal in
              Button(terminal["name"]?.string ?? "Terminal") {
                Task {
                  await select(
                    "tmux", terminal.id ?? "", protect: selection["protected"]?.boolean ?? false)
                }
              }
            }
          }.disabled(!available || model.writing || terminals.isEmpty)
          Menu("Select screen") {
            ForEach(screens, id: \.id) { screen in
              Button(screen["name"]?.string ?? "Screen") {
                Task {
                  await select(
                    "vnc", screen.id ?? "", protect: selection["protected"]?.boolean ?? false)
                }
              }
            }
          }.disabled(!available || model.writing || screens.isEmpty)
        }
        let terminalSummary =
          selectedTerminalID.isEmpty
          ? "unavailable"
          : (terminalBackendLabel.isEmpty
            ? selectedTerminalID : "\(selectedTerminalID) (\(terminalBackendLabel))")
        let screenSummary = selectedScreenID.isEmpty ? "unavailable" : selectedScreenID
        Text("Selected terminal: \(terminalSummary) · screen: \(screenSummary)")
          .font(.caption)
        if let terminalReason = terminalUnavailableReason {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .font(.caption)
            VStack(alignment: .leading, spacing: 2) {
              Text("Why View terminal is unavailable")
                .font(.caption.weight(.semibold))
              Text(terminalReason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }
        if let screenReason = screenUnavailableReason {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "display.trianglebadge.exclamationmark")
              .foregroundStyle(.orange)
              .font(.caption)
            VStack(alignment: .leading, spacing: 2) {
              Text("Why View screen is unavailable")
                .font(.caption.weight(.semibold))
              Text(screenReason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }
        if selection["protected"]?.boolean == true {
          Label("Protected credential view: human Founder only", systemImage: "lock.shield")
          Button("Allow approved viewers after checking this screen is safe") {
            Task { await select("vnc", selectedScreenID, protect: false) }
          }.disabled(!available || model.writing || selectedScreenID.isEmpty)
        } else {
          Button("Protect selected terminal before credential entry") {
            Task { await select("tmux", selectedTerminalID, protect: true) }
          }.disabled(!available || model.writing || selectedTerminalID.isEmpty)
          Button("Protect selected screen before credential entry") {
            Task { await select("vnc", selectedScreenID, protect: true) }
          }.disabled(!available || model.writing || selectedScreenID.isEmpty)
        }
        if selection["protected"]?.boolean == true && !selectedTerminalID.isEmpty {
          Button("Allow approved viewers after checking this terminal is safe") {
            Task { await select("tmux", selection["terminal_id"]?.string ?? "", protect: false) }
          }.disabled(!available || model.writing)
        }
        if sessions.isEmpty {
          Text(
            "No live sharing sessions. Execution output is view-only; select a managed shell terminal for an input handoff."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(sessions, id: \.id) { session in
          VStack(alignment: .leading, spacing: 6) {
            EntityText(
              "\(model.name(for: session["requester_id"]?.string)) / \(session["mode"]?.string ?? "") / \(session.id ?? "")"
            )
            .font(.caption).textSelection(.enabled)
            if let expiry = session["expires_at"]?.integer {
              Text(
                expiry > 0
                  ? "Expires \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted())"
                  : ((session["grant_id"]?.string ?? "").isEmpty ? "Permanent" : "Expired")
              )
              .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
              Text(
                session["input_granted"]?.boolean == true
                  ? "Input granted"
                  : ((session["input_requested_by"]?.string ?? "").isEmpty
                    ? "View only" : "Waiting for task-safe handoff")
              )
              .font(.caption)
              Button("Request input") { Task { await input(session, release: false) } }
                .disabled(
                  !available || model.writing
                    || !(session["input_requested_by"]?.string ?? "").isEmpty)
              Button("Release input") { Task { await input(session, release: true) } }
                .disabled(
                  !available || model.writing
                    || (session["input_requested_by"]?.string ?? "").isEmpty)
            }
          }
        }
        DisclosureGroup("One-time delegate approval - fixed expiry, maximum 24 hours") {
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
      if !available {
        Text(
          "Connect as Founder with a compatible sharing-enabled CLI/runtime. Viewing needs no manual-mode change; physical display and backend readiness remain separate prerequisites."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: target) {
      let queries =
        [ReadQuery(.agents), ReadQuery(.grants)]
        + (target.isEmpty ? [] : [sharingQuery, sessionsQuery])
      for query in queries { model.retainObservation(query) }
      defer { for query in queries { model.releaseObservation(query) } }
      for query in queries { await model.load(query) }
      while !Task.isCancelled { do { try await Task.sleep(for: .seconds(3600)) } catch { break } }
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
      await model.load(sharingQuery)
    } catch { failure = error.localizedDescription }
  }
  private func input(_ session: JSONValue, release: Bool) async {
    do {
      _ = try await model.perform(
        Mutation(
          release ? .sharingReleaseInput : .sharingInput, target: session.id ?? "",
          revision: session["revision"]?.integer))
      await model.load(sessionsQuery)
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
      await model.load(ReadQuery(.grants))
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
      await model.load(ReadQuery(.grants))
    } catch { failure = error.localizedDescription }
  }
}
