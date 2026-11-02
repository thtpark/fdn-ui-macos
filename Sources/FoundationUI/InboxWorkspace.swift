import FoundationCore
import FoundationMedia
import SwiftUI

struct InboxWorkspace: View {
  @Bindable var model: AppModel
  @State private var openID = ""
  private var query: ReadQuery {
    model.inboxFolder == "pending"
      ? ReadQuery(.inbox, urgent: model.inboxUrgent)
      : ReadQuery(.messageHistory, folder: model.inboxFolder)
  }
  private var selection: Binding<String?> {
    Binding(
      get: {
        guard let id = model.selectedMessageID else { return nil }
        let message =
          model.resource(ReadQuery(.message, id: id)).value
          ?? model.resource(query).items.first { $0.id == id }
        return message.flatMap(MessageConversation.rootID) ?? id
      },
      set: { model.selectedMessageID = $0 })
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text(
            model.inboxFolder == "pending"
              ? "Pending inbox"
              : model.inboxFolder == "sent" ? "Sent messages" : "Received messages"
          ).font(.title2.bold())
          Spacer()
          ManualButton(
            title: "New", symbol: "square.and.pencil", model: model,
            request: EditorRequest(.message))
        }
        Text("One row per conversation. Displayed incoming messages are marked read.").font(
          .callout
        ).foregroundStyle(.secondary)
        Picker("Mailbox", selection: $model.inboxFolder) {
          Text("Pending").tag("pending")
          Text("Received").tag("received")
          Text("Sent").tag("sent")
        }.pickerStyle(.segmented)
        if model.inboxFolder == "pending" { Toggle("Urgent only", isOn: $model.inboxUrgent) }
        HStack {
          TextField("Open retained message by ID", text: $openID).textFieldStyle(.roundedBorder)
            .onSubmit(openMessage)
          Button("Open", action: openMessage).disabled(
            openID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        ResourceContent(state: model.resource(query)) { _ in
          Text(
            "\(model.conversations(query).count) conversations / \(model.resource(query).items.count) matching messages loaded"
          ).font(.caption)
            .foregroundStyle(.secondary)
        }
        List(selection: selection) {
          ForEach(model.conversations(query)) { conversation in
            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Text(
                  model.inboxFolder == "sent"
                    ? "To "
                      + model.name(
                        for: MessageConversation.otherParty(
                          conversation.original ?? conversation.latest, actorID: model.actor?.id))
                    : model.name(
                      for: MessageConversation.otherParty(
                        conversation.original ?? conversation.latest, actorID: model.actor?.id))
                ).font(.headline)
                if conversation.urgent {
                  Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    .accessibilityLabel("Urgent")
                }
              }
              if let original = conversation.original {
                Text(original["body"]?.string ?? "Body not supplied").lineLimit(3)
                EntityTimestamp(seconds: original["created_at"]?.integer, label: "Started")
              } else {
                Text(
                  model.resource(ReadQuery(.message, id: conversation.id)).failure == nil
                    ? "Loading the starting message..." : "Starting message unavailable"
                ).foregroundStyle(.secondary)
              }
              EntityTimestamp(
                seconds: conversation.latest?["created_at"]?.integer, label: "Latest loaded")
              Text(
                "\(conversation.messages.count) matching messages loaded / \(conversation.unacknowledged) without read acknowledgement"
              )
              .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 10).tag(conversation.id)
          }
        }.listStyle(.plain)
        if model.resource(query).value != nil && model.resource(query).items.isEmpty {
          Text("No messages in this page.").foregroundStyle(.secondary)
        }
        if model.resource(query).nextCursor != nil {
          Button("Load more matching messages") { Task { await model.load(query, more: true) } }
        }
        if model.resource(query).newerAvailable {
          Button("New messages - show latest") { Task { await model.load(query, reset: true) } }
        }
      }.padding(20).frame(minWidth: 270, idealWidth: 310, maxWidth: 360).background(.background)
      Divider()
      if let id = model.selectedMessageID {
        ConversationView(model: model, id: id, inboxQuery: query)
      } else {
        ContentUnavailableView(
          "Choose a conversation", systemImage: "bubble.left.and.bubble.right",
          description: Text(
            "Private to its parties. Displayed messages are marked read; replies and disposition remain separate."
          )
        ).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.task(id: query) {
      model.activeQueries = [query]
      await model.load(query)
    }.task(id: model.resource(query).capturedAt) {
      await model.loadConversationOrigins(query)
    }
  }
  private func openMessage() {
    let value = openID.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty { model.selectedMessageID = value }
  }
}

