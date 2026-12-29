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
        Text(updates.automaticWorkers ? "Server and Founder" : "Installations").font(.headline)
        Spacer()
        if updates.busy {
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
          if updates.automaticWorkers {
            Divider()
            workers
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
      .frame(minHeight: 175, maxHeight: .infinity)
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
        Link("Release notes", destination: releaseURL).font(.callout)
        Spacer()
        Button(updates.busy ? "Hide" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if !updates.upToDate && !updates.busy {
          Button(
            updates.snapshot?.hasCapacityFailure == true
              ? "Recover Update" : (updates.continuing ? "Continue Update" : "Update Foundation")
          ) {
            Task { await model.updateFoundation() }
          }.buttonStyle(.borderedProminent).tint(.foundationAccent)
            .disabled(!model.mayUpdateFoundation)
            .accessibilityIdentifier(
              updates.snapshot?.hasCapacityFailure == true
                ? "recover-foundation-update" : "start-foundation-update")
        }
      }.controlSize(.large).padding(.horizontal, 24).padding(.vertical, 16)
    }
    .frame(width: 586, height: 596).background(Color.workspaceCanvas)
    .onAppear { if !updates.busy && !updates.checking { updates.refresh() } }
    .task(id: updates.fleetObservationID) { await updates.observeFleet() }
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
  private var subtitle: String {
    if let step = updates.stage { return step }
    if updates.busy { return "Updating through Foundation…" }
    if updates.snapshot?.mayRecover == true, updates.canStart {
      return "Ready to recover one worker"
    }
    if isWarning { return "Update needs attention" }
    if updates.upToDate {
      return updates.automaticWorkers
        ? "Foundation and Founder are up to date"
        : "Foundation, Founder and AI workers are up to date"
    }
    if updates.continuing { return "Ready to continue" }
    if let version = updates.snapshot?.latestVersion, updates.canStart {
      return "Foundation \(version) is available"
    }
    return "Server, Founder and AI workers"
  }
  private var note: String? {
    if updates.preview { return "Preview only. No installations will change." }
    if let failure = updates.failure { return failure }
    if let reason = updates.snapshot?.message, !reason.isEmpty { return reason }
    if updates.needsLocalHelper { return "This Mac build is missing the signed Founder updater." }
    if updates.busy, updates.automaticWorkers, updates.remoteOnly {
      return "Foundation is updating on the server. You can quit and check back later."
    }
    if updates.busy, updates.snapshot?.followServer == true,
      updates.snapshot?.state == .running
    {
      if updates.monitoring {
        return
          "Foundation is managing the remote updates. Continue here afterward to check the Founder."
      }
      if updates.remoteOnly {
        return "Foundation is managing the workers. You can close the app and check back later."
      }
      return
        "Workers update independently after server verification. Keep this Mac awake for the Founder."
    }
    if updates.busy { return "Keep this Mac awake and connected. You can hide this window." }
    if updates.checking { return nil }
    if model.actor?.mode != "manual" { return "Switch the Founder to manual mode to update." }
    if updates.upToDate { return nil }
    if model.chatBusy { return "Wait for your current chat to finish." }
    if !model.observingReady { return "Waiting for the Founder connection." }
    if updates.automaticWorkers {
      return updates.snapshot?.server.needsUpdate == true
        ? "Update Foundation first, then the Founder on this Mac. Keep this Mac awake until both verify."
        : "The server is current. Continue to finish updating the Founder on this Mac."
    }
    if updates.snapshot?.followServer == true {
      return
        "Installs the official GitHub release. After server verification, each AI worker updates independently and returns to AI mode."
    }
    return
      "Installs the official GitHub release. Foundation pauses work during maintenance and restores prior agent modes after verification."
  }

  private var workers: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 12) {
        Image(systemName: "desktopcomputer").frame(width: 22).foregroundStyle(.secondary)
        Text("AI workers").fontWeight(.medium)
        Spacer()
        if let report = updates.fleetStatus {
          let eligible = report.total - report.manual
          if eligible > 0 {
            Text("\(report.current + report.verified) of \(eligible) current").monospacedDigit()
              .help("Includes workers already current and those that verified this release")
          } else {
            Text("No active AI workers").foregroundStyle(.secondary)
          }
        } else {
          Text(updates.fleetUnavailable ? "Status unavailable" : "Checking…").foregroundStyle(
            .secondary)
        }
      }
      if let report = updates.fleetStatus {
        HStack(spacing: 12) {
          Text("\(report.verified) verified")
          Text("\(report.updating) updating")
          Text("\(report.waiting) waiting").help("No matching release verification yet")
          Text("\(report.blocked) blocked")
            .foregroundStyle(report.blocked > 0 ? Color.orange : Color.secondary)
          Text("\(report.manual) manual")
        }
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .padding(.leading, 34)
      }
      Text(
        "After Foundation verifies the release, eligible AI workers update at check-in, even if they join later. Manual and disabled accounts stay unchanged."
      )
      .font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true).padding(.leading, 34)
    }
    .padding(.vertical, 12).accessibilityElement(children: .combine)
    .accessibilityIdentifier("foundation-worker-status")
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
        ? "person.crop.circle"
        : (target.platform.hasPrefix("darwin") ? "laptopcomputer" : "desktopcomputer"))
    return HStack(spacing: 12) {
      Image(systemName: symbol).font(.title3).frame(width: 22).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text(target.name).fontWeight(.medium).lineLimit(1).help(target.name)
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

  private func presentation(_ row: FoundationUpdateTarget) -> (
    label: String, icon: String, color: Color, spinning: Bool
  ) {
    switch row.phase {
    case "failed", "blocked", "denied", "declined", "deferred":
      return ("Needs attention", "exclamationmark.circle", .orange, false)
    case "executing", "installing": return ("Installing", "", .foundationAccent, true)
    case "preparing", "preflight", "checking": return ("Checking", "", .foundationAccent, true)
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
