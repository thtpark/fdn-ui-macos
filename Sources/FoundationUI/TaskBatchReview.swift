import FoundationCore
import SwiftUI

struct TaskBatchReview: View {
  let model: AppModel
  let tasks: [JSONValue]
  let agents: [JSONValue]
  @Binding var applying: Bool
  let finish: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var action = TaskBatchAction.priority
  @State private var priority = 2
  @State private var assignee = ""
  @State private var reason = ""
  @State private var verified = Set<String>()
  @State private var failure: String?
  @State private var progress = 0
  @State private var session: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Review \(tasks.count) tasks").font(.title2.bold())
        Spacer()
        Picker("Action", selection: $action) {
          ForEach(TaskBatchAction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.frame(width: 225)
        if action == .priority {
          Picker("Priority", selection: $priority) {
            ForEach(1...4, id: \.self) { Text("P\($0)").tag($0) }
          }.labelsHidden().frame(width: 70)
        }
        if action == .assign {
          Picker("Assign to", selection: $assignee) {
            Text("Choose agent").tag("")
            ForEach(
              agents.filter { $0["active"]?.boolean == true && $0["banned"]?.boolean != true },
              id: \.id
            ) {
              Text($0["name"]?.display ?? "").tag($0.id ?? "")
            }
          }.labelsHidden().frame(width: 150)
        }
      }
      if action == .assign {
        Text(
          "Reassignment resets readiness and clarity. Review bound or previously attempted tasks individually."
        )
      }
      List(tasks, id: \.id) { task in
        VStack(alignment: .leading, spacing: 5) {
          Text(task["title"]?.display ?? "").font(.headline)
          Text(
            [
              model.name(for: task["project_id"]?.string),
              model.name(for: task["assignee_id"]?.string),
              task["status"]?.display ?? "", "P\(task["priority"]?.display ?? "?")",
              "Revision \(task["revision"]?.display ?? "?")",
            ].joined(separator: " · ")
          )
          .font(.callout).foregroundStyle(.secondary)
          if action == .accept, let id = task.id {
            Text(task["acceptance_criteria"]?.string ?? "").textSelection(.enabled)
            Text(task["result"]?["summary"]?.string ?? "No result").textSelection(.enabled)
            if let commit = task["result_source"]?["commit"]?.string {
              Text("Result commit · \(commit)").textSelection(.enabled)
            }
            if let build = task["build_id"]?.string {
              Text("Build · \(build)").textSelection(.enabled)
            }
            let evidence = task["result"]?["evidence"]?.array ?? []
            if evidence.isEmpty { Text("No evidence supplied").foregroundStyle(.orange) }
            ForEach(Array(evidence.enumerated()), id: \.offset) {
              _, item in
              Text(item.display).textSelection(.enabled)
            }
            Toggle(
              evidence.isEmpty
                ? "I reviewed this result without attached evidence"
                : "I reviewed this result and its evidence",
              isOn: Binding(
                get: { verified.contains(id) },
                set: { if $0 { verified.insert(id) } else { verified.remove(id) } }))
          }
        }.padding(.vertical, 5)
      }
      TextField("Reason recorded on each task", text: $reason).textFieldStyle(.roundedBorder)
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      Text(
        "Changes apply in order. The first error stops the batch. Earlier accepted changes remain in effect."
      )
      .font(.callout).foregroundStyle(.secondary)
      HStack {
        if applying { ProgressView(value: Double(progress), total: Double(tasks.count)) }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("\(action.rawValue) · \(tasks.count)") { Task { await submit() } }
          .buttonStyle(.borderedProminent)
          .disabled(
            reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || (action == .assign && assignee.isEmpty)
              || (action == .accept && verified.count != tasks.count)
              || !model.founderAdministrationAvailable || session == nil
              || session != model.operationsSession)
      }
    }.padding(20).frame(width: 710, height: 500)
      .onAppear { session = model.operationsSession }
      .disabled(applying).interactiveDismissDisabled(applying)
  }

  private func submit() async {
    guard !applying, let session, session == model.operationsSession else { return }
    applying = true
    defer { applying = false }
    let changes: [Mutation]
    do {
      changes = try action.mutations(
        for: tasks, priority: priority, assignee: assignee, reason: reason
      ) {
        model.canDecide($0, verification: true)
      }
    } catch {
      failure = error.localizedDescription
      return
    }

    for (index, change) in changes.enumerated() {
      do {
        guard session == model.operationsSession, model.founderAdministrationAvailable else {
          throw CLIFailure.invalid("Reconnect in manual mode and refresh the remaining tasks.")
        }
        let proposal = try await model.perform(change, notifyOnSuccess: false)
        guard proposal.state == .accepted else {
          throw proposal.failure
            ?? CLIFailure.invalid("Check the proposal outcome before retrying.")
        }
        progress += 1
      } catch {
        let name = tasks[index]["title"]?.string ?? change.target
        finish(
          "\(progress) of \(changes.count) accepted. Stopped at \(name). \(error.localizedDescription)"
        )
        dismiss()
        return
      }
    }
    finish("\(progress) changes accepted.")
    dismiss()
  }
}
