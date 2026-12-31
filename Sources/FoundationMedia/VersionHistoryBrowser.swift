import FoundationCore
import SwiftUI

/// Keep a single live page. Only opaque cursors survive a move to an older page.
public struct VersionHistoryBrowser: View {
  private let model: AppModel
  private let running, available: String?
  private struct Scope: Hashable {
    let settings: ConnectionSettings
    let identity: IdentityBinding?
    let connected: Bool
  }

  public init(model: AppModel, running: String? = nil, available: String? = nil) {
    self.model = model
    self.running = running
    self.available = available
  }

  public var body: some View {
    HistoryReader(model: model, running: running, available: available)
      .id(Scope(settings: model.settings, identity: model.binding, connected: model.connected))
  }
}

private struct HistoryReader: View {
  private enum Source: String {
    case server = "Server"
    case device = "On device"
    case saved = "Saved pages"
  }
  private enum Field { case start, end }
  private struct Selection: Equatable {
    var source: Source
    var view = FoundationVersionHistory.View.releases
    var after = ""
    var through = ""
    var cursors: [String] = []
    var revision = 0

    var kind: ReadQuery.Kind { source == .server ? .serverHistory : .foundationHistory }
    var query: ReadQuery {
      ReadQuery(kind, cursor: cursors.last ?? "", start: after, end: through, view: view)
    }
  }

  let model: AppModel
  let running, available: String?
  @State private var selection: Selection
  @State private var loaded: Selection?
  @State private var page: FoundationVersionHistory?
  @State private var saved: [SavedHistoryPage] = []
  @State private var savedIndex = 0
  @State private var error: String?
  @State private var initialOpen = true
  @State private var draftStart = ""
  @State private var draftEnd = ""
  @FocusState private var editing: Field?
  @State private var suggestions: [String] = []

  init(model: AppModel, running: String?, available: String?) {
    self.model = model
    self.running = running
    self.available = available
    _selection = State(initialValue: Selection(source: model.connected ? .server : .device))
  }

  private var snapshot: SavedHistoryPage? {
    selection.source == .saved && saved.indices.contains(savedIndex) ? saved[savedIndex] : nil
  }

