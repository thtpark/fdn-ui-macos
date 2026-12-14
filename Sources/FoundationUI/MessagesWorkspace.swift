import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI
import UniformTypeIdentifiers

struct MessagesWorkspace: View {
  @Bindable var model: AppModel
  var showingAssistantInitially: Bool = false
  @State private var search = ""
  @State private var showingNewRoom = false
  @State private var showingRoomSettings = false
  @State private var composerText = ""
  @State private var replyTarget: RoomMessageRecord?
  @State private var attachedFiles: [FileAttachment] = []
  @State private var uploadingFile = false
  @State private var importingFile = false
  @State private var showingSharedFilePicker = false
  @State private var composerError: String?
  @State private var highlightedMessageID: String?
  @FocusState private var composerFocused: Bool

  private var showingAssistant: Bool {
    model.section == .chat
      || showingAssistantInitially && model.selectedRoomID == nil && model.actor?.founder == true
  }

  private var roomsQuery: ReadQuery {
    ReadQuery(.rooms, scope: model.roomFilter == "all" ? "" : model.roomFilter)
  }

  private var loadedRooms: [RoomRecord] {
    let items = model.rooms(roomsQuery)
    let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return items }
    return items.filter { room in
      room.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))
        .localizedCaseInsensitiveContains(trimmed)
        || room.lastMessagePreview.localizedCaseInsensitiveContains(trimmed)
        || room.memberIDs.contains {
          model.name(for: $0).localizedCaseInsensitiveContains(trimmed)
        }
    }
  }

  private var selectedRoom: RoomRecord? {
    guard let id = model.selectedRoomID else { return nil }
    if let single = model.resource(ReadQuery(.room, id: id)).value,
      let parsed = try? RoomRecord(single)
    {
      return parsed
    }
    return model.rooms(roomsQuery).first { $0.id == id }
      ?? model.rooms().first { $0.id == id }
  }

  private var availableDirectPeers: [JSONValue] {
    let existingDirectPeers = Set(
      model.rooms(ReadQuery(.rooms)).compactMap { $0.directPeerID(actorID: model.actor?.id) })
    return model.agents.filter { agent in
      guard let id = agent.id, id != model.actor?.id, agent["active"]?.boolean == true else {
        return false
      }
      return !existingDirectPeers.contains(id)
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      sidebarPane
      Divider()
      if model.section == .chat {
        ChatWorkspace(model: model)
      } else if let roomID = model.selectedRoomID {
        roomConversationPane(roomID: roomID)
      } else {
        emptyConversationState
      }
    }
    .sheet(isPresented: $showingNewRoom) {
      NewRoomSheet(model: model, isPresented: $showingNewRoom)
    }
    .sheet(isPresented: $showingRoomSettings) {
      if let room = selectedRoom {
        RoomMembersSheet(model: model, room: room, isPresented: $showingRoomSettings)
      }
    }
    .sheet(isPresented: $showingSharedFilePicker) {
      SharedFilePickerSheet(model: model, room: selectedRoom) { picked in
        for item in picked {
          if let att = item.attachment, !attachedFiles.contains(where: { $0.id == att.id }) {
            attachedFiles.append(att)
          }
        }
        composerFocused = true
      }
    }
    .fileImporter(
      isPresented: $importingFile,
      allowedContentTypes: [.item, .data, .image, .movie],
      allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls):
        Task { await uploadAndAttach(urls: urls) }
      case .failure(let error):
        composerError = error.localizedDescription
      }
    }
    .task(id: [roomsQuery.scope, model.selectedRoomID ?? ""]) {
      var queries: [ReadQuery] = [roomsQuery, ReadQuery(.inbox)]
      if let id = model.selectedRoomID {
        queries.append(ReadQuery(.room, id: id))
        queries.append(ReadQuery(.roomMessages, id: id))
      }
      model.activeQueries = queries
      await model.load(roomsQuery)
      await model.load(ReadQuery(.inbox))
      if let id = model.selectedRoomID {
        await model.load(ReadQuery(.room, id: id))
        await model.load(ReadQuery(.roomMessages, id: id))
      } else if let first = model.rooms(roomsQuery).first {
        model.selectedRoomID = first.id
      }
    }
    .onChange(of: model.selectedRoomID) { oldValue, newValue in
      if oldValue != newValue {
        replyTarget = nil
        composerError = nil
      }
    }
  }

  private var protectedHandoffs: [JSONValue] {
    model.resource(ReadQuery(.inbox)).items.filter { msg in
      let kind = msg["kind"]?.string ?? ""
      let origin = msg["origin"]?.string ?? ""
      return ["authentication", "authentication-refresh", "permission", "session", "health"]
        .contains(kind) || (origin == "service" && kind == "direct")
    }
  }

  private var roomFilterLabel: String {
    switch model.roomFilter {
    case "direct": "Direct"
    case "group": "Groups"
    case "project": "Projects"
    default: "All"
    }
  }

  private var sidebarPane: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Messages").font(.title2.bold())
        Spacer()
        if model.announcementAuthorityAvailable {
          Menu {
            Button("New conversation…", systemImage: "square.and.pencil") {
              showingNewRoom = true
            }
            Button("Announce to all agents…", systemImage: "megaphone") {
              model.announcement = AnnouncementRequest()
            }
          } label: {
            Label("New message", systemImage: "square.and.pencil")
              .labelStyle(.iconOnly)
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .disabled(!model.manualAvailable || model.writing)
          .accessibilityIdentifier("new-room-button")
        } else {
          Button {
            showingNewRoom = true
          } label: {
            Label("New chat", systemImage: "square.and.pencil")
              .labelStyle(.iconOnly)
          }
          .buttonStyle(.borderless)
          .disabled(!model.manualAvailable || model.writing)
          .accessibilityIdentifier("new-room-button")
        }
      }

      if !protectedHandoffs.isEmpty {
        DisclosureGroup("Agent alerts & handoffs (\(protectedHandoffs.count))") {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(protectedHandoffs, id: \.id) { handoff in
              ConversationMessageView(model: model, message: handoff)
              Divider()
            }
          }
          .padding(.top, 6)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.orange)
      }

      HStack(spacing: 8) {
        TextField("Search conversations…", text: $search)
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("messages-search")
        Menu {
          ForEach(
            [
              ("all", "All conversations"), ("direct", "Direct"), ("group", "Groups"),
              ("project", "Projects"),
            ],
            id: \.0
          ) { tag, title in
            Button {
              model.roomFilter = tag
            } label: {
              Label(
                title,
                systemImage: model.roomFilter == tag ? "checkmark" : "line.3.horizontal.decrease")
            }
          }
        } label: {
          Label(roomFilterLabel, systemImage: "line.3.horizontal.decrease")
            .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Filter conversations (\(roomFilterLabel))")
        .accessibilityIdentifier("messages-filter-menu")
      }

      if model.roomFilter != "all" {
        HStack {
          Text(roomFilterLabel).font(.caption.weight(.medium)).foregroundStyle(
            Color.foundationAccent)
          Spacer()
          Button("Clear") { model.roomFilter = "all" }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.foundationAccent)
        }
      }

      if model.actor?.founder == true {
        Button {
          model.section = .chat
        } label: {
          HStack(spacing: 10) {
            FoundationMark().frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
              Text("AI assistant")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(model.section == .chat ? Color.foundationAccent : .primary)
              Text("History on this Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 8).padding(.horizontal, 10)
          .background(
            model.section == .chat
              ? Color.foundationAccent.opacity(0.12) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("messages-ai-assistant")
        Divider()
      }

      ResourceContent(state: model.resource(roomsQuery)) { _ in
        EmptyView()
      }

      List(
        selection: Binding(
          get: { model.section == .chat ? nil : model.selectedRoomID },
          set: { newID in
            if let newID {
              model.selectedRoomID = newID
              if model.section == .chat { model.section = .messages }
            }
          })
      ) {
        ForEach(loadedRooms) { room in
          RoomSidebarRow(model: model, room: room)
            .tag(room.id)
        }
      }
      .listStyle(.plain)

      if model.resource(roomsQuery).value != nil && loadedRooms.isEmpty {
        Text("No matching conversations.")
          .font(.callout).foregroundStyle(.secondary)
          .padding(.vertical, 8)
      }
    }
    .padding(16)
    .frame(minWidth: 270, idealWidth: 305, maxWidth: 350)
    .background(.background)
  }

  private var emptyConversationState: some View {
    VStack(spacing: 14) {
      ContentUnavailableView(
        "Select a conversation or start a new chat",
        systemImage: "bubble.left.and.bubble.right",
        description: Text(
          "Message any agent 1:1, create a multi-agent group chat, or jump into a project room.")
      )
      Button {
        showingNewRoom = true
      } label: {
        Label("New conversation", systemImage: "square.and.pencil")
      }
      .buttonStyle(.borderedProminent)
      .disabled(!model.manualAvailable || model.writing)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private func roomConversationPane(roomID: String) -> some View {
    let messagesQuery = ReadQuery(.roomMessages, id: roomID)
    let messages = model.roomMessages(roomID)
    VStack(spacing: 0) {
      roomHeader(roomID: roomID)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            if model.resource(messagesQuery).nextCursor != nil {
              HStack {
                Spacer()
                Button("Load earlier messages") {
                  Task { await model.load(messagesQuery, more: true) }
                }
                .controlSize(.small)
                Spacer()
              }
              .padding(.vertical, 6)
            }

            if messages.isEmpty && !model.resource(messagesQuery).loading {
              VStack(spacing: 8) {
                Image(systemName: selectedRoom?.symbol ?? "bubble.left.and.bubble.right")
                  .font(.largeTitle)
                  .foregroundStyle(.secondary)
                Text("No messages yet")
                  .font(.headline)
                Text(roomPromptHint)
                  .font(.callout)
                  .foregroundStyle(.secondary)
                  .multilineTextAlignment(.center)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 48)
            }

            ForEach(messages) { message in
              RoomMessageBubble(
                model: model,
                room: selectedRoom,
                message: message,
                isHighlighted: highlightedMessageID == message.id,
                onReply: {
                  replyTarget = message
                  composerFocused = true
                },
                onJumpToQuote: { quotedID in
                  withAnimation {
                    highlightedMessageID = quotedID
                    proxy.scrollTo(quotedID, anchor: .center)
                  }
                }
              )
              .id(message.id)
            }
            Color.clear.frame(height: 1).id("room-bottom-\(roomID)")
          }
          .padding(.horizontal, 22)
          .padding(.vertical, 16)
        }
        .onAppear {
          if let target = model.selectedMessageID,
            messages.contains(where: { $0.id == target })
          {
            highlightedMessageID = target
            proxy.scrollTo(target, anchor: .center)
          } else {
            proxy.scrollTo("room-bottom-\(roomID)", anchor: .bottom)
          }
        }
        .onChange(of: messages.last?.id) { _, _ in
          withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("room-bottom-\(roomID)", anchor: .bottom)
          }
        }
      }
      .onDrop(of: [.fileURL], isTargeted: nil) { providers in
        handleDroppedFiles(providers)
      }

      Divider()
      composerBar(roomID: roomID)
    }
    .background(Color.workspaceCanvas)
  }

  private var roomPromptHint: String {
    guard let room = selectedRoom else {
      return "Send a message or share files to start collaborating."
    }
    switch room.kind {
    case "direct":
      return "Direct 1:1 chat. Messages automatically notify and prompt the agent."
    case "project":
      return
        "Dedicated project room. Messages prompt all project-team agents unless you @mention specific members."
    default:
      return
        "Group chat. Messages prompt all group members unless you @mention specific agents."
    }
  }

  @ViewBuilder
  private func roomHeader(roomID: String) -> some View {
    let room = selectedRoom
    HStack(spacing: 12) {
      ZStack {
        Circle()
          .fill(Color.foundationAccent.opacity(0.14))
          .frame(width: 38, height: 38)
        Image(systemName: room?.symbol ?? "bubble.left.and.bubble.right")
          .foregroundStyle(Color.foundationAccent)
      }
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(
            room?.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))
              ?? "Conversation"
          )
          .font(.headline)
          if let kind = room?.kind {
            StateBadge(text: kind)
          }
        }
        if let room {
          let active = workingRoomMembers(room)
          let blocked = blockedRoomMembers(room)
          if let first = active.first {
            HStack(spacing: 6) {
              Circle().fill(Color.green).frame(width: 6, height: 6)
              Text(
                room.kind == "direct"
                  ? first.status
                  : (active.count == 1
                    ? "\(first.name): \(first.status)"
                    : "\(first.name) +\(active.count - 1): \(first.status)")
              )
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            }
          } else if let firstBlocked = blocked.first {
            HStack(spacing: 6) {
              Circle().fill(Color.orange).frame(width: 6, height: 6)
              Text(
                room.kind == "direct"
                  ? firstBlocked.status
                  : (blocked.count == 1
                    ? "\(firstBlocked.name): \(firstBlocked.status)"
                    : "\(firstBlocked.name) +\(blocked.count - 1): \(firstBlocked.status)")
              )
              .font(.caption)
              .foregroundStyle(.orange)
              .lineLimit(1)
            }
          } else if room.kind == "direct",
            let peerID = room.directPeerID(actorID: model.actor?.id),
            let peer = model.agents.first(where: { $0.id == peerID })
          {
            Text(peer["status"]?["text"]?.string ?? peer["mode"]?.string ?? "Active")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          } else {
            Text(room.subtitle(actorID: model.actor?.id, nameFor: model.name(for:)))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
      Spacer()
      if let room, room.unreadCount > 0 {
        Button("Mark all read") {
          Task {
            _ = try? await model.perform(
              Mutation(.roomRead, target: roomID), notifyOnSuccess: false)
          }
        }
        .controlSize(.small)
        .disabled(model.writing)
      }
      if let room, room.kind == "project", !room.projectID.isEmpty {
        Button {
          model.selectedProjectID = room.projectID
          model.section = .projects
        } label: {
          Label("Project", systemImage: "folder")
        }
        .controlSize(.small)
      }
      if let room, room.kind == "direct", let peer = room.directPeerID(actorID: model.actor?.id) {
        Button {
          model.selectedAgentID = peer
          model.section = .agents
        } label: {
          Label("Agent", systemImage: "person")
        }
        .controlSize(.small)
      }
      if let room, room.kind != "direct" {
        Button {
          showingRoomSettings = true
        } label: {
          Label("Members (\(room.memberIDs.count))", systemImage: "person.badge.plus")
        }
        .controlSize(.small)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(.background)
  }

  private func workingRoomMembers(_ room: RoomRecord?) -> [(
    id: String, name: String, status: String
  )] {
    guard let room else { return [] }
    let selfID = model.actor?.id
    return room.memberIDs.compactMap { memberID in
      guard memberID != selfID,
        let agent = model.agents.first(where: { $0.id == memberID }),
        let status = agent["status"]?.object,
        status["state"]?.string == "working",
        status["stale"]?.boolean != true,
        let text = status["text"]?.string, !text.isEmpty
      else {
        return nil
      }
      return (memberID, model.name(for: memberID), text)
    }
  }

  private func blockedRoomMembers(_ room: RoomRecord?) -> [(
    id: String, name: String, status: String
  )] {
    guard let room else { return [] }
    let selfID = model.actor?.id
    return room.memberIDs.compactMap { memberID in
      guard memberID != selfID,
        let agent = model.agents.first(where: { $0.id == memberID }),
        let status = agent["status"]?.object,
        status["stale"]?.boolean != true,
        let state = status["state"]?.string,
        state == "blocked" || (room.kind == "direct" && state == "paused"),
        let text = status["text"]?.string, !text.isEmpty
      else {
        return nil
      }
      return (memberID, model.name(for: memberID), text)
    }
  }

  @ViewBuilder
  private func composerBar(roomID: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      let activeWorkers = workingRoomMembers(selectedRoom)
      let blockedWorkers = blockedRoomMembers(selectedRoom)
      if !activeWorkers.isEmpty {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text(
            activeWorkers.map {
              selectedRoom?.kind == "direct"
                ? "\($0.name) — \($0.status)" : "\($0.name): \($0.status)"
            }.joined(separator: " · ")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.foundationAccent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
      }
      if !blockedWorkers.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .font(.caption)
          Text(
            blockedWorkers.map {
              selectedRoom?.kind == "direct"
                ? "\($0.name) — \($0.status)" : "\($0.name): \($0.status)"
            }.joined(separator: " · ")
          )
          .font(.caption)
          .foregroundStyle(.primary)
          .lineLimit(1)
          Spacer(minLength: 0)
          if let first = blockedWorkers.first {
            Button("Inspect...") {
              model.selectedAgentID = first.id
              model.section = .agents
            }
            .controlSize(.mini)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
      }
      if let composerError {
        ErrorNotice(message: composerError)
      }
      if !model.manualAvailable {
        HStack(spacing: 8) {
          Image(systemName: "pause.circle")
          Text("Switch to manual mode to send messages or share files.")
            .font(.caption)
          Spacer()
          if let actor = model.actor, actor.founder {
            Button("Mode...") {
              model.editor = EditorRequest(.mode, target: actor.id, basis: actor.raw)
            }
            .controlSize(.small)
          }
        }
        .foregroundStyle(.secondary)
      }

      if let replyTarget {
        HStack(spacing: 10) {
          Rectangle()
            .fill(Color.foundationAccent)
            .frame(width: 3, height: 32)
          VStack(alignment: .leading, spacing: 2) {
            Text("Replying to \(model.name(for: replyTarget.senderID))")
              .font(.caption.weight(.semibold))
              .foregroundStyle(Color.foundationAccent)
            Text(
              replyTarget.body.isEmpty
                ? "Shared \(replyTarget.attachments.count) attachment(s)"
                : replyTarget.body.replacingOccurrences(of: "\n", with: " ")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          }
          Spacer()
          Button {
            self.replyTarget = nil
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Cancel reply")
        }
        .padding(8)
        .background(Color.foundationAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
      }

      if !attachedFiles.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(attachedFiles) { file in
              HStack(spacing: 6) {
                Image(
                  systemName: file.inlineVideo
                    ? "film" : file.inlineImage ? "photo" : "paperclip")
                Text(file.name).lineLimit(1)
                Button {
                  removeAttachedFile(file)
                } label: {
                  Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
              }
              .font(.caption)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(Color.secondary.opacity(0.12), in: Capsule())
            }
          }
        }
      }

      HStack(alignment: .bottom, spacing: 10) {
        Menu {
          Button {
            importingFile = true
          } label: {
            Label("Upload from Mac...", systemImage: "arrow.up.doc")
          }
          Button {
            showingSharedFilePicker = true
          } label: {
            Label("Choose from Shared Files...", systemImage: "folder.badge.person.crop")
          }
        } label: {
          if uploadingFile {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: "paperclip")
              .font(.title3)
          }
        }
        .menuStyle(.borderlessButton)
        .frame(width: 26)
        .help("Upload a file or attach from Shared Files")
        .disabled(!model.manualAvailable || model.writing || uploadingFile || model.preview)
        .accessibilityIdentifier("attach-file-button")

        if let room = selectedRoom, room.kind != "direct" {
          Menu {
            ForEach(room.memberIDs.filter { $0 != model.actor?.id }, id: \.self) { memberID in
              let agentName = model.name(for: memberID)
              Button("@\(agentName)") {
                insertMention(agentName)
              }
            }
          } label: {
            Image(systemName: "at")
              .font(.title3)
          }
          .menuStyle(.borderlessButton)
          .frame(width: 26)
          .help("Mention a room member")
        }

        TextField(
          "Message \(selectedRoom?.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:)) ?? "")...",
          text: $composerText,
          axis: .vertical
        )
        .lineLimit(1...8)
        .textFieldStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
          RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.secondary.opacity(0.28), lineWidth: 1)
        )
        .focused($composerFocused)
        .onKeyPress(.return, phases: .down) { keyPress in
          if keyPress.modifiers.contains(.shift) {
            return .ignored
          }
          if canSendMessage {
            Task { await sendCurrentMessage(roomID: roomID) }
            return .handled
          }
          return .ignored
        }
        .accessibilityIdentifier("messages-composer-input")

        Button {
          Task { await sendCurrentMessage(roomID: roomID) }
        } label: {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 26))
            .foregroundStyle(canSendMessage ? Color.foundationAccent : Color.secondary.opacity(0.4))
        }
        .buttonStyle(.plain)
        .disabled(!canSendMessage)
        .accessibilityIdentifier("messages-send-button")
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
    .background(.background)
  }

  private var canSendMessage: Bool {
    model.manualAvailable && !model.writing && !uploadingFile
      && (!composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !attachedFiles.isEmpty)
  }

  private func insertMention(_ name: String) {
    let token = name.contains(" ") ? "@{\(name)} " : "@\(name) "
    if composerText.isEmpty || composerText.hasSuffix(" ") || composerText.hasSuffix("\n") {
      composerText += token
    } else {
      composerText += " " + token
    }
    composerFocused = true
  }

  private func removeAttachedFile(_ file: FileAttachment) {
    attachedFiles.removeAll { $0.id == file.id }
    composerText = composerText.replacingOccurrences(of: file.markdown, with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func sendCurrentMessage(roomID: String) async {
    composerError = nil
    var text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    for file in attachedFiles where (file.inlineImage || file.inlineVideo) {
      if !text.contains("foundation-file://\(file.id)") {
        text = text.isEmpty ? file.markdown : text + "\n\n" + file.markdown
      }
    }
    var payload: [String: JSONValue] = [
      "body": .string(text),
      "origin": .string("human"),
      "response_requested": .bool(true),
    ]
    if let replyTarget {
      payload["reply_to_id"] = .string(replyTarget.id)
    }
    if !attachedFiles.isEmpty {
      payload["attachment_ids"] = .array(attachedFiles.map { .string($0.id) })
    }
    let savedText = composerText
    let savedReply = replyTarget
    let savedFiles = attachedFiles
    composerText = ""
    replyTarget = nil
    attachedFiles = []
    do {
      _ = try await model.perform(
        Mutation(.roomSend, target: roomID, body: .object(payload)),
        notifyOnSuccess: false)
    } catch {
      composerText = savedText
      replyTarget = savedReply
      attachedFiles = savedFiles
      composerError = error.localizedDescription
    }
  }

  private func uploadAndAttach(urls: [URL]) async {
    guard !urls.isEmpty else { return }
    uploadingFile = true
    composerError = nil
    defer { uploadingFile = false }
    for url in urls {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      do {
        let mediaType = Self.detectMediaType(for: url)
        let uploaded = try await model.uploadFile(source: url, mediaType: mediaType)
        let attachment = try FileAttachment(uploaded)
        if !attachedFiles.contains(where: { $0.id == attachment.id }) {
          attachedFiles.append(attachment)
        }
      } catch {
        composerError = error.localizedDescription
        break
      }
    }
  }

  private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
    guard model.manualAvailable, !model.writing, !model.preview else { return false }
    for provider in providers
    where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let url: URL?
        if let data = item as? Data {
          url = URL(dataRepresentation: data, relativeTo: nil)
        } else {
          url = item as? URL
        }
        if let url {
          Task { @MainActor in
            await uploadAndAttach(urls: [url])
          }
        }
      }
    }
    return true
  }

  static func detectMediaType(for url: URL) -> String {
    if let type = UTType(filenameExtension: url.pathExtension.lowercased()),
      let mime = type.preferredMIMEType
    {
      return mime
    }
    switch url.pathExtension.lowercased() {
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "gif": return "image/gif"
    case "webp": return "image/webp"
    case "mp4", "m4v": return "video/mp4"
    case "mov": return "video/quicktime"
    case "webm": return "video/webm"
    default: return "application/octet-stream"
    }
  }
}

