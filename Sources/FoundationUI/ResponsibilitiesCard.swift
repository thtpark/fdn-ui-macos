import FoundationCore
import FoundationMedia
import SwiftUI

/// The same view provides an overview and embeds in both scoped registries.
struct ResponsibilitiesCard: View {
  let model: AppModel
  let query: ReadQuery
  private var state: ResourceState { model.resource(query) }
  private var available: Bool {
    state.value != nil && state.failure == nil && !state.loading
      && model.availableCommands.contains("responsibility set")
  }
  private var newAssignment: EditorRequest {
    EditorRequest(
      .responsibilityCreate, target: query.project + query.assignee,
      basis: .object([
        "project_id": .string(query.project), "owner_id": .string(query.assignee),
      ]))
  }

  var body: some View {
    WorkspaceCard {
      HStack {
        Text("Responsibilities").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button {
          Task { await model.load(query, reset: true) }
        } label: {
          Label("Refresh responsibilities", systemImage: "arrow.clockwise")
        }.labelStyle(.iconOnly).disabled(state.loading || model.writing)
        ManualButton(title: "New", symbol: "plus", model: model, request: newAssignment)
          .disabled(!available)
          .accessibilityIdentifier("new-responsibility")
      }
      if state.value != nil && !model.availableCommands.contains("responsibility set") {
        Text("Update the local agent-cli and reconnect to edit responsibilities.")
          .foregroundStyle(.secondary)
      }
      ResourceContent(state: state) { _ in
        if state.items.isEmpty {
          Text("No responsibilities assigned.").foregroundStyle(.secondary)
        }
        ForEach(state.items, id: \.id) { record in
          Divider()
          ResponsibilityRow(model: model, record: record, editable: available)
        }
        if state.nextCursor != nil {
          Button("Load more") { Task { await model.load(query, more: true) } }
            .disabled(state.loading)
        }
      }
    }
  }
}

private struct ResponsibilityRow: View {
  let model: AppModel
  let record: JSONValue
  let editable: Bool
  private var paused: Bool { record["paused"]?.boolean == true }
  private var context: String {
    switch record["trigger"]?.string {
    case "project": "Project activity"
    case "github": record["repository"]?.string ?? "GitHub"
    case "tools":
      record["tools"]?.array?.compactMap(\.string).joined(separator: ", ") ?? "Local readers"
    case "schedule": "Schedule"
    default: "Unsupported trigger · update to edit"
    }
  }
  private var history: [JSONValue] {
    (record["history"]?.array ?? []).sorted {
      ($0["checked_at"]?.integer ?? 0) > ($1["checked_at"]?.integer ?? 0)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text(record["title"]?.string ?? "").font(.headline).textSelection(.enabled)
        Spacer()
        if paused { StateBadge(text: "Paused") }
        if let outcome = record["last_outcome"]?.string { outcomeBadge(outcome) }
        ManualButton(
          title: "Edit", symbol: "pencil", model: model,
          request: EditorRequest(.responsibilityEdit, target: record.id ?? "", basis: record)
        )
        .disabled(!editable || !ResponsibilitySettings.editable(record))
        .accessibilityLabel("Edit or pause responsibility")
      }
      HStack(spacing: 12) {
        reference(record["owner_id"], symbol: "person", kind: .agent)
        reference(record["project_id"], symbol: "folder", kind: .project)
      }
      Text("\(context) · \(record["interval_minutes"]?.display ?? "?") min interval")
        .font(.callout).foregroundStyle(.secondary)
      if let summary = record["last_summary"]?.string {
        Text(summary).textSelection(.enabled)
        reference(record["last_task_id"], symbol: "checklist", kind: .task)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { timestamps }
        VStack(alignment: .leading, spacing: 4) { timestamps }
      }
      DisclosureGroup("Instructions and recent checks") {
        VStack(alignment: .leading, spacing: 12) {
          Text(record["instructions"]?.string ?? "").textSelection(.enabled)
          ForEach(Array(history.enumerated()), id: \.offset) { _, check in
            Divider()
            HStack {
              outcomeBadge(check["outcome"]?.string ?? "unknown")
              Text(model.name(for: check["owner_id"]?.string))
              EntityTimestamp(seconds: check["checked_at"]?.integer)
            }
            Text(check["summary"]?.string ?? "").textSelection(.enabled)
            reference(check["task_id"], symbol: "checklist", kind: .task)
          }
        }.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
      }.font(.callout)
    }
  }

  @ViewBuilder private var timestamps: some View {
    if let checked = record["last_checked_at"]?.integer, checked > 0 {
      EntityTimestamp(seconds: checked, label: "Last check")
    } else {
      Text("No checks yet").font(.caption).foregroundStyle(.secondary)
    }
    if !paused {
      EntityTimestamp(seconds: record["next_check_at"]?.integer, label: "Next due")
    }
  }

  private func outcomeBadge(_ outcome: String) -> some View {
    Label(
      outcome.capitalized,
      systemImage: outcome == "clear" ? "checkmark.circle" : "exclamationmark.triangle"
    ).foregroundStyle(outcome == "clear" ? Color.green : Color.orange).font(
      .caption.weight(.medium))
  }

  @ViewBuilder private func reference(
    _ field: JSONValue?, symbol: String, kind: EntityReference.Kind
  ) -> some View {
    if let id = field?.string, let reference = EntityReference(id: id), reference.kind == kind {
      Button {
        model.openReference(reference)
      } label: {
        Label(kind == .task ? "Open linked task" : model.name(for: id), systemImage: symbol)
      }
      .buttonStyle(.link).help(id)
    }
  }
}
