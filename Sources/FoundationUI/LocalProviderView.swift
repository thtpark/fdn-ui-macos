import AppKit
import FoundationCore
import SwiftUI

struct LocalProviderTerminalRequest: Identifiable, Equatable, Sendable {
  static let geminiKeyButtonTitle = "Configure GEMINI_API_KEY..."
  static let codexLoginHelp =
    "Click the terminal and press Return for ChatGPT. For an OpenAI API key, press 2 then Return, even if the number is hidden. Wait for the hidden key prompt before entering your key. This changes the Codex login on the selected computer. API usage is billed separately."

  enum Kind: Equatable, Sendable {
    case installOrUpdate(provider: String)
    case login(provider: String, flag: String?)
    case localModelInit
  }

  let id = UUID()
  let kind: Kind

  var providerID: String {
    switch kind {
    case .installOrUpdate(let provider), .login(let provider, _):
      return provider
    case .localModelInit:
      return "local"
    }
  }

  var providerDisplayName: String {
    ChatProviderOption(id: providerID).displayName
  }

  var title: String {
    switch kind {
    case .installOrUpdate:
      return "Install / update \(providerDisplayName)"
    case .login("codex", "--openai-api-key"):
      return "Use an OpenAI API key with Codex"
    case .login("antigravity", "--gemini-api-key"):
      return "Configure Antigravity CLI API key"
    case .login("antigravity", "--oauth"):
      return "Sign in to Antigravity CLI (Google OAuth)"
    case .login("antigravity", "--clear-api-key"):
      return "Clear saved Antigravity GEMINI_API_KEY"
    case .login:
      return "Sign in to \(providerDisplayName)"
    case .localModelInit:
      return "Initialize local model (Qwen 3.8 27B)"
    }
  }

  var instructions: String {
    switch kind {
    case .installOrUpdate("antigravity"):
      return
        "Downloads and verifies the official standalone Antigravity CLI (`agy`) release archive by SHA-256, checks ACP compatibility, and links it for this Mac."
    case .installOrUpdate:
      return
        "Downloads, verifies integrity/signatures, capability-checks, and links the latest \(providerDisplayName) CLI on this Mac."
    case .login("codex", "--openai-api-key"):
      return
        "Wait for the hidden prompt in the protected terminal. Enter your OpenAI API key there and press Return. Codex saves it as the active login on this Mac. OpenAI bills API usage separately from your ChatGPT plan."
    case .login("codex", _):
      return Self.codexLoginHelp
    case .login("antigravity", "--gemini-api-key"):
      return
        "Click inside the protected terminal below, paste your GEMINI_API_KEY (Cmd+V; input stays hidden), and press Return. The key is verified against Google's Gemini API, stored privately (0600) in your active Foundation state_dir, and unlocks Gemini 4 Carbon, Neon, Argon, and Hydrogen."
    case .login("antigravity", "--oauth"):
      return
        "Follow the `agy acp --login` Google OAuth instructions in the terminal below. Click any HTTPS verification link to open the temporary sign-in browser."
    case .login("antigravity", "--clear-api-key"):
      return
        "Removes the saved GEMINI_API_KEY from this Mac's Foundation provider state."
    case .login("antigravity", _):
      return
        "Choose 1 for GEMINI_API_KEY (recommended), 2 for Google OAuth (`agy acp --login`), or 3 to clear a saved API key directly in the protected terminal below."
    case .login:
      return
        "Follow the device-code sign-in instructions in the protected terminal below. Click the HTTPS verification link to open the temporary browser and enter the one-time code."
    case .localModelInit:
      return
        "Checks available RAM/VRAM, downloads verified local runtime and quantized Qwen 3.8 27B weights on this Mac, and publishes authenticated model options."
    }
  }

