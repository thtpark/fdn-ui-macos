import FoundationCore
import SwiftUI

struct TaskStatusFields: View {
  let task: JSONValue
  @Binding var choice: String

  var body: some View {
    let options = TaskStatusChange.availableStatuses(for: task)
    VStack(alignment: .leading, spacing: 14) {
      Text(task["title"]?.string ?? "Task").font(.headline)
      LabeledContent(
        "Current status", value: TaskPresentation.statusLabel(task["status"]?.string ?? ""))
      if !options.isEmpty {
        Picker("New status", selection: $choice) {
          Text("Choose a status").tag("")
          ForEach(options, id: \.self) { value in
            Text(TaskPresentation.statusLabel(value)).tag(value)
          }
        }.accessibilityIdentifier("task-status-picker")
      } else {
        Text("This task has no available status changes.").foregroundStyle(.secondary)
      }
      TaskHoldNotice(task: task)
      if choice == "backlogged" && task["waiting"]?["kind"]?.string == "clarification" {
        Text("Moving this task to Backlog keeps the blocker and stops automatic review.")
          .foregroundStyle(.orange)
      }
    }
  }
}

private struct TaskHoldNotice: View {
  let task: JSONValue

  var body: some View {
    if let wait = task["waiting"], wait != .null {
      let clarification =
        wait["kind"]?.string == "clarification" && task["status"]?.string == "paused"
      Label(
        clarification
          ? "Open the question at the top of the task. The assigned agent must review the answer before the task can return to To Do."
          : wait["reason"]?.string ?? "The hold must clear before the task can return to To Do.",
        systemImage: "pause.circle"
      ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct TaskStatusReview: View {
  let model: AppModel
  let original: JSONValue
  let current: JSONValue
  let proposed: String
  let adopt: () -> Void
  let discard: () -> Void

  private var changes: [String] {
    TaskStatusChange.changedFields(from: original, to: current).filter {
      !["revision", "updated_at", "discussion_generation"].contains($0)
    }
  }

  var body: some View {
    let options = TaskStatusChange.availableStatuses(for: current)
    let status = current["status"]?.string ?? ""
    WorkspaceCard {
      Label("Task changed", systemImage: "arrow.triangle.2.circlepath").font(.headline)
      Text(current["title"]?.string ?? "Task").font(.title3.weight(.medium))
      LabeledContent("Current status", value: TaskPresentation.statusLabel(status))
      if !proposed.isEmpty {
        LabeledContent("Your draft", value: TaskPresentation.statusLabel(proposed))
      }
      Divider()
      if changes.isEmpty {
        Text("A newer revision arrived while you were editing. Your draft is saved.")
      } else {
        ForEach(changes, id: \.self) { key in
          let before = describe(original[key], key: key)
          let after = describe(current[key], key: key)
          let label = fieldName(key)
          if before == after {
            Text("\(label) changed")
          } else {
            LabeledContent(label, value: "\(before) → \(after)")
              .lineLimit(3).textSelection(.enabled)
          }
        }
      }
      TaskHoldNotice(task: current)
      DisclosureGroup("Review task details") {
        JSONInspector(value: original, title: "When you started")
        JSONInspector(value: current, title: "Latest version")
      }.font(.callout)
      if status == proposed && !proposed.isEmpty {
        Text("The task already has your selected status.").foregroundStyle(.secondary)
        Button("Discard status draft", action: discard)
      } else if options.isEmpty {
        Text("This task has no available status changes.").foregroundStyle(.secondary)
      } else {
        if !proposed.isEmpty && !options.contains(proposed) {
          Text("Choose a different status after reviewing the update.").foregroundStyle(.secondary)
        }
        Button("Use latest task", action: adopt)
          .disabled(
            model.unresolved.contains {
              $0.mutation.kind == .taskChange && $0.mutation.target == current.id
            }
          )
          .help("Keep your reason and review the status before sending.")
      }
    }.accessibilityIdentifier("task-status-review")
  }

  private func fieldName(_ key: String) -> String {
    switch key {
    case "assignee_id": "Assignee"
    case "project_id": "Project"
    case "waiting": "Blocker"
    case "spec_generation": "Specification version"
    case "result_generation": "Result version"
    default: key.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  private func describe(_ value: JSONValue?, key: String) -> String {
    guard let value, value != .null else { return "None" }
    switch key {
    case "assignee_id", "project_id": return model.name(for: value.string)
    case "status": return TaskPresentation.statusLabel(value.string ?? "")
    case "waiting": return value["kind"]?.string?.capitalized ?? "On hold"
    case "active_run": return "Running"
    case "archived_at": return value.integer == 0 ? "Active" : "Archived"
    default: return value.object != nil || value.array != nil ? "Recorded" : value.display
    }
  }
}