  var body: some View {
    let current = selection
    let search = suggestionQuery
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        sources
        if selection.source != .saved { filters }
        if loaded != selection {
          ProgressView("Loading history…").frame(maxWidth: .infinity).padding()
        } else if let error {
          Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
        } else if let report = snapshot?.report ?? page {
          results(report)
        } else {
          Text("Open a server page to save it for offline reading.").foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 12)
      .padding(.horizontal, 20)
    }
    .id([String(selection.cursors.count), selection.source.rawValue])
    .task(id: current) { await load(current) }
    .task(id: search) { await suggest(search) }
  }

  private var sources: some View {
    HStack {
      Picker(
        "Source",
        selection: Binding(
          get: { selection.source },
          set: { source in
            initialOpen = false
            editing = nil
            draftStart = ""
            draftEnd = ""
            selection = Selection(source: source)
          })
      ) {
        if model.connected { Text(Source.server.rawValue).tag(Source.server) }
        Text(Source.device.rawValue).tag(Source.device)
        Text(Source.saved.rawValue).tag(Source.saved)
      }.pickerStyle(.menu).fixedSize()
      Spacer()
      if selection.source != .saved {
        Button("Reset") {
          editing = nil
          draftStart = ""
          draftEnd = ""
          selection = Selection(source: selection.source)
        }
        .disabled(
          draftStart.isEmpty && draftEnd.isEmpty && selection == Selection(source: selection.source)
        )
      }
      Button {
        selection.cursors.removeAll()
        selection.revision += 1
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .accessibilityLabel("Reload version history")
    }
    .buttonStyle(.borderless)
  }

  @ViewBuilder private var filters: some View {
    Picker(
      "History view",
      selection: Binding(
        get: { selection.view },
        set: {
          selection.view = $0
          selection.cursors.removeAll()
        })
    ) {
      ForEach(FoundationVersionHistory.View.allCases, id: \.self) { view in
        Text(view.title).tag(view)
      }
    }.pickerStyle(.segmented).labelsHidden()
    HStack(alignment: .bottom) {
      field(.start, "After", "Beginning", $draftStart)
      field(.end, "Through", "Latest", $draftEnd)
      Button("Compare") { apply() }.buttonStyle(.borderedProminent)
    }
    if editing != nil, !suggestions.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack {
          ForEach(suggestions, id: \.self) { version in
            Button(version) {
              if editing == .start { draftStart = version } else { draftEnd = version }
              editing = nil
            }.buttonStyle(.bordered)
          }
        }
      }
    } else if let running, let available,
      running.compare(available, options: .numeric) == .orderedAscending
    {
      Button("Compare update \(running) → \(available)") {
        draftStart = running
        draftEnd = available
        apply()
      }.buttonStyle(.borderless)
    }
  }

  private func field(_ kind: Field, _ label: String, _ hint: String, _ text: Binding<String>)
    -> some View
  {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField(hint, text: text)
        #if os(iOS)
          .textInputAutocapitalization(.never)
        #endif
        .textFieldStyle(.roundedBorder)
        .monospacedDigit().autocorrectionDisabled()
        .focused($editing, equals: kind).onSubmit(apply)
        .accessibilityLabel(label)
        .accessibilityIdentifier(kind == .start ? "history-start" : "history-end")
    }
  }

  private func apply() {
    editing = nil
    selection.after = draftStart.trimmingCharacters(in: .whitespacesAndNewlines)
    selection.through = draftEnd.trimmingCharacters(in: .whitespacesAndNewlines)
    selection.cursors.removeAll()
    selection.revision += 1
  }

  @ViewBuilder private func results(_ report: FoundationVersionHistory) -> some View {
    if let snapshot {
      Picker("Saved page", selection: $savedIndex) {
        ForEach(saved.indices, id: \.self) { index in
          let history = saved[index].report
          Text(
            "\(history.view.title) · \(history.entries.last?.version ?? "") – \(history.entries.first?.version ?? "")"
          ).tag(index)
        }
      }
      Text("Saved \(snapshot.savedAt.formatted())").font(.caption).foregroundStyle(.secondary)
    } else if report.partial {
      Label(
        "Recent history only · \(report.earliest) – \(report.latest)", systemImage: "internaldrive"
      )
      .foregroundStyle(.secondary).font(.callout)
    }
    Text(report.summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
    if report.entries.isEmpty {
      Text("No changes match this selection.").foregroundStyle(.secondary)
    } else {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(report.entries) { entry in
          Divider()
          row(entry)
        }
      }
      if selection.source != .saved {
        HStack {
          Button("Newer") { selection.cursors.removeLast() }
            .disabled(selection.cursors.isEmpty)
          Spacer()
          Text("Page \(selection.cursors.count + 1) · \(report.total) results")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button("Older") {
            if let next = report.nextCursor { selection.cursors.append(next) }
          }.disabled((report.nextCursor ?? "").isEmpty)
        }.buttonStyle(.bordered)
      }
    }
  }

  private func row(_ entry: FoundationVersionHistory.Entry) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(entry.version).font(.headline.monospacedDigit())
        Text(entry.status.capitalized).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      Text(entry.summary)
      if let notes = entry.migrations, !notes.isEmpty {
        Label("Upgrade guidance", systemImage: "arrow.up.circle")
          .font(.callout.weight(.medium)).foregroundStyle(.tint)
        ForEach(notes.indices, id: \.self) { i in
          Text(notes[i]).font(.callout).foregroundStyle(.secondary)
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
  }

  private var suggestionQuery: ReadQuery? {
    guard let editing, selection.source != .saved else { return nil }
    var prefix = editing == .start ? draftStart : draftEnd
    if prefix.hasPrefix("v") { prefix.removeFirst() }
    guard !prefix.isEmpty else { return nil }
    return ReadQuery(selection.kind, limit: 6, view: .releases, search: prefix)
  }

  private func suggest(_ query: ReadQuery?) async {
    suggestions = []
    guard let query else { return }
    do {
      try await Task.sleep(for: .milliseconds(250))
      let matches = try await model.historyPage(query)
      guard !Task.isCancelled, query == suggestionQuery else { return }
      suggestions = matches.entries.map(\.version)
    } catch { /* The exact version can still be entered manually. */  }
  }

  private func load(_ request: Selection) async {
    do {
      if request.source == .saved {
        let pages = await model.savedHistory()
        guard !Task.isCancelled, request == selection else { return }
        savedIndex = 0
        saved = pages
        page = nil
      } else {
        let result = try await model.historyPage(request.query)
        guard !Task.isCancelled, request == selection else { return }
        saved = []
        page = result
      }
      error = nil
    } catch {
      guard !Task.isCancelled, request == selection else { return }
      // Fallback is limited to the initial open. Never switch archives within a comparison.
      if initialOpen, request == Selection(source: .server) {
        initialOpen = false
        selection = Selection(source: .device)
        return
      }
      self.error = error.localizedDescription
      page = nil
    }
    initialOpen = false
    loaded = request
  }
}
