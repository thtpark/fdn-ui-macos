import FoundationCore
import SwiftUI

struct TaskDiscussionView: View {
  let model: AppModel
  let taskID: String
  let task: JSONValue
  let worklogs: Bool
  private var query: ReadQuery { ReadQuery(.discussion, id: taskID) }

  var body: some View {
    let state = model.resource(query)
    let discussion = model.discussion(taskID)
    VStack(alignment: .leading, spacing: 18) {
      WorkspaceCard {
        HStack {
          Text(worklogs ? "Worklogs" : "Comment threads").font(.headline)
          Spacer()
          ManualButton(
            title: worklogs ? "Add worklog" : "Start a thread",
            symbol: worklogs ? "text.alignleft" : "plus.bubble", model: model,
            request: EditorRequest(worklogs ? .worklog : .comment, target: taskID, basis: task))
        }
        Text(
          worklogs
            ? "Intentional progress and checkpoint records, separate from comment conversations."
            : "Each conversation starts with its original comment. Replies stay with that thread; comments are not approval."
        ).font(.callout).foregroundStyle(.secondary)
        Text(
          worklogs
            ? "\(discussion.worklogs.count) worklogs loaded"
            : "\(discussion.threads.count) threads / \(state.items.filter { $0["kind"]?.string == "comment" }.count) comments loaded"
        ).font(.caption).foregroundStyle(.secondary)
      }
      ResourceContent(state: state) { _ in
        ForEach(discussion.issues, id: \.self) { ErrorNotice(message: $0) }
        if worklogs {
          if discussion.worklogs.isEmpty {
            Text("No worklogs in the loaded entries.").foregroundStyle(.secondary)
          }
          ForEach(discussion.worklogs, id: \.id) { entry in
            WorkspaceCard { DiscussionEntryView(model: model, taskID: taskID, entry: entry) }
          }
        } else {
          if discussion.threads.isEmpty {
            Text("No comment threads in the loaded entries.").foregroundStyle(.secondary)
          }
          ForEach(discussion.contextIDs, id: \.self) { id in
            if let failure = model.resource(ReadQuery(.entry, id: id)).failure {
              ErrorNotice(message: "Earlier comment context could not be refreshed: \(failure)")
            }
          }
          if !discussion.missingAncestorIDs.isEmpty {
            WorkspaceCard {
              Text(
                "Some original comments are outside the loaded pages. Thread context is fetched read-only, in bounded batches."
              ).font(.callout).foregroundStyle(.secondary)
              Button("Load earlier thread context") {
                Task { await model.loadCommentAncestors(taskID) }
              }
            }
          }
          ForEach(discussion.threads) { thread in
            WorkspaceCard {
              if let original = thread.original {
                if original["kind"]?.string == "worklog" {
                  HStack {
                    Text("Comments on a worklog").font(.headline)
                    Spacer()
                    Button("Open Worklogs") { model.taskTab = "Worklogs" }
                  }
                  DisclosureGroup("Original worklog context") {
                    DiscussionEntryView(model: model, taskID: taskID, entry: original)
                  }
                } else {
                  Text("Original comment").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                  DiscussionEntryView(model: model, taskID: taskID, entry: original)
                }
              } else {
                Label("Starting comment not loaded yet", systemImage: "bubble.left")
                  .font(.headline)
              }
              if !thread.replies.isEmpty {
                Divider()
                Text("Replies").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(thread.replies, id: \.id) { entry in
                  HStack(alignment: .top, spacing: 14) {
                    RoundedRectangle(cornerRadius: 2)
                      .fill(Color.foundationAccent.opacity(0.25)).frame(width: 3)
                    DiscussionEntryView(model: model, taskID: taskID, entry: entry)
                  }.padding(.leading, 12).padding(.vertical, 8)
                }
              }
              Text(
                "\(thread.loadedCount) comments from loaded pages; earlier context may also be shown."
              ).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        if state.nextCursor != nil {
          Button("Load more discussion entries") { Task { await model.load(query, more: true) } }
          Text("Comments and worklogs share CLI pages but are displayed in separate tabs.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }.task(id: worklogs ? nil : state.capturedAt) {
      if !worklogs { await model.loadCommentAncestors(taskID, refresh: true) }
    }
  }
}

private struct DiscussionEntryView: View {
  let model: AppModel
  let taskID: String
  let entry: JSONValue

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top) {
        Text(model.name(for: entry["author_id"]?.string)).font(.headline)
        VStack(alignment: .leading, spacing: 4) {
          EntityTimestamp(
            seconds: entry["created_at"]?.integer,
            label: entry["kind"]?.string == "worklog" ? "Recorded" : "Posted")
          if let edited = entry["updated_at"]?.integer,
            edited > (entry["created_at"]?.integer ?? 0)
          {
            EntityTimestamp(seconds: edited, label: "Edited")
          }
        }
        Spacer()
      }
      HStack {
        if entry["kind"]?.string == "comment", entry["author_id"]?.string == model.actor?.id,
          let entryID = entry.id
        {
          ManualButton(
            title: "Edit", symbol: "pencil", model: model,
            request: EditorRequest(.commentEdit, target: entryID, basis: entry))
        }
        ManualButton(
          title: entry["kind"]?.string == "worklog" ? "Comment on worklog" : "Reply",
          symbol: "arrowshape.turn.up.left", model: model,
          request: EditorRequest(.comment, target: taskID, basis: entry))
        if entry["kind"]?.string == "worklog" {
          Text("Replies appear in Comments.").font(.caption).foregroundStyle(.secondary)
        }
      }
      Text(entry["body"]?.string ?? "Body not supplied").textSelection(.enabled).lineSpacing(5)
      JSONInspector(value: entry, title: "Entry, parent, mentions and body generation")
    }
  }
}
