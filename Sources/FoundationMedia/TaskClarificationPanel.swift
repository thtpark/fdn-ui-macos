import FoundationCore
import SwiftUI

struct TaskClarificationPanel: View {
  let model: AppModel
  let task: JSONValue
  let actionsEnabled: Bool
  @State private var clarification: TaskClarification?
  @State private var failure: String?
  @State private var reload = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let clarification {
        if clarification.allAnswered {
          Label("Awaiting agent review", systemImage: "clock")
            .font(.headline).accessibilityIdentifier("task-awaiting-agent-review")
          let assignee = task["assignee_id"]?.string ?? ""
          let agent = assignee.isEmpty ? "An assigned agent" : model.name(for: assignee)
          Text("\(agent) must review the answers before this task can return to To Do.")
            .foregroundStyle(.secondary)
        } else {
          Label("Clarification needed", systemImage: "questionmark.bubble")
            .font(.headline)
        }
        ForEach(clarification.questions) { question in
          if question.id != clarification.questions.first?.id { Divider() }
          if let entry = question.entry {
            if let answer = question.answer {
              DisclosureGroup("Answered by \(model.name(for: answer["author_id"]?.string))") {
                VStack(alignment: .leading, spacing: 8) {
                  AttachmentContent(model: model, record: entry)
                  Divider()
                  AttachmentContent(model: model, record: answer)
                }.padding(.top, 8)
              }
            } else {
              AttachmentContent(model: model, record: entry)
              if question.canAnswer {
                Button("Answer & Resume", systemImage: "arrowshape.turn.up.left") {
                  model.editor = .clarificationAnswer(task: task, question: entry)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!actionsEnabled || model.writing)
                .help("Reply directly to this question for the assigned agent to review.")
                .accessibilityIdentifier("task-answer-clarification")
              } else if !question.respondentIDs.isEmpty {
                let names = question.respondentIDs.map { model.name(for: $0) }.joined(
                  separator: ", ")
                Text("Waiting for \(names)").foregroundStyle(.secondary)
              } else {
                Text("The question has no matching recipient. Ask the assignee to review it.")
                  .foregroundStyle(.secondary)
              }
            }
          } else {
            retry("The original question is unavailable.")
          }
        }
      } else if let failure {
        retry(failure)
      } else {
        ProgressView("Loading clarification…").controlSize(.small)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    .accessibilityIdentifier("task-clarification")
    .task(id: reload) {
      failure = nil
      clarification = nil
      if reload > 0, let id = task.id { await model.load(ReadQuery(.task, id: id), fresh: true) }
      do {
        clarification = try await model.readClarification(for: task)
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  @ViewBuilder private func retry(_ message: String) -> some View {
    Text(message).foregroundStyle(.secondary)
    Button("Refresh question") { reload += 1 }
  }
}
