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
