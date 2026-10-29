import AppKit
import FoundationCore
import FoundationUI
import SwiftUI

@main
struct FoundationDesktopApp: App {
  @State private var model = AppModel(preview: CommandLine.arguments.contains("--preview"))

  var body: some Scene {
    Window("Foundation", id: "main") {
      WorkspaceView(model: model)
    }
    .defaultSize(width: 1440, height: 940)
    .commands {
      CommandMenu("Go") {
        Button("Back") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
        Divider()
        ForEach(
          Array(
            [WorkspaceSection.overview, .inbox, .tasks, .projects, .agents, .notes, .activity]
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
        Button("New message...") { model.editor = EditorRequest(.message) }
          .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!model.manualAvailable)
        Button("New task...") { model.editor = EditorRequest(.taskCreate) }
          .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!model.manualAvailable)
      }
    }
  }
}
