import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI

struct ChatWorkspace: View {
  @Bindable var model: AppModel
  @State private var search = ""
  @State private var promptText = ""
  @State private var pendingDeleteID: String?
  @State private var showingProviderBrowser = false
  @State private var showingSharedFilePicker = false
  @State private var providerTerminalRequest: LocalProviderTerminalRequest?
  @State private var composerFocused = false
  @AppStorage("foundation.chat.composerHeight") private var customComposerHeight: Double = 0
  @State private var currentRenderedComposerHeight: CGFloat = 28

  static let minComposerHeight: Double = 26
  static let maxComposerHeight: Double = 400

  private static let starterPrompts = [
    "Summarize unread Messages rooms and tasks awaiting verification.",
    "Inspect all agents and highlight any stale or offline diagnostics.",
    "List projects, delegates, and my assigned tasks.",
    "List tasks in the Foundation project and check hosted repositories.",
  ]

  private var filteredChats: [ChatConversation] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return model.chats }
    return model.chats.filter { chat in
      chat.title.localizedCaseInsensitiveContains(query)
        || chat.turns.contains {
          $0.userPrompt.localizedCaseInsensitiveContains(query)
            || $0.assistantReply
              .localizedCaseInsensitiveContains(query)
        }
    }
  }

  private var activeProvider: ChatProviderOption? {
    model.chatProviders.first { $0.id == model.selectedChatProvider }
      ?? model.chatProviders.first(where: \.ready)
  }

  private var hasReadyProvider: Bool {
    model.chatProviders.isEmpty || model.chatProviders.contains(where: \.ready)
  }

  var body: some View {
    Group {
      if model.actor?.founder != true {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            PageHeading(title: "Chat") {}
            ErrorNotice(
              message:
                "Direct AI chat is Founder-only. Worker computers operate unattended through their configured controller."
            )
          }.padding(32).frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
      } else {
        HStack(spacing: 0) {
          conversationListPane
          Divider()
          chatDetailPane
        }
        .task(id: model.binding) {
          if model.chatProviders.isEmpty {
            await model.refreshChatProviders()
          }
        }
        .onChange(of: model.selectedChatID) { _, id in
          guard let id,
            let chat = model.chats.first(where: { $0.id == id })
          else { return }
          if let matched = model.chatProviders.first(where: {
            $0.id == chat.provider && $0.ready
          }) {
            model.selectedChatProvider = chat.provider
            model.selectedChatModel =
              chat.userPinnedModel
              ? chat.model
              : ChatConversation.preferredInteractiveModel(
                from: chat.model, availableModels: matched.models)
          }
        }
        .confirmationDialog(
          "Delete this local chat?",
          isPresented: Binding(
            get: { pendingDeleteID != nil },
            set: { if !$0 { pendingDeleteID = nil } })
        ) {
          if let id = pendingDeleteID {
            Button("Delete chat", role: .destructive) {
              Task {
                await model.deleteChat(id)
                pendingDeleteID = nil
              }
            }
          }
          Button("Cancel", role: .cancel) { pendingDeleteID = nil }
        } message: {
          Text(
            "Removes this local conversation from this Mac. Any dispatched server proposals and receipts remain in Diagnostics."
          )
        }
        .sheet(isPresented: $showingProviderBrowser) {
          LocalProviderBrowserSheet(model: model)
        }
        .sheet(isPresented: $showingSharedFilePicker) {
          SharedFilePickerSheet(
            model: model,
            room: nil,
            allowMultiple: true,
            title: "Reference Shared Files",
            confirmTitle: "Insert"
          ) { picked in
            let tokens = picked.map(\.referenceToken).joined(separator: " ")
            if promptText.isEmpty || promptText.hasSuffix(" ") || promptText.hasSuffix("\n") {
              promptText += tokens + " "
            } else {
              promptText += " " + tokens + " "
            }
            composerFocused = true
          }
        }
        .sheet(item: $providerTerminalRequest) { req in
          LocalProviderTerminalSheet(model: model, request: req)
        }
        .onAppear {
          consumePendingDraftInsertion()
        }
        .onChange(of: model.pendingChatDraftInsertion) { _, _ in
          consumePendingDraftInsertion()
        }
      }
    }
  }

  private var conversationListPane: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Chat").font(.title2.bold())
        Spacer()
        Button {
          Task {
            _ = await model.createChat()
            composerFocused = true
          }
        } label: {
          Label("New chat", systemImage: "plus")
        }
        .disabled(model.chatBusy || !model.founderChatAvailable)
        .accessibilityIdentifier("new-chat")
      }

      HStack(spacing: 8) {
        StateBadge(text: model.actor?.mode ?? "unknown")
        Text(
          model.actor?.mode == "manual"
            ? "Reads, UI & writes enabled" : "Reads & UI only"
        )
        .font(.caption).foregroundStyle(.secondary)
        Spacer()
        if let actor = model.actor, actor.mode != "manual" {
          Button("Mode...") {
            model.editor = EditorRequest(
              .mode, target: actor.id, basis: actor.raw)
          }
          .controlSize(.small)
          .disabled(model.writing)
        }
      }

      TextField("Filter chats", text: $search)
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("chat-search")

      if filteredChats.isEmpty {
        Text(
          model.chats.isEmpty
            ? "No saved chats on this Mac."
            : "No matching chats."
        )
        .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
        Spacer()
      } else {
        List(selection: $model.selectedChatID) {
          ForEach(filteredChats) { chat in
            VStack(alignment: .leading, spacing: 8) {
              HStack(alignment: .top) {
                Text(chat.title).font(.headline)
                  .lineLimit(2)
                Spacer(minLength: 4)
                Button {
                  pendingDeleteID = chat.id
                } label: {
                  Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(
                      .secondary)
                }
                .buttonStyle(.plain)
                .disabled(model.chatBusy)
                .help("Delete local chat")
                .accessibilityLabel(
                  "Delete \(chat.title)")
              }
              Text(
                providerSummary(
                  provider: chat.provider,
                  model: chat.model)
              )
              .font(.caption).foregroundStyle(.secondary)
              HStack {
                Text(
                  "\(chat.turns.count) \(chat.turns.count == 1 ? "turn" : "turns")"
                )
                .font(.caption2).foregroundStyle(
                  .secondary)
                Spacer()
                EntityTimestamp(
                  seconds: chat.updatedAt,
                  label: "")
              }
            }
            .padding(.vertical, 6)
            .tag(chat.id)
            .contextMenu {
              Button("Delete chat...", role: .destructive) {
                pendingDeleteID = chat.id
              }.disabled(model.chatBusy)
            }
          }
        }.listStyle(.plain)
      }
    }
    .padding(20)
    .frame(minWidth: 265, idealWidth: 300, maxWidth: 340)
    .background(.background)
  }

  private var chatDetailPane: some View {
    VStack(spacing: 0) {
      chatToolbar
      Divider()
      if let error = model.chatError {
        HStack(alignment: .top, spacing: 10) {
          ErrorNotice(message: error)
          Button {
            model.chatError = nil
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).padding(.top, 10).accessibilityLabel(
            "Dismiss chat error")
        }.padding(.horizontal, 24).padding(.top, 14)
      }
      if !model.chatLoadingProviders && !model.chatProviders.isEmpty
        && !model.chatProviders.contains(where: \.ready)
      {
        VStack(alignment: .leading, spacing: 10) {
          ErrorNotice(
            message:
              "No authenticated AI provider is ready on this Mac. Install or sign in to Antigravity CLI, Copilot, or Codex right here to start chatting."
          )
          HStack(spacing: 12) {
            Button("Sign in / Manage providers...") {
              showingProviderBrowser = true
            }
            .buttonStyle(.borderedProminent)
            Button("Providers & preferences") {
              model.section = .providers
            }
            Button("Recheck providers") {
              Task { await model.refreshChatProviders() }
            }
          }
        }.padding(.horizontal, 24).padding(.top, 14)
      } else if !model.chatLoadingProviders,
        let selected = activeProvider, !selected.ready
      {
        VStack(alignment: .leading, spacing: 10) {
          ErrorNotice(
            message:
              "\(selected.displayName) is not ready (\(selected.statusLabel)). Complete installation or sign-in below, or choose an authenticated provider in the toolbar."
          )
          HStack(spacing: 10) {
            if selected.path.isEmpty && ["antigravity", "copilot", "codex"].contains(selected.id) {
              Button("Install \(selected.displayName)...") {
                providerTerminalRequest = LocalProviderTerminalRequest(
                  kind: .installOrUpdate(provider: selected.id))
              }
              .buttonStyle(.borderedProminent)
            } else if selected.id == "antigravity" {
              Button(LocalizedStringKey(LocalProviderTerminalRequest.geminiKeyButtonTitle)) {
                providerTerminalRequest = LocalProviderTerminalRequest(
                  kind: .login(provider: "antigravity", flag: "--gemini-api-key"))
              }
              .buttonStyle(.borderedProminent)
              Button("Google OAuth...") {
                providerTerminalRequest = LocalProviderTerminalRequest(
                  kind: .login(provider: "antigravity", flag: "--oauth"))
              }
            } else if selected.id == "copilot" || selected.id == "codex" {
              Button("Sign in to \(selected.displayName)...") {
                providerTerminalRequest = LocalProviderTerminalRequest(
                  kind: .login(provider: selected.id, flag: nil))
              }
              .buttonStyle(.borderedProminent)
            } else if selected.id == "local" {
              Button("Initialize Qwen 3.8 27B...") {
                providerTerminalRequest = LocalProviderTerminalRequest(kind: .localModelInit)
              }
              .buttonStyle(.borderedProminent)
            }
            Button("Manage providers...") {
              showingProviderBrowser = true
            }
            Button("Recheck") {
              Task { await model.refreshChatProviders() }
            }
          }
        }.padding(.horizontal, 24).padding(.top, 14)
      } else if let actor = model.actor, actor.mode != "manual" {
        HStack(spacing: 12) {
          Label(
            "AI mode is active: reads, UI navigation and read-only agent-cli commands work now. Pause to Manual mode before executing writes.",
            systemImage: "info.circle"
          )
          .font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button("Pause to Manual...") {
            model.editor = EditorRequest(
              .mode, target: actor.id, basis: actor.raw)
          }
          .controlSize(.small)
          .disabled(model.writing)
        }
        .padding(.horizontal, 24).padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
      }

      conversationTimeline
      if let pending = model.pendingChatConfirmation {
        Divider()
        confirmationBanner(pending)
      }
      composerBar
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func confirmationBanner(_ pending: ChatPendingConfirmation) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.shield.fill")
          .foregroundStyle(.orange)
        Text(pending.title)
          .font(.headline)
        Spacer()
      }
      Text(pending.reason)
        .font(.callout)
        .foregroundStyle(.secondary)
      Text(pending.commandPreview)
        .font(.callout.monospaced())
        .textSelection(.enabled)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          .background, in: RoundedRectangle(cornerRadius: 8))
      if let directory = pending.directory, !directory.isEmpty {
        Text(directory)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 12) {
        Spacer()
        Button("Deny", role: .cancel) {
          model.resolveChatConfirmation(approved: false)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("chat-confirm-deny")
        Button("Allow & Run") {
          model.resolveChatConfirmation(approved: true)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("chat-confirm-allow")
      }
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 14)
    .background(Color.orange.opacity(0.10))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("chat-confirmation-banner")
  }

  private var chatToolbar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 14) {
        Text(model.selectedChat?.title ?? "Direct AI chat")
          .font(.title3.weight(.semibold))
          .lineLimit(1)
        Spacer()
        providerControls
      }
      VStack(alignment: .leading, spacing: 10) {
        Text(model.selectedChat?.title ?? "Direct AI chat")
          .font(.title3.weight(.semibold))
          .lineLimit(1)
        HStack(spacing: 12) { providerControls }
      }
    }
    .padding(.horizontal, 24).padding(.vertical, 14)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("chat-toolbar")
  }

  @ViewBuilder private var providerControls: some View {
    let providers =
      model.chatProviders.isEmpty
      ? [
        ChatProviderOption(
          id: model.selectedChatProvider, authentication: "checking")
      ]
      : model.chatProviders

    Picker(
      "Provider",
      selection: Binding(
        get: { model.selectedChatProvider },
        set: { model.selectChatProvider($0) })
    ) {
      ForEach(providers) { option in
        Text(
          option.ready
            ? option.displayName
            : "\(option.displayName) (\(option.statusLabel))"
        )
        .tag(option.id)
      }
    }
    .frame(minWidth: 150, maxWidth: 250)
    .disabled(model.chatBusy)
    .accessibilityIdentifier("chat-provider-picker")

    let models = activeProvider?.models ?? []
    Picker(
      "Model",
      selection: Binding(
        get: {
          models.contains(model.selectedChatModel)
            ? model.selectedChatModel : ""
        },
        set: { model.selectChatModel($0) })
    ) {
      Text("Provider default").tag("")
      ForEach(models, id: \.self) { item in
        Text(item).tag(item)
      }
    }
    .frame(minWidth: 160, maxWidth: 260)
    .disabled(model.chatBusy || activeProvider?.ready != true)
    .accessibilityIdentifier("chat-model-picker")

    Button {
      showingProviderBrowser = true
    } label: {
      Label("Sign in / Manage providers", systemImage: "key").labelStyle(.iconOnly)
    }
    .disabled(model.chatBusy)
    .help("Install or sign in to Antigravity CLI, Copilot, Codex, or Local on this Mac")
    .accessibilityIdentifier("chat-manage-providers")

    Button {
      Task { await model.refreshChatProviders() }
    } label: {
      if model.chatLoadingProviders {
        ProgressView().controlSize(.small)
      } else {
        Label("Check providers", systemImage: "arrow.clockwise").labelStyle(
          .iconOnly)
      }
    }
    .disabled(model.chatLoadingProviders || model.chatBusy)
    .help("Check local provider readiness without inference")
    .accessibilityIdentifier("chat-refresh-providers")
  }

  private var conversationTimeline: some View {
    let turns = model.selectedChat?.turns ?? []
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          if turns.isEmpty {
            emptyConversationCard
          } else {
            ForEach(turns) { turn in
              ChatTurnView(model: model, turn: turn)
                .id(turn.id)
            }
          }
          Color.clear.frame(height: 1).id("chat-bottom")
        }
        .padding(28)
        .frame(maxWidth: 1100, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .onChange(of: turns.count) { _, _ in
        withAnimation(.easeOut(duration: 0.15)) {
          proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
      }
      .onChange(of: turns.last?.actions.count) { _, _ in
        proxy.scrollTo("chat-bottom", anchor: .bottom)
      }
      .onChange(of: turns.last?.state) { _, _ in
        proxy.scrollTo("chat-bottom", anchor: .bottom)
      }
    }
  }

  private var emptyConversationCard: some View {
    WorkspaceCard {
      Label(
        "Interact with Foundation through your AI model",
        systemImage: "sparkles"
      )
      .font(.headline)
      Text(
        "Ask questions, navigate screens, open editors, manage tasks/messages/notes, or run any agent-cli command directly."
      )
      .font(.callout).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Self.starterPrompts, id: \.self) { suggestion in
          Button {
            promptText = suggestion
            composerFocused = true
          } label: {
            HStack {
              Image(systemName: "arrow.turn.down.right")
                .font(.caption).foregroundStyle(
                  Color.foundationAccent)
              Text(suggestion).font(.callout)
                .multilineTextAlignment(.leading)
              Spacer()
            }
            .padding(.vertical, 8).padding(.horizontal, 12)
            .background(
              Color.foundationAccent.opacity(0.06),
              in: RoundedRectangle(cornerRadius: 8))
          }
          .buttonStyle(.plain)
        }
      }.padding(.top, 4)
    }
  }

  private var activeComposerHeight: CGFloat? {
    guard customComposerHeight > 0 else { return nil }
    return CGFloat(
      min(
        max(customComposerHeight, Self.minComposerHeight),
        Self.maxComposerHeight))
  }

  private var composerBar: some View {
    VStack(alignment: .leading, spacing: 0) {
      ComposerResizeSplitter(
        drawsDivider: true,
        showsGripPill: true,
        invertsDelta: false,
        currentHeight: {
          customComposerHeight > 0
            ? customComposerHeight
            : Double(currentRenderedComposerHeight)
        },
        onResize: { newHeight in
          customComposerHeight = min(
            max(newHeight, Self.minComposerHeight),
            Self.maxComposerHeight)
        },
        onReset: {
          customComposerHeight = 0
        }
      )
      .frame(maxWidth: .infinity)
      .frame(height: 14)

      VStack(alignment: .leading, spacing: 6) {
        ChatComposerInput(
          placeholder:
            "Ask the AI model to inspect records, control the UI, or run shell and agent-cli commands...",
          text: $promptText,
          isFocused: $composerFocused,
          fixedHeight: activeComposerHeight,
          onHeightChange: { height in
            if abs(currentRenderedComposerHeight - height) > 0.5 {
              currentRenderedComposerHeight = height
            }
          },
          onSubmit: submitPrompt
        )
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
          RoundedRectangle(cornerRadius: 9)
            .strokeBorder(
              composerFocused
                ? Color.foundationAccent.opacity(0.6)
                : Color.secondary.opacity(0.25),
              lineWidth: 1)
        )

        HStack(spacing: 12) {
          Button {
            showingSharedFilePicker = true
          } label: {
            Label("Reference file", systemImage: "folder.badge.person.crop")
          }
          .buttonStyle(.borderless)
          .font(.caption)
          .disabled(model.chatBusy)
          .help("Insert an @file reference from Shared Files")

          Text(
            "Enter to send · Shift+Enter for new line · Drag top divider up/down to resize"
          )
          .font(.caption).foregroundStyle(.secondary)
          if customComposerHeight > 0 {
            Button("Auto height") {
              customComposerHeight = 0
            }
            .buttonStyle(.link)
            .font(.caption)
            .accessibilityIdentifier("chat-composer-reset-height")
          }
          Spacer()
          if model.chatBusy {
            Button("Stop", role: .destructive) {
              model.stopChat()
            }
            .controlSize(.small)
            .accessibilityIdentifier("chat-stop")
          }
          Button {
            submitPrompt()
          } label: {
            Label("Send", systemImage: "arrow.up.circle.fill")
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .keyboardShortcut(.return, modifiers: [.command])
          .disabled(
            model.chatBusy
              || promptText.trimmingCharacters(
                in: .whitespacesAndNewlines
              ).isEmpty
              || !hasReadyProvider
          )
          .accessibilityIdentifier("chat-send")
        }
      }
      .padding(.horizontal, 20).padding(.top, 0).padding(.bottom, 10)
    }
    .background(.bar)
    .accessibilityElement(children: .contain)
  }

  private func consumePendingDraftInsertion() {
    guard let token = model.pendingChatDraftInsertion, !token.isEmpty else { return }
    model.pendingChatDraftInsertion = nil
    if promptText.isEmpty || promptText.hasSuffix(" ") || promptText.hasSuffix("\n") {
      promptText += token + " "
    } else {
      promptText += " " + token + " "
    }
    composerFocused = true
  }

  private func submitPrompt() {
    let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !model.chatBusy, hasReadyProvider,
      model.founderChatAvailable
    else { return }
    promptText = ""
    composerFocused = true
    Task { await model.sendChatPrompt(text) }
  }

  private func providerSummary(provider: String, model: String) -> String {
    let name =
      [
        "codex": "Codex", "copilot": "Copilot",
        "antigravity": "Antigravity CLI",
        "local": "Local",
      ][provider]
      ?? provider
    return model.isEmpty ? name : "\(name) · \(model)"
  }
}

