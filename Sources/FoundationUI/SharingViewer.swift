import FoundationCore
import FoundationMedia
import SwiftUI

struct SharingViewer: View {
  let model: AppModel
  let target: String
  let mode: String
  @State private var terminal = ProtectedTerminalSession()
  @State private var failure: String?
  @State private var result: JSONValue?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("\(model.name(for: target)) / \(mode == "vnc" ? "Screen" : "Terminal")").font(
          .title2.bold())
        Spacer()
        if terminal.running {
          Button("Disconnect") { terminal.disconnect() }
        } else {
          Button("Close") {
            terminal.erase()
            dismiss()
          }
        }
      }
      Text(
        "Permanent Founder view — view-only during execution. Input is accepted only after Founder requests it and the target acknowledges a task-safe handoff. Closing this viewer does not cancel the task."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let failure { ErrorNotice(message: failure) }
      ScrollView {
        ProtectedSessionContent(session: terminal)
        SharingReview(model: model, target: target, allowsOpening: false) { _, _ in }
      }
      if let result { JSONInspector(value: result, title: "Observed sharing-session closure") }
    }
    .padding(22).frame(minWidth: 850, idealWidth: 1150, minHeight: 700)
    .interactiveDismissDisabled(terminal.running)
    .task { await open() }
    .onChange(of: model.connected) { _, connected in if !connected { terminal.cancel() } }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  private func open() async {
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
      let proposal = try await model.perform(mutation, notifyOnSuccess: false) { operation in
        try await session.run(
          ProtectedInvocation(settings: settings, mutation: mutation, operationID: operation))
      }
      result = proposal.result
    } catch { failure = error.localizedDescription }
  }
}