private struct RoomSidebarRow: View {
  let model: AppModel
  let room: RoomRecord

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      ZStack {
        Circle()
          .fill(Color.foundationAccent.opacity(0.12))
          .frame(width: 36, height: 36)
        Image(systemName: room.symbol)
          .font(.subheadline)
          .foregroundStyle(Color.foundationAccent)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(room.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:)))
            .font(.headline)
            .lineLimit(1)
          Spacer(minLength: 4)
          if room.lastMessageAt > 0 {
            Text(
              Date(timeIntervalSince1970: TimeInterval(room.lastMessageAt)),
              style: .time
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
          }
        }
        HStack(alignment: .center, spacing: 6) {
          Text(previewSubtitle)
            .font(.caption)
            .foregroundStyle(room.unreadCount > 0 ? .primary : .secondary)
            .fontWeight(room.unreadCount > 0 ? .medium : .regular)
            .lineLimit(2)
          Spacer(minLength: 4)
          if room.mentionCount > 0 {
            Text("@")
              .font(.caption2.bold())
              .foregroundStyle(.white)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Color.orange, in: Capsule())
          }
          if room.unreadCount > 0 {
            Text("\(room.unreadCount)")
              .font(.caption2.bold())
              .foregroundStyle(.white)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Color.foundationAccent, in: Capsule())
          }
        }
      }
    }
    .padding(.vertical, 6)
  }

  private var previewSubtitle: String {
    if !room.lastMessagePreview.isEmpty {
      if room.kind != "direct", !room.lastSenderID.isEmpty {
        let sender =
          room.lastSenderID == model.actor?.id ? "You" : model.name(for: room.lastSenderID)
        return "\(sender): \(room.lastMessagePreview)"
      }
      return room.lastMessagePreview
    }
    return room.subtitle(actorID: model.actor?.id, nameFor: model.name(for:))
  }
}