private struct ChatTurnView: View {
  let model: AppModel
  let turn: ChatTurn

  private var providerLabel: String {
    let name =
      [
        "codex": "Codex", "copilot": "Copilot",
        "antigravity": "Antigravity CLI",
        "local": "Local",
      ][turn.provider]
      ?? turn.provider
    return turn.model.isEmpty ? name : "\(name) · \(turn.model)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text(model.actor?.name ?? "Founder").font(.headline)
          Spacer()
          EntityTimestamp(seconds: turn.createdAt, label: "Sent")
        }
        MarkdownContent(turn.userPrompt)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(16)
      .background(
        Color.foundationAccent.opacity(0.08),
        in: RoundedRectangle(cornerRadius: 12))

      if !turn.actions.isEmpty {
        WorkspaceCard {
          DisclosureGroup(
            "Executed actions (\(turn.actions.count))"
          ) {
            VStack(alignment: .leading, spacing: 10) {
              ForEach(turn.actions) { action in
                VStack(
                  alignment: .leading,
                  spacing: 6
                ) {
                  HStack(spacing: 8) {
                    StateBadge(
                      text:
                        badgeText(
                          for:
                            action
                            .state
                        ))
                    Text(action.summary)
                      .font(
                        .callout
                          .weight(
                            .medium
                          )
                      )
                      .textSelection(
                        .enabled
                      )
                    Spacer()
                    if let op = action
                      .operationID
                    {
                      Text(op)
                        .font(
                          .caption
                            .monospaced()
                        )
                        .foregroundStyle(
                          .secondary
                        )
                        .textSelection(
                          .enabled
                        )
                    }
                  }
                  if let detail = action
                    .detail
                  {
                    JSONInspector(
                      value:
                        detail,
                      title:
                        "Action details"
                    )
                  }
                }.padding(.vertical, 4)
              }
            }.padding(.top, 8)
          }
          .font(.callout.weight(.medium))
        }
      }

