import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI
import UniformTypeIdentifiers

struct MessagesWorkspace: View {
  @Bindable var model: AppModel
  var showingAssistantInitially: Bool = false
  @Bindable var state: MessageWorkspaceState
  @State private var showingNewRoom = false
  @State private var showingRoomSettings = false
  private var search: String { state.search }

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

  var body: some View {
    HStack(spacing: 0) {
      sidebarPane
      Divider()
      if model.section == .chat {
        ChatWorkspace(model: model)
      } else if let inboxMessage = selectedInboxMessage {
        if let peer = MessageConversation.otherParty(inboxMessage, actorID: model.actor?.id),
          state.openedContact == inboxMessage.id
        {
          PrivateTimeline(model: model, state: state, peer: peer, focus: inboxMessage)
            .id(peer)
        } else if state.openedContact == inboxMessage.id,
          let entry = model.inboxPartition().entries.first(where: { $0.contains(inboxMessage.id ?? "") }),
          entry.health != nil
        {
          ScrollView {
            InboxEntryView(model: model, state: state, entry: entry).padding(20)
          }
        } else {
          InboxMessageDetailPane(model: model, state: state, message: inboxMessage)
            .id(inboxMessage.id)
        }
      } else if let roomID = model.selectedRoomID {
        RoomPane(
          model: model, state: state, roomID: roomID, selectedRoom: selectedRoom,
          draft: state.draft(for: roomID), showingRoomSettings: $showingRoomSettings
        ).id(roomID)
      } else if let id = selectedInboxID {
        ResourceContent(state: model.resource(ReadQuery(.message, id: id))) { _ in
          Text("This message is unavailable.")
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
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
    .task(
      id: [
        model.actor?.id ?? "", roomsQuery.scope, model.selectedRoomID ?? "",
        selectedInboxID ?? "",
      ]
    ) {
      guard model.connected else { return }
      var detail: [ReadQuery] = []
      if let id = model.selectedRoomID {
        detail = [ReadQuery(.roomMessages, id: id), ReadQuery(.room, id: id)]
      } else if let inboxID = selectedInboxID {
        detail = [ReadQuery(.message, id: inboxID)]
      }
      let lists = [roomsQuery, model.inboxQuery]
      model.activeQueries = detail + lists
      // Keep subscribed lists mounted. A selection only needs to fetch its own detail.
      for query in detail + lists where model.resource(query).value == nil {
        guard !Task.isCancelled else { return }
        await model.load(query)
      }
      if !Task.isCancelled, model.selectedRoomID == nil, selectedInboxID == nil,
        !showingAssistant, model.inboxPartition().allItems.isEmpty,
        let first = model.rooms(roomsQuery).first
      {
        model.selectedRoomID = first.id
      }
    }
  }

  private var selectedInboxID: String? {
    guard model.selectedRoomID == nil,
      let id = model.selectedMessageID,
      id.hasPrefix("message_")
    else { return nil }
    return id
  }

  private var selectedInboxMessage: JSONValue? {
    guard let id = selectedInboxID else { return nil }
    let partition = model.inboxPartition()
    if let match = partition.allItems.first(where: { $0.id == id }) {
      return match
    }
    if let cached = model.resource(ReadQuery(.message, id: id)).value,
      !InboxPartition.isRuntimeControl(cached),
      !InboxPartition.isRoomMessage(cached, roomMessageIDs: model.knownRoomMessageIDs())
    {
      return cached
    }
    return nil
  }

  private func matchesSearch(_ message: JSONValue) -> Bool {
    let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    let senderName = model.name(for: message["sender_id"]?.string)
    let category = InboxPartition.categoryTitle(for: message)
    let body = message["body"]?.string ?? ""
    let kind = message["kind"]?.string ?? ""
    let projectName = InboxPartition.projectID(for: message).map { model.name(for: $0) } ?? ""
    return senderName.localizedCaseInsensitiveContains(trimmed)
      || category.localizedCaseInsensitiveContains(trimmed)
      || body.localizedCaseInsensitiveContains(trimmed)
      || kind.localizedCaseInsensitiveContains(trimmed)
      || projectName.localizedCaseInsensitiveContains(trimmed)
  }

  private var lanes: [MessageLane] {
    let partition = model.inboxPartition()
    return MessageLane.grouped(
      rooms: loadedRooms, entries: partition.entries, actorID: model.actor?.id,
      captured: model.resource(model.inboxQuery).capturedAt
    ) { message in
      guard matchesSearch(message) else { return false }
      if InboxPartition.isProtectedAlert(message) { return true }
      switch model.roomFilter {
      case "group": return false
      case "project": return InboxPartition.projectID(for: message) != nil
      case "direct": return InboxPartition.projectID(for: message) == nil
      default: return true
      }
    }
  }

  private func select(_ lane: MessageLane) {
    let focus = lane.entries.first?.latest.id
    state.openedContact = lane.room == nil ? focus : nil
    model.selectedMessageID = lane.room == nil || !lane.attentionIDs.isEmpty ? focus : nil
    model.selectedRoomID = lane.room?.id
    if model.section == .chat { model.section = .messages }
  }

  private func selection(_ rows: [MessageLane]) -> Binding<String?> {
    Binding(
      get: {
        guard model.section != .chat else { return nil }
        if let roomID = model.selectedRoomID {
          return rows.first { $0.room?.id == roomID }?.id
        }
        guard let selectedInboxID else { return nil }
        return rows.first { $0.entries.contains { $0.contains(selectedInboxID) } }?.id
      },
      set: { id in
        if let lane = rows.first(where: { $0.id == id }) { select(lane) }
      })
  }

  private func rowsForSection(_ items: [MessageLane]) -> some View {
    ForEach(items) { lane in
      MessageLaneRow(model: model, lane: lane)
        .tag(lane.id)
        .contextMenu {
          if let room = lane.room {
            Button("Open chat") {
              state.openedContact = nil
              model.selectedMessageID = nil
              model.selectedRoomID = room.id
              model.section = .messages
            }
          }
          ForEach(lane.entries) { entry in
            Button {
              state.openedContact = entry.health == nil ? nil : entry.latest.id
              model.selectedMessageID = entry.latest.id
              model.selectedRoomID = entry.health == nil ? nil : lane.room?.id
              model.section = .messages
            } label: {
              Label(
                entry.health?.title
                  ?? String(InboxPartition.headlineAndPreview(for: entry.latest).preview.prefix(65)),
                systemImage: InboxPartition.symbol(for: entry.latest))
            }
          }
        }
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

      HStack(spacing: 8) {
        TextField("Search conversations…", text: $state.search)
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

      TimelineView(.periodic(from: .now, by: 30)) { _ in
        inboxList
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
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 12)
    .frame(minWidth: 256, idealWidth: 295, maxWidth: 312)
    .background(.background)
  }

  private var inboxList: some View {
    let rows = lanes
    let urgent = rows.filter(\.needsAttention)
    let recent = rows.filter { !$0.needsAttention }
    let unread = rows.filter { $0.unread > 0 }
    return VStack(spacing: 9) {
      Picker("Filter", selection: $state.filter) {
        Text("All").tag(MessageWorkspaceState.Filter.all)
        Text("Needs you \(urgent.count)").tag(MessageWorkspaceState.Filter.attention)
        Text("Unread").tag(MessageWorkspaceState.Filter.unread)
      }
      .labelsHidden().pickerStyle(.segmented)
      .accessibilityIdentifier("messages-attention-filter")
      ResourceContent(state: model.resource(roomsQuery)) { _ in
        EmptyView()
      }
      let inbox = model.resource(model.inboxQuery)
      if let inboxFailure = inbox.failure {
        HStack(spacing: 8) {
          ErrorNotice(message: inboxFailure)
          Button("Retry") {
            Task { await model.load(model.inboxQuery, reset: true) }
          }
          .controlSize(.small)
        }
      }
      let empty =
        state.filter == .attention
        ? urgent.isEmpty
        : state.filter == .unread ? unread.isEmpty : rows.isEmpty
      List(selection: selection(rows)) {
        if state.filter == .all {
          if !urgent.isEmpty { Section("Needs you") { rowsForSection(urgent) } }
          if !recent.isEmpty { Section("Recent") { rowsForSection(recent) } }
        } else {
          rowsForSection(state.filter == .attention ? urgent : unread)
        }
      }
      .listStyle(.plain)
      .overlay {
        if empty, !inbox.loading, model.resource(roomsQuery).value != nil {
          Text(
            search.isEmpty && state.filter != .all ? "All caught up" : "No matching conversations."
          )
          .foregroundStyle(.secondary)
        }
      }
      if inbox.nextCursor != nil {
        Button(
          model.inboxQuery.kind == .messageHistory
            ? "Load older inbox messages" : "Load more inbox messages"
        ) {
          Task { await model.load(model.inboxQuery, more: true) }
        }
        .disabled(inbox.loading)
        .controlSize(.small)
        .accessibilityIdentifier("messages-load-older-inbox")
      }

    }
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

}

private struct RoomPane: View {
  let model: AppModel
  let state: MessageWorkspaceState
  let roomID: String
  let selectedRoom: RoomRecord?
  @Bindable var draft: MessageDraft
  @Binding var showingRoomSettings: Bool
  @State private var importingFile = false
  @State private var showingSharedFilePicker = false
  @State private var highlightedMessageID: String?
  @State private var atBottom = true
  @State private var waitingCount = 0
  @FocusState private var composerFocused: Bool

  private var composerText: String {
    get { draft.text }
    nonmutating set { draft.text = newValue }
  }
  private var replyTarget: RoomMessageRecord? {
    get { draft.reply }
    nonmutating set { draft.reply = newValue }
  }
  private var attachedFiles: [FileAttachment] {
    get { draft.files }
    nonmutating set { draft.files = newValue }
  }
  private var uploadingFile: Bool {
    get { draft.uploading }
    nonmutating set { draft.uploading = newValue }
  }
  private var composerError: String? {
    get { draft.error }
    nonmutating set { draft.error = newValue }
  }

  var body: some View {
    VStack(spacing: 0) {
      roomHeader(roomID: roomID)
      Divider()
      timeline
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in handleDroppedFiles(providers) }
      Divider()
      composerBar(roomID: roomID)
    }
    .background(.background)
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
  }

  private var deliveries: [InboxEntry] {
    guard let peer = selectedRoom?.directPeerID(actorID: model.actor?.id) else { return [] }
    return model.inboxPartition().entries.filter {
      MessageConversation.otherParty($0.latest, actorID: model.actor?.id) == peer
    }
  }

  private var timeline: some View {
    let messagesQuery = ReadQuery(.roomMessages, id: roomID)
    let resource = model.resource(messagesQuery)
    let items = MessageTimelineItem.merge(model.roomMessages(roomID), deliveries)
    let bottomID = "room-bottom-" + roomID
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if let error = resource.failure {
            ErrorNotice(message: error)
          }
          if resource.nextCursor != nil {
            HStack {
              Spacer()
              Button("Load earlier messages") {
                Task { await model.load(messagesQuery, more: true) }
              }
              .disabled(resource.loading).controlSize(.small)
              Spacer()
            }
          }
          if items.isEmpty && resource.failure == nil {
            if resource.value == nil {
              ProgressView("Loading messages…").controlSize(.small)
                .frame(maxWidth: .infinity).padding()
            } else {
              ContentUnavailableView(
                "No messages yet", systemImage: selectedRoom?.symbol ?? "bubble.left",
                description: Text(roomPromptHint))
            }
          }
          ForEach(items) { item in
            timelineEntry(item, proxy: proxy).id(item.id)
          }
          if let text = draft.pending {
            PendingBubble(text: text)
          }
          GeometryReader { bounds in
            Color.clear.preference(
              key: MessageBottomPreference.self,
              value: bounds.frame(in: .named("room-scroll-" + roomID)).maxY)
          }.frame(height: 1).id(bottomID)
        }.padding(.horizontal, 22).padding(.vertical, 16)
      }
      .coordinateSpace(name: "room-scroll-" + roomID)
      .background(
        GeometryReader { bounds in
          Color.clear.preference(key: MessageHeightPreference.self, value: bounds.size.height)
        }
      )
      .onPreferenceChange(MessageHeightPreference.self) { height in
        viewHeight = height
      }
      .onPreferenceChange(MessageBottomPreference.self) { bottom in
        guard viewHeight > 0 else { return }
        atBottom = bottom.map { $0 < viewHeight + 40 } ?? false
        if atBottom { waitingCount = 0 }
      }
      .onChange(of: items.last?.id, initial: true) { old, new in
        guard new != nil else { return }
        if let target = model.selectedMessageID, old == nil || old == new,
          let row = items.first(where: { $0.contains(target) })
        {
          highlightedMessageID = target
          proxy.scrollTo(row.id, anchor: .center)
        } else if old == nil || old == new || atBottom || draft.pending != nil {
          proxy.scrollTo(bottomID, anchor: .bottom)
        } else if let index = items.firstIndex(where: { $0.id == old }) {
          waitingCount += items.count - index - 1
        }
      }
      .onChange(of: draft.pending) { _, pending in
        if pending != nil { proxy.scrollTo(bottomID, anchor: .bottom) }
      }
      .onChange(of: model.selectedMessageID) { _, target in
        if let target, let row = items.first(where: { $0.contains(target) }) {
          highlightedMessageID = target
          proxy.scrollTo(row.id, anchor: .center)
        }
      }
      .overlay(alignment: .bottom) {
        if waitingCount > 0 {
          Button {
            proxy.scrollTo(bottomID, anchor: .bottom)
            waitingCount = 0
          } label: {
            Label(
              waitingCount == 1 ? "1 new message" : "\(waitingCount) new messages",
              systemImage: "arrow.down")
          }.buttonStyle(.borderedProminent).padding(12)
        }
      }
    }
  }
  @State private var viewHeight: CGFloat = 0

  @ViewBuilder
  private func timelineEntry(_ item: MessageTimelineItem, proxy: ScrollViewProxy) -> some View {
    switch item {
    case .delivery(let entry):
      InboxEntryView(model: model, state: state, entry: entry)
    case .room(let message):
      RoomMessageBubble(
        model: model, room: selectedRoom, message: message,
        isHighlighted: highlightedMessageID == message.id,
        onReply: {
          replyTarget = message
          composerFocused = true
        },
        onJumpToQuote: { quotedID in
          highlightedMessageID = quotedID
          proxy.scrollTo(quotedID, anchor: .center)
        })
    }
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
    HStack(spacing: 9) {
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
          .font(.headline).lineLimit(1).truncationMode(.tail)
          .help(
            room?.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))
              ?? "Conversation")
        }
        if let room {
          let active = workingRoomMembers(room)
          let blocked = blockedRoomMembers(room)
          if let first = active.first, blocked.isEmpty {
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
      .frame(maxWidth: .infinity, alignment: .leading)
      if let room {
        HStack(spacing: 12) {
          if room.kind == "direct", let peer = room.directPeerID(actorID: model.actor?.id) {
            if model.actor?.founder == true {
              Button("Sessions", systemImage: "terminal") {
                model.selectedAgentID = peer
                model.section = .sessions
              }.help("Open sessions")
            }
            Button("Agent", systemImage: "person") {
              model.selectedAgentID = peer
              model.section = .agents
            }.help("View agent")
          } else {
            if room.kind == "project", !room.projectID.isEmpty {
              Button("Project", systemImage: "folder") {
                model.selectedProjectID = room.projectID
                model.section = .projects
              }.help("Open project")
            }
            Button("Members (\(room.memberIDs.count))", systemImage: "person.2") {
              showingRoomSettings = true
            }.help("View members (\(room.memberIDs.count))")
          }
          let blocked = blockedRoomMembers(room)
          if room.unreadCount > 0 || !blocked.isEmpty {
            Menu {
              if room.unreadCount > 0 {
                Button("Mark all read") {
                  Task {
                    do {
                      _ = try await model.perform(
                        Mutation(.roomRead, target: roomID), notifyOnSuccess: false)
                    } catch {
                      model.notice = error.localizedDescription
                    }
                  }
                }.disabled(model.writing)
              }
              if !blocked.isEmpty {
                Section("Inspect") {
                  ForEach(blocked.map(\.id), id: \.self) { id in
                    Button(model.name(for: id)) {
                      model.selectedAgentID = id
                      model.section = .agents
                    }
                  }
                }
              }
            } label: {
              Label("Conversation actions", systemImage: "ellipsis.circle")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).help("Conversation actions")
          }
        }
        .buttonStyle(.borderless).labelStyle(.iconOnly).fixedSize()
      }
    }
    .padding(.horizontal, 16)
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
      if let composerError {
        ErrorNotice(message: composerError)
      }
      if model.actor?.mode != "manual" {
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

      if let room = selectedRoom, room.kind != "direct" {
        Text(promptAudience(room)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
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
          text: $draft.text,
          axis: .vertical
        )
        .lineLimit(1...8)
        .disabled(draft.pending != nil)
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
    draft.pending == nil && model.manualAvailable && !model.writing && !uploadingFile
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
    guard canSendMessage, roomID == model.selectedRoomID else { return }
    draft.beginSending()
    do {
      _ = try await model.perform(
        Mutation(.roomSend, target: roomID, body: .object(payload)),
        notifyOnSuccess: false)
      draft.finishSending()
    } catch {
      draft.finishSending(error: error.localizedDescription)
    }
  }

  private func promptAudience(_ room: RoomRecord) -> String {
    let words = Set(draft.text.split { $0.isWhitespace || ",.:;!?".contains($0) }.map(String.init))
    let mentioned = room.memberIDs.filter { $0 != model.actor?.id }.compactMap { id -> String? in
      let name = model.name(for: id)
      if words.contains("@" + name) || words.contains("@" + id)
        || draft.text.contains("@{" + name + "}") || draft.text.contains("@{" + id + "}")
      {
        return name
      }
      return nil
    }
    return mentioned.isEmpty
      ? "Prompts all members" : "Prompts " + mentioned.joined(separator: ", ")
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

private struct MessageBottomPreference: PreferenceKey {
  static let defaultValue: CGFloat? = nil
  static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
    value = nextValue() ?? value
  }
}
private struct MessageHeightPreference: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}

private struct PendingBubble: View {
  let text: String
  var body: some View {
    VStack(alignment: .trailing, spacing: 4) {
      Text(text).lineLimit(8).padding(12)
        .background(Color.foundationAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
      Label("Sending…", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .trailing)
  }
}

private struct MessageLaneRow: View {
  let model: AppModel
  let lane: MessageLane

  private var title: String {
    if let peer = lane.peer { return model.name(for: peer) }
    return lane.room?.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))
      ?? lane.entries.first.map { InboxPartition.categoryTitle(for: $0.latest) } ?? "Messages"
  }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      ZStack {
        Circle().fill(Color.foundationAccent.opacity(0.13))
        if lane.peer != nil {
          Text(
            title.split(separator: " ").prefix(2).map { String($0.prefix(1)) }.joined().uppercased()
          )
          .font(.caption.weight(.semibold))
        } else {
          Image(systemName: lane.room?.symbol ?? "envelope").font(.subheadline)
        }
      }.frame(width: 34, height: 34).foregroundStyle(Color.foundationAccent)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 5) {
          Text(title).font(.headline).lineLimit(1)
          Spacer(minLength: 3)
          if lane.latest > 0 {
            Text(Date(timeIntervalSince1970: TimeInterval(lane.latest)), style: .time)
              .font(.caption2).foregroundStyle(.secondary)
          }
          if (lane.room?.mentionCount ?? 0) > 0 { Image(systemName: "at").foregroundStyle(.orange) }
          if lane.unread > 0 {
            Text("\(lane.unread)").font(.caption2.bold()).foregroundStyle(.white)
              .padding(.horizontal, 5).padding(.vertical, 2)
              .background(Color.foundationAccent, in: Capsule())
          }
        }
        if let room = lane.room,
          lane.entries.isEmpty
            || room.lastMessageAt >= (lane.entries.first?.date ?? 0)
            || room.unreadCount > 0
        {
          Text(roomPreview(room)).lineLimit(2).font(.caption)
            .foregroundStyle(room.unreadCount > 0 ? .primary : .secondary)
        }
        ForEach(lane.entries.prefix(2)) { entry in
          if let health = entry.health {
            Label(health.active ? health.title : "\(health.status) · \(health.title)", systemImage: "bolt.heart")
              .font(.caption).lineLimit(2)
              .foregroundStyle(health.active ? Color.orange : Color.secondary)
          } else {
            deliveryPreview(entry.latest)
          }
        }
        if lane.entries.count > 2 {
          Text("+\(lane.entries.count - 2) more").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }.padding(.vertical, 6).contentShape(Rectangle())
  }

  private func deliveryPreview(_ item: JSONValue) -> some View {
    let summary = InboxPartition.headlineAndPreview(for: item)
    let isProtected = InboxPartition.isProtectedAlert(item)
    let category =
      isProtected
      ? "Agent alerts"
      : InboxPartition.isAnnouncement(item)
        ? "Announcements"
        : InboxPartition.isDirectDelivery(item)
          ? "Private" : InboxPartition.categoryTitle(for: item)
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Image(systemName: InboxPartition.symbol(for: item))
        Text(category)
        if lane.attentionIDs.contains(item.id ?? ""), let expiry = item["expires_at"]?.integer,
          let observed = item["server_observed_at"]?.integer,
          let captured = model.resource(model.inboxQuery).capturedAt
        {
          let remaining = max(
            0, TimeInterval(expiry - observed) - Date().timeIntervalSince(captured))
          Text("· \(Int(ceil(remaining / 60))) min left")
        }
      }.font(.caption2.weight(.medium)).foregroundStyle(
        isProtected ? Color.orange : .foundationAccent)
      Text(summary.headline ?? summary.preview)
        .font(.caption).lineLimit(1)
        .foregroundStyle(InboxPartition.isUnread(item) ? .primary : .secondary)
    }
  }

  private func roomPreview(_ room: RoomRecord) -> String {
    if room.lastMessagePreview.isEmpty {
      return room.subtitle(actorID: model.actor?.id, nameFor: model.name(for:))
    }
    if room.kind != "direct", !room.lastSenderID.isEmpty {
      let name = model.name(for: room.lastSenderID)
      let sender = room.lastSenderID == model.actor?.id ? "You" : name
      let prefix = name + ": "
      let preview =
        room.lastMessagePreview.hasPrefix(prefix)
        ? String(room.lastMessagePreview.dropFirst(prefix.count)) : room.lastMessagePreview
      return "\(sender) · \(preview)"
    }
    return room.lastMessagePreview
  }
}

