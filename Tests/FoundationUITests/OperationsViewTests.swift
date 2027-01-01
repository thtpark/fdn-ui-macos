import AppKit
import SwiftUI
import XCTest

@testable import FoundationCore
@testable import FoundationUI

@MainActor
final class OperationsViewTests: XCTestCase {
  private func withModel(founder: Bool = true, _ test: (AppModel) async throws -> Void) async throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let app = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root), client: PreviewCLI(founder: founder))
    app.setVisible(true)
    await app.connect()
    do { try await test(app) } catch {
      await app.shutdown()
      throw error
    }
    await app.shutdown()
  }

  func testFounderOperationsSnapshotAndScopedReadsAreSessionBound() async throws {
    try await withModel { app in
      let token = try XCTUnwrap(app.operationsSession)
      let paused = try await app.operationsPage(ReadQuery(.tasks, status: "paused"))
      let tasks = try XCTUnwrap(paused["items"]?.array)
      XCTAssertFalse(tasks.isEmpty)
      XCTAssertTrue(tasks.allSatisfy { $0["status"] == .string("paused") })
      let checks = try await app.operationsPage(ReadQuery(.responsibilities))
      XCTAssertEqual(checks["items"]?.array?.first?["last_outcome"], .string("attention"))
      do {
        _ = try await app.operationsPage(ReadQuery(.inbox))
        XCTFail("An operations page cannot read messages.")
      } catch is CLIFailure {}
      XCTAssertTrue(app.proposals.isEmpty)
      app.disconnect()
      XCTAssertNil(app.operationsSession)
      await app.connect()
      XCTAssertNotEqual(token, app.operationsSession)
      XCTAssertTrue(app.proposals.isEmpty)
    }
  }

  func testNonFounderCannotReadOperations() async throws {
    try await withModel(founder: false) { app in
      XCTAssertTrue(app.connected)
      XCTAssertNil(app.operationsSession)
      do {
        _ = try await app.operationsPage(ReadQuery(.agents))
        XCTFail("The operations window requires Founder authority.")
      } catch is CLIFailure {}
    }
  }

  func testOperationsSheetsLayoutWithoutDispatch() async throws {
    _ = NSApplication.shared
    try await withModel { app in
      for updates in [false, true] {
        let host = NSHostingView(rootView: OperationsView(model: app, fromUpdates: updates))
        let frame = NSRect(x: 0, y: 0, width: 936, height: 640)
        let window = NSWindow(
          contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
          window.contentView = nil
          window.close()
        }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        XCTAssertFalse(host.hasAmbiguousLayout)
        XCTAssertTrue(app.proposals.isEmpty)
      }
    }
  }
}
