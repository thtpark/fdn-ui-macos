import FoundationCore
import SwiftUI

struct FoundationHistorySheet: View {
  let model: AppModel
  let updates: FoundationUpdates
  @Environment(\.dismiss) private var dismiss
  @State private var report: FoundationVersionHistory?
  @State private var local = false
  @State private var loading = true
  @State private var refresh = 0

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Version history").font(.title2.weight(.semibold))
          if let report {
            Text("\(local ? "This Mac" : "Foundation server") · Through \(report.to)")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button {
          refresh += 1
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.plain).disabled(loading).help("Reload version history")
        .accessibilityLabel("Reload version history")
      }.padding(22)
      if loading {
        ProgressView("Loading version history…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let report {
        FoundationHistoryComparison(
          report: report, running: updates.runningVersion,
          available: updates.snapshot?.latestVersion)
      } else {
        ContentUnavailableView {
          Label("Version history unavailable", systemImage: "clock.arrow.circlepath")
        } description: {
          if model.connected && !model.availableCommands.contains("history") {
            Text("Update agent-cli on this Mac and reconnect to compare versions.")
          } else {
            Text("Reload the history or open the published release notes.")
          }
        }
        .padding(.horizontal, 28)
      }
      Divider()
      HStack {
        Link(
          "Published release notes",
          destination: URL(string: "https://github.com/thtpark/fdn/releases")!
        )
        .font(.callout)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .controlSize(.large).padding(.horizontal, 22).padding(.vertical, 14)
    }
    .frame(width: 564, height: 514)
    .background(Color.workspaceCanvas)
    .task(id: refresh) { await load() }
  }

  private func load() async {
    loading = true
    report = nil
    defer { loading = false }
    // Server notes can be newer than this Mac. If the server predates this
    // query, keep the installed CLI's own catalog available and label its source.
    for query in [ReadQuery(.serverHistory), ReadQuery(.foundationHistory)] {
      if query.kind == .serverHistory {
        guard model.connected, model.availableCommands.contains("history") || updates.preview else {
          continue
        }
        await model.load(query)
      } else {
        await model.loadOffline(query)
      }
      guard !Task.isCancelled else { return }
      let state = model.resource(query)
      guard state.failure == nil, let value = state.value,
        let history = try? FoundationVersionHistory(data: value), !history.entries.isEmpty
      else { continue }
      local = query.kind == .foundationHistory
      report = history
      return
    }
  }
}

struct FoundationHistoryComparison: View {
  let report: FoundationVersionHistory
  @State private var after: String
  @State private var through: String

  init(report: FoundationVersionHistory, running: String?, available: String?) {
    self.report = report
    let range = Self.initialRange(report: report, running: running, available: available)
    _after = State(initialValue: range.after)
    _through = State(initialValue: range.through)
  }

  // Start at the running server when an update exists. Once current, include
  // changes folded into the last release from unpublished development builds.
  static func initialRange(
    report: FoundationVersionHistory, running: String?, available: String?
  ) -> (after: String, through: String) {
    let released = report.entries.filter { ["published", "tagged"].contains($0.status) }
    var through =
      report.entries.first { $0.version == available }?.version
      ?? released.last?.version ?? report.to
    if let running, report.entries.contains(where: { $0.version == running }) {
      if let changes = try? report.entries(after: running, through: through), !changes.isEmpty {
        return (running, through)
      }
      through = running
    }
    let previous = report.entries.prefix { $0.version != through }.last {
      ["published", "tagged"].contains($0.status)
    }
    return (previous?.version ?? "", through)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 20) {
        Picker("After", selection: $after) {
          Text("Beginning").tag("")
          ForEach(report.entries.reversed()) { entry in
            Text(entry.version).tag(entry.version)
          }
        }.frame(maxWidth: .infinity).accessibilityIdentifier("history-after")
        Divider().frame(height: 20)
        Picker("Through", selection: $through) {
          ForEach(report.entries.reversed()) { entry in
            Text(entry.version).tag(entry.version)
          }
        }.frame(maxWidth: .infinity).accessibilityIdentifier("history-through")
      }
      .monospacedDigit().padding(12)
      .background(Color.foundationAccent.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
      .padding(.horizontal, 22).padding(.bottom, 10)
      if let changes = try? report.entries(after: after, through: through) {
        if changes.isEmpty {
          empty("Choose different versions to see changes.")
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(changes.reversed()) { entry in
                if entry.id != changes.last?.id { Divider() }
                row(entry)
              }
            }
            .padding(.horizontal, 24)
          }.id([after, through])
        }
      } else {
        empty("Choose an ending version later than the starting version.")
      }
    }
  }

  private func empty(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func row(_ entry: FoundationVersionHistory.Entry) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 9) {
        Text(entry.version).font(.headline.monospacedDigit())
        Text(entry.status.capitalized).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      Text(entry.summary).lineSpacing(2)
      if let notes = entry.migrations, !notes.isEmpty {
        Label("Upgrade guidance", systemImage: "arrow.up.circle")
          .font(.callout.weight(.medium)).foregroundStyle(Color.foundationAccent)
          .padding(.top, 4)
        ForEach(notes.indices, id: \.self) { i in
          Text(notes[i]).font(.callout).foregroundStyle(.secondary)
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    .padding(.vertical, 14)
  }
}
