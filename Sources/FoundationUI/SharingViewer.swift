import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI

@MainActor
final class SharingWindowEntry: NSObject, NSWindowDelegate {
  let key: String
  let window: NSWindow
  let controller: SharingViewerController
  var userResized = false
  var programmaticResize = false
  var onWillClose: (() -> Void)?

  init(key: String, window: NSWindow, controller: SharingViewerController) {
    self.key = key
    self.window = window
    self.controller = controller
    super.init()
    window.delegate = self
  }

  func applyIdealSize(remoteSize: CGSize?, mode: String, force: Bool = false) {
    guard force || !userResized else { return }
    let screenFrame =
      (window.screen ?? NSScreen.main)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1512, height: 945)
    let targetContentSize: NSSize
    if mode == "vnc" {
      let chromeHeight: CGFloat = 76
      let rw = max(320, remoteSize?.width ?? 1440)
      let rh = max(240, remoteSize?.height ?? 900)
      let maxW = max(560, screenFrame.width - 24)
      let maxCanvasH = max(320, screenFrame.height - 34 - chromeHeight)
      let scale = min(1.0, min(maxW / rw, maxCanvasH / rh))
      targetContentSize = NSSize(
        width: round(rw * scale),
        height: round(rh * scale + chromeHeight))
    } else {
      targetContentSize = NSSize(
        width: min(1080, screenFrame.width - 40),
        height: min(720, screenFrame.height - 60))
    }
    programmaticResize = true
    var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize))
    frame.origin.x = round(screenFrame.midX - frame.width / 2)
    frame.origin.y = round(screenFrame.midY - frame.height / 2)
    window.setFrame(frame, display: true, animate: force)
    programmaticResize = false
  }

  func windowDidResize(_ notification: Notification) {
    if !programmaticResize && window.inLiveResize {
      userResized = true
    }
  }

  func windowWillClose(_ notification: Notification) {
    onWillClose?()
  }
}

@MainActor
final class SharingWindowPresenter {
  static let shared = SharingWindowPresenter()
  private var entries: [String: SharingWindowEntry] = [:]

  static func configuredScreenSize(model: AppModel, target: String) -> CGSize? {
    guard let agent = model.agents.first(where: { $0.id == target }),
      let screens = agent["screens"]?.array, !screens.isEmpty
    else { return nil }
    let selectedID =
      model.resource(ReadQuery(.sharing, id: target)).value?["screen_id"]?.string ?? ""
    let chosen = screens.first(where: { $0.id == selectedID }) ?? screens[0]
    guard let w = chosen["width"]?.integer, let h = chosen["height"]?.integer, w > 0, h > 0 else {
      return nil
    }
    return CGSize(width: CGFloat(w), height: CGFloat(h))
  }

  func present(model: AppModel, target: String, mode: String) {
    let key = "\(target):\(mode)"
    if let existing = entries[key] {
      existing.controller.synchronize(
        model: model, target: target, mode: mode,
        operationID: existing.controller.terminal.operationID)
      let retired =
        existing.controller.retainedSession.map {
          SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true)
        } ?? false
      if !retired && (existing.controller.terminal.running || existing.controller.opening) {
        existing.window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        return
      }
      existing.controller.terminal.cancel()
      existing.controller.terminal.erase()
      existing.onWillClose = nil
      existing.window.close()
      entries.removeValue(forKey: key)
    }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 560, height: 380)
    window.collectionBehavior = [.fullScreenPrimary]
    window.title = "\(model.name(for: target)) — \(mode == "vnc" ? "Screen" : "Terminal")"

    let controller = SharingViewerController()
    let entry = SharingWindowEntry(key: key, window: window, controller: controller)
    entry.onWillClose = { [weak self] in
      self?.entries.removeValue(forKey: key)
    }
    entries[key] = entry

    let initialRemoteSize =
      mode == "vnc" ? Self.configuredScreenSize(model: model, target: target) : nil
    entry.applyIdealSize(remoteSize: initialRemoteSize, mode: mode, force: false)

    let rootView = SharingViewer(
      model: model, target: target, mode: mode,
      controller: controller,
      onCloseWindow: { [weak window] in window?.close() },
      onRemoteSizeChanged: { [weak entry] size, force in
        entry?.applyIdealSize(remoteSize: size, mode: mode, force: force)
      })
    let hosting = NSHostingView(rootView: rootView)
    window.contentView = hosting
    window.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
  }
}

