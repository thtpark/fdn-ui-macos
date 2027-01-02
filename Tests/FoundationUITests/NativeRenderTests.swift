import AppKit
import Foundation
import FoundationCore
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationUI

// Draw at Retina resolution even on a 1× runner, preserving the view's logical layout.
@MainActor
func captureRetinaBitmap(_ view: NSView) throws -> NSBitmapImageRep {
  view.layoutSubtreeIfNeeded()
  let size = view.bounds.size
  let image = try XCTUnwrap(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 2)),
      pixelsHigh: Int(ceil(size.height * 2)), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  image.size = size
  view.cacheDisplay(in: view.bounds, to: image)
  return image
}

// A larger target bitmap alone still magnifies 1x glyphs. Render dense labels at
// the desired backing scale from layout onward, including SwiftUI's text layers.
@MainActor
private final class HighResolutionWindow: NSWindow {
  override var backingScaleFactor: CGFloat { 3 }
}

@MainActor
func labelTestWindow(frame: NSRect, highResolution: Bool) -> NSWindow {
  if highResolution {
    return HighResolutionWindow(
      contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
  }
  return NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
}

@MainActor
func nativeLabelText(in view: NSView) throws -> String {
  let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: bitmap)
  let image = try XCTUnwrap(bitmap.cgImage)
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.recognitionLanguages = ["en-US"]
  request.usesLanguageCorrection = true
  request.customWords = ["GEMINI_API_KEY", "Antigravity", "Foundation"]
  try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
  return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    .joined(separator: " ")
}

private actor DiagnosticRenderingCLI: AgentCLI {
  let diagnostic: JSONValue
  let preview = PreviewCLI()
  init(_ diagnostic: JSONValue) { self.diagnostic = diagnostic }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .diagnostics {
      return CLIResponse(data: diagnostic, operationID: nil, warnings: [])
    }
    return try await preview.query(query)
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    throw CLIFailure(
      code: "permission-denied", message: "Rendering never executes a native control.")
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
}

