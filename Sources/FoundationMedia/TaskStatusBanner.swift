import FoundationCore
import SwiftUI

public struct TaskStatusBanner: View {
  public let task: JSONValue
  public let assigneeWarning: String?

  public init(task: JSONValue, assigneeWarning: String? = nil) {
    self.task = task
    self.assigneeWarning = assigneeWarning
  }

  private var showAssigneeWarning: Bool {
    guard assigneeWarning != nil else { return false }
    let status = task["status"]?.string ?? ""
    return !["done", "cancelled", "wont-do", "completed"].contains(status)
      && (task["archived_at"]?.integer ?? 0) == 0
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          status
          verification
          Spacer(minLength: 0)
        }
        VStack(alignment: .leading, spacing: 6) {
          status
          verification
        }
      }
      if showAssigneeWarning, let assigneeWarning {
        Label(assigneeWarning, systemImage: "exclamationmark.triangle.fill")
          .font(.footnote)
          .foregroundStyle(.orange)
          .accessibilityIdentifier("task-assignee-availability-warning")
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("task-current-status")
  }

  private var status: some View {
    let raw = task["status"]?.string ?? ""
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      if raw.isEmpty {
        Text("Unavailable").font(.headline)
      } else {
        TaskStateLabel(status: raw)
          .font(.subheadline.weight(.semibold))
      }
    }
  }

  @ViewBuilder private var verification: some View {
    if let updatedAt = task["updated_at"]?.integer, updatedAt > 0 {
      let date = Date(timeIntervalSince1970: Double(updatedAt))
      let label = task["repetitive"]?.boolean == true ? "Template updated" : "Updated"
      Text("\(label) \(date, style: .relative)")
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
