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

struct SafeAdditionDiagnosticMatcher: Sendable {
  private var pending: [UInt8] = []
  private(set) var lastReason: String?

  private static let allowedPrefixes = [
    "Error: ",
    "ssh: connect to host ",
    "Permission denied (",
    "Received disconnect from ",
    "Host key verification failed.",
  ]

  mutating func receive(_ bytes: ArraySlice<UInt8>) {
    for byte in bytes {
      if byte == 10 || byte == 13 {
        defer { pending.removeAll(keepingCapacity: true) }
        guard !pending.isEmpty else { continue }
        let line = String(decoding: pending, as: UTF8.self).trimmingCharacters(
          in: .whitespacesAndNewlines)
        let matchesPrefix = Self.allowedPrefixes.contains(where: { line.hasPrefix($0) })
        let matchesPermissionDenied = line.contains(": Permission denied (")
        if matchesPrefix || matchesPermissionDenied, line.count <= 320 {
          lastReason = line
        }
      } else {
        if pending.count >= 512 { pending.removeFirst() }
        pending.append(byte)
      }
    }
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
  func clipboardCopy(source: TerminalView, content: Data) {
    guard let text = String(data: content, encoding: .utf8), !text.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  func clipboardRead(source: TerminalView) -> Data? {
    NSPasteboard.general.string(forType: .string)?.data(using: .utf8)
  }
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    guard let url = URL(string: link), url.scheme == "https", url.user == nil, url.password == nil
    else { return }
    openLink?(url)
  }
}

@MainActor
final class HumanTerminalView: LocalProcessTerminalView {
  // SwiftTerm 1.10.1 seals NSResponder.scrollWheel(with:) as public rather than open.
  // Registering scrollWheel: on HumanTerminalView forwards unhandled remote gestures.
  private static let superScrollWheelIMP: IMP? = {
    let selector = #selector(NSResponder.scrollWheel(with:))
    guard let superMethod = class_getInstanceMethod(LocalProcessTerminalView.self, selector) else {
      return nil
    }
    return method_getImplementation(superMethod)
  }()

  private static let scrollWheelForwardingInstalled: Void = {
    let selector = #selector(NSResponder.scrollWheel(with:))
    guard
      let superMethod = class_getInstanceMethod(LocalProcessTerminalView.self, selector),
      superScrollWheelIMP != nil
    else {
      return
    }
    let impFunction: @convention(c) (AnyObject, Selector, NSEvent) -> Void = {
      receiver, sel, event in
      let receiverBits = UInt(bitPattern: Unmanaged.passUnretained(receiver).toOpaque())
      let eventBits = UInt(bitPattern: Unmanaged.passUnretained(event).toOpaque())
      MainActor.assumeIsolated {
        guard
          let receiverPtr = UnsafeMutableRawPointer(bitPattern: receiverBits),
          let eventPtr = UnsafeMutableRawPointer(bitPattern: eventBits),
          let view = Unmanaged<AnyObject>.fromOpaque(receiverPtr).takeUnretainedValue()
            as? HumanTerminalView
        else {
          return
        }
        let nsEvent = Unmanaged<NSEvent>.fromOpaque(eventPtr).takeUnretainedValue()
        view.handleScrollWheel(nsEvent, selector: sel)
      }
    }
    _ = class_addMethod(
      HumanTerminalView.self,
      selector,
      unsafeBitCast(impFunction, to: IMP.self),
      method_getTypeEncoding(superMethod))
  }()

  static func installScrollWheelForwarding() {
    _ = scrollWheelForwardingInstalled
  }

  var protectedOutput: ((ArraySlice<UInt8>) -> Void)?
  private(set) var relaySize: NSSize?