private extension InboxEntry.HealthSummary {
  var title: String {
    let name: String
    switch reason {
    case "reply-overdue": name = "Reply overdue"
    case "provider-reply-invalid": name = "Invalid provider reply"
    case "provider-timeout-streaming": name = "Provider time limit reached"
    case "heartbeat-missing": name = "Heartbeat missing"
    default: name = reason.replacingOccurrences(of: "-", with: " ").capitalized
    }
    return occurrences > 1 ? "\(name) ×\(occurrences)" : name
  }

  var status: String {
    if active { return "Active" }
    return replySettled ? "Request closed" : "Status changed"
  }
}

private struct InboxEntryView: View {
  let model: AppModel
  let state: MessageWorkspaceState
  let entry: InboxEntry
  @State private var expanded = false

  var body: some View {
    if let health = entry.health {
      VStack(alignment: .leading, spacing: 8) {
        DisclosureGroup(isExpanded: $expanded) {
          if expanded {
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(entry.records.reversed(), id: \.id) { message in
                HStack {
                  Circle().fill(InboxPartition.isUnread(message) ? Color.foundationAccent : .clear)
                    .frame(width: 6, height: 6)
                  Text(message["urgent"]?.boolean == true ? "Alert" : "Update")
                    .accessibilityValue(InboxPartition.isUnread(message) ? "Unread" : "Read")
                  EntityTimestamp(seconds: message["created_at"]?.integer)
                  Spacer()
                  Button("View original") {
                    state.openedContact = nil
                    model.selectedRoomID = nil
                    model.selectedMessageID = message.id
                  }
                  .controlSize(.small)
                  .accessibilityIdentifier("health-original-" + (message.id ?? ""))
                }
              }
            }.padding(.top, 6)
          }
        } label: {
          HStack(spacing: 8) {
            Label(health.title, systemImage: "bolt.heart.fill")
              .font(.headline).foregroundStyle(health.active ? Color.orange : .primary)
            Text(health.status).font(.caption).foregroundStyle(.secondary)
            if entry.isUnread {
              Circle().fill(Color.foundationAccent).frame(width: 6, height: 6)
                .accessibilityLabel("Unread")
            }
          }
        }
        HStack(spacing: 8) {
          let first = Date(timeIntervalSince1970: Double(entry.records[0]["created_at"]?.integer ?? 0))
          let last = Date(timeIntervalSince1970: Double(entry.date))
          Text(first.formatted(date: .abbreviated, time: .shortened))
          if entry.records.count > 1 {
            Image(systemName: "arrow.right")
            let sameDay = Calendar.current.isDate(first, inSameDayAs: last)
            Text(last.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened))
          }
          Spacer(minLength: 0)
          if let agent = entry.latest["sender_id"]?.string, model.canReadDiagnostics(agent) {
            Button("Diagnostics") { model.openAgentDiagnostics(agent) }
          }
          if entry.isUnread {
            Button("Mark read") { model.markHealthAlertsRead(entry) }
              .disabled(!model.messageReadAvailable)
              .help("Mark the \(entry.records.count) loaded health notices read")
          }
        }.font(.caption).foregroundStyle(.secondary).controlSize(.small)
        if let id = health.taskID { EntityLink(id).font(.caption).lineLimit(1) }
      }
      .padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
      .accessibilityIdentifier("health-alert-group")
    } else {
      InboxMessageDetailPane(model: model, state: state, message: entry.latest, embedded: true)
    }
  }
}

