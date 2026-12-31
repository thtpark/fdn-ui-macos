import FoundationCore
import SwiftUI

struct FoundationUpdatesShortcut: View {
  let model: AppModel
  let updates: FoundationUpdates

  var body: some View {
    Button {
      model.showingFoundationUpdates = true
    } label: {
      HStack(spacing: 9) {
        if updates.busy {
          ProgressView().controlSize(.small).frame(width: 17)
        } else {
          Image(systemName: "arrow.down.circle").frame(width: 17)
        }
        Text(updates.busy ? "Updating…" : "Updates").lineLimit(1)
        Spacer(minLength: 0)
        if updates.failure != nil || updates.snapshot?.state == .blocked {
          Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        } else if !updates.busy, let version = updates.snapshot?.latestVersion, updates.canStart {
          Text(version).font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(Color.foundationAccent).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.foundationAccent.opacity(0.1), in: Capsule())
        }
      }
      .padding(.vertical, 8).padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Foundation updates and installation status")
    .accessibilityLabel("Foundation updates")
    .accessibilityIdentifier("foundation-updates")
  }
}

struct FoundationUpdatesSheet: View {
  let model: AppModel
  let updates: FoundationUpdates
  @Environment(\.dismiss) private var dismiss
  @State private var showingHistory = false
  @State private var showingAgents = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 13) {
        FoundationMark().frame(width: 42, height: 42)
        VStack(alignment: .leading, spacing: 3) {
          Text("Foundation Updates").font(.title2.weight(.semibold))
          Text(subtitle).foregroundStyle(.secondary).font(.callout)
            .accessibilityAddTraits(.updatesFrequently)
        }
        Spacer()
        if updates.busy {
          if let started = updates.startedAt { Text(started, style: .timer).monospacedDigit() }
          ProgressView().controlSize(.small)
        } else {
          Button {
            updates.refresh()
          } label: {
            if updates.checking {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }.frame(width: 24).buttonStyle(.plain).disabled(updates.checking)
            .help("Check for updates").accessibilityLabel("Check for updates")
            .accessibilityIdentifier("refresh-foundation-updates")
          Menu {
            Picker(
              "Server architecture",
              selection: Binding(
                get: { updates.serverPlatform }, set: { updates.changeServerPlatform($0) })
            ) {
              Text("Linux · x86-64").tag("linux-amd64")
              Text("Linux · ARM64").tag("linux-arm64")
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .disabled(
            updates.checking || updates.continuing || updates.preview
              || updates.snapshot?.state == .blocked
          )
          .help("Server architecture").accessibilityLabel("Server architecture")
        }
      }
      .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 20)

      HStack(spacing: 0) {
        version("Running", updates.runningVersion, id: "running", loading: updates.checking)
        Divider().frame(height: 34)
        version(
          "Hosted here", updates.hostedVersion, id: "hosted", loading: !updates.hostedChecked,
          empty: updates.hostedUnavailable ? "Unavailable" : "No release"
        )
        .help("Latest stable Foundation release in this instance’s software catalog")
        Divider().frame(height: 34)
        version(
          "GitHub · stable", updates.snapshot?.latestVersion, id: "github",
          loading: updates.checking,
          highlighted: updates.canStart
        )
        .help("Official release from thtpark/fdn")
      }
      .padding(.vertical, 15)
      .background(Color.foundationAccent.opacity(0.065), in: RoundedRectangle(cornerRadius: 11))
      .padding(.horizontal, 24)

      HStack {
        Text(installationTitle).font(.headline)
        Spacer()
        if let deadline = serverStartDeadline {
          Text("Start by \(deadline, format: .dateTime.hour().minute().second())")
            .font(.callout.weight(.medium)).monospacedDigit()
            .accessibilityIdentifier("foundation-server-start-deadline")
        } else if updates.busy {
          let done = updates.targets.filter { !$0.needsUpdate }.count
          Text("\(done) of \(updates.targets.count) current").font(.callout).foregroundStyle(
            .secondary)
        } else if let checked = updates.checkedAt {
          Text("Checked \(checked, style: .time)").font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 8)
      ScrollView {
        VStack(spacing: 0) {
          if updates.targets.isEmpty {
            HStack(spacing: 10) {
              if updates.checking { ProgressView().controlSize(.small) }
              Text(updates.checking ? "Reading installed versions…" : "No verified inventory")
                .foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 142)
          }
          ForEach(Array(updates.targets.enumerated()), id: \.element.id) { index, target in
            if index != 0 { Divider().padding(.leading, 34) }
            installation(target, index: index)
          }
          if let manual = updates.snapshot?.manualAccounts, !manual.isEmpty {
            Divider()
            Text("Manual accounts excluded · \(manual.joined(separator: ", "))")
              .font(.callout).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
          }
          if updates.snapshot?.inventoryComplete == false, updates.checking {
            ProgressView().controlSize(.small).padding(14)
          }
        }.padding(.horizontal, 24)
      }
      .frame(minHeight: updates.automaticWorkers ? 96 : 175, maxHeight: .infinity)
      if updates.automaticWorkers {
        agentUpdates.padding(.horizontal, 24)
      }
      if let note {
        Label(note, systemImage: isWarning ? "exclamationmark.triangle" : "info.circle")
          .font(.callout).foregroundStyle(isWarning ? Color.orange : Color.secondary)
          .multilineTextAlignment(.leading).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 24).padding(.vertical, 12)
      }
      Divider()
      HStack(spacing: 12) {
        Button {
          showingHistory = true
        } label: {
          Label("Version history", systemImage: "clock.arrow.circlepath")
        }
        .font(.callout).buttonStyle(.link)
        .accessibilityIdentifier("foundation-version-history")
        Link("Release notes", destination: releaseURL).font(.callout)
        Spacer()
        Button(updates.busy ? "Hide" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if showsPrimaryAction {
          let offered = updates.snapshot
          Button(actionTitle) {
            Task {
              guard updates.snapshot == offered else { return }
              await model.updateFoundation()
            }
          }.buttonStyle(.borderedProminent).tint(.foundationAccent)
            .disabled(!model.mayUpdateFoundation)
            .accessibilityIdentifier(actionID)
        }
      }.controlSize(.large).padding(.horizontal, 24).padding(.vertical, 16)
    }
    .frame(width: 586, height: sheetHeight).background(Color.workspaceCanvas)
    .sheet(isPresented: $showingHistory) {
      FoundationHistorySheet(model: model, updates: updates)
    }
    .onAppear { if !updates.busy && !updates.checking { updates.refresh() } }
    .onDisappear { updates.showAgentProgress(false) }
  }

  var sheetHeight: CGFloat {
    if updates.automaticWorkers {
      return (updates.showingAgentProgress ? 568 : 496) - (note == nil ? 38 : 0)
    }
    return updates.snapshot == nil ? 496 : 596
  }

  var installationTitle: String {
    if updates.automaticWorkers { return "Installation" }
    if updates.snapshot?.isAgentTransition == true { return "One-time transition" }
    return "Installations"
  }

  var showsPrimaryAction: Bool {
    !updates.upToDate && !(updates.isSecondaryFounderDevice && updates.remoteUpToDate)
      && !updates.busy
  }

  var actionTitle: String {
    if updates.snapshot?.canRetryServer == true { return "Retry Update" }
    if updates.snapshot?.hasCapacityFailure == true { return "Recover Update" }
    if !updates.isSecondaryFounderDevice, updates.automaticWorkers,
      updates.snapshot?.server.needsUpdate == false
    {
      return "Finish on This Mac"
    }
    return updates.continuing ? "Continue Update" : "Update Foundation"
  }

  private var actionID: String {
    if updates.snapshot?.canRetryServer == true { return "retry-foundation-update" }
    if updates.snapshot?.hasCapacityFailure == true { return "recover-foundation-update" }
    return "start-foundation-update"
  }

  private var serverStartDeadline: Date? {
    guard updates.failure == nil, let snapshot = updates.snapshot, snapshot.state == .running,
      snapshot.server.phase == "waiting", let deadline = snapshot.serverStartDeadline
    else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(deadline))
  }

  private var releaseURL: URL {
    let url = URL(string: "https://github.com/thtpark/fdn/releases")!
    if let version = updates.snapshot?.latestVersion,
      version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
    {
      return url.appendingPathComponent("tag/v" + version)
    }
    return url.appendingPathComponent("latest")
  }

  private var isWarning: Bool {
    updates.failure != nil || updates.snapshot?.state == .blocked || updates.needsLocalHelper
  }
  var subtitle: String {
    if let step = updates.stage { return step }
    if serverStartDeadline != nil { return "Waiting for active work or assistance to finish" }
    if updates.busy { return "Updating through Foundation…" }
    if let snapshot = updates.snapshot, snapshot.canRetryServer, updates.canStart {
      return snapshot.canRetryServerWait
        ? "The server update timed out before installation"
        : "Free backup space on the Foundation server before retrying"
    }
    if updates.snapshot?.mayRecover == true, updates.canStart {
      return "Ready to recover one worker"
    }
    if isWarning { return "Update needs attention" }
    if updates.upToDate {
      return updates.automaticWorkers
        ? "Foundation and Founder are up to date"
        : "Foundation, Founder and AI workers are up to date"
    }
    if updates.isSecondaryFounderDevice, updates.remoteUpToDate {
      return updates.automaticWorkers
        ? "Foundation server is up to date"
        : "Foundation server and AI workers are up to date"
    }
    if !updates.isSecondaryFounderDevice, updates.automaticWorkers,
      updates.snapshot?.server.needsUpdate == false
    {
      return "Foundation is current. Finish on this Mac."
    }
    if updates.continuing { return "Ready to continue" }
    if let snapshot = updates.snapshot, snapshot.server.needsUpdate {
      return "Foundation \(snapshot.latestVersion) is available"
    }
    return updates.isSecondaryFounderDevice
      ? "Foundation and secondary device" : "Foundation and this Mac"
  }
  var note: String? {
    if updates.preview { return "Preview only. No installations will change." }
    if let failure = updates.failure { return failure }
    if serverStartDeadline != nil {
      return
        "Installation hasn’t started. New tasks are on hold. If the deadline passes, Foundation releases the hold."
    }
    if updates.snapshot?.canRetryServerWait == true, updates.canStart {
      return "New tasks can start again. Retry when active work and assistance finish."
    }
    if let reason = updates.snapshot?.message, !reason.isEmpty { return reason }
    if updates.needsLocalHelper { return "This Mac build is missing the signed Founder updater." }
    if updates.busy, updates.automaticWorkers, updates.remoteOnly {
      return "Foundation is updating on the server. You can quit and check back later."
    }
    if updates.busy, updates.snapshot?.followServer == true,
      updates.snapshot?.state == .running
    {
      if updates.monitoring {
        return updates.isSecondaryFounderDevice
          ? "Foundation is managing the remote updates. Update the original Founder on its enrolled Mac."
          : "Foundation is managing the remote updates. Continue here afterward to check the Founder."
      }
      if updates.remoteOnly {
        return "Foundation is managing the workers. You can close the app and check back later."
      }
      return
        "Workers update independently after server verification. Keep this Mac awake for the Founder."
    }
    if updates.busy { return "Keep this Mac awake and connected. You can hide this window." }
    if updates.checking { return nil }
    if updates.isSecondaryFounderDevice, updates.remoteUpToDate {
      return updates.snapshot?.founder.needsUpdate == true
        ? "Local Founder updates run only on the original enrolled Mac. Finish there, and update this device’s CLI separately."
        : "Local Founder updates run only on the original enrolled Mac. Verify the original Founder installation there if needed."
    }
    if model.actor?.mode != "manual" { return "Switch the Founder to manual mode to update." }
    if updates.upToDate { return nil }
    if model.chatBusy { return "Wait for your current chat to finish." }
    if !model.observingReady { return "Waiting for the Founder connection." }
    if updates.isSecondaryFounderDevice {
      if updates.automaticWorkers {
        return updates.snapshot?.founder.needsUpdate == true
          ? "Updates Foundation on the server. Finish updating the original Founder on its enrolled Mac, and update this device’s CLI separately."
          : "Updates Foundation on the server. Finish updating the original Founder on its enrolled Mac."
      }
      return
        "Updates Foundation and eligible AI workers remotely. Finish updating the original Founder on its enrolled Mac."
    }
    if updates.automaticWorkers {
      if updates.snapshot?.founder.needsUpdate == true {
        return updates.snapshot?.server.needsUpdate == true
          ? "Keep this Mac awake until the Founder finishes updating."
          : "Only the Founder on this Mac needs to update."
      }
      return nil
    }
    if updates.snapshot?.isAgentTransition == true {
      return
        "Each AI agent needs this version to update itself. Keep this Mac awake until all installations finish."
    }
    if updates.snapshot?.followServer == true {
      return
        "Installs the official GitHub release. After server verification, each AI worker updates independently and returns to AI mode."
    }
    return
      "Installs the official GitHub release. Foundation pauses work during maintenance and restores prior agent modes after verification."
  }

  private var agentUpdates: some View {
    VStack(alignment: .leading, spacing: 9) {
      Divider()
      HStack(spacing: 12) {
        Image(systemName: "arrow.triangle.2.circlepath").font(.title3)
          .frame(width: 22).foregroundStyle(.secondary)
        Text("AI agents update automatically").fontWeight(.medium)
        Spacer()
        Button {
          updates.showAgentProgress(!updates.showingAgentProgress)
        } label: {
          HStack(spacing: 5) {
            Text(updates.showingAgentProgress ? "Hide progress" : "Show progress")
            Image(systemName: updates.showingAgentProgress ? "chevron.up" : "chevron.down")
              .font(.caption.weight(.medium))
          }
        }
        .buttonStyle(.link).accessibilityIdentifier("toggle-foundation-agent-progress")
      }
      Text("Once Foundation verifies the release, idle agents update at their next check-in.")
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true).padding(.leading, 34)
      if updates.showingAgentProgress {
        Button("Agent details") { showingAgents = true }
          .buttonStyle(.link).disabled(model.operationsSession == nil)
          .sheet(isPresented: $showingAgents) { OperationsView(model: model, fromUpdates: true) }
        agentProgress.padding(.leading, 34)
          .task(id: updates.fleetObservationID) { await updates.observeFleet() }
      }
    }
    .padding(.bottom, 6)
  }

  @ViewBuilder private var agentProgress: some View {
    VStack(alignment: .leading, spacing: 7) {
      if let report = updates.fleetStatus {
        let eligible = report.total - report.manual
        let current = report.current + report.verified
        HStack {
          if eligible > 0 {
            Text("\(current) of \(eligible) current").fontWeight(.medium)
              .help("\(report.verified) verified installations included")
          } else {
            Text("No active AI agents").foregroundStyle(.secondary)
          }
          Spacer()
          if let version = updates.runningVersion {
            Text("Foundation \(version)").foregroundStyle(.secondary)
          }
        }
        if eligible > 0 {
          ProgressView(value: Double(current), total: Double(eligible))
            .tint(.foundationAccent).accessibilityHidden(true)
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) { counts(report) }
          VStack(alignment: .leading, spacing: 3) { counts(report) }
        }
        .font(.caption).foregroundStyle(.secondary)
      } else if updates.fleetUnavailable {
        Text("Agent progress is unavailable.")
          .foregroundStyle(.secondary)
      } else {
        HStack {
          ProgressView().controlSize(.mini)
          Text("Loading agent progress…").foregroundStyle(.secondary)
        }
      }
    }
    .font(.callout).monospacedDigit()
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("foundation-worker-status")
  }

  @ViewBuilder private func counts(_ report: FoundationFleetStatus) -> some View {
    if report.updating > 0 { Text("\(report.updating) updating") }
    if report.waiting > 0 {
      Text("\(report.waiting) waiting").help("No matching release verification yet")
    }
    if report.blocked > 0 { Text("\(report.blocked) blocked").foregroundStyle(.orange) }
    if report.manual > 0 { Text("\(report.manual) manual · excluded") }
  }

  private func version(
    _ label: String, _ value: String?, id: String, loading: Bool,
    empty: String = "Unavailable", highlighted: Bool = false
  ) -> some View {
    VStack(spacing: 6) {
      Text(label).font(.callout).foregroundStyle(.secondary)
      if let value {
        Text(value).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
          .foregroundStyle(highlighted ? Color.foundationAccent : .primary).textSelection(.enabled)
          .lineLimit(1).minimumScaleFactor(0.75)
      } else {
        Text(loading ? "Checking…" : empty).foregroundStyle(.secondary).frame(height: 23)
      }
    }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
      .accessibilityIdentifier("foundation-version-" + id)
  }

  private func installation(_ target: FoundationUpdateTarget, index: Int) -> some View {
    let status = presentation(target)
    let symbol =
      index == 0
      ? "server.rack"
      : (index == 1
        ? (updates.isSecondaryFounderDevice ? "laptopcomputer.and.iphone" : "person.crop.circle")
        : (target.platform.hasPrefix("darwin") ? "laptopcomputer" : "desktopcomputer"))
    return HStack(spacing: 12) {
      Image(systemName: symbol).font(.title3).frame(width: 22).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text(installationName(target, index: index)).fontWeight(.medium).lineLimit(1)
          .help(target.name)
        if let count = target.officialRollbacks {
          let extra = target.protectedArchives ?? 0
          Text(
            (count == 1 ? "1 rollback" : "\(count) rollbacks")
              + (extra > 0 ? " · \(extra) protected" : "")
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 8)
      Text(target.version).monospacedDigit().foregroundStyle(.secondary)
        .help(target.commit).textSelection(.enabled)
      HStack(spacing: 6) {
        if status.spinning {
          ProgressView().controlSize(.mini)
        } else {
          Image(systemName: status.icon)
        }
        Text(status.label).font(.callout.weight(.medium))
      }.foregroundStyle(status.color).frame(width: 128, alignment: .trailing)
    }
    .frame(minHeight: 46).padding(.vertical, 1).accessibilityElement(children: .combine)
  }

  func installationName(_ target: FoundationUpdateTarget, index: Int) -> String {
    if index == 1, updates.isSecondaryFounderDevice {
      return "Secondary Founder device"
    }
    guard updates.automaticWorkers else { return target.name }
    return index == 0 ? "Foundation server" : "Founder on this Mac"
  }

  func presentation(_ row: FoundationUpdateTarget) -> (
    label: String, icon: String, color: Color, spinning: Bool
  ) {
    if updates.isSecondaryFounderDevice, row.id == updates.binding.agentID {
      if !row.needsUpdate { return ("Current", "checkmark.circle.fill", .green, false) }
      return ("Manual update", "info.circle", .secondary, false)
    }
    switch row.phase {
    case "failed", "blocked", "denied", "declined", "deferred":
      return ("Needs attention", "exclamationmark.circle", .orange, false)
    case "executing", "installing": return ("Installing", "", .foundationAccent, true)
    case "preparing", "preflight", "checking": return ("Checking", "", .foundationAccent, true)
    case "separate" where updates.automaticWorkers && updates.snapshot?.server.needsUpdate == true:
      return ("After server", "arrow.turn.down.right", .secondary, false)
    case "recoverable": return ("Recovery ready", "arrow.clockwise", .foundationAccent, false)
    case "verify-local": return ("Check receipt", "doc.text.magnifyingglass", .secondary, false)
    case "verifying", "installed": return ("Verifying", "", .foundationAccent, true)
    case "queued", "waiting", "accepted": return ("Waiting", "clock", .secondary, false)
    default:
      if !row.needsUpdate { return ("Current", "checkmark.circle.fill", .green, false) }
      if updates.busy { return ("Waiting", "clock", .secondary, false) }
      return ("Update available", "arrow.up.circle", .foundationAccent, false)
    }
  }
}
