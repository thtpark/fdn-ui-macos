import AppKit
import FoundationCore
import Observation
@preconcurrency import SwiftTerm
import SwiftUI
import WebKit

struct ViewerBootstrap: Sendable {
  private var pending: [UInt8] = []

  mutating func receive(_ bytes: ArraySlice<UInt8>) -> URL? {
    for byte in bytes {
      if byte == 10 {
        defer { pending.removeAll(keepingCapacity: true) }
        let line = String(decoding: pending, as: UTF8.self).trimmingCharacters(
          in: .whitespacesAndNewlines)
        if let url = URL(string: line), Self.valid(url) { return url }
      } else {
        if pending.count >= 4096 { pending.removeFirst() }
        pending.append(byte)
      }
    }
    return nil
  }

  static func valid(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme == "http", parts.host == "127.0.0.1",
      let port = parts.port, (1...65535).contains(port),
      parts.user == nil, parts.password == nil, parts.fragment == nil,
      parts.path == "/bootstrap", let query = parts.queryItems, query.count == 1,
      query[0].name == "key", let key = query[0].value,
      key.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
    else { return false }
    return true
  }
}

@MainActor
private final class HumanTerminalDelegate: NSObject, @preconcurrency TerminalViewDelegate {
  weak var terminal: HumanTerminalView?
  var openLink: ((URL) -> Void)?

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    terminal?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
  }
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    terminal?.send(source: source, data: data)
  }
  func scrolled(source: TerminalView, position: Double) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  func clipboardCopy(source: TerminalView, content: Data) {}
  func clipboardRead(source: TerminalView) -> Data? { nil }
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    guard let url = URL(string: link), url.scheme == "https", url.user == nil, url.password == nil
    else { return }
    openLink?(url)
  }
}

@MainActor
final class HumanTerminalView: LocalProcessTerminalView {
  var protectedOutput: ((ArraySlice<UInt8>) -> Void)?
  override func dataReceived(slice: ArraySlice<UInt8>) {
    super.dataReceived(slice: slice)
    protectedOutput?(slice)
  }
}