      WorkspaceCard {
        HStack {
          Label(providerLabel, systemImage: "sparkles").font(
            .headline)
          StateBadge(text: badgeText(for: turn.state.rawValue))
          Spacer()
          if let completedAt = turn.completedAt {
            EntityTimestamp(
              seconds: completedAt, label: "Replied")
          }
        }
        if !turn.assistantReply.trimmingCharacters(
          in: .whitespacesAndNewlines
        ).isEmpty {
          MarkdownContent(turn.assistantReply)
            .textSelection(.enabled)
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if turn.state == .running {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(
              turn.actions.last(where: {
                $0.state == "running"
              })?.summary ?? "Thinking..."
            )
            .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Stop") { model.stopChat() }
              .controlSize(.small)
          }
        }
        if let error = turn.error {
          ErrorNotice(message: error)
        }
        if turn.state == .cancelled && !model.chatBusy
          && model.founderChatAvailable
        {
          HStack {
            Spacer()
            Button {
              Task {
                await model.sendChatPrompt(
                  "Continue and complete the remaining steps of the previous request to the end."
                )
              }
            } label: {
              Label(
                "Continue task",
                systemImage: "play.fill")
            }
            .controlSize(.small)
            .accessibilityIdentifier("chat-continue-turn")
          }
        }
      }
    }
  }

  private func badgeText(for state: String) -> String {
    switch state {
    case "succeeded", "completed": "done"
    case "running": "in-progress"
    case "awaiting-confirmation": "confirm"
    case "cancelled", "declined": "paused"
    default: state
    }
  }
}