private struct PrivateTimeline: View {
  let model: AppModel
  let state: MessageWorkspaceState
  let peer: String
  let focus: JSONValue

  private var conversation: [InboxEntry] {
    let partition = model.inboxPartition()
    // An explicit deep link can point outside the current page.
    let entries = partition.entries.contains { $0.contains(focus.id ?? "") }
      ? partition.entries : InboxEntry.grouped(partition.allItems + [focus])
    return entries.reversed().filter {
      MessageConversation.otherParty($0.latest, actorID: model.actor?.id) == peer
    }
  }

  var body: some View {
    let entries = conversation
    VStack(spacing: 0) {
      HStack {
        Text(model.name(for: peer)).font(.headline)
        Spacer()
        if model.actor?.founder == true {
          Button("Sessions", systemImage: "terminal") {
            model.selectedAgentID = peer
            model.section = .sessions
          }
        }
        Button("Open chat", systemImage: "bubble.left") {
          Task {
            do { _ = try await model.openDirectRoom(with: peer) } catch {
              model.notice = error.localizedDescription
            }
          }
        }.disabled(!model.manualAvailable)
      }.padding(16)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 16) {
            ForEach(entries) { entry in
              InboxEntryView(model: model, state: state, entry: entry).id(entry.id)
            }
          }.padding(20)
        }.onChange(of: focus.id, initial: true) { _, id in
          if let id, let row = entries.first(where: { $0.contains(id) }) {
            proxy.scrollTo(row.id, anchor: .center)
          }
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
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

private struct InboxMessageDetailPane: View {
  let model: AppModel
  let state: MessageWorkspaceState
  let message: JSONValue
  var embedded = false

  private var isProtected: Bool {
    InboxPartition.isProtectedAlert(message)
  }

  private var unread: Bool {
    InboxPartition.isUnread(message)
  }

  private var tint: Color {
    isProtected ? .orange : Color.foundationAccent
  }

  private var existingDirectRoom: RoomRecord? {
    guard let other = MessageConversation.otherParty(message, actorID: model.actor?.id),
      let actorID = model.actor?.id
    else { return nil }
    let targetID = RoomRecord.directRoomID(actorID, other)
    return model.rooms().first { $0.id == targetID }
  }

  var body: some View {
    if embedded {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          if let created = message["created_at"]?.integer {
            Text(Date(timeIntervalSince1970: TimeInterval(created)), style: .time)
          }
          Spacer()
          if !isProtected, let projectID = InboxPartition.projectID(for: message) {
            Button("Project room") {
              model.selectedMessageID = nil
              model.openProjectRoom(projectID: projectID)
            }
          }
        }.font(.caption).foregroundStyle(.secondary)
        detail
      }
    } else {
      VStack(spacing: 0) {
        header
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 16) { detail }.padding(22)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.workspaceCanvas)
    }
  }

  @ViewBuilder private var detail: some View {
    if isProtected {
      VStack(alignment: .leading, spacing: 12) {
        if let captured = model.messageCapturedAt(message.id ?? ""),
          let help = try? HumanHelp(message: message, capturedAt: captured)
        {
          TimelineView(.periodic(from: .now, by: 1)) { time in
            HStack {
              Label(
                help.purpose == "authentication"
                  ? "\(help.provider.capitalized) sign-in" : "Protected assistance",
                systemImage: "lock.shield"
              )
              .font(.headline)
              Spacer()
              if help.live(at: time.date), let end = message["expires_at"]?.integer,
                let start = message["server_observed_at"]?.integer
              {
                let minutes =
                  (TimeInterval(end - start) - time.date.timeIntervalSince(captured)) / 60
                Text("\(max(1, Int(ceil(minutes)))) min left").font(.caption)
              }
            }.foregroundStyle(.orange)
          }
        }
        ConversationMessageView(model: model, message: message)
      }
      .padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.28)))
      .accessibilityIdentifier("protected-alert-detail-card")
    } else {
      OrdinaryInboxDeliveryCard(model: model, message: message)
        .accessibilityIdentifier("ordinary-inbox-detail-card")
      actionRow
      if let id = message.id,
        let peer = MessageConversation.otherParty(message, actorID: model.actor?.id),
        ["direct", "request", "request-update"].contains(message["kind"]?.string ?? "")
      {
        PrivateReplyComposer(
          model: model, message: message, peer: peer, draft: state.draft(for: id))
      }
    }
  }

  private var header: some View {
    HStack(spacing: 12) {
      ZStack {
        Circle()
          .fill(tint.opacity(0.14))
          .frame(width: 38, height: 38)
        Image(systemName: InboxPartition.symbol(for: message))
          .foregroundStyle(tint)
      }
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(InboxPartition.categoryTitle(for: message))
            .font(.headline)
          if let state = message["state"]?.string, !state.isEmpty {
            StateBadge(text: state)
          }
          Text(unread ? "Unread" : "Read")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(unread ? tint : .secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(
              (unread ? tint : Color.secondary).opacity(0.14),
              in: Capsule()
            )
            .accessibilityIdentifier("inbox-detail-read-badge")
        }
        HStack(spacing: 6) {
          Text("From \(model.name(for: message["sender_id"]?.string))")
            .font(.caption)
            .foregroundStyle(.secondary)
          if let created = message["created_at"]?.integer, created > 0 {
            Text("·")
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(Date(timeIntervalSince1970: TimeInterval(created)), style: .date)
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(Date(timeIntervalSince1970: TimeInterval(created)), style: .time)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
      Spacer()
      if !isProtected,
        unread,
        let id = message.id,
        message["recipient_id"]?.string == model.actor?.id
      {
        Button("Mark read") {
          Task {
            _ = try? await model.perform(
              Mutation(.messageRead, target: id), notifyOnSuccess: false)
          }
        }
        .controlSize(.small)
        .disabled(!model.messageReadAvailable || model.writing)
        .accessibilityIdentifier("inbox-mark-read-button")
      }
      if !isProtected, let projectID = InboxPartition.projectID(for: message) {
        Button {
          model.selectedMessageID = nil
          model.openProjectRoom(projectID: projectID)
        } label: {
          Label("Project room", systemImage: "folder")
        }
        .controlSize(.small)
        .accessibilityIdentifier("inbox-open-project-room-button")
      }
      if !isProtected, let directRoom = existingDirectRoom {
        Button {
          model.selectedMessageID = nil
          model.selectedRoomID = directRoom.id
        } label: {
          Label("1:1 chat", systemImage: "bubble.left")
        }
        .controlSize(.small)
        .accessibilityIdentifier("inbox-open-direct-room-button")
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(.background)
  }

  @ViewBuilder
  private var actionRow: some View {
    if !isProtected, let id = message.id {
      HStack(spacing: 10) {
        if MessageConversation.otherParty(message, actorID: model.actor?.id) != nil,
          ["direct", "request", "request-update"].contains(message["kind"]?.string ?? "")
        {
          Button("Reply privately", systemImage: "arrowshape.turn.up.left") {
            state.draft(for: id).replyingPrivately = true
          }.disabled(!model.manualAvailable)
          Menu {
            Button("Reply with options…") {
              model.editor = EditorRequest(.reply, target: id, basis: message)
            }
            if embedded {
              Button("Open original message") {
                state.openedContact = nil
                model.selectedRoomID = nil
                model.selectedMessageID = id
              }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel("More reply options")
        }
        if message["recipient_id"]?.string == model.actor?.id,
          !InboxPartition.isRuntimeControl(message)
        {
          if InboxPartition.isOperationalRequest(message) {
            ManualButton(
              title: "Report request state…",
              symbol: "text.badge.checkmark",
              model: model,
              request: EditorRequest(.requestReport, target: id, basis: message))
          } else {
            ManualButton(
              title: "Handle / defer…",
              symbol: "checkmark.circle",
              model: model,
              request: EditorRequest(.messageReceipt, target: id, basis: message))
          }
        }
        Spacer(minLength: 0)
      }
    }
  }
}

private struct PrivateReplyComposer: View {
  let model: AppModel
  let message: JSONValue
  let peer: String
  @Bindable var draft: MessageDraft
  @FocusState private var focused: Bool

  var body: some View {
    if let sent = draft.sentPrivately {
      VStack(alignment: .trailing, spacing: 4) {
        Text(sent).textSelection(.enabled).padding(12)
          .background(Color.foundationAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        Text("Sent privately to \(model.name(for: peer))").font(.caption).foregroundStyle(
          .secondary)
      }.frame(maxWidth: .infinity, alignment: .trailing)
    }
    if let pending = draft.pending {
      PendingBubble(text: pending)
    } else if draft.replyingPrivately {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Label("Private reply to \(model.name(for: peer))", systemImage: "lock")
            .font(.caption).foregroundStyle(Color.foundationAccent)
          Spacer()
          Button {
            draft.replyingPrivately = false
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).accessibilityLabel("Close reply")
        }
        HStack {
          TextField("Reply…", text: $draft.text, axis: .vertical)
            .textFieldStyle(.plain).lineLimit(1...8).focused($focused)
            .onKeyPress(.return, phases: .down) { press in
              guard !press.modifiers.contains(.shift), canSend else { return .ignored }
              send()
              return .handled
            }
          Button(action: send) {
            Image(systemName: "arrow.up.circle.fill").font(.title2)
          }.buttonStyle(.plain).foregroundStyle(Color.foundationAccent)
            .disabled(!canSend).accessibilityLabel("Send private reply")
        }
        if let error = draft.error { ErrorNotice(message: error) }
      }.padding(12)
        .overlay(
          RoundedRectangle(cornerRadius: 10).strokeBorder(Color.foundationAccent.opacity(0.35))
        )
        .onAppear { focused = true }
    }
  }

  private var canSend: Bool {
    model.manualAvailable && draft.pending == nil && model.actor?.id != peer
      && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func send() {
    guard canSend, let actor = model.actor?.id, let id = message.id else { return }
    let request = EditorRequest(.reply, target: id, basis: message)
    var fields = EditorDraft(request: request, actorID: actor)
    guard fields.recipient == peer else { return }
    fields.body = draft.text
    draft.beginSending()
    Task {
      do {
        guard model.actor?.id == actor else { throw CLIFailure.invalid("Account changed.") }
        let mutation = try fields.mutation(for: request)
        _ = try await model.perform(mutation, notifyOnSuccess: false)
        draft.sentPrivately = fields.body
        draft.finishSending()
        draft.replyingPrivately = false
      } catch {
        draft.finishSending(error: error.localizedDescription)
      }
    }
  }
}

private struct OrdinaryInboxDeliveryCard: View {
  let model: AppModel
  let message: JSONValue

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        EntityLink(message["sender_id"]?.string)
          .font(.subheadline.weight(.semibold))
        if message["origin"]?.string == "ai" {
          Text("AI")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        Spacer()
        StateBadge(text: InboxPartition.categoryTitle(for: message))
      }

      if let announcement = message["announcement"]?.object {
        HStack(spacing: 10) {
          if let scope = announcement["scope"]?.string, !scope.isEmpty {
            StateBadge(text: "scope: \(scope)")
          }
          if let kind = announcement["kind"]?.string, !kind.isEmpty {
            StateBadge(text: kind)
          }
          if let projectID = InboxPartition.projectID(for: message) {
            EntityLink(projectID)
              .font(.caption.weight(.medium))
          }
        }
      }

      if let request = message["request"]?.object {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 10) {
            StateBadge(text: request["state"]?.string ?? "queued")
            if let actionKind = request["action"]?["kind"]?.string, !actionKind.isEmpty {
              StateBadge(text: "action: \(actionKind)")
            }
            if let projectID = InboxPartition.projectID(for: message) {
              EntityLink(projectID)
                .font(.caption.weight(.medium))
            }
            if let taskID = InboxPartition.taskID(for: message) {
              EntityLink(taskID)
                .font(.caption.weight(.medium))
            }
          }
          if let reason = request["reason"]?.string, !reason.isEmpty {
            Text("Decision note: \(reason)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }

      if let update = message["request_update"]?.object {
        HStack(spacing: 10) {
          if let state = update["state"]?.string, !state.isEmpty {
            StateBadge(text: state)
          }
          if let reqID = update["request_id"]?.string, !reqID.isEmpty {
            EntityLink(reqID)
              .font(.caption.weight(.medium))
          }
        }
      }

      MessageContent(model: model, message: message)
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      Color(nsColor: .controlBackgroundColor),
      in: RoundedRectangle(cornerRadius: 14)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 14)
        .strokeBorder(Color.secondary.opacity(0.16), lineWidth: 1)
    )
  }
}