private struct RoomMessageBubble: View {
  let model: AppModel
  let room: RoomRecord?
  let message: RoomMessageRecord
  let isHighlighted: Bool
  let onReply: () -> Void
  let onJumpToQuote: (String) -> Void
  @State private var hovering = false

  private var outgoing: Bool {
    message.isOutgoing(actorID: model.actor?.id)
  }

  private var readSummary: String? {
    let readers = message.readBy.filter { $0.agentID != message.senderID }
    guard !readers.isEmpty else { return nil }
    if room?.kind == "direct" {
      return "Read"
    }
    let names = readers.map { model.name(for: $0.agentID) }
    if names.count <= 2 {
      return "Read by " + names.joined(separator: ", ")
    }
    return "Read by \(names[0]) + \(names.count - 1)"
  }

  var body: some View {
    HStack(alignment: .bottom, spacing: 8) {
      if outgoing { Spacer(minLength: 60) }

      VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
        if !outgoing {
          HStack(spacing: 6) {
            EntityLink(message.senderID)
              .font(.caption.weight(.semibold))
            if message.origin == "ai" {
              Text("AI")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.secondary.opacity(0.14), in: Capsule())
            }
          }
        }

        VStack(alignment: .leading, spacing: 8) {
          if let preview = message.replyPreview {
            Button {
              onJumpToQuote(preview.id)
            } label: {
              HStack(spacing: 8) {
                Rectangle()
                  .fill(Color.foundationAccent)
                  .frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                  Text(model.name(for: preview.senderID))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.foundationAccent)
                  Text(
                    preview.body.isEmpty && preview.attachmentCount > 0
                      ? "Shared \(preview.attachmentCount) attachment(s)"
                      : preview.body
                  )
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
                }
              }
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
          }

          RoomMessageContent(model: model, message: message)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 620, alignment: .leading)
        .background(
          outgoing
            ? Color.foundationAccent.opacity(0.15)
            : Color(nsColor: .controlBackgroundColor),
          in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 16)
            .strokeBorder(
              isHighlighted ? Color.foundationAccent : Color.secondary.opacity(0.14),
              lineWidth: isHighlighted ? 2 : 1)
        )
        .contextMenu {
          Button {
            onReply()
          } label: {
            Label("Reply to message", systemImage: "arrowshape.turn.up.left")
          }
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.body, forType: .string)
          } label: {
            Label("Copy text", systemImage: "doc.on.doc")
          }
        }

        HStack(spacing: 8) {
          if hovering {
            Button {
              onReply()
            } label: {
              Label("Reply", systemImage: "arrowshape.turn.up.left")
                .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.foundationAccent)
          }
          Text(
            Date(timeIntervalSince1970: TimeInterval(message.createdAt)),
            style: .time
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
          if let readSummary {
            Label(readSummary, systemImage: "checkmark.circle.fill")
              .font(.caption2)
              .foregroundStyle(Color.foundationAccent)
          }
        }
      }

      if !outgoing { Spacer(minLength: 60) }
    }
    .onHover { hovering = $0 }
  }
}