final class ChatComposerTextView: NSTextView {
  var placeholderString: String = "" {
    didSet {
      if oldValue != placeholderString { needsDisplay = true }
    }
  }
  var onSubmit: (() -> Void)?
  var onFocusChange: ((Bool) -> Void)?

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted {
      onFocusChange?(true)
    }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned {
      onFocusChange?(false)
    }
    return resigned
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }

  override func keyDown(with event: NSEvent) {
    if hasMarkedText() {
      super.keyDown(with: event)
      return
    }

    // Return (36) or Keypad Enter (76)
    if event.keyCode == 36 || event.keyCode == 76 {
      let modifiers = event.modifierFlags.intersection([
        .shift, .control, .option, .command,
      ])
      if modifiers == [.shift] || modifiers == [.option] {
        super.insertNewlineIgnoringFieldEditor(nil)
        return
      }
      if modifiers.isEmpty || modifiers == [.command] {
        onSubmit?()
        return
      }
    }

    // Tab (48) moves focus between controls unless Option+Tab is held
    if event.keyCode == 48 {
      let modifiers = event.modifierFlags.intersection([
        .shift, .control, .option, .command,
      ])
      if modifiers.isEmpty {
        window?.selectNextKeyView(self)
        return
      }
      if modifiers == [.shift] {
        window?.selectPreviousKeyView(self)
        return
      }
    }

    super.keyDown(with: event)
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText(), !placeholderString.isEmpty else { return }
    let inset = textContainerInset
    let padding = textContainer?.lineFragmentPadding ?? 0
    let x = inset.width + padding
    let y = inset.height
    let width = max(bounds.width - x * 2, 0)
    let height = max(bounds.height - y * 2, 0)
    guard width > 0, height > 0 else { return }
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.preferredFont(forTextStyle: .body),
      .foregroundColor: NSColor.placeholderTextColor,
    ]
    let rect = NSRect(x: x, y: y, width: width, height: height)
    (placeholderString as NSString).draw(
      with: rect,
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: attrs)
  }
}

