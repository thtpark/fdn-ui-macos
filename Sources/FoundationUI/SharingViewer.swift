import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI

@MainActor
final class SharingWindowEntry: NSObject, NSWindowDelegate {
  let key: String
  let window: NSWindow
  var userResized = false
  var programmaticResize = false
  var onWillClose: (() -> Void)?

  init(key: String, window: NSWindow) {
    self.key = key
    self.window = window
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
      existing.window.makeKeyAndOrderFront(nil)
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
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

    let entry = SharingWindowEntry(key: key, window: window)
    entry.onWillClose = { [weak self] in
      self?.entries.removeValue(forKey: key)
    }
    entries[key] = entry

    let initialRemoteSize =
      mode == "vnc" ? Self.configuredScreenSize(model: model, target: target) : nil
    entry.applyIdealSize(remoteSize: initialRemoteSize, mode: mode, force: false)

    let rootView = SharingViewer(
      model: model, target: target, mode: mode,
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

struct SharingViewer: View {
  let model: AppModel
  let target: String
  let mode: String
  var onCloseWindow: (() -> Void)? = nil
  var onRemoteSizeChanged: ((CGSize?, Bool) -> Void)? = nil
  @State private var terminal = ProtectedTerminalSession()
  @State private var failure: String?
  @State private var showOptions = false
  @State private var busyInput = false
  @State private var opening = true
  @Environment(\.dismiss) private var dismiss

  private var sharingQuery: ReadQuery { ReadQuery(.sharing, id: target) }
  private var sessionsQuery: ReadQuery { ReadQuery(.sharingSessions, id: target) }
  private var selection: JSONValue { model.resource(sharingQuery).value ?? .null }
  private var targetScreens: [JSONValue] {
    model.agents.first { $0.id == target }?["screens"]?.array ?? []
  }
  private var sharingAvailable: Bool {
    model.connected && model.actor?.founder == true && !model.preview
      && model.availableCommands.contains("share open")
  }
  private var mySession: JSONValue? {
    model.resource(sessionsQuery).items.first {
      $0["mode"]?.string == mode && $0["requester_id"]?.string == model.actor?.id
        && !SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true)
        && SharingSessionPolicy.liveSharingStates.contains(
          SharingSessionPolicy.effectiveState(of: $0))
        && !SharingSessionPolicy.isDelegateSession(
          $0, agents: model.agents, actorID: model.actor?.id,
          actorIsFounder: model.actor?.founder == true)
    }
  }
  private var sessionEvaluation: SharingSessionEvaluation? {
    guard let mySession else { return nil }
    return SharingSessionPolicy.evaluate(
      session: mySession,
      sharingSelection: model.resource(sharingQuery).value,
      targetScreens: targetScreens,
      agents: model.agents,
      actorID: model.actor?.id,
      actorIsFounder: model.actor?.founder == true,
      sharingAvailable: sharingAvailable,
      isWriting: model.writing,
      changingInputSessionID: busyInput ? mySession.id : nil,
      hasCloseHandler: false)
  }
  private var canToggleViewerInput: Bool {
    guard !busyInput, terminal.running, model.actor?.founder == true else { return false }
    if mode == "vnc" && terminal.browserBridge.canRequestInput {
      if let eval = sessionEvaluation {
        return eval.canRequestControl || eval.canCancelOrRelease
      }
      return true
    }
    guard let eval = sessionEvaluation else { return false }
    return eval.canRequestControl || eval.canCancelOrRelease
  }
  private var viewerInputExplanation: String? {
    if mode == "vnc" && terminal.browserBridge.canRequestInput && sessionEvaluation == nil {
      return nil
    }
    return sessionEvaluation?.explanation
  }
  private var effectiveRemoteSize: CGSize? {
    terminal.browserBridge.remoteSize
      ?? SharingWindowPresenter.configuredScreenSize(model: model, target: target)
  }
  private var inputGranted: Bool {
    if mode == "vnc" && terminal.browserBridge.canRequestInput {
      return terminal.browserBridge.inputAllowed
    }
    return mySession?["input_granted"]?.boolean == true
  }
  private var inputRequested: Bool {
    if mode == "vnc" && terminal.browserBridge.canRequestInput {
      return terminal.browserBridge.inputRequested
    }
    return !(mySession?["input_requested_by"]?.string ?? "").isEmpty
  }

  var body: some View {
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

        if model.actor?.founder == true && terminal.running {
          if busyInput {
            ProgressView().controlSize(.small)
          } else {
            Text(
              inputGranted
                ? "Control enabled" : inputRequested ? "Waiting for handoff" : "View only"
            )
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
          }
          Button {
            let release = inputGranted || inputRequested
            Task { await toggleInput(release: release) }
          } label: {
            Label(
              inputGranted
                ? "Release control"
                : (inputRequested ? "Cancel request" : "Request control"),
              systemImage: inputGranted ? "hand.tap.fill" : "hand.tap")
          }
          .buttonStyle(.borderedProminent)
          .tint(inputGranted ? .green : .accentColor)
          .controlSize(.small)
          .disabled(!canToggleViewerInput)
          .help(
            viewerInputExplanation
              ?? (inputGranted
                ? "Release input control"
                : (inputRequested ? "Cancel pending input request" : "Request input control")))

          Button {
            terminal.pasteFromSystemClipboard()
          } label: {
            Label("Paste", systemImage: "doc.on.clipboard")
          }
          .controlSize(.small)
          .disabled(!inputGranted)
          .help(
            inputGranted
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

        if terminal.running {
          Button("Disconnect") { terminal.disconnect() }
            .controlSize(.small)
        } else if !opening {
          Button("Close") {
            terminal.erase()
            if let onCloseWindow { onCloseWindow() } else { dismiss() }
          }
          .controlSize(.small)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(.bar)

      Divider()

      if model.actor?.founder == true && terminal.running && !canToggleViewerInput,
        let explanation = viewerInputExplanation, !explanation.isEmpty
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
      }

      if let msg = failure ?? terminal.browserFailure ?? terminal.controlFailure {
        ErrorNotice(message: msg)
          .padding(10)
      }

      if opening && !terminal.running {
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
    .task { await open() }
    .task(id: [terminal.running, showOptions]) {
      guard terminal.running else { return }
      while !Task.isCancelled && terminal.running {
        async let resources: Void = model.load(sharingQuery)
        if mode != "vnc" || showOptions || !terminal.browserBridge.canRequestInput {
          await model.load(sessionsQuery)
        }
        await resources
        let delayMs =
          (mode == "vnc" && terminal.bootstrapURL != nil && !showOptions) ? 10_000 : 1_500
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

  private func toggleInput(release: Bool) async {
    guard !busyInput, terminal.running else { return }
    failure = nil
    if mode == "vnc" && terminal.browserBridge.canRequestInput {
      if let eval = sessionEvaluation {
        let allowed = release ? eval.canCancelOrRelease : eval.canRequestControl
        guard allowed else {
          failure = eval.explanation
          return
        }
      }
      terminal.browserBridge.setInput(!release)
      return
    }
    busyInput = true
    defer { busyInput = false }
    do {
      async let selectionRead: Void = model.load(sharingQuery)
      await model.load(sessionsQuery)
      await selectionRead
      guard terminal.running, release == (inputGranted || inputRequested) else { return }
      guard let session = mySession, let sid = session.id else {
        throw CLIFailure.invalid(
          "Wait a moment for the sharing session to become active, then retry.")
      }
      let eval = SharingSessionPolicy.evaluate(
        session: session,
        sharingSelection: model.resource(sharingQuery).value,
        targetScreens: targetScreens,
        agents: model.agents,
        actorID: model.actor?.id,
        actorIsFounder: model.actor?.founder == true,
        sharingAvailable: sharingAvailable,
        isWriting: model.writing,
        changingInputSessionID: nil,
        hasCloseHandler: false)
      if release {
        guard eval.canCancelOrRelease else {
          throw CLIFailure(
            code: "prerequisite",
            message: eval.explanation ?? "No active input handoff can be released on this session.")
        }
      } else {
        guard eval.canRequestControl else {
          throw CLIFailure(
            code: "prerequisite",
            message: eval.explanation
              ?? "Select an input-capable managed shell before requesting input control.")
        }
      }
      _ = try await model.perform(
        Mutation(
          release ? .sharingReleaseInput : .sharingInput,
          target: sid,
          revision: session["revision"]?.integer))
      await model.load(sessionsQuery, fresh: true)
    } catch {
      failure = error.localizedDescription
    }
  }

  private func open() async {
    defer { opening = false }
    do {
      var body: [String: JSONValue] = ["mode": .string(mode)]
      if mode == "vnc" {
        guard let assets = Bundle.main.url(forResource: "noVNC", withExtension: nil) else {
          throw CLIFailure.invalid("This build lacks its bundled trusted VNC viewer.")
        }
        body["assets_dir"] = .string(assets.path)
      }
      let mutation = Mutation(.sharingOpen, target: target, body: .object(body))
      let settings = model.settings
      let session = terminal
      _ = try await model.perform(mutation, notifyOnSuccess: false) { operation in
        try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
    } catch { failure = error.localizedDescription }
  }
}
