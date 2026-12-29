import AppKit
import FoundationCore
import FoundationUI
import ObjectiveC
import SwiftUI

enum MacOSAppKitStability {
  @MainActor private static var installed = false
  @MainActor private static var insideCampoGeometryChange = false

  /// Guards against a macOS 27 AppKit infinite recursion in
  /// `-[NSCampoLightweightUIController parentWindowGeometryDidChange:]` where
  /// repositioning the Writing Tools child affordance window near screen edges
  /// synchronously re-posts parent window move notifications until stack overflow.
  @MainActor static func installIfNeeded() {
    guard !installed else { return }
    installed = true
    guard let cls = NSClassFromString("NSCampoLightweightUIController") else { return }
    let selector = NSSelectorFromString("parentWindowGeometryDidChange:")
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    let originalIMP = method_getImplementation(method)
    typealias OriginalFn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
    let original = unsafeBitCast(originalIMP, to: OriginalFn.self)
    let block: @convention(block) (AnyObject, AnyObject?) -> Void = { receiver, notification in
      MainActor.assumeIsolated {
        guard !insideCampoGeometryChange else { return }
        insideCampoGeometryChange = true
        defer { insideCampoGeometryChange = false }
        original(receiver, selector, notification)
      }
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }
}

@main
struct FoundationDesktopApp: App {
  @State private var model = AppModel(preview: CommandLine.arguments.contains("--preview"))

  init() {
    MacOSAppKitStability.installIfNeeded()
  }

  var body: some Scene {
    Window("Foundation", id: "main") {
      if #available(macOS 15.0, *) {
        WorkspaceView(model: model)
          .writingToolsBehavior(.disabled)
      } else {
        WorkspaceView(model: model)
      }
    }
    .defaultSize(width: 1440, height: 940)
    .commands {
      CommandGroup(after: .appInfo) {
        if model.actor?.founder == true, model.updates != nil, model.connected {
          Button("Foundation Updates…") { model.showingFoundationUpdates = true }
        }
      }
      CommandMenu("Go") {
        Button("Back") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
        Divider()
        if model.actor?.founder == true {
          Button("AI assistant") { model.section = .chat }
            .keyboardShortcut("0")
        }
        ForEach(
          Array(
            [WorkspaceSection.tasks, .messages, .projects, .agents, .files, .notes, .activity, .sessions]
              .enumerated()), id: \.offset
        ) { index, section in
          Button(section.title) { model.section = section }
            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
        }
      }
      CommandGroup(replacing: .appTermination) {
        Button("Quit Foundation") {
          Task { if await model.shutdown() { NSApplication.shared.terminate(nil) } }
        }.keyboardShortcut("q")
      }
      CommandGroup(after: .newItem) {
        if model.actor?.founder == true {
          Button("New chat...") {
            model.section = .chat
            Task { _ = await model.createChat() }
          }
          .keyboardShortcut("k", modifiers: [.command, .shift])
          .disabled(!model.founderChatAvailable || model.chatBusy)
        }
        Button("Open Messages...") { model.section = .messages }
          .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!model.connected)
        Button("New task...") { model.editor = EditorRequest(.taskCreate) }
          .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!model.manualAvailable)
      }
    }
  }
}
