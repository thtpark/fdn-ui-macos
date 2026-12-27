import AppKit
import Foundation
import FoundationCore
import SwiftUI
import Vision
import XCTest

@testable import FoundationUI

private actor ScriptedChatModelClient: ChatModelClient {
  private var outputs: [String]
  private(set) var prompts: [String] = []
  private let providers: [ChatProviderOption]

  init(
    outputs: [String],
    providers: [ChatProviderOption] = [
      ChatProviderOption(
        id: "copilot", version: "1.2.0", path: "/fixture/copilot",
        authentication: "authenticated", models: ["claude-fixture", "gpt-fixture"]),
      ChatProviderOption(
        id: "codex", version: "1.0.0", path: "", authentication: "login-required", models: []),
    ]
  ) {
    self.outputs = outputs
    self.providers = providers
  }

  func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
    -> [ChatProviderOption]
  {
    providers
  }

  func complete(
    prompt: String, provider: ChatProviderOption, model: String, timeout: Int
  ) async throws -> String {
    prompts.append(prompt)
    guard !outputs.isEmpty else {
      return #"{"reply":"Fallback completion","actions":[]}"#
    }
    return outputs.removeFirst()
  }
}

@MainActor
final class FounderChatViewTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    _ = NSApplication.shared
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FounderChatViewTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  override func tearDown() async throws {
    UserDefaults(suiteName: "FoundationTaskPreview")?.removeObject(
      forKey: "foundation.tasks.filters.\(PreviewIDs.mira)")
    if let directory, FileManager.default.fileExists(atPath: directory.path) {
      try FileManager.default.removeItem(at: directory)
    }
  }

  func testMultiStepChatExecutesUIControlsTypedMutationsAndDirectAgentCLIInManualMode()
    async throws
  {
    let step1 = """
      {
        "reply": "Checking tasks, creating the requested task, and checking repositories via agent-cli...",
        "actions": [
          {"type": "read", "query_kind": "tasks", "project": "\(PreviewIDs.project)"},
          {"type": "ui_task_filters", "project": "\(PreviewIDs.project)", "mine": false, "status": "completed", "save_filter_as": "Ready to verify"},
          {"type": "mutate", "mutation_kind": "taskCreate", "body": {"project_id": "\(PreviewIDs.project)", "title": "Chat-created onboarding audit", "description": "Created from Founder Chat.", "acceptance_criteria": "Independent review.", "priority": 1, "importance": 2, "attachment_ids": []}},
          {"type": "cli", "arguments": ["repository", "list", "--project", "project_foundation"]},
          {"type": "cli", "arguments": ["task", "create"], "input": {"project_id": "project_foundation", "title": "Add export shortcut", "description": "Implement keyboard shortcut for export so reviews run faster.", "acceptance_criteria": "Shortcut works."}},
          {"type": "ui_open_sheet", "sheet": "add_agent", "name": "WorkerTwo", "host": "192.0.2.55", "user": "worker", "via_foundation": true}
        ]
      }
      """
    let step2 = """
      {
        "reply": "Created the new tasks, saved the filter, checked repositories, and opened the Add agent form for review. Also see @\(PreviewIDs.task).",
        "actions": [
          {"type": "ui_navigate", "section": "tasks", "task_id": "\(PreviewIDs.task)", "task_tab": "Comments"}
        ]
      }
      """
    let step3 = """
      {
        "reply": "All requested UI and `agent-cli` actions succeeded. Open @\(PreviewIDs.task) for context.",
        "actions": []
      }
      """

    let scripted = ScriptedChatModelClient(outputs: [step1, step2, step3])
    let store = PrivateStore(root: directory.appendingPathComponent("state"))
    let preview = PreviewCLI(founder: true)
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-cli"),
      privateStore: store, client: preview, chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    await app.refreshChatProviders()

    XCTAssertTrue(app.founderChatAvailable)
    XCTAssertEqual(app.chatProviders.first?.id, "copilot")
    app.selectChatModel("claude-fixture")

    await app.sendChatPrompt(
      "Create an onboarding audit task, create a Foundation task via agent-cli, prepare WorkerTwo SSH onboarding, and open tasks."
    )

    XCTAssertFalse(app.chatBusy)
    XCTAssertNil(app.chatError)
    XCTAssertEqual(app.section, .tasks)
    XCTAssertEqual(app.selectedTaskID, PreviewIDs.task)
    XCTAssertEqual(app.taskTab, "Comments")
    XCTAssertEqual(app.taskFilters.project, PreviewIDs.project)
    XCTAssertFalse(app.taskFilters.mine)
    XCTAssertEqual(app.taskFilters.status, "completed")
    XCTAssertEqual(app.agentAddition?.draft.name, "WorkerTwo")
    XCTAssertEqual(app.agentAddition?.draft.host, "192.0.2.55")
    XCTAssertEqual(app.agentAddition?.draft.viaFoundation, true)

    let chat = try XCTUnwrap(app.selectedChat)
    let turn = try XCTUnwrap(chat.turns.first)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertEqual(turn.model, "claude-fixture")
    XCTAssertEqual(turn.actions.count, 7)
    XCTAssertTrue(
      turn.actions.allSatisfy { $0.state == "succeeded" },
      "Actions: \(turn.actions.map { "\($0.summary)=\($0.state)" })")

    XCTAssertEqual(app.proposals.count, 2)
    XCTAssertTrue(
      app.proposals.contains { $0.mutation.kind == .taskCreate && $0.state == .accepted })
    XCTAssertTrue(
      app.proposals.contains { $0.mutation.kind == .cliCommand && $0.state == .accepted })

    let chatID = chat.id
    app.disconnect()
    XCTAssertTrue(app.chats.isEmpty)
    await app.connect()
    XCTAssertEqual(app.chats.map(\.id), [chatID])
    XCTAssertEqual(app.chats.first?.turns.first?.assistantReply, turn.assistantReply)
    await app.shutdown()
  }

  func testAIModeAllowsReadsAndUINavigationButBlocksAllChatWrites() async throws {
    let step1 = """
      {
        "reply": "Testing reads, navigation, and write gates while in AI mode...",
        "actions": [
          {"type": "read", "query_kind": "projects"},
          {"type": "cli", "arguments": ["repository", "list"]},
          {"type": "ui_navigate", "section": "projects", "project_id": "\(PreviewIDs.project)"},
          {"type": "mutate", "mutation_kind": "taskCreate", "body": {"project_id": "\(PreviewIDs.project)", "title": "Should be blocked in AI mode"}},
          {"type": "cli", "arguments": ["task", "create"], "input": {"project_id": "project_foundation", "title": "Blocked CLI write", "description": "Why and what", "acceptance_criteria": "Checks"}}
        ]
      }
      """
    let step2 = """
      {
        "reply": "Read projects and navigated to @\(PreviewIDs.project), while both writes were blocked because Manual mode is required.",
        "actions": []
      }
      """

    let preview = PreviewCLI(founder: true)
    _ = try await preview.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Switch Founder to AI mode")]),
        revision: 1),
      operationID: "set_ai_mode")

    let scripted = ScriptedChatModelClient(outputs: [step1, step2])
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-cli"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("ai-mode-state")),
      client: preview, chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    XCTAssertEqual(app.actor?.mode, "ai")
    XCTAssertFalse(app.manualAvailable)

    await app.sendChatPrompt("Check projects, open Fieldwork, and try creating a task.")

    XCTAssertEqual(app.section, .projects)
    XCTAssertEqual(app.selectedProjectID, PreviewIDs.project)
    XCTAssertTrue(app.proposals.isEmpty, "No proposals may be created in AI mode.")

    let turn = try XCTUnwrap(app.selectedChat?.turns.first)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertEqual(
      turn.actions.map(\.state), ["succeeded", "succeeded", "succeeded", "blocked", "blocked"])
    await app.shutdown()
  }

  func testSidebarChatVisibilityAndFounderOnlyEnforcement() async throws {
    for founder in [true, false] {
      let app = AppModel(
        preview: true, settings: .init(executable: "/preview"),
        privateStore: PrivateStore(
          root: directory.appendingPathComponent(founder ? "founder-ui" : "worker-ui")),
        client: PreviewCLI(founder: founder))
      app.setVisible(true)
      await app.connect()
      app.section = .messages
      let text = try await renderView(WorkspaceView(model: app), width: 1280, height: 820)
      for primary in ["Tasks", "Messages", "Agents", "Library"] {
        XCTAssertTrue(text.localizedCaseInsensitiveContains(primary), text)
      }
      XCTAssertEqual(
        text.localizedCaseInsensitiveContains("History on this Mac")
          || text.localizedCaseInsensitiveContains("assistant"), founder,
        "Messages AI assistant visibility for founder=\(founder): \(text)")
      if !founder {
        XCTAssertFalse(app.founderChatAvailable)
        await app.sendChatPrompt("Attempt non-Founder chat")
        XCTAssertTrue(app.chats.isEmpty)
        XCTAssertNotNil(app.chatError)
        app.section = .chat
        let denied = try await renderView(ChatWorkspace(model: app), width: 900, height: 500)
        XCTAssertTrue(denied.localizedCaseInsensitiveContains("Founder-only"), denied)
      }
      await app.shutdown()
    }
  }

  func testChatWorkspaceRendersConversationEntityLinksAndModeNotice() async throws {
    let scripted = ScriptedChatModelClient(outputs: [
      #"{"reply":"Reviewed @\#(PreviewIDs.task) in @\#(PreviewIDs.project).","actions":[{"type":"read","query_kind":"tasks"}]}"#,
      #"{"reply":"Reviewed @\#(PreviewIDs.task) in @\#(PreviewIDs.project).","actions":[]}"#,
    ])
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("render-chat")),
      client: PreviewCLI(founder: true), chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    app.section = .chat
    await app.refreshChatProviders()
    await app.sendChatPrompt("Review onboarding tasks")

    let rendered = try await renderView(
      ChatWorkspace(model: app).entityLinks(model: app) { app.openReference($0) },
      width: 1250, height: 820)
    for expected in [
      "Chat", "Copilot", "Review onboarding tasks", "Executed actions",
      "Polish the onboarding flow", "Fieldwork",
    ] {
      XCTAssertTrue(rendered.localizedCaseInsensitiveContains(expected), rendered)
    }
    XCTAssertFalse(rendered.contains(PreviewIDs.task), rendered)
    await app.shutdown()
  }

  func testFormatRepairRetryAndCancellationRemainClean() async throws {
    let scripted = ScriptedChatModelClient(outputs: [
      "{broken-json",
      #"{"reply":"Recovered after format correction.","actions":[]}"#,
    ])
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("repair-chat")),
      client: PreviewCLI(founder: true), chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    await app.sendChatPrompt("Test JSON repair")
    let turn = try XCTUnwrap(app.selectedChat?.turns.first)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertEqual(turn.assistantReply, "Recovered after format correction.")
    let prompts = await scripted.prompts
    XCTAssertEqual(prompts.count, 2)
    XCTAssertTrue(prompts[1].contains("FORMAT_CORRECTION_REQUIRED"))
    await app.shutdown()
  }

  func testStopChatCancelsInFlightTurnAndBackNavigationRestoresSelectedChat() async throws {
    actor SlowChatModelClient: ChatModelClient {
      func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
        -> [ChatProviderOption]
      {
        [
          ChatProviderOption(
            id: "copilot", version: "1.0.0", path: "/fixture/copilot",
            authentication: "authenticated", models: ["slow-model"])
        ]
      }
      func complete(
        prompt: String, provider: ChatProviderOption, model: String, timeout: Int
      ) async throws -> String {
        try await Task.sleep(for: .seconds(10))
        return #"{"reply":"Should not finish","actions":[]}"#
      }
    }

    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("cancel-chat")),
      client: PreviewCLI(founder: true), chatModelClient: SlowChatModelClient())
    app.setVisible(true)
    await app.connect()
    app.section = .chat
    let createdFirst = await app.createChat()
    let createdSecond = await app.createChat()
    let firstChat = try XCTUnwrap(createdFirst)
    let secondChat = try XCTUnwrap(createdSecond)
    XCTAssertEqual(app.selectedChatID, secondChat.id)
    try await Task.sleep(for: .milliseconds(30))
    app.selectedChatID = firstChat.id
    try await Task.sleep(for: .milliseconds(30))
    app.goBack()
    XCTAssertEqual(app.selectedChatID, secondChat.id)

    let sendTask = Task { await app.sendChatPrompt("Long running prompt") }
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertTrue(app.chatBusy)
    app.stopChat()
    await sendTask.value
    XCTAssertFalse(app.chatBusy)
    XCTAssertEqual(app.selectedChat?.turns.last?.state, .cancelled)
    await app.shutdown()
  }

  func testNonDestructiveShellRunsAutomaticallyAndDestructiveCommandsRequireConfirmation()
    async throws
  {
    actor RecordingShellExecutor: ChatShellExecuting {
      nonisolated let isSupported = true
      private(set) var executed: [String] = []

      func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue {
        executed.append(command)
        return .object([
          "command": .string(command),
          "directory": .string(directory ?? "/fixture"),
          "exit_status": .integer(0),
          "stdout": .string("16ec1a1b\trefs/heads/main\n"),
          "stderr": .string(""),
        ])
      }
    }

    let shell = RecordingShellExecutor()
    let scripted = ScriptedChatModelClient(outputs: [
      #"{"reply":"Checking live GitHub main branch tip and staging reversible work...","actions":[{"type":"shell","command":"git ls-remote https://github.com/thtpark/fdn.git refs/heads/main"},{"type":"shell","command":"mkdir -p scratch && git commit -m 'reversible'","directory":"\#(directory.path)"},{"type":"mutate","mutation_kind":"workspaceDisable","target":"workspace_preview"}]}"#,
      #"{"reply":"GitHub main is at 16ec1a1b and reversible commands completed automatically.","actions":[]}"#,
      #"{"reply":"Removing scratch directory...","actions":[{"type":"shell","command":"rm -rf /tmp/scratch-a"}]}"#,
      #"{"reply":"Scratch directory was not removed because confirmation was declined.","actions":[]}"#,
      #"{"reply":"Removing scratch directory after confirmation...","actions":[{"type":"shell","command":"rm -rf /tmp/scratch-b"}]}"#,
      #"{"reply":"Scratch directory removed.","actions":[]}"#,
    ])

    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("confirm-chat")),
      client: PreviewCLI(founder: true), chatModelClient: scripted, shellExecutor: shell)
    app.setVisible(true)
    await app.connect()

    // 1. Non-destructive and reversible commands run automatically with zero confirmation prompt.
    await app.sendChatPrompt("Check live GitHub branch tip and run reversible actions")
    XCTAssertNil(app.pendingChatConfirmation)
    let executedAfterRead = await shell.executed
    XCTAssertEqual(
      executedAfterRead,
      [
        "git ls-remote https://github.com/thtpark/fdn.git refs/heads/main",
        "mkdir -p scratch && git commit -m 'reversible'",
      ])
    XCTAssertEqual(
      app.selectedChat?.turns.last?.actions.map(\.state),
      ["succeeded", "succeeded", "succeeded"])

    // 2. Destructive command pauses for confirmation; denying skips execution.
    let denyTask = Task { await app.sendChatPrompt("Delete scratch-a") }
    for _ in 0..<50 where app.pendingChatConfirmation == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    let pendingDeny = try XCTUnwrap(app.pendingChatConfirmation)
    XCTAssertTrue(pendingDeny.commandPreview.contains("rm -rf /tmp/scratch-a"))
    app.resolveChatConfirmation(approved: false)
    await denyTask.value
    let executedAfterDeny = await shell.executed
    XCTAssertEqual(executedAfterDeny.count, 2, "Declined command must not execute.")
    XCTAssertEqual(app.selectedChat?.turns.last?.actions.first?.state, "declined")

    // 3. Destructive command executes once Founder approves confirmation.
    let allowTask = Task { await app.sendChatPrompt("Delete scratch-b") }
    for _ in 0..<50 where app.pendingChatConfirmation == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    let pendingAllow = try XCTUnwrap(app.pendingChatConfirmation)
    XCTAssertTrue(pendingAllow.commandPreview.contains("rm -rf /tmp/scratch-b"))
    app.resolveChatConfirmation(approved: true)
    await allowTask.value
    let executedAfterAllow = await shell.executed
    XCTAssertEqual(executedAfterAllow.last, "rm -rf /tmp/scratch-b")
    XCTAssertEqual(app.selectedChat?.turns.last?.actions.first?.state, "succeeded")

    await app.shutdown()
  }

  func testChatComposerSupportsEnterToSendShiftEnterNewlineAndProtectsIMEMarkedText() async throws {
    let scripted = ScriptedChatModelClient(outputs: [
      #"{"reply":"Received multiline prompt.","actions":[]}"#,
      #"{"reply":"Received keypad enter prompt.","actions":[]}"#,
    ])
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("composer-shortcuts")),
      client: PreviewCLI(founder: true), chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    app.section = .chat
    await app.refreshChatProviders()

    let hostingView = NSHostingView(rootView: ChatWorkspace(model: app))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
      styleMask: [.titled], backing: .buffered, defer: false)
    defer { window.contentView = nil }
    window.contentView = hostingView
    hostingView.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
    hostingView.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    hostingView.layoutSubtreeIfNeeded()

    let composer = try XCTUnwrap(findComposerTextView(in: hostingView))
    XCTAssertTrue(window.makeFirstResponder(composer))

    // Type first line
    composer.insertText("Inspect tasks", replacementRange: composer.selectedRange())
    XCTAssertEqual(composer.string, "Inspect tasks")

    // Shift + Enter inserts a newline without sending
    let shiftReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    composer.keyDown(with: shiftReturn)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(composer.string, "Inspect tasks\n")
    XCTAssertTrue(app.chats.isEmpty, "Shift+Enter must insert a newline, not submit.")

    // Type second line
    composer.insertText("and summarize blockers", replacementRange: composer.selectedRange())
    XCTAssertEqual(composer.string, "Inspect tasks\nand summarize blockers")

    // Active IME composition (hasMarkedText) must NOT submit when Enter is pressed
    composer.setMarkedText(
      "한", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: composer.selectedRange())
    XCTAssertTrue(composer.hasMarkedText())
    let imeReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    composer.keyDown(with: imeReturn)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertTrue(app.chats.isEmpty, "Enter during active IME composition must not submit.")
    composer.unmarkText()
    // Reset clean multiline prompt before plain Enter submission
    composer.selectAll(nil)
    composer.insertText(
      "Inspect tasks\nand summarize blockers", replacementRange: composer.selectedRange())
    try await Task.sleep(for: .milliseconds(30))

    // Plain Enter submits the multiline prompt and clears the composer
    let plainReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    composer.keyDown(with: plainReturn)

    for _ in 0..<50 where app.selectedChat?.turns.first?.state != .completed {
      try await Task.sleep(for: .milliseconds(20))
    }
    hostingView.layoutSubtreeIfNeeded()
    XCTAssertEqual(
      app.selectedChat?.turns.first?.userPrompt, "Inspect tasks\nand summarize blockers")
    XCTAssertEqual(composer.string, "")

    // Keypad Enter (keyCode 76) also submits
    composer.insertText("Quick status check", replacementRange: composer.selectedRange())
    try await Task.sleep(for: .milliseconds(20))
    let keypadEnter = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.numericPad], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{03}",
        charactersIgnoringModifiers: "\u{03}", isARepeat: false, keyCode: 76))
    composer.keyDown(with: keypadEnter)
    for _ in 0..<50
    where app.selectedChat?.turns.count != 2
      || app.selectedChat?.turns.last?.state != .completed
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(app.selectedChat?.turns.last?.userPrompt, "Quick status check")

    await app.shutdown()
  }

  func testLongMultiStepTurnAndPrematureEmptyActionsContinueUntilFullCompletion() async throws {
    var scriptedOutputs: [String] = []
    for step in 1...12 {
      scriptedOutputs.append(
        #"Checking step \#(step): {"reply":"Step \#(step) progress...","actions":[{"type":"read","query_kind":"projects"}],"done":false}"#
      )
    }
    // Emit a premature actions=[] with done=false — engine must nudge continuation instead of stopping as done!
    scriptedOutputs.append(
      #"{"reply":"Next, I'll check the agents registry...","actions":[],"done":false}"#
    )
    scriptedOutputs.append(
      #"{"reply":"Inspecting agents...","actions":[{"type":"read","query_kind":"agents"}],"done":false}"#
    )
    scriptedOutputs.append(
      #"{"reply":"Completed all 13 action steps and verified project and agent state.","actions":[],"done":true}"#
    )

    let scripted = ScriptedChatModelClient(outputs: scriptedOutputs)
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("long-turn-chat")),
      client: PreviewCLI(founder: true), chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    await app.sendChatPrompt("Run a 13-step full audit without stopping early")

    let turn = try XCTUnwrap(app.selectedChat?.turns.first)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertEqual(turn.actions.count, 13)
    XCTAssertTrue(
      turn.assistantReply.contains("Completed all 13 action steps"), turn.assistantReply)
    let prompts = await scripted.prompts
    XCTAssertEqual(prompts.count, 15)
    XCTAssertTrue(prompts[13].contains("CONTINUATION_REQUIRED"))
    await app.shutdown()
  }

  func testComposerResizeHandleHitTestsAndResizesInputBoxInRealWindow() async throws {
    UserDefaults.standard.removeObject(forKey: "foundation.chat.composerHeight")
    defer { UserDefaults.standard.removeObject(forKey: "foundation.chat.composerHeight") }

    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("resize-composer-chat")),
      client: PreviewCLI(founder: true), chatModelClient: ScriptedChatModelClient(outputs: []))
    app.setVisible(true)
    await app.connect()
    app.section = .chat
    await app.refreshChatProviders()

    let hostingView = NSHostingView(
      rootView: ChatWorkspace(model: app).frame(width: 1100, height: 760))
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 1100, height: 760),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    defer { window.contentView = nil }
    window.contentView = hostingView
    hostingView.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
    hostingView.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    hostingView.layoutSubtreeIfNeeded()

    let splitter = try XCTUnwrap(findResizeBar(in: hostingView))
    let scrollView = try XCTUnwrap(findComposerScrollView(in: hostingView))
    XCTAssertFalse(splitter.mouseDownCanMoveWindow)

    let initialHeight = scrollView.frame.height
    XCTAssertLessThanOrEqual(initialHeight, 32, "Default single-line composer should start compact")

    // Verify AppKit hit-testing reaches the resize bar directly (not blocked by any overlay or bar view)
    let centerInWindow = splitter.convert(
      NSPoint(x: splitter.bounds.midX, y: splitter.bounds.midY), to: nil)
    let hitView = try XCTUnwrap(window.contentView?.hitTest(centerInWindow))
    XCTAssertTrue(
      hitView === splitter || hitView.isDescendant(of: splitter),
      "Expected resize bar to win hitTest, got \(type(of: hitView))")

    // Drag upward by +130pt -> composer height must grow by ~130pt
    let downEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: centerInWindow, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    splitter.mouseDown(with: downEvent)

    let dragUpLocation = NSPoint(x: centerInWindow.x, y: centerInWindow.y + 130)
    let dragUpEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDragged, location: dragUpLocation, modifierFlags: [], timestamp: 0.02,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    splitter.mouseDragged(with: dragUpEvent)

    let upEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: dragUpLocation, modifierFlags: [], timestamp: 0.04,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
    )
    splitter.mouseUp(with: upEvent)

    try await Task.sleep(for: .milliseconds(50))
    hostingView.layoutSubtreeIfNeeded()
    let expandedHeight = scrollView.frame.height
    XCTAssertGreaterThan(
      expandedHeight, initialHeight + 115,
      "Expected composer scroll view to expand from \(initialHeight) to ~\(initialHeight + 130), got \(expandedHeight)"
    )

    // Drag downward by -90pt -> composer height must shrink accordingly
    let secondCenter = splitter.convert(
      NSPoint(x: splitter.bounds.midX, y: splitter.bounds.midY), to: nil)
    let downEvent2 = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: secondCenter, modifierFlags: [], timestamp: 0.1,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)
    )
    splitter.mouseDown(with: downEvent2)
    let dragDownLocation = NSPoint(x: secondCenter.x, y: secondCenter.y - 90)
    let dragDownEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDragged, location: dragDownLocation, modifierFlags: [], timestamp: 0.12,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)
    )
    splitter.mouseDragged(with: dragDownEvent)
    let upEvent2 = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: dragDownLocation, modifierFlags: [], timestamp: 0.14,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)
    )
    splitter.mouseUp(with: upEvent2)

    try await Task.sleep(for: .milliseconds(50))
    hostingView.layoutSubtreeIfNeeded()
    let shrunkHeight = scrollView.frame.height
    XCTAssertLessThan(
      shrunkHeight, expandedHeight - 75,
      "Expected composer scroll view to shrink from \(expandedHeight), got \(shrunkHeight)")

    // Double-click resets back to compact auto single-line height
    let resetCenter = splitter.convert(
      NSPoint(x: splitter.bounds.midX, y: splitter.bounds.midY), to: nil)
    let doubleClick = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: resetCenter, modifierFlags: [], timestamp: 0.2,
        windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 2, pressure: 1)
    )
    splitter.mouseDown(with: doubleClick)
    try await Task.sleep(for: .milliseconds(50))
    hostingView.layoutSubtreeIfNeeded()
    XCTAssertEqual(scrollView.frame.height, initialHeight, accuracy: 2)

    await app.shutdown()
  }

  func testCodexKeyLoginUsesOnlyAProtectedPromptAndKeepsAccountSignIn() {
    let login = LocalProviderTerminalRequest(kind: .login(provider: "codex", flag: nil))
    let key = LocalProviderTerminalRequest(
      kind: .login(provider: "codex", flag: "--openai-api-key"))
    XCTAssertEqual(login.command, ["provider", "login", "--provider", "codex"])
    XCTAssertEqual(key.command, login.command + ["--openai-api-key"])
    XCTAssertTrue(login.instructions.contains("ChatGPT"))
    XCTAssertTrue(login.instructions.contains("press Return for ChatGPT"))
    XCTAssertTrue(login.instructions.contains("press 2 then Return"))
    XCTAssertTrue(login.instructions.contains("number is hidden"))
    XCTAssertTrue(key.instructions.contains("hidden prompt"))
    XCTAssertTrue(key.instructions.contains("bills API usage separately"))
    XCTAssertTrue(ProtectedTerminalSession.isAllowedLocalProviderCommand(login.command))
    XCTAssertTrue(ProtectedTerminalSession.isAllowedLocalProviderCommand(key.command))
    for command in [
      key.command + ["fixture-value"], login.command + ["--openai-api-key=fixture-value"],
      login.command + ["--with-api-key"], login.command + ["--gemini-api-key"],
      ["provider", "login", "--provider", "copilot", "--openai-api-key"],
      ["provider", "update", "--provider", "codex", "--openai-api-key"],
    ] {
      XCTAssertFalse(ProtectedTerminalSession.isAllowedLocalProviderCommand(command))
    }
    let env = ProtectedTerminalSession.sanitizedEnvironment(from: [
      "CODEX_HOME": "/fixture/profile", "OPENAI_API_KEY": "fixture-value",
      "CODEX_API_KEY": "fixture-value",
    ])
    XCTAssertTrue(env.contains("CODEX_HOME=/fixture/profile"))
    XCTAssertFalse(env.contains { $0.contains("fixture-value") })
  }

  func testCodexKeyLoginAndExistingCommandsLaunchOnHumanPTY() async throws {
    let executable = directory.appendingPathComponent("fixture-cli")
    let script = """
      #!/bin/sh
      test -t 0 && test -t 1 && test -t 2 || exit 11
      test -z "${OPENAI_API_KEY+x}${CODEX_API_KEY+x}" || exit 12
      case "$*" in
        "provider login --provider codex --openai-api-key") ;;
        "provider login --provider codex") ;;
        "provider update --provider codex") ;;
        *) exit 13 ;;
      esac
      """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let requests: [LocalProviderTerminalRequest.Kind] = [
      .login(provider: "codex", flag: "--openai-api-key"),
      .login(provider: "codex", flag: nil),
      .installOrUpdate(provider: "codex"),
    ]
    for kind in requests {
      let terminal = ProtectedTerminalSession()
      let status = try await terminal.runLocalProviderCommand(
        settings: .init(executable: executable.path),
        command: LocalProviderTerminalRequest(kind: kind).command)
      XCTAssertEqual(status, 0)
      XCTAssertNil(terminal.operationID)
      XCTAssertFalse(terminal.running)
      terminal.erase()
    }
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: directory.path), ["fixture-cli"])
  }

  func testCodexKeyLoginDistinguishesStoredFromVerifiedCredentials() {
    let key = LocalProviderTerminalRequest(
      kind: .login(provider: "codex", flag: "--openai-api-key"))
    let stored = ChatProviderOption(
      id: "codex", path: "/fixture/codex", authentication: "credentials-present-unverified")
    let verified = ChatProviderOption(
      id: "codex", path: "/fixture/codex", authentication: "authenticated")
    XCTAssertTrue(key.completionMessage(for: stored).contains("not been verified"))
    XCTAssertFalse(key.completionMessage(for: nil).contains("authenticated"))
    XCTAssertTrue(key.completionMessage(for: verified).contains("authenticated and ready"))
  }

  func testExplicitUnreadyAntigravitySelectionDoesNotSilentlyFallbackAndAllowlistsLocalPTYCommands()
    async throws
  {
    XCTAssertTrue(
      ProtectedTerminalSession.isAllowedLocalProviderCommand([
        "provider", "update", "--provider", "antigravity",
      ]))
    XCTAssertTrue(
      ProtectedTerminalSession.isAllowedLocalProviderCommand([
        "provider", "login", "--provider", "antigravity", "--gemini-api-key",
      ]))
    XCTAssertTrue(
      ProtectedTerminalSession.isAllowedLocalProviderCommand([
        "provider", "login", "--provider", "antigravity", "--oauth",
      ]))
    XCTAssertFalse(
      ProtectedTerminalSession.isAllowedLocalProviderCommand([
        "provider", "exec", "--provider", "antigravity", "--", "sh",
      ]))
    XCTAssertFalse(
      ProtectedTerminalSession.isAllowedLocalProviderCommand(["work", "run"]))

    let scripted = ScriptedChatModelClient(
      outputs: [#"{"reply":"Should not silently execute Copilot","actions":[]}"#],
      providers: [
        ChatProviderOption(
          id: "copilot", version: "1.2.0", path: "/fixture/copilot",
          authentication: "authenticated", models: ["claude-fixture"]),
        ChatProviderOption(
          id: "antigravity", version: "1.5.8", path: "/fixture/agy",
          authentication: "login-required", models: []),
      ])
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("pinned-provider-chat")),
      client: PreviewCLI(founder: true), chatModelClient: scripted)
    app.setVisible(true)
    await app.connect()
    await app.refreshChatProviders()
    XCTAssertEqual(app.selectedChatProvider, "copilot")

    // Explicitly selecting unready Antigravity must remain pinned and refuse silent Copilot fallback.
    app.selectChatProvider("antigravity")
    await app.refreshChatProviders()
    XCTAssertEqual(app.selectedChatProvider, "antigravity")
    await app.sendChatPrompt("Run with Antigravity")
    XCTAssertTrue(app.chats.isEmpty)
    XCTAssertEqual(app.selectedChatProvider, "antigravity")
    XCTAssertTrue(
      app.chatError?.contains("Antigravity CLI is not ready") == true,
      "Unexpected chatError: \(String(describing: app.chatError))")
    let prompts = await scripted.prompts
    XCTAssertTrue(prompts.isEmpty)

    app.section = .providers
    let providersRendered = try await renderView(
      InformationWorkspace(model: app, section: .providers), width: 1200, height: 860,
      highResolution: true)
    XCTAssertTrue(providersRendered.contains("providers on this Mac"), providersRendered)
    // Check the exact shared label separately from Vision's reading of the
    // disabled button. Its low-contrast ligature and capital I are ambiguous
    // on the CI display. The rendered instructions also spell out the key.
    XCTAssertEqual(LocalProviderTerminalRequest.geminiKeyButtonTitle, "Configure GEMINI_API_KEY...")
    XCTAssertTrue(providersRendered.contains("GEMINI_API_KEY"), providersRendered)
    XCTAssertNotNil(
      providersRendered.range(
        of: #"Con[ft]igure GEMINI_AP[IL|]_KEY"#, options: .regularExpression),
      providersRendered)

    await app.shutdown()
  }

  func testDuplicateShellCLILoopBreaksCleanlyAndReconnectRestoresChatProvider() async throws {
    actor CountingShell: ChatShellExecuting {
      nonisolated let isSupported = true
      private(set) var calls = 0
      func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue {
        calls += 1
        return .object([
          "command": .string(command),
          "exit_status": .integer(0),
          "stdout": .string("v0.3.55 latest; v0.3.62 HTTP 404"),
          "stderr": .string(""),
        ])
      }
    }

    let repeatingStep =
      #"{"reply":"Checking release tags again...","actions":[{"type":"shell","command":"gh release list -R thtpark/fdn"},{"type":"cli","arguments":["upgrade","check"]}],"done":false}"#
    var outputs = Array(repeating: repeatingStep, count: 10)
    // On the forced synthesis call (4th model call), return the clean diagnosis!
    outputs[3] =
      #"{"reply":"Diagnosed blocker: Foundation server is on 0.3.62 while GitHub releases only have v0.3.55. Publish v0.3.62 via a release PR or enroll manually.","actions":[],"done":true}"#

    let shell = CountingShell()
    let scripted = ScriptedChatModelClient(
      outputs: outputs,
      providers: [
        ChatProviderOption(
          id: "copilot", version: "1.2.0", path: "/fixture/copilot",
          authentication: "authenticated", models: ["gpt-fixture"]),
        ChatProviderOption(
          id: "antigravity", version: "1.5.18", path: "/fixture/agy",
          authentication: "authenticated", models: ["gemini-4-neon-xhigh"]),
      ])
    let store = PrivateStore(root: directory.appendingPathComponent("loop-breaker-chat"))
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: store, client: PreviewCLI(founder: true),
      chatModelClient: scripted, shellExecutor: shell)
    app.setVisible(true)
    await app.connect()
    await app.refreshChatProviders()
    app.selectChatProvider("antigravity")
    app.selectChatModel("gemini-4-neon-xhigh")

    await app.sendChatPrompt("Let's try adding MacAgent again")

    let turn = try XCTUnwrap(app.selectedChat?.turns.last)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertTrue(turn.assistantReply.contains("Diagnosed blocker"), turn.assistantReply)
    let shellCalls = await shell.calls
    XCTAssertLessThanOrEqual(
      shellCalls, 2, "Duplicate shell loop must stop after at most 2 executions, got \(shellCalls)")

    // Disconnect and reconnect: active Antigravity chat provider/model must stay restored instead of reverting to Copilot!
    app.disconnect()
    await app.connect()
    XCTAssertEqual(app.selectedChatProvider, "antigravity")
    XCTAssertEqual(app.selectedChatModel, "gemini-4-neon-xhigh")

    await app.shutdown()
  }

  func testMixedReadAndShellLoopBreaksCleanlyAndConcurrentReadsPreserveOrder() async throws {
    actor ConcurrentTimedShell: ChatShellExecuting {
      nonisolated let isSupported = true
      private(set) var calls = 0
      func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue {
        calls += 1
        try await Task.sleep(for: .milliseconds(80))
        return .object([
          "command": .string(command),
          "exit_status": .integer(0),
          "stdout": .string("out:\(command)"),
          "stderr": .string(""),
        ])
      }
    }

    // Mix Read inbox (type=read) with shell commands and slightly varying extra read queries:
    let step1 =
      #"{"reply":"Step 1","actions":[{"type":"read","query_kind":"inbox"},{"type":"shell","command":"cmd_alpha"},{"type":"shell","command":"cmd_beta"},{"type":"shell","command":"cmd_gamma"}],"done":false}"#
    let step2 =
      #"{"reply":"Step 2","actions":[{"type":"read","query_kind":"inbox"},{"type":"read","query_kind":"mentions"},{"type":"shell","command":"cmd_alpha"},{"type":"shell","command":"cmd_beta"}],"done":false}"#
    let step3 =
      #"{"reply":"Step 3","actions":[{"type":"read","query_kind":"inbox"},{"type":"read","query_kind":"status"},{"type":"shell","command":"cmd_alpha"},{"type":"shell","command":"cmd_beta"}],"done":false}"#
    let synthesis =
      #"{"reply":"Synthesized diagnosis without 64-step loop.","actions":[],"done":true}"#

    let shell = ConcurrentTimedShell()
    let scripted = ScriptedChatModelClient(outputs: [step1, step2, step3, synthesis])
    let store = PrivateStore(root: directory.appendingPathComponent("mixed-loop-chat"))
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: store, client: PreviewCLI(founder: true),
      chatModelClient: scripted, shellExecutor: shell)
    app.setVisible(true)
    await app.connect()

    let start = ContinuousClock.now
    await app.sendChatPrompt("Investigate MacAgent")
    let elapsed = ContinuousClock.now - start

    let turn = try XCTUnwrap(app.selectedChat?.turns.last)
    XCTAssertEqual(turn.state, .completed)
    XCTAssertEqual(turn.assistantReply, "Synthesized diagnosis without 64-step loop.")
    // 3 concurrent 80ms shell calls in step 1 run in parallel (~80-160ms vs >240ms sequential),
    // and step 2 deduplicates cmd_alpha & cmd_beta without re-executing them!
    let totalShellCalls = await shell.calls
    XCTAssertEqual(totalShellCalls, 3, "Duplicate shell commands in step 2 should be deduplicated")
    XCTAssertLessThan(elapsed, .milliseconds(500))
    XCTAssertEqual(turn.actions[1].summary, "Run shell: cmd_alpha")
    XCTAssertEqual(turn.actions[2].summary, "Run shell: cmd_beta")
    XCTAssertEqual(turn.actions[3].summary, "Run shell: cmd_gamma")

    await app.shutdown()
  }

  private func findResizeBar(in root: NSView) -> ComposerResizeBarNSView? {
    if let match = root as? ComposerResizeBarNSView { return match }
    for child in root.subviews {
      if let found = findResizeBar(in: child) { return found }
    }
    return nil
  }

  private func findComposerScrollView(in root: NSView) -> ChatComposerScrollView? {
    if let match = root as? ChatComposerScrollView { return match }
    for child in root.subviews {
      if let found = findComposerScrollView(in: child) { return found }
    }
    return nil
  }

  private func findComposerTextView(in root: NSView) -> ChatComposerTextView? {
    if let match = root as? ChatComposerTextView { return match }
    for child in root.subviews {
      if let found = findComposerTextView(in: child) { return found }
    }
    return nil
  }

  private func renderView<V: View>(
    _ root: V, width: CGFloat, height: CGFloat, highResolution: Bool = false
  ) async throws
    -> String
  {
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = labelTestWindow(frame: frame, highResolution: highResolution)
    let view = NSHostingView(
      rootView: root.background(Color.workspaceCanvas).environment(\.colorScheme, .light)
        .environment(\.displayScale, window.backingScaleFactor))
    if highResolution { view.sizingOptions = [] }
    window.appearance = NSAppearance(named: .aqua)
    view.appearance = NSAppearance(named: .aqua)
    defer { window.contentView = nil }
    window.contentView = view
    view.frame = frame
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    view.layoutSubtreeIfNeeded()
    let bitmap = try captureRetinaBitmap(view)
    let image = try XCTUnwrap(bitmap.cgImage)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
    let homoglyphs: [Character: Character] = [
      "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
      "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
      "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0430}": "a",
      "\u{0441}": "c", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
      "\u{0445}": "x",
    ]
    return try String(recognized.map { homoglyphs[$0] ?? $0 }) + "\n" + nativeLabelText(in: view)
  }
}