  func prepareForRemoteTerminal() {
    Self.installScrollWheelForwarding()
    // The worker opens tmux with a 120 x 40 PTY (internal/remote/native.go).
    // The byte relay does not forward window resizes. A shorter local grid
    // scrolls the prompt away when tmux repaints the remaining blank rows.
    guard relaySize == nil else { return }
    getTerminal().resize(cols: 120, rows: 40)
    let size = getOptimalFrameSize().size
    let frameSize = NSSize(width: ceil(size.width), height: ceil(size.height))
    relaySize = frameSize
    setFrameSize(frameSize)
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func dataReceived(slice: ArraySlice<UInt8>) {
    super.dataReceived(slice: slice)
    protectedOutput?(slice)
  }

  private func callSuperScrollWheel(_ event: NSEvent, selector: Selector) {
    guard let superIMP = Self.superScrollWheelIMP else { return }
    typealias SuperScrollWheel = @convention(c) (AnyObject, Selector, NSEvent) -> Void
    let callSuper = unsafeBitCast(superIMP, to: SuperScrollWheel.self)
    callSuper(self, selector, event)
  }

  private func handleScrollWheel(_ event: NSEvent, selector: Selector) {
    guard relaySize != nil else {
      callSuperScrollWheel(event, selector: selector)
      return
    }
    if canScroll, event.deltaY != 0, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
      let topRow = getTerminal().getTopVisibleRow()
      callSuperScrollWheel(event, selector: selector)
      if getTerminal().getTopVisibleRow() != topRow,
        event.scrollingDeltaX == 0, event.deltaX == 0
      {
        return
      }
    }
    nextResponder?.scrollWheel(with: event)
  }
}

@MainActor @Observable
final class ProtectedTerminalSession: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
  let terminal = HumanTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 420))
  let browserBridge = ProtectedBrowserBridge()
  private(set) var running = false
  private(set) var bootstrapURL: URL?
  var humanURL: URL?
  private(set) var operationID: String?
  private(set) var browserFailure: String?
  private(set) var controlFailure: String?
  @ObservationIgnored private let humanDelegate = HumanTerminalDelegate()
  @ObservationIgnored private var bootstrap = ViewerBootstrap()
  @ObservationIgnored private var additionDiagnostic = SafeAdditionDiagnosticMatcher()
  @ObservationIgnored private var trackAdditionDiagnostics = false
  @ObservationIgnored private var completion: CheckedContinuation<Int32?, Never>?
  @ObservationIgnored private var vnc = false
  @ObservationIgnored private var stopping: Task<Void, Never>?

  override init() {
    super.init()
    HumanTerminalView.installScrollWheelForwarding()
    terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    terminal.processDelegate = self
    humanDelegate.terminal = terminal
    humanDelegate.openLink = { [weak self] url in self?.humanURL = url }
    terminal.terminalDelegate = humanDelegate
    terminal.setHostLogging(directory: nil)
    terminal.protectedOutput = { [weak self] bytes in
      guard let self else { return }
      if self.vnc, self.bootstrapURL == nil {
        if let url = self.bootstrap.receive(bytes) { self.bootstrapURL = url }
      } else if self.trackAdditionDiagnostics {
        self.additionDiagnostic.receive(bytes)
      }
    }
  }

  static func sanitizedEnvironment(
    from base: [String: String] = ProcessInfo.processInfo.environment,
    includeSSHAgent: Bool = true
  ) -> [String] {
    var filtered: [String: String] = [:]
    for (key, value) in base {
      let upper = key.uppercased()
      if upper.contains("ASKPASS") || upper == "DISPLAY" || upper.hasPrefix("VSCODE_")
        || upper == "OPENAI_API_KEY" || upper == "CODEX_API_KEY"
      {
        continue
      }
      if !includeSSHAgent && upper == "SSH_AUTH_SOCK" {
        continue
      }
      filtered[key] = value
    }
    filtered["TERM"] = "xterm-256color"
    return filtered.map { "\($0.key)=\($0.value)" }
  }

  func run(_ invocation: ProtectedInvocation) async throws -> CLIResponse {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    guard FileManager.default.isExecutableFile(atPath: invocation.settings.executable) else {
      throw CLIFailure.invalid("The selected agent-cli is not executable.")
    }
    vnc = invocation.vnc
    trackAdditionDiagnostics = invocation.kind == .agentAdd
    additionDiagnostic = SafeAdditionDiagnosticMatcher()
    operationID = invocation.operationID
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let keepAgent =
      invocation.kind != .agentAdd || invocation.arguments.contains("--identity-file")
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        terminal.startProcess(
          executable: invocation.settings.executable, args: invocation.arguments,
          environment: Self.sanitizedEnvironment(includeSSHAgent: keepAgent))
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    if invocation.kind != .sharingOpen {
      try Task.checkCancellation()
    }
    let query = ReadQuery(
      invocation.kind == .agentAdd
        ? .additionStatus : (invocation.kind == .sharingOpen ? .sharingStatus : .assistanceStatus),
      id: invocation.operationID)
    let inspection = try Invocation(settings: invocation.settings, command: query.arguments())
    let output = try await Task.detached {
      try await NativeProcessRunner().run(inspection, onLine: nil)
    }.value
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
        if ["created", "inspected"].contains(stage) && !installed && !enrolled && uncertain.isEmpty
        {
          if let reason = additionDiagnostic.lastReason {
            throw CLIFailure(
              code: "prerequisite",
              message:
                "\(reason) (pre-installation stopped at stage: \(stage), exit status \(status ?? -1); no changes were made on the target computer)."
            )
          }
          throw CLIFailure(
            code: "prerequisite",
            message:
              "Pre-installation check failed before any changes were made on the target computer (stage: \(stage), exit status \(status ?? -1)). Review the error line in the terminal above — common causes: no published GitHub release tag matching the running Foundation server version, existing ~/.foundation on target, SSH login refusal, or missing target user service domain."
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
      ["provider", "login", "--provider", "codex", "--openai-api-key"],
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
        terminal.startProcess(
          executable: settings.executable, args: arguments,
          environment: Self.sanitizedEnvironment())
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    return status ?? -1
  }

  private static func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  func cleanUnenrolledAdditionTarget(
    settings: ConnectionSettings, proposal: Proposal, statusData: JSONValue
  ) async throws {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    guard proposal.mutation.kind == .agentAdd,
      AppModel.isUnenrolledAdditionAttempt(statusData)
    else {
      throw CLIFailure.invalid("Only an unenrolled agent addition can clean up ~/.foundation.")
    }
    let draft = AgentAdditionDraft.from(mutation: proposal.mutation)
    _ = try draft.mutation()
    guard let port = Int(draft.port), (1...65535).contains(port) else {
      throw CLIFailure.invalid("Invalid SSH port.")
    }
    let evidenceDir = statusData["evidence_directory"]?.string ?? ""
    let knownHosts =
      evidenceDir.isEmpty
      ? "/dev/null" : (evidenceDir as NSString).appendingPathComponent("known_hosts")
    let hasPinnedHostKey =
      !evidenceDir.isEmpty
      && ((try? FileManager.default.attributesOfItem(atPath: knownHosts)[.size] as? NSNumber)?
        .intValue ?? 0) > 0
    let strictCheck = hasPinnedHostKey ? "yes" : "ask"

    var sshArgs = [
      "-F", "/dev/null", "-T", "-p", String(port), "-l", draft.user,
      "-o", "StrictHostKeyChecking=\(strictCheck)",
      "-o", "UserKnownHostsFile=\(hasPinnedHostKey ? knownHosts : "/dev/null")",
      "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UpdateHostKeys=no",
      "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
      "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ConnectTimeout=15",
      "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
    ]
    if !draft.identityFile.isEmpty {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-i", draft.identityFile,
        ])
    } else {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
          "-o", "PubkeyAuthentication=no",
          "-o", "PreferredAuthentications=keyboard-interactive,password",
        ])
    }
    if draft.viaFoundation {
      try settings.validate()
      let parts =
        [settings.executable]
        + (settings.configuration.isEmpty ? [] : ["--config", settings.configuration])
        + ["--timeout", "60", "agent", "add-relay", proposal.id]
      let proxy = parts.map { Self.shellQuote($0.replacingOccurrences(of: "%", with: "%%")) }
        .joined(separator: " ")
      sshArgs.insert(contentsOf: ["-o", "ProxyCommand=\(proxy)", "-o", "ProxyUseFdpass=no"], at: 0)
    }
    let opLiteral = Self.shellQuote(proposal.id)
    let remoteScript = """
      set -eu
      if [ ! -e "$HOME/.foundation" ] && [ ! -L "$HOME/.foundation" ]; then
        echo "==> Target $HOME/.foundation is already absent; ready to retry cleanly." >&2
        exit 0
      fi
      if [ ! -f "$HOME/.foundation/addition-operation" ] || [ "$(cat "$HOME/.foundation/addition-operation")" != \(opLiteral) ]; then
        echo "Error: $HOME/.foundation belongs to a different installation; refusing automatic removal." >&2
        exit 6
      fi
      if [ -e "$HOME/.foundation/identity/connection.json" ]; then
        echo "Error: $HOME/.foundation contains an enrolled identity connection; refusing automatic removal." >&2
        exit 6
      fi
      rm -rf "$HOME/.foundation"
      echo "==> Removed unenrolled $HOME/.foundation from aborted operation \(proposal.id)." >&2
      """
    sshArgs.append(draft.host)
    sshArgs.append("/bin/sh -c " + Self.shellQuote(remoteScript))

    vnc = false
    operationID = proposal.id
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let banner =
      "==> Connecting to \(draft.user)@\(draft.host):\(port) (enter password once to remove unenrolled ~/.foundation from \(proposal.id))...\r\n"
    terminal.dataReceived(slice: Array(banner.utf8)[...])
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        terminal.startProcess(
          executable: "/usr/bin/ssh", args: sshArgs,
          environment: Self.sanitizedEnvironment(includeSSHAgent: !draft.identityFile.isEmpty))
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    guard status == 0 else {
      throw CLIFailure(
        code: "unavailable",
        message:
          "Target ~/.foundation cleanup did not complete (exit status \(status ?? -1)). Review the terminal output above and try again."
      )
    }
  }

  private static func loadFounderConnectionProfile(settings: ConnectionSettings) throws -> [String:
    JSONValue]
  {
    var candidates: [String] = []
    if !settings.configuration.isEmpty {
      let configDir = (settings.configuration as NSString).deletingLastPathComponent
      let identityConfigPath = (configDir as NSString).appendingPathComponent("identity.json")
      if let data = try? Data(contentsOf: URL(fileURLWithPath: identityConfigPath)),
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
        let stateDir = parsed["state_dir"]?.string, !stateDir.isEmpty
      {
        candidates.append((stateDir as NSString).appendingPathComponent("connection.json"))
      }
      let parentRoot = (configDir as NSString).deletingLastPathComponent
      candidates.append(
        ((parentRoot as NSString).appendingPathComponent("identity") as NSString)
          .appendingPathComponent("connection.json"))
    }
    candidates.append(
      (NSHomeDirectory() as NSString).appendingPathComponent(".foundation/identity/connection.json")
    )
    for path in candidates {
      if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
        let obj = parsed.object
      {
        return obj
      }
    }
    throw CLIFailure(
      code: "prerequisite",
      message: "Could not locate Founder's public connection.json profile."
    )
  }

  func completeRegisteredAdditionActivation(
    settings: ConnectionSettings, proposal: Proposal, statusData: JSONValue
  ) async throws {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    guard proposal.mutation.kind == .agentAdd,
      statusData["installed"]?.boolean == true,
      statusData["enrolled"]?.boolean == true,
      var targetIdentity = statusData["identity"]?.object
    else {
      throw CLIFailure.invalid(
        "Only an installed, enrolled agent addition can complete service activation.")
    }
    let founderProfile = try Self.loadFounderConnectionProfile(settings: settings)
    guard let sshHost = founderProfile["ssh_host"]?.string, !sshHost.isEmpty,
      !["127.0.0.1", "localhost", "::1"].contains(sshHost),
      let sshPort = founderProfile["ssh_port"]?.integer, (1...65535).contains(sshPort),
      let ca = founderProfile["ca"]?.string, !ca.isEmpty,
      let rawKnownHosts = founderProfile["known_hosts"]?.string
    else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Founder connection profile still points to a loopback tunnel instead of Foundation's reachable SSH address."
      )
    }
    let trimmedKH = rawKnownHosts.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKH.isEmpty else {
      throw CLIFailure.invalid("Founder connection profile has empty SSH host pins.")
    }
    targetIdentity.removeValue(forKey: "owner_key")
    targetIdentity.removeValue(forKey: "owner_generation")
    let targetProfile: JSONValue = .object([
      "url": founderProfile["url"] ?? .string("https://localhost"),
      "ca": .string(ca),
      "ssh_host": .string(sshHost),
      "ssh_port": .integer(sshPort),
      "known_hosts": .string(trimmedKH + "\n"),
      "identity": .object(targetIdentity),
    ])
    let profileBytes = try JSONEncoder().encode(targetProfile)
    guard let profileJSON = String(data: profileBytes, encoding: .utf8),
      !profileJSON.contains("FDN_PROFILE_EOF"),
      !trimmedKH.contains("FDN_KH_EOF")
    else {
      throw CLIFailure.invalid("Failed to serialize target public connection profile.")
    }

    let draft = AgentAdditionDraft.from(mutation: proposal.mutation)
    _ = try draft.mutation()
    guard let port = Int(draft.port), (1...65535).contains(port) else {
      throw CLIFailure.invalid("Invalid SSH port.")
    }
    let evidenceDir = statusData["evidence_directory"]?.string ?? ""
    let knownHosts =
      evidenceDir.isEmpty
      ? "/dev/null" : (evidenceDir as NSString).appendingPathComponent("known_hosts")
    let hasPinnedHostKey =
      !evidenceDir.isEmpty
      && ((try? FileManager.default.attributesOfItem(atPath: knownHosts)[.size] as? NSNumber)?
        .intValue ?? 0) > 0
    let strictCheck = hasPinnedHostKey ? "yes" : "ask"

    var sshArgs = [
      "-F", "/dev/null", "-T", "-p", String(port), "-l", draft.user,
      "-o", "StrictHostKeyChecking=\(strictCheck)",
      "-o", "UserKnownHostsFile=\(hasPinnedHostKey ? knownHosts : "/dev/null")",
      "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UpdateHostKeys=no",
      "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
      "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ConnectTimeout=15",
      "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
    ]
    if !draft.identityFile.isEmpty {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-i", draft.identityFile,
        ]
      )
    } else {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
          "-o", "PubkeyAuthentication=no",
          "-o", "PreferredAuthentications=keyboard-interactive,password",
        ])
    }
    if draft.viaFoundation {
      try settings.validate()
      let parts =
        [settings.executable]
        + (settings.configuration.isEmpty ? [] : ["--config", settings.configuration])
        + ["--timeout", "60", "agent", "add-relay", proposal.id]
      let proxy = parts.map { Self.shellQuote($0.replacingOccurrences(of: "%", with: "%%")) }
        .joined(separator: " ")
      sshArgs.insert(contentsOf: ["-o", "ProxyCommand=\(proxy)", "-o", "ProxyUseFdpass=no"], at: 0)
    }
    let opLiteral = Self.shellQuote(proposal.id)
    let remoteScript = """
      set -eu
      umask 077
      ROOT="$HOME/.foundation"
      test -f "$ROOT/addition-operation" && test "$(cat "$ROOT/addition-operation")" = \(opLiteral)
      cat > "$ROOT/public-profile.json.tmp" <<'FDN_PROFILE_EOF'
      \(profileJSON)
      FDN_PROFILE_EOF
      mv "$ROOT/public-profile.json.tmp" "$ROOT/public-profile.json"
      if [ -d "$ROOT/identity" ]; then
        cp "$ROOT/public-profile.json" "$ROOT/identity/connection.json.tmp"
        mv "$ROOT/identity/connection.json.tmp" "$ROOT/identity/connection.json"
        cat > "$ROOT/identity/known_hosts.tmp" <<'FDN_KH_EOF'
      \(trimmedKH)
      FDN_KH_EOF
        mv "$ROOT/identity/known_hosts.tmp" "$ROOT/identity/known_hosts"
      fi
      echo "==> Activating \(draft.name) against Foundation (\(sshHost):\(sshPort))..." >&2
      "$ROOT/bin/agent-identity" --config "$ROOT/config/identity.json" connect --profile "$ROOT/public-profile.json" >&2
      echo "==> Installing and starting native LaunchAgents/services..." >&2
      "$ROOT/bin/agent-identity" service install --input "$ROOT/services.json" --apply >&2
      echo "==> Verifying live tunnel to Foundation..." >&2
      i=0
      until "$ROOT/bin/agent-cli" --config "$ROOT/config/agent.json" --timeout 5 connect >&2; do
        i=$((i + 1))
        test "$i" -lt 15
        sleep 1
      done
      "$ROOT/bin/agent-cli" --config "$ROOT/config/agent.json" doctor >&2
      "$ROOT/bin/agent-identity" service status --input "$ROOT/services.json" >&2
      echo "==> \(draft.name) is activated, running, and connected!" >&2
      """
    sshArgs.append(draft.host)
    sshArgs.append("/bin/sh -c " + Self.shellQuote(remoteScript))

    vnc = false
    operationID = proposal.id
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let banner =
      "==> Connecting to \(draft.user)@\(draft.host):\(port) (enter password once to activate \(draft.name) against \(sshHost):\(sshPort))...\r\n"
    terminal.dataReceived(slice: Array(banner.utf8)[...])
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        terminal.startProcess(
          executable: "/usr/bin/ssh", args: sshArgs,
          environment: Self.sanitizedEnvironment(includeSSHAgent: !draft.identityFile.isEmpty))
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    guard status == 0 else {
      throw CLIFailure(
        code: "unavailable",
        message:
          "Service activation did not complete (exit status \(status ?? -1)). Review the terminal output above and try again."
      )
    }
  }

  func runRemoteWorkerProviderLogin(
    additionProposal: Proposal, provider: String
  ) async throws {
    guard !running, completion == nil else {
      throw CLIFailure.invalid("A protected terminal is already running.")
    }
    guard ["antigravity", "copilot", "codex"].contains(provider) else {
      throw CLIFailure.invalid("Unsupported remote provider: \(provider).")
    }
    let draft = AgentAdditionDraft.from(mutation: additionProposal.mutation)
    _ = try draft.mutation()
    guard !draft.viaFoundation else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Direct SSH is not configured for this worker; use Authorize & open sign-in terminal."
      )
    }
    guard let port = Int(draft.port), (1...65535).contains(port) else {
      throw CLIFailure.invalid("Invalid SSH port.")
    }
    let evidenceDir = additionProposal.result?["evidence_directory"]?.string ?? ""
    let knownHosts =
      evidenceDir.isEmpty
      ? "/dev/null" : (evidenceDir as NSString).appendingPathComponent("known_hosts")
    let hasPinnedHostKey =
      !evidenceDir.isEmpty
      && ((try? FileManager.default.attributesOfItem(atPath: knownHosts)[.size] as? NSNumber)?
        .intValue ?? 0) > 0
    let strictCheck = hasPinnedHostKey ? "yes" : "ask"

    var sshArgs = [
      "-F", "/dev/null", "-tt", "-p", String(port), "-l", draft.user,
      "-o", "StrictHostKeyChecking=\(strictCheck)",
      "-o", "UserKnownHostsFile=\(hasPinnedHostKey ? knownHosts : "/dev/null")",
      "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UpdateHostKeys=no",
      "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
      "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ConnectTimeout=15",
      "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
    ]
    if !draft.identityFile.isEmpty {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-i", draft.identityFile,
        ]
      )
    } else {
      sshArgs.append(
        contentsOf: [
          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
          "-o", "PubkeyAuthentication=no",
          "-o", "PreferredAuthentications=keyboard-interactive,password",
        ])
    }
    let providerQuoted = Self.shellQuote(provider)
    let remoteScript = """
      set -eu
      export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
      CLI="$HOME/.foundation/bin/agent-cli"
      CFG="$HOME/.foundation/config/agent.json"
      echo "==> [1/3] Installing / updating \(provider) on $(hostname)..."
      "$CLI" --config "$CFG" provider update --provider \(providerQuoted)
      echo "==> [2/3] Launching interactive \(provider) sign-in..."
      "$CLI" --config "$CFG" provider login --provider \(providerQuoted)
      echo "==> [3/3] Publishing authenticated model catalog to Foundation..."
      "$CLI" --config "$CFG" agent model-options-report
      echo "==> \(provider) setup finished. Check the reported authentication status."
      """
    sshArgs.append(draft.host)
    sshArgs.append("/bin/sh -c " + Self.shellQuote(remoteScript))

    vnc = false
    operationID = additionProposal.id
    bootstrapURL = nil
    bootstrap = ViewerBootstrap()
    browserFailure = nil
    controlFailure = nil
    running = true
    let banner =
      "==> Connecting to \(draft.user)@\(draft.host):\(port) (enter SSH password once, then complete \(provider) sign-in)...\r\n"
    terminal.dataReceived(slice: Array(banner.utf8)[...])
    let status = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        terminal.startProcess(
          executable: "/usr/bin/ssh", args: sshArgs,
          environment: Self.sanitizedEnvironment(includeSSHAgent: !draft.identityFile.isEmpty))
        if !terminal.process.running { finish(nil) }
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
    try Task.checkCancellation()
    guard status == 0 else {
      throw CLIFailure(
        code: "unavailable",
        message:
          "Provider setup/sign-in exited with status \(status ?? -1). Review the terminal output above and try again."
      )
    }
  }

  func disconnect() {
    humanURL = nil
    if vnc {
      bootstrapURL = nil
    } else if running && terminal.process.running {
      terminal.send(source: terminal, data: [0x1d][...])
    }
    if running && !terminal.process.running {
      finish(nil)
      return
    }
    scheduleStop()
  }

  func cancel() {
    humanURL = nil
    bootstrapURL = nil
    if running && !terminal.process.running {
      finish(nil)
      return
    }
    signal(SIGTERM)
    scheduleStop()
  }

  func configureForTesting(running: Bool, vnc: Bool = false, operationID: String? = nil) {
    self.running = running
    self.vnc = vnc
    self.operationID = operationID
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

  func pasteFromSystemClipboard() {
    if vnc {
      browserBridge.pasteFromSystemClipboard()
    } else if running {
      terminal.paste(self)
    }
  }

  func erase() {
    guard !running else {
      cancel()
      return
    }
    terminal.getTerminal().resetToInitialState()
    bootstrapURL = nil
    humanURL = nil
    browserBridge.reset()
    bootstrap = ViewerBootstrap()
    additionDiagnostic = SafeAdditionDiagnosticMatcher()
    trackAdditionDiagnostics = false
  }
}