final class ComposerResizeBarNSView: NSView {
  var drawsDivider = true
  var showsGripPill = true
  var drawsCornerGrip = false
  var invertsDelta = false
  var currentHeight: (() -> Double)?
  var onResize: ((Double) -> Void)?
  var onReset: (() -> Void)?

  private var isHovering = false
  private var isDragging = false
  private var dragStartScreenY: CGFloat = 0
  private var dragStartHeight: Double = 28
  private var trackingAreaRef: NSTrackingArea?

  override var mouseDownCanMoveWindow: Bool { false }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .resizeUpDown)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovering = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovering = false
    if !isDragging {
      needsDisplay = true
    }
  }

  private func screenY(for event: NSEvent) -> CGFloat {
    if let window = event.window ?? self.window {
      return window.convertPoint(toScreen: event.locationInWindow).y
    }
    return NSEvent.mouseLocation.y
  }

  private func applyScreenY(_ currentY: CGFloat) {
    let rawDelta = Double(currentY - dragStartScreenY)
    let signedDelta = invertsDelta ? -rawDelta : rawDelta
    onResize?(dragStartHeight + signedDelta)
  }

  override func mouseDown(with event: NSEvent) {
    if event.clickCount >= 2 {
      onReset?()
      return
    }
    isDragging = true
    dragStartScreenY = screenY(for: event)
    dragStartHeight = currentHeight?() ?? 28
    needsDisplay = true

    // For real hardware drags, track modal mouse events on the window (like NSSplitView)
    // so NSHostingView gesture recognizers or fast pointer motion never interrupt resizing.
    if let window = self.window, NSEvent.pressedMouseButtons & 1 != 0 {
      NSCursor.resizeUpDown.push()
      defer {
        NSCursor.pop()
        isDragging = false
        needsDisplay = true
      }
      window.trackEvents(
        matching: [.leftMouseDragged, .leftMouseUp],
        timeout: NSEvent.foreverDuration,
        mode: .eventTracking
      ) { trackedEvent, stop in
        guard let trackedEvent else { return }
        switch trackedEvent.type {
        case .leftMouseDragged:
          self.applyScreenY(NSEvent.mouseLocation.y)
        case .leftMouseUp:
          stop.pointee = true
        default:
          break
        }
      }
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard isDragging else { return }
    applyScreenY(screenY(for: event))
  }

  override func mouseUp(with event: NSEvent) {
    isDragging = false
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    let active = isHovering || isDragging
    let accent = NSColor(Color.foundationAccent)

    if drawsDivider {
      let lineColor =
        active
        ? accent.withAlphaComponent(0.65)
        : NSColor.separatorColor
      lineColor.setFill()
      let lineThickness: CGFloat = active ? 1.5 : 1.0
      NSRect(
        x: 0,
        y: bounds.maxY - lineThickness,
        width: bounds.width,
        height: lineThickness
      ).fill()
    }

    if showsGripPill {
      let pillWidth: CGFloat = 42
      let pillHeight: CGFloat = 4
      let pillRect = NSRect(
        x: (bounds.width - pillWidth) / 2,
        y: (bounds.height - pillHeight) / 2 - 1,
        width: pillWidth,
        height: pillHeight)
      let path = NSBezierPath(
        roundedRect: pillRect, xRadius: pillHeight / 2,
        yRadius: pillHeight / 2)
      (active
        ? accent.withAlphaComponent(0.85)
        : NSColor.secondaryLabelColor.withAlphaComponent(0.38))
        .setFill()
      path.fill()
    }

    if drawsCornerGrip {
      let strokeColor =
        active
        ? accent.withAlphaComponent(0.85)
        : NSColor.secondaryLabelColor.withAlphaComponent(0.45)
      strokeColor.setStroke()
      let path = NSBezierPath()
      path.lineWidth = 1.25
      path.lineCapStyle = .round
      for offset: CGFloat in [4, 8, 12] {
        path.move(to: NSPoint(x: bounds.maxX - offset, y: bounds.minY + 2))
        path.line(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + offset))
      }
      path.stroke()
    }
  }
}

