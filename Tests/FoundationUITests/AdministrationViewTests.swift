import AppKit
import Foundation
import FoundationCore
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
}
