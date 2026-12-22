import FoundationCore
import FoundationMedia
import SwiftUI

extension Color {
  static let foundationAccent = Color(
    nsColor: NSColor(name: "FoundationAccent") { appearance in
      if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
        return NSColor(srgbRed: 0.65, green: 0.58, blue: 0.89, alpha: 1)
      }
      return NSColor(srgbRed: 0.34, green: 0.27, blue: 0.58, alpha: 1)
    })
  static let workspaceCanvas = Color(nsColor: .windowBackgroundColor)
}

struct WorkspaceCard<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 14) { content }
      .padding(20)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background, in: RoundedRectangle(cornerRadius: 12))
  }
}

struct PageHeading<Actions: View>: View {
  let title: String
  var subtitle: String? = nil
  @ViewBuilder var actions: Actions
  var body: some View {
    HStack(alignment: .top, spacing: 20) {
      VStack(alignment: .leading, spacing: 8) {
        EntityText(title).font(.system(size: 30, weight: .semibold)).accessibilityAddTraits(
          .isHeader)
        if let subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          EntityText(subtitle).font(.body).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 10)
      actions
    }.padding(.bottom, 8)
  }
}

struct StateBadge: View {
  let text: String
  var body: some View {
    HStack(spacing: 5) {
      if let symbol { Image(systemName: symbol) }
      Text(text)
    }
    .font(.caption.weight(.medium))
    .foregroundStyle(color)
    .padding(.horizontal, 8).padding(.vertical, 4)
    .background(color.opacity(0.10), in: Capsule())
    .accessibilityElement(children: .combine)
  }
  private var color: Color {
    switch text.lowercased() {
    case "manual", "active", "done", "accepted", "handled": .foundationAccent
    case "completed", "ai", "in-progress": .blue
    case "paused", "blocked", "deferred", "uncertain", "sending": .orange
    case "failed", "rejected", "banned": .red
    default: .secondary
    }
  }
  private var symbol: String? {
    switch text.lowercased() {
    case "manual", "paused": "pause.circle"
    case "completed": "clock.badge.checkmark"
    case "done", "accepted", "handled": "checkmark.circle"
    case "ai", "in-progress": "play.circle"
    case "uncertain", "blocked", "failed", "rejected": "exclamationmark.triangle"
    default: nil
    }
  }
}

struct ErrorNotice: View {
  let message: String
  var body: some View {
    Label {
      EntityText(message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    } icon: {
      Image(systemName: "exclamationmark.triangle")
    }
    .font(.callout).foregroundStyle(.orange)
    .padding(14).background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isStaticText)
    .accessibilityLabel("Problem: \(message)")
  }
}

struct ResourceContent<Content: View>: View {
  let state: ResourceState
  @ViewBuilder var content: (JSONValue) -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let error = state.failure {
        ErrorNotice(message: error)
        if state.value != nil {
          Text("Showing saved data.").font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      if state.initialLoading { ProgressView("Loading...").controlSize(.small) }
      ForEach(Array(state.warnings.enumerated()), id: \.offset) { _, warning in
        Label(warning, systemImage: "exclamationmark.bubble")
          .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
      }
      if let value = state.value {
        content(value)
      } else if !state.loading && state.failure == nil {
        Text("Not loaded").foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct JSONInspector: View {
  let value: JSONValue
  var title = "Technical details"
  var body: some View {
    DisclosureGroup(title) {
      JSONTree(value: value).padding(.top, 10)
    }.font(.callout)
  }
}

private struct JSONTree: View {
  let value: JSONValue
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      switch value {
      case .object(let fields):
        ForEach(fields.keys.sorted(), id: \.self) { key in
          if let child = fields[key] { row(key: key, value: child) }
        }
        if fields.isEmpty { Text("Empty object").foregroundStyle(.secondary) }
      case .array(let items):
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          row(key: "Item \(index + 1)", value: item)
        }
        if items.isEmpty { Text("Empty collection").foregroundStyle(.secondary) }
      default:
        Text(value.display).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
  @ViewBuilder private func row(key: String, value: JSONValue) -> some View {
    if ["private_key", "password", "token", "cookie", "authorization"].contains(key.lowercased()) {
      LabeledContent(key, value: "Protected value is not displayed")
    } else if value.object != nil || value.array != nil {
      DisclosureGroup("\(key) - \(value.display)") { JSONTree(value: value).padding(.leading, 12) }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Text(key.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(
          .secondary)
        Text(value.display).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

struct FullTextSection: View {
  let title: String
  let text: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.headline)
      MarkdownContent(text.map { $0.isEmpty ? "Explicitly empty" : $0 } ?? "Not supplied")
        .textSelection(.enabled).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct EntityTimestamp: View {
  let seconds: Int64?
  var label = ""
  var body: some View {
    if let seconds, seconds > 0 {
      let date = Date(timeIntervalSince1970: Double(seconds))
      Text(displayText(for: date))
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        .help(date.ISO8601Format()).accessibilityLabel(label + " " + date.formatted())
    } else {
      Text((label.isEmpty ? "" : label + ": ") + "Time not recorded").font(.caption)
        .foregroundStyle(.secondary)
    }

  }

  private func displayText(for date: Date) -> String {
    let prefix = label.isEmpty ? "" : label + ": "
    let time = date.formatted(date: .abbreviated, time: .standard)
    let zone = TimeZone.current.abbreviation(for: date) ?? TimeZone.current.identifier
    return "\(prefix)\(time) \(zone)"
  }
}

struct QueryInspector: View {
  let model: AppModel
  let query: ReadQuery
  var title: String
  var body: some View {
    WorkspaceCard {
      HStack {
        Text(title).font(.headline)
        Spacer()
        Button("Refresh") { Task { await model.load(query) } }.disabled(
          model.resource(query).loading)
      }
      ResourceContent(state: model.resource(query)) { value in
        if let content = value["content"]?.string {
          MarkdownContent(content)
        }
        JSONInspector(value: value)
      }
    }.task(id: query) { await model.load(query) }
      .onAppear { model.retainObservation(query) }
      .onDisappear { model.releaseObservation(query) }
  }
}

struct ManualButton: View {
  let title: String
  let symbol: String
  let model: AppModel
  let request: EditorRequest
  private var allowed: Bool {
    request.kind == .messageRead ? model.messageReadAvailable : model.manualAvailable
  }
  var body: some View {
    Button {
      model.editor = request
    } label: {
      Label(title, systemImage: symbol)
    }
    .disabled(!allowed)
    .help(
      allowed
        ? title : "Requires a fresh connected manual mode and current authority.")
  }
}
