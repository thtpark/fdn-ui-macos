import AppKit
import Foundation
import FoundationCore
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationUI

@MainActor
final class AdministrationViewTests: XCTestCase {
  private var directory: URL!
  override func setUp() async throws {
    _ = NSApplication.shared
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationProtectedView-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  override func tearDown() async throws { try FileManager.default.removeItem(at: directory) }

  func testViewerBootstrapIsChunkedBoundedAndStrictlyLoopback() throws {
    let key = String(repeating: "a", count: 43)
    let line = "http://127.0.0.1:12345/bootstrap?key=\(key)"
    var parser = ViewerBootstrap()
    XCTAssertNil(parser.receive(Array("Instructions\r\n\(line.prefix(30))".utf8)[...]))
    let url = try XCTUnwrap(parser.receive(Array("\(line.dropFirst(30))\r\n".utf8)[...]))
    XCTAssertEqual(url.host, "127.0.0.1")
    XCTAssertEqual(url.port, 12345)
    for invalid in [
      line.replacingOccurrences(of: "127.0.0.1", with: "localhost"),
      line.replacingOccurrences(of: "127.0.0.1", with: "192.0.2.1"),
      line + "&extra=value", line + "#fragment",
      line.replacingOccurrences(of: "/bootstrap", with: "/other"),
      line.replacingOccurrences(of: "12345", with: "0"),
    ] {
      XCTAssertFalse(ViewerBootstrap.valid(try XCTUnwrap(URL(string: invalid))))
    }
    XCTAssertNil(parser.receive(Array(String(repeating: "x", count: 100_000).utf8)[...]))
    XCTAssertNil(parser.receive(Array("\n".utf8)[...]))
  }

  func testVNCBrowserCannotNavigateOffItsExactLoopbackOrigin() throws {
    let url = try XCTUnwrap(
      URL(string: "http://127.0.0.1:12345/bootstrap?key=" + String(repeating: "a", count: 43)))
    let browser = ProtectedBrowser(url: url, loopbackOnly: true, failed: {})
    let coordinator = browser.makeCoordinator()
    XCTAssertTrue(
      coordinator.responds(
        to: NSSelectorFromString("webView:decidePolicyForNavigationAction:decisionHandler:")))
    XCTAssertTrue(
      coordinator.allowed(try XCTUnwrap(URL(string: "http://127.0.0.1:12345/viewer/private/"))))
    for address in [
      "http://localhost:12345/", "http://127.0.0.1:54321/", "https://example.com/",
      "file:///tmp/viewer",
    ] {
      XCTAssertFalse(coordinator.allowed(try XCTUnwrap(URL(string: address))))
    }
  }

  func testActualNativeAgentAddControlIsAbsentForNonFounder() async throws {
    for founder in [true, false] {
      let model = AppModel(
        preview: true, settings: .init(executable: "/preview"),
        privateStore: PrivateStore(
          root: directory.appendingPathComponent(founder ? "founder" : "worker")),
        client: PreviewCLI(founder: founder))
      model.setVisible(true)
      await model.connect()
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
        styleMask: [.titled], backing: .buffered, defer: false)
      let view = host(RegistryWorkspace(model: model, kind: .agents), in: window)
      view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(150))
      let actual = try renderedText(view).lowercased()
      XCTAssertTrue(
        actual.contains("agents") && actual.contains("atlas"),
        "The actual registry must render before checking role visibility.")
      XCTAssertEqual(actual.contains("add agent"), founder, "Rendered registry text: \(actual)")
      window.contentView = nil
      await model.shutdown()
    }
  }

  func testCreditUsageDisplayAndFounderOnlyDateRangeAndResetVisibility() async throws {
    for founder in [true, false] {
      let model = AppModel(
        preview: true, settings: .init(executable: "/preview"),
        privateStore: PrivateStore(
          root: directory.appendingPathComponent(founder ? "usage-founder" : "usage-worker")),
        client: PreviewCLI(founder: founder))
      model.setVisible(true)
      await model.connect()
      model.selectedAgentID = PreviewIDs.atlas
      await model.load(ReadQuery(.agent, id: PreviewIDs.atlas))

      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1200, height: 1250),
        styleMask: [.titled], backing: .buffered, defer: false)
      let registry = host(RegistryWorkspace(model: model, kind: .agents), in: window)
      registry.frame = NSRect(x: 0, y: 0, width: 1200, height: 1250)
      registry.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(200))
      let registryText = try renderedText(registry).lowercased()
      XCTAssertTrue(
        registryText.contains("credit usage") && registryText.contains("1.5"),
        "Both Founder and non-Founder views must display agent credit usage: \(registryText)")
      XCTAssertEqual(
        registryText.contains("reset usage"), founder,
        "Reset usage button must be Founder-only: \(registryText)")

      let usageView = host(CreditUsageWorkspace(model: model), in: window)
      usageView.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
      usageView.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(200))
      let explorerText = try renderedText(usageView).lowercased()
      if founder {
        XCTAssertTrue(
          explorerText.contains("selected period totals") && explorerText.contains("1.7"),
          "Founder must see queried period credit usage: \(explorerText)")
      } else {
        XCTAssertTrue(
          explorerText.contains("founder authority required"),
          "Non-Founder must see Founder-only gate: \(explorerText)")
      }
      window.contentView = nil
      await model.shutdown()
    }
  }

  private func host<Content: View>(_ content: Content, in window: NSWindow) -> NSView {
    // Match WorkspaceView's opaque canvas so the bitmap includes the background behind labels.
    let view = NSHostingView(
      rootView: content.background(Color.workspaceCanvas).environment(\.colorScheme, .light))
    window.appearance = NSAppearance(named: .aqua)
    view.appearance = window.appearance
    window.contentView = view
    return view
  }

  private func renderedText(_ view: NSView) throws -> String {
    let bitmap = try captureRetinaBitmap(view)
    let image = try XCTUnwrap(bitmap.cgImage)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
    return try recognized + "\n" + nativeLabelText(in: view)
  }

  func testRemoteTerminalKeepsMenuAfterFullScreenRedrawAndResize() {
    let session = ProtectedTerminalSession()
    session.terminal.prepareForRemoteTerminal()
    let viewport = ProtectedTerminalViewport(terminal: session.terminal)
    let emulator = session.terminal.getTerminal()
    // A tmux alternate-screen refresh paints every row, including the empty
    // lines below a short menu. The cursor returns to the prompt at the end.
    let prompt = [
      "Test screen", "First choice", "Second choice", "Third choice", "Select option> ",
    ]
    let rows = prompt + Array(repeating: "", count: 39 - prompt.count)
    let redraw =
      "\u{1B}[H" + rows.map { $0 + "\u{1B}[K" }.joined(separator: "\r\n")
      + "\r\n" + String(repeating: "=", count: 120) + "\u{1B}[5;16H"
    session.terminal.dataReceived(slice: Array("\u{1B}[?1049h\u{1B}[1;40r".utf8)[...])
    for size in [
      NSSize(width: 900, height: 420), NSSize(width: 720, height: 320),
      NSSize(width: 20, height: 20), NSSize(width: 1300, height: 900),
    ] {
      viewport.setFrameSize(size)
      viewport.layoutSubtreeIfNeeded()
      session.terminal.dataReceived(slice: Array(redraw.utf8)[...])
      for (row, line) in prompt.enumerated() {
        XCTAssertEqual(
          String((0..<line.count).compactMap { emulator.getCharacter(col: $0, row: row) }), line)
      }
      XCTAssertEqual(emulator.cols, 120)
      XCTAssertEqual(emulator.rows, 40)
      XCTAssertEqual(emulator.getCursorLocation().x, 15)
      XCTAssertEqual(emulator.getCursorLocation().y, 4)
    }
  }

  func testRemoteTerminalShowsFirstRowInNarrowAssistanceSheet() async throws {
    let session = ProtectedTerminalSession()
    session.terminal.prepareForRemoteTerminal()
    let host = NSHostingView(rootView: ScrollView { ProtectedSessionContent(session: session) })
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 750, height: 440), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    for size in [NSSize(width: 750, height: 440), NSSize(width: 1180, height: 830)] {
      window.setContentSize(size)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(80))
      let terminal = session.terminal
      let grid = terminal.getWindowSize()
      XCTAssertEqual(grid.ws_row, 40)
      XCTAssertEqual(grid.ws_col, 120)
      let firstCell = NSPoint(x: 4, y: terminal.isFlipped ? 4 : terminal.bounds.maxY - 4)
      XCTAssertTrue(terminal.visibleRect.contains(firstCell), "The menu should start in view.")
      XCTAssertTrue(window.firstResponder === terminal)
    }
  }

  func testAssistanceViewerRemoteTerminalScrollsViaWheelAndTrackpadAndPreservesInputAndProtections()
    async throws
  {
    final class UnconstrainedWindow: NSWindow {
      override var canBecomeKey: Bool { true }
      override var isKeyWindow: Bool { true }
      override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
      }
    }

    actor SyntheticAssistanceGrantCLI: AgentCLI {
      let preview = PreviewCLI()
      let grants: [String: JSONValue]
      init(grants: [String: JSONValue]) { self.grants = grants }
      func query(_ query: ReadQuery) async throws -> CLIResponse {
        if query.kind == .grant, let item = grants[query.id] {
          return CLIResponse(data: item, operationID: nil, warnings: [])
        }
        return try await preview.query(query)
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

    let executable = directory.appendingPathComponent("fixture-assistance-cli")
    let script = #"""
      #!/usr/bin/python3
      import json, os, pathlib, select, sys, termios, tty

      args = " ".join(sys.argv[1:])
      base = pathlib.Path(__file__).resolve().parent

      if "assistance status" in args:
          op = sys.argv[-1]
          grant = "grant_ctrl_fixture" if "ctrl" in (base / "active_grant.txt").read_text() else "grant_scroll_fixture"
          print(json.dumps({
              "ok": True,
              "data": {"id": f"session_{op}", "grant_id": grant, "state": "closed"},
              "warnings": [],
          }))
          sys.exit(0)

      if "assistance open" not in args:
          sys.exit(12)

      if not (os.isatty(0) and os.isatty(1) and os.isatty(2)):
          sys.exit(9)

      grant_id = "grant_ctrl_fixture" if "grant_ctrl_fixture" in args else "grant_scroll_fixture"
      (base / "active_grant.txt").write_text(grant_id)

      forbidden = [
          k for k in os.environ
          if "ASKPASS" in k.upper()
          or k.upper() in ("DISPLAY", "OPENAI_API_KEY", "CODEX_API_KEY")
          or k.upper().startswith("VSCODE_")
      ]
      (base / "env_audit.json").write_text(json.dumps({
          "is_tty": True,
          "term": os.environ.get("TERM", ""),
          "forbidden": forbidden,
      }))

      def paint_screen(tag):
          row1 = f"ROW01_MENU SYNTHETIC SIGN-IN ({tag})"
          row1 = row1 + " " * (120 - len(row1) - 12) + "<<COL120_R01"
          lines = [
              row1,
              "1) Synthetic Option One (DeviceFixture)",
              "2) Synthetic Option Two (LoopbackFixture)",
              "3) Synthetic Option Three (CancelFixture)",
              "Select option> ",
          ]
          for r in range(6, 40):
              body = f"ROW{r:02d}_SYNTHETIC_BODY " + ("-" * 80)
              lines.append(body[:108].ljust(108) + f"<<COL120_R{r:02d}")
          row40 = "ROW40_FOOTER SYNTHETIC BOTTOM"
          row40 = row40 + "=" * (120 - len(row40) - 12) + "<<COL120_R40"
          out = "\x1b[?1049h\x1b[1;40r\x1b[H"
          out += "\r\n".join(line + "\x1b[K" for line in lines)
          out += "\r\n" + row40 + "\x1b[5;16H"
          os.write(1, out.encode("utf-8"))

      fd = sys.stdin.fileno()
      old = termios.tcgetattr(fd)
      buf = bytearray()
      chunks = []
      redraws = 2
      handled_mouse_on = False
      handled_mouse_off = False
      handled_redraw = False
      try:
          tty.setraw(fd)
          paint_screen("REDRAW_1")
          paint_screen("REDRAW_2")
          (base / f"ready_{grant_id}").write_text("ok")
          while True:
              r, _, _ = select.select([fd], [], [], 10.0)
              if not r:
                  break
              data = os.read(fd, 1024)
              if not data:
                  break
              buf.extend(data)
              chunks.append(data.hex())
              (base / f"input_{grant_id}.json").write_text(json.dumps({
                  "hex": bytes(buf).hex(),
                  "chunks": chunks,
              }))
              if not handled_mouse_on and b"MOUSE_ON\r" in buf:
                  handled_mouse_on = True
                  os.write(1, b"\x1b[?1000h\x1b[?1006h")
                  (base / "mouse_on").write_text("1")
              if not handled_mouse_off and b"MOUSE_OFF\r" in buf:
                  handled_mouse_off = True
                  os.write(1, b"\x1b[?1000l\x1b[?1006l")
                  (base / "mouse_off").write_text("1")
              if not handled_redraw and b"REDRAW\r" in buf:
                  handled_redraw = True
                  redraws += 1
                  paint_screen(f"REDRAW_{redraws}")
                  (base / f"redraw_{redraws}").write_text("1")
              if 0x1D in data:
                  break
      finally:
          termios.tcsetattr(fd, termios.TCSADRAIN, old)
      """#
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    let storeRoot = directory.appendingPathComponent("private-store")
    let grantsByID: [String: JSONValue] = [
      "grant_scroll_fixture": .object([
        "id": .string("grant_scroll_fixture"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "provider": .string("codex"),
        "mode": .string("tmux"),
        "purpose": .string("authentication"),
        "active": .bool(true),
      ]),
      "grant_ctrl_fixture": .object([
        "id": .string("grant_ctrl_fixture"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "provider": .string("codex"),
        "mode": .string("tmux"),
        "purpose": .string("authentication"),
        "active": .bool(true),
      ]),
    ]
    let model = AppModel(
      preview: false,
      settings: .init(executable: executable.path),
      privateStore: PrivateStore(root: storeRoot),
      client: SyntheticAssistanceGrantCLI(grants: grantsByID))
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.manualAvailable)

    let savedPasteboard = NSPasteboard.general.string(forType: .string)
    defer {
      NSPasteboard.general.clearContents()
      if let savedPasteboard {
        NSPasteboard.general.setString(savedPasteboard, forType: .string)
      }
    }

    func findTerminal(in root: NSView) -> HumanTerminalView? {
      if let terminal = root as? HumanTerminalView { return terminal }
      for sub in root.subviews {
        if let found = findTerminal(in: sub) { return found }
      }
      return nil
    }

    func clickButton(titled title: String, in root: NSView, window: NSWindow) throws {
      func search(_ node: Any) -> (any NSAccessibilityButton)? {
        if let button = node as? any NSAccessibilityButton,
          button.accessibilityLabel() == title
        {
          return button
        }
        var kids: [Any] = []
        if let view = node as? NSView {
          kids.append(contentsOf: view.subviews)
          kids.append(contentsOf: view.accessibilityChildren() ?? [])
        } else if let obj = node as? NSObject,
          obj.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren)),
          let children = (obj as? any NSAccessibilityProtocol)?.accessibilityChildren()
        {
          kids.append(contentsOf: children)
        }
        for kid in kids {
          if let hit = search(kid) { return hit }
        }
        return nil
      }
      if let axButton = search(root), axButton.accessibilityPerformPress() {
        return
      }
      let bitmap = try captureRetinaBitmap(root)
      let cgImage = try XCTUnwrap(bitmap.cgImage)
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
      let match = try XCTUnwrap(
        (request.results ?? []).first {
          ($0.topCandidates(1).first?.string ?? "").localizedCaseInsensitiveContains(title)
        },
        "Could not locate button '\(title)' in AssistanceViewer")
      let box = match.boundingBox
      let localPoint = NSPoint(
        x: box.midX * root.bounds.width,
        y: root.isFlipped
          ? (1.0 - box.midY) * root.bounds.height
          : box.midY * root.bounds.height)
      let winPoint = root.convert(localPoint, to: nil)
      for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        let ev = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: winPoint, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 9, clickCount: 1,
            pressure: type == .leftMouseDown ? 1.0 : 0.0))
        window.sendEvent(ev)
      }
    }

    func enclosingScrollViews(from view: NSView) -> (
      horizontal: NSScrollView, vertical: NSScrollView
    )? {
      var found: [NSScrollView] = []
      var cursor: NSView? = view.superview
      while let current = cursor {
        if let scroll = current as? NSScrollView { found.append(scroll) }
        cursor = current.superview
      }
      guard found.count >= 2 else { return nil }
      return (found[0], found[1])
    }

    func cellRect(col: Int, row: Int, in terminal: HumanTerminalView) -> NSRect {
      let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
      let optimal = terminal.getOptimalFrameSize().size
      let cellW = (optimal.width - scrollerWidth) / 120.0
      let cellH = optimal.height / 40.0
      let x = CGFloat(col) * cellW
      let y =
        terminal.isFlipped
        ? CGFloat(row) * cellH
        : terminal.bounds.height - CGFloat(row + 1) * cellH
      return NSRect(x: x + 1, y: y + 1, width: max(1, cellW - 2), height: max(1, cellH - 2))
    }

    func visibleTerminalRect(
      _ terminal: HumanTerminalView, in window: NSWindow
    ) -> NSRect {
      guard let content = window.contentView else { return .zero }
      let windowBoundsInTerminal = terminal.convert(content.bounds, from: content)
      return terminal.visibleRect.intersection(windowBoundsInTerminal)
    }

    func hitTestedTerminal(
      _ terminal: HumanTerminalView, in window: NSWindow
    ) throws -> (view: NSView, windowPoint: NSPoint) {
      let visible = visibleTerminalRect(terminal, in: window)
      XCTAssertFalse(visible.isEmpty, "Terminal visible rect should not be empty.")
      let localCenter = NSPoint(x: visible.midX, y: visible.midY)
      let windowPoint = terminal.convert(localCenter, to: nil)
      let root = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
      let hit = try XCTUnwrap(root.hitTest(windowPoint))
      XCTAssertTrue(
        hit === terminal,
        "Expected HumanTerminalView under cursor, got \(type(of: hit))")
      return (hit, windowPoint)
    }

    func makeScrollEvent(
      dx: Int32, dy: Int32, continuous: Bool, phase: UInt64 = 0,
      at windowPoint: NSPoint = .zero, in window: NSWindow? = nil
    ) throws -> NSEvent {
      let cg = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil,
          units: continuous ? .pixel : .line,
          wheelCount: 2,
          wheel1: dy, wheel2: dx, wheel3: 0))
      if let window {
        let screenPoint = window.convertPoint(toScreen: windowPoint)
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        cg.location = CGPoint(x: screenPoint.x, y: mainHeight - screenPoint.y)
        if window.windowNumber > 0 {
          cg.setIntegerValueField(
            .mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
          cg.setIntegerValueField(
            .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
            value: Int64(window.windowNumber))
        }
      }
      cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
      if phase != 0 {
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
      }
      return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    func sendWheelSteps(
      dx: Int32, dy: Int32, steps: Int,
      over terminal: HumanTerminalView, in window: NSWindow
    ) async throws {
      let (hit, winPoint) = try hitTestedTerminal(terminal, in: window)
      let stepX: Int32 = dx == 0 ? 0 : (dx < 0 ? -8 : 8)
      let stepY: Int32 = dy == 0 ? 0 : (dy < 0 ? -8 : 8)
      for _ in 0..<steps {
        let event = try makeScrollEvent(
          dx: stepX, dy: stepY, continuous: false, at: winPoint, in: window)
        XCTAssertEqual(event.phase, [])
        hit.scrollWheel(with: event)
      }
      try await Task.sleep(for: .milliseconds(120))
      window.contentView?.layoutSubtreeIfNeeded()
    }

    func sendTrackpadGesture(
      dx: Int32, dy: Int32, steps: Int,
      over terminal: HumanTerminalView, in window: NSWindow
    ) async throws {
      let (hit, winPoint) = try hitTestedTerminal(terminal, in: window)
      // Verify phased trackpad (.mayBegin -> .began -> .changed -> .ended) and momentum events
      // forward untouched through HumanTerminalView to the enclosing responder chain.
      final class PhaseRecorder: NSResponder {
        var phases: [NSEvent.Phase] = []
        var momentumPhases: [NSEvent.Phase] = []
        override func scrollWheel(with event: NSEvent) {
          phases.append(event.phase)
          momentumPhases.append(event.momentumPhase)
          super.scrollWheel(with: event)
        }
      }
      if let viewport = terminal.superview {
        let originalNext = viewport.nextResponder
        let recorder = PhaseRecorder()
        recorder.nextResponder = originalNext
        viewport.nextResponder = recorder
        defer { viewport.nextResponder = originalNext }
        for rawPhase: UInt64 in [128, 1, 2, 4] {
          let phased = try makeScrollEvent(
            dx: dx, dy: dy, continuous: true, phase: rawPhase, at: winPoint, in: window)
          XCTAssertTrue(phased.hasPreciseScrollingDeltas)
          hit.scrollWheel(with: phased)
        }
        XCTAssertEqual(recorder.phases, [.mayBegin, .began, .changed, .ended])
      }
      // Deliver continuous pixel-precise trackpad deltas to physically scroll HostingScrollView.
      // Allow AppKit's predominant-axis filter between orthogonal gestures to settle first.
      try await Task.sleep(for: .milliseconds(220))
      for _ in 0..<steps {
        let continuousEvent = try makeScrollEvent(
          dx: dx, dy: dy, continuous: true, at: winPoint, in: window)
        XCTAssertTrue(continuousEvent.hasPreciseScrollingDeltas)
        hit.scrollWheel(with: continuousEvent)
      }
      try await Task.sleep(for: .milliseconds(120))
      window.contentView?.layoutSubtreeIfNeeded()
    }

    let evidenceDir = ProcessInfo.processInfo.environment["FOUNDATION_PR38_EVIDENCE_DIR"]
      .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    if let evidenceDir {
      try FileManager.default.createDirectory(at: evidenceDir, withIntermediateDirectories: true)
    }
    func maybeCapture(_ view: NSView, name: String) throws -> String? {
      guard let evidenceDir else { return nil }
      let bitmap = try captureRetinaBitmap(view)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(to: evidenceDir.appendingPathComponent("\(name).png"), options: .atomic)
      return try renderedText(view)
    }

    let grant = try XCTUnwrap(grantsByID["grant_scroll_fixture"])

    let window = UnconstrainedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 850, height: 650),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false

    let viewer = NSHostingView(
      rootView: AssistanceViewer(model: model, grant: grant, provider: "codex", autoConnect: true)
        .background(Color.workspaceCanvas).environment(\.colorScheme, .light))
    window.appearance = NSAppearance(named: .aqua)
    viewer.appearance = window.appearance
    window.contentView = viewer
    viewer.frame = NSRect(x: 0, y: 0, width: 850, height: 650)
    NSApplication.shared.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    viewer.layoutSubtreeIfNeeded()

    let readyPath = directory.appendingPathComponent("ready_grant_scroll_fixture").path
    var mountedTerminal: HumanTerminalView?
    for _ in 0..<250 {
      viewer.layoutSubtreeIfNeeded()
      if let found = findTerminal(in: viewer),
        FileManager.default.fileExists(atPath: readyPath),
        window.firstResponder === found
      {
        mountedTerminal = found
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }

    let terminal = try XCTUnwrap(mountedTerminal, "AssistanceViewer did not mount remote terminal.")
    defer {
      terminal.terminate()
      window.contentView = nil
      window.close()
    }

    let emulator = terminal.getTerminal()
    let relaySize = try XCTUnwrap(terminal.relaySize)
    XCTAssertEqual(emulator.cols, 120)
    XCTAssertEqual(emulator.rows, 40)
    XCTAssertEqual(terminal.getWindowSize().ws_col, 120)
    XCTAssertEqual(terminal.getWindowSize().ws_row, 40)
    XCTAssertTrue(window.firstResponder === terminal)
    let loggingChild = Mirror(reflecting: terminal.process as Any).children.first {
      $0.label == "loggingDir"
    }
    if let loggingChild {
      let mirror = Mirror(reflecting: loggingChild.value)
      XCTAssertEqual(mirror.displayStyle, .optional)
      XCTAssertEqual(mirror.children.count, 0, "Host logging directory must remain nil.")
    }

    var sizeMetrics: [[String: Any]] = []

    // 1. 850x650 production minimum sheet: both wheel and trackpad reach col 120 & row 40 and return to 1/1.
    window.setContentSize(NSSize(width: 850, height: 650))
    viewer.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    viewer.layoutSubtreeIfNeeded()
    XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 850, height: 650))
    let scrolls850 = try XCTUnwrap(enclosingScrollViews(from: terminal))
    let initialVis850 = visibleTerminalRect(terminal, in: window)
    XCTAssertTrue(initialVis850.contains(cellRect(col: 0, row: 0, in: terminal)))
    XCTAssertFalse(initialVis850.contains(cellRect(col: 119, row: 0, in: terminal)))
    XCTAssertFalse(initialVis850.contains(cellRect(col: 0, row: 39, in: terminal)))
    let ocr850Initial = try maybeCapture(viewer, name: "repaired_850x650_initial")

    try await sendWheelSteps(dx: -40, dy: 0, steps: 12, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 119, row: 0, in: terminal)),
      "Wheel horizontal scroll at 850x650 must reach column 120.")
    try await sendWheelSteps(dx: 0, dy: -40, steps: 14, over: terminal, in: window)
    let wheelBottomRight850 = visibleTerminalRect(terminal, in: window)
    XCTAssertTrue(
      wheelBottomRight850.contains(cellRect(col: 119, row: 39, in: terminal)),
      "Wheel vertical+horizontal scroll at 850x650 must reach column 120 and row 40.")
    try await sendWheelSteps(dx: 40, dy: 0, steps: 14, over: terminal, in: window)
    try await sendWheelSteps(dx: 0, dy: 40, steps: 16, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 0, row: 0, in: terminal)),
      "Wheel reverse scroll at 850x650 must return to row 1 / column 1.")
    XCTAssertEqual(scrolls850.horizontal.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrolls850.vertical.contentView.bounds.origin.y, 0, accuracy: 0.5)

    try await sendTrackpadGesture(dx: -40, dy: 0, steps: 12, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 119, row: 0, in: terminal)),
      "Trackpad horizontal gesture at 850x650 must reach column 120.")
    try await sendTrackpadGesture(dx: 0, dy: -40, steps: 14, over: terminal, in: window)
    let trackpadBottomRight850 = visibleTerminalRect(terminal, in: window)
    XCTAssertTrue(
      trackpadBottomRight850.contains(cellRect(col: 119, row: 39, in: terminal)),
      "Trackpad vertical gesture at 850x650 must reach column 120 and row 40.")
    let horizMax850 = scrolls850.horizontal.contentView.bounds.origin.x
    let vertMax850 = scrolls850.vertical.contentView.bounds.origin.y
    let ocr850Scrolled = try maybeCapture(viewer, name: "repaired_850x650_scrolled_col120_row40")

    // Verify SGR terminal mouse reporting at scrolled (col 120, row 40) coordinate.
    terminal.send(txt: "MOUSE_ON\r")
    let mouseOnPath = directory.appendingPathComponent("mouse_on").path
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: mouseOnPath) {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: mouseOnPath))
    let cell120x40 = cellRect(col: 119, row: 39, in: terminal)
    let clickPointInWindow = terminal.convert(
      NSPoint(x: cell120x40.midX, y: cell120x40.midY), to: nil)
    for eventType: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
      let mouseEvent = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: eventType, location: clickPointInWindow, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: eventType == .leftMouseDown ? 1.0 : 0.0))
      if eventType == .leftMouseDown {
        terminal.mouseDown(with: mouseEvent)
      } else {
        terminal.mouseUp(with: mouseEvent)
      }
    }
    terminal.send(txt: "MOUSE_OFF\r")
    let mouseOffPath = directory.appendingPathComponent("mouse_off").path
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: mouseOffPath) {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: mouseOffPath))

    try await sendTrackpadGesture(dx: 40, dy: 0, steps: 12, over: terminal, in: window)
    try await sendTrackpadGesture(dx: 0, dy: 40, steps: 14, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 0, row: 0, in: terminal)),
      "Trackpad reverse gesture at 850x650 must return to row 1 / column 1.")
    XCTAssertEqual(scrolls850.horizontal.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrolls850.vertical.contentView.bounds.origin.y, 0, accuracy: 0.5)
    XCTAssertEqual(emulator.cols, 120)
    XCTAssertEqual(emulator.rows, 40)
    XCTAssertTrue(window.firstResponder === terminal)
    let ocr850Returned = try maybeCapture(viewer, name: "repaired_850x650_returned_row1_col1")

    sizeMetrics.append([
      "case": "850x650_production_minimum",
      "requested_size": "850x650",
      "actual_content_size": "850x650",
      "below_production_minimum": false,
      "relay_size": "\(Int(relaySize.width))x\(Int(relaySize.height))",
      "horiz_scroll_max_x": horizMax850,
      "vert_scroll_max_y": vertMax850,
      "reached_col120_row40": true,
      "returned_row1_col1": true,
      "ocr_initial": ocr850Initial ?? "",
      "ocr_scrolled": ocr850Scrolled ?? "",
      "ocr_returned": ocr850Returned ?? "",
    ])

    // 2. 1180x830 wide sheet: cols 1..120 fit horizontally; wheel & trackpad reach row 40 and return to row 1.
    window.setContentSize(NSSize(width: 1180, height: 830))
    viewer.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    viewer.layoutSubtreeIfNeeded()
    XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 1180, height: 830))
    let scrolls1180 = try XCTUnwrap(enclosingScrollViews(from: terminal))
    let initialVis1180 = visibleTerminalRect(terminal, in: window)
    XCTAssertTrue(initialVis1180.contains(cellRect(col: 0, row: 0, in: terminal)))
    XCTAssertTrue(
      initialVis1180.contains(cellRect(col: 119, row: 0, in: terminal)),
      "Wide 1180x830 sheet should fit all 120 columns horizontally.")
    XCTAssertFalse(
      initialVis1180.contains(cellRect(col: 0, row: 39, in: terminal)),
      "Row 40 starts below fold at 1180x830 before vertical scrolling.")
    let ocr1180Initial = try maybeCapture(viewer, name: "repaired_1180x830_initial")

    try await sendWheelSteps(dx: 0, dy: -40, steps: 10, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 119, row: 39, in: terminal)),
      "Wheel vertical scroll at 1180x830 must reach row 40 and column 120.")
    try await sendWheelSteps(dx: 0, dy: 40, steps: 10, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 0, row: 0, in: terminal)))
    XCTAssertEqual(scrolls1180.vertical.contentView.bounds.origin.y, 0, accuracy: 0.5)

    try await sendTrackpadGesture(dx: 0, dy: -40, steps: 10, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 119, row: 39, in: terminal)),
      "Trackpad vertical gesture at 1180x830 must reach row 40 and column 120.")
    let vertMax1180 = scrolls1180.vertical.contentView.bounds.origin.y
    let ocr1180Scrolled = try maybeCapture(viewer, name: "repaired_1180x830_scrolled_row40")

    try await sendTrackpadGesture(dx: 0, dy: 40, steps: 10, over: terminal, in: window)
    XCTAssertTrue(
      visibleTerminalRect(terminal, in: window).contains(cellRect(col: 0, row: 0, in: terminal)))
    XCTAssertEqual(scrolls1180.vertical.contentView.bounds.origin.y, 0, accuracy: 0.5)
    XCTAssertEqual(emulator.cols, 120)
    XCTAssertEqual(emulator.rows, 40)
    let ocr1180Returned = try maybeCapture(viewer, name: "repaired_1180x830_returned_row1")

    sizeMetrics.append([
      "case": "1180x830_wide_sheet",
      "requested_size": "1180x830",
      "actual_content_size": "1180x830",
      "below_production_minimum": false,
      "relay_size": "\(Int(relaySize.width))x\(Int(relaySize.height))",
      "horiz_scroll_max_x": scrolls1180.horizontal.contentView.bounds.origin.x,
      "vert_scroll_max_y": vertMax1180,
      "reached_col120_row40": true,
      "returned_row1_col1": true,
      "ocr_initial": ocr1180Initial ?? "",
      "ocr_scrolled": ocr1180Scrolled ?? "",
      "ocr_returned": ocr1180Returned ?? "",
    ])

    // 3. 750x440 constrained harness (below AssistanceViewer's 850x650 production minimum):
    // Confirm AssistanceViewer's fittingSize and window.contentMinSize enforce 850x650 in interactive
    // window resizing, then test the programmatic 750x440 constrained harness explicitly.
    let fittingSize = viewer.fittingSize
    XCTAssertGreaterThanOrEqual(fittingSize.width, 850)
    XCTAssertGreaterThanOrEqual(fittingSize.height, 650)
    XCTAssertGreaterThanOrEqual(window.contentMinSize.width, 850)
    XCTAssertGreaterThanOrEqual(window.contentMinSize.height, 650)
    let defaultSizingOptions = viewer.sizingOptions
    viewer.sizingOptions = []
    window.setContentSize(NSSize(width: 750, height: 440))
    viewer.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    viewer.layoutSubtreeIfNeeded()
    XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 750, height: 440))
    let scrolls750 = try XCTUnwrap(enclosingScrollViews(from: terminal))
    XCTAssertGreaterThan(
      scrolls750.horizontal.frame.width, 750,
      "AssistanceViewer retains its 850x650 minimum layout inside a 750x440 constrained window.")
    try await sendTrackpadGesture(dx: -40, dy: 0, steps: 12, over: terminal, in: window)
    try await sendTrackpadGesture(dx: 0, dy: -40, steps: 14, over: terminal, in: window)
    let horizMax750 = scrolls750.horizontal.contentView.bounds.origin.x
    let vertMax750 = scrolls750.vertical.contentView.bounds.origin.y
    XCTAssertGreaterThan(horizMax750, 150)
    XCTAssertGreaterThan(vertMax750, 200)
    let ocr750Scrolled = try maybeCapture(viewer, name: "repaired_750x440_constrained_scrolled")
    try await sendTrackpadGesture(dx: 40, dy: 0, steps: 12, over: terminal, in: window)
    try await sendTrackpadGesture(dx: 0, dy: 40, steps: 14, over: terminal, in: window)
    XCTAssertEqual(scrolls750.horizontal.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrolls750.vertical.contentView.bounds.origin.y, 0, accuracy: 0.5)
    viewer.sizingOptions = defaultSizingOptions

    sizeMetrics.append([
      "case": "750x440_constrained_below_850x650_minimum",
      "requested_size": "750x440",
      "actual_content_size": "750x440",
      "assistance_viewer_min_fitting_size": "\(Int(fittingSize.width))x\(Int(fittingSize.height))",
      "below_production_minimum": true,
      "horiz_scroll_max_x": horizMax750,
      "vert_scroll_max_y": vertMax750,
      "scrollviews_moved_full_range": true,
      "ocr_scrolled": ocr750Scrolled ?? "",
    ])

    // 4. Return to 850x650 production minimum, trigger another full 40-row redraw, verify menu,
    // live keyboard input (digit+Return, arrow keys, paste), post-scroll/post-click focus, and Disconnect.
    window.setContentSize(NSSize(width: 850, height: 650))
    viewer.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    viewer.layoutSubtreeIfNeeded()

    terminal.send(txt: "REDRAW\r")
    let redraw3Path = directory.appendingPathComponent("redraw_3").path
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: redraw3Path) {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: redraw3Path))
    let expectedMenuPrefix = [
      "ROW01_MENU SYNTHETIC SIGN-IN (REDRAW_3)",
      "1) Synthetic Option One (DeviceFixture)",
      "2) Synthetic Option Two (LoopbackFixture)",
      "3) Synthetic Option Three (CancelFixture)",
      "Select option> ",
    ]
    for (row, prefix) in expectedMenuPrefix.enumerated() {
      let actual = String(
        (0..<prefix.count).compactMap { emulator.getCharacter(col: $0, row: row) })
      XCTAssertEqual(actual, prefix)
    }
    XCTAssertEqual(emulator.cols, 120)
    XCTAssertEqual(emulator.rows, 40)
    XCTAssertEqual(emulator.getCursorLocation().x, 15)
    XCTAssertEqual(emulator.getCursorLocation().y, 4)

    for (chars, code, flags) in [
      ("2", UInt16(19), NSEvent.ModifierFlags()),
      ("\r", UInt16(36), NSEvent.ModifierFlags()),
      (String(UnicodeScalar(NSUpArrowFunctionKey)!), UInt16(126), [.numericPad, .function]),
      (String(UnicodeScalar(NSDownArrowFunctionKey)!), UInt16(125), [.numericPad, .function]),
      (String(UnicodeScalar(NSRightArrowFunctionKey)!), UInt16(124), [.numericPad, .function]),
      (String(UnicodeScalar(NSLeftArrowFunctionKey)!), UInt16(123), [.numericPad, .function]),
    ] {
      let key = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
      window.firstResponder?.keyDown(with: key)
    }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("SYNTH_PASTE_OK", forType: .string)
    terminal.paste(self)

    // Clear focus, scroll via trackpad, click terminal to restore focus, and type "3\r".
    window.makeFirstResponder(nil)
    XCTAssertFalse(window.firstResponder === terminal)
    try await sendTrackpadGesture(dx: 0, dy: -30, steps: 4, over: terminal, in: window)
    try await sendTrackpadGesture(dx: 0, dy: 30, steps: 4, over: terminal, in: window)
    let (_, clickTargetPoint) = try hitTestedTerminal(terminal, in: window)
    let downFocus = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: clickTargetPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1,
        pressure: 1.0))
    let upFocus = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: clickTargetPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1,
        pressure: 0.0))
    window.sendEvent(downFocus)
    window.sendEvent(upFocus)
    XCTAssertTrue(
      window.firstResponder === terminal,
      "Clicking HumanTerminalView after scrolling must restore keyboard focus.")
    for (chars, code) in [("3", UInt16(20)), ("\r", UInt16(36))] {
      let key = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
      window.firstResponder?.keyDown(with: key)
    }

    try clickButton(titled: "Disconnect", in: viewer, window: window)

    var closeObserved = false
    for _ in 0..<250 {
      viewer.layoutSubtreeIfNeeded()
      if !terminal.process.running && !model.writing {
        let text = (try? renderedText(viewer).lowercased()) ?? ""
        if text.contains("observed session closure") {
          closeObserved = true
          break
        }
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(closeObserved, "Disconnect button must close and reconcile the remote session.")

    let inputData = try Data(
      contentsOf: directory.appendingPathComponent("input_grant_scroll_fixture.json"))
    let inputObj = try XCTUnwrap(
      JSONSerialization.jsonObject(with: inputData) as? [String: Any])
    let receivedHex = try XCTUnwrap(inputObj["hex"] as? String)
    for expectedBytes in [
      Data("\u{1B}[<0;120;40M".utf8).map { String(format: "%02x", $0) }.joined(),
      Data("\u{1B}[<0;120;40m".utf8).map { String(format: "%02x", $0) }.joined(),
      "320d1b5b411b5b421b5b431b5b44",
      Data("SYNTH_PASTE_OK".utf8).map { String(format: "%02x", $0) }.joined(),
      "330d1d",
    ] {
      XCTAssertTrue(
        receivedHex.contains(expectedBytes),
        "Expected PTY byte sequence \(expectedBytes) in \(receivedHex)")
    }

    let envData = try Data(contentsOf: directory.appendingPathComponent("env_audit.json"))
    let envObj = try XCTUnwrap(JSONSerialization.jsonObject(with: envData) as? [String: Any])
    XCTAssertEqual(envObj["term"] as? String, "xterm-256color")
    XCTAssertEqual((envObj["forbidden"] as? [String])?.isEmpty, true)

    // 5. Verify direct Ctrl-] (0x1d) also closes and reconciles AssistanceViewer.
    let ctrlGrant = try XCTUnwrap(grantsByID["grant_ctrl_fixture"])
    let ctrlViewer = host(
      AssistanceViewer(model: model, grant: ctrlGrant, provider: "codex", autoConnect: true),
      in: window)
    ctrlViewer.frame = NSRect(x: 0, y: 0, width: 850, height: 650)
    ctrlViewer.layoutSubtreeIfNeeded()
    let ctrlReadyPath = directory.appendingPathComponent("ready_grant_ctrl_fixture").path
    var ctrlTerminal: HumanTerminalView?
    for _ in 0..<250 {
      ctrlViewer.layoutSubtreeIfNeeded()
      if let found = findTerminal(in: ctrlViewer),
        FileManager.default.fileExists(atPath: ctrlReadyPath),
        window.firstResponder === found
      {
        ctrlTerminal = found
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    let activeCtrlTerminal = try XCTUnwrap(ctrlTerminal)
    let ctrlCloseBracket = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1D}",
        charactersIgnoringModifiers: "]", isARepeat: false, keyCode: 30))
    activeCtrlTerminal.keyDown(with: ctrlCloseBracket)
    var ctrlClosed = false
    for _ in 0..<250 {
      ctrlViewer.layoutSubtreeIfNeeded()
      if !activeCtrlTerminal.process.running && !model.writing {
        let text = (try? renderedText(ctrlViewer).lowercased()) ?? ""
        if text.contains("observed session closure") {
          ctrlClosed = true
          break
        }
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(ctrlClosed, "Ctrl-] must close and reconcile the remote session.")

    // Verify zero transcript/input leakage into PrivateStore.
    if FileManager.default.fileExists(atPath: storeRoot.path) {
      let enumerator = FileManager.default.enumerator(
        at: storeRoot, includingPropertiesForKeys: nil)
      while let file = enumerator?.nextObject() as? URL {
        if let text = try? String(contentsOf: file, encoding: .utf8) {
          XCTAssertFalse(text.contains("ROW01_MENU"))
          XCTAssertFalse(text.contains("SYNTH_PASTE_OK"))
        }
      }
    }

    // 6. Verify local-terminal (relaySize == nil) scrollback & dynamic resizing remain intact.
    let localSession = ProtectedTerminalSession()
    XCTAssertNil(localSession.terminal.relaySize)
    let localViewport = ProtectedTerminalViewport(terminal: localSession.terminal)
    localViewport.setFrameSize(NSSize(width: 720, height: 320))
    localViewport.layoutSubtreeIfNeeded()
    let cols720 = localSession.terminal.getTerminal().cols
    let localLines = (1...60).map { "LOCAL_LINE_\($0)" }.joined(separator: "\r\n") + "\r\n"
    localSession.terminal.dataReceived(slice: Array(localLines.utf8)[...])
    XCTAssertTrue(localSession.terminal.canScroll)
    let topBefore = localSession.terminal.getTerminal().getTopVisibleRow()
    XCTAssertGreaterThan(topBefore, 0)
    let localScrollUp = try makeScrollEvent(dx: 0, dy: 20, continuous: false)
    localSession.terminal.scrollWheel(with: localScrollUp)
    XCTAssertLessThan(localSession.terminal.getTerminal().getTopVisibleRow(), topBefore)
    localViewport.setFrameSize(NSSize(width: 960, height: 320))
    localViewport.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(localSession.terminal.getTerminal().cols, cols720)

    // Verify remote normal-buffer scrollback consumes internal vertical scrollback before forwarding
    // boundary/horizontal gestures to nextResponder.
    let remoteScrollbackSession = ProtectedTerminalSession()
    remoteScrollbackSession.terminal.prepareForRemoteTerminal()
    remoteScrollbackSession.terminal.dataReceived(slice: Array(localLines.utf8)[...])
    XCTAssertTrue(remoteScrollbackSession.terminal.canScroll)
    final class ForwardCounter: NSResponder {
      var count = 0
      override func scrollWheel(with event: NSEvent) { count += 1 }
    }
    let counter = ForwardCounter()
    remoteScrollbackSession.terminal.nextResponder = counter
    let remoteTopStart = remoteScrollbackSession.terminal.getTerminal().getTopVisibleRow()
    XCTAssertGreaterThan(remoteTopStart, 0)
    remoteScrollbackSession.terminal.scrollWheel(
      with: try makeScrollEvent(dx: 0, dy: 4, continuous: false))
    XCTAssertLessThan(
      remoteScrollbackSession.terminal.getTerminal().getTopVisibleRow(), remoteTopStart)
    XCTAssertEqual(
      counter.count, 0, "Internal remote scrollback movement should not double-scroll.")
    remoteScrollbackSession.terminal.scrollWheel(
      with: try makeScrollEvent(dx: -8, dy: 0, continuous: false))
    XCTAssertEqual(counter.count, 1, "Horizontal gesture must forward even when canScroll is true.")
    for _ in 0..<25 {
      remoteScrollbackSession.terminal.scrollWheel(
        with: try makeScrollEvent(dx: 0, dy: 12, continuous: false))
    }
    XCTAssertEqual(remoteScrollbackSession.terminal.getTerminal().getTopVisibleRow(), 0)
    XCTAssertGreaterThan(
      counter.count, 1, "Vertical scroll past top of remote scrollback must forward to parent.")

    if let evidenceDir {
      let summary: [String: Any] = [
        "grid": "120x40",
        "relay_size": "\(Int(relaySize.width))x\(Int(relaySize.height))",
        "size_checks": sizeMetrics,
        "pty_received_hex": receivedHex,
        "ctrl_bracket_closed": ctrlClosed,
        "disconnect_closed": closeObserved,
        "local_terminal_scrollback_and_resize_preserved": true,
        "private_store_transcript_leak": false,
      ]
      let json = try JSONSerialization.data(
        withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
      try json.write(
        to: evidenceDir.appendingPathComponent("pr38_repaired_native_validation_summary.json"),
        options: .atomic)
    }

    await model.shutdown()
  }

  func testProtectedTerminalKeepsAlternateScreenPromptThroughCollapsedLayout() {
    let session = ProtectedTerminalSession()
    let viewport = ProtectedTerminalViewport(terminal: session.terminal)
    viewport.setFrameSize(NSSize(width: 720, height: 320))
    viewport.layoutSubtreeIfNeeded()
    let emulator = session.terminal.getTerminal()
    let originalCols = emulator.cols
    let originalRows = emulator.rows
    session.terminal.dataReceived(
      slice: Array(
        "\u{1B}[?1049h\u{1B}[H1) Key\r\n2) OAuth\r\n3) Clear\r\nSelect an option: ".utf8)[...])

    for size in [NSSize(width: 20, height: 20), NSSize(width: 720, height: 72)] {
      viewport.setFrameSize(size)
      viewport.layoutSubtreeIfNeeded()
      XCTAssertEqual(emulator.cols, originalCols)
      XCTAssertEqual(emulator.rows, originalRows)
    }

    viewport.setFrameSize(NSSize(width: 800, height: 320))
    viewport.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(emulator.cols, originalCols)
    XCTAssertEqual(emulator.rows, originalRows)
    let options = ["1) Key", "2) OAuth", "3) Clear", "Select an option: "]
    for (row, option) in options.enumerated() {
      let text = String((0..<option.count).compactMap { emulator.getCharacter(col: $0, row: row) })
      XCTAssertEqual(text, option)
    }
  }

  func testProtectedCodexAssistanceFocusesTerminalAndForwardsMenuKeys() async throws {
    let executable = directory.appendingPathComponent("fixture-cli")
    let script = #"""
      #!/bin/sh
      set -eu
      dir=$(dirname "$0")
      case " $* " in
        *" assistance open grant_fixture --ttl 300 --provider codex "*)
          test -t 0 && test -t 1 || exit 9
          stty -echo
          : > "$dir/ready"
          IFS= read -r selection
          test "$selection" = 2 || exit 10
          : > "$dir/accepted"
          ;;
        *" assistance status op_fixture_signin "*)
          test -e "$dir/accepted" || exit 11
          printf '%s\n' '{"ok":true,"data":{"id":"session_fixture","grant_id":"grant_fixture","state":"closed"},"warnings":[]}'
          ;;
        *) exit 12 ;;
      esac
      """#
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let session = ProtectedTerminalSession()
    let invocation = try ProtectedInvocation(
      settings: .init(executable: executable.path),
      mutation: Mutation(
        .assistanceOpen, target: "grant_fixture",
        body: .object([
          "provider": .string("codex"), "mode": .string("tmux"), "purpose": .string("authentication"),
        ])), operationID: "op_fixture_signin")
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 440), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: ScrollView { ProtectedSessionContent(session: session) })
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let task = Task { try await session.run(invocation) }
    defer {
      task.cancel()
      session.cancel()
      window.close()
    }
    let ready = directory.appendingPathComponent("ready").path
    for _ in 0..<200 {
      if FileManager.default.fileExists(atPath: ready), window.firstResponder === session.terminal {
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard window.firstResponder === session.terminal, FileManager.default.fileExists(atPath: ready)
    else { return XCTFail("The protected assistance terminal did not receive focus and start.") }
    for (text, code) in [("2", UInt16(19)), ("\r", UInt16(36))] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
      window.firstResponder?.keyDown(with: event)
    }
    for _ in 0..<200 {
      if !session.running { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard !session.running else { return XCTFail("The fixture did not receive the menu choice.") }
    let result = try await task.value
    XCTAssertEqual(result.data["state"]?.string, "closed")
    XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("accepted").path))
  }

  func testProtectedCLIActuallyRunsWithPTYWithoutSavingTranscript() async throws {
    let executable = directory.appendingPathComponent("fixture-cli")
    let script = """
      #!/bin/sh
      case "$*" in
        *"agent add-status"*)
          printf '%s\\n' '{"ok":true,"data":{"operation_id":"op_pty_fixture","installed":true,"enrolled":true,"connected":true,"mode":"ai"},"warnings":[]}'
          ;;
        *)
          case " $* " in *" --via-foundation "*) ;; *) exit 7 ;; esac
          test -t 0 && test -t 1 && test -t 2 || exit 6
          printf '%s\\n' 'Fictional protected terminal, no credentials.'
          ;;
      esac
      """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    var draft = AgentAdditionDraft()
    draft.name = "Fixture"
    draft.host = "192.0.2.10"
    draft.user = "worker"
    draft.viaFoundation = true
    let session = ProtectedTerminalSession()
    let invocation = try ProtectedInvocation(
      settings: .init(executable: executable.path), mutation: draft.mutation(),
      operationID: "op_pty_fixture")
    let result = try await session.run(invocation)
    XCTAssertEqual(result.data["connected"]?.boolean, true)
    XCTAssertEqual(result.operationID, "op_pty_fixture")
    XCTAssertFalse(session.running)
    XCTAssertNil(session.bootstrapURL)
    session.erase()
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: directory.path), ["fixture-cli"])
  }

  func testProtectedCLINormalizesWaitpidExitStatusOnPreInstallFailure() async throws {
    XCTAssertNil(ProtectedTerminalSession.normalizeExitStatus(nil))
    XCTAssertEqual(ProtectedTerminalSession.normalizeExitStatus(0), 0)
    XCTAssertEqual(ProtectedTerminalSession.normalizeExitStatus(6), 6)
    XCTAssertEqual(ProtectedTerminalSession.normalizeExitStatus(1536), 6)
    XCTAssertEqual(ProtectedTerminalSession.normalizeExitStatus(15), 15)

    var matcher = SafeAdditionDiagnosticMatcher()
    matcher.receive(Array("macagent@192.168.86.37's password: secret\r\n".utf8)[...])
    XCTAssertNil(matcher.lastReason)
    matcher.receive(
      Array(
        "Error: /Users/macagent/.foundation already exists on target; clean up first.\r\n".utf8)[
          ...])
    XCTAssertEqual(
      matcher.lastReason,
      "Error: /Users/macagent/.foundation already exists on target; clean up first.")

    let env = ProtectedTerminalSession.sanitizedEnvironment(
      from: [
        "HOME": "/Users/test",
        "SSH_ASKPASS": "/tmp/askpass",
        "SSH_ASKPASS_REQUIRE": "force",
        "COPILOT_ASKPASS_ENDPOINT": "http://127.0.0.1:9999",
        "DISPLAY": ":0",
        "SSH_AUTH_SOCK": "/tmp/agent.sock",
      ],
      includeSSHAgent: false)
    XCTAssertTrue(env.contains("HOME=/Users/test"))
    XCTAssertTrue(env.contains("TERM=xterm-256color"))
    XCTAssertFalse(
      env.contains {
        $0.contains("ASKPASS") || $0.hasPrefix("DISPLAY=") || $0.hasPrefix("SSH_AUTH_SOCK=")
      })

    let executable = directory.appendingPathComponent("fixture-cli-fail")
    let script = """
      #!/bin/sh
      case "$*" in
        *"agent add-status"*)
          printf '%s\\n' '{"ok":true,"data":{"operation_id":"op_pty_preinstall","stage":"created","installed":false,"enrolled":false,"connected":false},"warnings":[]}'
          ;;
        *)
          exit 6
          ;;
      esac
      """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    var draft = AgentAdditionDraft()
    draft.name = "Fixture"
    draft.host = "192.0.2.10"
    draft.user = "worker"
    let session = ProtectedTerminalSession()
    let invocation = try ProtectedInvocation(
      settings: .init(executable: executable.path), mutation: draft.mutation(),
      operationID: "op_pty_preinstall")
    do {
      _ = try await session.run(invocation)
      XCTFail("Expected prerequisite failure")
    } catch let error as CLIFailure {
      XCTAssertEqual(error.code, "prerequisite")
      XCTAssertTrue(
        error.message.contains("exit status 6)"),
        "Expected normalized exit status 6 in message, got: \(error.message)")
    }
  }

  func testNativeMacEditorAndSessionCatalogValidateModelOptionsAndPreserveEnvironmentView()
    async throws
  {
    let target = PreviewIDs.atlas
    let preview = PreviewCLI()
    let validCatalog = try await preview.query(ReadQuery(.modelOptions, id: target)).data
    let basisAgent = try await preview.query(ReadQuery(.agent, id: target)).data
    let now = Int64(Date().timeIntervalSince1970)
    let mismatchCatalog = JSONValue.object([
      "agent_id": .string(PreviewIDs.mira),
      "server_observed_at": .integer(now),
      "computers": validCatalog["computers"] ?? .array([]),
    ])
    let unauthenticatedCatalog = JSONValue.object([
      "agent_id": .string(target),
      "server_observed_at": .integer(now),
      "computers": .array([
        .object([
          "binding_id": .string(target),
          "device_name": .string("Fictional preview computer"),
          "generation": .integer(2),
          "received_at": .integer(now),
          "stale": .bool(false),
          "observation": .object([
            "version": .integer(1),
            "observed_at": .integer(now),
            "providers": .array([
              .object([
                "provider": .string("codex"),
                "authentication": .string("login-required"),
                "observed_at": .integer(now),
                "models": .array([.string("invalid-unauthenticated-model")]),
              ])
            ]),
          ]),
        ])
      ]),
    ])

    let cli = UIModelOptionsFixtureCLI(catalog: validCatalog)
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("model-options-ui")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agent, id: target))
    await model.load(ReadQuery(.environment, id: target))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 780, height: 860),
      styleMask: [.titled], backing: .buffered, defer: false)

    func accessibilityElements(in root: Any) -> [any NSAccessibilityElementProtocol] {
      var found: [any NSAccessibilityElementProtocol] = []
      let children: [Any]
      if let view = root as? NSView {
        children = (view.accessibilityChildren() ?? []) + view.subviews
      } else if let obj = root as? NSObject {
        children =
          (obj.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren))
            ? (obj as? any NSAccessibilityProtocol)?.accessibilityChildren() : nil) ?? []
      } else {
        children = []
      }
      for child in children {
        if let element = child as? any NSAccessibilityElementProtocol {
          found.append(element)
        }
        found.append(contentsOf: accessibilityElements(in: child))
      }
      return found
    }

    func maybeSaveEvidence(_ view: NSView, name: String) throws {
      guard
        let dir = ProcessInfo.processInfo.environment["FOUNDATION_MODEL_OPTIONS_EVIDENCE_DIR"],
        !dir.isEmpty
      else { return }
      let folder = URL(fileURLWithPath: dir, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let bitmap = try captureRetinaBitmap(view)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }

    var copilotBasis = basisAgent.object ?? [:]
    copilotBasis["preferences"] = .object([
      "provider": .string("copilot"),
      "model": .string("preview-model"),
      "revision": .integer(1),
    ])
    let request = EditorRequest(.preferences, target: target, basis: .object(copilotBasis))

    // 1. Valid authenticated catalog in EditorView and SessionCatalog.
    let editorValid = host(EditorView(model: model, request: request), in: window)
    editorValid.frame = NSRect(x: 0, y: 0, width: 780, height: 860)
    editorValid.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    editorValid.layoutSubtreeIfNeeded()
    let validText = try renderedText(editorValid).lowercased()
    XCTAssertTrue(
      validText.contains("copilot") && validText.contains("preview-model"),
      "Expected authenticated provider and model in EditorView, got: \(validText)")
    XCTAssertFalse(validText.contains("incompatible:"))
    XCTAssertFalse(validText.contains("no current provider choices"))
    try maybeSaveEvidence(editorValid, name: "macos-editor-valid-catalog")

    let catalogValid = host(
      SessionCatalog(model: model, target: target, provider: "copilot").padding(20), in: window)
    catalogValid.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
    catalogValid.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(220))
    let catalogValidText = try renderedText(catalogValid).lowercased()
    XCTAssertTrue(
      catalogValidText.contains("verified") && catalogValidText.contains("1 available models"),
      "Expected verified catalog in SessionCatalog, got: \(catalogValidText)")
    XCTAssertFalse(catalogValidText.contains("incompatible:"))
    try maybeSaveEvidence(catalogValid, name: "macos-session-catalog-valid")

    // 2. Unauthenticated provider attributing models: explicit error and no selectable invalid entries.
    await cli.setCatalog(unauthenticatedCatalog)
    var unauthBasis = basisAgent.object ?? [:]
    unauthBasis["preferences"] = .object([
      "provider": .string("codex"),
      "model": .string("invalid-unauthenticated-model"),
      "revision": .integer(1),
    ])
    let unauthRequest = EditorRequest(.preferences, target: target, basis: .object(unauthBasis))
    let editorUnauth = host(EditorView(model: model, request: unauthRequest), in: window)
    editorUnauth.frame = NSRect(x: 0, y: 0, width: 780, height: 860)
    editorUnauth.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    editorUnauth.layoutSubtreeIfNeeded()
    let unauthText = try renderedText(editorUnauth).lowercased()
    XCTAssertTrue(
      unauthText.contains("contradicts authentication"),
      "Expected explicit unauthenticated catalog error in EditorView, got: \(unauthText)")
    XCTAssertTrue(
      unauthText.contains("no current provider choices")
        && unauthText.contains("this choice is unavailable"),
      "Expected empty choices notice and unavailable selection block, got: \(unauthText)")
    XCTAssertFalse(
      unauthText.components(separatedBy: "original reviewed context").first?.contains(
        "invalid-unauthenticated-model") == true,
      "Invalid unauthenticated model must never render in picker controls")
    if let modelPicker = accessibilityElements(in: editorUnauth).first(where: {
      ($0 as? any NSAccessibilityProtocol)?.accessibilityIdentifier()
        == "authenticated-model-picker"
    }) as? any NSAccessibilityProtocol {
      XCTAssertFalse(modelPicker.isAccessibilityEnabled())
    }
    try maybeSaveEvidence(editorUnauth, name: "macos-editor-rejected-unauthenticated")

    let catalogUnauth = host(
      SessionCatalog(model: model, target: target, provider: "codex").padding(20), in: window)
    catalogUnauth.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
    catalogUnauth.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(220))
    let catalogUnauthText = try renderedText(catalogUnauth).lowercased()
    XCTAssertTrue(
      catalogUnauthText.contains("contradicts authentication"),
      "Expected explicit unauthenticated error in SessionCatalog, got: \(catalogUnauthText)")
    XCTAssertFalse(catalogUnauthText.contains("invalid-unauthenticated-model"))
    XCTAssertFalse(catalogUnauthText.contains("available models"))

    // 3. Agent mismatch in EditorView and SessionCatalog: explicit error and zero selectable invalid entries.
    await cli.setCatalog(mismatchCatalog)
    let editorMismatch = host(EditorView(model: model, request: request), in: window)
    editorMismatch.frame = NSRect(x: 0, y: 0, width: 780, height: 860)
    editorMismatch.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    editorMismatch.layoutSubtreeIfNeeded()
    let mismatchText = try renderedText(editorMismatch).lowercased()
    XCTAssertTrue(
      mismatchText.contains("exact agent"),
      "Expected explicit agent mismatch error in EditorView, got: \(mismatchText)")
    XCTAssertTrue(
      mismatchText.contains("no current provider choices")
        && mismatchText.contains("this choice is unavailable"),
      "Expected empty choices and unavailable selection notice on mismatch, got: \(mismatchText)")
    XCTAssertFalse(
      mismatchText.components(separatedBy: "original reviewed context").first?.contains(
        "preview-model") == true,
      "Mismatched agent models must never be selectable in picker controls")
    try maybeSaveEvidence(editorMismatch, name: "macos-editor-rejected-mismatch")

    let catalogMismatch = host(
      SessionCatalog(model: model, target: target, provider: "copilot").padding(20), in: window)
    catalogMismatch.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
    catalogMismatch.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(220))
    let sessionMismatchText = try renderedText(catalogMismatch).lowercased()
    XCTAssertTrue(
      sessionMismatchText.contains("exact agent"),
      "Expected explicit agent mismatch error in SessionCatalog, got: \(sessionMismatchText)")
    XCTAssertFalse(sessionMismatchText.contains("preview-model"))
    XCTAssertFalse(sessionMismatchText.contains("1 available models"))

    // 4. Valid AgentEnvironmentView read remains intact.
    let envView = host(
      ScrollView { AgentEnvironmentView(model: model, agentID: target).padding(20) }, in: window)
    envView.frame = NSRect(x: 0, y: 0, width: 780, height: 860)
    envView.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    let envText = try renderedText(envView).lowercased()
    XCTAssertTrue(
      envText.contains("computer & software") && envText.contains("preview macos")
        && envText.contains("fictional cpu"),
      "Expected valid environment view to render cleanly, got: \(envText)")
    try maybeSaveEvidence(envView, name: "macos-environment-preserved")

    window.contentView = nil
    await model.shutdown()
  }

  func testSharingReviewProtectionFlagsTerminalSwitchingHeadlessScreensAndDelegateDenial()
    async throws
  {
    let headlessID = "agent_11111111111111111111111111111111"
    let displayID = "agent_22222222222222222222222222222222"
    let delegateID = PreviewIDs.ember

    let terminals: [JSONValue] = [
      .object([
        "id": .string("execution"),
        "name": .string("Execution mirror"),
        "generation": .string("terminal_gen_exec"),
        "kind": .string("execution"),
        "can_input": .bool(false),
        "protected": .bool(false),
      ]),
      .object([
        "id": .string("shell"),
        "name": .string("Managed shell"),
        "generation": .string("terminal_gen_shell"),
        "kind": .string("shell"),
        "can_input": .bool(true),
        "protected": .bool(false),
      ]),
      .object([
        "id": .string("cred-shell"),
        "name": .string("Credential shell"),
        "generation": .string("terminal_gen_cred"),
        "kind": .string("shell"),
        "can_input": .bool(true),
        "protected": .bool(true),
      ]),
    ]

    let founderCLI = SyntheticSharingReviewCLI(
      founder: true,
      headlessID: headlessID,
      displayID: displayID,
      delegateID: delegateID,
      terminals: terminals)
    let founderModel = AppModel(
      settings: .init(executable: "/synthetic-sharing-fixture"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("sharing-founder")),
      client: founderCLI)
    founderModel.setVisible(true)
    await founderModel.connect()
    await founderModel.load(ReadQuery(.agents))
    await founderModel.load(ReadQuery(.grants))
    await founderModel.load(ReadQuery(.sharing, id: headlessID))
    await founderModel.load(ReadQuery(.sharingSessions, id: headlessID))
    await founderModel.load(ReadQuery(.sharing, id: displayID))
    await founderModel.load(ReadQuery(.sharingSessions, id: displayID))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
      styleMask: [.titled], backing: .buffered, defer: false)

    func accessibilityElements(in root: Any) -> [any NSAccessibilityElementProtocol] {
      var found: [any NSAccessibilityElementProtocol] = []
      let children: [Any]
      if let view = root as? NSView {
        children = (view.accessibilityChildren() ?? []) + view.subviews
      } else if let obj = root as? NSObject {
        children =
          (obj.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren))
            ? (obj as? any NSAccessibilityProtocol)?.accessibilityChildren() : nil) ?? []
      } else {
        children = []
      }
      for child in children {
        if let element = child as? any NSAccessibilityElementProtocol {
          found.append(element)
        }
        found.append(contentsOf: accessibilityElements(in: child))
      }
      return found
    }

    func saveSharingEvidence(_ view: NSView, name: String) throws {
      guard
        let dir = ProcessInfo.processInfo.environment["FOUNDATION_SHARING_EVIDENCE_DIR"],
        !dir.isEmpty
      else { return }
      let folder = URL(fileURLWithPath: dir, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let bitmap = try captureRetinaBitmap(view)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }

    func renderSharing(
      model: AppModel, target: String, section: SharingReview.Section = .live,
      evidenceName: String? = nil,
      onOpen: @escaping (String, String) -> Void = { _, _ in }
    ) async throws -> (review: SharingReview, text: String) {
      let review = SharingReview(model: model, target: target, section: section, open: onOpen)
      let view = host(ScrollView { review.padding(24) }, in: window)
      view.frame = NSRect(x: 0, y: 0, width: 760, height: 680)
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(180))
      view.layoutSubtreeIfNeeded()
      if let evidenceName {
        try saveSharingEvidence(view, name: evidenceName)
      }
      return (review, try renderedText(view))
    }

    func selectTerminal(
      on target: String, terminalID: String, protect: Bool, model: AppModel
    ) async throws {
      let currentRev = model.resource(ReadQuery(.sharing, id: target)).value?["revision"]?.integer
      _ = try await model.perform(
        Mutation(
          .sharingSelect,
          target: target,
          body: .object([
            "mode": .string("tmux"),
            "resource_id": .string(terminalID),
            "protected": .bool(protect),
            "reason": .string("Synthetic terminal selection check"),
          ]),
          revision: currentRev))
      await model.load(ReadQuery(.sharing, id: target), fresh: true)
    }

    // 1. Neither protection flag on headless target (global=false, intrinsic=false on "execution"):
    //    ordinary terminal controls active, headless screen actions hidden, protect prompt visible.
    var openedPair: (String, String)?
    let step1 = try await renderSharing(
      model: founderModel, target: headlessID,
      evidenceName: "macos-sharing-unprotected-headless"
    ) { target, mode in
      openedPair = (target, mode)
    }
    let p1 = step1.review.presentation
    XCTAssertTrue(p1.available)
    XCTAssertFalse(p1.selectionProtected)
    XCTAssertFalse(p1.selectedTerminalProtected)
    XCTAssertFalse(p1.showsFounderOnlyShield)
    XCTAssertTrue(p1.showsProtectPrompt)
    XCTAssertEqual(p1.terminal.selectedID, "execution")
    XCTAssertEqual(p1.terminal.choices.map(\.id), ["execution", "shell", "cred-shell"])
    XCTAssertTrue(p1.terminal.showsViewButton)
    XCTAssertTrue(p1.terminal.viewButtonEnabled)
    XCTAssertTrue(p1.terminal.showsOptionsMenu)
    XCTAssertTrue(p1.terminal.optionsMenuEnabled)
    XCTAssertEqual(p1.terminal.protectionToggle, .protectForCredentialEntry)
    XCTAssertTrue(p1.screen.choices.isEmpty)
    XCTAssertEqual(p1.screen.selectedID, "")
    XCTAssertFalse(p1.screen.showsViewButton)
    XCTAssertFalse(p1.screen.showsOptionsMenu)
    XCTAssertFalse(p1.screen.optionsMenuEnabled)
    XCTAssertNil(p1.screen.protectionToggle)
    XCTAssertNotNil(p1.screen.unavailableReason)
    let text1 = step1.text.lowercased()
    XCTAssertTrue(text1.contains("execution mirror"), text1)
    XCTAssertTrue(text1.contains("view terminal"), text1)
    XCTAssertTrue(text1.contains("protect the resource before entering credentials"), text1)
    XCTAssertFalse(text1.contains("human founder only"), text1)
    XCTAssertFalse(text1.contains("view screen"), text1)
    XCTAssertFalse(text1.contains("choose screen"), text1)
    XCTAssertNil(openedPair)

    // 2. Intrinsic terminal protection ONLY (global=false, switch to "cred-shell" intrinsic=true):
    //    shows human Founder-only shield and never offers selection-based protection removal.
    try await selectTerminal(
      on: headlessID, terminalID: "cred-shell", protect: false, model: founderModel)
    let step2 = try await renderSharing(
      model: founderModel, target: headlessID,
      evidenceName: "macos-sharing-intrinsic-protected-headless")
    let p2 = step2.review.presentation
    XCTAssertFalse(p2.selectionProtected)
    XCTAssertTrue(p2.selectedTerminalProtected)
    XCTAssertTrue(p2.showsFounderOnlyShield)
    XCTAssertFalse(p2.showsProtectPrompt)
    XCTAssertEqual(p2.terminal.selectedID, "cred-shell")
    XCTAssertNil(
      p2.terminal.protectionToggle,
      "Intrinsic terminal protection must never offer selection-based unprotect or redundant protect"
    )
    XCTAssertFalse(p2.screen.showsViewButton)
    XCTAssertFalse(p2.screen.showsOptionsMenu)
    XCTAssertNil(p2.screen.protectionToggle)
    let text2 = step2.text.lowercased()
    XCTAssertTrue(text2.contains("credential shell"), text2)
    XCTAssertTrue(
      text2.contains("credential protection on") && text2.contains("human founder only"), text2)
    XCTAssertFalse(text2.contains("protect the resource before entering credentials"), text2)
    XCTAssertFalse(text2.contains("view screen"), text2)
    XCTAssertFalse(text2.contains("choose screen"), text2)

    // 3. Switch from intrinsically protected "cred-shell" to ordinary "shell" with global=false:
    //    shield clears and ordinary protect option returns.
    try await selectTerminal(
      on: headlessID, terminalID: "shell", protect: false, model: founderModel)
    let step3 = try await renderSharing(model: founderModel, target: headlessID)
    let p3 = step3.review.presentation
    XCTAssertFalse(p3.selectionProtected)
    XCTAssertFalse(p3.selectedTerminalProtected)
    XCTAssertFalse(p3.showsFounderOnlyShield)
    XCTAssertTrue(p3.showsProtectPrompt)
    XCTAssertEqual(p3.terminal.selectedID, "shell")
    XCTAssertEqual(p3.terminal.protectionToggle, .protectForCredentialEntry)

    // 4. Global selection protection ONLY (global=true, "shell" intrinsic=false):
    //    shows human Founder-only shield, offers Allow approved viewers on ordinary terminal,
    //    and still hides all screen actions on headless target (even with stale screen_id).
    await founderCLI.injectStaleScreenIDOnHeadless("stale-headless-display")
    try await selectTerminal(
      on: headlessID, terminalID: "shell", protect: true, model: founderModel)
    let step4 = try await renderSharing(
      model: founderModel, target: headlessID,
      evidenceName: "macos-sharing-global-protected-headless")
    let p4 = step4.review.presentation
    XCTAssertTrue(p4.selectionProtected)
    XCTAssertFalse(p4.selectedTerminalProtected)
    XCTAssertTrue(p4.showsFounderOnlyShield)
    XCTAssertFalse(p4.showsProtectPrompt)
    XCTAssertEqual(p4.terminal.protectionToggle, .allowApprovedViewers)
    XCTAssertEqual(p4.screen.selectedID, "")
    XCTAssertFalse(p4.screen.showsViewButton)
    XCTAssertFalse(p4.screen.showsOptionsMenu)
    XCTAssertNil(p4.screen.protectionToggle)
    let text4 = step4.text.lowercased()
    XCTAssertTrue(text4.contains("managed shell"), text4)
    XCTAssertTrue(text4.contains("human founder only"), text4)
    XCTAssertFalse(text4.contains("view screen"), text4)
    XCTAssertFalse(text4.contains("choose screen"), text4)

    // 5. BOTH protection flags TOGETHER (global=true AND switch to "cred-shell" intrinsic=true):
    //    shows human Founder-only shield and still omits terminal protection removal toggle.
    try await selectTerminal(
      on: headlessID, terminalID: "cred-shell", protect: true, model: founderModel)
    let step5 = try await renderSharing(
      model: founderModel, target: headlessID,
      evidenceName: "macos-sharing-both-protected-headless")
    let p5 = step5.review.presentation
    XCTAssertTrue(p5.selectionProtected)
    XCTAssertTrue(p5.selectedTerminalProtected)
    XCTAssertTrue(p5.showsFounderOnlyShield)
    XCTAssertFalse(p5.showsProtectPrompt)
    XCTAssertNil(
      p5.terminal.protectionToggle,
      "Even when global protection is also enabled, intrinsic terminal protection cannot be removed via selection change"
    )
    let text5 = step5.text.lowercased()
    XCTAssertTrue(text5.contains("credential shell") && text5.contains("human founder only"), text5)

    // 6. Switch back from "cred-shell" to ordinary "shell" while global=true, then clear global protection.
    try await selectTerminal(
      on: headlessID, terminalID: "shell", protect: p5.selectionProtected, model: founderModel)
    let step6a = try await renderSharing(model: founderModel, target: headlessID)
    XCTAssertTrue(step6a.review.presentation.selectionProtected)
    XCTAssertFalse(step6a.review.presentation.selectedTerminalProtected)
    XCTAssertTrue(step6a.review.presentation.showsFounderOnlyShield)
    XCTAssertEqual(step6a.review.presentation.terminal.protectionToggle, .allowApprovedViewers)

    try await selectTerminal(
      on: headlessID, terminalID: "shell", protect: false, model: founderModel)
    let step6b = try await renderSharing(model: founderModel, target: headlessID)
    XCTAssertFalse(step6b.review.presentation.showsFounderOnlyShield)
    XCTAssertEqual(
      step6b.review.presentation.terminal.protectionToggle, .protectForCredentialEntry)

    // 7. Display-equipped target preserves screen viewing & options alongside terminal protection.
    try await selectTerminal(
      on: displayID, terminalID: "cred-shell", protect: false, model: founderModel)
    let step7 = try await renderSharing(
      model: founderModel, target: displayID,
      evidenceName: "macos-sharing-display-target")
    let p7 = step7.review.presentation
    XCTAssertTrue(p7.showsFounderOnlyShield)
    XCTAssertNil(p7.terminal.protectionToggle)
    XCTAssertEqual(p7.screen.selectedID, "display-main")
    XCTAssertTrue(p7.screen.showsViewButton)
    XCTAssertTrue(p7.screen.viewButtonEnabled)
    XCTAssertTrue(p7.screen.showsOptionsMenu)
    XCTAssertTrue(p7.screen.optionsMenuEnabled)
    XCTAssertEqual(p7.screen.protectionToggle, .protectForCredentialEntry)
    let text7 = step7.text.lowercased()
    XCTAssertTrue(text7.contains("view terminal") && text7.contains("view screen"), text7)
    XCTAssertTrue(text7.contains("studio display"), text7)

    // 8. Non-Founder delegate denial with synthetic metadata only:
    //    hides selection menus, disables open/session/approval actions, shows Founder-only shield
    //    and Founder-connection requirement, and rejects all sharing writes in HumanWritePolicy.
    let delegateCLI = SyntheticSharingReviewCLI(
      founder: false,
      headlessID: headlessID,
      displayID: displayID,
      delegateID: delegateID,
      terminals: terminals,
      initialTerminalID: "cred-shell")
    let delegateModel = AppModel(
      settings: .init(executable: "/synthetic-sharing-delegate"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("sharing-delegate")),
      client: delegateCLI)
    delegateModel.setVisible(true)
    await delegateModel.connect()
    await delegateModel.load(ReadQuery(.agents))
    await delegateModel.load(ReadQuery(.grants))
    await delegateModel.load(ReadQuery(.sharing, id: headlessID))
    await delegateModel.load(ReadQuery(.sharingSessions, id: headlessID))

    let step8 = try await renderSharing(
      model: delegateModel, target: headlessID, section: .viewer,
      evidenceName: "macos-sharing-delegate-denied")
    let p8 = step8.review.presentation
    XCTAssertFalse(p8.available)
    XCTAssertTrue(p8.selectedTerminalProtected)
    XCTAssertTrue(p8.showsFounderOnlyShield)
    XCTAssertFalse(p8.showsProtectPrompt)
    XCTAssertFalse(p8.terminal.showsOptionsMenu)
    XCTAssertFalse(p8.terminal.viewButtonEnabled)
    XCTAssertNil(p8.terminal.protectionToggle)
    XCTAssertFalse(p8.screen.showsViewButton)
    XCTAssertFalse(p8.screen.showsOptionsMenu)
    XCTAssertNil(p8.screen.protectionToggle)
    let text8 = step8.text.lowercased()
    XCTAssertTrue(text8.contains("human founder only"), text8)
    XCTAssertTrue(
      text8.contains("viewing requires a founder connection with sharing support"), text8)

    for deniedMutation in [
      Mutation(
        .sharingSelect, target: headlessID,
        body: .object([
          "mode": .string("tmux"), "resource_id": .string("shell"),
          "protected": .bool(false), "reason": .string("Delegate selection attempt"),
        ]), revision: 1),
      Mutation(.sharingOpen, target: headlessID, body: .object(["mode": .string("tmux")])),
      Mutation(.sharingInput, target: "session_synthetic_1", revision: 1),
      Mutation(.sharingReleaseInput, target: "session_synthetic_1", revision: 1),
      Mutation(
        .sharingApprove,
        body: .object([
          "requester_id": .string(delegateID), "target_id": .string(headlessID),
          "mode": .string("both"), "duration_seconds": .integer(3600),
          "reason": .string("Delegate self-approve attempt"),
        ])),
      Mutation(
        .sharingRevoke, target: "grant_synthetic_1",
        body: .object(["reason": .string("Delegate revoke attempt")]), revision: 1),
    ] {
      do {
        if deniedMutation.requiresProtectedTerminal {
          _ = try await delegateModel.perform(deniedMutation, notifyOnSuccess: false) { _ in
            XCTFail("Protected terminal execution must never run for denied delegate")
            return CLIResponse(data: .null, operationID: nil, warnings: [])
          }
        } else {
          _ = try await delegateModel.perform(deniedMutation)
        }
        XCTFail("Expected delegate denial for \(deniedMutation.kind)")
      } catch let error as CLIFailure {
        XCTAssertEqual(error.code, "permission-denied", "\(deniedMutation.kind): \(error)")
        XCTAssertTrue(error.message.contains("Only Founder may operate sharing controls"))
      }
    }

    window.contentView = nil
    await delegateModel.shutdown()
    await founderModel.shutdown()
  }
}

private actor UIModelOptionsFixtureCLI: AgentCLI {
  private let preview = PreviewCLI()
  private var catalog: JSONValue
  init(catalog: JSONValue) { self.catalog = catalog }
  func setCatalog(_ value: JSONValue) { catalog = value }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .modelOptions {
      return CLIResponse(data: catalog, operationID: nil, warnings: [])
    }
    return try await preview.query(query)
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    AsyncThrowingStream { _ in }
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { _ in }
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async { await preview.close() }
}

private actor SyntheticSharingReviewCLI: AgentCLI {
  private let preview: PreviewCLI
  private let headlessID: String
  private let displayID: String
  private let delegateID: String
  private var sharingByAgent: [String: JSONValue]
  private let agentsList: JSONValue
  private let grantsList: JSONValue
  private let sessionsList: JSONValue

  init(
    founder: Bool,
    headlessID: String,
    displayID: String,
    delegateID: String,
    terminals: [JSONValue],
    initialTerminalID: String = "execution"
  ) {
    self.preview = PreviewCLI(founder: founder)
    self.headlessID = headlessID
    self.displayID = displayID
    self.delegateID = delegateID
    let now: Int64 = 1_798_600_000
    self.sharingByAgent = [
      headlessID: .object([
        "agent_id": .string(headlessID),
        "terminals": .array(terminals),
        "terminal_id": .string(initialTerminalID),
        "screen_id": .string(""),
        "terminal_backend": .string("pty"),
        "screen_status": .string("Headless synthetic target has no configured VNC display."),
        "protected": .bool(false),
        "follow_execution": .bool(initialTerminalID == "execution"),
        "revision": .integer(1),
        "selection_revision": .integer(1),
        "server_observed_at": .integer(now),
      ]),
      displayID: .object([
        "agent_id": .string(displayID),
        "terminals": .array(terminals),
        "terminal_id": .string(initialTerminalID),
        "screen_id": .string("display-main"),
        "terminal_backend": .string("pty"),
        "protected": .bool(false),
        "follow_execution": .bool(initialTerminalID == "execution"),
        "revision": .integer(1),
        "selection_revision": .integer(1),
        "server_observed_at": .integer(now),
      ]),
    ]
    self.agentsList = .array([
      .object([
        "id": .string(PreviewIDs.mira),
        "name": .string("Founder"),
        "founder": .bool(true),
        "active": .bool(true),
        "mode": .string("ai"),
        "revision": .integer(1),
        "screens": .array([]),
      ]),
      .object([
        "id": .string(delegateID),
        "name": .string("Ember"),
        "founder": .bool(false),
        "active": .bool(true),
        "mode": .string("ai"),
        "revision": .integer(1),
        "screens": .array([]),
      ]),
      .object([
        "id": .string(headlessID),
        "name": .string("HeadlessWorker"),
        "founder": .bool(false),
        "active": .bool(true),
        "mode": .string("ai"),
        "revision": .integer(1),
        "screens": .array([]),
      ]),
      .object([
        "id": .string(displayID),
        "name": .string("DisplayWorker"),
        "founder": .bool(false),
        "active": .bool(true),
        "mode": .string("ai"),
        "revision": .integer(1),
        "screens": .array([
          .object([
            "id": .string("display-main"),
            "name": .string("Studio Display"),
            "scope": .string("screen"),
            "width": .integer(1470),
            "height": .integer(956),
            "primary": .bool(true),
          ])
        ]),
      ]),
    ])
    self.grantsList = .object([
      "items": .array([
        .object([
          "id": .string("grant_synthetic_1"),
          "purpose": .string("sharing"),
          "requester_id": .string(delegateID),
          "target_id": .string(headlessID),
          "mode": .string("both"),
          "active": .bool(true),
          "expires_at": .integer(now + 14_400),
          "revision": .integer(1),
        ])
      ])
    ])
    self.sessionsList = .array([
      .object([
        "id": .string("session_synthetic_1"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(headlessID),
        "mode": .string("tmux"),
        "state": .string("active"),
        "input_granted": .bool(false),
        "expires_at": .integer(0),
        "revision": .integer(1),
      ])
    ])
  }

  func injectStaleScreenIDOnHeadless(_ staleID: String) {
    guard var record = sharingByAgent[headlessID]?.object else { return }
    record["screen_id"] = .string(staleID)
    sharingByAgent[headlessID] = .object(record)
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .agents:
      return CLIResponse(data: agentsList, operationID: nil, warnings: [])
    case .agent:
      if let found = agentsList.array?.first(where: { $0.id == query.id }) {
        return CLIResponse(data: found, operationID: nil, warnings: [])
      }
    case .sharing:
      if let state = sharingByAgent[query.id] {
        return CLIResponse(data: state, operationID: nil, warnings: [])
      }
    case .sharingSessions:
      return CLIResponse(
        data: query.id == headlessID ? sessionsList : .array([]),
        operationID: nil, warnings: [])
    case .grants:
      return CLIResponse(data: grantsList, operationID: nil, warnings: [])
    case .grant:
      if let item = grantsList["items"]?.array?.first(where: { $0.id == query.id }) {
        return CLIResponse(data: item, operationID: nil, warnings: [])
      }
    case .session:
      if let item = sessionsList.array?.first(where: { $0.id == query.id }) {
        return CLIResponse(data: item, operationID: nil, warnings: [])
      }
    case .help:
      let response = try await preview.query(query)
      var help = response.data.object ?? [:]
      var commands = help["commands"]?.array ?? []
      commands += [
        "share open", "share status", "share select", "share approve", "share revoke",
        "share input", "share release-input", "share show", "share sessions",
      ].map(JSONValue.string)
      help["commands"] = .array(commands)
      return CLIResponse(data: .object(help), operationID: nil, warnings: [])
    default:
      break
    }
    return try await preview.query(query)
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    guard mutation.kind == .sharingSelect else {
      throw CLIFailure.invalid("SyntheticSharingReviewCLI only mutates sharingSelect.")
    }
    guard var record = sharingByAgent[mutation.target]?.object else {
      throw CLIFailure(code: "not-found", message: "Unknown synthetic sharing target.")
    }
    let mode = mutation.body["mode"]?.string ?? ""
    let resourceID = mutation.body["resource_id"]?.string ?? ""
    if mode == "tmux" {
      record["terminal_id"] = .string(resourceID)
      record["follow_execution"] = .bool(resourceID == "execution")
    } else if mode == "vnc" {
      record["screen_id"] = .string(resourceID)
    }
    if let prot = mutation.body["protected"]?.boolean {
      record["protected"] = .bool(prot)
    }
    let nextRev = (record["revision"]?.integer ?? 1) + 1
    let nextSelRev = (record["selection_revision"]?.integer ?? 1) + 1
    record["revision"] = .integer(nextRev)
    record["selection_revision"] = .integer(nextSelRev)
    let updated = JSONValue.object(record)
    sharingByAgent[mutation.target] = updated
    return CLIResponse(data: updated, operationID: operationID, warnings: [])
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    AsyncThrowingStream { _ in }
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { _ in }
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async { await preview.close() }
}
