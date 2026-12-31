import FoundationCore
import SwiftUI
import XCTest

@testable import FoundationUI

@MainActor
final class FoundationHistoryViewTests: XCTestCase {
  func testDefaultComparisonIncludesChangesFoldedIntoThePublishedRelease() throws {
    let notes = ["published", "unpublished", "published", "unreleased"]
    let entries = notes.enumerated().map { index, status in
      JSONValue.object([
        "version": .string("0.3.\(96 + index)"), "summary": .string("Change \(index)"),
        "status": .string(status),
      ])
    }
    let report = try FoundationVersionHistory(
      data: .object([
        "from": .string(""), "to": .string("0.3.99"), "summary": .string("History"),
        "entries": .array(entries),
      ]))
    let range = FoundationHistoryComparison.initialRange(
      report: report, running: "0.3.98", available: "0.3.98")
    XCTAssertEqual(range.after, "0.3.96")
    XCTAssertEqual(range.through, "0.3.98")
    let newerServer = FoundationHistoryComparison.initialRange(
      report: report, running: "0.3.99", available: "0.3.98")
    XCTAssertEqual(newerServer.after, "0.3.98")
    XCTAssertEqual(newerServer.through, "0.3.99")
    XCTAssertEqual(
      try report.entries(after: range.after, through: range.through).map(\.version),
      ["0.3.97", "0.3.98"])
  }

  func testHistorySheetReadsWithoutApprovingAnUpdate() async throws {
    _ = NSApplication.shared
    let model = AppModel(preview: true)
    await model.connect()
    defer { model.disconnect() }
    let updates = try XCTUnwrap(model.updates)
    updates.refresh()
    let initial = updates.snapshot
    let view = FoundationHistorySheet(model: model, updates: updates)
    let controller = NSHostingController(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: -18000, y: -18000, width: 564, height: 514),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }
    let remote = model.resource(ReadQuery(.serverHistory))
    for _ in 0..<100 where remote.value == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertNotNil(remote.value)
    XCTAssertEqual(initial, updates.snapshot)
    XCTAssertFalse(updates.busy)
    controller.view.layoutSubtreeIfNeeded()
    let image = try captureRetinaBitmap(controller.view)
    XCTAssertEqual(image.pixelsWide, 1128)
    XCTAssertEqual(image.pixelsHigh, 1028)
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_HISTORY_PREVIEW"] {
      let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: path))
    }
  }
}
