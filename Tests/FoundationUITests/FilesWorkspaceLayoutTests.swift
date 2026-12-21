import AppKit
import CryptoKit
import Foundation
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationCore
@testable import FoundationUI

private actor FilesLayoutFixtureCLI: AgentCLI {
  static let noteFileID = "file_15000000000000000000000000000001"
  static let bundleFileID = "file_40a2bbd387718e089000000000000002"
  static let diagramFileID = "file_15000000000000000000000000000003"
  static let keyFileID = "file_15000000000000000000000000000004"

  private let preview = PreviewCLI(founder: true, currentTaskID: nil)
  private var files: [JSONValue]
  private(set) var recordedMutations: [Mutation] = []

  init(now: Int64 = 1_797_832_320) {
    self.files = [
      .object([
        "id": .string(Self.noteFileID),
        "name": .string("pass15-secondary-note.md"),
        "media_type": .string("text/markdown"),
        "size": .integer(110),
        "sha256": .string(String(repeating: "b", count: 64)),
        "owner_id": .string(PreviewIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(2),
        "created_at": .integer(now - 60),
        "finalized_at": .integer(now - 58),
        "published_at": .integer(now - 55),
      ]),
      .object([
        "id": .string(Self.bundleFileID),
        "name": .string("pass15-macos-multichunk-bundle.bin"),
        "media_type": .string("application/octet-stream"),
        "size": .integer(600_000),
        "sha256": .string("2776698287b6" + String(repeating: "c", count: 52)),
        "owner_id": .string(PreviewIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(2),
        "created_at": .integer(now - 120),
        "finalized_at": .integer(now - 115),
        "published_at": .integer(now - 110),
      ]),
      .object([
        "id": .string(Self.diagramFileID),
        "name": .string("architecture-overview.png"),
        "media_type": .string("image/png"),
        "size": .integer(48_200),
        "sha256": .string(String(repeating: "d", count: 64)),
        "owner_id": .string(PreviewIDs.atlas),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(now - 240),
        "finalized_at": .integer(now - 235),
        "published_at": .integer(now - 230),
      ]),
      .object([
        "id": .string(Self.keyFileID),
        "name": .string("staging-verification.pub"),
        "media_type": .string("text/plain"),
        "size": .integer(96),
        "sha256": .string(String(repeating: "e", count: 64)),
        "owner_id": .string(PreviewIDs.mira),
        "transfer_to": .string(PreviewIDs.atlas),
        "state": .string("ready"),
        "team_readable": .bool(false),
        "revision": .integer(1),
        "created_at": .integer(now - 360),
        "finalized_at": .integer(now - 355),
      ]),
    ]
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .files:
      if query.archived {
        return CLIResponse(data: .object(["items": .array([])]), operationID: nil, warnings: [])
      }
      return CLIResponse(data: .object(["items": .array(files)]), operationID: nil, warnings: [])
    case .file:
      if let found = files.first(where: { $0.id == query.id }) {
        return CLIResponse(data: found, operationID: nil, warnings: [])
      }
      throw CLIFailure(code: "not-found", message: "Fixture file not found.")
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    recordedMutations.append(mutation)
    if mutation.kind == .filePutChunk {
      let chunkLen =
        mutation.body["data"]?.string.flatMap { Data(base64Encoded: $0)?.count } ?? 262_144
      let nextOffset = (mutation.body["offset"]?.integer ?? 0) + Int64(chunkLen)
      return CLIResponse(
        data: .object([
          "file_id": .string(mutation.target),
          "uploaded_bytes": .integer(nextOffset),
        ]),
        operationID: operationID,
        warnings: []
      )
    }
    if mutation.kind == .fileFinalize {
      let payload = Data(repeating: 0x5A, count: 524_288)
      let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
      let completed: JSONValue = .object([
        "id": .string(mutation.target),
        "name": .string("recovered-fixture.bin"),
        "media_type": .string("application/octet-stream"),
        "size": .integer(Int64(payload.count)),
        "sha256": .string(sha),
        "owner_id": .string(PreviewIDs.mira),
        "state": .string("ready"),
        "uploaded_bytes": .integer(Int64(payload.count)),
        "team_readable": .bool(false),
        "revision": .integer(1),
        "created_at": .integer(1_797_832_400),
        "finalized_at": .integer(1_797_832_401),
      ])
      files.insert(completed, at: 0)
      return CLIResponse(data: completed, operationID: operationID, warnings: [])
    }
    return try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    let forwarded = queries.filter { $0.kind != .files && $0.kind != .file }
    try await preview.setSubscriptions(forwarded)
  }

  func close() async {
    await preview.close()
  }
}

@MainActor
final class FilesWorkspaceLayoutTests: XCTestCase {
  func testLibraryAndFilesLayoutMetricsAdaptWithoutExceedingAvailableWidth() {
    for rawWidth in stride(from: CGFloat(320), through: 1800, by: 37) {
      let library = LibraryLayoutMetrics(totalWidth: rawWidth)
      let libDivider: CGFloat = library.sidebarWidth > 0 ? 1 : 0
      XCTAssertEqual(
        library.sidebarWidth + libDivider + library.detailWidth,
        rawWidth,
        accuracy: 0.001
      )

      for showFolders in [true, false] {
        for showInspector in [true, false] {
          for preferred in [FilesSidePane.folders, .inspector] {
            let files = FilesLayoutMetrics(
              totalWidth: library.detailWidth,
              showFolders: showFolders,
              showInspector: showInspector,
              preferredCompactPane: preferred
            )
            let dividers: CGFloat =
              (files.showingFolders ? 1 : 0) + (files.showingInspector ? 1 : 0)
            XCTAssertEqual(
              files.foldersWidth + files.browserWidth + files.inspectorWidth + dividers,
              library.detailWidth,
              accuracy: 0.001
            )
          }
        }
      }
    }

    // At 1280x860, detail width after outer 215pt sidebar is ~1064pt.
    let lib1280 = LibraryLayoutMetrics(totalWidth: 1064)
    XCTAssertEqual(lib1280.sidebarWidth, 188)
    XCTAssertEqual(lib1280.detailWidth, 875)
    let files1280 = FilesLayoutMetrics(
      totalWidth: lib1280.detailWidth,
      showFolders: true,
      showInspector: true,
      preferredCompactPane: .inspector
    )
    XCTAssertTrue(files1280.showingFolders)
    XCTAssertTrue(files1280.showingInspector)
    XCTAssertGreaterThanOrEqual(files1280.browserWidth, 440)
    XCTAssertTrue(files1280.usesTwoRowToolbar(hasSelection: true))
    XCTAssertEqual(files1280.listDensity, .compact)

    // In narrow single-side-pane mode (<760pt Files width), switching and hiding panes never pops
    // open the suppressed pane unexpectedly.
    var folders = true
    var inspector = true
    var preferred: FilesSidePane = .inspector
    let compactInitial = FilesLayoutMetrics(
      totalWidth: 609,
      showFolders: folders,
      showInspector: inspector,
      preferredCompactPane: preferred
    )
    XCTAssertFalse(compactInitial.allowsDualSidePanes)
    XCTAssertFalse(compactInitial.showingFolders)
    XCTAssertTrue(compactInitial.showingInspector)

    compactInitial.toggledFolders(
      showFolders: &folders, showInspector: &inspector, preferredCompactPane: &preferred)
    let compactFolders = FilesLayoutMetrics(
      totalWidth: 609,
      showFolders: folders,
      showInspector: inspector,
      preferredCompactPane: preferred
    )
    XCTAssertTrue(compactFolders.showingFolders)
    XCTAssertFalse(compactFolders.showingInspector)

    compactFolders.toggledFolders(
      showFolders: &folders, showInspector: &inspector, preferredCompactPane: &preferred)
    let compactHidden = FilesLayoutMetrics(
      totalWidth: 609,
      showFolders: folders,
      showInspector: inspector,
      preferredCompactPane: preferred
    )
    XCTAssertFalse(compactHidden.showingFolders)
    XCTAssertFalse(compactHidden.showingInspector)
  }

  func
    testNativeFilesWorkspaceRendersIconAndListModesAt1280x860AndWiderSizeWithoutOverlapOrClipping()
    async throws
  {
    _ = NSApplication.shared
    let savedMode = UserDefaults.standard.string(forKey: "foundation.files.viewMode")
    let savedFolders = UserDefaults.standard.object(forKey: "foundation.files.showFolders")
    let savedInspector = UserDefaults.standard.object(forKey: "foundation.files.showInspector")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FilesLayoutRender-\(UUID().uuidString)")
    defer {
      restoreDefault(savedMode, forKey: "foundation.files.viewMode")
      restoreDefault(savedFolders, forKey: "foundation.files.showFolders")
      restoreDefault(savedInspector, forKey: "foundation.files.showInspector")
      try? FileManager.default.removeItem(at: root)
    }

    let store = PrivateStore(root: root)
    let settings = ConnectionSettings(executable: "/disposable-cli", configuration: "/disposable")
    let cli = FilesLayoutFixtureCLI()
    let model = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    XCTAssertTrue(model.manualAvailable)

    let binding = try XCTUnwrap(model.binding)
    let interrupted = FileTransferJournal(
      id: "ui_15000000-0000-4000-8000-000000000001",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object(["name": .string("pass15-macos-multichunk-bundle.bin")]),
      offset: 262_144,
      complete: false,
      failure: "unavailable: Simulated Pass 15 chunk-1 upload interruption at offset 262144"
    )
    try await store.saveTransfer(interrupted)
    try await model.refreshTransfers()
    model.notice =
      "CLI accepted the action (ui_4ce92618-c09f-4121-a154-b9ec86be9208). This is not proof of external completion."

    UserDefaults.standard.set(
      SharedFileViewMode.icons.rawValue, forKey: "foundation.files.viewMode")
    UserDefaults.standard.set(true, forKey: "foundation.files.showFolders")
    UserDefaults.standard.set(true, forKey: "foundation.files.showInspector")
    model.section = .files
    model.selectedFileID = FilesLayoutFixtureCLI.bundleFileID
    await model.load(ReadQuery(.files))
    await model.load(ReadQuery(.file, id: FilesLayoutFixtureCLI.bundleFileID))

    let (window, controller) = makeHostWindow(model: model, width: 1280, height: 860)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }

    struct CaptureCase {
      let name: String
      let width: CGFloat
      let height: CGFloat
      let mode: SharedFileViewMode
      let showFolders: Bool
      let showInspector: Bool
    }

    let cases: [CaptureCase] = [
      CaptureCase(
        name: "files-1280x860-icons-inspector-on",
        width: 1280, height: 860, mode: .icons, showFolders: true, showInspector: true),
      CaptureCase(
        name: "files-1280x860-icons-inspector-off",
        width: 1280, height: 860, mode: .icons, showFolders: true, showInspector: false),
      CaptureCase(
        name: "files-1280x860-list-inspector-on",
        width: 1280, height: 860, mode: .list, showFolders: true, showInspector: true),
      CaptureCase(
        name: "files-1280x860-list-inspector-off",
        width: 1280, height: 860, mode: .list, showFolders: true, showInspector: false),
      CaptureCase(
        name: "files-1440x960-icons-inspector-on",
        width: 1440, height: 960, mode: .icons, showFolders: true, showInspector: true),
      CaptureCase(
        name: "files-1440x960-icons-inspector-off",
        width: 1440, height: 960, mode: .icons, showFolders: true, showInspector: false),
      CaptureCase(
        name: "files-1440x960-list-inspector-on",
        width: 1440, height: 960, mode: .list, showFolders: true, showInspector: true),
      CaptureCase(
        name: "files-1440x960-list-inspector-off",
        width: 1440, height: 960, mode: .list, showFolders: true, showInspector: false),
    ]

    for item in cases {
      UserDefaults.standard.set(item.mode.rawValue, forKey: "foundation.files.viewMode")
      UserDefaults.standard.set(item.showFolders, forKey: "foundation.files.showFolders")
      UserDefaults.standard.set(item.showInspector, forKey: "foundation.files.showInspector")
      resizeWindow(window, controller: controller, width: item.width, height: item.height)
      try await settle(controller, milliseconds: 320)

      XCTAssertEqual(
        model.selectedFileID,
        FilesLayoutFixtureCLI.bundleFileID,
        "Selection must persist across \(item.name)"
      )

      let bitmap = try captureAndSave(controller.view, name: item.name)
      XCTAssertEqual(bitmap.pixelsWide, Int(item.width * 2))
      XCTAssertEqual(bitmap.pixelsHigh, Int(item.height * 2))

      let detailFrame = try detailColumnRect(in: controller.view, totalWidth: item.width)
      let libMetrics = LibraryLayoutMetrics(totalWidth: detailFrame.width)
      let filesMetrics = FilesLayoutMetrics(
        totalWidth: libMetrics.detailWidth,
        showFolders: item.showFolders,
        showInspector: item.showInspector,
        preferredCompactPane: .inspector
      )

      let libraryMinX = detailFrame.minX
      let libraryMaxX = libraryMinX + libMetrics.sidebarWidth
      let filesMinX = libraryMaxX + (libMetrics.sidebarWidth > 0 ? 1 : 0)
      let foldersMaxX = filesMinX + filesMetrics.foldersWidth
      let browserMinX = foldersMaxX + (filesMetrics.showingFolders ? 1 : 0)
      let browserMaxX = browserMinX + filesMetrics.browserWidth
      let inspectorMinX = browserMaxX + (filesMetrics.showingInspector ? 1 : 0)
      let inspectorMaxX = inspectorMinX + filesMetrics.inspectorWidth
      XCTAssertLessThanOrEqual(inspectorMaxX, item.width + 0.5)

      let observations = try recognizeObservations(in: bitmap, logicalWidth: item.width)

      func textInRegion(_ minX: CGFloat, _ maxX: CGFloat) -> String {
        observations
          .filter { $0.midX >= minX && $0.midX <= maxX }
          .map(\.text)
          .joined(separator: " ")
      }

      let libraryText = textInRegion(libraryMinX, libraryMaxX)
      for expected in ["Library", "Files", "Shared notes", "Publications", "Private knowledge"] {
        XCTAssertTrue(
          libraryText.localizedCaseInsensitiveContains(expected),
          "[\(item.name)] Library column missing \(expected): \(libraryText)"
        )
      }

      if filesMetrics.showingFolders {
        let foldersObs = observations.filter { $0.midX >= filesMinX && $0.midX <= foldersMaxX }
        let foldersText = foldersObs.map(\.text).joined(separator: " ")
        for expected in [
          "All Shared Files",
          "Shared with Team",
          "Shared with Me",
          "Shared by Me",
          "Direct Transfers",
          "Images & Videos",
          "Documents",
          "Code & Keys",
          "Recently Deleted",
        ] {
          XCTAssertTrue(
            foldersText.localizedCaseInsensitiveContains(expected),
            "[\(item.name)] Smart folders column overlapped or clipped \(expected): \(foldersText)"
          )
          if let matched = foldersObs.first(where: {
            $0.text.localizedCaseInsensitiveContains(expected)
          }) {
            XCTAssertGreaterThanOrEqual(
              matched.minX,
              libraryMaxX - 2,
              "[\(item.name)] Library overlapped smart folder '\(expected)'"
            )
          }
        }
      }

      let browserText = textInRegion(browserMinX, browserMaxX)
      let normalizedBrowserText = browserText.replacingOccurrences(of: "- ", with: "-")
      for expected in [
        "Sort",
        "Upload",
        "Search",
        "Interrupted transfer",
        "Reconcile",
        "pass15-secondary-note",
        "4 items",
        "selected",
      ] {
        XCTAssertTrue(
          normalizedBrowserText.localizedCaseInsensitiveContains(expected),
          "[\(item.name)] Browser region missing \(expected): \(browserText)"
        )
      }
      if item.mode == .list {
        XCTAssertTrue(
          browserText.localizedCaseInsensitiveContains("Name")
            && browserText.localizedCaseInsensitiveContains("Size"),
          "[\(item.name)] List headers missing: \(browserText)"
        )
      }

      if filesMetrics.showingInspector {
        let inspectorObs = observations.filter {
          $0.midX >= inspectorMinX && $0.midX <= inspectorMaxX
        }
        let inspectorText = inspectorObs.map(\.text).joined(separator: " ")
        for expected in [
          "Download",
          "Share in Messages",
          "Copy @file Reference",
          "Chat",
          "Information",
          "Delete Stored Bytes",
        ] {
          XCTAssertTrue(
            inspectorText.localizedCaseInsensitiveContains(expected),
            "[\(item.name)] Inspector column clipped \(expected) at \(Int(item.width))x\(Int(item.height)): \(inspectorText)"
          )
          if let matched = inspectorObs.first(where: {
            $0.text.localizedCaseInsensitiveContains(expected)
          }) {
            XCTAssertLessThanOrEqual(
              matched.maxX,
              item.width + 1,
              "[\(item.name)] Inspector control '\(expected)' extended beyond window width"
            )
          }
        }
      }
    }

    await model.shutdown()
  }

  func testResizePaneTogglesSearchAndTransferRecoveryRetainSelection() async throws {
    _ = NSApplication.shared
    let savedMode = UserDefaults.standard.string(forKey: "foundation.files.viewMode")
    let savedFolders = UserDefaults.standard.object(forKey: "foundation.files.showFolders")
    let savedInspector = UserDefaults.standard.object(forKey: "foundation.files.showInspector")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FilesSelectionPersistence-\(UUID().uuidString)")
    defer {
      restoreDefault(savedMode, forKey: "foundation.files.viewMode")
      restoreDefault(savedFolders, forKey: "foundation.files.showFolders")
      restoreDefault(savedInspector, forKey: "foundation.files.showInspector")
      try? FileManager.default.removeItem(at: root)
    }

    let store = PrivateStore(root: root)
    let settings = ConnectionSettings(executable: "/disposable-cli", configuration: "/disposable")
    let cli = FilesLayoutFixtureCLI()
    let model = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    model.setVisible(true)
    await model.connect()

    let binding = try XCTUnwrap(model.binding)
    let transferDir = try await store.transferDirectory(binding: binding)
    let sourceName = "source_ui_reconcile_fixture"
    let sourceURL = transferDir.appendingPathComponent(sourceName)
    let payload = Data(repeating: 0x5A, count: 524_288)
    try payload.write(to: sourceURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: sourceURL.path)
    let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let journal = FileTransferJournal(
      id: "ui_15000000-0000-4000-8000-000000000002",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object([
        "name": .string("recovered-fixture.bin"),
        "media_type": .string("application/octet-stream"),
        "size": .integer(Int64(payload.count)),
        "sha256": .string(sha),
      ]),
      source: sourceName,
      file: .object([
        "id": .string("file_15000000000000000000000000000099"),
        "name": .string("recovered-fixture.bin"),
        "size": .integer(Int64(payload.count)),
        "sha256": .string(sha),
        "state": .string("uploading"),
      ]),
      offset: 262_144,
      complete: false,
      failure: "Simulated interrupted upload at 256 KiB"
    )
    try await store.saveTransfer(journal)
    try await model.refreshTransfers()
    XCTAssertEqual(model.transferJournals.filter { !$0.complete }.count, 1)

    UserDefaults.standard.set(
      SharedFileViewMode.icons.rawValue, forKey: "foundation.files.viewMode")
    UserDefaults.standard.set(true, forKey: "foundation.files.showFolders")
    UserDefaults.standard.set(true, forKey: "foundation.files.showInspector")
    model.section = .files
    model.selectedFileID = FilesLayoutFixtureCLI.diagramFileID
    await model.load(ReadQuery(.files))
    await model.load(ReadQuery(.file, id: FilesLayoutFixtureCLI.diagramFileID))

    let (window, controller) = makeHostWindow(model: model, width: 1440, height: 960)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }
    try await settle(controller, milliseconds: 260)
    XCTAssertEqual(model.selectedFileID, FilesLayoutFixtureCLI.diagramFileID)

    // Resize across wide -> 1280x860 -> 1000x700 -> 1280x860 -> wide and toggle panes + modes.
    let steps: [(CGFloat, CGFloat, SharedFileViewMode, Bool, Bool)] = [
      (1280, 860, .icons, true, true),
      (1000, 700, .icons, true, true),
      (1280, 860, .icons, false, true),
      (1280, 860, .list, false, false),
      (1280, 860, .list, true, true),
      (1440, 960, .icons, true, true),
    ]
    for (width, height, mode, folders, inspector) in steps {
      UserDefaults.standard.set(mode.rawValue, forKey: "foundation.files.viewMode")
      UserDefaults.standard.set(folders, forKey: "foundation.files.showFolders")
      UserDefaults.standard.set(inspector, forKey: "foundation.files.showInspector")
      resizeWindow(window, controller: controller, width: width, height: height)
      try await settle(controller, milliseconds: 220)
      XCTAssertEqual(
        model.selectedFileID,
        FilesLayoutFixtureCLI.diagramFileID,
        "Selected file changed during resize/toggle at \(Int(width))x\(Int(height))"
      )
    }

    // Verify search field is reachable in the live view hierarchy and transfer recovery completes.
    let searchFields = collectTextFields(in: controller.view).filter {
      $0.placeholderString == "Search"
    }
    XCTAssertEqual(searchFields.count, 1, "Expected one reachable Search text field in toolbar.")

    try await model.resumeTransfer(journal)
    await model.load(ReadQuery(.files), reset: true)
    XCTAssertTrue(model.transferJournals.filter { !$0.complete }.isEmpty)
    XCTAssertEqual(
      model.selectedFileID,
      FilesLayoutFixtureCLI.diagramFileID,
      "Transfer recovery must not clear the current file selection."
    )

    await model.shutdown()
  }

  private func restoreDefault(_ value: Any?, forKey key: String) {
    if let value {
      UserDefaults.standard.set(value, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }

  private func makeHostWindow(
    model: AppModel, width: CGFloat, height: CGFloat
  ) -> (NSWindow, NSHostingController<AnyView>) {
    let rootView: AnyView
    if #available(macOS 15.0, *) {
      rootView = AnyView(
        WorkspaceView(model: model)
          .writingToolsBehavior(.disabled)
          .environment(\.scenePhase, .active)
          .environment(\.colorScheme, .light)
      )
    } else {
      rootView = AnyView(
        WorkspaceView(model: model)
          .environment(\.scenePhase, .active)
          .environment(\.colorScheme, .light)
      )
    }
    let controller = NSHostingController(rootView: rootView)
    let frame = NSRect(x: -16_000, y: -16_000, width: width, height: height)
    let window = NSWindow(
      contentRect: frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.toolbarStyle = .unified
    window.appearance = NSAppearance(named: .aqua)
    window.alphaValue = 0.01
    window.contentViewController = controller
    resizeWindow(window, controller: controller, width: width, height: height)
    window.orderBack(nil)
    controller.view.appearance = NSAppearance(named: .aqua)
    return (window, controller)
  }

  private func resizeWindow(
    _ window: NSWindow,
    controller: NSHostingController<AnyView>,
    width: CGFloat,
    height: CGFloat
  ) {
    window.setContentSize(NSSize(width: width, height: height))
    window.setFrameOrigin(NSPoint(x: -16_000, y: -16_000))
    controller.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    controller.view.layoutSubtreeIfNeeded()
  }

  private func settle(
    _ controller: NSHostingController<AnyView>,
    milliseconds: Int
  ) async throws {
    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(milliseconds))
    controller.view.layoutSubtreeIfNeeded()
  }

  private func detailColumnRect(in root: NSView, totalWidth: CGFloat) throws -> NSRect {
    func findSplitViews(_ view: NSView) -> [NSSplitView] {
      var result: [NSSplitView] = []
      if let split = view as? NSSplitView {
        result.append(split)
      }
      for sub in view.subviews {
        result.append(contentsOf: findSplitViews(sub))
      }
      return result
    }
    if let outerSplit = findSplitViews(root).first(where: { $0.subviews.count >= 2 }) {
      let detailView = outerSplit.subviews[outerSplit.subviews.count - 1]
      let converted = root.convert(detailView.bounds, from: detailView)
      if converted.width > 400 {
        return converted
      }
    }
    return NSRect(x: 216, y: 0, width: totalWidth - 216, height: root.bounds.height)
  }

  private func collectTextFields(in view: NSView) -> [NSTextField] {
    var fields: [NSTextField] = []
    if let field = view as? NSTextField, field.isEditable {
      fields.append(field)
    }
    for sub in view.subviews {
      fields.append(contentsOf: collectTextFields(in: sub))
    }
    return fields
  }

  private func captureAndSave(_ view: NSView, name: String) throws -> NSBitmapImageRep {
    let bitmap = try captureRetinaBitmap(view)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(png.count, 20_000)
    if let dir = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"] {
      let outDir = URL(fileURLWithPath: dir, isDirectory: true)
      try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
      try png.write(to: outDir.appendingPathComponent("\(name).png"))
    }
    return bitmap
  }

  private struct RecognizedSpan {
    let text: String
    let minX: CGFloat
    let maxX: CGFloat
    var midX: CGFloat { (minX + maxX) / 2 }
  }

  private func recognizeObservations(
    in bitmap: NSBitmapImageRep,
    logicalWidth: CGFloat
  ) throws -> [RecognizedSpan] {
    let cgImage = try XCTUnwrap(bitmap.cgImage)
    let homoglyphs: [Character: Character] = [
      "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
      "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
      "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0430}": "a",
      "\u{0441}": "c", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
      "\u{0445}": "x",
    ]
    return try autoreleasepool {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.recognitionLanguages = ["en-US"]
      request.usesLanguageCorrection = false
      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      try handler.perform([request])
      return (request.results ?? []).compactMap { obs in
        guard let raw = obs.topCandidates(1).first?.string else { return nil }
        let normalized = String(raw.map { homoglyphs[$0] ?? $0 })
        let box = obs.boundingBox
        return RecognizedSpan(
          text: normalized,
          minX: box.minX * logicalWidth,
          maxX: box.maxX * logicalWidth
        )
      }
    }
  }
}