  var command: [String] {
    switch kind {
    case .installOrUpdate(let provider):
      return ["provider", "update", "--provider", provider]
    case .login(let provider, let flag):
      if let flag {
        return ["provider", "login", "--provider", provider, flag]
      }
      return ["provider", "login", "--provider", provider]
    case .localModelInit:
      return ["local-model", "init", "--quantized"]
    }
  }

  func completionMessage(for option: ChatProviderOption?) -> String {
    guard let option, option.id == providerID, option.ready else {
      return "Command completed. Recheck provider status."
    }
    if option.authentication == "credentials-present-unverified" {
      return "Codex found saved credentials. Access has not been verified."
    }
    return "\(providerDisplayName) is authenticated and ready (\(option.models.count) models available)."
  }
}

struct LocalProviderTerminalSheet: View {
  let model: AppModel
  let request: LocalProviderTerminalRequest
  var onCompleted: (() -> Void)? = nil

  @State private var terminal = ProtectedTerminalSession()
  @State private var started = false
  @State private var exitStatus: Int32?
  @State private var syncingCatalog = false
  @State private var failure: String?
  @Environment(\.dismiss) private var dismiss

  private var readyOption: ChatProviderOption? {
    let source = model.localProviders.isEmpty ? model.chatProviders : model.localProviders
    return source.first { $0.id == request.providerID && $0.ready }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageHeading(title: request.title) {}
      Text(request.instructions)
        .font(.callout)
        .foregroundStyle(.secondary)
      if let failure {
        ErrorNotice(message: failure)
      }
      if let exitStatus {
        if exitStatus == 0 {
          HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(
              syncingCatalog
                ? "Command succeeded. Refreshing local readiness and publishing authenticated model options..."
                : request.completionMessage(for: readyOption)
            )
            .font(.callout.weight(.medium))
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        } else {
          ErrorNotice(
            message:
              "The command exited with status \(exitStatus). Review the terminal output above and retry if needed."
          )
        }
      }

      ProtectedSessionContent(session: terminal)

      Divider()
      HStack(spacing: 12) {
        if terminal.running {
          ProgressView().controlSize(.small)
          Text("Interactive protected terminal active — credentials stay out of JSON and logs.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("Stop", role: .destructive) { terminal.cancel() }
        } else {
          Button("Close") {
            terminal.erase()
            dismiss()
          }
          .keyboardShortcut(.cancelAction)
          if exitStatus != nil && exitStatus != 0 && !model.preview {
            Button("Retry") {
              Task { await runCommand() }
            }
          }
          Spacer()
          if model.founderChatAvailable, let ready = readyOption, ready.ready {
            Button("Use \(ready.displayName) in Chat") {
              model.selectChatProvider(ready.id)
              model.section = .chat
              terminal.erase()
              onCompleted?()
              dismiss()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("use-provider-in-chat")
          }
        }
      }
    }
    .padding(24)
    .frame(minWidth: 780, idealWidth: 960, minHeight: 560, idealHeight: 680)
    .interactiveDismissDisabled(terminal.running || syncingCatalog)
    .task {
      guard !started else { return }
      started = true
      await runCommand()
    }
    .onDisappear {
      terminal.cancel()
      terminal.erase()
    }
  }

  private func runCommand() async {
    guard !model.preview else {
      failure = "Preview mode does not launch local provider installation or login processes."
      return
    }
    failure = nil
    exitStatus = nil
    do {
      let code = try await terminal.runLocalProviderCommand(
        settings: model.settings, command: request.command)
      exitStatus = code
      syncingCatalog = true
      await model.refreshLocalProviders()
      if code == 0 {
        await model.publishLocalModelOptionsBestEffort()
      }
      syncingCatalog = false
      if code == 0 {
        onCompleted?()
      }
    } catch is CancellationError {
      syncingCatalog = false
    } catch {
      syncingCatalog = false
      failure = error.localizedDescription
    }
  }
}

struct LocalProviderBrowserSheet: View {
  let model: AppModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("AI providers on this Mac").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      ScrollView {
        LocalProviderManagementCard(model: model, onUseInChat: { dismiss() })
      }
    }
    .padding(24)
    .frame(minWidth: 760, idealWidth: 920, minHeight: 520, idealHeight: 640)
  }
}