struct ConversationView: View {
  let model: AppModel
  let id: String
  let inboxQuery: ReadQuery
  private var messageQuery: ReadQuery { ReadQuery(.message, id: id) }
  private var selected: JSONValue? {
    model.resource(messageQuery).value
      ?? model.resource(inboxQuery).items.first { $0.id == id }
  }
  private var rootID: String { selected.flatMap(MessageConversation.rootID) ?? id }
  private var originalQuery: ReadQuery { ReadQuery(.message, id: rootID) }
  private var threadQuery: ReadQuery { ReadQuery(.threadPage, id: rootID) }
  private var messages: [JSONValue] {
    chronological((selected.map { [$0] } ?? []) + model.resource(threadQuery).items)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(
          title: model.name(
            for: MessageConversation.otherParty(
              model.resource(originalQuery).value ?? selected, actorID: model.actor?.id)),
          subtitle: "Conversation grouped by its original message"
        ) {
          if let latest = messages.last, let latestID = latest.id,
            ["direct", "request", "request-update"].contains(latest["kind"]?.string ?? "")
          {
            ManualButton(
              title: "Reply", symbol: "arrowshape.turn.up.left", model: model,
              request: EditorRequest(.reply, target: latestID, basis: latest))
          }
        }
        if originalQuery != messageQuery, let failure = model.resource(messageQuery).failure {
          ErrorNotice(message: failure)
        }
        ResourceContent(state: model.resource(originalQuery)) { original in
          WorkspaceCard {
            Text("Original message").font(.headline)
            ConversationMessageView(model: model, message: original)
          }
        }
        WorkspaceCard {
          HStack {
            Text("Replies").font(.headline)
            Spacer()
            Text("\(messages.filter { $0.id != rootID }.count) loaded").font(.caption)
              .foregroundStyle(.secondary)
            if model.resource(threadQuery).nextCursor != nil {
              Button("Load older replies") { Task { await model.load(threadQuery, more: true) } }
            }
          }
          if model.resource(threadQuery).newerAvailable {
            Button("New replies - show latest") {
              Task { await model.load(threadQuery, reset: true) }
            }
          }
          ResourceContent(state: model.resource(threadQuery)) { _ in
            let replies = messages.filter { $0.id != rootID }
            if replies.isEmpty {
              Text("No replies in the loaded page.").foregroundStyle(.secondary)
            }
            ForEach(replies, id: \.id) { message in
              ConversationMessageView(model: model, message: message)
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  Color.foundationAccent.opacity(
                    message["sender_id"]?.string == model.actor?.id ? 0.06 : 0.02),
                  in: RoundedRectangle(cornerRadius: 10))
            }
          }
          Text(
            "Counts cover loaded messages only. The starting message is shown even when it is outside this mailbox or page. Read receipts and dispositions apply to individual messages, never the whole thread."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }.padding(28).background(NativeScrollMemory(model: model, key: "message:\(rootID)"))
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: id) { await model.load(messageQuery) }
      .task(id: rootID) {
        model.activeQueries = [inboxQuery, messageQuery, originalQuery, threadQuery]
        await model.load(originalQuery)
        await model.load(threadQuery)
      }
  }
}

private struct ConversationMessageView: View {
  let model: AppModel
  let message: JSONValue
  @State private var diagnosis = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top) {
        Text(model.name(for: message["sender_id"]?.string)).font(.headline)
        Spacer()
        EntityTimestamp(seconds: message["created_at"]?.integer, label: "Sent")
      }
      MessageContent(model: model, message: message)
      HumanHelpButton(model: model, message: message)
      HStack {
        StateBadge(text: message["state"]?.string ?? "not supplied")
        if let read = message["read_at"]?.integer, read > 0 {
          EntityTimestamp(seconds: read, label: "Read")
        } else {
          Text("Read not acknowledged").font(.caption).foregroundStyle(.secondary)
        }
      }
      if let id = message.id {
        ViewThatFits(in: .horizontal) {
          HStack { actions(id) }
          VStack(alignment: .leading) { actions(id) }
        }
        Toggle("Inspect reply diagnosis (read-only)", isOn: $diagnosis)
        if diagnosis {
          QueryInspector(
            model: model, query: ReadQuery(.messageDiagnostics, id: id),
            title: "Observed response lifecycle, not completion proof")
        }
      }
      Text(
        message["response_requested"]?.boolean == true
          ? "An AI response was requested; this is not proof of completion."
          : "No automatic AI response requested."
      ).font(.caption).foregroundStyle(.secondary)
      if let expiry = message["expires_at"]?.integer, expiry > 0 {
        EntityTimestamp(seconds: expiry, label: "Expires; opening or replying does not renew")
      }
      JSONInspector(value: message, title: "Message, reply, receipt and request metadata")
    }
  }

  @ViewBuilder private func actions(_ id: String) -> some View {
    if ["direct", "request", "request-update"].contains(message["kind"]?.string ?? "") {
      ManualButton(
        title: "Reply", symbol: "arrowshape.turn.up.left", model: model,
        request: EditorRequest(.reply, target: id, basis: message))
    }
    if message["recipient_id"]?.string == model.actor?.id,
      message["kind"]?.string != "agent-operation"
    {
      ManualButton(
        title: "Mark read", symbol: "eye", model: model,
        request: EditorRequest(.messageRead, target: id, basis: message))
      ManualButton(
        title: "Handled / defer...", symbol: "checkmark.circle", model: model,
        request: EditorRequest(.messageReceipt, target: id, basis: message))
      if message["request"] != nil {
        ManualButton(
          title: "Report actual request state...", symbol: "text.badge.checkmark", model: model,
          request: EditorRequest(.requestReport, target: id, basis: message))
      }
    }
  }
}