private struct NewRoomSheet: View {
  let model: AppModel
  @Binding var isPresented: Bool
  @State private var kind = "direct"
  @State private var groupName = ""
  @State private var selectedPeer = ""
  @State private var selectedMembers = Set<String>()
  @State private var selectedProject = ""
  @State private var failure: String?
  @State private var creating = false

  private var otherAgents: [JSONValue] {
    model.agents.filter { $0.id != model.actor?.id && $0["active"]?.boolean == true }
  }

  private var activeProjects: [JSONValue] {
    model.projects.filter {
      $0.id != "project_adhoc" && $0["archived"]?.boolean != true
    }
  }

  private var canCreate: Bool {
    guard !creating && model.manualAvailable && !model.writing else { return false }
    switch kind {
    case "direct": return !selectedPeer.isEmpty
    case "project": return !selectedProject.isEmpty
    default: return !selectedMembers.isEmpty
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("New Conversation").font(.title2.bold())

      Picker("Conversation type", selection: $kind) {
        Text("1:1 Direct").tag("direct")
        Text("Group Chat").tag("group")
        Text("Project Room").tag("project")
      }
      .pickerStyle(.segmented)

      if let failure {
        ErrorNotice(message: failure)
      }

      switch kind {
      case "direct":
        Picker("Agent", selection: $selectedPeer) {
          Text("Choose an agent").tag("")
          ForEach(otherAgents, id: \.id) { agent in
            Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
          }
        }
      case "project":
        Picker("Project", selection: $selectedProject) {
          Text("Choose a project").tag("")
          ForEach(activeProjects, id: \.id) { project in
            Text(project["name"]?.string ?? "Project").tag(project.id ?? "")
          }
        }
        Text(
          "Each project has a dedicated chat room with Founder, delegates, and assigned task agents."
        )
        .font(.caption).foregroundStyle(.secondary)
      default:
        TextField("Group name (optional)", text: $groupName)
          .textFieldStyle(.roundedBorder)
        Text("Select agents to include:").font(.subheadline.weight(.medium))
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(otherAgents, id: \.id) { agent in
              let id = agent.id ?? ""
              Toggle(
                agent["name"]?.string ?? id,
                isOn: Binding(
                  get: { selectedMembers.contains(id) },
                  set: { checked in
                    if checked {
                      selectedMembers.insert(id)
                    } else {
                      selectedMembers.remove(id)
                    }
                  })
              )
            }
          }
        }
        .frame(maxHeight: 200)
      }

