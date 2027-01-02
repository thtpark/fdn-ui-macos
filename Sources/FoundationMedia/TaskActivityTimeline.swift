import FoundationCore
import SwiftUI

public struct TaskActivityTimeline: View {
  let model: AppModel
  let taskID: String
  let task: JSONValue
  let actionsEnabled: Bool
  @Binding var filter: TaskActivityFilter
  @Environment(\.dynamicTypeSize) private var typeSize

  public init(
    model: AppModel, taskID: String, task: JSONValue, filter: Binding<TaskActivityFilter>,
    actionsEnabled: Bool
  ) {
    self.model = model
    self.taskID = taskID
    self.task = task
    self.actionsEnabled = actionsEnabled
    _filter = filter
  }

  public var body: some View {
    let discussion = model.resource(ReadQuery(.discussion, id: taskID))
    let runs = model.resource(ReadQuery(.runs, id: taskID))
    let sources = filter.queries(taskID: taskID)
    let events = TaskPresentation.timeline(
      discussion: discussion.items, runs: runs.items, filter: filter)
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Activity").font(.headline)
        Spacer()
        TaskEditorButton(
          model: model, title: "Add comment", symbol: "plus.bubble",
          request: .init(.comment, target: taskID, basis: task), enabled: actionsEnabled)
        TaskEditorButton(
          model: model, title: "Add worklog", symbol: "text.badge.plus",
          request: .init(.worklog, target: taskID, basis: task), enabled: actionsEnabled)
      }
      if typeSize.isAccessibilitySize {
        TaskActivityPicker(filter: $filter).pickerStyle(.menu)
      } else {
        TaskActivityPicker(filter: $filter).pickerStyle(.segmented)
      }
      ForEach(sources, id: \.self) { query in
        TaskReadStatus(state: model.resource(query))
      }
      if filter != .runs {
        let projection = model.discussion(taskID)
        ForEach(projection.issues, id: \.self) { issue in
          Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(events) { event in
          TaskActivityRow(
            model: model, taskID: taskID, event: event, actionsEnabled: actionsEnabled)
          Divider().padding(.leading, 32)
        }
        if events.isEmpty && sources.allSatisfy({ model.resource($0).value != nil }) {
          Text("No activity.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 16)
        }
      }.accessibilityIdentifier(
        filter == .worklogs
          ? "task-worklogs" : filter == .comments ? "task-comments" : "task-timeline")
      ForEach(sources, id: \.self) { query in
        if model.resource(query).nextCursor != nil {
          Button("Load more activity", systemImage: "arrow.down") {
            Task { await model.load(query, more: true) }
          }.disabled(model.resource(query).loading).frame(minHeight: 44)
        }
        if model.resource(query).newerAvailable {
          Button("Show latest activity", systemImage: "arrow.clockwise") {
            Task { await model.load(query, reset: true) }
          }.frame(minHeight: 44)
        }
      }
    }.accessibilityIdentifier("task-activity")
      .task(id: filter == .runs ? nil : discussion.capturedAt) {
        if filter != .runs { await model.loadCommentAncestors(taskID, refresh: true) }
      }
  }
}

private struct TaskActivityPicker: View {
  @Binding var filter: TaskActivityFilter
  var body: some View {
    Picker("Activity filter", selection: $filter) {
      ForEach(TaskActivityFilter.allCases) { item in Text(item.rawValue).tag(item) }
    }.accessibilityIdentifier("task-activity-filter")
  }
}

private struct TaskActivityRow: View {
  let model: AppModel
  let taskID: String
  let event: TaskActivityEvent
  let actionsEnabled: Bool

