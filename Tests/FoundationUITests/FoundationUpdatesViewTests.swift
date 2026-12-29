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
    _ = NSApplication.shared
    let controller = NSHostingController(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: -18000, y: -18000, width: 586, height: 596),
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
    XCTAssertEqual(image.pixelsHigh, 1192)
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_UPDATE_PREVIEW"] {
      let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: path))
    }
    model.disconnect()
    XCTAssertNil(model.updates)
  }
}