private struct ComposerResizeSplitter: NSViewRepresentable {
  let drawsDivider: Bool
  let showsGripPill: Bool
  let invertsDelta: Bool
  let currentHeight: () -> Double
  let onResize: (Double) -> Void
  let onReset: () -> Void

  func makeNSView(context: Context) -> ComposerResizeBarNSView {
    let view = ComposerResizeBarNSView()
    view.drawsDivider = drawsDivider
    view.showsGripPill = showsGripPill
    view.invertsDelta = invertsDelta
    view.currentHeight = currentHeight
    view.onResize = onResize
    view.onReset = onReset
    view.toolTip =
      "Drag up or down to resize chat input box (double-click to reset to auto height)"
    if showsGripPill {
      view.setAccessibilityIdentifier("chat-composer-resize-handle")
      view.setAccessibilityLabel("Resize chat input height")
    }
    return view
  }

  func updateNSView(_ nsView: ComposerResizeBarNSView, context: Context) {
    nsView.drawsDivider = drawsDivider
    nsView.showsGripPill = showsGripPill
    nsView.invertsDelta = invertsDelta
    nsView.currentHeight = currentHeight
    nsView.onResize = onResize
    nsView.onReset = onReset
    nsView.window?.invalidateCursorRects(for: nsView)
  }
}