@MainActor @Observable
final class ProtectedTerminalSession: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
  let terminal = HumanTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 420))
  private(set) var running = false
  private(set) var bootstrapURL: URL?
  var humanURL: URL?
  private(set) var operationID: String?
  private(set) var browserFailure: String?
  private(set) var controlFailure: String?
  @ObservationIgnored private let humanDelegate = HumanTerminalDelegate()
  @ObservationIgnored private var bootstrap = ViewerBootstrap()
  @ObservationIgnored private var completion: CheckedContinuation<Int32?, Never>?
  @ObservationIgnored private var vnc = false
  @ObservationIgnored private var stopping: Task<Void, Never>?

  override init() {
    super.init()
    terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    terminal.processDelegate = self
    humanDelegate.terminal = terminal
    humanDelegate.openLink = { [weak self] url in self?.humanURL = url }
    terminal.terminalDelegate = humanDelegate
    terminal.setHostLogging(directory: nil)
    terminal.protectedOutput = { [weak self] bytes in
      guard let self, self.vnc, self.bootstrapURL == nil else { return }
      if let url = self.bootstrap.receive(bytes) { self.bootstrapURL = url }
    }
  }

  func run(_ invocation: ProtectedInvocation) async throws -> CLIResponse {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    guard FileManager.default.isExecutableFile(atPath: invocation.settings.executable) else {
      throw CLIFailure.invalid("The selected agent-cli is not executable.")
    }
    vnc = invocation.vnc
    operationID = invocation.operationID
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        terminal.startProcess(
          executable: invocation.settings.executable, args: invocation.arguments,
          environment: environment.map { "\($0.key)=\($0.value)" })
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    let query = ReadQuery(
      invocation.kind == .agentAdd
        ? .additionStatus : (invocation.kind == .sharingOpen ? .sharingStatus : .assistanceStatus),
      id: invocation.operationID)
    let inspection = try Invocation(settings: invocation.settings, command: query.arguments())
    let output = try await NativeProcessRunner().run(inspection, onLine: nil)
    let result = try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)
    try query.validate(result.data)
    if invocation.kind == .agentAdd {
      guard status == 0, result.data["connected"]?.boolean == true,
        result.data["installed"]?.boolean == true, result.data["enrolled"]?.boolean == true
      else {
        let stage = result.data["stage"]?.string ?? ""
        let installed = result.data["installed"]?.boolean == true
        let enrolled = result.data["enrolled"]?.boolean == true
        let uncertain = result.data["uncertain_native_stage"]?.string ?? ""
        if stage == "created" && !installed && !enrolled && uncertain.isEmpty {
          throw CLIFailure(
            code: "prerequisite",
            message:
              "Pre-installation check failed before any changes were made on the target computer (stage: created, exit status \(status ?? -1)). Review the error line in the terminal above — common causes: no published GitHub release tag matching the running Foundation server version, existing ~/.foundation on target, SSH login refusal, or missing target user service domain."
          )
        }
        throw CLIFailure(
          code: "unavailable",
          message:
            "Agent addition is not verified complete. Inspect the retained operation; do not repeat installation."
        )
      }
    } else {
      guard
        (invocation.kind == .sharingOpen
          ? result.data["target_id"]?.string : result.data["grant_id"]?.string) == invocation.target
      else {
        throw CLIFailure.protocolError("Viewer inspection belongs to another assistance grant.")
      }
      guard
        ["closed", "expired", "denied", "revoked", "failed"].contains(
          result.data["state"]?.string ?? "")
      else {
        throw CLIFailure(
          code: "unavailable",
          message:
            "The viewer ended without verified session closure. Inspect the retained operation before reconnecting."
        )
      }
    }
    return CLIResponse(data: result.data, operationID: invocation.operationID, warnings: [])
  }

  static func isAllowedLocalProviderCommand(_ command: [String]) -> Bool {
    switch command {
    case ["provider", "update", "--provider", "codex"],
      ["provider", "update", "--provider", "copilot"],
      ["provider", "update", "--provider", "antigravity"],
      ["provider", "login", "--provider", "codex"],
      ["provider", "login", "--provider", "copilot"],
      ["provider", "login", "--provider", "antigravity"],
      ["provider", "login", "--provider", "antigravity", "--gemini-api-key"],
      ["provider", "login", "--provider", "antigravity", "--oauth"],
      ["provider", "login", "--provider", "antigravity", "--clear-api-key"],
      ["local-model", "init", "--quantized"]:
      return true
    default:
      return false
    }
  }

  func runLocalProviderCommand(settings: ConnectionSettings, command: [String]) async throws
    -> Int32
  {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    try settings.validate()
    guard FileManager.default.isExecutableFile(atPath: settings.executable) else {
      throw CLIFailure.invalid("The selected agent-cli is not executable.")
    }
    guard Self.isAllowedLocalProviderCommand(command) else {
      throw CLIFailure.invalid("Unsupported local provider terminal command.")
    }
    let prefix = settings.configuration.isEmpty ? [] : ["--config", settings.configuration]
    let arguments = prefix + command
    vnc = false
    operationID = nil
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        terminal.startProcess(
          executable: settings.executable, args: arguments,
          environment: environment.map { "\($0.key)=\($0.value)" })
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    return status ?? -1
  }

  func disconnect() {
    humanURL = nil
    if vnc {
      bootstrapURL = nil
    } else if running {
      terminal.send(source: terminal, data: [0x1d][...])
    }
    scheduleStop()
  }

  func cancel() {
    humanURL = nil
    bootstrapURL = nil
    signal(SIGTERM)
    scheduleStop()
  }

  private func scheduleStop() {
    stopping?.cancel()
    stopping = Task {
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      guard running else { return }
      signal(SIGTERM)
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      if running { signal(SIGKILL) }
    }
  }

  private func signal(_ value: Int32) {
    let pid = terminal.process.shellPid
    if running && terminal.process.running && pid > 0,
      Darwin.kill(pid, value) != 0, errno != ESRCH
    {
      controlFailure =
        "The owned protected CLI could not be stopped. Keep its original operation and inspect native state; no cleanup was assumed."
    }
  }

  static func normalizeExitStatus(_ status: Int32?) -> Int32? {
    guard let status else { return nil }
    if status >= 256 && (status & 0x7f) == 0 {
      return status >> 8
    }
    return status
  }

  private func finish(_ status: Int32?) {
    running = false
    stopping?.cancel()
    bootstrapURL = nil
    humanURL = nil
    bootstrap = ViewerBootstrap()
    let continuation = completion
    completion = nil
    continuation?.resume(returning: Self.normalizeExitStatus(status))
  }

  func processTerminated(source: TerminalView, exitCode: Int32?) { finish(exitCode) }
  func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
  func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func browserFailed() {
    browserFailure =
      "The protected browser could not load this page. Session access details were not logged."
  }

  func erase() {
    guard !running else {
      cancel()
      return
    }
    terminal.getTerminal().resetToInitialState()
    bootstrapURL = nil
    humanURL = nil
    bootstrap = ViewerBootstrap()
  }
}