      HStack {
        Spacer()
        Button("Cancel") { isPresented = false }
        Button(creating ? "Opening..." : "Open Chat") {
          Task { await createRoom() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canCreate)
      }
    }
    .padding(24)
    .frame(width: 460)
  }

  private func createRoom() async {
    creating = true
    failure = nil
    defer { creating = false }
    var body: [String: JSONValue] = ["kind": .string(kind)]
    switch kind {
    case "direct":
      body["member_ids"] = .array([.string(selectedPeer)])
    case "project":
      body["project_id"] = .string(selectedProject)
    default:
      if !groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        body["name"] = .string(groupName.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      body["member_ids"] = .array(selectedMembers.sorted().map(JSONValue.string))
    }
    do {
      let proposal = try await model.perform(
        Mutation(.roomCreate, body: .object(body)),
        notifyOnSuccess: false)
      if let id = proposal.result?.id {
        model.selectedRoomID = id
        isPresented = false
      }
    } catch {
      failure = error.localizedDescription
    }
  }
}

private struct RoomMembersSheet: View {
  let model: AppModel
  let room: RoomRecord
  @Binding var isPresented: Bool
  @State private var name: String
  @State private var addMembers = Set<String>()
  @State private var saving = false
  @State private var failure: String?

  init(model: AppModel, room: RoomRecord, isPresented: Binding<Bool>) {
    self.model = model
    self.room = room
    _isPresented = isPresented
    _name = State(initialValue: room.name)
  }

