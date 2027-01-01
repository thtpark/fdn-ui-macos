import FoundationCore
import SwiftUI

struct TaskWorkRequestButton: View {
  let model: AppModel
  let task: JSONValue
  let enabled: Bool

  private struct ReviewedTask: Identifiable {
    let task: JSONValue
    let id = UUID()
  }
  @State private var reviewed: ReviewedTask?

  var body: some View {
    if let project = task["project_id"]?.string, model.managesProject(project),
      let assignee = task["assignee_id"]?.string, !assignee.isEmpty, assignee != model.actor?.id,
      model.agents.contains(where: {
        $0.id == assignee && $0["active"]?.boolean == true && $0["banned"]?.boolean != true
      }),
      (task["archived_at"]?.integer ?? 0) == 0, task["archived"]?.boolean != true
    {
      Button("Request work", systemImage: "paperplane") {
        reviewed = ReviewedTask(task: task)
      }.disabled(!enabled || !model.manualAvailable || model.writing)
        .help("Send a private work request to the current assignee")
        .accessibilityIdentifier("task-request-work")
        .sheet(item: $reviewed) { snapshot in
          WorkRequestSheet(model: model, task: snapshot.task)
        }
    }
  }
}

private struct WorkRequestSheet: View {
  let model: AppModel
  let task: JSONValue
  @Environment(\.dismiss) private var dismiss
  @State private var message = ""
  @State private var problem: String?
  @State private var sending = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Request work").font(.title2.bold())
      LabeledContent("Assignee", value: model.name(for: task["assignee_id"]?.string))
      LabeledContent("Project", value: model.name(for: task["project_id"]?.string))
      LabeledContent("Task", value: task["title"]?.string ?? "")
      Text(
        "The assignee receives a private request and can accept, defer or decline it. Task approvals and execution requirements stay in effect."
      )
      .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      TextField("What do you want the assignee to do?", text: $message, axis: .vertical)
        .lineLimit(5...12).textFieldStyle(.roundedBorder)
      if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Send request") {
          sending = true
          Task {
            defer { sending = false }
            do {
              let request = try TaskWorkRequest.mutation(task: task, message: message)
              _ = try await model.perform(request)
              dismiss()
            } catch { problem = error.localizedDescription }
          }
        }.disabled(
          model.writing || !model.manualAvailable
            || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.disabled(sending).interactiveDismissDisabled(sending).padding(20)
      #if os(macOS)
        .frame(minWidth: 470, idealWidth: 530)
      #endif
  }
}
