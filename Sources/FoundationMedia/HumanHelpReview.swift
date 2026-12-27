import FoundationCore
import SwiftUI

public struct HumanHelpButton: View {
  public let model: AppModel
  public let message: JSONValue
  @State private var diagnostics = false
  @State private var opening = false

  public init(model: AppModel, message: JSONValue) {
    self.model = model
    self.message = message
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let captured = model.messageCapturedAt(message.id ?? ""),
        let help = try? HumanHelp(message: message, capturedAt: captured)
      {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Button {
            opening = true
            Task {
              defer { opening = false }
              await model.beginHumanHelp(message)
            }
          } label: {
            if opening {
              HStack {
                ProgressView().controlSize(.small)
                Text("Checking access…")
              }
            } else {
              Label(
                help.live(at: context.date) ? help.title : "Help request expired or resolved",
                systemImage: help.mode == "vnc" ? "display" : "terminal")
            }
          }
          .disabled(opening || !help.live(at: context.date) || !model.manualAvailable || model.preview)
          .accessibilityIdentifier("open-human-help")
        }
      }
      if let target = model.messageHelpTarget(message) {
        Menu {
          Button("View selected screen", systemImage: "display") {
            model.beginMessageSharing(message, mode: "vnc")
          }
          .disabled(!model.availableCommands.contains("share open"))
          Button("View selected terminal", systemImage: "terminal") {
            model.beginMessageSharing(message, mode: "tmux")
          }
          .disabled(!model.availableCommands.contains("share open"))
          Button("Agent diagnostics", systemImage: "stethoscope") { diagnostics = true }
          Menu("Request sign-in", systemImage: "key") {
            ForEach(["codex", "copilot", "antigravity"], id: \.self) { provider in
              Button(provider == "antigravity" ? "Antigravity CLI" : provider.capitalized) {
                model.editor = EditorRequest(
                  .signInRequest, target: target,
                  basis: .object(["provider": .string(provider)]))
              }
            }
          }
          .disabled(
            !model.founderAgentControlsAvailable
              || !model.availableCommands.contains("agent request-sign-in"))
        } label: {
          Label("Help \(model.name(for: target))", systemImage: "lifepreserver")
        }
        .disabled(!model.messageReadAvailable || model.preview)
        .accessibilityIdentifier("message-agent-help")
      }
    }
    .sheet(isPresented: $diagnostics) {
      if let target = model.messageHelpTarget(message) {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("\(model.name(for: target)) diagnostics").font(.title2.bold())
            Spacer()
            Button("Close") { diagnostics = false }
          }
          ScrollView { AgentDiagnosticsPanel(model: model, agentID: target) }
        }
        .padding(20).frame(idealWidth: 800, idealHeight: 750)
      }
    }
  }
}

public struct HumanHelpReview: View {
  public let model: AppModel
  public let original: HumanHelp
  public let open: @MainActor (HumanHelp, JSONValue) async throws -> Void
  @State private var current: HumanHelp?
  @State private var grant: JSONValue?
  @State private var failure: String?
  @State private var busy = false
  @State private var desktopConfirmed = false
  @Environment(\.dismiss) private var dismiss

  public init(
    model: AppModel, help: HumanHelp,
    open: @escaping @MainActor (HumanHelp, JSONValue) async throws -> Void
  ) {
    self.model = model
    self.original = help
    self.open = open
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(original.title).font(.title2.bold())
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      LabeledContent("Target", value: model.name(for: original.target))
      LabeledContent(
        "Connection", value: original.mode == "vnc" ? "VNC screen" : "Protected tmux terminal")
      LabeledContent("Purpose", value: original.purpose)
      if !original.provider.isEmpty { LabeledContent("Provider", value: original.provider) }
      if let screen = original.scope["screen_id"]?.string {
        LabeledContent("Screen", value: screen)
      }
      if let application = original.scope["application_id"]?.string {
        LabeledContent("Application", value: application)
      }
      if let expiry = original.message["expires_at"]?.integer {
        Text("Help expires \(Date(timeIntervalSince1970: TimeInterval(expiry)).formatted()).")
          .font(.callout).foregroundStyle(.secondary)
      }
      Text(
        "Credentials stay only in the protected viewer. No clipboard sharing or transcript logging. Opening does not change automation mode or approve task execution."
      ).font(.callout)
      if current == nil && failure == nil {
        ProgressView("Checking permissions…").controlSize(.small)
      } else if grant == nil {
        Text(
          "No exact active grant exists. Review this scope before authorizing a persistent, revocable grant; opening remains a separate explicit action."
        ).font(.callout).foregroundStyle(.secondary)
        if original.scope["desktop_fallback"]?.boolean == true {
          Toggle(
            "I explicitly authorize whole-desktop capture for this scope", isOn: $desktopConfirmed)
        }
      } else {
        Text("An exact active grant will be reused. This connection lasts at most five minutes.")
          .font(.callout).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      TimelineView(.periodic(from: .now, by: 1)) { context in
        HStack {
          Button("Cancel") { dismiss() }.disabled(busy || model.writing)
          Spacer()
          if busy { ProgressView() }
          Button(grant == nil ? "Authorize reviewed scope" : original.title) {
            Task { await advance() }
          }
          .buttonStyle(.borderedProminent)
          .disabled(
            busy || model.writing || !(current?.live(at: context.date) ?? false)
              || !model.manualAvailable
              || (grant == nil
                && (!model.founderAdministrationAvailable
                  || (original.scope["desktop_fallback"]?.boolean == true && !desktopConfirmed)))
          )
        }
      }
    }
    .padding(24)
    .task { await refresh() }
    .interactiveDismissDisabled(busy || model.writing)
  }

  private func refresh() async {
    do { try await revalidate() } catch { failure = error.localizedDescription }
  }

  private func revalidate() async throws {
    let message = try await model.readForHuman(ReadQuery(.message, id: original.id))
    let help = try HumanHelp(message: message)
    guard help.scope == original.scope, help.target == original.target, help.live(),
      message["recipient_id"]?.string == model.actor?.id
    else { throw CLIFailure.invalid("This help request expired, resolved or changed scope.") }
    let grants = try await model.readForHuman(ReadQuery(.grants))
    current = help
    grant = grants.array?.first { help.matches($0, requester: model.actor?.id ?? "") }
  }

  private func advance() async {
    busy = true
    defer { busy = false }
    do {
      let reviewedGrant = grant?.id
      failure = nil
      try await revalidate()
      guard reviewedGrant == grant?.id else {
        throw CLIFailure.invalid("Permissions changed. Review the updated access before continuing.")
      }
      guard let current else { throw CLIFailure.invalid("Fresh help metadata is required.") }
      if let grant {
        let fresh = try await model.readForHuman(ReadQuery(.grant, id: grant.id ?? ""))
        guard current.matches(fresh, requester: model.actor?.id ?? "") else {
          throw CLIFailure.invalid("The retained assistance grant was revoked or changed.")
        }
        try await open(current, fresh)
      } else {
        let proposal = try await model.perform(
          current.authorization(requester: model.actor?.id ?? ""))
        guard proposal.state == .accepted else {
          throw CLIFailure.invalid(
            "Assistance authorization is not confirmed; inspect the retained operation.")
        }
        try await revalidate()
      }
    } catch { failure = error.localizedDescription }
  }
}
