import AppKit
import Foundation
import FoundationCore
import SwiftUI
import XCTest

@testable import FoundationUI

@MainActor
final class NativeRenderTests: XCTestCase {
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