@MainActor
final class ProtectedTerminalViewport: NSView {
  let terminal: HumanTerminalView

  init(terminal: HumanTerminalView) {
    self.terminal = terminal
    super.init(frame: terminal.frame)
    addSubview(terminal)
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    // A transient ScrollView measurement can give tmux a collapsed grid,
    // moving the sign-in prompt off its visible screen even after expansion.
    guard bounds.width >= 480, bounds.height >= 240 else { return }
    if terminal.frame != bounds { terminal.frame = bounds }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }
}

struct ProtectedTerminal: NSViewRepresentable {
  let session: ProtectedTerminalSession
  func makeNSView(context: Context) -> ProtectedTerminalViewport {
    ProtectedTerminalViewport(terminal: session.terminal)
  }
  func updateNSView(_ nsView: ProtectedTerminalViewport, context: Context) {}
}

struct ProtectedBrowser: NSViewRepresentable {
  let url: URL
  let loopbackOnly: Bool
  var failed: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = context.coordinator
    view.uiDelegate = context.coordinator
    view.isInspectable = false
    view.load(URLRequest(url: url))
    return view
  }
  func updateNSView(_ view: WKWebView, context: Context) {
    context.coordinator.parent = self
  }
  static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
    view.stopLoading()
    view.loadHTMLString("", baseURL: nil)
    view.navigationDelegate = nil
    view.uiDelegate = nil
  }
  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var parent: ProtectedBrowser
    init(_ parent: ProtectedBrowser) { self.parent = parent }
    func allowed(_ url: URL) -> Bool {
      if parent.loopbackOnly {
        return url.scheme == "http" && url.host == "127.0.0.1" && url.port == parent.url.port
          && url.user == nil && url.password == nil
      }
      return url.scheme == "https" && url.user == nil && url.password == nil
    }
    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard let url = navigationAction.request.url, allowed(url) else {
        parent.failed()
        return .cancel
      }
      return .allow
    }
    func webView(
      _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
      if (error as NSError).code != NSURLErrorCancelled { parent.failed() }
    }
    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: any Error
    ) {
      if (error as NSError).code != NSURLErrorCancelled { parent.failed() }
    }
    func webView(
      _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      if let url = navigationAction.request.url, allowed(url) {
        webView.load(navigationAction.request)
      } else {
        parent.failed()
      }
      return nil
    }
  }
}

struct ProtectedSessionContent: View {
  let session: ProtectedTerminalSession
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "Protected human-only view. No transcript, screenshot, password or one-time code is saved to app drafts or Foundation messages."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let failure = session.browserFailure { ErrorNotice(message: failure) }
      if let failure = session.controlFailure { ErrorNotice(message: failure) }
      if let url = session.bootstrapURL {
        ProtectedBrowser(url: url, loopbackOnly: true, failed: session.browserFailed)
          .id(url).frame(minHeight: 420)
      }
      if let url = session.humanURL {
        HStack {
          Text("Human sign-in browser (temporary session)").font(.headline)
          Spacer()
          Button("Close browser") { session.humanURL = nil }
        }
        ProtectedBrowser(url: url, loopbackOnly: false, failed: session.browserFailed)
          .id(url).frame(minHeight: 420)
      }
      ProtectedTerminal(session: session).frame(maxWidth: .infinity).frame(height: 320)
        .accessibilityLabel("Protected interactive terminal")
    }
  }
}