struct LocalProviderManagementCard: View {
  let model: AppModel
  var onUseInChat: (() -> Void)? = nil
  @State private var terminalRequest: LocalProviderTerminalRequest?

  private static let orderedIDs = ["antigravity", "copilot", "codex", "local"]

  private var displayedProviders: [ChatProviderOption] {
    let source = model.localProviders.isEmpty ? model.chatProviders : model.localProviders
    return Self.orderedIDs.map { id in
      source.first(where: { $0.id == id })
        ?? ChatProviderOption(id: id, authentication: "checking")
    }
  }

  var body: some View {
    WorkspaceCard {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("AI providers on this Mac").font(.headline)
          Text(
            "Install and sign in to standalone CLI providers directly in a protected local terminal. Authenticated providers immediately unlock in Founder Chat and publish model options for this Mac."
          )
          .font(.callout)
          .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          Task { await model.refreshLocalProviders() }
        } label: {
          if model.loadingLocalProviders || model.chatLoadingProviders {
            ProgressView().controlSize(.small)
          } else {
            Label("Refresh status", systemImage: "arrow.clockwise")
          }
        }
        .disabled(model.loadingLocalProviders || model.chatLoadingProviders)
        .accessibilityIdentifier("refresh-local-providers")
      }

      Divider()

      VStack(alignment: .leading, spacing: 14) {
        ForEach(displayedProviders) { option in
          providerRow(option)
          if option.id != Self.orderedIDs.last {
            Divider()
          }
        }
      }

      Divider()

