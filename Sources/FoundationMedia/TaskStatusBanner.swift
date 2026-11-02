import FoundationCore
import SwiftUI

public struct TaskStatusBanner: View {
  public let task: JSONValue

  public init(task: JSONValue) { self.task = task }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Label("Current status", systemImage: "checklist").font(.subheadline)
      Text(task["status"]?.string ?? "Status unavailable")
        .font(.headline)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.tint.opacity(0.12), in: Capsule())
      if task["status"]?.string == "completed" {
        Text("Awaiting verification").font(.subheadline).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("task-current-status")
  }
}