@MainActor
final class ProtectedTerminalViewport: NSView {
  let terminal: HumanTerminalView
  var takesFocus = true
  var lastFocusedRunState = false

  init(terminal: HumanTerminalView, takesFocus: Bool = true) {
    self.terminal = terminal
    self.takesFocus = takesFocus
    super.init(frame: terminal.frame)
    addSubview(terminal)
  }

  required init?(coder: NSCoder) { nil }

  func focusTerminal() {
    guard takesFocus else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.takesFocus, let window = self.window,
        window.firstResponder !== self.terminal
      else {
        return
      }
      window.makeFirstResponder(self.terminal)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil && takesFocus {
      focusTerminal()
    }
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(terminal)
    super.mouseDown(with: event)
  }

  override func layout() {
    super.layout()
    guard terminal.relaySize == nil else { return }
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
  var takesFocus = true
  func makeNSView(context: Context) -> ProtectedTerminalViewport {
    ProtectedTerminalViewport(terminal: session.terminal, takesFocus: takesFocus)
  }
  func updateNSView(_ nsView: ProtectedTerminalViewport, context: Context) {
    nsView.takesFocus = takesFocus
    let isRunning = session.running
    if takesFocus && isRunning && !nsView.lastFocusedRunState {
      nsView.focusTerminal()
    }
    nsView.lastFocusedRunState = isRunning
  }
}

@MainActor @Observable
final class ProtectedBrowserBridge: NSObject {
  @ObservationIgnored weak var webView: WKWebView?
  var remoteSize: CGSize?
  var inputAllowed = false
  var inputRequested = false
  var canRequestInput = false
  private(set) var setInputHistory: [Bool] = []
  private(set) var pasteCallCount = 0

