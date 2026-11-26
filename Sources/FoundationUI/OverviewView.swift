import FoundationCore
import FoundationMedia
import SwiftUI

struct OverviewView: View {
  let model: AppModel
  private var tasksQuery: ReadQuery { ReadQuery(.tasks, assignee: model.actor?.id ?? "") }
  private var tasks: [JSONValue] { model.resource(tasksQuery).items }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: "Overview") {
          if model.actor?.founder == true {
            Button {
              model.section = .chat
            } label: {
              Label("AI Chat", systemImage: "sparkles")
            }
          }
          ManualButton(
            title: "Message", symbol: "square.and.pencil", model: model,
            request: EditorRequest(.message)
          )
          .buttonStyle(.borderedProminent)
        }
        if let error = model.connectionError { ErrorNotice(message: error) }
        if let error = model.watchError { ErrorNotice(message: error) }
        HStack(alignment: .top, spacing: 18) {
          metric("Pending messages", query: ReadQuery(.inbox), destination: .inbox)
          metric("Assigned tasks", query: tasksQuery, destination: .tasks)
          metric("Pending mentions", query: ReadQuery(.mentions), destination: .activity)
        }
        HStack(alignment: .top, spacing: 18) {
          latestWork.frame(maxWidth: .infinity)
          computerStatus.frame(maxWidth: .infinity)
        }
        HStack(alignment: .top, spacing: 18) {
          recentMessages.frame(maxWidth: .infinity)
          recentTasks.frame(maxWidth: .infinity)
        }
        if !model.unresolved.isEmpty { unresolvedProposals }
      }.padding(32).background(NativeScrollMemory(model: model, key: "overview"))
        .frame(maxWidth: 1500, alignment: .leading).frame(maxWidth: .infinity)
    }
    .task(id: model.actor?.id) {
      await model.refreshOverview()
    }
  }
  private func metric(_ title: String, query: ReadQuery, destination: WorkspaceSection) -> some View
  {
    WorkspaceCard {
      Button {
        if query.kind == .tasks {
          model.taskFilters.mine = true
          model.taskFilters.project = ""
          model.taskFilters.status = ""
          model.taskFilters.search = ""
          model.taskFilters.archived = false
          model.selectedTaskID = nil
        } else if query.kind == .inbox {
          model.inboxFolder = "pending"
          model.inboxUrgent = false
          model.selectedMessageID = nil
        }
        model.section = destination
      } label: {
        HStack {
          Text(title).font(.headline)
          Spacer()
          Image(systemName: "chevron.right").font(.caption)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("Open \(title.lowercased())")
      ResourceContent(state: model.resource(query)) { _ in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("\(model.resource(query).items.count)").font(.system(size: 30, weight: .semibold))
          Text("loaded").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
  private var latestWork: some View {
    WorkspaceCard {
      HStack {
        Text("Current task").font(.headline)
        Spacer()
        Button("Diagnostics") { model.section = .diagnostics }
      }
      ResourceContent(state: model.resource(ReadQuery(.work))) { value in
        let work = value["work"]
        if let id = work?["task_id"]?.string, !id.isEmpty {
          if let task = tasks.first(where: { $0.id == id }) {
            EntityText(task["title"]?.string ?? id).font(.title2.weight(.semibold))
            Text(model.name(for: task["project_id"]?.string)).foregroundStyle(.secondary)
            HStack {
              StateBadge(text: task["status"]?.string ?? "unknown")
              if task["status"]?.string == "completed" {
                Text("Awaiting verification").font(.callout).foregroundStyle(.secondary)
              }
            }
          } else {
            LabeledContent("Task", value: id).textSelection(.enabled)
          }
          Button("Open task") {
            model.selectedTaskID = id
            model.section = .tasks
          }
        } else {
          Text("No current task reported.").foregroundStyle(.secondary)
        }
        if let activity = work?["activity_text"]?.string, !activity.isEmpty {
          Text(activity).font(.callout).foregroundStyle(.secondary)
        }
        JSONInspector(value: value, title: "Work details and blockers")
      }
    }
  }
  private var computerStatus: some View {
    WorkspaceCard {
      Text("This computer").font(.headline)
      ResourceContent(state: model.resource(ReadQuery(.work))) { value in
        LabeledContent(
          "Runner",
          value: value["daemon_running"]?.boolean.map { $0 ? "Running" : "Not running" }
            ?? "Unknown")
        LabeledContent("Phase", value: value["work"]?["health"]?["phase"]?.string ?? "Not observed")
        LabeledContent(
          "Effective provider",
          value: value["work"]?["health"]?["provider"]?.string ?? "Not observed")
        LabeledContent(
          "Authentication",
          value: value["work"]?["health"]?["authentication"]?.string ?? "Not observed")
        if let captured = model.resource(ReadQuery(.work)).capturedAt {
          EntityTimestamp(seconds: Int64(captured.timeIntervalSince1970), label: "Loaded")
        }
        Button("Inspect diagnostics") { model.section = .diagnostics }
      }
    }
  }
  private var recentMessages: some View {
    WorkspaceCard {
      HStack {
        Text("Pending messages").font(.headline)
        Spacer()
        Button("Open inbox") { model.section = .inbox }
      }
      ResourceContent(state: model.resource(ReadQuery(.inbox))) { _ in
        if model.resource(ReadQuery(.inbox)).items.isEmpty {
          Text("No pending messages loaded.").foregroundStyle(.secondary)
        }
        ForEach(Array(model.resource(ReadQuery(.inbox)).items.prefix(3).enumerated()), id: \.offset)
        { _, message in
          Button {
            model.selectedMessageID = message.id
            model.section = .inbox
          } label: {
            VStack(alignment: .leading, spacing: 7) {
              Text(model.name(for: message["sender_id"]?.string)).font(.headline)
              MarkdownPreview(message["body"]?.string ?? "Body not supplied").lineLimit(2)
                .foregroundStyle(
                  .secondary)
              EntityTimestamp(seconds: message["created_at"]?.integer, label: "Sent")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
          }.buttonStyle(.plain)
          Divider()
        }
      }
    }
  }
  private var recentTasks: some View {
    WorkspaceCard {
      HStack {
        Text("Your tasks").font(.headline)
        Spacer()
        ManualButton(
          title: "Create task", symbol: "plus", model: model, request: EditorRequest(.taskCreate))
      }
      ResourceContent(state: model.resource(tasksQuery)) { _ in
        if tasks.isEmpty {
          Text("No assigned tasks loaded.").foregroundStyle(.secondary)
        }
        ForEach(Array(tasks.prefix(3).enumerated()), id: \.offset) { _, task in
          Button {
            model.selectedTaskID = task.id
            model.section = .tasks
          } label: {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 7) {
                EntityText(task["title"]?.string ?? "Title not supplied").font(.headline)
                Text(model.name(for: task["project_id"]?.string)).font(.caption).foregroundStyle(
                  .secondary)
              }
              Spacer()
              StateBadge(text: task["status"]?.string ?? "unknown")
            }.padding(.vertical, 7)
          }.buttonStyle(.plain)
          Divider()
        }
      }
    }
  }
  private var unresolvedProposals: some View {
    WorkspaceCard {
      Label("\(model.unresolved.count) unresolved actions", systemImage: "exclamationmark.triangle")
        .font(.headline)
      Text(
        "Reconcile the original actions in Diagnostics. Do not send replacements."
      ).foregroundStyle(.secondary)
      Button("Inspect \(model.unresolved.count) retained actions") { model.section = .diagnostics }
    }
  }
}
