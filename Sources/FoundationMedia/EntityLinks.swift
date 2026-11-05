import FoundationCore
import SwiftUI

public struct EntityLinkContext: Sendable {
  public let model: AppModel
  public let open: @MainActor @Sendable (EntityReference) -> Void
}

private struct EntityLinkContextKey: EnvironmentKey {
  static let defaultValue: EntityLinkContext? = nil
}

extension EnvironmentValues {
  public var entityLinks: EntityLinkContext? {
    get { self[EntityLinkContextKey.self] }
    set { self[EntityLinkContextKey.self] = newValue }
  }
}

extension View {
  public func entityLinks(
    model: AppModel, open: @escaping @MainActor @Sendable (EntityReference) -> Void
  ) -> some View {
    environment(\.entityLinks, EntityLinkContext(model: model, open: open))
  }

  func entityReferenceContent(_ text: String, markdown: Bool = true) -> some View {
    modifier(EntityReferenceContent(text: text, markdown: markdown))
  }
}

private struct ReferenceInterest: Equatable {
  let text: String
  let markdown: Bool
  let connected: Bool
  let actorID: String?
}

private struct EntityReferenceContent: ViewModifier {
  let text: String
  let markdown: Bool
  @Environment(\.entityLinks) private var links

  func body(content: Content) -> some View {
    content
      .environment(
        \.openURL,
        OpenURLAction { url in
          if let reference = EntityReference(url: url), let links {
            links.open(reference)
            return .handled
          }
          return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            ? .systemAction : .discarded
        }
      )
      .task(
        id: ReferenceInterest(
          text: text, markdown: markdown, connected: links?.model.connected ?? false,
          actorID: links?.model.actor?.id)
      ) {
        guard let links, links.model.connected else { return }
        do {
          let references = try EntityReference.references(
            in: text, markdown: markdown, agentNamed: links.model.agentNamed)
          await links.model.loadReferences(references)
        } catch { links.model.notice = error.localizedDescription }
      }
  }
}

public struct EntityText: View {
  let text: String
  @Environment(\.entityLinks) private var links

  public init(_ text: String) { self.text = text }

  public var body: some View {
    Group {
      switch Result(catching: {
        if let links {
          return try EntityReference.linked(
            AttributedString(text), agentNamed: links.model.agentNamed,
            label: links.model.referenceTitle)
        }
        return AttributedString(text)
      }) {
      case .success(let content): Text(content)
      case .failure(let error):
        Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
    }.entityReferenceContent(text, markdown: false)
  }
}

public struct EntityLink: View {
  let id: String?
  let title: String?
  @Environment(\.entityLinks) private var links

  public init(_ id: String?, title: String? = nil) {
    self.id = id
    self.title = title
  }

  public var body: some View {
    if let id, let reference = EntityReference(id: id) {
      switch Result(catching: {
        try links?.model.referenceTitle(reference) ?? title ?? reference.kind.title
      }) {
      case .success(let name):
        Link(name, destination: reference.url).help(id)
          .accessibilityHint("Open " + reference.kind.title.lowercased())
          .entityReferenceContent("@" + id)
      case .failure(let error):
        Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
    } else {
      Text(title ?? id ?? "Unassigned")
    }
  }
}

public struct EntityRecordContent: View {
  let model: AppModel
  let reference: EntityReference

  public init(model: AppModel, reference: EntityReference) {
    self.model = model
    self.reference = reference
  }

  public var body: some View {
    let state = model.resource(reference.query)
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        Text(reference.kind.title).font(.caption).foregroundStyle(.secondary)
        if let failure = state.failure {
          Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            .textSelection(.enabled)
          if state.value != nil {
            Text("Showing saved data.").font(.caption).foregroundStyle(.secondary)
          }
          Button("Retry lookup") { Task { await model.load(reference.query) } }
        }
        if state.initialLoading { ProgressView("Loading linked record...") }
        if let record = reference.record(in: state.value) {
          recordContent(record)
        } else if state.value != nil && state.failure == nil {
          Label(
            "This \(reference.kind.title.lowercased()) is not available to the connected identity.",
            systemImage: "exclamationmark.triangle"
          ).foregroundStyle(.orange)
        } else if !model.connected {
          Text("Connect to Foundation to open this record.").foregroundStyle(.secondary)
        }
      }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
    }.accessibilityIdentifier("linked-record-\(reference.id)")
  }

  @ViewBuilder private func recordContent(_ record: JSONValue) -> some View {
    let value = reference.kind == .publicationVersion ? record["publication"] ?? record : record
    switch Result(catching: { try model.referenceTitle(reference) }) {
    case .success(let title):
      EntityText(title).font(.title2.bold()).textSelection(.enabled).accessibilityAddTraits(
        .isHeader)
    case .failure(let error):
      Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
        .foregroundStyle(.orange)
    }
    if let task = value["task_id"]?.string, !task.isEmpty {
      LabeledContent("Task") { EntityLink(task) }
    }
    if let parent = value["parent_id"]?.string, !parent.isEmpty {
      LabeledContent("In reply to") { EntityLink(parent) }
    }
    if let parent = value["reply_to_id"]?.string, !parent.isEmpty {
      LabeledContent("In reply to") { EntityLink(parent) }
    }
    if let thread = value["thread_id"]?.string, thread != reference.id {
      LabeledContent("Starting message") { EntityLink(thread) }
    }
    if reference.kind == .publicationVersion, let publication = record["publication_id"]?.string {
      LabeledContent("Current publication") { EntityLink(publication) }
    }
    ForEach(
      [
        "author_id", "agent_id", "owner_id", "requester_id", "target_id", "sender_id",
        "recipient_id",
      ], id: \.self
    ) { key in
      if let id = value[key]?.string, EntityReference(id: id) != nil {
        LabeledContent(key.replacingOccurrences(of: "_id", with: "").capitalized) { EntityLink(id) }
      }
    }
    ForEach(["kind", "state", "provider", "model", "attempt", "scope"], id: \.self) { key in
      if let field = value[key], !field.display.isEmpty {
        LabeledContent(key.capitalized, value: field.display)
      }
    }
    if reference.kind == .file {
      SharedFileActions(model: model, file: value)
    } else if reference.kind == .message {
      MessageContent(model: model, message: value)
      HumanHelpButton(model: model, message: value)
      if MessageConversation.otherParty(value, actorID: model.actor?.id) != nil,
        ["direct", "request", "request-update"].contains(value["kind"]?.string ?? "")
      {
        TaskEditorButton(
          model: model, title: "Reply", symbol: "arrowshape.turn.up.left",
          request: .init(.reply, target: reference.id, basis: value), enabled: model.manualAvailable
        )
      }
    } else if reference.kind == .note {
      MarkdownContent(value["content"]?.string ?? "")
    } else if reference.kind == .run {
      MarkdownContent(value["summary"]?.string ?? "No summary recorded.")
    } else {
      AttachmentContent(
        model: model, record: value, field: value["body"] == nil ? "reason" : "body")
    }
    if let evidence = value["evidence"]?.array, !evidence.isEmpty {
      Text("Evidence").font(.headline)
      MarkdownContent(evidence.compactMap(\.string).joined(separator: "\n\n"))
    }
    if ["comment", "worklog"].contains(value["kind"]?.string ?? ""),
      let task = value["task_id"]?.string
    {
      TaskEditorButton(
        model: model, title: "Reply", symbol: "arrowshape.turn.up.left",
        request: .init(.comment, target: task, basis: value), enabled: model.manualAvailable)
    }
    TaskRecordDisclosure(value: record, title: "Technical details")
  }
}
