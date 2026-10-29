import FoundationCore
import SwiftUI

struct OverviewView: View {
  let model: AppModel
  private var tasksQuery: ReadQuery { ReadQuery(.tasks, assignee: model.actor?.id ?? "") }
  private var local: JSONValue? { model.resource(ReadQuery(.work)).value }
  private var work: JSONValue? { local?["work"] }
  private var tasks: [JSONValue] { model.resource(tasksQuery).items }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(
          title: "Your workspace, at a glance.",
          subtitle: "Your agent, its work, and what needs your attention."
        ) {
          ManualButton(
            title: "Message", symbol: "square.and.pencil", model: model,
            request: EditorRequest(.message)
          )
          .buttonStyle(.borderedProminent)
        }
        modeCard
        if let error = model.connectionError { ErrorNotice(message: error) }
        if let error = model.watchError { ErrorNotice(message: error) }
        HStack(alignment: .top, spacing: 18) {
          metric("Pending messages", query: ReadQuery(.inbox), destination: .inbox)
          metric("Assigned tasks", query: tasksQuery, destination: .tasks)
          metric("Mentions needing attention", query: ReadQuery(.mentions), destination: .activity)
        }
        HStack(alignment: .top, spacing: 18) {
          latestWork.frame(maxWidth: .infinity)
          computerStatus.frame(maxWidth: .infinity)
        }
        HStack(alignment: .top, spacing: 18) {
          recentMessages.frame(maxWidth: .infinity)
          recentTasks.frame(maxWidth: .infinity)
        }
        sharedNotes
        if !model.unresolved.isEmpty { unresolvedProposals }
      }.padding(32).background(NativeScrollMemory(model: model, key: "overview"))
        .frame(maxWidth: 1500, alignment: .leading).frame(maxWidth: .infinity)
    }
  }
  private var modeCard: some View {
    HStack(spacing: 16) {
      Image(systemName: model.actor?.mode == "manual" ? "pause.circle.fill" : "play.circle.fill")
        .font(.title).foregroundStyle(Color.foundationAccent)
      VStack(alignment: .leading, spacing: 6) {
        Text(model.actor?.mode == "manual" ? "Manual mode" : "AI mode - viewing only").font(
          .headline)
        Text(
          model.manualAvailable
            ? "Human controls are available. Current task and project authority still apply."
            : "Publishing is locked unless mode and identity are freshly confirmed as manual."
        )
        .font(.callout).foregroundStyle(.secondary)
        if let reason = model.actor?.raw["mode_reason"]?.string, !reason.isEmpty {
          Text(reason).font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer()
    }.padding(20).background(
      Color.foundationAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
  }
  private func metric(_ title: String, query: ReadQuery, destination: WorkspaceSection) -> some View
  {
    WorkspaceCard {
      HStack {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button("Open") { model.section = destination }.buttonStyle(.plain).foregroundStyle(
          Color.foundationAccent)
      }
      ResourceContent(state: model.resource(query)) { _ in
        HStack(alignment: .firstTextBaseline, spacing: 14) {
          Text("\(model.resource(query).items.count)").font(.system(size: 36, weight: .semibold))
          Text(query.kind == .tasks ? "loaded / current filter" : "in the loaded page").font(
            .caption
          ).foregroundStyle(.secondary)
        }
      }
    }
  }
  private var latestWork: some View {
    WorkspaceCard {
      HStack {
        Text("CURRENT WORK / LATEST RESULT").font(.caption.weight(.semibold)).foregroundStyle(
          .secondary)
        Spacer()
        Button("All details") { model.section = .diagnostics }
      }
      if let task = tasks.first(where: { $0.id == work?["task_id"]?.string }) ?? tasks.first {
        Text(task["title"]?.string ?? "Task title not supplied").font(.title2.weight(.semibold))
        Text(
          model.name(for: task["project_id"]?.string) + " / "
            + model.name(for: task["assignee_id"]?.string)
        ).foregroundStyle(.secondary)
        HStack {
          StateBadge(text: task["status"]?.string ?? "unknown")
          if task["status"]?.string == "completed" {
            Text(
              task["policy"]?["independent_verification"]?.boolean == true
                ? "Awaiting independent verification" : "Awaiting verification"
            ).font(.callout)
          }
        }
        Button("Open task and evidence") {
          model.selectedTaskID = task.id
          model.section = .tasks
        }
      } else {
        Text("No task is present in the loaded assignment snapshot.").foregroundStyle(.secondary)
      }
      Divider()
      Text(work?["activity_text"]?.string ?? "Activity not observed").font(.callout)
        .foregroundStyle(.secondary)
      JSONInspector(
        value: local ?? .null, title: "All local work, blockers, journals and fence metadata")
    }
  }
  private var computerStatus: some View {
    WorkspaceCard {
      Text("THIS COMPUTER").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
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
        Divider()
        Text("Process liveness is not work progress or authentication. Observations can be stale.")
          .font(.caption).foregroundStyle(.secondary)
        Button("Inspect diagnostics") { model.section = .diagnostics }
      }
    }
  }
  private var recentMessages: some View {
    WorkspaceCard {
      HStack {
        Text("Messages needing attention").font(.headline)
        Spacer()
        Button("Open inbox") { model.section = .inbox }
      }
      ResourceContent(state: model.resource(ReadQuery(.inbox))) { _ in
        if model.resource(ReadQuery(.inbox)).items.isEmpty {
          Text("No pending messages in this page.").foregroundStyle(.secondary)
        }
        ForEach(Array(model.resource(ReadQuery(.inbox)).items.prefix(3).enumerated()), id: \.offset)
        { _, message in
          Button {
            model.selectedMessageID = message.id
            model.section = .inbox
          } label: {
            VStack(alignment: .leading, spacing: 7) {
              Text(model.name(for: message["sender_id"]?.string)).font(.headline)
              Text(message["body"]?.string ?? "Body not supplied").lineLimit(2).foregroundStyle(
                .secondary)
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
          title: "Create", symbol: "plus", model: model, request: EditorRequest(.taskCreate))
      }
      ResourceContent(state: model.resource(tasksQuery)) { _ in
        if tasks.isEmpty {
          Text("No tasks match the loaded assignment filter.").foregroundStyle(.secondary)
        }
        ForEach(Array(tasks.prefix(3).enumerated()), id: \.offset) { _, task in
          Button {
            model.selectedTaskID = task.id
            model.section = .tasks
          } label: {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 7) {
                Text(task["title"]?.string ?? "Title not supplied").font(.headline)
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
  private var sharedNotes: some View {
    WorkspaceCard {
      HStack {
        VStack(alignment: .leading, spacing: 6) {
          Text("Shared context").font(.headline)
          Text(
            "Company notes and your own agent notes remain team-readable. Local knowledge stays separate."
          ).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Open notes") { model.section = .notes }
      }
    }
  }
  private var unresolvedProposals: some View {
    WorkspaceCard {
      Label("Unresolved human actions", systemImage: "exclamationmark.triangle").font(.headline)
      Text(
        "Do not send replacements. Inspect the retained exact proposals in Diagnostics before explicitly reconciling."
      ).foregroundStyle(.secondary)
      Button("Inspect \(model.unresolved.count) retained actions") { model.section = .diagnostics }
    }
  }
}
