import FoundationCore
import SwiftUI

public struct TaskStatusBanner: View {
  public let task: JSONValue

  public init(task: JSONValue) { self.task = task }

  public var body: some View {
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
    .padding(.horizontal, 20).padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("task-current-status")
  }

  private var status: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("Status").font(.subheadline).foregroundStyle(.secondary)
      Text(task["status"]?.string ?? "Unavailable").font(.headline)
    }
  }

  @ViewBuilder private var verification: some View {
    if task["status"]?.string == "completed" {
      Text("Awaiting verification").font(.subheadline).foregroundStyle(.secondary)
    }
  }
}
