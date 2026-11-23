import FoundationCore
import FoundationMedia
import SwiftUI

struct ChatWorkspace: View {
	@Bindable var model: AppModel
	@State private var search = ""
	@State private var promptText = ""
	@State private var pendingDeleteID: String?
	@FocusState private var composerFocused: Bool

	private static let starterPrompts = [
		"Summarize pending inbox messages and tasks awaiting verification.",
		"Inspect all agents and highlight any stale or offline diagnostics.",
		"List projects, delegates, and my assigned tasks.",
		"Check the Foundation improvement policy and repositories with agent-cli.",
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
					if model.chatProviders.contains(where: {
						$0.id == chat.provider && $0.ready
					}) {
						model.selectedChatProvider = chat.provider
						model.selectedChatModel = chat.model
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
							Button("Delete chat...", role: .destructive)
							{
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
							"No authenticated AI provider is ready on this Mac. Install or sign in to Copilot, Codex, or Antigravity CLI to start chatting."
					)
					HStack(spacing: 12) {
						Button("Providers & preferences") {
							model.section = .providers
						}
						Button("Sessions & assistance") {
							model.section = .sessions
						}
						Button("Recheck providers") {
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
			Divider()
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
				VStack(alignment: .leading, spacing: 20) {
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

	private var composerBar: some View {
		VStack(alignment: .leading, spacing: 10) {
			TextField(
				"Ask the AI model to inspect records, control the UI, or run shell and agent-cli commands...",
				text: $promptText, axis: .vertical
			)
			.lineLimit(2...8)
			.textFieldStyle(.plain)
			.padding(12)
			.background(.background, in: RoundedRectangle(cornerRadius: 10))
			.overlay(
				RoundedRectangle(cornerRadius: 10)
					.strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
			)
			.focused($composerFocused)
			.accessibilityIdentifier("chat-composer")

			HStack(spacing: 12) {
				Text(
					"Non-destructive commands run automatically; destructive commands ask for confirmation."
				)
				.font(.caption).foregroundStyle(.secondary)
				Spacer()
				if model.chatBusy {
					Button("Stop", role: .destructive) {
						model.stopChat()
					}
					.accessibilityIdentifier("chat-stop")
				}
				Button {
					submitPrompt()
				} label: {
					Label("Send", systemImage: "arrow.up.circle.fill")
				}
				.buttonStyle(.borderedProminent)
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
		.padding(.horizontal, 24).padding(.vertical, 16)
		.background(.bar)
		.accessibilityElement(children: .contain)
	}

	private func submitPrompt() {
		let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty, !model.chatBusy else { return }
		promptText = ""
		composerFocused = true
		Task { await model.sendChatPrompt(text) }
	}

	private func providerSummary(provider: String, model: String) -> String {
		let name =
			[
				"codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity CLI",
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
				"codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity CLI",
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