@MainActor @Observable
final class SharingViewerController {
  typealias OpenExecutor =
    @MainActor @Sendable (ProtectedTerminalSession, Mutation, String) async throws -> CLIResponse

  let terminal: ProtectedTerminalSession
  let autoOpen: Bool
  let autoPoll: Bool
  let expectsOperation: Bool
  @ObservationIgnored let openExecutor: OpenExecutor?
  @ObservationIgnored let overrideVNCAssetsURL: URL?
  private(set) var boundSessionID: String?
  private(set) var bindingSource: SharingViewerBindingSource?
  private(set) var retainedSession: JSONValue?
  private(set) var wasObservedInSharingSessions = false
  var failure: String?
  var busyInput = false
  var opening: Bool

  init(
    terminal: ProtectedTerminalSession = ProtectedTerminalSession(),
    initialSessionID: String? = nil,
    autoOpen: Bool = true,
    autoPoll: Bool = true,
    expectsOperation: Bool? = nil,
    openExecutor: OpenExecutor? = nil,
    overrideVNCAssetsURL: URL? = nil
  ) {
    self.terminal = terminal
    let trimmed = (initialSessionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      self.boundSessionID = nil
      self.bindingSource = nil
    } else {
      self.boundSessionID = trimmed
      self.bindingSource = .explicit
    }
    self.autoOpen = autoOpen
    self.autoPoll = autoPoll
    self.expectsOperation = expectsOperation ?? (autoOpen && trimmed.isEmpty)
    self.openExecutor = openExecutor
    self.overrideVNCAssetsURL = overrideVNCAssetsURL
    self.opening = autoOpen
  }

