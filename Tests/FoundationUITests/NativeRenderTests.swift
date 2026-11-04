import AppKit
import Foundation
import FoundationCore
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationUI

@MainActor
final class NativeRenderTests: XCTestCase {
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

  func testNativeEmptyAndErrorScreensDoNotConfuseFailureWithEmptyData() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationStateRender-\(UUID().uuidString)")
    defer {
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
    XCTAssertTrue(empty.contains("No loaded tasks match these filters"), empty)
    XCTAssertTrue(empty.contains("Choose a task"), empty)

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
    model.section = .inbox
    let id = "message_00000000000000000000000000000000"
    model.selectedMessageID = id
    await model.load(ReadQuery(.message, id: id))
    await model.load(ReadQuery(.threadPage, id: id))
    let actual = try await render(
      WorkspaceView(model: model).environment(\.scenePhase, .active),
      name: "conversation-error", width: 1440, height: 960)
    XCTAssertTrue(actual.contains("Conversation"), actual)
    XCTAssertFalse(actual.contains("Unassigned"), actual)
    XCTAssertFalse(actual.contains("Displayed incoming messages"), actual)
    XCTAssertEqual(
      actual.components(separatedBy: "fictional preview item was not found").count - 1, 1, actual)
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
    let host = NSHostingView(
      rootView: content.background(Color.workspaceCanvas).environment(\.colorScheme, .light))
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    try save(host, name: name)
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: " ")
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

  private func save<V: View>(_ host: NSHostingView<V>, name: String) throws {
    host.layoutSubtreeIfNeeded()
    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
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
    XCTAssertGreaterThan(bytes.count, 10_000, "The \(name) native screen must render real content.")
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"] {
      let output = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
      try bytes.write(to: output.appendingPathComponent("\(name).png"))
    }
  }

  func testNativeMessageContentAcknowledgesVisibleIncomingMessagesOnly() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationReadRender-\(UUID().uuidString)")
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root))
    model.setVisible(true)
    await model.connect()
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
    model.selectedMessageID = model.resource(ReadQuery(.inbox)).items.first?.id
    model.selectedAgentID = PreviewIDs.atlas
    model.selectedProjectID = PreviewIDs.project
    for query in [
      ReadQuery(.task, id: PreviewIDs.task), ReadQuery(.agents),
      ReadQuery(.agent, id: PreviewIDs.atlas),
      ReadQuery(.project, id: PreviewIDs.project), ReadQuery(.knowledge), ReadQuery(.preferences),
    ] {
      await model.load(query)
    }
    if let message = model.selectedMessageID {
      await model.load(ReadQuery(.message, id: message))
      await model.load(ReadQuery(.thread, id: message))
    }
    let output = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    if let output {
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }
    for section in [
      WorkspaceSection.overview, .tasks, .inbox, .notes, .files, .publications, .agents, .projects,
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
      XCTAssertGreaterThan(
        bytes.count, 10_000, "The \(section.title) native view should render real content.")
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
}
