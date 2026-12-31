import FoundationCore
import SwiftUI
import XCTest

@testable import FoundationUI

@MainActor
final class FoundationHistoryViewTests: XCTestCase {
  func testCompareRangeIncludesUnpublishedChanges() throws {
    let notes = ["published", "unpublished"]
    let entries = notes.enumerated().map { index, status in
      JSONValue.object([
        "version": .string("0.3.\(98 - index)"), "summary": .string("Change \(index)"),
        "status": .string(status),
      ])
    }
    let raw = JSONValue.object([
      "from": .string("0.3.96"), "to": .string("0.3.98"), "summary": .string("History"),
      "entries": .array(entries), "total": .integer(2), "view": .string("releases"),
      "earliest": .string("0.1.0"), "latest": .string("0.3.99"), "partial": .bool(false),
    ])
    try ReadQuery(.serverHistory, start: "0.3.96", end: "0.3.98").validate(raw)
    let report = try FoundationVersionHistory(data: raw)
    XCTAssertEqual(report.entries.map(\.version), ["0.3.98", "0.3.97"])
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
    for _ in 0..<100 {
      if !(await model.savedHistory()).isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let pages = await model.savedHistory()
    XCTAssertEqual(pages.first?.report.view, .releases)
    XCTAssertEqual(pages.first?.report.entries.map(\.version), ["0.3.95", "0.3.94", "0.3.93"])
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