  func reset() {
    webView = nil
    remoteSize = nil
    inputAllowed = false
    inputRequested = false
    canRequestInput = false
    setInputHistory.removeAll()
    pasteCallCount = 0
  }

  func handleMessage(_ body: Any) {
    guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
    switch type {
    case "framebufferSize":
      if let w = (dict["width"] as? NSNumber)?.doubleValue,
        let h = (dict["height"] as? NSNumber)?.doubleValue,
        w > 0, h > 0
      {
        remoteSize = CGSize(width: w, height: h)
      }
    case "inputState":
      let wasAllowed = inputAllowed
      if let allowed = dict["allowed"] as? Bool { inputAllowed = allowed }
      if let requested = dict["requested"] as? Bool { inputRequested = requested }
      if let canReq = dict["canRequest"] as? Bool { canRequestInput = canReq }
      if inputAllowed && !wasAllowed, let webView, let window = webView.window,
        window.firstResponder !== webView
      {
        window.makeFirstResponder(webView)
      }
    case "remoteClipboard":
      if let text = dict["text"] as? String, !text.isEmpty {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
    default:
      break
    }
  }

  func pasteFromSystemClipboard() {
    pasteCallCount += 1
    guard let webView, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty,
      let encoded = try? JSONEncoder().encode(text),
      let jsonLiteral = String(data: encoded, encoding: .utf8)
    else { return }
    webView.evaluateJavaScript(
      "window.__fdnPasteClipboard && window.__fdnPasteClipboard(\(jsonLiteral))",
      completionHandler: nil)
  }

  func setInput(_ enable: Bool) {
    setInputHistory.append(enable)
    webView?.evaluateJavaScript(
      "window.__fdnSetInput && window.__fdnSetInput(\(enable ? "true" : "false"))",
      completionHandler: nil)
  }

  func setZoomMode(_ mode: String) {
    guard mode == "fit" || mode == "actual" else { return }
    webView?.evaluateJavaScript(
      "window.__fdnSetZoomMode && window.__fdnSetZoomMode('\(mode)')",
      completionHandler: nil)
  }
}

private final class WeakViewerScriptHandler: NSObject, WKScriptMessageHandler {
  weak var bridge: ProtectedBrowserBridge?
  init(bridge: ProtectedBrowserBridge?) { self.bridge = bridge }
  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    MainActor.assumeIsolated {
      bridge?.handleMessage(message.body)
    }
  }
}

struct ProtectedBrowser: NSViewRepresentable {
  let url: URL
  let loopbackOnly: Bool
  var bridge: ProtectedBrowserBridge? = nil
  var failed: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    if loopbackOnly {
      configuration.userContentController.add(
        WeakViewerScriptHandler(bridge: bridge), name: "fdnViewer")
    }
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = context.coordinator
    view.uiDelegate = context.coordinator
    view.isInspectable = false
    view.allowsMagnification = true
    bridge?.webView = view
    view.load(URLRequest(url: url))
    return view
  }
  func updateNSView(_ view: WKWebView, context: Context) {
    context.coordinator.parent = self
    bridge?.webView = view
  }
  static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
    view.configuration.userContentController.removeScriptMessageHandler(forName: "fdnViewer")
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
        ProtectedBrowser(
          url: url, loopbackOnly: true, bridge: session.browserBridge, failed: session.browserFailed
        )
        .id(url).frame(minHeight: 560)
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
      if let size = session.terminal.relaySize {
        // AssistanceViewer already provides vertical scrolling.
        ScrollView(.horizontal) {
          ProtectedTerminal(session: session)
            .frame(width: size.width, height: size.height)
            .accessibilityLabel("Protected interactive terminal")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ProtectedTerminal(session: session).frame(maxWidth: .infinity).frame(height: 320)
          .accessibilityLabel("Protected interactive terminal")
      }
    }
  }
}
