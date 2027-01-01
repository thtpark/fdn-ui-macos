import FoundationCore
import FoundationMedia
import SwiftUI

struct OverviewView: View {
  let model: AppModel
  @State private var operations = false
  private var tasksQuery: ReadQuery { ReadQuery(.tasks, assignee: model.actor?.id ?? "") }
  private var tasks: [JSONValue] { model.resource(tasksQuery).items }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: "Overview") {
          if model.actor?.founder == true {
            Button {
              operations = true
            } label: {
              Label("Operations", systemImage: "rectangle.3.group")
            }
            .disabled(model.operationsSession == nil)
            .accessibilityIdentifier("overview-open-operations")
            Button {
              model.openCreditUsage()
            } label: {
              Label("Credit usage", systemImage: "creditcard")
            }
            .accessibilityIdentifier("overview-open-usage")
            Button {
              model.section = .chat
            } label: {
              Label("AI Chat", systemImage: "sparkles")
            }
          }
          Button {
            model.section = .messages
          } label: {
            Label("Messages", systemImage: "bubble.left.and.bubble.right")
          }
          .buttonStyle(.borderedProminent)
        }
        if let error = model.connectionError { ErrorNotice(message: error) }
        if let error = model.watchError { ErrorNotice(message: error) }
        HStack(alignment: .top, spacing: 18) {
          messagesMetric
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
    .sheet(isPresented: $operations) { OperationsView(model: model) }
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
        if let actorRaw = model.actor?.raw {
          LabeledContent(
            "Credit usage",
            value: CreditUsageFormatting.compactSummary(from: actorRaw) ?? "0 credits")
        }
        if let captured = model.resource(ReadQuery(.work)).capturedAt {
          EntityTimestamp(seconds: Int64(captured.timeIntervalSince1970), label: "Loaded")
        }
        Button("Inspect diagnostics") { model.section = .diagnostics }
      }
    }
  }
  private var messagesMetric: some View {
    WorkspaceCard {
      Button {
        model.roomFilter = "all"
        model.section = .messages
      } label: {
        HStack {
          Text("Unread messages").font(.headline)
          Spacer()
          Image(systemName: "chevron.right").font(.caption)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("Open unread messages")
      ResourceContent(state: model.resource(ReadQuery(.rooms))) { _ in
        let roomUnread = model.totalUnreadRoomMessages()
        let entries = model.inboxPartition().entries
        let inboxUnread = entries.filter(\.isUnread).count
        let inboxTotal = entries.count
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("\(roomUnread + inboxUnread)").font(.system(size: 30, weight: .semibold))
          Text(
            inboxTotal > 0
              ? "across \(model.rooms().count) rooms and \(inboxTotal) inbox items"
              : "across \(model.rooms().count) rooms"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
  private var recentMessages: some View {
    WorkspaceCard {
      HStack {
        Text("Recent conversations").font(.headline)
        Spacer()
        Button("Open Messages") { model.section = .messages }
      }
      ResourceContent(state: model.resource(ReadQuery(.rooms))) { _ in
        let rooms = model.rooms()
        if rooms.isEmpty {
          Text("No conversations yet.").foregroundStyle(.secondary)
        }
        ForEach(Array(rooms.prefix(3))) { room in
          Button {
            if model.selectedMessageID?.hasPrefix("message_") == true {
              model.selectedMessageID = nil
            }
            model.selectedRoomID = room.id
            model.section = .messages
          } label: {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                  Image(systemName: room.symbol).foregroundStyle(Color.foundationAccent)
                  Text(room.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:)))
                    .font(.headline)
                }
                Text(
                  room.lastMessagePreview.isEmpty
                    ? room.subtitle(actorID: model.actor?.id, nameFor: model.name(for:))
                    : room.lastMessagePreview
                )
                .font(.callout)
                .lineLimit(2)
                .foregroundStyle(.secondary)
              }
              Spacer()
              if room.unreadCount > 0 {
                Text("\(room.unreadCount)")
                  .font(.caption.bold())
                  .foregroundStyle(.white)
                  .padding(.horizontal, 7).padding(.vertical, 3)
                  .background(Color.foundationAccent, in: Capsule())
              }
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