      VStack(alignment: .leading, spacing: 6) {
        Label("Switching remote worker agents to Antigravity CLI", systemImage: "server.rack")
          .font(.subheadline.weight(.semibold))
        Text(
          "1. Ensure Antigravity CLI is installed on the worker (`agent-cli provider update --provider antigravity`).\n2. Open Agents → select the worker → Request sign-in... (or Sharing & protected help → choose Antigravity CLI → Open terminal) to enter GEMINI_API_KEY or complete Google OAuth on that worker.\n3. Open Set provider & model defaults on that worker, click Refresh authenticated options, and choose Antigravity CLI."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .task {
      if model.localProviders.isEmpty {
        await model.refreshLocalProviders()
      }
    }
    .sheet(item: $terminalRequest) { req in
      LocalProviderTerminalSheet(
        model: model, request: req, onCompleted: onUseInChat)
    }
  }

  @ViewBuilder
  private func providerRow(_ option: ChatProviderOption) -> some View {
    let installed = !option.path.isEmpty
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(option.displayName).font(.headline)
        if !option.version.isEmpty {
          Text("v\(option.version)")
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
        StateBadge(text: option.statusLabel)
        Spacer()
        if model.founderChatAvailable && option.ready {
          if model.selectedChatProvider == option.id {
            Label("Selected in Chat", systemImage: "checkmark.circle.fill")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.green)
          } else {
            Button("Use in Chat") {
              model.selectChatProvider(option.id)
              model.section = .chat
              onUseInChat?()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("provider-use-in-chat-\(option.id)")
          }
        }
      }

      Text(providerSubtitle(option, installed: installed))
        .font(.caption)
        .foregroundStyle(.secondary)

      if !option.models.isEmpty {
        let previewModels = option.models.prefix(5).joined(separator: ", ")
        let extra = option.models.count > 5 ? " (+\(option.models.count - 5) more)" : ""
        Text("Models: \(previewModels)\(extra)")
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
      }
      if let catalogError = option.catalogError, !catalogError.isEmpty {
        Text("Catalog note: \(catalogError)")
          .font(.caption2)
          .foregroundStyle(.orange)
      }

      HStack(spacing: 10) {
        if option.id == "antigravity" {
          Button(installed ? "Update CLI..." : "Install Antigravity CLI...") {
            terminalRequest = LocalProviderTerminalRequest(
              kind: .installOrUpdate(provider: "antigravity"))
          }
          .disabled(model.preview)
          .accessibilityIdentifier("provider-install-antigravity")

          Button(LocalizedStringKey(LocalProviderTerminalRequest.geminiKeyButtonTitle)) {
            terminalRequest = LocalProviderTerminalRequest(
              kind: .login(provider: "antigravity", flag: "--gemini-api-key"))
          }
          .buttonStyle(.borderedProminent)
          .disabled(!installed || model.preview)
          .accessibilityIdentifier("provider-apikey-antigravity")

          Button("Google OAuth...") {
            terminalRequest = LocalProviderTerminalRequest(
              kind: .login(provider: "antigravity", flag: "--oauth"))
          }
          .disabled(!installed || model.preview)
          .accessibilityIdentifier("provider-oauth-antigravity")

          Menu("More") {
            Button("Interactive login menu...") {
              terminalRequest = LocalProviderTerminalRequest(
                kind: .login(provider: "antigravity", flag: nil))
            }
            Button("Clear saved GEMINI_API_KEY...", role: .destructive) {
              terminalRequest = LocalProviderTerminalRequest(
                kind: .login(provider: "antigravity", flag: "--clear-api-key"))
            }
          }
          .disabled(!installed || model.preview)
          .fixedSize()
        } else if option.id == "copilot" || option.id == "codex" {
          Button(installed ? "Update CLI..." : "Install \(option.displayName)...") {
            terminalRequest = LocalProviderTerminalRequest(
              kind: .installOrUpdate(provider: option.id))
          }
          .disabled(model.preview)
          .accessibilityIdentifier("provider-install-\(option.id)")

          Button(option.ready ? "Switch account / Re-sign in..." : "Sign in...") {
            terminalRequest = LocalProviderTerminalRequest(
              kind: .login(provider: option.id, flag: nil))
          }
          .disabled(!installed || model.preview)
          .accessibilityIdentifier("provider-login-\(option.id)")
          if option.id == "codex" {
            Button("Use API key...") {
              terminalRequest = LocalProviderTerminalRequest(
                kind: .login(provider: "codex", flag: "--openai-api-key"))
            }
            .disabled(!installed || model.preview)
            .accessibilityIdentifier("provider-apikey-codex")
          }
        } else if option.id == "local" {
          Button(option.ready ? "Re-verify local model..." : "Initialize Qwen 3.8 27B...") {
            terminalRequest = LocalProviderTerminalRequest(kind: .localModelInit)
          }
          .disabled(model.preview)
          .accessibilityIdentifier("provider-init-local")
        }
      }
      .controlSize(.small)
    }
    .padding(.vertical, 4)
  }

  private func providerSubtitle(_ option: ChatProviderOption, installed: Bool) -> String {
    switch option.id {
    case "antigravity":
      return installed
        ? "Official standalone `agy` CLI over ACP. Sign in with a GEMINI_API_KEY (recommended for Gemini 4 Carbon/Neon/Argon/Hydrogen) or Google OAuth."
        : "Not installed yet on this Mac. Click 'Install Antigravity CLI...' first, then configure your GEMINI_API_KEY or Google OAuth."
    case "copilot":
      return installed
        ? "GitHub Copilot CLI using device-code authentication."
        : "Not installed yet on this Mac. Click 'Install Copilot...' to stage and verify it."
    case "codex":
      return installed
        ? "Sign in with ChatGPT or use an OpenAI API key with separate billing."
        : "Not installed yet on this Mac. Click 'Install Codex...' to stage and verify it."
    case "local":
      return installed
        ? "On-device Ollama runtime running local weights without vendor sign-in."
        : "Runs Qwen 3.8 27B locally on this Mac when sufficient unified memory is available (no API key or login needed)."
    default:
      return option.statusLabel
    }
  }
}