final class ChatComposerScrollView: NSScrollView {
  var preferredHeight: CGFloat = 24 {
    didSet {
      if abs(oldValue - preferredHeight) > 0.5 {
        invalidateIntrinsicContentSize()
      }
    }
  }

  override var mouseDownCanMoveWindow: Bool { false }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight)
  }
}

private struct ChatComposerInput: NSViewRepresentable {
  let placeholder: String
  @Binding var text: String
  @Binding var isFocused: Bool
  let fixedHeight: CGFloat?
  let onHeightChange: (CGFloat) -> Void
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> ChatComposerScrollView {
    let scrollView = ChatComposerScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = false
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true

    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    textStorage.addLayoutManager(layoutManager)
    let textContainer = NSTextContainer(
      containerSize: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
    textContainer.widthTracksTextView = true
    textContainer.lineFragmentPadding = 2
    layoutManager.addTextContainer(textContainer)

    let textView = ChatComposerTextView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 28),
      textContainer: textContainer)
    textView.delegate = context.coordinator
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.isEditable = true
    textView.isSelectable = true
    textView.drawsBackground = false
    textView.font = NSFont.preferredFont(forTextStyle: .body)
    textView.textColor = .labelColor
    textView.insertionPointColor = .labelColor
    textView.textContainerInset = NSSize(width: 2, height: 2)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    if #available(macOS 15.0, *) {
      textView.writingToolsBehavior = .none
    }
    textView.placeholderString = placeholder
    textView.string = text
    textView.setAccessibilityIdentifier("chat-composer")
    textView.setAccessibilityLabel("Chat prompt")

    let coordinator = context.coordinator
    textView.onSubmit = { [weak coordinator] in
      coordinator?.parent.onSubmit()
    }
    textView.onFocusChange = { [weak coordinator] focused in
      Task { @MainActor in
        guard let coordinator else { return }
        if coordinator.parent.isFocused != focused {
          coordinator.parent.isFocused = focused
        }
      }
    }

    scrollView.documentView = textView
    return scrollView
  }

  func updateNSView(_ nsView: ChatComposerScrollView, context: Context) {
    context.coordinator.parent = self
    guard let textView = nsView.documentView as? ChatComposerTextView else { return }
    textView.placeholderString = placeholder
    var shouldInvalidate = false
    if context.coordinator.lastFixedHeight != fixedHeight {
      context.coordinator.lastFixedHeight = fixedHeight
      shouldInvalidate = true
    }
    if textView.string != text {
      context.coordinator.isProgrammaticUpdate = true
      textView.string = text
      let end = (text as NSString).length
      textView.setSelectedRange(NSRange(location: end, length: 0))
      textView.needsDisplay = true
      context.coordinator.isProgrammaticUpdate = false
      shouldInvalidate = true
    }
    if shouldInvalidate {
      let updatedHeight = measureAndApplyHeight(
        nsView: nsView, proposedWidth: nsView.bounds.width)
      nsView.preferredHeight = updatedHeight
      nsView.invalidateIntrinsicContentSize()
      nsView.needsLayout = true
      Task { @MainActor in
        onHeightChange(updatedHeight)
      }
    }
    if isFocused, let window = nsView.window, window.firstResponder !== textView {
      Task { @MainActor in
        if context.coordinator.parent.isFocused,
          let win = textView.window,
          win.firstResponder !== textView
        {
          win.makeFirstResponder(textView)
        }
      }
    }
  }

  private func measureAndApplyHeight(
    nsView: ChatComposerScrollView, proposedWidth: CGFloat?
  ) -> CGFloat {
    guard let textView = nsView.documentView as? ChatComposerTextView,
      let layoutManager = textView.layoutManager,
      let textContainer = textView.textContainer
    else {
      return fixedHeight ?? 28
    }
    let font = textView.font ?? NSFont.preferredFont(forTextStyle: .body)
    let lineHeight = layoutManager.defaultLineHeight(for: font)
    let insetY = textView.textContainerInset.height * 2
    let singleLineHeight = max(ceil(lineHeight + insetY), 24)

    let rawWidth = proposedWidth ?? nsView.bounds.width
    let width = max(rawWidth > 1 ? rawWidth : 320, 120)
    let scrollerWidth =
      nsView.hasVerticalScroller ? nsView.verticalScroller?.frame.width ?? 0 : 0
    let contentWidth = max(width - scrollerWidth, 80)
    if abs(textView.frame.width - contentWidth) > 0.5 {
      textView.frame.size.width = contentWidth
    }
    textContainer.containerSize = NSSize(
      width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
    layoutManager.ensureLayout(for: textContainer)

    let usedRect = layoutManager.usedRect(for: textContainer)
    let extraRect =
      layoutManager.extraLineFragmentTextContainer != nil
      ? layoutManager.extraLineFragmentRect : .zero
    let rawContentHeight = max(usedRect.maxY, extraRect.maxY) + insetY

    let resolvedHeight: CGFloat
    if let fixedHeight {
      resolvedHeight = max(ceil(fixedHeight), singleLineHeight)
    } else {
      let autoMax = ceil(lineHeight * 5 + insetY)
      resolvedHeight = min(max(ceil(rawContentHeight), singleLineHeight), autoMax)
    }

    let needsScroll = rawContentHeight > resolvedHeight + 1
    if nsView.hasVerticalScroller != needsScroll {
      nsView.hasVerticalScroller = needsScroll
    }
    return resolvedHeight
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: ChatComposerScrollView, context: Context
  ) -> CGSize {
    let resolvedHeight = measureAndApplyHeight(
      nsView: nsView, proposedWidth: proposal.width)
    nsView.preferredHeight = resolvedHeight
    Task { @MainActor in
      onHeightChange(resolvedHeight)
    }
    let width = max(proposal.width ?? nsView.bounds.width, 120)
    return CGSize(width: width, height: resolvedHeight)
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ChatComposerInput
    var isProgrammaticUpdate = false
    var lastFixedHeight: CGFloat?

    init(parent: ChatComposerInput) {
      self.parent = parent
    }

    func textDidChange(_ notification: Notification) {
      guard !isProgrammaticUpdate,
        let textView = notification.object as? NSTextView
      else { return }
      if parent.text != textView.string {
        parent.text = textView.string
      }
      if let scrollView = textView.enclosingScrollView as? ChatComposerScrollView {
        let updatedHeight = parent.measureAndApplyHeight(
          nsView: scrollView, proposedWidth: scrollView.bounds.width)
        scrollView.preferredHeight = updatedHeight
        scrollView.invalidateIntrinsicContentSize()
      }
    }
  }
}