  var body: some View {
    let record = event.record
    HStack(alignment: .top, spacing: 12) {
      Image(
        systemName: event.kind == .runs
          ? "play.circle" : event.kind == .worklogs ? "clock" : "bubble.left"
      )
      .foregroundStyle(.secondary).frame(width: 20).padding(.top, 3)
      VStack(alignment: .leading, spacing: 10) {
        ViewThatFits(in: .horizontal) {
          HStack {
            EntityLink(record[event.kind == .runs ? "agent_id" : "author_id"]?.string)
              .font(.subheadline.weight(.semibold))
            Text(event.kind == .runs ? "Run" : event.kind == .worklogs ? "Worklog" : "Comment")
              .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            TaskTimestamp(seconds: event.timestamp)
          }
          VStack(alignment: .leading, spacing: 4) {
            EntityLink(record[event.kind == .runs ? "agent_id" : "author_id"]?.string)
              .font(.subheadline.weight(.semibold))
            TaskTimestamp(seconds: event.timestamp)
          }
        }
        if event.kind == .runs {
          HStack {
            Text(record["kind"]?.string ?? "execution").font(.caption)
            Text(record["state"]?.string ?? "Unknown state").font(.caption.weight(.medium))
            if let decision = record["decision"]?.string, !decision.isEmpty {
              Text(decision).font(.caption.weight(.medium))
            }
          }.foregroundStyle(.secondary)
          MarkdownContent(record["summary"]?.string ?? "No summary recorded.")
          if let evidence = record["evidence"]?.array, !evidence.isEmpty {
            DisclosureGroup("Evidence") {
              MarkdownContent(evidence.compactMap(\.string).joined(separator: "\n\n"))
            }.font(.callout)
          }
        } else {
          if let parent = record["parent_id"]?.string, !parent.isEmpty {
            TaskReplyContext(model: model, taskID: taskID, parentID: parent)
          }
          AttachmentContent(model: model, record: record)
          HStack(spacing: 8) {
            TaskEditorButton(
              model: model, title: event.kind == .worklogs ? "Comment on worklog" : "Reply",
              symbol: "arrowshape.turn.up.left",
              request: .init(.comment, target: taskID, basis: record), enabled: actionsEnabled)
            if event.kind == .comments, record["author_id"]?.string == model.actor?.id,
              let id = record.id
            {
              TaskEditorButton(
                model: model, title: "Edit comment", symbol: "pencil",
                request: .init(.commentEdit, target: id, basis: record), enabled: actionsEnabled)
            }
            if let edited = record["updated_at"]?.integer,
              edited > (record["created_at"]?.integer ?? 0)
            {
              TaskTimestamp(seconds: edited, label: "Edited")
            }
          }
        }
        TaskRecordDisclosure(value: record, title: "Technical details")
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.vertical, 14).accessibilityIdentifier("task-activity-\(event.id)")
  }
}

private struct TaskReplyContext: View {
  let model: AppModel
  let taskID: String
  let parentID: String

  var body: some View {
    let parent =
      model.resource(ReadQuery(.discussion, id: taskID)).items.first { $0.id == parentID }
      ?? model.resource(ReadQuery(.entry, id: parentID)).value
    DisclosureGroup("Reply context") {
      if let parent {
        EntityLink(parent["author_id"]?.string).font(.caption.weight(.semibold))
        AttachmentContent(model: model, record: parent)
      } else {
        Button("Load earlier context", systemImage: "arrow.up") {
          Task { await model.loadCommentAncestors(taskID) }
        }
        if let failure = model.resource(ReadQuery(.entry, id: parentID)).failure {
          Text(failure).font(.caption).foregroundStyle(.orange)
        }
      }
    }.font(.callout)
  }
}

struct TaskEditorButton: View {
  let model: AppModel
  let title: String
  let symbol: String
  let request: EditorRequest
  let enabled: Bool

  var body: some View {
    Button {
      model.editor = request
    } label: {
      Label(title, systemImage: symbol).labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.borderless)
      .disabled(!enabled).help(title).accessibilityLabel(title)
  }
}

struct TaskTimestamp: View {
  let seconds: Int64?
  var label = ""

  var body: some View {
    if let seconds, seconds > 0 {
      let date = Date(timeIntervalSince1970: Double(seconds))
      HStack(spacing: 4) {
        if !label.isEmpty { Text(label) }
        Text(date, style: .relative)
      }.font(.caption).foregroundStyle(.secondary).help(date.formatted())
        .accessibilityLabel("\(label) \(date.formatted())")
    } else {
      Text("Time not recorded").font(.caption).foregroundStyle(.secondary)
    }
  }
}

struct TaskReadStatus: View {
  let state: ResourceState

  var body: some View {
    if let failure = state.failure {
      Label(failure, systemImage: "exclamationmark.triangle").font(.callout)
        .foregroundStyle(.orange).textSelection(.enabled)
      if state.value != nil {
        Text("Showing saved data.").font(.caption).foregroundStyle(.secondary)
      }
    }
    if state.initialLoading { ProgressView("Loading").controlSize(.small) }
    ForEach(state.warnings, id: \.self) { warning in
      Label(warning, systemImage: "exclamationmark.bubble").font(.caption).foregroundStyle(.orange)
    }
    if state.value == nil && !state.loading && state.failure == nil {
      Text("Not loaded").font(.callout).foregroundStyle(.secondary)
    }
  }
}

struct TaskRecordDisclosure: View {
  let value: JSONValue
  let title: String
  @State private var expanded = false

  var body: some View {
    DisclosureGroup(title, isExpanded: $expanded) {
      if expanded {
        Text(
          String(decoding: (try? redacted(value).encoded(pretty: true)) ?? Data(), as: UTF8.self)
        )
        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }.font(.callout)
  }

  private func redacted(_ value: JSONValue) -> JSONValue {
    switch value {
    case .object(let fields):
      .object(
        fields.mapValues { redacted($0) }.merging(
          fields.filter {
            [
              "private_key", "password", "token", "cookie", "authorization", "journal_id",
              "journal", "retained_reply",
            ].contains(
              $0.key.lowercased())
          }
          .mapValues { _ in .string("Protected value is not displayed") },
          uniquingKeysWith: { _, protected in protected }))
    case .array(let values): .array(values.map { redacted($0) })
    default: value
    }
  }
}
