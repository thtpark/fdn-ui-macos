import FoundationCore
import SwiftUI

public struct SupportAssigneePicker: View {
  let model: AppModel
  let task: JSONValue
  @Binding var agentID: String

  public init(model: AppModel, task: JSONValue, agentID: Binding<String>) {
    self.model = model
    self.task = task
    _agentID = agentID
  }

  public var body: some View {
    let id = task["project_id"]?.string ?? ""
    let query = ReadQuery(.project, id: id)
    let project = model.resource(query).value ?? model.projects.first { $0.id == id }
    let choices = TaskOwnership(task).helpers(in: model.agents, project: project ?? .null)
    Picker("Supporter", selection: $agentID) {
      Text("Choose a helper").tag("")
      if !agentID.isEmpty && !choices.contains(where: { $0.id == agentID }) {
        Text("\(model.name(for: agentID)) (current)").tag(agentID).disabled(true)
      }
      ForEach(choices, id: \.id) { agent in
        Text(agent["name"]?.string ?? model.name(for: agent.id)).tag(agent.id ?? "")
      }
    }
    .task(id: id) { await model.load(query, fresh: true) }
    if choices.isEmpty {
      Text("No eligible helpers loaded. Review this project’s support routes.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }
}