@MainActor
final class NativeRenderTests: XCTestCase {
  func testPlainAgentHelpRendersAnActionWithoutFabricatingAnAuthenticationSession() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "PlainMessageHelpRender-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: PreviewCLI())
    addTeardownBlock {
      _ = await model.shutdown()
      try FileManager.default.removeItem(at: root)
    }
    await model.connect()
    let message: JSONValue = .object([
      "id": .string("message_help_render"), "sender_id": .string(PreviewIDs.atlas),
      "recipient_id": .string(PreviewIDs.mira), "kind": .string("direct"),
      "body": .string("Authentication needs help; this ordinary reply creates no session."),
    ])
    let text = try await render(
      ConversationMessageView(model: model, message: message),
      name: "plain-agent-message-help", width: 750, height: 600)
    XCTAssertTrue(text.contains("Help Atlas"), text)
    XCTAssertFalse(text.contains("Open screen session"), text)
    XCTAssertTrue(model.proposals.isEmpty)
    XCTAssertNil(model.humanHelp)
    XCTAssertNil(model.sharingHelp)
  }

  func testPreferredModelEditorRendersAuthenticatedCatalogSelectionWithoutFreeFormModelInput()
    async throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AuthenticatedModelRender-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: PreviewCLI())
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    await model.connect()
    let agent = JSONValue.object([
      "id": .string(PreviewIDs.atlas), "name": .string("Worker"),
      "preferences": .object([
        "provider": .string("copilot"), "model": .string("preview-model"),
        "revision": .integer(1),
      ]),
    ])
    let text = try await render(
      EditorView(
        model: model, request: .init(.preferences, target: PreviewIDs.atlas, basis: agent)),
      name: "authenticated-model-picker", width: 1100, height: 1000)
    for expected in ["Copilot", "preview-model", "Refresh model options", "Preferred model"] {
      XCTAssertTrue(text.localizedCaseInsensitiveContains(expected), text)
    }
    XCTAssertFalse(text.contains("Preferred model (optional)"), text)
    XCTAssertFalse(text.contains("Codex"), text)
    XCTAssertTrue(model.proposals.isEmpty)
  }

  func testPreferredModelEditorRendersSavedCodexSeparately() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SavedCodexModelRender-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: PreviewCLI())
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    await model.connect()
    let saved = JSONValue.object([
      "id": .string(PreviewIDs.atlas), "name": .string("Worker"),
      "preferences": .object([
        "provider": .string("codex"), "model": .string(""), "revision": .integer(2),
      ]),
    ])
    let savedText = try await render(
      EditorView(
        model: model, request: .init(.preferences, target: PreviewIDs.atlas, basis: saved)),
      name: "saved-codex-picker", width: 1100, height: 1000)
    for expected in ["Codex", "unverified", "Let this provider choose", "API charges"] {
      XCTAssertTrue(savedText.localizedCaseInsensitiveContains(expected), savedText)
    }
    XCTAssertTrue(
      model.proposals.isEmpty, "Rendering must not save a preference or invoke a model.")
  }

  func testPerAgentDiagnosticsRenderOfflineStateAndFounderControlsWithoutClaimingSuccess()
    async throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "DiagnosticRender-\(UUID().uuidString)")
    let now = Int64(Date().timeIntervalSince1970)
    let value: JSONValue = .object([
      "agent_id": .string(PreviewIDs.atlas), "name": .string("Atlas"),
      "mode": .string("ai"), "state": .string("offline"), "stale": .bool(true),
      "observed_at": .integer(now), "last_seen": .integer(now - 600),
      "pending_replies": .integer(3), "reason": .string("heartbeat-missing"),
      "next_action": .string("Inspect the native services."),
    ])
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: DiagnosticRenderingCLI(value))
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    await model.connect()
    XCTAssertTrue(model.connected)
    XCTAssertEqual(model.actor?.founder, true)
    model.resource(ReadQuery(.diagnostics, id: PreviewIDs.atlas)).value = value
    let text = try await render(
      AgentDiagnosticsPanel(model: model, agentID: PreviewIDs.atlas).padding(20).environment(
        \.scenePhase, .active),
      name: "agent-diagnostics-offline-target", width: 1100, height: 1300)
    for expected in [
      "Atlas", "offline", "Stale observations", "heartbeat-missing", "No worker health",
      "Founder controls", "Reset runtime", "Restart native services",
    ] {
      XCTAssertTrue(text.localizedCaseInsensitiveContains(expected), text)
    }
    XCTAssertFalse(text.contains("reset completed"), text)
    XCTAssertTrue(model.proposals.isEmpty)
    model.disconnect()
    let offline = try await render(
      ScrollView { AgentDiagnosticsPanel(model: model, agentID: PreviewIDs.atlas).padding(20) },
      name: "agent-diagnostics-offline-client", width: 1000, height: 640)
    XCTAssertTrue(offline.contains("Offline"), offline)
    XCTAssertFalse(offline.contains("Founder controls"), offline)
  }

  func testNamedReferencesRenderTitlesInsteadOfIDsInMarkdownPreviewsAndRelationships() async throws
  {
    let model = AppModel(preview: true)
    let suffix = String(repeating: "a", count: 32)
    let records: [(String, String, String)] = [
      ("message", "body", "# Message routing check\n\nFull private body."),
      ("task", "title", "A useful task title"),
      ("run", "summary", "Verified reference routing"),
      ("comment", "body", "**Review feedback**"),
      ("worklog", "body", "Validation checkpoint"),
    ]
    for (kind, field, title) in records {
      let reference = try XCTUnwrap(EntityReference(id: "\(kind)_\(suffix)"))
      model.resource(reference.query).value = .object([
        "id": .string(reference.id), field: .string(title),
      ])
    }
    let body = """
      # Named references

      Open @message_\(suffix), @{task_\(suffix)} and @run_\(suffix).

      | Source | Context |
      | --- | --- |
      | Comment | @comment_\(suffix) |

      > @worklog_\(suffix)
      """
    let rendered = try await render(
      MarkdownContent(body).padding(24).entityLinks(model: model) { model.openReference($0) },
      name: "named-entity-links", width: 1100, height: 440)
    for expected in [
      "Message routing check", "A useful task title", "Verified reference routing",
      "Review feedback", "Validation checkpoint",
    ] {
      XCTAssertTrue(rendered.contains(expected), rendered)
    }
    for prefix in ["message_", "task_", "run_", "comment_", "worklog_"] {
      XCTAssertFalse(rendered.contains(prefix), rendered)
    }
    let preview = try await render(
      VStack(alignment: .leading, spacing: 16) {
        MarkdownPreview("Review @message_\(suffix) and @task_\(suffix).")
        EntityLink("comment_\(suffix)")
      }.padding(24).entityLinks(model: model) { model.openReference($0) },
      name: "named-entity-preview", width: 900, height: 200)
    for expected in ["Message routing check", "A useful task title", "Review feedback"] {
      XCTAssertTrue(preview.contains(expected), preview)
    }
    XCTAssertFalse(preview.contains("message_"), preview)
    XCTAssertFalse(preview.contains("comment_"), preview)
  }

  func testMarkdownMessageRendersBlocksAndPlainTextWithoutEscapedProse() async throws {
    let model = AppModel(preview: true)
    let body = """
      # File analysis

      The document is ready.

      - First finding
      - **Second finding**

      > Verify the source.

      | Tool | State |
      | --- | --- |
      | Parser | Ready |

      ```text
      page 1
        indented line
      ```
      """
    let text = try await render(
      WorkspaceCard {
        AttachmentContent(model: model, record: .object(["body": .string(body)]))
      }.padding(24), name: "markdown-message-populated", width: 720, height: 650)
    for expected in [
      "File analysis", "The document is ready", "First finding", "Second finding",
      "Verify the source", "Tool", "State", "Parser", "Ready", "indented line",
    ] {
      XCTAssertTrue(text.contains(expected), text)
    }
    XCTAssertFalse(text.contains("**"), text)
    XCTAssertFalse(text.contains("```"), text)
    let plain = try await render(
      WorkspaceCard {
        MarkdownContent("First line\nSecond line\n\nA separate paragraph.")
      }.padding(24), name: "plain-text-message", width: 600, height: 260)
    XCTAssertTrue(plain.contains("First line"), plain)
    XCTAssertTrue(plain.contains("Second line"), plain)
    XCTAssertTrue(plain.contains("A separate paragraph"), plain)
    _ = NSApplication.shared
    let single = NSHostingView(
      rootView: MarkdownContent("First line Second line").frame(width: 500)
    )
    .fittingSize.height
    let multiline = NSHostingView(
      rootView: MarkdownContent("First line\nSecond line").frame(width: 500)
    )
    .fittingSize.height
    XCTAssertGreaterThan(multiline, single + 10)
  }

  func testMarkdownEmptyPreviewAndAttachmentErrorRemainHonest() async throws {
    let model = AppModel(preview: true)
    let empty = try await render(
      WorkspaceCard {
        Text("Empty message")
        AttachmentContent(model: model, record: .object(["body": .string("")]))
      }.padding(24), name: "markdown-message-empty", width: 600, height: 220)
    XCTAssertTrue(empty.contains("Empty message"), empty)
    XCTAssertFalse(empty.contains("failed"), empty)
    let error = try await render(
      WorkspaceCard {
        AttachmentContent(
          model: model,
          record: .object([
            "body": .string(
              "![Private image](foundation-file://file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)")
          ]))
      }.padding(24), name: "markdown-message-attachment-error", width: 760, height: 260)
    XCTAssertTrue(error.contains("authorized attachments"), error)
    let preview = try await render(
      MarkdownPreview("## Analysis\n\n**Ready** to review\n\n- Findings").lineLimit(3).padding(24),
      name: "markdown-message-preview", width: 600, height: 220)
    XCTAssertTrue(preview.contains("Analysis"), preview)
    XCTAssertTrue(preview.contains("Ready"), preview)
    XCTAssertFalse(preview.contains("**"), preview)
    XCTAssertFalse(preview.contains("##"), preview)
  }

  func testRefreshKeepsRenderedContentWithoutLoaderOrLayoutShift() async throws {
    let state = ResourceState()
    state.value = .array([])
    func content() -> some View {
      WorkspaceCard {
        Text("Inbox").font(.title2.bold())
        ResourceContent(state: state) { _ in Text("Saved message") }
      }.padding(24).frame(maxHeight: .infinity, alignment: .top)
        .background(Color.workspaceCanvas)
    }
    let before = NSHostingView(rootView: content().frame(width: 560)).fittingSize.height
    state.loading = true
    let after = NSHostingView(rootView: content().frame(width: 560)).fittingSize.height
    XCTAssertEqual(before, after, accuracy: 0.5)
    let text = try await render(
      content(), name: "inbox-background-refresh", width: 560, height: 300)
    XCTAssertTrue(text.contains("Saved message"), text)
    XCTAssertFalse(text.contains("Loading"), text)
    state.value = nil
    let initial = try await render(
      content(), name: "inbox-initial-loading", width: 560, height: 300)
    XCTAssertTrue(initial.contains("Loading"), initial)
    XCTAssertFalse(initial.contains("Saved message"), initial)
  }

  func testComposerUploadsCannotStartStandaloneTransferBeforeSending() async throws {
    let model = AppModel(preview: true)
    let attachment = try await render(
      FileUploadPanel(model: model, allowsTransfers: false) { _ in }.padding(24),
      name: "attachment-upload-options", width: 720, height: 340)
    XCTAssertTrue(attachment.contains("Upload and attach"), attachment)
    XCTAssertFalse(attachment.contains("Send to an agent"), attachment)
    XCTAssertFalse(attachment.contains("Delete Foundation content"), attachment)
    let standalone = try await render(
      FileUploadPanel(model: model) { _ in }.padding(24),
      name: "standalone-transfer-options", width: 720, height: 340)
    XCTAssertTrue(standalone.contains("Send to an agent"), standalone)
    XCTAssertTrue(standalone.contains("Upload file"), standalone)
  }

  func testSelectedAttachmentOutsideTheLoadedPageKeepsItsVerifiedMetadata() async throws {
    let model = AppModel(preview: true)
    let id = "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    model.resource(ReadQuery(.files)).value = .object(["items": .array([])])
    model.resource(ReadQuery(.file, id: id)).value = .object([
      "id": .string(id), "name": .string("selected-outside-page.txt"), "state": .string("ready"),
      "media_type": .string("text/plain"), "size": .integer(1),
      "sha256": .string(String(repeating: "a", count: 64)), "team_readable": .bool(false),
    ])
    let text = try await render(
      AttachmentPicker(
        model: model, teamOnly: false, selection: .constant([id]), markdown: .constant("")
      ).padding(24), name: "selected-attachment-outside-page", width: 900, height: 560)
    XCTAssertTrue(text.contains("selected-outside-page.txt"), text)
    XCTAssertFalse(text.contains("No files loaded"), text)
    XCTAssertFalse(text.contains("Retained/unavailable"), text)
  }

  func testPageHeadingOmitsAbsentAndBlankSubtitlesWithoutLeavingSpace() {
    _ = NSApplication.shared
    let omitted = NSHostingView(rootView: PageHeading(title: "Tasks") {}.frame(width: 440))
      .fittingSize.height
    XCTAssertGreaterThan(omitted, 0)
    for subtitle: String? in [nil, "", " \n\t "] {
      let height = NSHostingView(
        rootView: PageHeading(title: "Tasks", subtitle: subtitle) {}.frame(width: 440)
      ).fittingSize.height
      XCTAssertEqual(height, omitted, accuracy: 0.5)
    }
    let described = NSHostingView(
      rootView: PageHeading(title: "Tasks", subtitle: "3 loaded") {}.frame(width: 440)
    ).fittingSize.height
    XCTAssertGreaterThan(described, omitted + 15)
  }

  func testTaskRowsShowIssueMetadataInCompactAndWideLayouts() async throws {
    let task = JSONValue.object([
      "id": .string("task-review"), "title": .string("Review the release"),
      "status": .string("completed"), "priority": .integer(4),
      "updated_at": .integer(Int64(Date().timeIntervalSince1970) - 120),
    ])
    for width: CGFloat in [360, 1100] {
      let text = try await render(
        TaskIssueRow(task: task, project: "Orion", assignee: "Atlas").padding(16),
        name: "task-row-\(Int(width))", width: width, height: 180)
      for expected in ["Review the release", "Orion", "Atlas", "P1", "Awaiting"] {
        XCTAssertTrue(text.contains(expected), text)
      }
      XCTAssertFalse(text.contains("task-review"), text)
      XCTAssertFalse(text.contains("Done"), text)
    }
    var undated = try XCTUnwrap(task.object)
    undated.removeValue(forKey: "updated_at")
    let text = try await render(
      TaskIssueRow(task: .object(undated), project: "Orion", assignee: "Atlas").padding(16),
      name: "task-row-missing-update", width: 1100, height: 180)
    XCTAssertTrue(text.contains("No update time"), text)
  }

  func testTaskBoardRendersBacklogVerificationAndDoneAsSeparateLanes() async throws {
    let tasks: [JSONValue] = [
      ("backlog-issue", "Backlog item", "backlogged"),
      ("review-issue", "Verification item", "completed"),
      ("accepted-issue", "Accepted item", "done"),
    ].map { id, title, status in
      .object([
        "id": .string(id), "title": .string(title), "status": .string(status),
        "priority": .integer(2), "updated_at": .integer(Int64(Date().timeIntervalSince1970)),
      ])
    }
    let text = try await render(
      TaskBoardView(tasks: tasks) { task in
        TaskIssueRow(task: task, project: "Orion", assignee: "Atlas")
      }, name: "task-board-separated-lanes", width: 1440, height: 620)
    for expected in [
      "Backlog", "To Do", "In Progress", "Awaiting Verification", "Done",
      "Backlog item", "Verification item", "Accepted item",
    ] {
      XCTAssertTrue(text.localizedCaseInsensitiveContains(expected), text)
    }
  }

  func testTaskDetailsUseAnInspectorAndKeepTechnicalGenerationsCollapsed() async throws {
    let model = AppModel(preview: true)
    let id = "task_fixture"
    model.resource(ReadQuery(.task, id: id)).value = .object([
      "id": .string(id), "title": .string("Review the release"), "status": .string("completed"),
      "description": .string("A focused description."),
      "acceptance_criteria": .string("A clear acceptance criterion."),
      "priority": .integer(2), "importance": .integer(2), "spec_generation": .integer(7),
      "result_generation": .integer(2), "revision": .integer(12),
    ])
    model.resource(ReadQuery(.discussion, id: id)).value = .object(["items": .array([])])
    model.resource(ReadQuery(.runs, id: id)).value = .array([])
    let wide = try await render(
      TaskDetailContent(
        model: model, id: id, activityFilter: .constant(.all), actionsEnabled: false),
      name: "task-two-column-inspector", width: 1000, height: 960)
    for expected in [
      "Description", "Acceptance criteria", "A focused description", "Details",
      "Assignee", "Priority", "Activity", "All activity", "Revision history", "Technical details",
    ] {
      XCTAssertTrue(wide.contains(expected), wide)
    }
    XCTAssertFalse(wide.contains("Specification generation"), wide)
    XCTAssertFalse(wide.contains("spec_generation"), wide)
    let narrow = try await render(
      TaskDetailContent(
        model: model, id: id, activityFilter: .constant(.all), actionsEnabled: false),
      name: "task-compact-inspector", width: 390, height: 850)
    XCTAssertTrue(narrow.contains("Details & actions"), narrow)
    XCTAssertTrue(narrow.contains("A focused description"), narrow)
    XCTAssertFalse(narrow.contains("Provider default"), narrow)
  }

  func testTaskTimelineRendersCombinedAndFilteredActivity() async throws {
    let model = AppModel(preview: true)
    let id = "task_activity_fixture"
    let now = Int64(Date().timeIntervalSince1970)
    model.resource(ReadQuery(.discussion, id: id)).value = .object([
      "items": .array([
        .object([
          "id": .string("comment_fixture"), "task_id": .string(id), "kind": .string("comment"),
          "body": .string("A comment entry."), "created_at": .integer(now - 30),
        ]),
        .object([
          "id": .string("worklog_fixture"), "task_id": .string(id), "kind": .string("worklog"),
          "body": .string("A worklog entry."), "created_at": .integer(now - 20),
        ]),
      ])
    ])
    model.resource(ReadQuery(.runs, id: id)).value = .array([
      .object([
        "id": .string("run_fixture"), "task_id": .string(id), "state": .string("completed"),
        "summary": .string("A run entry."), "started_at": .integer(now - 10),
      ])
    ])
    for filter in [TaskActivityFilter.all, .worklogs] {
      let text = try await render(
        TaskActivityTimeline(
          model: model, taskID: id, task: .object(["id": .string(id)]),
          filter: .constant(filter), actionsEnabled: false
        ).padding(20), name: "task-timeline-\(filter.id)", width: 700, height: 900)
      XCTAssertTrue(text.contains("A worklog entry"), text)
      XCTAssertEqual(text.contains("A comment entry"), filter == .all, text)
      XCTAssertEqual(text.contains("A run entry"), filter == .all, text)
    }
  }

  func testTaskDiscussionAndActivityTimelineRenderEditedLabelsWithoutChangingRepliesOrWorklogs()
    async throws
  {
    let model = AppModel(preview: true)
    let id = "task_comment_edit_render"
    let task: JSONValue = .object(["id": .string(id)])
    let now = Int64(Date().timeIntervalSince1970)

    let sameSecondRoot: JSONValue = .object([
      "id": .string("comment_same_sec"), "task_id": .string(id), "kind": .string("comment"),
      "author_id": .string(PreviewIDs.mira), "body": .string("Rapid same-second root edit."),
      "created_at": .integer(now - 300), "updated_at": .integer(now - 300),
      "revision": .integer(2), "generation": .integer(2),
    ])
    let unchangedRoot: JSONValue = .object([
      "id": .string("comment_rev1_root"), "task_id": .string(id), "kind": .string("comment"),
      "author_id": .string(PreviewIDs.atlas), "body": .string("Unchanged revision one root."),
      "created_at": .integer(now - 240), "updated_at": .integer(now - 239),
      "revision": .integer(1), "generation": .integer(1),
    ])
    let unchangedReply: JSONValue = .object([
      "id": .string("comment_rev1_reply"), "task_id": .string(id), "kind": .string("comment"),
      "parent_id": .string("comment_rev1_root"), "author_id": .string(PreviewIDs.mira),
      "body": .string("Unchanged revision one reply."),
      "created_at": .integer(now - 210), "updated_at": .integer(now - 209),
      "revision": .integer(1), "generation": .integer(1),
    ])
    let laterReply: JSONValue = .object([
      "id": .string("comment_later_reply"), "task_id": .string(id), "kind": .string("comment"),
      "parent_id": .string("comment_rev1_root"), "author_id": .string(PreviewIDs.ember),
      "body": .string("Later edited reply."),
      "created_at": .integer(now - 180), "updated_at": .integer(now - 60),
      "revision": .integer(2), "generation": .integer(2),
    ])
    let legacyEdited: JSONValue = .object([
      "id": .string("comment_legacy_edited"), "task_id": .string(id), "kind": .string("comment"),
      "author_id": .string(PreviewIDs.atlas), "body": .string("Legacy edited root comment."),
      "created_at": .integer(now - 500), "updated_at": .integer(now - 400),
    ])
    let legacyUnedited: JSONValue = .object([
      "id": .string("comment_legacy_unedited"), "task_id": .string(id), "kind": .string("comment"),
      "author_id": .string(PreviewIDs.ember), "body": .string("Legacy unedited root comment."),
      "created_at": .integer(now - 450), "updated_at": .integer(now - 450),
    ])
    let worklogEntry: JSONValue = .object([
      "id": .string("worklog_unchanged"), "task_id": .string(id), "kind": .string("worklog"),
      "author_id": .string(PreviewIDs.mira), "body": .string("Milestone worklog entry."),
      "created_at": .integer(now - 120), "updated_at": .integer(now - 119),
      "revision": .integer(1), "generation": .integer(1),
    ])
    model.resource(ReadQuery(.runs, id: id)).value = .array([])

    func setDiscussion(_ items: [JSONValue]) {
      model.resource(ReadQuery(.discussion, id: id)).value = .object(["items": .array(items)])
    }

    struct RenderedInspection {
      let selectable: [String]
      let ocr: String
    }

    func inspectRender<Content: View>(
      _ content: Content, name: String, width: CGFloat = 760, height: CGFloat = 900
    ) async throws -> RenderedInspection {
      _ = NSApplication.shared
      let styled = content.background(Color.workspaceCanvas).environment(\.colorScheme, .light)
      let host = NSHostingView(rootView: styled)
      let frame = NSRect(x: 0, y: 0, width: width, height: height)
      let window = NSWindow(
        contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      host.appearance = NSAppearance(named: .aqua)
      window.contentView = host
      defer { window.contentView = nil }
      host.frame = frame
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(150))
      host.layoutSubtreeIfNeeded()
      try save(host, name: name)

      var selectable: [String] = []
      func collectSubviews(_ view: NSView) {
        if let value = (view as any NSAccessibilityProtocol).accessibilityValue() as? String,
          !value.isEmpty
        {
          selectable.append(value)
        }
        for subview in view.subviews { collectSubviews(subview) }
      }
      collectSubviews(host)

      let bounds = host.bounds
      let scale: Int = 4
      let rep = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: max(Int(bounds.width) * scale, 1),
          pixelsHigh: max(Int(bounds.height) * scale, 1),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      rep.size = bounds.size
      host.cacheDisplay(in: bounds, to: rep)
      let cgImage = try XCTUnwrap(rep.cgImage)
      XCTAssertEqual(cgImage.width, Int(bounds.width) * scale)
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.recognitionLanguages = ["en-US"]
      request.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
      let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        .joined(separator: " ")
      let homoglyphs: [Character: Character] = [
        "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
        "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
        "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0430}": "a",
        "\u{0441}": "c", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
        "\u{0445}": "x",
      ]
      return RenderedInspection(
        selectable: selectable, ocr: String(recognized.map { homoglyphs[$0] ?? $0 }))
    }

    func discussionEditedCount(_ inspection: RenderedInspection) -> Int {
      inspection.selectable.filter { $0.hasPrefix("Edited:") }.count
    }

    // 1. Revision 2 with equal timestamps shows Edited in both TaskDiscussionView and TaskActivityTimeline.
    setDiscussion([sameSecondRoot])
    let sameSecDiscussion = try await inspectRender(
      TaskDiscussionView(model: model, taskID: id, task: task, worklogs: false).padding(20),
      name: "discussion-same-second-edit", height: 700)
    XCTAssertTrue(
      sameSecDiscussion.selectable.contains("Rapid same-second root edit."),
      "\(sameSecDiscussion.selectable)")
    XCTAssertEqual(
      sameSecDiscussion.selectable.filter { $0.hasPrefix("Posted:") }.count, 1,
      "\(sameSecDiscussion.selectable)")
    XCTAssertEqual(discussionEditedCount(sameSecDiscussion), 1, "\(sameSecDiscussion.selectable)")

    let sameSecTimeline = try await inspectRender(
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: .constant(.comments), actionsEnabled: false
      ).padding(20), name: "timeline-same-second-edit", height: 700)
    XCTAssertTrue(
      sameSecTimeline.selectable.contains("Rapid same-second root edit."),
      "\(sameSecTimeline.selectable)")
    XCTAssertTrue(sameSecTimeline.ocr.contains("Comment"), sameSecTimeline.ocr)
    XCTAssertTrue(sameSecTimeline.ocr.contains("Edited"), sameSecTimeline.ocr)

    // 2. Revision 1 crossing a second boundary, legacy unedited, and worklogs never show Edited.
    setDiscussion([unchangedRoot, legacyUnedited, worklogEntry])
    let uneditedDiscussion = try await inspectRender(
      TaskDiscussionView(model: model, taskID: id, task: task, worklogs: false).padding(20),
      name: "discussion-unedited-comments", height: 900)
    XCTAssertTrue(
      uneditedDiscussion.selectable.contains("Unchanged revision one root."),
      "\(uneditedDiscussion.selectable)")
    XCTAssertTrue(
      uneditedDiscussion.selectable.contains("Legacy unedited root comment."),
      "\(uneditedDiscussion.selectable)")
    XCTAssertEqual(discussionEditedCount(uneditedDiscussion), 0, "\(uneditedDiscussion.selectable)")
    XCTAssertFalse(
      uneditedDiscussion.selectable.contains("Milestone worklog entry."),
      "\(uneditedDiscussion.selectable)")

    let worklogDiscussion = try await inspectRender(
      TaskDiscussionView(model: model, taskID: id, task: task, worklogs: true).padding(20),
      name: "discussion-worklogs-labels", height: 700)
    XCTAssertTrue(
      worklogDiscussion.selectable.contains("Milestone worklog entry."),
      "\(worklogDiscussion.selectable)")
    XCTAssertEqual(
      worklogDiscussion.selectable.filter { $0.hasPrefix("Recorded:") }.count, 1,
      "\(worklogDiscussion.selectable)")
    XCTAssertEqual(discussionEditedCount(worklogDiscussion), 0, "\(worklogDiscussion.selectable)")
    XCTAssertEqual(
      worklogDiscussion.selectable.filter { $0.hasPrefix("Posted:") }.count, 0,
      "\(worklogDiscussion.selectable)")

    let uneditedTimeline = try await inspectRender(
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: .constant(.all), actionsEnabled: false
      ).padding(20), name: "timeline-unedited-and-worklog", height: 950)
    XCTAssertTrue(
      uneditedTimeline.selectable.contains("Unchanged revision one root."),
      "\(uneditedTimeline.selectable)")
    XCTAssertTrue(
      uneditedTimeline.selectable.contains("Legacy unedited root comment."),
      "\(uneditedTimeline.selectable)")
    XCTAssertTrue(
      uneditedTimeline.selectable.contains("Milestone worklog entry."),
      "\(uneditedTimeline.selectable)")
    XCTAssertTrue(uneditedTimeline.ocr.contains("Worklog"), uneditedTimeline.ocr)
    XCTAssertFalse(uneditedTimeline.ocr.contains("Edited"), uneditedTimeline.ocr)

    // 3. Later reply isolated under an unedited parent and legacy missing-revision edit show Edited.
    setDiscussion([unchangedRoot, laterReply])
    let laterTimeline = try await inspectRender(
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: .constant(.comments), actionsEnabled: false
      ).padding(20), name: "timeline-later-edit", height: 850)
    XCTAssertTrue(
      laterTimeline.selectable.contains("Later edited reply."), "\(laterTimeline.selectable)")
    XCTAssertTrue(laterTimeline.ocr.contains("Reply context"), laterTimeline.ocr)
    XCTAssertTrue(laterTimeline.ocr.contains("Edited"), laterTimeline.ocr)

    setDiscussion([legacyEdited])
    let legacyDiscussion = try await inspectRender(
      TaskDiscussionView(model: model, taskID: id, task: task, worklogs: false).padding(20),
      name: "discussion-legacy-edit", height: 700)
    XCTAssertTrue(
      legacyDiscussion.selectable.contains("Legacy edited root comment."),
      "\(legacyDiscussion.selectable)")
    XCTAssertEqual(discussionEditedCount(legacyDiscussion), 1, "\(legacyDiscussion.selectable)")

    let legacyTimeline = try await inspectRender(
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: .constant(.comments), actionsEnabled: false
      ).padding(20), name: "timeline-legacy-edit", height: 700)
    XCTAssertTrue(
      legacyTimeline.selectable.contains("Legacy edited root comment."),
      "\(legacyTimeline.selectable)")
    XCTAssertTrue(legacyTimeline.ocr.contains("Edited"), legacyTimeline.ocr)

    // 4. Grouped replies under an unedited parent keep thread grouping deterministic and mark only the edited reply.
    setDiscussion([unchangedRoot, unchangedReply, laterReply, worklogEntry])
    let projection = model.discussion(id)
    XCTAssertEqual(projection.threads.count, 1)
    XCTAssertEqual(projection.threads.first?.original?.id, "comment_rev1_root")
    XCTAssertEqual(
      projection.threads.first?.replies.compactMap(\.id),
      ["comment_rev1_reply", "comment_later_reply"])
    XCTAssertEqual(projection.threads.first?.loadedCount, 3)
    XCTAssertEqual(projection.worklogs.compactMap(\.id), ["worklog_unchanged"])

    let groupedDiscussion = try await inspectRender(
      TaskDiscussionView(model: model, taskID: id, task: task, worklogs: false).padding(20),
      name: "discussion-grouped-replies", height: 1150)
    XCTAssertTrue(
      groupedDiscussion.ocr.contains("1 threads / 3 comments loaded"), groupedDiscussion.ocr)
    XCTAssertTrue(groupedDiscussion.ocr.contains("3 comments loaded"), groupedDiscussion.ocr)
    XCTAssertEqual(
      groupedDiscussion.selectable.filter { !$0.hasPrefix("Posted:") && !$0.hasPrefix("Edited:") },
      [
        "Unchanged revision one root.",
        "Unchanged revision one reply.",
        "Later edited reply.",
      ],
      "\(groupedDiscussion.selectable)")
    XCTAssertEqual(
      groupedDiscussion.selectable.filter { $0.hasPrefix("Posted:") }.count, 3,
      "\(groupedDiscussion.selectable)")
    XCTAssertEqual(discussionEditedCount(groupedDiscussion), 1, "\(groupedDiscussion.selectable)")
    let editedIndex = try XCTUnwrap(
      groupedDiscussion.selectable.firstIndex { $0.hasPrefix("Edited:") })
    let laterBodyIndex = try XCTUnwrap(
      groupedDiscussion.selectable.firstIndex(of: "Later edited reply."))
    XCTAssertLessThan(editedIndex, laterBodyIndex, "\(groupedDiscussion.selectable)")
    let uneditedReplyIndex = try XCTUnwrap(
      groupedDiscussion.selectable.firstIndex(of: "Unchanged revision one reply."))
    XCTAssertGreaterThan(editedIndex, uneditedReplyIndex, "\(groupedDiscussion.selectable)")
  }

  func testNativeEmptyAndErrorScreensDoNotConfuseFailureWithEmptyData() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationStateRender-\(UUID().uuidString)")
    let savedMode = UserDefaults.standard.string(forKey: "foundation.tasks.viewMode")
    UserDefaults.standard.set(TaskViewMode.list.rawValue, forKey: "foundation.tasks.viewMode")
    defer {
      if let savedMode {
        UserDefaults.standard.set(savedMode, forKey: "foundation.tasks.viewMode")
      } else {
        UserDefaults.standard.removeObject(forKey: "foundation.tasks.viewMode")
      }
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Could not remove state render fixture: \(error)")
      }
    }
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root))
    model.setVisible(true)
    await model.connect()
    model.section = .tasks
    model.taskFilters.status = "cancelled"
    let list = ReadQuery(.tasks, assignee: PreviewIDs.mira, status: "cancelled")
    await model.load(list)
    XCTAssertNotNil(model.resource(list).value)
    XCTAssertTrue(model.resource(list).items.isEmpty)
    let empty = try await render(
      WorkspaceView(model: model).environment(\.scenePhase, .active),
      name: "tasks-empty", width: 1440, height: 960)
    XCTAssertTrue(empty.contains("No matching tasks"), empty)
    XCTAssertFalse(empty.contains("Choose a task"), empty)

    let missing = "task_00000000000000000000000000000000"
    model.selectedTaskID = missing
    await model.load(ReadQuery(.task, id: missing))
    let failed = try await render(
      WorkspaceView(model: model).environment(\.scenePhase, .active),
      name: "task-error", width: 1440, height: 960)
    XCTAssertTrue(failed.contains("fictional preview item was not found"), failed)
    XCTAssertFalse(failed.contains("Not loaded"), failed)
    await model.shutdown()
  }

  func testNativeResourceFeedbackDistinguishesUnloadedErrorAndStaleData() async throws {
    let state = ResourceState()
    func content() -> some View {
      WorkspaceCard {
        Text("Tasks").font(.title2.bold())
        ResourceContent(state: state) { _ in
          Text("Previously loaded task")
        }
      }.padding(24).frame(maxHeight: .infinity, alignment: .top)
        .background(Color.workspaceCanvas)
    }
    let unloaded = try await render(content(), name: "resource-unloaded", width: 560, height: 300)
    XCTAssertTrue(unloaded.contains("Not loaded"), unloaded)
    XCTAssertFalse(unloaded.contains("Previously loaded task"), unloaded)
    state.failure = "Fixture connection interrupted."
    let failed = try await render(content(), name: "resource-error", width: 560, height: 300)
    XCTAssertTrue(failed.contains("connection interrupted"), failed)
    XCTAssertFalse(failed.contains("Previously loaded task"), failed)
    XCTAssertFalse(failed.contains("Not loaded"), failed)
    state.value = .object(["id": .string(PreviewIDs.task)])
    let stale = try await render(content(), name: "resource-stale", width: 560, height: 300)
    XCTAssertTrue(stale.contains("Showing saved data"), stale)
    XCTAssertTrue(stale.contains("Previously loaded task"), stale)
  }

  func testNativeConversationFailureShowsOneErrorWithoutAnInventedParty() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationConversationErrorRender-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Could not remove conversation error render fixture: \(error)")
      }
    }
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root))
    model.setVisible(true)
    await model.connect()
    model.section = .messages
    let id = "room_00000000000000000000000000000000"
    model.selectedRoomID = id
    await model.load(ReadQuery(.room, id: id))
    await model.load(ReadQuery(.roomMessages, id: id))
    let actual = try await render(
      WorkspaceView(model: model).environment(\.scenePhase, .active),
      name: "conversation-error", width: 1440, height: 960)
    XCTAssertTrue(actual.contains("Conversation") || actual.contains("Messages"), actual)
    XCTAssertFalse(actual.contains("Unassigned"), actual)
    await model.shutdown()
  }

  func testOverviewDoesNotPromoteAnAssignmentIntoUnreportedCurrentWork() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationIdleRender-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Could not remove idle render fixture: \(error)")
      }
    }
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root),
      client: PreviewCLI(currentTaskID: nil))
    model.setVisible(true)
    await model.connect()
    XCTAssertFalse(model.resource(ReadQuery(.tasks, assignee: PreviewIDs.mira)).items.isEmpty)
    let actual = try await render(
      OverviewView(model: model), name: "overview-idle", width: 1100, height: 900)
    XCTAssertTrue(actual.contains("No current task reported"), actual)
    XCTAssertFalse(actual.contains("Awaiting verification"), actual)
    await model.shutdown()
  }

  private func render<Content: View>(
    _ content: Content, name: String, width: CGFloat, height: CGFloat
  ) async throws -> String {
    _ = NSApplication.shared
    let highResolution = [
      "named-entity-links", "named-entity-preview", "task-board-separated-lanes",
    ].contains(name)
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = labelTestWindow(frame: frame, highResolution: highResolution)
    let host = NSHostingView(
      rootView: content.background(Color.workspaceCanvas).environment(\.colorScheme, .light)
        .environment(\.displayScale, window.backingScaleFactor))
    if highResolution { host.sizingOptions = [] }
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    let bitmap = try save(host, name: name)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
    let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
    let homoglyphs: [Character: Character] = [
      "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
      "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
      "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0430}": "a",
      "\u{0441}": "c", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
      "\u{0445}": "x",
    ]
    let text = String(recognized.map { homoglyphs[$0] ?? $0 })
    if highResolution {
      return try text + "\n" + nativeLabelText(in: host)
    }
    return text
  }

  func testNativeManualEditorsDarkAppearanceAndNarrowLayout() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationEditorRender-\(UUID().uuidString)")
    let model = AppModel(preview: true, privateStore: PrivateStore(root: directory))
    model.setVisible(true)
    await model.connect()
    defer {
      do {
        if FileManager.default.fileExists(atPath: directory.path) {
          try FileManager.default.removeItem(at: directory)
        }
      } catch { XCTFail("Could not remove editor render fixture: \(error)") }
    }
    await model.load(ReadQuery(.inbox))
    let task = try XCTUnwrap(
      model.resource(ReadQuery(.tasks, assignee: PreviewIDs.mira)).items.first)
    let message = try XCTUnwrap(model.resource(ReadQuery(.inbox)).items.first)
    let note = try XCTUnwrap(model.resource(ReadQuery(.note, scope: "company")).value)
    let cases = [
      EditorRequest(.taskEdit, target: PreviewIDs.task, basis: task),
      EditorRequest(.reply, target: try XCTUnwrap(message.id), basis: message),
      EditorRequest(.note, target: "note_company", basis: note),
      EditorRequest(.signInRequest, target: PreviewIDs.atlas),
      EditorRequest(.publicationCreate),
      EditorRequest(.responsibilityCreate),
    ]
    for request in cases {
      model.editor = request
      let host = NSHostingView(
        rootView: EditorView(model: model, request: request).environment(\.colorScheme, .light))
      let frame = NSRect(x: 0, y: 0, width: 720, height: 760)
      let window = NSWindow(
        contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      host.appearance = NSAppearance(named: .aqua)
      window.contentView = host
      host.frame = frame
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      try save(host, name: "editor-\(request.kind.rawValue)")
      window.contentView = nil
      model.setDraftFlusher(nil)
      model.editor = nil
    }
    model.section = .overview
    let host = NSHostingView(
      rootView: WorkspaceView(model: model).environment(\.scenePhase, .active).environment(
        \.colorScheme, .dark))
    let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    host.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(120))
    try save(host, name: "overview-dark-narrow")
    window.contentView = nil
    await model.shutdown()
  }

  func testReplyCancelDiscardsOnlyItsDraftAfterDisconnectAndSettingsChange() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationOfflineCancel-\(UUID().uuidString)")
    defer {
      do {
        if FileManager.default.fileExists(atPath: directory.path) {
          try FileManager.default.removeItem(at: directory)
        }
      } catch { XCTFail("Could not remove offline editor fixture: \(error)") }
    }
    let store = PrivateStore(root: directory)
    let settings = ConnectionSettings(executable: "/preview-original", configuration: "/original")
    let model = AppModel(preview: true, settings: settings, privateStore: store)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.inbox))
    let binding = try XCTUnwrap(model.binding)
    let actor = try XCTUnwrap(model.actor)
    let message = try XCTUnwrap(model.resource(ReadQuery(.inbox)).items.first)
    let request = EditorRequest(.reply, target: try XCTUnwrap(message.id), basis: message)
    let fields = EditorDraft(request: request, actorID: actor.id)
    let saved: JSONValue = .object([
      "request": try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(request)),
      "fields": try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(fields)),
    ])
    let key = [settings.executable, settings.configuration, request.draftKey].joined(
      separator: "\0")
    try await store.saveDraft(saved, key: key, binding: binding)
    var proposal = Proposal(
      binding: binding, settings: settings,
      mutation: Mutation(
        .messageSend, body: .object(["body": .string("Retained uncertain input")])),
      draftKey: key)
    proposal.state = .uncertain
    try await store.save(proposal)
    model.editor = request
    let host = NSHostingView(rootView: EditorView(model: model, request: request))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 760), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    model.disconnect()
    model.settings = .init(executable: "/different", configuration: "/different")
    XCTAssertNil(model.binding)
    model.goBack()
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    var remaining = try await store.draft(key: key, binding: binding)
    while remaining != nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
      remaining = try await store.draft(key: key, binding: binding)
    }
    XCTAssertNil(remaining, "Local Cancel must not require reconnecting or target new settings.")
    let proposals = try await store.proposals(binding: binding)
    XCTAssertEqual(proposals, [proposal], "Cancel must not erase an already-dispatched proposal.")
    let quit = await model.shutdown()
    XCTAssertTrue(quit, "Discarding the draft must release its quit flusher.")
    window.contentView = nil
  }

  func testQuitCanKeepReplyDraftLocallyAfterDisconnect() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationOfflineQuit-\(UUID().uuidString)")
    defer {
      do {
        if FileManager.default.fileExists(atPath: directory.path) {
          try FileManager.default.removeItem(at: directory)
        }
      } catch { XCTFail("Could not remove offline quit fixture: \(error)") }
    }
    let store = PrivateStore(root: directory)
    let settings = ConnectionSettings(executable: "/preview-original", configuration: "/original")
    let model = AppModel(preview: true, settings: settings, privateStore: store)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.inbox))
    let binding = try XCTUnwrap(model.binding)
    let message = try XCTUnwrap(model.resource(ReadQuery(.inbox)).items.first)
    let request = EditorRequest(.reply, target: try XCTUnwrap(message.id), basis: message)
    let key = [settings.executable, settings.configuration, request.draftKey].joined(
      separator: "\0")
    model.editor = request
    let host = NSHostingView(rootView: EditorView(model: model, request: request))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 760), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    model.disconnect()
    model.settings = .init(executable: "/different", configuration: "/different")
    let quit = await model.shutdown()
    XCTAssertTrue(quit, "Quit may save an unpublished local draft without a live identity.")
    let saved = try await store.draft(key: key, binding: binding)
    XCTAssertEqual(saved?["request"]?["target"]?.string, request.target)
    let otherKey = [model.settings.executable, model.settings.configuration, request.draftKey]
      .joined(separator: "\0")
    let otherDraft = try await store.draft(key: otherKey, binding: binding)
    XCTAssertNil(otherDraft, "Offline flush must not adopt another connection's draft namespace.")
    window.contentView = nil
  }

  // PNG size varies with compression and embedded color profiles. Check the pixels
  // for contrast against the corner instead, including on sparse, text-only screens.
  private func hasVisibleContent(_ image: NSBitmapImageRep) throws -> Bool {
    func brightness(x: Int, y: Int) throws -> CGFloat {
      let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray))
      return 0.5 + (color.whiteComponent - 0.5) * color.alphaComponent
    }
    let background = try brightness(x: 0, y: 0)
    var contrastingSamples = 0
    for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
      for x in stride(from: 0, to: image.pixelsWide, by: 4) {
        if abs(try brightness(x: x, y: y) - background) > 0.2 {
          contrastingSamples += 1
          if contrastingSamples == 4 { return true }
        }
      }
    }
    return false
  }

  func testSnapshotCheckDistinguishesSparseContentFromBlankPixels() throws {
    let image = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    let white = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
    let black = NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1)
    for y in 0..<32 {
      for x in 0..<32 { image.setColor(white, atX: x, y: y) }
    }
    XCTAssertFalse(try hasVisibleContent(image))
    for y in 8..<16 {
      for x in 8..<16 { image.setColor(black, atX: x, y: y) }
    }
    XCTAssertTrue(try hasVisibleContent(image))
  }

  @discardableResult
  private func save<V: View>(_ host: NSHostingView<V>, name: String) throws -> NSBitmapImageRep {
    let image = try captureRetinaBitmap(host)
    if name.hasPrefix("editor-") {
      let background = try XCTUnwrap(image.colorAt(x: 4, y: 4))
      XCTAssertGreaterThan(
        background.alphaComponent, 0.95,
        "Editor backgrounds must be opaque, not invisible labels on a transparent sheet.")
    }
    if name == "overview-dark-narrow" {
      let scale = Double(image.pixelsWide) / host.bounds.width
      var brightTextPixels = 0
      for x in stride(from: Int(68 * scale), to: Int(195 * scale), by: 2) {
        for y in stride(from: Int(20 * scale), to: Int(55 * scale), by: 2) {
          let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
          if (color.redComponent + color.greenComponent + color.blueComponent) / 3 > 0.7 {
            brightTextPixels += 1
          }
        }
      }
      XCTAssertGreaterThan(
        brightTextPixels, 20, "The dark sidebar identity text must remain readable.")
    }
    let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
    XCTAssertTrue(
      try hasVisibleContent(image), "The \(name) native screen must render real content.")
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"] {
      let output = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
      try bytes.write(to: output.appendingPathComponent("\(name).png"))
    }
    return image
  }

  func testNativeMessageContentAcknowledgesVisibleIncomingMessagesOnly() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationReadRender-\(UUID().uuidString)")
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root))
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.inbox))
    let incoming = Array(model.resource(ReadQuery(.inbox)).items.prefix(2))
    XCTAssertEqual(incoming.count, 2)
    func content(_ first: JSONValue, _ last: JSONValue) -> some View {
      ScrollView {
        VStack {
          MessageContent(model: model, message: first)
          Color.clear.frame(height: 4_000)
          MessageContent(model: model, message: last)
        }.padding(20)
      }.environment(\.scenePhase, .active)
    }
    let host = NSHostingView(rootView: content(incoming[0], incoming[1]))
    let frame = NSRect(x: 0, y: 0, width: 600, height: 600)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    for _ in 0..<100 {
      if model.proposals.contains(where: { $0.state == .accepted }) { break }
      try await Task.sleep(for: .milliseconds(20))
      host.layoutSubtreeIfNeeded()
    }
    if #available(macOS 15, *) {
      XCTAssertEqual(
        model.proposals.count, 1, "An offscreen mounted body must not acknowledge reading.")
      XCTAssertEqual(model.proposals.first?.mutation.target, incoming[0].id)
      host.rootView = content(incoming[1], incoming[0])
      host.layoutSubtreeIfNeeded()
    }
    for _ in 0..<100 {
      if model.proposals.filter({ $0.state == .accepted }).count == 2 { break }
      try await Task.sleep(for: .milliseconds(20))
      host.layoutSubtreeIfNeeded()
    }
    XCTAssertEqual(model.proposals.filter { $0.state == .accepted }.count, 2)
    XCTAssertTrue(model.proposals.allSatisfy { $0.mutation.kind == .messageRead })
    window.contentView = nil
    await model.shutdown()
    try FileManager.default.removeItem(at: root)
  }

  func testNativeViewsRenderWithFictionalDataWithoutLiveCLI() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationRenderTests-\(UUID().uuidString)")
    defer {
      do {
        if FileManager.default.fileExists(atPath: root.path) {
          try FileManager.default.removeItem(at: root)
        }
      } catch { XCTFail("Could not remove the exact renderer fixture: \(error)") }
    }
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root))
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    model.selectedTaskID = PreviewIDs.task
    model.selectedRoomID = PreviewIDs.atlasRoom
    model.selectedAgentID = PreviewIDs.atlas
    model.selectedProjectID = PreviewIDs.project
    for query in [
      ReadQuery(.task, id: PreviewIDs.task), ReadQuery(.agents),
      ReadQuery(.agent, id: PreviewIDs.atlas),
      ReadQuery(.project, id: PreviewIDs.project), ReadQuery(.knowledge), ReadQuery(.preferences),
      ReadQuery(.rooms), ReadQuery(.room, id: PreviewIDs.atlasRoom),
      ReadQuery(.roomMessages, id: PreviewIDs.atlasRoom),
    ] {
      await model.load(query)
    }
    let output = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    if let output {
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }
    for section in [
      WorkspaceSection.overview, .tasks, .messages, .notes, .files, .publications, .agents,
      .projects,
      .sessions,
    ] {
      model.section = section
      let view = WorkspaceView(model: model).environment(\.scenePhase, .active).environment(
        \.colorScheme, .light)
      let host = NSHostingView(rootView: view)
      let frame = NSRect(x: 0, y: 0, width: 1440, height: 960)
      let window = NSWindow(
        contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      host.appearance = NSAppearance(named: .aqua)
      window.contentView = host
      host.frame = frame
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      host.layoutSubtreeIfNeeded()
      let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      XCTAssertTrue(
        try hasVisibleContent(image), "The \(section.title) native view should render real content."
      )
      if let output {
        try bytes.write(to: output.appendingPathComponent("\(section.rawValue).png"))
      }
      window.contentView = nil
    }
    for tab in ["Comments", "Worklogs", "Runs & result", "History"] {
      model.section = .tasks
      model.taskTab = tab
      let host = NSHostingView(
        rootView: WorkspaceView(model: model).environment(\.scenePhase, .active).environment(
          \.colorScheme, .light))
      let frame = NSRect(x: 0, y: 0, width: 1440, height: 960)
      let window = NSWindow(
        contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      host.appearance = NSAppearance(named: .aqua)
      window.contentView = host
      host.frame = frame
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(150))
      try save(host, name: "task-\(tab.replacingOccurrences(of: " ", with: "-"))")
      window.contentView = nil
    }
    await model.shutdown()
  }

  func testStandingResponsibilityReferenceRendersReadOnlyDetailAndExplicitDeniedOrUnavailable()
    async throws
  {
    let founderRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ResponsibilityRenderFounder-\(UUID().uuidString)")
    let founderModel = AppModel(
      preview: true, privateStore: PrivateStore(root: founderRoot),
      client: PreviewCLI(founder: true))
    let workerRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ResponsibilityRenderWorker-\(UUID().uuidString)")
    let workerModel = AppModel(
      preview: true, privateStore: PrivateStore(root: workerRoot),
      client: PreviewCLI(founder: false))
    addTeardownBlock {
      _ = await founderModel.shutdown()
      _ = await workerModel.shutdown()
      try? FileManager.default.removeItem(at: founderRoot)
      try? FileManager.default.removeItem(at: workerRoot)
    }

    await founderModel.connect()
    let reference = try XCTUnwrap(
      EntityReference(id: "responsibility_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
    await founderModel.load(reference.query)
    let proseBody = """
      Mention @\(reference.id), brace @{\(reference.id)}, raw \(reference.id), \
      [url](\(reference.url.absoluteString)), and malformed @responsibility_short.
      """
    let proseText = try await render(
      MarkdownContent(proseBody).padding(24).entityLinks(model: founderModel) {
        founderModel.openReference($0)
      },
      name: "responsibility-reference-prose", width: 1000, height: 220)
    XCTAssertTrue(proseText.contains("Review field tests"), proseText)
    XCTAssertTrue(proseText.contains("@responsibility_short"), proseText)
    XCTAssertFalse(proseText.contains(reference.id), proseText)

    let authorizedText = try await render(
      EntityRecordContent(model: founderModel, reference: reference)
        .entityLinks(model: founderModel) { founderModel.openReference($0) },
      name: "responsibility-reference-authorized", width: 1000, height: 760)
    for expected in [
      "Responsibility", "Review field tests", "Active", "Atlas", "Fieldwork",
      "Project activity", "30 min", "Latest check", "Instructions",
      "Flag field tests that need independent review before release",
    ] {
      XCTAssertTrue(
        authorizedText.contains(expected), "Missing '\(expected)' in: \(authorizedText)")
    }
    for forbidden in ["Edit responsibility", "New responsibility", "Assign responsibility"] {
      XCTAssertFalse(authorizedText.contains(forbidden), authorizedText)
    }
    XCTAssertNil(founderModel.editor)
    XCTAssertTrue(founderModel.proposals.isEmpty)

    let missing = try XCTUnwrap(
      EntityReference(id: "responsibility_cccccccccccccccccccccccccccccccc"))
    await founderModel.load(missing.query)
    let missingText = try await render(
      EntityRecordContent(model: founderModel, reference: missing)
        .entityLinks(model: founderModel) { founderModel.openReference($0) },
      name: "responsibility-reference-missing", width: 900, height: 320)
    XCTAssertTrue(missingText.contains("Retry lookup"), missingText)
    XCTAssertFalse(missingText.contains("Review field tests"), missingText)

    await workerModel.connect()
    await workerModel.load(reference.query)
    let deniedText = try await render(
      EntityRecordContent(model: workerModel, reference: reference)
        .entityLinks(model: workerModel) { workerModel.openReference($0) },
      name: "responsibility-reference-denied", width: 900, height: 320)
    XCTAssertTrue(
      deniedText.contains("Only the Founder and current owner can read this responsibility"),
      deniedText)
    XCTAssertTrue(deniedText.contains("Retry lookup"), deniedText)
    XCTAssertFalse(deniedText.contains("Review field tests"), deniedText)
    XCTAssertFalse(
      deniedText.contains("Flag field tests that need independent review"), deniedText)
  }

  func testLatestOccurrenceResultRetainsMacLinksNavigatesOnClickAndEnforcesAccess()
    async throws
  {
    _ = NSApplication.shared
    let parentID = "task_99000000000000000000000000000001"
    let childID = "task_99000000000000000000000000000002"
    let allowedMessageID = "message_99000000000000000000000000000001"
    let deniedMessageID = "message_99000000000000000000000000000002"
    let transport = LatestOccurrenceFixtureCLI(
      parentID: parentID, childID: childID, allowedMessageID: allowedMessageID,
      deniedMessageID: deniedMessageID)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "LatestOccurrenceRender-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: transport)
    addTeardownBlock {
      _ = await model.shutdown()
      try? FileManager.default.removeItem(at: root)
    }

    await model.connect()
    model.section = .tasks
    model.selectedTaskID = parentID
    await model.load(ReadQuery(.task, id: parentID))
    await model.load(ReadQuery(.taskRecurrence, id: parentID))
    await model.load(ReadQuery(.taskOccurrences, id: parentID, limit: 10))
    await model.load(ReadQuery(.discussion, id: parentID))
    await model.load(ReadQuery(.runs, id: parentID))

    let frame = NSRect(x: 0, y: 0, width: 1000, height: 1800)
    let window = labelTestWindow(frame: frame, highResolution: false)
    let host = NSHostingView(
      rootView: TaskDetailContent(
        model: model, id: parentID, activityFilter: .constant(.all), actionsEnabled: false
      )
      .entityLinks(model: model) { model.openReference($0) }
      .background(Color.workspaceCanvas)
      .environment(\.colorScheme, .light)
      .environment(\.displayScale, window.backingScaleFactor))
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    for _ in 0..<40 {
      if await transport.count(ReadQuery(.task, id: childID)) > 0 { break }
      try await Task.sleep(for: .milliseconds(25))
      host.layoutSubtreeIfNeeded()
    }
    try await Task.sleep(for: .milliseconds(150))
    host.layoutSubtreeIfNeeded()

    // Rendering LatestOccurrenceResult loads the child task but never eagerly reads private messages.
    let childReads = await transport.count(ReadQuery(.task, id: childID))
    let allowedReadsBeforeClick = await transport.count(ReadQuery(.message, id: allowedMessageID))
    let deniedReadsBeforeClick = await transport.count(ReadQuery(.message, id: deniedMessageID))
    let mutationsBeforeClick = await transport.mutations()
    XCTAssertEqual(childReads, 1)
    XCTAssertEqual(allowedReadsBeforeClick, 0)
    XCTAssertEqual(deniedReadsBeforeClick, 0)
    XCTAssertEqual(mutationsBeforeClick, 0)
    XCTAssertTrue(model.proposals.isEmpty)

    let bitmap = try save(host, name: "task-latest-occurrence-links")
    let observations = try fastRecognizedObservations(in: bitmap)
    let renderedText = observations.map(\.text).joined(separator: " ")
    for expected in [
      "Latest occurrence", "Open task", "Delivered dated private report",
      "Open message 1", "Open message 2",
    ] {
      XCTAssertTrue(
        renderedText.contains(expected), "Missing '\(expected)' in: \(renderedText)")
    }

    let openTaskBox = try XCTUnwrap(
      findObservationBox("Open task", in: observations),
      "Could not locate 'Open task' in: \(observations.map(\.text))")
    let openMessage1Box = try XCTUnwrap(
      findObservationBox("Open message 1", in: observations),
      "Could not locate 'Open message 1' in: \(observations.map(\.text))")
    let openMessage2Box = try XCTUnwrap(
      findObservationBox("Open message 2", in: observations),
      "Could not locate 'Open message 2' in: \(observations.map(\.text))")

    // Verify retained macOS .buttonStyle(.link) blue link appearance on all LatestOccurrenceResult controls.
    for (label, box) in [
      ("Open task", openTaskBox),
      ("Open message 1", openMessage1Box),
      ("Open message 2", openMessage2Box),
    ] {
      let bluePixels = countLinkBluePixels(in: bitmap, visionBox: box)
      XCTAssertGreaterThan(
        bluePixels, 10, "\(label) should retain macOS link-blue glyph styling.")
    }

    let recurrenceStatus = try XCTUnwrap(
      model.resource(ReadQuery(.taskRecurrence, id: parentID)).value)
    let occurrence = try XCTUnwrap(
      LatestTaskOccurrence(parentID: parentID, status: recurrenceStatus))
    let childTask = model.resource(ReadQuery(.task, id: childID)).value
    let occurrenceResult = try XCTUnwrap(occurrence.result(from: childTask))
    XCTAssertEqual(occurrence.child.id, childID)
    XCTAssertEqual(
      occurrenceResult.messages.map(\.id), [allowedMessageID, deniedMessageID])

    // "Open task" action routes to exact child task without reading private messages.
    model.openReference(occurrence.child)
    XCTAssertEqual(model.section, .tasks)
    XCTAssertEqual(model.selectedTaskID, childID)
    XCTAssertEqual(model.taskTab, "Overview")
    let allowedAfterTaskClick = await transport.count(ReadQuery(.message, id: allowedMessageID))
    let deniedAfterTaskClick = await transport.count(ReadQuery(.message, id: deniedMessageID))
    XCTAssertEqual(allowedAfterTaskClick, 0)
    XCTAssertEqual(deniedAfterTaskClick, 0)

    // "Open message 1" action routes to exact message reference and loads only when opened.
    let allowedRef = occurrenceResult.messages[0]
    model.openReference(allowedRef)
    XCTAssertEqual(model.section, .reference)
    XCTAssertEqual(model.selectedReference, allowedRef)
    await model.load(allowedRef.query)
    let allowedAfterOpen = await transport.count(ReadQuery(.message, id: allowedMessageID))
    let deniedAfterFirstMessage = await transport.count(ReadQuery(.message, id: deniedMessageID))
    XCTAssertEqual(allowedAfterOpen, 1)
    XCTAssertEqual(deniedAfterFirstMessage, 0)
    let allowedRendered = try await renderFastText(
      EntityRecordContent(model: model, reference: allowedRef)
        .entityLinks(model: model) { model.openReference($0) },
      name: "occurrence-message-authorized", width: 900, height: 420)
    XCTAssertTrue(allowedRendered.contains("Authorized daily report body"), allowedRendered)

    // "Open message 2" action hits explicit sender/recipient permission boundary for non-parties.
    let deniedRef = occurrenceResult.messages[1]
    model.openReference(deniedRef)
    XCTAssertEqual(model.section, .reference)
    XCTAssertEqual(model.selectedReference, deniedRef)
    await model.load(deniedRef.query)
    let deniedAfterOpen = await transport.count(ReadQuery(.message, id: deniedMessageID))
    XCTAssertEqual(deniedAfterOpen, 1)
    let deniedRendered = try await renderFastText(
      EntityRecordContent(model: model, reference: deniedRef)
        .entityLinks(model: model) { model.openReference($0) },
      name: "occurrence-message-denied", width: 900, height: 320)
    XCTAssertTrue(
      deniedRendered.contains("Only the sender and recipient can read this message"),
      deniedRendered)
    XCTAssertTrue(deniedRendered.contains("Retry lookup"), deniedRendered)
    XCTAssertFalse(deniedRendered.contains("Restricted private message"), deniedRendered)

    // Single message reference uses singular "Open message" label and retains macOS link styling.
    await transport.setSingleMessageMode(true)
    await model.load(ReadQuery(.task, id: childID), fresh: true)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(120))
    host.layoutSubtreeIfNeeded()
    let singleBitmap = try save(host, name: "task-latest-occurrence-single-link")
    let singleObservations = try fastRecognizedObservations(in: singleBitmap)
    let singleMessageBox = try XCTUnwrap(
      findObservationBox("Open message", in: singleObservations),
      "Could not locate singular 'Open message' in: \(singleObservations.map(\.text))")
    XCTAssertNil(findObservationBox("Open message 1", in: singleObservations))
    let singleBluePixels = countLinkBluePixels(in: singleBitmap, visionBox: singleMessageBox)
    XCTAssertGreaterThan(
      singleBluePixels, 10, "Open message should retain macOS link-blue glyph styling.")
  }

  private struct RecognizedBox {
    let text: String
    let boundingBox: CGRect
  }

  private func fastRecognizedObservations(in bitmap: NSBitmapImageRep) throws -> [RecognizedBox] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
    return (request.results ?? []).compactMap { observation in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      return RecognizedBox(text: candidate.string, boundingBox: observation.boundingBox)
    }
  }

  private func findObservationBox(
    _ target: String, in observations: [RecognizedBox]
  ) -> CGRect? {
    if let exact = observations.first(where: {
      $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == target
    }) {
      return exact.boundingBox
    }
    return observations.first(where: { $0.text.contains(target) })?.boundingBox
  }

  private func renderFastText<Content: View>(
    _ content: Content, name: String, width: CGFloat, height: CGFloat
  ) async throws -> String {
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = labelTestWindow(frame: frame, highResolution: false)
    let host = NSHostingView(
      rootView: content.background(Color.workspaceCanvas).environment(\.colorScheme, .light)
        .environment(\.displayScale, window.backingScaleFactor))
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(120))
    host.layoutSubtreeIfNeeded()
    let bitmap = try save(host, name: name)
    return try fastRecognizedObservations(in: bitmap).map(\.text).joined(separator: " ")
  }

  private func countLinkBluePixels(
    in bitmap: NSBitmapImageRep, visionBox: CGRect
  ) -> Int {
    // Vision boundingBox uses bottom-left origin; NSBitmapImageRep.colorAt(x:y:) uses top-left origin.
    let minX = max(0, Int(floor(visionBox.minX * Double(bitmap.pixelsWide))) - 4)
    let maxX = min(bitmap.pixelsWide - 1, Int(ceil(visionBox.maxX * Double(bitmap.pixelsWide))) + 4)
    let minY = max(0, Int(floor((1.0 - visionBox.maxY) * Double(bitmap.pixelsHigh))) - 4)
    let maxY = min(
      bitmap.pixelsHigh - 1, Int(ceil((1.0 - visionBox.minY) * Double(bitmap.pixelsHigh))) + 4)
    guard minX <= maxX, minY <= maxY else { return 0 }
    var bluePixels = 0
    for x in minX...maxX {
      for y in minY...maxY {
        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
          color.blueComponent > 0.55,
          color.blueComponent - color.redComponent > 0.18
        {
          bluePixels += 1
        }
      }
    }
    return bluePixels
  }

  func
    testPinnedPublicationVersionRendersReadOnlyV1OnParentAndChildAfterRelaunchWhileOrdinaryLinksOpenV2AndErrorsNeverSubstituteHead()
    async throws
  {
    _ = NSApplication.shared
    let parentID = "task_88000000000000000000000000000001"
    let childID = "task_88000000000000000000000000000002"
    let brokenTaskID = "task_88000000000000000000000000000003"
    let pubID = "publication_88000000000000000000000000000001"
    let v1ID = "publication_version_88000000000000000000000000000001"
    let v2ID = "publication_version_88000000000000000000000000000002"
    let missingID = "publication_version_88000000000000000000000000000099"
    let deniedID = "publication_version_88000000000000000000000000000088"

    let transport = PinnedPublicationRenderCLI(
      parentID: parentID, childID: childID, brokenTaskID: brokenTaskID,
      pubID: pubID, v1ID: v1ID, v2ID: v2ID, missingID: missingID, deniedID: deniedID)
    let storeRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "PinnedPublicationRender-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: storeRoot) }

    // Initial launch: pin v1 on recurring parent, generate child, then publish v2.
    let initial = AppModel(
      preview: true, privateStore: PrivateStore(root: storeRoot), client: transport)
    await initial.connect()
    await initial.load(ReadQuery(.task, id: parentID))
    await transport.generateChildAndPublishV2()
    _ = await initial.shutdown()

    // Cold relaunch against the same PrivateStore after v2 is published.
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: storeRoot), client: transport)
    addTeardownBlock { _ = await model.shutdown() }
    await model.connect()
    for query in [
      ReadQuery(.task, id: parentID),
      ReadQuery(.taskRecurrence, id: parentID),
      ReadQuery(.taskOccurrences, id: parentID, limit: 10),
      ReadQuery(.discussion, id: parentID),
      ReadQuery(.runs, id: parentID),
      ReadQuery(.task, id: childID),
      ReadQuery(.discussion, id: childID),
      ReadQuery(.runs, id: childID),
    ] {
      await model.load(query)
    }

    let v1Ref = try XCTUnwrap(EntityReference(id: v1ID))
    let pubRef = try XCTUnwrap(EntityReference(id: pubID))
    let missingRef = try XCTUnwrap(EntityReference(id: missingID))
    let deniedRef = try XCTUnwrap(EntityReference(id: deniedID))

    // Render recurring parent TaskDetailContent: triggers loadReferences on pinned v1 only, not mutable head.
    let parentText = try await renderFastText(
      TaskDetailContent(
        model: model, id: parentID, activityFilter: .constant(.all), actionsEnabled: false
      ).entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-parent-task-detail", width: 1040, height: 1100)
    for _ in 0..<30 {
      if await transport.count(v1Ref.query) > 0 { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    let parentSettledText = try await renderFastText(
      TaskDetailContent(
        model: model, id: parentID, activityFilter: .constant(.all), actionsEnabled: false
      ).entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-parent-task-detail-settled", width: 1040, height: 1100)
    XCTAssertTrue(
      parentSettledText.contains("Pinned shared publications"),
      "Missing pinned section in: \(parentSettledText) / initial: \(parentText)")
    XCTAssertTrue(parentSettledText.contains("Approved Release Checklist"), parentSettledText)
    XCTAssertFalse(parentSettledText.contains("Unapproved Draft Heading"), parentSettledText)
    let pubHeadReadsFromPinOnly = await transport.count(pubRef.query)
    XCTAssertEqual(
      pubHeadReadsFromPinOnly, 0,
      "Pinned version link must not eagerly query mutable publication head.")

    // Render generated child TaskDetailContent (including ordinary @publication_... link in description and AX5).
    let childAX5Text = try await renderFastText(
      TaskDetailContent(
        model: model, id: childID, activityFilter: .constant(.all), actionsEnabled: false
      )
      .environment(\.dynamicTypeSize, .accessibility5)
      .entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-child-task-detail-ax5", width: 1040, height: 1800)
    for _ in 0..<30 {
      if await transport.count(pubRef.query) > 0 { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    let childSettledText = try await renderFastText(
      TaskDetailContent(
        model: model, id: childID, activityFilter: .constant(.all), actionsEnabled: false
      ).entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-child-task-detail-settled", width: 1040, height: 1100)
    XCTAssertTrue(childAX5Text.contains("Pinned shared publications"), childAX5Text)
    XCTAssertTrue(childSettledText.contains("Approved Release Checklist"), childSettledText)
    XCTAssertTrue(childSettledText.contains("Unapproved Draft Heading"), childSettledText)

    // Opening the pinned link from parent/child opens read-only v1, never v2.
    model.openReference(v1Ref)
    await model.load(v1Ref.query)
    let v1DetailText = try await renderFastText(
      EntityRecordContent(model: model, reference: v1Ref)
        .entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-v1-readonly-detail", width: 960, height: 640)
    for expected in [
      "Publication version", "Approved Release Checklist", "Read-only version",
      "Open current publication", "Approved Baseline Body V1",
    ] {
      XCTAssertTrue(
        v1DetailText.contains(expected), "Missing '\(expected)' in: \(v1DetailText)")
    }
    for forbidden in [
      "Unapproved Draft Heading", "Unapproved Draft Body V2", "Edit / archive", "New publication",
    ] {
      XCTAssertFalse(v1DetailText.contains(forbidden), v1DetailText)
    }

    // Opening the ordinary publication link opens mutable v2.
    model.openReference(pubRef)
    await model.load(pubRef.query)
    let v2DetailText = try await renderFastText(
      EntityRecordContent(model: model, reference: pubRef)
        .entityLinks(model: model) { model.openReference($0) },
      name: "ordinary-pub-v2-detail", width: 960, height: 640)
    for expected in ["Publication", "Unapproved Draft Heading", "Unapproved Draft Body V2"] {
      XCTAssertTrue(
        v2DetailText.contains(expected), "Missing '\(expected)' in: \(v2DetailText)")
    }
    XCTAssertFalse(v2DetailText.contains("Approved Baseline Body V1"), v2DetailText)

    // Missing and inaccessible versions render explicit errors and never substitute current v2 content.
    await model.load(missingRef.query)
    let missingText = try await renderFastText(
      EntityRecordContent(model: model, reference: missingRef)
        .entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-missing-error", width: 900, height: 340)
    XCTAssertTrue(missingText.contains("Publication version not found"), missingText)
    XCTAssertTrue(missingText.contains("Retry lookup"), missingText)
    XCTAssertFalse(missingText.contains("Unapproved Draft Body V2"), missingText)
    XCTAssertFalse(missingText.contains("Approved Baseline Body V1"), missingText)

    await model.load(deniedRef.query)
    let deniedText = try await renderFastText(
      EntityRecordContent(model: model, reference: deniedRef)
        .entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-denied-error", width: 900, height: 340)
    XCTAssertTrue(
      deniedText.contains("This publication version is not accessible"), deniedText)
    XCTAssertTrue(deniedText.contains("Retry lookup"), deniedText)
    XCTAssertFalse(deniedText.contains("Unapproved Draft Body V2"), deniedText)
    XCTAssertFalse(deniedText.contains("Approved Baseline Body V1"), deniedText)

    // Task detail with missing, inaccessible, or invalid pin version IDs displays explicit warnings.
    await model.load(ReadQuery(.task, id: brokenTaskID))
    await model.load(ReadQuery(.discussion, id: brokenTaskID))
    await model.load(ReadQuery(.runs, id: brokenTaskID))
    let brokenTaskText = try await renderFastText(
      TaskDetailContent(
        model: model, id: brokenTaskID, activityFilter: .constant(.all), actionsEnabled: false
      ).entityLinks(model: model) { model.openReference($0) },
      name: "pinned-pub-broken-pins-task-detail", width: 1040, height: 960)
    XCTAssertTrue(brokenTaskText.contains("Publication version unavailable"), brokenTaskText)
    XCTAssertTrue(
      brokenTaskText.contains("Pinned publication version ID is missing or invalid"),
      brokenTaskText)
    XCTAssertFalse(brokenTaskText.contains("Unapproved Draft Body V2"), brokenTaskText)
  }
}

private actor LatestOccurrenceFixtureCLI: AgentCLI {
  let parentID: String
  let childID: String
  let allowedMessageID: String
  let deniedMessageID: String
  private let preview = PreviewCLI(founder: true)
  private var counts: [ReadQuery: Int] = [:]
  private var mutationCalls = 0
  private var singleMessageMode = false

  init(
    parentID: String, childID: String, allowedMessageID: String, deniedMessageID: String
  ) {
    self.parentID = parentID
    self.childID = childID
    self.allowedMessageID = allowedMessageID
    self.deniedMessageID = deniedMessageID
  }

  func count(_ query: ReadQuery) -> Int { counts[query, default: 0] }
  func mutations() -> Int { mutationCalls }
  func setSingleMessageMode(_ enabled: Bool) { singleMessageMode = enabled }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    counts[query, default: 0] += 1
    let occurrence: JSONValue = .object([
      "id": .string("occurrence_20261226"),
      "status": .string("generated"),
      "period_key": .string("daily:2026-12-26"),
      "parent_id": .string(parentID),
      "child_task_id": .string(childID),
      "generated_at": .integer(1_798_297_200),
    ])
    if query == ReadQuery(.task, id: parentID) {
      return CLIResponse(
        data: .object([
          "id": .string(parentID),
          "project_id": .string(PreviewIDs.project),
          "title": .string("Daily operations check"),
          "description": .string("Recurring operations check."),
          "acceptance_criteria": .string("Deliver one concise report."),
          "status": .string("todo"),
          "repetitive": .bool(true),
          "assignee_id": .string(PreviewIDs.atlas),
          "priority": .integer(2),
          "importance": .integer(2),
          "revision": .integer(1),
          "spec_generation": .integer(1),
          "result_generation": .integer(0),
        ]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.taskRecurrence, id: parentID) {
      return CLIResponse(
        data: .object([
          "task_id": .string(parentID),
          "rule": .object([
            "cadence": .string("daily"),
            "interval": .integer(1),
            "timezone": .string("America/Los_Angeles"),
            "hour": .integer(7),
            "minute": .integer(0),
            "missed_policy": .string("skip"),
            "inherit_readiness": .bool(true),
          ]),
          "last_occurrence": occurrence,
        ]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.taskOccurrences, id: parentID, limit: 10) {
      return CLIResponse(
        data: .object(["items": .array([occurrence])]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.discussion, id: parentID) {
      return CLIResponse(
        data: .object(["items": .array([])]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.runs, id: parentID) {
      return CLIResponse(data: .array([]), operationID: nil, warnings: [])
    }
    if query == ReadQuery(.task, id: childID) {
      return CLIResponse(
        data: .object([
          "id": .string(childID),
          "parent_id": .string(parentID),
          "project_id": .string(PreviewIDs.project),
          "occurrence_id": .string("occurrence_20261226"),
          "occurrence_period_key": .string("daily:2026-12-26"),
          "title": .string("Daily operations check (2026-12-26)"),
          "status": .string("done"),
          "result": .object([
            "summary": .string("Delivered dated private report."),
            "evidence": .array([
              .string(
                singleMessageMode
                  ? "Report receipt: \(allowedMessageID)."
                  : "Report receipt: \(allowedMessageID) and restricted \(deniedMessageID).")
            ]),
          ]),
        ]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.message, id: allowedMessageID) {
      return CLIResponse(
        data: .object([
          "id": .string(allowedMessageID),
          "sender_id": .string(PreviewIDs.atlas),
          "recipient_id": .string(PreviewIDs.mira),
          "kind": .string("direct"),
          "subject": .string("Daily operations report"),
          "body": .string("Authorized daily report body."),
          "state": .string("pending"),
          "created_at": .integer(1_798_297_260),
        ]),
        operationID: nil, warnings: [])
    }
    if query == ReadQuery(.message, id: deniedMessageID) {
      throw CLIFailure(
        code: "permission-denied",
        message: "Only the sender and recipient can read this message.")
    }
    return try await preview.query(query)
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    mutationCalls += 1
    return try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }

  func close() async { await preview.close() }
}

private actor PinnedPublicationRenderCLI: AgentCLI {
  let parentID: String
  let childID: String
  let brokenTaskID: String
  let pubID: String
  let v1ID: String
  let v2ID: String
  let missingID: String
  let deniedID: String
  private let preview = PreviewCLI(founder: true)
  private var v2Published = false
  private var childGenerated = false
  private var counts: [ReadQuery: Int] = [:]

  init(
    parentID: String, childID: String, brokenTaskID: String,
    pubID: String, v1ID: String, v2ID: String, missingID: String, deniedID: String
  ) {
    self.parentID = parentID
    self.childID = childID
    self.brokenTaskID = brokenTaskID
    self.pubID = pubID
    self.v1ID = v1ID
    self.v2ID = v2ID
    self.missingID = missingID
    self.deniedID = deniedID
  }

  func generateChildAndPublishV2() {
    childGenerated = true
    v2Published = true
  }

  func count(_ query: ReadQuery) -> Int { counts[query, default: 0] }

  private var v1Publication: JSONValue {
    .object([
      "id": .string(pubID),
      "version_id": .string(v1ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Approved Release Checklist"),
      "body": .string("Approved Baseline Body V1"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(1),
    ])
  }

  private var v2Publication: JSONValue {
    .object([
      "id": .string(pubID),
      "version_id": .string(v2ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Unapproved Draft Heading"),
      "body": .string("Unapproved Draft Body V2"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(2),
    ])
  }

  private var v1Pin: JSONValue {
    .object([
      "publication_id": .string(pubID),
      "version_id": .string(v1ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Approved Release Checklist"),
      "revision": .integer(1),
    ])
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    counts[query, default: 0] += 1
    let currentHead = v2Published ? v2Publication : v1Publication
    let occurrence: JSONValue = .object([
      "id": .string("occurrence_88000000000000000000000000000001"),
      "parent_task_id": .string(parentID),
      "child_task_id": .string(childID),
      "period_key": .string("daily:2027-01-01"),
      "generated_at": .integer(1_798_828_000),
      "scheduling_lag_seconds": .integer(1),
      "busy_deferred_seconds": .integer(0),
    ])
    switch query {
    case ReadQuery(.task, id: parentID):
      return CLIResponse(
        data: .object([
          "id": .string(parentID),
          "project_id": .string(PreviewIDs.project),
          "title": .string("Recurring release verification template"),
          "description": .string("Follow the pinned immutable checklist version."),
          "acceptance_criteria": .string("Verify every step against pinned v1."),
          "status": .string("todo"),
          "assignee_id": .string(PreviewIDs.mira),
          "repetitive": .bool(true),
          "priority": .integer(2),
          "importance": .integer(2),
          "revision": .integer(2),
          "spec_generation": .integer(1),
          "result_generation": .integer(0),
          "publication_pins": .array([v1Pin]),
        ]),
        operationID: nil, warnings: [])
    case ReadQuery(.taskRecurrence, id: parentID):
      return CLIResponse(
        data: .object([
          "task_id": .string(parentID),
          "configured": .bool(true),
          "eligible": .bool(true),
          "total_generated": .integer(childGenerated ? 1 : 0),
          "schedule_revision": .integer(1),
          "rule": .object([
            "cadence": .string("daily"),
            "interval": .integer(1),
            "timezone": .string("America/Los_Angeles"),
            "hour": .integer(9),
            "minute": .integer(0),
            "missed_policy": .string("skip"),
            "inherit_readiness": .bool(true),
          ]),
          "last_occurrence": childGenerated ? occurrence : .null,
        ]),
        operationID: nil, warnings: [])
    case ReadQuery(.taskOccurrences, id: parentID, limit: 10):
      return CLIResponse(
        data: .object(["items": .array(childGenerated ? [occurrence] : [])]),
        operationID: nil, warnings: [])
    case ReadQuery(.task, id: childID):
      return CLIResponse(
        data: .object([
          "id": .string(childID),
          "parent_id": .string(parentID),
          "project_id": .string(PreviewIDs.project),
          "title": .string("Recurring release verification (2027-01-01)"),
          "description": .string("Compare pinned baseline against live draft @\(pubID)."),
          "acceptance_criteria": .string("Pinned v1 opens read-only v1; ordinary link opens v2."),
          "status": .string("todo"),
          "assignee_id": .string(PreviewIDs.mira),
          "repetitive": .bool(false),
          "priority": .integer(2),
          "importance": .integer(2),
          "revision": .integer(1),
          "spec_generation": .integer(1),
          "result_generation": .integer(0),
          "publication_pins": .array([v1Pin]),
        ]),
        operationID: nil, warnings: [])
    case ReadQuery(.task, id: brokenTaskID):
      return CLIResponse(
        data: .object([
          "id": .string(brokenTaskID),
          "project_id": .string(PreviewIDs.project),
          "title": .string("Task with missing and invalid publication pins"),
          "description": .string("Verify missing or malformed pins never open current head."),
          "acceptance_criteria": .string("Show explicit error."),
          "status": .string("todo"),
          "assignee_id": .string(PreviewIDs.mira),
          "repetitive": .bool(false),
          "priority": .integer(2),
          "importance": .integer(2),
          "revision": .integer(1),
          "publication_pins": .array([
            .object([
              "publication_id": .string(pubID),
              "version_id": .string(missingID),
              "kind": .string("skill"),
              "title": .string("Missing Checklist Snapshot"),
              "revision": .integer(1),
            ]),
            .object([
              "publication_id": .string(pubID),
              "version_id": .string(pubID),
              "kind": .string("skill"),
              "title": .string("Malformed Mutable ID Pin"),
              "revision": .integer(1),
            ]),
          ]),
        ]),
        operationID: nil, warnings: [])
    case ReadQuery(.discussion, id: parentID),
      ReadQuery(.discussion, id: childID),
      ReadQuery(.discussion, id: brokenTaskID):
      return CLIResponse(data: .object(["items": .array([])]), operationID: nil, warnings: [])
    case ReadQuery(.runs, id: parentID),
      ReadQuery(.runs, id: childID),
      ReadQuery(.runs, id: brokenTaskID):
      return CLIResponse(data: .array([]), operationID: nil, warnings: [])
    case ReadQuery(.publication, id: pubID):
      return CLIResponse(data: currentHead, operationID: nil, warnings: [])
    case ReadQuery(.publicationVersion, id: v1ID):
      return CLIResponse(
        data: .object([
          "id": .string(v1ID), "publication_id": .string(pubID), "publication": v1Publication,
        ]),
        operationID: nil, warnings: [])
    case ReadQuery(.publicationVersion, id: missingID):
      throw CLIFailure(code: "not-found", message: "Publication version not found.")
    case ReadQuery(.publicationVersion, id: deniedID):
      throw CLIFailure(
        code: "permission-denied",
        message: "This publication version is not accessible to the connected identity.")
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
}