  private var addableAgents: [JSONValue] {
    model.agents.filter { agent in
      guard let id = agent.id, agent["active"]?.boolean == true else { return false }
      return !room.memberIDs.contains(id)
    }
  }

  private var hasChanges: Bool {
    (room.kind == "group"
      && name.trimmingCharacters(in: .whitespacesAndNewlines) != room.name)
      || !addMembers.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(room.kind == "project" ? "Project Room Members" : "Group Chat Settings")
        .font(.title2.bold())

      if let failure { ErrorNotice(message: failure) }

      if room.kind == "group" {
        TextField("Group name", text: $name)
          .textFieldStyle(.roundedBorder)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Current members (\(room.memberIDs.count))")
          .font(.subheadline.weight(.semibold))
        ForEach(room.memberIDs, id: \.self) { id in
          Label(model.name(for: id), systemImage: "person.fill")
            .font(.callout)
        }
      }

      if !addableAgents.isEmpty {
        Divider()
        Text("Add agents to this room")
          .font(.subheadline.weight(.semibold))
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(addableAgents, id: \.id) { agent in
              let id = agent.id ?? ""
              Toggle(
                agent["name"]?.string ?? id,
                isOn: Binding(
                  get: { addMembers.contains(id) },
                  set: { checked in
                    if checked { addMembers.insert(id) } else { addMembers.remove(id) }
                  })
              )
            }
          }
        }
        .frame(maxHeight: 160)
      }

      HStack {
        Spacer()
        Button("Close") { isPresented = false }
        if hasChanges {
          Button(saving ? "Saving..." : "Save Changes") {
            Task { await saveChanges() }
          }
          .buttonStyle(.borderedProminent)
          .disabled(saving || !model.manualAvailable || model.writing)
        }
      }
    }
    .padding(24)
    .frame(width: 440)
  }

  private func saveChanges() async {
    saving = true
    failure = nil
    defer { saving = false }
    var body: [String: JSONValue] = [:]
    if room.kind == "group",
      name.trimmingCharacters(in: .whitespacesAndNewlines) != room.name
    {
      body["name"] = .string(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if !addMembers.isEmpty {
      body["add_member_ids"] = .array(addMembers.sorted().map(JSONValue.string))
    }
    do {
      _ = try await model.perform(
        Mutation(.roomChange, target: room.id, body: .object(body)),
        notifyOnSuccess: false)
      isPresented = false
    } catch {
      failure = error.localizedDescription
    }
  }
}

struct ConversationMessageView: View {
  let model: AppModel
  let message: JSONValue

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        EntityLink(message["sender_id"]?.string).font(.subheadline.weight(.semibold))
        Spacer()
        if let kind = message["kind"]?.string {
          StateBadge(text: kind)
        }
      }
      MessageContent(model: model, message: message)
      HumanHelpButton(model: model, message: message)
    }
  }
}
