import FoundationCore
import SwiftUI
import XCTest

@testable import FoundationUI

@MainActor final class FoundationUpdatesViewTests: XCTestCase {
  func testFounderViewShowsServerAndAggregateWorkersButPreviewCannotInstall() async throws {
    let model = AppModel(preview: true)
    await model.connect()
    let updates = try XCTUnwrap(model.updates)
    updates.refresh()
    XCTAssertEqual(updates.targets.map(\.name), ["Foundation", "Founder"])
    XCTAssertEqual(updates.fleetStatus?.total, 4)
    XCTAssertEqual(updates.fleetStatus?.manual, 1)
    XCTAssertNil(updates.fleetObservationID)
    XCTAssertFalse(model.mayUpdateFoundation)
    let view = FoundationUpdatesSheet(model: model, updates: updates)
    XCTAssertEqual(view.actionTitle, "Update Foundation")
    XCTAssertEqual(view.subtitle, "Foundation 0.3.95 is available")
    XCTAssertEqual(view.installationTitle, "Installation")
    XCTAssertFalse(updates.showingAgentProgress)
    try await render(view, height: 496, suffix: "")
    updates.showAgentProgress(true)
    XCTAssertTrue(updates.showingAgentProgress)
    XCTAssertNil(updates.fleetObservationID)
    try await render(view, height: 568, suffix: "-progress")
    model.disconnect()
    XCTAssertNil(model.updates)
  }

  private func render(_ view: FoundationUpdatesSheet, height: CGFloat, suffix: String) async throws
  {
    XCTAssertEqual(view.sheetHeight, height)
    _ = NSApplication.shared
    let controller = NSHostingController(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: -18000, y: -18000, width: 586, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }
    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    let image = try captureRetinaBitmap(controller.view)
    XCTAssertEqual(image.pixelsWide, 1172)
    XCTAssertEqual(image.pixelsHigh, Int(height * 2))
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_UPDATE_PREVIEW"] {
      let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      let url = URL(fileURLWithPath: path)
      let name = url.deletingPathExtension().lastPathComponent + suffix + ".png"
      try data.write(to: url.deletingLastPathComponent().appendingPathComponent(name))
    }
  }
}