  func isBoundToOperation(_ operationID: String?) -> Bool {
    let trimmedOp = (operationID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedOp.isEmpty, let bound = boundSessionID, !bound.isEmpty else {
      return false
    }
    return bindingSource == .operation(trimmedOp)
  }

  func needsOperationStatusLoad(for operationID: String?) -> Bool {
    let trimmedOp = (operationID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedOp.isEmpty else { return false }
    if bindingSource == .explicit, let bound = boundSessionID, !bound.isEmpty {
      return false
    }
    return !isBoundToOperation(trimmedOp)
  }

  func resolve(
    model: AppModel,
    target: String,
    mode: String,
    operationID: String?
  ) -> SharingViewerResolution {
    let trimmedOp = (operationID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let statusSession =
      trimmedOp.isEmpty ? nil : model.resource(ReadQuery(.sharingStatus, id: trimmedOp)).value
    let lookupID: String? = {
      if let sid = statusSession?.id?.trimmingCharacters(in: .whitespacesAndNewlines),
        !sid.isEmpty
      {
        return sid
      }
      return boundSessionID
    }()
    let directSession =
      lookupID.flatMap { sid in
        sid.isEmpty ? nil : model.resource(ReadQuery(.session, id: sid)).value
      }
    let sharingResource = model.resource(ReadQuery(.sharingSessions, id: target))
    return SharingViewerSessionBinder.resolve(
      boundSessionID: boundSessionID,
      bindingSource: bindingSource,
      retainedSession: retainedSession,
      wasObservedInSharingSessions: wasObservedInSharingSessions,
      awaitingOperation: expectsOperation,
      operationID: trimmedOp,
      sharingStatusSession: statusSession,
      directSession: directSession,
      sharingSessions: sharingResource.items,
      sharingSessionsLoaded: sharingResource.value != nil,
      allSessions: model.resource(ReadQuery(.sessions)).items,
      target: target,
      mode: mode,
      actorID: model.actor?.id,
      actorIsFounder: model.actor?.founder == true,
      agents: model.agents)
  }

  @discardableResult
  func synchronize(
    model: AppModel,
    target: String,
    mode: String,
    operationID: String?
  ) -> SharingViewerResolution {
    let resolved = resolve(model: model, target: target, mode: mode, operationID: operationID)
    if boundSessionID != resolved.boundSessionID {
      boundSessionID = resolved.boundSessionID
    }
    if bindingSource != resolved.bindingSource {
      bindingSource = resolved.bindingSource
    }
    if retainedSession != resolved.retainedSession {
      retainedSession = resolved.retainedSession
    }
    if wasObservedInSharingSessions != resolved.wasObservedInSharingSessions {
      wasObservedInSharingSessions = resolved.wasObservedInSharingSessions
    }
    if resolved.boundSessionID != nil && !resolved.vanishedFromSharingSessions,
      failure == "Verifying sharing session state before requesting input control."
        || failure
          == "Session is no longer listed as active; verifying current session state before allowing input control."
    {
      failure = nil
    }
    return resolved
  }
}

struct SharingViewer: View {
  let model: AppModel
  let target: String
  let mode: String
  var onCloseWindow: (() -> Void)? = nil
  var onRemoteSizeChanged: ((CGSize?, Bool) -> Void)? = nil
  @State private var controller: SharingViewerController
  @State private var showOptions = false
  @Environment(\.dismiss) private var dismiss

  init(
    model: AppModel,
    target: String,
    mode: String,
    controller: SharingViewerController? = nil,
    onCloseWindow: (() -> Void)? = nil,
    onRemoteSizeChanged: ((CGSize?, Bool) -> Void)? = nil
  ) {
    self.model = model
    self.target = target
    self.mode = mode
    self.onCloseWindow = onCloseWindow
    self.onRemoteSizeChanged = onRemoteSizeChanged
    _controller = State(initialValue: controller ?? SharingViewerController())
  }

  private struct PollKey: Equatable {
    let running: Bool
    let showOptions: Bool
    let hasBootstrap: Bool
    let operationID: String?
  }

  private var terminal: ProtectedTerminalSession { controller.terminal }
  private var sharingQuery: ReadQuery { ReadQuery(.sharing, id: target) }
  private var sessionsQuery: ReadQuery { ReadQuery(.sharingSessions, id: target) }
  private var selection: JSONValue { model.resource(sharingQuery).value ?? .null }
  private var currentOperationStatusValue: JSONValue? {
    let trimmedOp = (terminal.operationID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedOp.isEmpty else { return nil }
    return model.resource(ReadQuery(.sharingStatus, id: trimmedOp)).value
  }
  private var targetScreens: [JSONValue] {
    model.agents.first { $0.id == target }?["screens"]?.array ?? []
  }
  private var sharingAvailable: Bool {
    model.connected && model.actor?.founder == true && !model.preview
      && model.availableCommands.contains("share open")
  }
  private var currentResolution: SharingViewerResolution {
    controller.resolve(
      model: model, target: target, mode: mode, operationID: terminal.operationID)
  }
  var presentation: SharingViewerControlEvaluation {
    evaluateCurrentViewerState(ignoringBusyInput: false)
  }
  private func evaluateCurrentViewerState(ignoringBusyInput: Bool)
    -> SharingViewerControlEvaluation
  {
    SharingSessionPolicy.evaluateViewer(
      resolution: currentResolution,
      mode: mode,
      sharingSelection: model.resource(sharingQuery).value,
      targetScreens: targetScreens,
      agents: model.agents,
      actorID: model.actor?.id,
      actorIsFounder: model.actor?.founder == true,
      sharingAvailable: sharingAvailable,
      helperRunning: terminal.running,
      opening: controller.opening,
      busyInput: ignoringBusyInput ? false : controller.busyInput,
      isWriting: model.writing,
      bridgeCanRequestInput: terminal.browserBridge.canRequestInput,
      bridgeInputAllowed: terminal.browserBridge.inputAllowed,
      bridgeInputRequested: terminal.browserBridge.inputRequested)
  }
  private var effectiveRemoteSize: CGSize? {
    terminal.browserBridge.remoteSize
      ?? SharingWindowPresenter.configuredScreenSize(model: model, target: target)
  }

  var body: some View {
    let state = presentation
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Label(
          "\(model.name(for: target)) · \(mode == "vnc" ? "Screen" : "Terminal")",
          systemImage: mode == "vnc" ? "display" : "terminal"
        )
        .font(.headline).lineLimit(1)

        if mode == "vnc", let size = effectiveRemoteSize {
          Text("\(Int(size.width))×\(Int(size.height))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12), in: Capsule())
        } else if mode == "tmux" {
          let tid = selection["terminal_id"]?.string ?? ""
          if !tid.isEmpty {
            Text(tid).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130)
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Color.secondary.opacity(0.12), in: Capsule())
          }
        }

        Spacer()

        if state.showsStatusLabel {
          if controller.busyInput && !state.isRetired {
            ProgressView().controlSize(.small)
          } else {
            Text(state.statusLabel)
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
              .accessibilityIdentifier("sharing-viewer-state")
          }
        }
        if state.showsControlButton, let action = state.controlAction {
          Button {
            let release = action.releasesInput
            Task { await toggleInput(release: release) }
          } label: {
            Label(
              action.buttonTitle,
              systemImage: state.inputGranted ? "hand.tap.fill" : "hand.tap")
          }
          .buttonStyle(.borderedProminent)
          .tint(state.inputGranted ? .green : .accentColor)
          .controlSize(.small)
          .disabled(!state.controlButtonEnabled)
          .accessibilityIdentifier("sharing-viewer-control")
          .help(
            state.explanation
              ?? (state.inputGranted
                ? "Release input control"
                : (state.inputRequested
                  ? "Cancel pending input request" : "Request input control")))
        }

        if state.showsPasteButton {
          Button {
            performViewerPaste()
          } label: {
            Label("Paste", systemImage: "doc.on.clipboard")
          }
          .controlSize(.small)
          .disabled(!state.pasteButtonEnabled)
          .accessibilityIdentifier("sharing-viewer-paste")
          .help(
            state.pasteButtonEnabled
              ? "Send current Mac clipboard text to the remote session"
              : "Wait for control before pasting")
        }

        if mode == "vnc", effectiveRemoteSize != nil {
          Button {
            terminal.browserBridge.setZoomMode("fit")
            onRemoteSizeChanged?(effectiveRemoteSize, true)
          } label: {
            Label("Match Size", systemImage: "arrow.up.left.and.arrow.down.right")
          }
          .controlSize(.small)
          .help("Resize window to match the remote screen dimensions as closely as possible")
        }

        Button {
          showOptions.toggle()
        } label: {
          Label("Options", systemImage: "slider.horizontal.3")
        }
        .controlSize(.small)
        .popover(isPresented: $showOptions, arrowEdge: .bottom) {
          ScrollView {
            SharingReview(model: model, target: target, section: .viewer) { _, _ in }
              .padding(16)
          }
          .frame(width: 480, height: 500)
        }

        if state.showsDisconnectButton {
          Button("Disconnect") { performViewerDisconnect() }
            .controlSize(.small)
            .accessibilityIdentifier("sharing-viewer-disconnect")
        } else if state.showsCloseButton {
          Button("Close") { performViewerClose() }
            .controlSize(.small)
            .accessibilityIdentifier("sharing-viewer-close")
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(.bar)

      Divider()

      if model.actor?.founder == true && (terminal.running || state.isRetired)
        && !state.controlButtonEnabled,
        let explanation = state.explanation, !explanation.isEmpty
      {
        HStack(spacing: 6) {
          Image(systemName: "eye")
          Text(explanation)
          Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08))
        .accessibilityIdentifier("sharing-viewer-reason")
      }

      if let msg = controller.failure ?? terminal.browserFailure ?? terminal.controlFailure {
        ErrorNotice(message: msg)
          .padding(10)
      }

      if controller.opening && !terminal.running {
        ProgressView("Connecting to \(model.name(for: target))…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if mode == "vnc" {
        ZStack {
          Color.black
          ProtectedTerminal(session: terminal, takesFocus: false)
            .frame(width: 1, height: 1)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

          if let url = terminal.bootstrapURL {
            ProtectedBrowser(
              url: url, loopbackOnly: true, bridge: terminal.browserBridge,
              failed: terminal.browserFailed
            )
            .id(url)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else if terminal.running {
            ProgressView("Connecting to \(model.name(for: target)) screen...")
              .foregroundStyle(.white)
          } else {
            ContentUnavailableView(
              "Screen disconnected",
              systemImage: "display",
              description: Text("Close this window or reopen View screen to reconnect."))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProtectedTerminal(session: terminal)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color.black)
      }
    }
    .frame(minWidth: 560, minHeight: 380)
    .onAppear {
      synchronizeSession()
    }
    .onChange(of: model.resource(sessionsQuery).items) { _, _ in
      synchronizeSession()
    }
    .onChange(of: model.resource(ReadQuery(.sessions)).items) { _, _ in
      synchronizeSession()
    }
    .onChange(of: terminal.operationID) { _, _ in
      synchronizeSession()
    }
    .onChange(of: currentOperationStatusValue) { _, _ in
      synchronizeSession()
    }
    .task {
      guard controller.autoOpen else { return }
      await open()
    }
    .task(
      id: PollKey(
        running: terminal.running,
        showOptions: showOptions,
        hasBootstrap: terminal.bootstrapURL != nil,
        operationID: terminal.operationID)
    ) {
      guard controller.autoPoll, terminal.running else { return }
      while !Task.isCancelled && terminal.running {
        async let resources: Void = model.load(sharingQuery)
        await model.load(sessionsQuery)
        if let opID = terminal.operationID, !opID.isEmpty,
          controller.needsOperationStatusLoad(for: opID)
        {
          await model.load(ReadQuery(.sharingStatus, id: opID), fresh: true)
        }
        await resources
        synchronizeSession()
        if let boundID = controller.boundSessionID, !boundID.isEmpty,
          !model.resource(sessionsQuery).items.contains(where: { $0.id == boundID }),
          !(controller.retainedSession.map { SharingSessionPolicy.isRetired($0) } ?? false)
        {
          await model.load(ReadQuery(.session, id: boundID), fresh: true)
          synchronizeSession()
        }
        let awaitingOpStatus = controller.needsOperationStatusLoad(for: terminal.operationID)
        let delayMs =
          awaitingOpStatus
          ? 400
          : ((mode == "vnc" && terminal.bootstrapURL != nil && !showOptions) ? 10_000 : 1_500)
        try? await Task.sleep(for: .milliseconds(delayMs))
      }
    }
    .onChange(of: terminal.browserBridge.remoteSize) { _, newSize in
      if let newSize {
        onRemoteSizeChanged?(newSize, false)
      }
    }
    .onChange(of: model.connected) { _, connected in
      if !connected { terminal.cancel() }
    }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  @MainActor
  @discardableResult
  func synchronizeSession() -> SharingViewerResolution {
    controller.synchronize(
      model: model, target: target, mode: mode, operationID: terminal.operationID)
  }

  @MainActor
  func performViewerInputToggle() async {
    let state = presentation
    let release = state.inputGranted || state.inputRequested
    await toggleInput(release: release)
  }

  @MainActor
  func performViewerInputAction(release: Bool) async {
    await toggleInput(release: release)
  }

  @MainActor
  func performViewerPaste() {
    synchronizeSession()
    let state = presentation
    guard !state.isRetired, state.pasteButtonEnabled else { return }
    terminal.pasteFromSystemClipboard()
  }

  @MainActor
  func performViewerDisconnect() {
    synchronizeSession()
    let state = presentation
    guard !state.isRetired, state.showsDisconnectButton else { return }
    terminal.disconnect()
  }

  @MainActor
  func performViewerClose() {
    terminal.cancel()
    terminal.erase()
    if let onCloseWindow { onCloseWindow() } else { dismiss() }
  }

  private func toggleInput(release: Bool) async {
    guard !controller.busyInput, terminal.running, model.actor?.founder == true else { return }
    synchronizeSession()
    let initialState = presentation
    guard !initialState.isRetired else { return }
    let initiallyAllowed =
      release ? initialState.canCancelOrRelease : initialState.canRequestControl
    guard initiallyAllowed else {
      if initialState.blockReason != .selectionLoading {
        controller.failure = initialState.explanation
      }
      return
    }

    controller.failure = nil
    controller.busyInput = true
    defer { controller.busyInput = false }

    async let selectionRead: Void = model.load(sharingQuery, fresh: true)
    await model.load(sessionsQuery, fresh: true)
    if let opID = terminal.operationID, !opID.isEmpty {
      await model.load(ReadQuery(.sharingStatus, id: opID), fresh: true)
    }
    await selectionRead
    synchronizeSession()
    if let boundID = controller.boundSessionID, !boundID.isEmpty,
      !model.resource(sessionsQuery).items.contains(where: { $0.id == boundID }),
      !(controller.retainedSession.map { SharingSessionPolicy.isRetired($0) } ?? false)
    {
      await model.load(ReadQuery(.session, id: boundID), fresh: true)
      synchronizeSession()
    }

    guard terminal.running else { return }
    let refreshed = evaluateCurrentViewerState(ignoringBusyInput: true)
    guard !refreshed.isRetired else { return }
    guard release == (refreshed.inputGranted || refreshed.inputRequested) else { return }

    if release {
      guard refreshed.canCancelOrRelease else {
        controller.failure =
          refreshed.explanation ?? "No active input handoff can be released on this session."
        return
      }
    } else {
      guard refreshed.canRequestControl else {
        controller.failure =
          refreshed.explanation
          ?? "Select an input-capable managed shell before requesting input control."
        return
      }
    }

    if mode == "vnc" && terminal.browserBridge.canRequestInput {
      terminal.browserBridge.setInput(!release)
      return
    }

    do {
      guard let session = currentResolution.effectiveSession, let sid = session.id, !sid.isEmpty
      else {
        throw CLIFailure.invalid(
          "Wait a moment for the sharing session to become active, then retry.")
      }
      _ = try await model.perform(
        Mutation(
          release ? .sharingReleaseInput : .sharingInput,
          target: sid,
          revision: session["revision"]?.integer))
      await model.load(sessionsQuery, fresh: true)
      synchronizeSession()
    } catch {
      controller.failure = error.localizedDescription
    }
  }

  private func open() async {
    defer { controller.opening = false }
    do {
      var body: [String: JSONValue] = ["mode": .string(mode)]
      if mode == "vnc" {
        guard
          let assets = Bundle.main.url(forResource: "noVNC", withExtension: nil)
            ?? controller.overrideVNCAssetsURL
        else {
          throw CLIFailure.invalid("This build lacks its bundled trusted VNC viewer.")
        }
        body["assets_dir"] = .string(assets.path)
      }
      let mutation = Mutation(.sharingOpen, target: target, body: .object(body))
      let settings = model.settings
      let session = terminal
      let executor = controller.openExecutor
      _ = try await model.perform(mutation, notifyOnSuccess: false) { operation in
        if let executor {
          return try await executor(session, mutation, operation)
        }
        return try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
    } catch { controller.failure = error.localizedDescription }
  }
}
