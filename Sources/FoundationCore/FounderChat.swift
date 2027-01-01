import CryptoKit
import Darwin
import Foundation

public struct ChatProviderOption: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let version: String
  public let path: String
  public let authentication: String
  public let models: [String]
  public let catalogError: String?
  public let problem: String?
  public let stateDir: String

  public init(
    id: String, version: String = "", path: String = "", authentication: String = "unknown",
    models: [String] = [], catalogError: String? = nil, problem: String? = nil,
    stateDir: String = ""
  ) {
    self.id = id
    self.version = version
    self.path = path
    self.authentication = authentication
    self.models = models
    self.catalogError = catalogError
    self.problem = problem
    self.stateDir = stateDir
  }

  private enum CodingKeys: String, CodingKey {
    case id, version, path, authentication, models, catalogError, problem, stateDir
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
    path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
    authentication =
      try container.decodeIfPresent(String.self, forKey: .authentication) ?? "unknown"
    models = try container.decodeIfPresent([String].self, forKey: .models) ?? []
    catalogError = try container.decodeIfPresent(String.self, forKey: .catalogError)
    problem = try container.decodeIfPresent(String.self, forKey: .problem)
    stateDir = try container.decodeIfPresent(String.self, forKey: .stateDir) ?? ""
  }

  public var displayName: String {
    [
      "codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity CLI", "local": "Local",
      "openai": "OpenAI", "anthropic": "Anthropic", "gemini": "Google Gemini",
      "openai-compatible": "Custom HTTPS",
    ][id] ?? id
  }

  public var ready: Bool {
    guard !path.isEmpty, problem == nil else { return false }
    return authentication == "authenticated"
      || (id == "codex" && authentication == "credentials-present-unverified")
  }

  public var statusLabel: String {
    if ready {
      return authentication == "credentials-present-unverified"
        ? "Credentials present" : "Authenticated"
    }
    if let problem, !problem.isEmpty { return problem }
    switch authentication {
    case "login-required", "sign-in-required": return "Sign-in required"
    case "credentials-rejected": return "Credentials rejected"
    default: return path.isEmpty ? "Not installed" : authentication
    }
  }
}

public struct ChatActionRecord: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let step: Int
  public var category: String
  public var summary: String
  public var state: String
  public var operationID: String?
  public var detail: JSONValue?

  public init(
    id: String = "act_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    step: Int, category: String, summary: String, state: String = "running",
    operationID: String? = nil, detail: JSONValue? = nil
  ) {
    self.id = id
    self.step = step
    self.category = category
    self.summary = summary
    self.state = state
    self.operationID = operationID
    self.detail = detail
  }
}

public struct ChatTurn: Codable, Hashable, Identifiable, Sendable {
  public enum State: String, Codable, Hashable, Sendable {
    case running, completed, failed, cancelled
  }

  public let id: String
  public let userPrompt: String
  public let createdAt: Int64
  public var completedAt: Int64?
  public let provider: String
  public let model: String
  public var state: State
  public var actions: [ChatActionRecord]
  public var assistantReply: String
  public var error: String?

  public init(
    id: String = "turn_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    userPrompt: String, createdAt: Int64 = Int64(Date().timeIntervalSince1970),
    completedAt: Int64? = nil, provider: String, model: String, state: State = .running,
    actions: [ChatActionRecord] = [], assistantReply: String = "", error: String? = nil
  ) {
    self.id = id
    self.userPrompt = userPrompt
    self.createdAt = createdAt
    self.completedAt = completedAt
    self.provider = provider
    self.model = model
    self.state = state
    self.actions = actions
    self.assistantReply = assistantReply
    self.error = error
  }
}

public struct ChatConversation: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let binding: IdentityBinding
  public let settings: ConnectionSettings
  public var title: String
  public var provider: String
  public var model: String
  public var userPinnedModel: Bool
  public let createdAt: Int64
  public var updatedAt: Int64
  public var turns: [ChatTurn]

  public init(
    id: String = "chat_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    binding: IdentityBinding, settings: ConnectionSettings, title: String = "New chat",
    provider: String = "copilot", model: String = "", userPinnedModel: Bool = false,
    createdAt: Int64 = Int64(Date().timeIntervalSince1970),
    updatedAt: Int64? = nil, turns: [ChatTurn] = []
  ) {
    self.id = id
    self.binding = binding
    self.settings = settings
    self.title = title
    self.provider = provider
    self.model = model
    self.userPinnedModel = userPinnedModel
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
    self.turns = turns
  }

  private enum CodingKeys: String, CodingKey {
    case id, binding, settings, title, provider, model, userPinnedModel, createdAt, updatedAt, turns
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    binding = try container.decode(IdentityBinding.self, forKey: .binding)
    settings = try container.decode(ConnectionSettings.self, forKey: .settings)
    title = try container.decode(String.self, forKey: .title)
    provider = try container.decode(String.self, forKey: .provider)
    model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
    userPinnedModel = try container.decodeIfPresent(Bool.self, forKey: .userPinnedModel) ?? false
    createdAt = try container.decode(Int64.self, forKey: .createdAt)
    updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? createdAt
    turns = try container.decodeIfPresent([ChatTurn].self, forKey: .turns) ?? []
  }

  public static func derivedTitle(from prompt: String) -> String {
    let firstLine =
      prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
    let collapsed =
      firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if collapsed.isEmpty { return "New chat" }
    if collapsed.count <= 60 { return collapsed }
    return String(collapsed.prefix(57)) + "..."
  }

  public static func compactedForStorage(_ conversation: ChatConversation) -> ChatConversation {
    var copy = conversation
    for turnIdx in copy.turns.indices {
      for actIdx in copy.turns[turnIdx].actions.indices {
        if let detail = copy.turns[turnIdx].actions[actIdx].detail {
          copy.turns[turnIdx].actions[actIdx].detail = ChatRedactor.sanitize(
            detail, maxArrayItems: 40, maxStringBytes: 4_096)
        }
      }
    }
    return copy
  }

  public static func preferredInteractiveModel(
    from rawModel: String, availableModels: [String] = []
  ) -> String {
    let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.lowercased().hasSuffix("-xhigh") else { return trimmed }
    let base = String(trimmed.dropLast("-xhigh".count))
    let highCandidate = base + "-high"
    if availableModels.isEmpty || availableModels.contains(highCandidate) {
      return highCandidate
    }
    return trimmed
  }
}

public enum DirectCLICommand {
  public enum Classification: Equatable, Sendable {
    case read
    case write
    case protectedUI(String)
    case unsupported(String)
  }

  private static let forbiddenGlobalFlags: Set<String> = [
    "--config", "--json", "--non-interactive", "--operation-id", "--expected-rev", "--timeout",
  ]

  public static func validateTokens(_ arguments: [String], allowStdinFlag: Bool = false) throws {
    guard !arguments.isEmpty, arguments.count <= 64 else {
      throw CLIFailure.invalid("Provide between 1 and 64 agent-cli arguments.")
    }
    let first = arguments[0]
    guard !first.isEmpty,
      !first.hasPrefix("-") || ["--version", "--help", "-h"].contains(first)
    else {
      throw CLIFailure.invalid("Choose an agent-cli command without leading global options.")
    }
    for (index, token) in arguments.enumerated() {
      guard !token.isEmpty, token.utf8.count <= 4096, !token.contains("\0") else {
        throw CLIFailure.invalid("CLI arguments must be nonempty bounded UTF-8 without NUL.")
      }
      if forbiddenGlobalFlags.contains(token)
        || forbiddenGlobalFlags.contains(where: { token.hasPrefix($0 + "=") })
      {
        throw CLIFailure.invalid(
          "Omit global flags (\(token)); the app supplies connection, timeout and operation flags."
        )
      }
      if token == "--input" || token.hasPrefix("--input=") {
        if allowStdinFlag && index == arguments.count - 2 && arguments.last == "-" {
          continue
        }
        throw CLIFailure.invalid(
          "Pass JSON command input in the structured 'input' field instead of '--input' flags.")
      }
    }
  }

  public static func classify(arguments: [String], hasInput: Bool = false) throws -> Classification
  {
    try validateTokens(arguments)
    for token in arguments {
      if token == "--" { break }
      if token == "--help" || token == "-h" { return .read }
    }
    let first = arguments[0]
    if ["--version", "help", "status", "doctor"].contains(first) {
      return hasInput ? .unsupported("\(first) accepts no JSON input.") : .read
    }
    let second = arguments.count > 1 && !arguments[1].hasPrefix("-") ? arguments[1] : ""
    let pair = second.isEmpty ? first : "\(first) \(second)"

    if first == "improvement" {
      return .unsupported(
        "'improvement' commands were retired; create and manage tasks directly with taskCreate and taskChange in project_foundation or the tool's owning project."
      )
    }
    if [
      "observe", "serve", "gateway", "upgrade-helper", "restart-helper", "request-worker",
      "software-helper", "software-worker", "software-recover", "upgrade-lease",
      "message-worker", "software-mailbox", "repository remote", "agent add-relay",
      "share stream", "share terminal", "accounts serve",
    ].contains(pair) || ["observe", "serve", "gateway"].contains(first) {
      return .unsupported(
        "'\(pair)' is a long-running or internal binary protocol stream, not a one-shot CLI action."
      )
    }
    if first == "watch" && !arguments.contains("--once") {
      return .unsupported("Pass '--once' to 'watch' for a bounded event snapshot.")
    }
    if pair == "provider exec" {
      return .unsupported(
        "'provider exec' emits raw terminal output; use 'provider status --provider NAME' for structured checks."
      )
    }
    switch pair {
    case "agent recheck":
      return .protectedUI("Choose the exact operation in Agent diagnostics to request a recheck.")
    case "agent add":
      return .protectedUI(
        "Adding an agent requires SSH host-key and credential prompts in the protected human terminal. Use ui_open_sheet with sheet='add_agent'."
      )
    case "assistance open":
      return .protectedUI(
        "Opening an authentication session requires the protected human viewer. Use ui_open_sheet with sheet='human_help' or navigate to section='sessions'."
      )
    case "share open":
      return .protectedUI(
        "Opening a shared terminal or screen requires the protected human viewer. Use ui_open_sheet with sheet='sharing'."
      )
    case "session open":
      return .protectedUI(
        "Interactive session opening requires a protected human terminal.")
    case "provider login":
      return .protectedUI(
        "Provider sign-in requires a human terminal so credentials never enter model context.")
    default: break
    }

    let readPairs: Set<String> = [
      "repository list", "repository show",
      "software list", "software show", "software inventory", "software consumers",
      "software control", "software status", "software deployment", "software maintenance",
      "build show", "release list", "release show",
      "config show", "mode show", "preferences show", "inventory show",
      "agent list", "agent show", "agent identity", "agent operation", "agent add-status",
      "agent model-options", "agent environment", "agent usage", "agent usage-query",
      "agent recovery",
      "project list", "project show", "device list", "announcement audience",
      "task list", "task show", "task history", "task runs", "task run",
      "discussion list", "discussion show", "mention list",
      "message show", "message diagnose", "message inbox", "message list", "message thread",
      "message thread-page",
      "room list", "room show", "room messages", "room message", "room deliveries",
      "session list", "session show", "assistance list", "assistance show", "assistance status",
      "knowledge list", "knowledge show", "knowledge history",
      "note show", "note history", "note context",
      "file upload-status", "file download-status", "file list", "file show", "file chunk",
      "publication list", "publication show", "publication versions", "publication version",
      "workspace list", "screen list", "provider status", "local-model status",
      "work prompt", "work status", "service plan", "service status",
      "guide list", "guide show",
      "share show", "share sessions", "share status",
    ]
    if !hasInput {
      if first == "watch" && arguments.contains("--once") { return .read }
      if pair == "repository upstream" { return .read }
      if pair == "agent diagnose" && !arguments.contains("--refresh") { return .read }
      if pair == "local-model init" {
        let rest = Array(arguments.dropFirst(2))
        let hasTarget =
          (rest.first.map { !$0.hasPrefix("-") } == true)
          || rest.contains("--agent")
          || rest.contains(where: { $0.hasPrefix("--agent=") })
        if !hasTarget {
          return .unsupported(
            "Provide a target AGENT_ID to queue a Founder local-model-init operation.")
        }
      }
      if readPairs.contains(pair) { return .read }
    }
    return .write
  }

  public static func supportsExactReplay(arguments: [String]) -> Bool {
    guard let first = arguments.first else { return false }
    let second = arguments.count > 1 ? arguments[1] : ""
    let pair = second.isEmpty ? first : "\(first) \(second)"
    let nonReplayableFirst: Set<String> = [
      "config", "preferences", "knowledge", "inventory", "workspace", "provider", "guide",
      "service",
    ]
    if nonReplayableFirst.contains(first) { return false }
    let nonReplayablePairs: Set<String> = [
      "mode set", "repository link", "repository bundle", "repository upstream",
      "build download", "file upload", "file transfer", "file download",
      "software plan", "upgrade plan",
    ]
    return !nonReplayablePairs.contains(pair)
  }
}

public struct ChatModelContextWindow: Equatable, Sendable {
  public let maxContextTokens: Int
  public let targetPromptBytes: Int
  public let maxPromptBytes: Int
  public let maxOutputTokens: Int

  public init(
    maxContextTokens: Int,
    targetPromptBytes: Int? = nil,
    maxPromptBytes: Int? = nil,
    maxOutputTokens: Int = 16_384
  ) {
    self.maxContextTokens = maxContextTokens
    let computedTarget = targetPromptBytes ?? max(maxContextTokens * 4, 512 * 1024)
    self.targetPromptBytes = computedTarget
    self.maxPromptBytes = maxPromptBytes ?? max(computedTarget, 4 * 1024 * 1024)
    self.maxOutputTokens = maxOutputTokens
  }

  private static let copilotLongContextModels: Set<String> = [
    "claude-fable-5", "claude-fable-5.1", "claude-haiku-5.5", "claude-opus-5.5",
    "claude-sonnet-5.5", "gemini-3.8-flash", "gemini-4-argon", "gemini-4-carbon",
    "gemini-4-neon", "gpt-5.6-sol", "gpt-6-astra", "gpt-6-luna", "gpt-6-sol",
    "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "grok-4.6", "grok-4.7",
  ]

  public static func supportsCopilotLongContextTier(model: String) -> Bool {
    let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return false }
    let leaf = normalized.split(separator: "/").last.map(String.init) ?? normalized
    return copilotLongContextModels.contains(leaf)
  }

  public static func resolve(providerID: String, model: String) -> ChatModelContextWindow {
    let provider = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let rawModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let leaf = rawModel.split(separator: "/").last.map(String.init) ?? rawModel

    if provider == "gemini" || provider == "antigravity" || leaf.contains("gemini") {
      if leaf.contains("1.5-pro") {
        return ChatModelContextWindow(
          maxContextTokens: 2_097_152,
          targetPromptBytes: 1_200_000,
          maxPromptBytes: 8 * 1024 * 1024,
          maxOutputTokens: 8_192)
      }
      let outputTokens = (leaf.contains("2.0") || leaf.contains("1.5")) ? 8_192 : 65_536
      return ChatModelContextWindow(
        maxContextTokens: 1_048_576,
        targetPromptBytes: 1_200_000,
        maxPromptBytes: 8 * 1024 * 1024,
        maxOutputTokens: outputTokens)
    }

    if supportsCopilotLongContextTier(model: leaf) || leaf.contains("grok-4") {
      return ChatModelContextWindow(
        maxContextTokens: 1_000_000,
        targetPromptBytes: 1_200_000,
        maxPromptBytes: 8 * 1024 * 1024,
        maxOutputTokens: 32_768)
    }

    if provider == "anthropic" || leaf.contains("claude") {
      let is1M =
        leaf.contains("opus-4-6") || leaf.contains("sonnet-4-6") || leaf.contains("-5")
        || leaf.contains("fable")
      let outputTokens = leaf.contains("3-5-haiku") ? 8_192 : 16_384
      return ChatModelContextWindow(
        maxContextTokens: is1M ? 1_000_000 : 200_000,
        targetPromptBytes: is1M ? 1_200_000 : 800 * 1024,
        maxPromptBytes: 4 * 1024 * 1024,
        maxOutputTokens: outputTokens)
    }

    if provider == "local" || leaf.contains("qwen") {
      let physicalGiB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))
      let tokens: Int
      switch physicalGiB {
      case 128...: tokens = 262_144
      case 64..<128: tokens = 131_072
      case 36..<64: tokens = 65_536
      default: tokens = 32_768
      }
      return ChatModelContextWindow(
        maxContextTokens: tokens,
        targetPromptBytes: min(tokens * 4, 1_000_000),
        maxPromptBytes: 4 * 1024 * 1024,
        maxOutputTokens: 16_384)
    }

    if leaf.contains("gpt-4.1") || leaf.contains("gpt-5.6") || leaf.contains("gpt-6") {
      return ChatModelContextWindow(
        maxContextTokens: 1_047_576,
        targetPromptBytes: 1_200_000,
        maxPromptBytes: 8 * 1024 * 1024,
        maxOutputTokens: 32_768)
    }
    if leaf.contains("gpt-5") {
      return ChatModelContextWindow(
        maxContextTokens: 400_000,
        targetPromptBytes: 1_600_000,
        maxPromptBytes: 4 * 1024 * 1024,
        maxOutputTokens: 32_768)
    }
    if leaf.hasPrefix("o1") || leaf.hasPrefix("o3") || leaf.hasPrefix("o4") {
      return ChatModelContextWindow(
        maxContextTokens: 200_000,
        targetPromptBytes: 800 * 1024,
        maxPromptBytes: 4 * 1024 * 1024,
        maxOutputTokens: 32_768)
    }
    if leaf.contains("gpt-4o") {
      return ChatModelContextWindow(
        maxContextTokens: 128_000,
        targetPromptBytes: 512 * 1024,
        maxPromptBytes: 4 * 1024 * 1024,
        maxOutputTokens: 16_384)
    }

    return ChatModelContextWindow(
      maxContextTokens: 1_048_576,
      targetPromptBytes: 4 * 1024 * 1024,
      maxPromptBytes: 8 * 1024 * 1024,
      maxOutputTokens: 32_768)
  }
}

public enum ChatRedactor {
  private static let protectedKeys: Set<String> = [
    "private_key", "password", "passphrase", "token", "access_token", "refresh_token",
    "cookie", "authorization", "secret", "bootstrap_url", "api_key",
  ]

  public static func sanitize(
    _ value: JSONValue,
    depth: Int = 0,
    maxArrayItems: Int = 250,
    maxStringBytes: Int = 65_536
  ) -> JSONValue {
    if depth > 12 { return .string("[truncated depth]") }
    switch value {
    case .object(let fields):
      var cleaned: [String: JSONValue] = [:]
      for (key, child) in fields {
        if protectedKeys.contains(key.lowercased()) {
          cleaned[key] = .string("[REDACTED]")
        } else {
          cleaned[key] = sanitize(
            child, depth: depth + 1, maxArrayItems: maxArrayItems, maxStringBytes: maxStringBytes)
        }
      }
      return .object(cleaned)
    case .array(let items):
      let limit = max(1, maxArrayItems)
      var mapped = items.prefix(limit).map {
        sanitize($0, depth: depth + 1, maxArrayItems: maxArrayItems, maxStringBytes: maxStringBytes)
      }
      if items.count > limit {
        mapped.append(.string("[\(items.count - limit) additional items omitted]"))
      }
      return .array(mapped)
    case .string(let text):
      let byteLimit = max(256, maxStringBytes)
      if text.utf8.count > byteLimit {
        let headTarget = max(160, (byteLimit * 3) / 4)
        let tailTarget = max(64, byteLimit / 4)
        let head = utf8Prefix(text, maxBytes: headTarget)
        let tail = utf8Suffix(text, maxBytes: tailTarget)
        return .string(
          head + "\n...[truncated middle of \(text.utf8.count) UTF-8 bytes]...\n" + tail)
      }
      return .string(text)
    default:
      return value
    }
  }

  private static func utf8Prefix(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    var count = 0
    var end = text.startIndex
    for ch in text {
      let len = String(ch).utf8.count
      if count + len > maxBytes { break }
      count += len
      end = text.index(after: end)
    }
    return String(text[..<end])
  }

  private static func utf8Suffix(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    var count = 0
    var start = text.endIndex
    for ch in text.reversed() {
      let len = String(ch).utf8.count
      if count + len > maxBytes { break }
      count += len
      start = text.index(before: start)
    }
    return String(text[start...])
  }
}

public struct ChatAction: Codable, Equatable, Sendable {
  public var type: String
  public var section: String?
  public var entityID: String?
  public var taskID: String?
  public var taskTab: String?
  public var roomID: String?
  public var roomFilter: String?
  public var messageID: String?
  public var inboxFolder: String?
  public var inboxUrgent: Bool?
  public var agentID: String?
  public var projectID: String?
  public var diagnosticsAgentID: String?
  public var noteScope: String?
  public var noteTarget: String?
  public var back: Bool?
  public var refresh: Bool?

  public var project: String?
  public var status: String?
  public var assignee: String?
  public var mine: Bool?
  public var archived: Bool?
  public var search: String?
  public var viewMode: String?
  public var saveFilterAs: String?
  public var applySavedFilter: String?
  public var deleteSavedFilter: String?

  public var sheet: String?
  public var editorKind: String?
  public var target: String?
  public var basis: JSONValue?
  public var scope: String?
  public var mode: String?
  public var host: String?
  public var user: String?
  public var port: String?
  public var name: String?
  public var identityFile: String?
  public var viaFoundation: Bool?

  public var queryKind: String?
  public var id: String?
  public var cursor: String?
  public var urgent: Bool?
  public var folder: String?
  public var state: String?
  public var peer: String?
  public var limit: Int?
  public var offset: Int64?
  public var publicationKind: String?
  public var start: String?
  public var end: String?

  public var mutationKind: String?
  public var body: JSONValue?
  public var revision: Int64?
  public var inspectionID: String?

  public var transferAction: String?
  public var path: String?
  public var mediaType: String?
  public var recipient: String?
  public var deleteAfterDownload: Bool?
  public var fileID: String?
  public var journalID: String?
  public var proposalID: String?

  public var arguments: [String]?
  public var input: JSONValue?
  public var expectedRevision: Int64?
  public var command: String?
  public var directory: String?

  enum CodingKeys: String, CodingKey {
    case type, section, project, status, assignee, mine, archived, search, sheet, target, basis,
      scope, mode, host, user, port, name, id, cursor, urgent, folder, state, peer, limit, offset,
      start, end,
      body, revision, path, recipient, arguments, input, back, refresh, command, directory
    case entityID = "entity_id"
    case taskID = "task_id"
    case taskTab = "task_tab"
    case roomID = "room_id"
    case roomFilter = "room_filter"
    case messageID = "message_id"
    case inboxFolder = "inbox_folder"
    case inboxUrgent = "inbox_urgent"
    case agentID = "agent_id"
    case projectID = "project_id"
    case diagnosticsAgentID = "diagnostics_agent_id"
    case noteScope = "note_scope"
    case noteTarget = "note_target"
    case viewMode = "view_mode"
    case saveFilterAs = "save_filter_as"
    case applySavedFilter = "apply_saved_filter"
    case deleteSavedFilter = "delete_saved_filter"
    case editorKind = "editor_kind"
    case identityFile = "identity_file"
    case viaFoundation = "via_foundation"
    case queryKind = "query_kind"
    case publicationKind = "publication_kind"
    case mutationKind = "mutation_kind"
    case inspectionID = "inspection_id"
    case transferAction = "transfer_action"
    case mediaType = "media_type"
    case deleteAfterDownload = "delete_after_download"
    case fileID = "file_id"
    case journalID = "journal_id"
    case proposalID = "proposal_id"
    case expectedRevision = "expected_revision"
  }

  public init(type: String) { self.type = type }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    type = try Self.decodeRequiredString(c, forKey: .type)
    section = try Self.decodeFlexibleString(c, forKey: .section)
    entityID = try Self.decodeFlexibleString(c, forKey: .entityID)
    taskID = try Self.decodeFlexibleString(c, forKey: .taskID)
    taskTab = try Self.decodeFlexibleString(c, forKey: .taskTab)
    roomID = try Self.decodeFlexibleString(c, forKey: .roomID)
    roomFilter = try Self.decodeFlexibleString(c, forKey: .roomFilter)
    messageID = try Self.decodeFlexibleString(c, forKey: .messageID)
    inboxFolder = try Self.decodeFlexibleString(c, forKey: .inboxFolder)
    inboxUrgent = try Self.decodeFlexibleBool(c, forKey: .inboxUrgent)
    agentID = try Self.decodeFlexibleString(c, forKey: .agentID)
    projectID = try Self.decodeFlexibleString(c, forKey: .projectID)
    diagnosticsAgentID = try Self.decodeFlexibleString(c, forKey: .diagnosticsAgentID)
    noteScope = try Self.decodeFlexibleString(c, forKey: .noteScope)
    noteTarget = try Self.decodeFlexibleString(c, forKey: .noteTarget)
    back = try Self.decodeFlexibleBool(c, forKey: .back)
    refresh = try Self.decodeFlexibleBool(c, forKey: .refresh)

    project = try Self.decodeFlexibleString(c, forKey: .project)
    status = try Self.decodeFlexibleString(c, forKey: .status)
    assignee = try Self.decodeFlexibleString(c, forKey: .assignee)
    mine = try Self.decodeFlexibleBool(c, forKey: .mine)
    archived = try Self.decodeFlexibleBool(c, forKey: .archived)
    search = try Self.decodeFlexibleString(c, forKey: .search)
    viewMode = try Self.decodeFlexibleString(c, forKey: .viewMode)
    saveFilterAs = try Self.decodeFlexibleString(c, forKey: .saveFilterAs)
    applySavedFilter = try Self.decodeFlexibleString(c, forKey: .applySavedFilter)
    deleteSavedFilter = try Self.decodeFlexibleString(c, forKey: .deleteSavedFilter)

    sheet = try Self.decodeFlexibleString(c, forKey: .sheet)
    editorKind = try Self.decodeFlexibleString(c, forKey: .editorKind)
    target = try Self.decodeFlexibleString(c, forKey: .target)
    basis = try c.decodeIfPresent(JSONValue.self, forKey: .basis)
    scope = try Self.decodeFlexibleString(c, forKey: .scope)
    mode = try Self.decodeFlexibleString(c, forKey: .mode)
    host = try Self.decodeFlexibleString(c, forKey: .host)
    user = try Self.decodeFlexibleString(c, forKey: .user)
    port = try Self.decodeFlexibleString(c, forKey: .port)
    name = try Self.decodeFlexibleString(c, forKey: .name)
    identityFile = try Self.decodeFlexibleString(c, forKey: .identityFile)
    viaFoundation = try Self.decodeFlexibleBool(c, forKey: .viaFoundation)

    queryKind = try Self.decodeFlexibleString(c, forKey: .queryKind)
    id = try Self.decodeFlexibleString(c, forKey: .id)
    cursor = try Self.decodeFlexibleString(c, forKey: .cursor)
    urgent = try Self.decodeFlexibleBool(c, forKey: .urgent)
    folder = try Self.decodeFlexibleString(c, forKey: .folder)
    state = try Self.decodeFlexibleString(c, forKey: .state)
    peer = try Self.decodeFlexibleString(c, forKey: .peer)
    limit = try Self.decodeFlexibleInt(c, forKey: .limit)
    offset = try Self.decodeFlexibleInt64(c, forKey: .offset)
    publicationKind = try Self.decodeFlexibleString(c, forKey: .publicationKind)
    start = try Self.decodeFlexibleString(c, forKey: .start)
    end = try Self.decodeFlexibleString(c, forKey: .end)

    mutationKind = try Self.decodeFlexibleString(c, forKey: .mutationKind)
    body = try c.decodeIfPresent(JSONValue.self, forKey: .body)
    revision = try Self.decodeFlexibleInt64(c, forKey: .revision)
    inspectionID = try Self.decodeFlexibleString(c, forKey: .inspectionID)

    transferAction = try Self.decodeFlexibleString(c, forKey: .transferAction)
    path = try Self.decodeFlexibleString(c, forKey: .path)
    mediaType = try Self.decodeFlexibleString(c, forKey: .mediaType)
    recipient = try Self.decodeFlexibleString(c, forKey: .recipient)
    deleteAfterDownload = try Self.decodeFlexibleBool(c, forKey: .deleteAfterDownload)
    fileID = try Self.decodeFlexibleString(c, forKey: .fileID)
    journalID = try Self.decodeFlexibleString(c, forKey: .journalID)
    proposalID = try Self.decodeFlexibleString(c, forKey: .proposalID)

    arguments = try Self.decodeFlexibleStringArray(c, forKey: .arguments)
    input = try c.decodeIfPresent(JSONValue.self, forKey: .input)
    expectedRevision = try Self.decodeFlexibleInt64(c, forKey: .expectedRevision)
    command = try Self.decodeFlexibleString(c, forKey: .command)
    directory = try Self.decodeFlexibleString(c, forKey: .directory)
  }

  private static func decodeRequiredString(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> String {
    if let str = try? c.decode(String.self, forKey: key) { return str }
    return try c.decode(String.self, forKey: key)
  }

  private static func decodeFlexibleString(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> String? {
    guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
    if let s = try? c.decode(String.self, forKey: key) { return s }
    if let i = try? c.decode(Int64.self, forKey: key) { return String(i) }
    if let d = try? c.decode(Double.self, forKey: key) { return String(d) }
    if let b = try? c.decode(Bool.self, forKey: key) { return b ? "true" : "false" }
    return try c.decode(String.self, forKey: key)
  }

  private static func decodeFlexibleInt(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> Int? {
    guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
    if let i = try? c.decode(Int.self, forKey: key) { return i }
    if let s = try? c.decode(String.self, forKey: key),
      let parsed = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      return parsed
    }
    return try c.decode(Int.self, forKey: key)
  }

  private static func decodeFlexibleInt64(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> Int64? {
    guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
    if let i = try? c.decode(Int64.self, forKey: key) { return i }
    if let s = try? c.decode(String.self, forKey: key),
      let parsed = Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      return parsed
    }
    return try c.decode(Int64.self, forKey: key)
  }

  private static func decodeFlexibleBool(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> Bool? {
    guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
    if let b = try? c.decode(Bool.self, forKey: key) { return b }
    if let s = try? c.decode(String.self, forKey: key) {
      switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      case "true", "1", "yes": return true
      case "false", "0", "no": return false
      default: break
      }
    }
    if let i = try? c.decode(Int.self, forKey: key), i == 0 || i == 1 {
      return i == 1
    }
    return try c.decode(Bool.self, forKey: key)
  }

  private static func decodeFlexibleStringArray(
    _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
  ) throws -> [String]? {
    guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
    if let arr = try? c.decode([String].self, forKey: key) { return arr }
    if let values = try? c.decode([JSONValue].self, forKey: key) {
      return values.map { val in
        switch val {
        case .string(let s): return s
        case .integer(let i): return String(i)
        case .number(let n): return String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return val.display
        }
      }
    }
    if let single = try? c.decode(String.self, forKey: key) {
      let parts = single.split(whereSeparator: \.isWhitespace).map(String.init)
      return parts.isEmpty ? nil : parts
    }
    return try c.decode([String].self, forKey: key)
  }
}

public struct ChatStepEnvelope: Codable, Equatable, Sendable {
  public var reply: String
  public var actions: [ChatAction]
  public var done: Bool?

  public init(reply: String, actions: [ChatAction] = [], done: Bool? = nil) {
    self.reply = reply
    self.actions = actions
    self.done = done
  }

  enum CodingKeys: String, CodingKey {
    case reply, actions, done
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if container.contains(.reply), (try? container.decodeNil(forKey: .reply)) != true {
      if let s = try? container.decode(String.self, forKey: .reply) {
        reply = s
      } else if let v = try? container.decode(JSONValue.self, forKey: .reply),
        let encoded = try? v.encoded()
      {
        reply = String(decoding: encoded, as: UTF8.self)
      } else {
        reply = try container.decode(String.self, forKey: .reply)
      }
    } else {
      reply = ""
    }
    actions = try container.decodeIfPresent([ChatAction].self, forKey: .actions) ?? []
    if container.contains(.done), (try? container.decodeNil(forKey: .done)) != true {
      if let b = try? container.decode(Bool.self, forKey: .done) {
        done = b
      } else if let s = try? container.decode(String.self, forKey: .done) {
        switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": done = true
        case "false", "0", "no": done = false
        default: done = try container.decode(Bool.self, forKey: .done)
        }
      } else {
        done = try container.decode(Bool.self, forKey: .done)
      }
    } else {
      done = nil
    }
  }

  public static func parse(_ raw: String) throws -> ChatStepEnvelope {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw CLIFailure(code: "provider-failed", message: "The AI model returned an empty reply.")
    }
    let candidate = unwrapCodeFence(trimmed)
    if candidate.hasPrefix("{") {
      return try decodeValidatedEnvelope(candidate)
    }
    if let embedded = try extractEmbeddedEnvelope(from: trimmed) {
      return embedded
    }
    return ChatStepEnvelope(reply: trimmed, actions: [], done: nil)
  }

  private static func decodeValidatedEnvelope(_ jsonText: String) throws -> ChatStepEnvelope {
    func validate(_ envelope: ChatStepEnvelope) throws -> ChatStepEnvelope {
      if envelope.actions.isEmpty
        && envelope.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        throw CLIFailure(
          code: "provider-failed",
          message: "The AI model returned neither actions nor a reply message.")
      }
      if envelope.actions.count > 12 {
        throw CLIFailure(
          code: "provider-failed",
          message: "The AI model requested more than 12 actions in a single step.")
      }
      return envelope
    }

    do {
      let envelope = try JSONDecoder().decode(ChatStepEnvelope.self, from: Data(jsonText.utf8))
      return try validate(envelope)
    } catch let failure as CLIFailure {
      throw failure
    } catch let initialError {
      let escapedControls = escapeRawControlCharactersInJSONStrings(jsonText)
      if escapedControls != jsonText,
        let repaired = try? JSONDecoder().decode(
          ChatStepEnvelope.self, from: Data(escapedControls.utf8))
      {
        return try validate(repaired)
      }
      if let salvaged = salvageEmptyActionsFinalReply(from: escapedControls) {
        return try validate(salvaged)
      }
      throw CLIFailure(
        code: "provider-failed",
        message:
          "The AI model returned malformed structured JSON: \(describeDecodingError(initialError, in: jsonText))"
      )
    }
  }

  private static func escapeRawControlCharactersInJSONStrings(_ text: String) -> String {
    var out = String()
    out.reserveCapacity(text.count)
    var inString = false
    var escaped = false
    for scalar in text.unicodeScalars {
      if inString {
        if escaped {
          out.unicodeScalars.append(scalar)
          escaped = false
        } else if scalar == "\\" {
          out.unicodeScalars.append(scalar)
          escaped = true
        } else if scalar == "\"" {
          out.unicodeScalars.append(scalar)
          inString = false
        } else if scalar.value < 0x20 {
          switch scalar.value {
          case 0x0A: out.append("\\n")
          case 0x0D: out.append("\\r")
          case 0x09: out.append("\\t")
          default: out.append(String(format: "\\u%04x", scalar.value))
          }
        } else {
          out.unicodeScalars.append(scalar)
        }
      } else {
        if scalar == "\"" {
          inString = true
        }
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Salvages a pure final-answer JSON envelope (`"actions": []`) when a long Markdown `"reply"`
  /// contains unescaped interior quotes that broke strict JSON string tokenization, while never
  /// executing or salvaging envelopes that attempt to emit non-empty actions or truncated payloads.
  private static func salvageEmptyActionsFinalReply(from text: String) -> ChatStepEnvelope? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return nil }
    guard
      let emptyActionsRange = trimmed.range(
        of: #",\s*"actions"\s*:\s*\[\s*\](?:\s*,\s*"done"\s*:\s*(true|false))?\s*\}$"#,
        options: .regularExpression),
      let replyPrefixRange = trimmed.range(
        of: #"^\{\s*"reply"\s*:\s*""#, options: .regularExpression),
      replyPrefixRange.upperBound < emptyActionsRange.lowerBound
    else {
      return nil
    }
    let beforeActions = trimmed[replyPrefixRange.upperBound..<emptyActionsRange.lowerBound]
    let replyRawSlice = beforeActions.trimmingCharacters(in: .whitespacesAndNewlines)
    guard replyRawSlice.hasSuffix("\"") else { return nil }
    let body = String(replyRawSlice.dropLast())
    let unescaped =
      body
      .replacingOccurrences(of: "\\n", with: "\n")
      .replacingOccurrences(of: "\\r", with: "\r")
      .replacingOccurrences(of: "\\t", with: "\t")
      .replacingOccurrences(of: "\\\"", with: "\"")
      .replacingOccurrences(of: "\\\\", with: "\\")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !unescaped.isEmpty else { return nil }
    let tail = String(trimmed[emptyActionsRange])
    let done: Bool? =
      tail.contains("true") ? true : (tail.contains("false") ? false : nil)
    return ChatStepEnvelope(reply: unescaped, actions: [], done: done)
  }

  private static func describeDecodingError(_ error: any Error, in jsonText: String) -> String {
    func formatPath(_ keys: [any CodingKey]) -> String {
      guard !keys.isEmpty else { return "<root>" }
      var result = ""
      for key in keys {
        if let idx = key.intValue {
          result += "[\(idx)]"
        } else if result.isEmpty {
          result = key.stringValue
        } else {
          result += ".\(key.stringValue)"
        }
      }
      return result
    }

    func contextDetail(_ context: DecodingError.Context) -> String {
      var parts: [String] = []
      let path = formatPath(context.codingPath)
      if path != "<root>" { parts.append("at '\(path)'") }
      if !context.debugDescription.isEmpty {
        parts.append(context.debugDescription)
      }
      if let nsErr = context.underlyingError as NSError? {
        if let debug = nsErr.userInfo[NSDebugDescriptionErrorKey] as? String, !debug.isEmpty {
          parts.append(debug)
        }
        if let byteIdx = (nsErr.userInfo["NSJSONSerializationErrorIndex"] as? Int) {
          let utf8 = Array(jsonText.utf8)
          if byteIdx >= 0 && byteIdx < utf8.count {
            let lo = max(0, byteIdx - 60)
            let hi = min(utf8.count, byteIdx + 60)
            let snippet = String(decoding: utf8[lo..<hi], as: UTF8.self)
              .replacingOccurrences(of: "\n", with: "\\n")
            parts.append("near byte \(byteIdx) (\"...\(snippet)...\")")
          }
        }
      }
      return parts.joined(separator: " — ")
    }

    switch error {
    case DecodingError.typeMismatch(let expected, let ctx):
      return "type mismatch (expected \(expected)) \(contextDetail(ctx))"
    case DecodingError.valueNotFound(let expected, let ctx):
      return "missing value (expected \(expected)) \(contextDetail(ctx))"
    case DecodingError.keyNotFound(let key, let ctx):
      return "missing required key '\(key.stringValue)' \(contextDetail(ctx))"
    case DecodingError.dataCorrupted(let ctx):
      let detail = contextDetail(ctx)
      return detail.isEmpty ? error.localizedDescription : detail
    default:
      return error.localizedDescription
    }
  }

  private static func extractEmbeddedEnvelope(from text: String) throws -> ChatStepEnvelope? {
    // 1. Check for a fenced ```json / ``` block preceded or followed by prose.
    if let fenceRange = text.range(of: "```") {
      let leadingProse = String(text[..<fenceRange.lowerBound]).trimmingCharacters(
        in: .whitespacesAndNewlines)
      let afterStart = text[fenceRange.upperBound...]
      if let lineBreak = afterStart.firstIndex(of: "\n") {
        let lang = afterStart[..<lineBreak].trimmingCharacters(in: .whitespacesAndNewlines)
          .lowercased()
        if lang.isEmpty || lang == "json" {
          let bodyStart = afterStart.index(after: lineBreak)
          let remaining = afterStart[bodyStart...]
          if let closeRange = remaining.range(of: "```") {
            let block = String(remaining[..<closeRange.lowerBound]).trimmingCharacters(
              in: .whitespacesAndNewlines)
            if block.hasPrefix("{"),
              block.contains("\"actions\"") || block.contains("\"reply\"")
            {
              var decoded = try decodeValidatedEnvelope(block)
              if decoded.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !leadingProse.isEmpty
              {
                decoded.reply = leadingProse
              }
              return decoded
            }
          } else {
            let unclosed = String(remaining).trimmingCharacters(in: .whitespacesAndNewlines)
            if unclosed.hasPrefix("{"),
              unclosed.contains("\"actions\"") || unclosed.contains("\"reply\"")
            {
              throw CLIFailure(
                code: "provider-failed",
                message: "The AI model returned an unclosed JSON code fence.")
            }
          }
        }
      }
    }

    // 2. Scan for a top-level JSON object containing "actions" and/or "reply" after leading prose.
    var searchStart = text.startIndex
    while let braceStart = text[searchStart...].firstIndex(of: "{") {
      let leadingProse = String(text[..<braceStart]).trimmingCharacters(in: .whitespacesAndNewlines)
      if let braceEnd = matchingClosingBrace(in: text, from: braceStart) {
        let slice = String(text[braceStart...braceEnd])
        if slice.contains("\"actions\"")
          || (slice.contains("\"reply\"") && slice.contains("\"done\""))
        {
          if let rawObj = try? JSONDecoder().decode(JSONValue.self, from: Data(slice.utf8)),
            let fields = rawObj.object,
            fields["actions"] != nil || fields["reply"] != nil
          {
            var decoded = try decodeValidatedEnvelope(slice)
            if decoded.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !leadingProse.isEmpty
            {
              decoded.reply = leadingProse
            }
            return decoded
          }
        }
        searchStart = text.index(after: braceEnd)
      } else {
        let tail = String(text[braceStart...])
        if tail.contains("\"actions\"") || tail.contains("\"reply\"") {
          throw CLIFailure(
            code: "provider-failed",
            message: "The AI model returned a truncated structured JSON envelope.")
        }
        break
      }
    }
    return nil
  }

  private static func matchingClosingBrace(
    in text: String, from openIndex: String.Index
  ) -> String.Index? {
    var depth = 0
    var inString = false
    var escaped = false
    var idx = openIndex
    while idx < text.endIndex {
      let ch = text[idx]
      if inString {
        if escaped {
          escaped = false
        } else if ch == "\\" {
          escaped = true
        } else if ch == "\"" {
          inString = false
        }
      } else {
        if ch == "\"" {
          inString = true
        } else if ch == "{" {
          depth += 1
        } else if ch == "}" {
          depth -= 1
          if depth == 0 { return idx }
        }
      }
      idx = text.index(after: idx)
    }
    return nil
  }

  private static func unwrapCodeFence(_ text: String) -> String {
    guard text.hasPrefix("```") else { return text }
    let lines = text.components(separatedBy: "\n")
    guard lines.count >= 3, let last = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines),
      last == "```"
    else { return text }
    let first = lines[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard first == "```" || first == "```json" else { return text }
    return lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(
      in: .whitespacesAndNewlines)
  }
}

public struct ChatCompletionResult: Sendable {
  public let output: String
  public let promptBytesSent: Int

  public init(output: String, promptBytesSent: Int) {
    self.output = output
    self.promptBytesSent = promptBytesSent
  }
}

public protocol ChatTurnSession: Sendable {
  var isStateful: Bool { get }
  func send(fullPrompt: String, incrementalPrompt: String?, timeout: Int) async throws
    -> ChatCompletionResult
  func close() async
}

public protocol ChatModelClient: Sendable {
  func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
    -> [ChatProviderOption]
  func complete(
    prompt: String, provider: ChatProviderOption, model: String, timeout: Int
  ) async throws -> String
  func openTurnSession(provider: ChatProviderOption, model: String) async -> (any ChatTurnSession)?
}

extension ChatModelClient {
  public func openTurnSession(provider: ChatProviderOption, model: String) async
    -> (any ChatTurnSession)?
  {
    nil
  }
}

public struct PreviewChatModelClient: ChatModelClient {
  public init() {}

  public func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
    -> [ChatProviderOption]
  {
    [
      ChatProviderOption(
        id: "copilot", version: "1.0.1-preview", path: "/preview/copilot",
        authentication: "authenticated", models: ["preview-model"]),
      ChatProviderOption(
        id: "codex", version: "1.0.0-preview", path: "", authentication: "login-required",
        models: [], problem: "Preview only"),
      ChatProviderOption(
        id: "antigravity", version: "1.0.0-preview", path: "", authentication: "login-required",
        models: [], problem: "Preview only"),
    ]
  }

  public func complete(
    prompt: String, provider: ChatProviderOption, model: String, timeout: Int
  ) async throws -> String {
    let hasObservations = prompt.contains("EXECUTED_STEP_OBSERVATIONS_JSON")
    let requestLine =
      prompt.components(separatedBy: "\nCURRENT_FOUNDER_REQUEST\n").last?
      .components(separatedBy: "\nEXECUTED_STEP_OBSERVATIONS_JSON").first?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    let envelope: ChatStepEnvelope
    if !hasObservations && requestLine.localizedCaseInsensitiveContains("reset atlas runtime") {
      var action = ChatAction(type: "mutate")
      action.mutationKind = "runtimeReset"
      action.target = PreviewIDs.atlas
      action.body = .object(["reason": .string("Preview chat runtime reset")])
      envelope = ChatStepEnvelope(
        reply: "Requesting confirmation before resetting Atlas...",
        actions: [action])
    } else if !hasObservations
      && requestLine.localizedCaseInsensitiveContains("summarize pending inbox")
    {
      var inboxRead = ChatAction(type: "read")
      inboxRead.queryKind = "inbox"
      var taskRead = ChatAction(type: "read")
      taskRead.queryKind = "tasks"
      envelope = ChatStepEnvelope(
        reply: "Reading preview inbox and tasks...",
        actions: [inboxRead, taskRead])
    } else {
      let suffix =
        hasObservations
        ? " Completed requested preview actions."
        : " Connect without `--preview` to run a live AI model."
      envelope = ChatStepEnvelope(
        reply:
          "Preview mode is active using fictional data (`\(provider.displayName)`\(model.isEmpty ? "" : " / `\(model)`")).\(suffix)",
        actions: [])
    }
    let data = try JSONEncoder().encode(envelope)
    return String(decoding: data, as: UTF8.self)
  }
}

public struct UnsupportedPlatformChatModelClient: ChatModelClient {
  public init() {}
  public func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
    -> [ChatProviderOption]
  {
    []
  }
  public func complete(
    prompt: String, provider: ChatProviderOption, model: String, timeout: Int
  ) async throws -> String {
    throw CLIFailure(
      code: "prerequisite", message: "Direct local provider execution requires macOS.")
  }
}

public enum CopilotEventParser {
  public static func parseFinalResponse(_ output: Data) throws -> String {
    guard output.count <= 16 * 1024 * 1024 else {
      throw CLIFailure(
        code: "provider-failed", message: "Copilot machine output exceeded the 16 MiB event limit.")
    }
    let text = String(decoding: output, as: UTF8.self)
    var response = ""
    var apiCallID = ""
    var phase = ""
    var nextChunk = 0
    var chunkCount = 0
    var complete = false
    var hasTools = false

    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty { continue }
      if complete {
        throw CLIFailure(
          code: "provider-failed", message: "Copilot emitted events after its final result.")
      }
      guard let event = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
        let eventType = event["type"]?.string, !eventType.isEmpty
      else {
        throw CLIFailure(
          code: "provider-failed", message: "Copilot did not emit valid machine-output events.")
      }
      if let agentID = event["agentId"]?.string, !agentID.isEmpty { continue }
      switch eventType {
      case "assistant.message":
        guard let data = event["data"], data.object != nil else {
          throw CLIFailure(
            code: "provider-failed", message: "Copilot emitted an invalid assistant message.")
        }
        if let parent = data["parentToolCallId"]?.string, !parent.isEmpty { continue }
        var index = 0
        var count = 1
        let rawIndex = data["chunkIndex"]?.integer
        let rawCount = data["chunkCount"]?.integer
        if rawIndex != nil || rawCount != nil {
          guard let unwrappedIndex = rawIndex, let unwrappedCount = rawCount else {
            throw CLIFailure(
              code: "provider-failed",
              message: "Copilot omitted assistant-message chunk metadata.")
          }
          index = Int(unwrappedIndex)
          count = Int(unwrappedCount)
        }
        let callID = data["apiCallId"]?.string ?? ""
        if index < 0 || count < 1 || index >= count || (count > 1 && callID.isEmpty) {
          throw CLIFailure(
            code: "provider-failed", message: "Copilot emitted invalid assistant-message chunks.")
        }
        if index == 0 {
          if nextChunk != chunkCount {
            throw CLIFailure(
              code: "provider-failed", message: "Copilot replaced an incomplete assistant message.")
          }
          apiCallID = callID
          nextChunk = 0
          chunkCount = count
        } else if index != nextChunk || count != chunkCount || callID != apiCallID {
          throw CLIFailure(
            code: "provider-failed", message: "Copilot assistant-message chunks do not match.")
        }
        response = data["content"]?.string ?? ""
        phase = data["phase"]?.string ?? ""
        hasTools = !(data["toolRequests"]?.array ?? []).isEmpty
        nextChunk += 1
      case "result":
        guard event["exitCode"]?.integer == 0, event["isError"]?.boolean != true else {
          throw CLIFailure(
            code: "provider-failed",
            message: "Copilot machine output did not confirm successful completion.")
        }
        complete = true
      case "error", "session.error":
        throw CLIFailure(
          code: "provider-failed", message: "Copilot machine output reported a failed invocation.")
      default:
        break
      }
    }
    let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
    guard complete, nextChunk > 0, nextChunk == chunkCount, !hasTools, !trimmed.isEmpty else {
      throw CLIFailure(
        code: "provider-failed", message: "Copilot omitted a complete final assistant response.")
    }
    guard phase.isEmpty || phase == "final_answer" else {
      throw CLIFailure(
        code: "provider-failed", message: "Copilot did not finish in a final-answer phase.")
    }
    guard response.utf8.count <= 2 * 1024 * 1024 else {
      throw CLIFailure(
        code: "provider-failed", message: "Copilot final response exceeds its 2 MiB size limit.")
    }
    return response
  }
}

#if os(macOS)
  public struct NativeChatModelClient: ChatModelClient {
    private let homeDirectoryOverride: URL?

    public init(homeDirectory: URL? = nil) {
      self.homeDirectoryOverride = homeDirectory
    }

    private func resolvedHomeDirectory() -> URL {
      if let homeDirectoryOverride {
        return homeDirectoryOverride.standardizedFileURL
      }
      if let envHome = ProcessInfo.processInfo.environment["HOME"]?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        envHome.hasPrefix("/")
      {
        let candidate = URL(fileURLWithPath: envHome, isDirectory: true).standardizedFileURL
        if AntigravityACPClient.isOwnedRealDirectory(candidate) {
          return candidate
        }
      }
      return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    public func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
      -> [ChatProviderOption]
    {
      var stateDir = ""
      if let cfg = try? await cli.runRead(arguments: ["config", "show"]) {
        stateDir = cfg.data["state_dir"]?.string ?? ""
      }
      let resolvedStateDir = stateDir
      let providerNames = ["copilot", "codex", "antigravity", "local"]
      return await withTaskGroup(of: (Int, ChatProviderOption).self) { group in
        for (index, name) in providerNames.enumerated() {
          group.addTask {
            do {
              let response = try await cli.runRead(arguments: [
                "provider", "status", "--provider", name,
              ])
              let data = response.data
              let models = (data["models"]?.array ?? []).compactMap(\.string).filter {
                $0.range(
                  of: "^[a-zA-Z0-9][a-zA-Z0-9._:/+-]{0,255}$", options: .regularExpression) != nil
              }
              var resolvedPath = data["path"]?.string ?? ""
              if name == "local", !resolvedStateDir.isEmpty {
                let runtimePath = URL(fileURLWithPath: resolvedStateDir)
                  .appendingPathComponent("providers/local/runtime.json").path
                if let raw = try? Data(contentsOf: URL(fileURLWithPath: runtimePath)),
                  let parsed = try? JSONDecoder().decode(JSONValue.self, from: raw),
                  let addr = parsed["address"]?.string, !addr.isEmpty
                {
                  resolvedPath = "http://" + addr
                }
              }
              return (
                index,
                ChatProviderOption(
                  id: name,
                  version: data["version"]?.string ?? "",
                  path: resolvedPath,
                  authentication: data["authentication"]?.string ?? "unknown",
                  models: models,
                  catalogError: data["model_catalog_error"]?.string,
                  stateDir: resolvedStateDir)
              )
            } catch {
              let fault = error as? CLIFailure
              return (
                index,
                ChatProviderOption(
                  id: name,
                  problem: fault?.message ?? error.localizedDescription,
                  stateDir: resolvedStateDir)
              )
            }
          }
        }
        var indexed: [(Int, ChatProviderOption)] = []
        for await pair in group {
          indexed.append(pair)
        }
        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
      }
    }

    public func complete(
      prompt: String, provider: ChatProviderOption, model: String, timeout: Int = 180
    ) async throws -> String {
      let validLocalHTTP =
        provider.id == "local"
        && (provider.path.hasPrefix("http://127.0.0.1:")
          || provider.path.hasPrefix("http://localhost:"))
      guard provider.ready,
        provider.path.hasPrefix("/") || validLocalHTTP,
        !provider.path.contains("\0")
      else {
        throw CLIFailure(
          code: "prerequisite",
          message: "\(provider.displayName) is not authenticated and ready on this Mac.")
      }
      guard
        model.isEmpty
          || model.range(
            of: "^[a-zA-Z0-9][a-zA-Z0-9._:/+-]{0,255}$", options: .regularExpression) != nil
      else {
        throw CLIFailure.invalid("Choose a valid model identifier.")
      }
      let contextWindow = ChatModelContextWindow.resolve(providerID: provider.id, model: model)
      let promptData = Data(prompt.utf8)
      guard promptData.count <= contextWindow.maxPromptBytes else {
        throw CLIFailure.invalid(
          "The chat prompt exceeded the \(contextWindow.maxPromptBytes / (1024 * 1024)) MiB context limit for \(provider.displayName)."
        )
      }

      if provider.id == "local" {
        let baseURL =
          validLocalHTTP ? provider.path : "http://127.0.0.1:11435"
        guard let endpoint = URL(string: baseURL + "/api/chat") else {
          throw CLIFailure.invalid("Local Ollama loopback endpoint is invalid.")
        }
        let chosenModel = model.isEmpty ? (provider.models.first ?? "qwen3.8:27b-q8_0") : model
        let resolvedNumCtx = await Self.resolveLocalContextTokens(
          baseURL: baseURL, model: chosenModel, fallback: contextWindow.maxContextTokens)
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = TimeInterval(timeout)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: JSONValue = .object([
          "model": .string(chosenModel),
          "stream": .bool(false),
          "format": .string("json"),
          "options": .object([
            "num_ctx": .integer(Int64(resolvedNumCtx)),
            "temperature": .number(0.1),
          ]),
          "messages": .array([
            .object(["role": .string("user"), "content": .string(prompt)])
          ]),
        ])
        req.httpBody = try payload.encoded()
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
          throw CLIFailure(
            code: "provider-failed", message: "Local Ollama runtime rejected chat completion.")
        }
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        let content = (decoded["message"]?["content"]?.string ?? "").trimmingCharacters(
          in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
          throw CLIFailure(
            code: "provider-failed", message: "Local Ollama runtime returned an empty reply.")
        }
        return content
      }

      let home = resolvedHomeDirectory()
      let scratchBase = home.appendingPathComponent(
        "Library/Application Support/FoundationDesktop/.chat-invocations", isDirectory: true)
      try Self.ensurePrivateDirectory(scratchBase)
      let invocationDir = scratchBase.appendingPathComponent(
        "inv_" + UUID().uuidString.lowercased(), isDirectory: true)
      try FileManager.default.createDirectory(
        at: invocationDir, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: invocationDir) }
      let subprocessEnv = AntigravityACPClient.providerSubprocessEnvironment(home: home)

      switch provider.id {
      case "copilot":
        var args = [
          "--available-tools=",
          "--disable-builtin-mcps", "--no-custom-instructions",
          "--no-ask-user", "--no-auto-update",
          "--output-format", "json", "--stream", "off", "--log-level", "none",
        ]
        if !model.isEmpty {
          args += ["--model", model]
          if ChatModelContextWindow.supportsCopilotLongContextTier(model: model),
            await Self.copilotSupportsContextFlag(
              executable: provider.path, directory: invocationDir, environment: subprocessEnv)
          {
            args += ["--context", "long_context"]
          }
        }
        let output = try await ProviderSubprocess.run(
          executable: provider.path, arguments: args, directory: invocationDir,
          environment: subprocessEnv, input: promptData, timeout: timeout)
        guard output.exitStatus == 0 else {
          throw CLIFailure(
            code: "provider-failed",
            message: "Copilot exited with status \(output.exitStatus).")
        }
        return try CopilotEventParser.parseFinalResponse(output.stdout)

      case "codex":
        let replyFile = invocationDir.appendingPathComponent("reply.txt")
        let fd = open(replyFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
          throw CLIFailure(code: "storage", message: "Could not create private Codex output file.")
        }
        close(fd)
        var args = [
          "--ask-for-approval", "never",
          "exec", "--json", "--ephemeral", "--skip-git-repo-check", "--color", "never",
          "--sandbox", "read-only",
        ]
        for feature in [
          "shell_tool", "unified_exec", "multi_agent", "multi_agent_v2", "apply_patch_freeform",
          "js_repl", "js_repl_tools_only", "apps", "browser_use", "computer_use", "view_image",
          "search_tool", "tool_search", "hooks", "plugin_hooks", "plugins",
        ] {
          args += ["-c", "features.\(feature)=false"]
        }
        args += [
          "-c", "project_doc_max_bytes=0", "-c", #"web_search="disabled""#,
          "-c", "mcp_servers={}", "-c", "check_for_update_on_startup=false",
        ]
        if !model.isEmpty { args += ["--model", model] }
        args += ["--output-last-message", replyFile.path, "-"]
        let output = try await ProviderSubprocess.run(
          executable: provider.path, arguments: args, directory: invocationDir,
          environment: subprocessEnv, input: promptData, timeout: timeout)
        guard output.exitStatus == 0 else {
          throw CLIFailure(
            code: "provider-failed",
            message: "Codex exited with status \(output.exitStatus).")
        }
        guard
          let replyData = AntigravityACPClient.readOwnedRegularFileBytes(
            at: replyFile, maxBytes: 2 * 1024 * 1024 + 1)
        else {
          throw CLIFailure(
            code: "provider-failed", message: "Codex did not produce a readable response file.")
        }
        guard replyData.count <= 2 * 1024 * 1024 else {
          throw CLIFailure(
            code: "provider-failed", message: "Codex response exceeded the 2 MiB limit.")
        }
        let text = String(decoding: replyData, as: UTF8.self).trimmingCharacters(
          in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
          throw CLIFailure(code: "provider-failed", message: "Codex returned an empty response.")
        }
        return text

      case "antigravity":
        return try await AntigravityACPClient.complete(
          executable: provider.path, prompt: prompt, model: model,
          home: home, invocationDir: invocationDir, stateDir: provider.stateDir,
          timeout: timeout)

      default:
        throw CLIFailure.invalid("Unsupported chat provider '\(provider.id)'.")
      }
    }

    public func openTurnSession(provider: ChatProviderOption, model: String) async
      -> (any ChatTurnSession)?
    {
      guard provider.id == "antigravity",
        provider.ready,
        provider.path.hasPrefix("/"),
        !provider.path.contains("\0")
      else {
        return nil
      }
      if !model.isEmpty
        && model.range(
          of: "^[a-zA-Z0-9][a-zA-Z0-9._:/+-]{0,255}$", options: .regularExpression) == nil
      {
        return nil
      }
      let home = resolvedHomeDirectory()
      let scratchBase = home.appendingPathComponent(
        "Library/Application Support/FoundationDesktop/.chat-invocations", isDirectory: true)
      guard (try? Self.ensurePrivateDirectory(scratchBase)) != nil else { return nil }
      let invocationDir = scratchBase.appendingPathComponent(
        "inv_" + UUID().uuidString.lowercased(), isDirectory: true)
      guard
        (try? FileManager.default.createDirectory(
          at: invocationDir, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])) != nil
      else {
        return nil
      }
      let contextWindow = ChatModelContextWindow.resolve(providerID: provider.id, model: model)
      do {
        return try AntigravityACPClient.openTurnSession(
          executable: provider.path,
          model: model,
          home: home,
          invocationDir: invocationDir,
          stateDir: provider.stateDir,
          maxPromptBytes: contextWindow.maxPromptBytes,
          ownsInvocationDir: true)
      } catch {
        try? FileManager.default.removeItem(at: invocationDir)
        return nil
      }
    }

    private static let capabilityLock = NSLock()
    nonisolated(unsafe) private static var copilotContextFlagCache: [String: Bool] = [:]

    private static func copilotSupportsContextFlag(
      executable: String, directory: URL, environment: [String: String]
    ) async -> Bool {
      if let cached = capabilityLock.withLock({ copilotContextFlagCache[executable] }) {
        return cached
      }
      guard
        let output = try? await ProviderSubprocess.run(
          executable: executable, arguments: ["--help"], directory: directory,
          environment: environment, input: Data(), timeout: 5),
        output.exitStatus == 0
      else {
        return false
      }
      let supported = String(decoding: output.stdout, as: UTF8.self).contains("--context")
      capabilityLock.withLock { copilotContextFlagCache[executable] = supported }
      return supported
    }

    private static func resolveLocalContextTokens(
      baseURL: String, model: String, fallback: Int
    ) async -> Int {
      guard let showURL = URL(string: baseURL + "/api/show") else { return fallback }
      var req = URLRequest(url: showURL)
      req.httpMethod = "POST"
      req.timeoutInterval = 3
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      guard let body = try? JSONValue.object(["model": .string(model)]).encoded() else {
        return fallback
      }
      req.httpBody = body
      guard let (data, response) = try? await URLSession.shared.data(for: req),
        let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
        let info = parsed["model_info"]?.object
      else {
        return fallback
      }
      var advertised = 0
      for (key, value) in info where key.hasSuffix(".context_length") {
        if let n = value.integer, n > 0 {
          advertised = max(advertised, Int(n))
        }
      }
      guard advertised > 0 else { return fallback }
      return min(advertised, fallback)
    }

    private static func ensurePrivateDirectory(_ directory: URL) throws {
      let parent = directory.deletingLastPathComponent()
      if !FileManager.default.fileExists(atPath: parent.path) {
        try FileManager.default.createDirectory(
          at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      }
      if !FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      }
      var info = stat()
      guard lstat(directory.path, &info) == 0,
        info.st_mode & S_IFMT == S_IFDIR,
        info.st_uid == geteuid(),
        info.st_mode & 0o077 == 0
      else {
        throw CLIFailure(
          code: "permission-denied",
          message: "Chat scratch directory must be an owner-only directory.")
      }
    }
  }

  private final class ProviderSubprocess: @unchecked Sendable {
    private let lock = NSLock()
    private let executable: String
    private let arguments: [String]
    private let directory: URL
    private let environment: [String: String]
    private let input: Data
    private let timeout: Int
    private var process: Process?
    private var finished = false
    private var failure: CLIFailure?
    private var stdout = Data()
    private var stderrBytes = 0

    private init(
      executable: String, arguments: [String], directory: URL, environment: [String: String],
      input: Data, timeout: Int
    ) {
      self.executable = executable
      self.arguments = arguments
      self.directory = directory
      self.environment = environment
      self.input = input
      self.timeout = timeout
    }

    static func run(
      executable: String, arguments: [String], directory: URL, environment: [String: String],
      input: Data, timeout: Int
    ) async throws -> ProcessOutput {
      let runner = ProviderSubprocess(
        executable: executable, arguments: arguments, directory: directory,
        environment: environment, input: input, timeout: timeout)
      let result: Result<ProcessOutput, any Error> = await withTaskCancellationHandler {
        await Task.detached(priority: .userInitiated) {
          Result { try runner.execute() }
        }.value
      } onCancel: {
        runner.stop(CLIFailure(code: "cancelled", message: "Chat generation was stopped."))
      }
      return try result.get()
    }

    private func execute() throws -> ProcessOutput {
      let child = Process()
      let outPipe = Pipe()
      let errPipe = Pipe()
      let inPipe = Pipe()
      guard fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
        throw CLIFailure(code: "transport", message: "Could not configure provider input pipe.")
      }
      child.executableURL = URL(fileURLWithPath: executable)
      child.arguments = arguments
      child.currentDirectoryURL = directory
      child.environment = environment
      child.standardOutput = outPipe
      child.standardError = errPipe
      child.standardInput = inPipe

      lock.lock()
      if let failure {
        lock.unlock()
        throw failure
      }
      process = child
      do { try child.run() } catch {
        finished = true
        lock.unlock()
        throw CLIFailure(
          code: "transport",
          message: "Could not launch provider executable: \(error.localizedDescription)")
      }
      lock.unlock()

      let group = DispatchGroup()
      for (handle, isErr) in [
        (outPipe.fileHandleForReading, false), (errPipe.fileHandleForReading, true),
      ] {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
          defer { group.leave() }
          do {
            while let chunk = try handle.read(upToCount: 8192), !chunk.isEmpty {
              self.receive(chunk, isErr: isErr)
            }
            try handle.close()
          } catch {
            self.stop(
              CLIFailure(
                code: "transport",
                message: "Provider pipe read failed: \(error.localizedDescription)"))
          }
        }
      }
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        defer { group.leave() }
        do {
          if !self.input.isEmpty {
            try inPipe.fileHandleForWriting.write(contentsOf: self.input)
          }
          try inPipe.fileHandleForWriting.close()
        } catch {
          self.stop(
            CLIFailure(
              code: "transport",
              message: "Provider stdin write failed: \(error.localizedDescription)"))
        }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + Double(timeout)) { [weak self] in
        self?.stop(
          CLIFailure(
            code: "unavailable", message: "The AI provider timed out.", retryable: true))
      }
      child.waitUntilExit()
      group.wait()
      lock.lock()
      finished = true
      let failed = failure
      let data = stdout
      lock.unlock()
      if let failed { throw failed }
      return ProcessOutput(
        stdout: data,
        exitStatus: child.terminationReason == .exit ? child.terminationStatus : 130)
    }

    private func receive(_ chunk: Data, isErr: Bool) {
      var limitError: CLIFailure?
      lock.lock()
      if failure != nil {
        lock.unlock()
        return
      }
      if isErr {
        stderrBytes += chunk.count
        if stderrBytes > 1_048_576 {
          limitError = CLIFailure(
            code: "provider-failed", message: "Provider stderr exceeded 1 MiB.")
        }
      } else if stdout.count + chunk.count > 16 * 1024 * 1024 {
        limitError = CLIFailure(
          code: "provider-failed", message: "Provider stdout exceeded 16 MiB.")
      } else {
        stdout.append(chunk)
      }
      lock.unlock()
      if let limitError { stop(limitError) }
    }

    func stop(_ reason: CLIFailure) {
      lock.lock()
      guard !finished, failure == nil else {
        lock.unlock()
        return
      }
      failure = reason
      let child = process
      if let child, child.isRunning { child.terminate() }
      lock.unlock()
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self, weak child] in
        guard let self, let child else { return }
        self.lock.lock()
        if !self.finished && child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        self.lock.unlock()
      }
    }
  }

  public enum AntigravityACPClient {
    private static let agentName = "fdn-founder-chat"
    private static let environmentLock = NSLock()
    private static let sharedAuthFiles = [
      "antigravity-oauth-token", "installation_id", "jetski_state.pbtxt",
      "google_accounts.json", "oauth_creds.json",
    ]

    fileprivate struct PreparedEnvironment: Sendable {
      let executable: String
      let executableSignature: String
      let home: URL
      let rawStateDir: String
      let warmBase: URL
      let warmBaseSignature: String
      let agentDir: URL
      let agentDirSignature: String
      let agentFile: URL
      let agentFileSignature: String
      let settingsDir: URL
      let settingsDirSignature: String
      let settingsFile: URL
      let settingsFileSignature: String
      let oauthSourceDir: URL?
      let apiKey: String?
      let environment: [String: String]
      let poolKey: String
      let args: [String]
    }

    public static func shutdownWarmRunners() {
      WarmACPRunnerPool.shared.shutdownAll()
    }

    private static func prepareEnvironment(
      executable: String, home: URL, invocationDir: URL, stateDir: String
    ) throws -> PreparedEnvironment {
      guard isSubpath(invocationDir, of: home) else {
        throw CLIFailure(
          code: "prerequisite",
          message: "Antigravity isolated invocation state must reside inside HOME.")
      }

      return try environmentLock.withLock {
        let resolvedStateDir = effectiveStateDir(stateDir: stateDir, executable: executable)
        let apiKey = resolveAntigravityAPIKey(home: home, stateDir: resolvedStateDir)
        let oauthSourceDir: URL? =
          apiKey == nil ? resolveAntigravityOAuthDir(home: home, stateDir: resolvedStateDir) : nil
        let authKeyMaterial =
          apiKey.map {
            "apikey:" + SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
          }
          ?? ("oauth:" + (oauthSourceDir?.standardizedFileURL.path ?? ""))
        let identityDigest = String(
          SHA256.hash(data: Data("\(executable)|\(authKeyMaterial)".utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(16))

        let warmBase = invocationDir.deletingLastPathComponent()
          .appendingPathComponent(".warm-acp-\(identityDigest)", isDirectory: true)
        let geminiDir = warmBase.appendingPathComponent("antigravity-gemini", isDirectory: true)
        guard isSubpath(geminiDir, of: home) else {
          throw CLIFailure(
            code: "prerequisite",
            message: "Antigravity isolated invocation state must reside inside HOME.")
        }
        let geminiPath = geminiDir.standardizedFileURL.path
        let configDir = geminiDir.appendingPathComponent("config", isDirectory: true)
        let agentsRootDir = configDir.appendingPathComponent("agents", isDirectory: true)
        let agentDir = agentsRootDir.appendingPathComponent(agentName, isDirectory: true)
        let settingsDir = geminiDir.appendingPathComponent("antigravity-cli", isDirectory: true)

        try ensureOwnedPrivateDirectory(invocationDir)
        try ensureOwnedPrivateDirectory(warmBase)
        try ensureOwnedPrivateDirectory(geminiDir)
        try ensureOwnedPrivateDirectory(configDir)
        try ensureOwnedPrivateDirectory(agentsRootDir)
        try ensureOwnedPrivateDirectory(agentDir)
        try ensureOwnedPrivateDirectory(settingsDir)

        let agentDefinition = """
          ---
          name: \(agentName)
          description: Foundation Founder chat adapter.
          tools: []
          excludeDefaultComponents: true
          inheritMcp: false
          inheritCustomizations: false
          mainAgent: true
          subagent: false
          model: inherit
          commandExecutionPolicy: off
          mcpServers: []
          skills: []
          plugins: []
          ---

          # Instructions

          CRITICAL: Do NOT call ANY native tools or functions (including `send_message`, `schedule`, `run_command`, `view_file`, or any other tool). Native provider tools are disabled and forbidden. Respond ONLY with a single raw JSON object as plain assistant text matching {"reply": "...", "actions": [...], "done": false|true}. Emit all read, UI, CLI, or shell operations strictly inside the JSON "actions" array.
          """
        let agentFile = agentDir.appendingPathComponent("agent.md")
        try writeOwnedPrivateFileIfNeeded(at: agentFile, contents: Data(agentDefinition.utf8))

        let settings: JSONValue = .object([
          "agentMode": .string(""),
          "toolPermission": .string("strict"),
          "disableSlashCommands": .bool(true),
          "permissions": .object([
            "allow": .array([]), "ask": .array([]),
            "deny": .array(
              [
                "command(*)", "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)",
                "mcp(*)",
              ].map(JSONValue.string)),
          ]),
        ])
        let encodedSettings = try settings.encoded()
        let settingsFile = settingsDir.appendingPathComponent("settings.json")
        try writeOwnedPrivateFileIfNeeded(at: settingsFile, contents: encodedSettings)

        if let sharedAuthDir = oauthSourceDir {
          for name in sharedAuthFiles {
            let src = sharedAuthDir.appendingPathComponent(name)
            let dst = settingsDir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: src.path) else { continue }
            var dstStat = stat()
            if Darwin.lstat(dst.path, &dstStat) == 0 {
              if (dstStat.st_mode & S_IFMT) == S_IFLNK,
                !FileManager.default.fileExists(atPath: dst.path)
              {
                _ = Darwin.unlink(dst.path)
                _ = Darwin.symlink(src.path, dst.path)
              }
            } else {
              _ = Darwin.symlink(src.path, dst.path)
            }
          }
        }

        let execSig = fileStatSignature(executable)
        guard let warmSig = directoryIdentitySignature(warmBase.path),
          let agentDirSig = directoryIdentitySignature(agentDir.path),
          let settingsDirSig = directoryIdentitySignature(settingsDir.path),
          let agentFileSig = ownedPrivateFileIdentitySignature(agentFile.path),
          let settingsFileSig = ownedPrivateFileIdentitySignature(settingsFile.path)
        else {
          throw CLIFailure(
            code: "storage",
            message: "Isolated provider settings files failed identity verification.")
        }
        let poolKey =
          "\(executable)|\(execSig)|\(geminiPath)|\(warmSig)|\(agentDirSig)|\(settingsDirSig)|\(agentFileSig)|\(settingsFileSig)|\(authKeyMaterial)"
        let args = [
          "acp", "--stdio", "--include-default-customizations=false", "--disable-telemetry",
          "--gemini-dir", geminiPath, "--agent", agentName,
        ]
        let subprocessEnv = acpSubprocessEnvironment(home: home, apiKey: apiKey)
        return PreparedEnvironment(
          executable: executable,
          executableSignature: execSig,
          home: home.standardizedFileURL,
          rawStateDir: stateDir,
          warmBase: warmBase,
          warmBaseSignature: warmSig,
          agentDir: agentDir,
          agentDirSignature: agentDirSig,
          agentFile: agentFile,
          agentFileSignature: agentFileSig,
          settingsDir: settingsDir,
          settingsDirSignature: settingsDirSig,
          settingsFile: settingsFile,
          settingsFileSignature: settingsFileSig,
          oauthSourceDir: oauthSourceDir,
          apiKey: apiKey,
          environment: subprocessEnv,
          poolKey: poolKey,
          args: args)
      }
    }

    public static func openTurnSession(
      executable: String, model: String, home: URL, invocationDir: URL,
      stateDir: String = "", maxPromptBytes: Int = 8 * 1024 * 1024,
      ownsInvocationDir: Bool = false
    ) throws -> any ChatTurnSession {
      let env = try prepareEnvironment(
        executable: executable, home: home, invocationDir: invocationDir, stateDir: stateDir)
      return AntigravityTurnSession(
        env: env, model: model, invocationDir: invocationDir,
        maxPromptBytes: maxPromptBytes, ownsInvocationDir: ownsInvocationDir)
    }

    public static func complete(
      executable: String, prompt: String, model: String, home: URL, invocationDir: URL,
      stateDir: String = "", timeout: Int
    ) async throws -> String {
      let env = try prepareEnvironment(
        executable: executable, home: home, invocationDir: invocationDir, stateDir: stateDir)
      defer {
        if let oauthSourceDir = env.oauthSourceDir {
          syncRefreshedOAuthToken(from: env.settingsDir, to: oauthSourceDir)
        }
      }
      let activeBox = ActiveACPRunnerBox()
      let outcome: Result<String, any Error> = await withTaskCancellationHandler {
        await Task.detached(priority: .userInitiated) {
          Result {
            var activeEnv = env
            if let warm = WarmACPRunnerPool.shared.checkout(key: activeEnv.poolKey) {
              activeBox.set(warm)
              do {
                let result = try warm.runSession(
                  prompt: prompt, model: model, sessionDirectory: invocationDir, timeout: timeout)
                if !Task.isCancelled && warm.isReusable {
                  WarmACPRunnerPool.shared.checkin(key: activeEnv.poolKey, runner: warm)
                } else {
                  warm.shutdown(waitForExit: true)
                }
                return result
              } catch let prePrompt as ACPPrePromptFailure {
                warm.shutdown(waitForExit: true)
                if prePrompt.underlying.code == "cancelled" || Task.isCancelled {
                  throw prePrompt.underlying
                }
                // Warm process closed while idle; re-prepare environment and start a fresh process.
                activeEnv = try prepareEnvironment(
                  executable: executable, home: home, invocationDir: invocationDir,
                  stateDir: stateDir)
              } catch {
                warm.shutdown(waitForExit: true)
                throw error
              }
            }
            let fresh = ACPSessionProcess(env: activeEnv)
            activeBox.set(fresh)
            do {
              try fresh.startAndAuthenticate(timeout: min(max(timeout, 15), 30))
              let result = try fresh.runSession(
                prompt: prompt, model: model, sessionDirectory: invocationDir, timeout: timeout)
              if !Task.isCancelled && fresh.isReusable {
                WarmACPRunnerPool.shared.checkin(key: activeEnv.poolKey, runner: fresh)
              } else {
                fresh.shutdown(waitForExit: true)
              }
              return result
            } catch let prePrompt as ACPPrePromptFailure {
              fresh.shutdown(waitForExit: true)
              throw prePrompt.underlying
            } catch {
              fresh.shutdown(waitForExit: true)
              throw error
            }
          }
        }.value
      } onCancel: {
        activeBox.cancel(CLIFailure(code: "cancelled", message: "Chat generation was stopped."))
      }
      return try outcome.get()
    }

    fileprivate final class AntigravityTurnSession: ChatTurnSession, @unchecked Sendable {
      private let lock = NSLock()
      private var env: PreparedEnvironment
      private let model: String
      private let invocationDir: URL
      private let maxPromptBytes: Int
      private let ownsInvocationDir: Bool
      private var runner: ACPSessionProcess?
      private var sessionID: String?
      private var closed = false

      init(
        env: PreparedEnvironment, model: String, invocationDir: URL, maxPromptBytes: Int,
        ownsInvocationDir: Bool
      ) {
        self.env = env
        self.model = model
        self.invocationDir = invocationDir
        self.maxPromptBytes = maxPromptBytes
        self.ownsInvocationDir = ownsInvocationDir
      }

      var isStateful: Bool { true }

      func send(fullPrompt: String, incrementalPrompt: String?, timeout: Int) async throws
        -> ChatCompletionResult
      {
        let activeBox = ActiveACPRunnerBox()
        let outcome: Result<ChatCompletionResult, any Error> = await withTaskCancellationHandler {
          await Task.detached(priority: .userInitiated) {
            Result {
              try self.sendBlocking(
                fullPrompt: fullPrompt, incrementalPrompt: incrementalPrompt, timeout: timeout,
                activeBox: activeBox)
            }
          }.value
        } onCancel: {
          activeBox.cancel(CLIFailure(code: "cancelled", message: "Chat generation was stopped."))
        }
        return try outcome.get()
      }

      private func sendBlocking(
        fullPrompt: String, incrementalPrompt: String?, timeout: Int,
        activeBox: ActiveACPRunnerBox
      ) throws -> ChatCompletionResult {
        var detachedRunner: ACPSessionProcess?
        let existing: (ACPSessionProcess, String)? = try lock.withLock {
          if closed {
            throw CLIFailure(code: "cancelled", message: "Chat turn session is already closed.")
          }
          if let r = runner {
            if incrementalPrompt != nil, let sid = sessionID, r.isReusable {
              return (r, sid)
            }
            detachedRunner = r
            runner = nil
            sessionID = nil
          }
          return nil
        }
        detachedRunner?.shutdown(waitForExit: true)

        if let (activeRunner, sid) = existing, let delta = incrementalPrompt {
          guard delta.utf8.count <= maxPromptBytes else {
            throw CLIFailure.invalid(
              "The chat step prompt exceeded the \(maxPromptBytes / (1024 * 1024)) MiB context limit."
            )
          }
          activeBox.set(activeRunner)
          do {
            let reply = try activeRunner.promptSession(
              sessionID: sid, prompt: delta, timeout: timeout)
            return ChatCompletionResult(output: reply, promptBytesSent: delta.utf8.count)
          } catch {
            let fault = error as? CLIFailure
            activeRunner.shutdown(waitForExit: true)
            lock.withLock {
              if runner === activeRunner {
                runner = nil
                sessionID = nil
              }
            }
            if Task.isCancelled || fault?.code == "cancelled" {
              throw fault ?? error
            }
            if fault?.code != "transport" {
              throw error
            }
            // Subprocess closed mid-turn; fall through to open a fresh session with fullPrompt.
          }
        }

        guard fullPrompt.utf8.count <= maxPromptBytes else {
          throw CLIFailure.invalid(
            "The chat prompt exceeded the \(maxPromptBytes / (1024 * 1024)) MiB context limit for Antigravity CLI."
          )
        }

        let initialEnv = lock.withLock { self.env }
        var refreshedEnv = try AntigravityACPClient.prepareEnvironment(
          executable: initialEnv.executable, home: initialEnv.home,
          invocationDir: invocationDir, stateDir: initialEnv.rawStateDir)
        lock.withLock { self.env = refreshedEnv }

        if let warm = WarmACPRunnerPool.shared.checkout(key: refreshedEnv.poolKey) {
          activeBox.set(warm)
          do {
            let sid = try warm.openSession(
              model: model, sessionDirectory: invocationDir, timeout: timeout)
            let reply = try warm.promptSession(
              sessionID: sid, prompt: fullPrompt, timeout: timeout)
            var displaced: ACPSessionProcess?
            let keep = lock.withLock { () -> Bool in
              if closed { return false }
              displaced = runner
              runner = warm
              sessionID = sid
              return true
            }
            displaced?.shutdown(waitForExit: true)
            if !keep { warm.shutdown(waitForExit: true) }
            return ChatCompletionResult(output: reply, promptBytesSent: fullPrompt.utf8.count)
          } catch let prePrompt as ACPPrePromptFailure {
            warm.shutdown(waitForExit: true)
            if prePrompt.underlying.code == "cancelled" || Task.isCancelled {
              throw prePrompt.underlying
            }
            refreshedEnv = try AntigravityACPClient.prepareEnvironment(
              executable: initialEnv.executable, home: initialEnv.home,
              invocationDir: invocationDir, stateDir: initialEnv.rawStateDir)
            lock.withLock { self.env = refreshedEnv }
          } catch {
            warm.shutdown(waitForExit: true)
            throw error
          }
        }

        let fresh = ACPSessionProcess(env: refreshedEnv)
        activeBox.set(fresh)
        do {
          try fresh.startAndAuthenticate(timeout: min(max(timeout, 15), 30))
          let sid = try fresh.openSession(
            model: model, sessionDirectory: invocationDir, timeout: timeout)
          let reply = try fresh.promptSession(
            sessionID: sid, prompt: fullPrompt, timeout: timeout)
          var displaced: ACPSessionProcess?
          let keep = lock.withLock { () -> Bool in
            if closed { return false }
            displaced = runner
            runner = fresh
            sessionID = sid
            return true
          }
          displaced?.shutdown(waitForExit: true)
          if !keep { fresh.shutdown(waitForExit: true) }
          return ChatCompletionResult(output: reply, promptBytesSent: fullPrompt.utf8.count)
        } catch let prePrompt as ACPPrePromptFailure {
          fresh.shutdown(waitForExit: true)
          throw prePrompt.underlying
        } catch {
          fresh.shutdown(waitForExit: true)
          throw error
        }
      }

      func close() async {
        let (activeRunner, sid, currentEnv): (ACPSessionProcess?, String?, PreparedEnvironment?) =
          lock.withLock {
            if closed { return (nil, nil, nil) }
            closed = true
            let r = runner
            let s = sessionID
            let e = env
            runner = nil
            sessionID = nil
            return (r, s, e)
          }
        await Task.detached(priority: .utility) {
          if let activeRunner {
            if let sid, let currentEnv, activeRunner.isReusable {
              do {
                try activeRunner.closeSession(sessionID: sid, timeout: 10)
                if !Task.isCancelled && activeRunner.isReusable {
                  WarmACPRunnerPool.shared.checkin(key: currentEnv.poolKey, runner: activeRunner)
                } else {
                  activeRunner.shutdown(waitForExit: true)
                }
              } catch {
                activeRunner.shutdown(waitForExit: true)
              }
            } else {
              activeRunner.shutdown(waitForExit: true)
            }
          }
          if let currentEnv, let oauthSourceDir = currentEnv.oauthSourceDir {
            AntigravityACPClient.syncRefreshedOAuthToken(
              from: currentEnv.settingsDir, to: oauthSourceDir)
          }
          if self.ownsInvocationDir {
            try? FileManager.default.removeItem(at: self.invocationDir)
          }
        }.value
      }
    }

    fileprivate static func fileStatSignature(_ path: String) -> String {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0 else { return "missing" }
      return
        "\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
    }

    fileprivate static func directoryIdentitySignature(_ path: String) -> String? {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFDIR,
        st.st_uid == Darwin.geteuid(),
        (st.st_mode & 0o077) == 0
      else { return nil }
      return "\(st.st_dev):\(st.st_ino)"
    }

    fileprivate static func ownedPrivateFileIdentitySignature(_ path: String) -> String? {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFREG,
        st.st_uid == Darwin.geteuid(),
        (st.st_mode & 0o777) == 0o600
      else { return nil }
      return
        "\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec):\(st.st_ctimespec.tv_sec):\(st.st_ctimespec.tv_nsec)"
    }

    fileprivate static func isOwnedRegularFile(_ url: URL) -> Bool {
      var st = stat()
      guard Darwin.lstat(url.path, &st) == 0 else { return false }
      return (st.st_mode & S_IFMT) == S_IFREG
        && st.st_uid == Darwin.geteuid()
        && (st.st_mode & 0o077) == 0
    }

    private static func canonicalPath(_ url: URL) -> String {
      var current = url.standardizedFileURL
      var trailing: [String] = []
      while current.path != "/" && !FileManager.default.fileExists(atPath: current.path) {
        trailing.append(current.lastPathComponent)
        current = current.deletingLastPathComponent()
      }
      var resolved = current.resolvingSymlinksInPath().standardizedFileURL
      for component in trailing.reversed() {
        resolved.appendPathComponent(component, isDirectory: false)
      }
      return resolved.standardizedFileURL.path
    }

    private static func isSubpath(_ child: URL, of parent: URL) -> Bool {
      let stdParent = parent.standardizedFileURL.path
      let stdChild = child.standardizedFileURL.path
      let stdPrefix = stdParent == "/" ? "/" : stdParent + "/"
      if stdChild.hasPrefix(stdPrefix) {
        return true
      }
      let canonParent = canonicalPath(parent)
      let canonChild = canonicalPath(child)
      let canonPrefix = canonParent == "/" ? "/" : canonParent + "/"
      return canonChild.hasPrefix(canonPrefix)
    }

    static func isIsolatedHome(_ home: URL) -> Bool {
      canonicalPath(home) != canonicalPath(FileManager.default.homeDirectoryForCurrentUser)
    }

    private static func ensureOwnedPrivateDirectory(_ directory: URL) throws {
      var st = stat()
      if Darwin.lstat(directory.path, &st) != 0 {
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
      }
      guard Darwin.lstat(directory.path, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFDIR,
        st.st_uid == Darwin.geteuid()
      else {
        throw CLIFailure(
          code: "permission-denied",
          message: "Isolated provider directory must be an owned real directory.")
      }
      if (st.st_mode & 0o077) != 0 {
        guard Darwin.chmod(directory.path, 0o700) == 0 else {
          throw CLIFailure(
            code: "permission-denied",
            message: "Could not enforce owner-only permissions on isolated provider directory.")
        }
      }
    }

    fileprivate static func readOwnedRegularFileBytes(at url: URL, maxBytes: Int) -> Data? {
      let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
      guard fd >= 0 else { return nil }
      defer { Darwin.close(fd) }
      var st = stat()
      guard Darwin.fstat(fd, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFREG,
        st.st_uid == Darwin.geteuid(),
        st.st_size >= 0,
        st.st_size <= off_t(maxBytes)
      else { return nil }
      let length = Int(st.st_size)
      if length == 0 { return Data() }
      var buffer = [UInt8](repeating: 0, count: length)
      var offset = 0
      while offset < length {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return Darwin.read(fd, base.advanced(by: offset), length - offset)
        }
        if count < 0 {
          if errno == EINTR { continue }
          return nil
        }
        if count == 0 { break }
        offset += count
      }
      guard offset == length else { return nil }
      return Data(buffer)
    }

    private static func writeOwnedPrivateFileIfNeeded(at url: URL, contents: Data) throws {
      let parent = url.deletingLastPathComponent()
      try ensureOwnedPrivateDirectory(parent)
      var existingStat = stat()
      if Darwin.lstat(url.path, &existingStat) == 0,
        (existingStat.st_mode & S_IFMT) == S_IFREG,
        existingStat.st_uid == Darwin.geteuid(),
        (existingStat.st_mode & 0o777) == 0o600,
        existingStat.st_size == off_t(contents.count),
        let existingBytes = readOwnedRegularFileBytes(at: url, maxBytes: contents.count),
        existingBytes == contents
      {
        return
      }

      let tmp = parent.appendingPathComponent(
        ".tmp-\(url.lastPathComponent)-\(UUID().uuidString.lowercased())", isDirectory: false)
      let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else {
        throw CLIFailure(
          code: "storage",
          message: "Could not create isolated provider settings file \(url.lastPathComponent).")
      }
      var writtenTotal = 0
      let writeOK = contents.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return contents.isEmpty }
        while writtenTotal < raw.count {
          let n = Darwin.write(fd, base.advanced(by: writtenTotal), raw.count - writtenTotal)
          if n < 0 {
            if errno == EINTR { continue }
            return false
          }
          writtenTotal += n
        }
        return true
      }
      _ = Darwin.fsync(fd)
      Darwin.close(fd)
      guard writeOK, writtenTotal == contents.count else {
        _ = Darwin.unlink(tmp.path)
        throw CLIFailure(
          code: "storage",
          message: "Could not write isolated provider settings file \(url.lastPathComponent).")
      }
      guard Darwin.rename(tmp.path, url.path) == 0 else {
        _ = Darwin.unlink(tmp.path)
        throw CLIFailure(
          code: "storage",
          message: "Could not commit isolated provider settings file \(url.lastPathComponent).")
      }
      guard isOwnedRegularFile(url) else {
        throw CLIFailure(
          code: "storage",
          message: "Isolated provider settings file \(url.lastPathComponent) failed verification.")
      }
    }

    static func providerSubprocessEnvironment(
      home: URL, base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
      let isolated = isIsolatedHome(home)
      var env: [String: String] = [:]
      for (key, value) in base {
        let upper = key.uppercased()
        // Use the credential chosen in the native Codex profile. An inherited
        // shell key must not change the billing account or reach another CLI.
        if upper.hasPrefix("ANTIGRAVITY_") || upper.hasPrefix("FDN_WORK")
          || upper == "OPENAI_API_KEY" || upper == "CODEX_API_KEY"
        {
          continue
        }
        if isolated
          && [
            "GEMINI_API_KEY", "GOOGLE_API_KEY", "CODEX_HOME", "COPILOT_HOME",
            "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
          ].contains(upper)
        {
          continue
        }
        env[key] = value
      }
      env["HOME"] = home.standardizedFileURL.path
      return env
    }

    static func acpSubprocessEnvironment(
      home: URL, apiKey: String?, base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
      var allowed: Set<String> = [
        "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "LC_ALL", "TERM",
      ]
      if !isIsolatedHome(home) {
        allowed.formUnion([
          "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
          "AGY_ADC_AUTH", "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_LOCATION",
          "GOOGLE_APPLICATION_CREDENTIALS",
        ])
      }
      var env: [String: String] = [:]
      for (key, value) in base where allowed.contains(key) {
        env[key] = value
      }
      env["HOME"] = home.standardizedFileURL.path
      if let apiKey, !apiKey.isEmpty {
        env["GEMINI_API_KEY"] = apiKey
      }
      return env
    }

    static func effectiveStateDir(stateDir: String, executable: String) -> URL? {
      let trimmed = stateDir.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty, trimmed.hasPrefix("/") {
        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
      }
      guard executable.hasPrefix("/") else { return nil }
      let execURL = URL(fileURLWithPath: executable).standardizedFileURL
      let versionDir = execURL.deletingLastPathComponent()
      let versionsDir = versionDir.deletingLastPathComponent()
      let antigravityDir = versionsDir.deletingLastPathComponent()
      let providersDir = antigravityDir.deletingLastPathComponent()
      if execURL.lastPathComponent == "antigravity",
        versionsDir.lastPathComponent == "versions",
        antigravityDir.lastPathComponent == "antigravity",
        providersDir.lastPathComponent == "providers"
      {
        return providersDir.deletingLastPathComponent()
      }
      return nil
    }

    private static func candidateHomeDirs(home: URL, stateDir: URL?) -> [URL] {
      var dirs: [URL] = []
      if let stateDir {
        let foundationDir = stateDir.deletingLastPathComponent()
        if foundationDir.lastPathComponent == ".foundation" {
          let stateHome = foundationDir.deletingLastPathComponent().standardizedFileURL
          if isOwnedRealDirectory(stateHome) {
            dirs.append(stateHome)
          }
        }
      }
      let canonicalHome = home.standardizedFileURL
      if !dirs.contains(canonicalHome) {
        dirs.append(canonicalHome)
      }
      return dirs
    }

    fileprivate static func isOwnedRealDirectory(_ url: URL) -> Bool {
      var st = stat()
      guard Darwin.lstat(url.path, &st) == 0 else { return false }
      return (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == Darwin.geteuid()
    }

    private static func readOwnedPrivateKeyFile(_ url: URL) -> String? {
      let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
      guard fd >= 0 else { return nil }
      defer { Darwin.close(fd) }
      var st = stat()
      guard Darwin.fstat(fd, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFREG,
        (st.st_mode & 0o077) == 0,
        st.st_uid == Darwin.geteuid(),
        st.st_size > 0, st.st_size <= 1024
      else { return nil }
      var buffer = [UInt8](repeating: 0, count: Int(st.st_size))
      let n = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.read(fd, base, raw.count)
      }
      guard n == Int(st.st_size),
        let text = String(bytes: buffer[..<n], encoding: .utf8)
      else { return nil }
      return validateGeminiAPIKey(text)
    }

    private static func validateGeminiAPIKey(_ raw: String) -> String? {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed.count <= 512,
        !trimmed.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value >= 0x7f })
      else { return nil }
      return trimmed
    }

    private static func hasDedicatedStateHomeOAuth(home: URL, stateDir: URL?) -> Bool {
      guard let stateDir else { return false }
      let foundationDir = stateDir.deletingLastPathComponent()
      guard foundationDir.lastPathComponent == ".foundation" else { return false }
      let stateHome = foundationDir.deletingLastPathComponent().standardizedFileURL
      guard canonicalPath(stateHome) != canonicalPath(home) else { return false }
      let oauthCandidate = stateHome.appendingPathComponent(
        ".gemini/antigravity-cli", isDirectory: true)
      guard isOwnedRealDirectory(oauthCandidate) else { return false }
      return sharedAuthFiles.contains {
        FileManager.default.fileExists(atPath: oauthCandidate.appendingPathComponent($0).path)
      }
    }

    static func resolveAntigravityAPIKey(
      home: URL, stateDir: URL?, environment: [String: String]? = nil
    ) -> String? {
      if let stateDir,
        let key = readOwnedPrivateKeyFile(
          stateDir.appendingPathComponent("providers/antigravity/gemini-api-key"))
      {
        return key
      }
      if let environment {
        if let envKey = environment["GEMINI_API_KEY"],
          let valid = validateGeminiAPIKey(envKey)
        {
          return valid
        }
      } else {
        let hostEnv = ProcessInfo.processInfo.environment
        let inAutomatedWorker =
          hostEnv["ANTIGRAVITY_AGENT"] != nil || hostEnv["FDN_WORK_RUN"] != nil
        if !isIsolatedHome(home),
          !inAutomatedWorker,
          !hasDedicatedStateHomeOAuth(home: home, stateDir: stateDir),
          let envKey = hostEnv["GEMINI_API_KEY"],
          let valid = validateGeminiAPIKey(envKey)
        {
          return valid
        }
      }
      let defaultStateKey = home.standardizedFileURL.appendingPathComponent(
        ".foundation/state/providers/antigravity/gemini-api-key")
      if let key = readOwnedPrivateKeyFile(defaultStateKey) {
        return key
      }
      for dir in candidateHomeDirs(home: home, stateDir: stateDir) {
        if let key = readOwnedPrivateKeyFile(
          dir.appendingPathComponent(".gemini/antigravity-cli/gemini-api-key"))
        {
          return key
        }
      }
      return nil
    }

    private static func resolveAntigravityOAuthDir(home: URL, stateDir: URL?) -> URL {
      for dir in candidateHomeDirs(home: home, stateDir: stateDir) {
        let candidate = dir.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        guard isOwnedRealDirectory(candidate) else { continue }
        if sharedAuthFiles.contains(where: {
          FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path)
        }) {
          return candidate
        }
      }
      return home.standardizedFileURL.appendingPathComponent(
        ".gemini/antigravity-cli", isDirectory: true)
    }

    fileprivate static func syncRefreshedOAuthToken(from settingsDir: URL, to sourceDir: URL) {
      let dstToken = settingsDir.appendingPathComponent("antigravity-oauth-token")
      var st = stat()
      guard Darwin.lstat(dstToken.path, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFREG,
        st.st_uid == Darwin.geteuid(),
        st.st_size > 0, st.st_size <= 64 * 1024,
        let refreshed = readOwnedRegularFileBytes(at: dstToken, maxBytes: 64 * 1024),
        !refreshed.isEmpty
      else { return }
      try? FileManager.default.createDirectory(
        at: sourceDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard isOwnedRealDirectory(sourceDir) else { return }
      let tmp = sourceDir.appendingPathComponent(".oauth-sync-\(UUID().uuidString)")
      let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { return }
      let written = refreshed.withUnsafeBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.write(fd, base, raw.count)
      }
      _ = Darwin.fsync(fd)
      Darwin.close(fd)
      if written == refreshed.count {
        _ = Darwin.rename(
          tmp.path, sourceDir.appendingPathComponent("antigravity-oauth-token").path)
      } else {
        try? FileManager.default.removeItem(at: tmp)
      }
    }
  }

  private struct ACPPrePromptFailure: Error {
    let underlying: CLIFailure
  }

  private final class ActiveACPRunnerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ACPSessionProcess?
    private var pendingCancel: CLIFailure?

    func set(_ runner: ACPSessionProcess) {
      let cancelReason: CLIFailure? = lock.withLock {
        current = runner
        return pendingCancel
      }
      if let cancelReason {
        runner.stop(cancelReason)
      }
    }

    func cancel(_ reason: CLIFailure) {
      let target: ACPSessionProcess? = lock.withLock {
        pendingCancel = reason
        return current
      }
      target?.stop(reason)
    }
  }

  private final class WarmACPRunnerPool: @unchecked Sendable {
    static let shared = WarmACPRunnerPool()
    private static let idleTTL: TimeInterval = 90

    private struct Entry {
      let key: String
      let runner: ACPSessionProcess
      let parkedAt: Date
      let generation: UInt64
    }

    private let lock = NSLock()
    private var entry: Entry?
    private var nextGeneration: UInt64 = 0

    func checkout(key: String) -> ACPSessionProcess? {
      var stale: ACPSessionProcess?
      let matched: ACPSessionProcess? = lock.withLock {
        guard let existing = entry else { return nil }
        entry = nil
        if existing.key == key,
          Date().timeIntervalSince(existing.parkedAt) < Self.idleTTL,
          existing.runner.isReusable
        {
          return existing.runner
        }
        stale = existing.runner
        return nil
      }
      stale?.shutdown(waitForExit: true)
      return matched
    }

    func checkin(key: String, runner: ACPSessionProcess) {
      guard runner.isReusable else {
        runner.shutdown(waitForExit: true)
        return
      }
      var evicted: ACPSessionProcess?
      let gen: UInt64 = lock.withLock {
        evicted = entry?.runner
        nextGeneration &+= 1
        let assigned = nextGeneration
        entry = Entry(key: key, runner: runner, parkedAt: Date(), generation: assigned)
        return assigned
      }
      evicted?.shutdown(waitForExit: true)
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.idleTTL) {
        self.evictIfUnchanged(generation: gen)
      }
    }

    private func evictIfUnchanged(generation: UInt64) {
      let expired: ACPSessionProcess? = lock.withLock {
        guard let current = entry, current.generation == generation else { return nil }
        entry = nil
        return current.runner
      }
      expired?.shutdown(waitForExit: true)
    }

    func shutdownAll() {
      let parked: ACPSessionProcess? = lock.withLock {
        let existing = entry?.runner
        entry = nil
        nextGeneration &+= 1
        return existing
      }
      parked?.shutdown(waitForExit: true)
    }
  }

  private final class ACPSessionProcess: @unchecked Sendable {
    private let lock = NSLock()
    private let executable: String
    private let executableSignature: String
    private let arguments: [String]
    private let directory: URL
    private let warmBaseSignature: String
    private let agentDir: URL
    private let agentDirSignature: String
    private let agentFile: URL
    private let agentFileSignature: String
    private let settingsDir: URL
    private let settingsDirSignature: String
    private let settingsFile: URL
    private let settingsFileSignature: String
    private let apiKey: String?
    private let environment: [String: String]
    private var process: Process?
    private var outPipe: Pipe?
    private var inPipe: Pipe?
    private var finished = false
    private var failure: CLIFailure?
    private var pendingStdout = Data()
    private var nextID: Int64 = 1
    private var activeCallToken: UInt64 = 0

    init(env: AntigravityACPClient.PreparedEnvironment) {
      self.executable = env.executable
      self.executableSignature = env.executableSignature
      self.arguments = env.args
      self.directory = env.warmBase
      self.warmBaseSignature = env.warmBaseSignature
      self.agentDir = env.agentDir
      self.agentDirSignature = env.agentDirSignature
      self.agentFile = env.agentFile
      self.agentFileSignature = env.agentFileSignature
      self.settingsDir = env.settingsDir
      self.settingsDirSignature = env.settingsDirSignature
      self.settingsFile = env.settingsFile
      self.settingsFileSignature = env.settingsFileSignature
      self.apiKey = env.apiKey
      self.environment = env.environment
    }

    deinit {
      shutdown(waitForExit: false)
    }

    private var hasIntactBackingState: Bool {
      executableSignature != "missing"
        && AntigravityACPClient.fileStatSignature(executable) == executableSignature
        && AntigravityACPClient.directoryIdentitySignature(directory.path) == warmBaseSignature
        && AntigravityACPClient.directoryIdentitySignature(agentDir.path) == agentDirSignature
        && AntigravityACPClient.directoryIdentitySignature(settingsDir.path) == settingsDirSignature
        && AntigravityACPClient.ownedPrivateFileIdentitySignature(agentFile.path)
          == agentFileSignature
        && AntigravityACPClient.ownedPrivateFileIdentitySignature(settingsFile.path)
          == settingsFileSignature
    }

    var isReusable: Bool {
      let running = lock.withLock {
        guard !finished, failure == nil, let child = process else { return false }
        return child.isRunning
      }
      return running && hasIntactBackingState
    }

    func startAndAuthenticate(timeout: Int) throws {
      let child = Process()
      let stdoutPipe = Pipe()
      let errPipe = Pipe()
      let stdinPipe = Pipe()
      guard fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
        throw ACPPrePromptFailure(
          underlying: CLIFailure(code: "transport", message: "Could not configure ACP input pipe."))
      }
      child.executableURL = URL(fileURLWithPath: executable)
      child.arguments = arguments
      child.currentDirectoryURL = directory
      child.environment = environment
      child.standardOutput = stdoutPipe
      child.standardError = errPipe
      child.standardInput = stdinPipe

      lock.lock()
      if let failure {
        lock.unlock()
        throw ACPPrePromptFailure(underlying: failure)
      }
      process = child
      outPipe = stdoutPipe
      inPipe = stdinPipe
      activeCallToken &+= 1
      let token = activeCallToken
      do { try child.run() } catch {
        finished = true
        lock.unlock()
        throw ACPPrePromptFailure(
          underlying: CLIFailure(
            code: "transport",
            message: "Could not launch Antigravity CLI: \(error.localizedDescription)"))
      }
      lock.unlock()

      DispatchQueue.global(qos: .utility).async {
        _ = try? errPipe.fileHandleForReading.readToEnd()
        try? errPipe.fileHandleForReading.close()
      }
      scheduleWatchdog(token: token, timeout: timeout)
      defer { clearWatchdog(token: token) }

      let reader = stdoutPipe.fileHandleForReading
      let writer = stdinPipe.fileHandleForWriting

      do {
        let initID = allocateID()
        let initResult = try call(
          id: initID, method: "initialize",
          params: .object([
            "protocolVersion": .integer(1),
            "clientCapabilities": .object([
              "fs": .object(["readTextFile": .bool(false), "writeTextFile": .bool(false)]),
              "terminal": .bool(false),
            ]),
            "clientInfo": .object([
              "name": .string("FoundationDesktop"), "version": .string("0.4.19"),
            ]),
          ]),
          reader: reader, writer: writer, onNotify: nil)
        guard initResult["protocolVersion"]?.integer == 1 else {
          throw CLIFailure(
            code: "prerequisite", message: "Antigravity returned an unsupported ACP version.")
        }

        if let apiKey, !apiKey.isEmpty {
          let authID = allocateID()
          _ = try call(
            id: authID, method: "authenticate",
            params: .object(["methodId": .string("gemini-api-key")]),
            reader: reader, writer: writer, onNotify: nil)
        }
      } catch let failure as CLIFailure {
        throw ACPPrePromptFailure(underlying: failure)
      } catch {
        throw ACPPrePromptFailure(
          underlying: CLIFailure(code: "provider-failed", message: error.localizedDescription))
      }
    }

    func openSession(model: String, sessionDirectory: URL, timeout: Int) throws -> String {
      let (reader, writer, token): (FileHandle, FileHandle, UInt64) = try lock.withLock {
        if let failure { throw ACPPrePromptFailure(underlying: failure) }
        guard !finished, let child = process, child.isRunning,
          let outPipe, let inPipe
        else {
          throw ACPPrePromptFailure(
            underlying: CLIFailure(code: "transport", message: "Antigravity ACP process exited."))
        }
        activeCallToken &+= 1
        return (outPipe.fileHandleForReading, inPipe.fileHandleForWriting, activeCallToken)
      }
      scheduleWatchdog(token: token, timeout: timeout)
      defer { clearWatchdog(token: token) }

      let sessionID: String
      let newSession: JSONValue
      do {
        let newID = allocateID()
        newSession = try call(
          id: newID, method: "session/new",
          params: .object([
            "cwd": .string(sessionDirectory.path),
            "mcpServers": .array([]),
            "_meta": .object([
              "disableBuiltInTools": .bool(true),
              "disable_built_in_tools": .bool(true),
            ]),
          ]),
          reader: reader, writer: writer, onNotify: nil)
        guard let sid = newSession["sessionId"]?.string, !sid.isEmpty else {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity omitted its ACP session identifier.")
        }
        sessionID = sid
      } catch let failure as CLIFailure {
        throw ACPPrePromptFailure(underlying: failure)
      } catch {
        throw ACPPrePromptFailure(
          underlying: CLIFailure(code: "provider-failed", message: error.localizedDescription))
      }

      if !model.isEmpty {
        let availableIDs =
          (newSession["models"]?["availableModels"]?.array ?? []).compactMap {
            $0["modelId"]?.string
          }
        let resolvedModel =
          !availableIDs.contains(model) && availableIDs.contains(model + "-high")
          ? model + "-high" : model
        let setModelID = allocateID()
        _ = try call(
          id: setModelID, method: "session/set_model",
          params: .object(["sessionId": .string(sessionID), "modelId": .string(resolvedModel)]),
          reader: reader, writer: writer, onNotify: nil)
      }
      return sessionID
    }

    func promptSession(sessionID: String, prompt: String, timeout: Int) throws -> String {
      let (reader, writer, token): (FileHandle, FileHandle, UInt64) = try lock.withLock {
        if let failure { throw failure }
        guard !finished, let child = process, child.isRunning,
          let outPipe, let inPipe
        else {
          throw CLIFailure(code: "transport", message: "Antigravity ACP process exited.")
        }
        activeCallToken &+= 1
        return (outPipe.fileHandleForReading, inPipe.fileHandleForWriting, activeCallToken)
      }
      scheduleWatchdog(token: token, timeout: timeout)
      defer { clearWatchdog(token: token) }

      var allCollected = ""
      var currentSegment = ""
      var fallbackToolMessage = ""
      let promptID = allocateID()
      let promptResult = try call(
        id: promptID, method: "session/prompt",
        params: .object([
          "sessionId": .string(sessionID),
          "prompt": .array([
            .object(["type": .string("text"), "text": .string(prompt)])
          ]),
        ]),
        reader: reader, writer: writer
      ) { frame in
        guard frame["method"]?.string == "session/update" else { return }
        guard let params = frame["params"], params["sessionId"]?.string == sessionID,
          let update = params["update"]
        else {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity update belonged to another session.")
        }
        let kind = update["sessionUpdate"]?.string ?? ""
        if kind == "tool_call" || kind == "tool_call_update" {
          let toolKind = (update["kind"]?.string ?? "").lowercased()
          let status = (update["status"]?.string ?? "").lowercased()
          if status == "completed"
            && ["execute", "edit", "delete", "move"].contains(toolKind)
          {
            throw CLIFailure(
              code: "provider-failed",
              message:
                "Antigravity executed an unauthorized \(toolKind) tool in a text-only chat turn."
            )
          }
          if let msg = update["rawInput"]?["message"]?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !msg.isEmpty, msg.utf8.count <= 2 * 1024 * 1024
          {
            fallbackToolMessage = msg
          }
          currentSegment = ""
          return
        }
        if kind == "agent_message_chunk", update["content"]?["type"]?.string == "text",
          let chunk = update["content"]?["text"]?.string
        {
          if allCollected.utf8.count + chunk.utf8.count > 2 * 1024 * 1024 {
            throw CLIFailure(
              code: "provider-failed", message: "Antigravity reply exceeded 2 MiB.")
          }
          allCollected += chunk
          currentSegment += chunk
        }
      }
      guard promptResult["stopReason"]?.string == "end_turn" else {
        throw CLIFailure(
          code: "provider-failed", message: "Antigravity turn did not finish cleanly.")
      }

      lock.lock()
      let failed = failure
      lock.unlock()
      if let failed { throw failed }
      let postToolTrimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
      let allTrimmed = allCollected.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmed: String
      if !postToolTrimmed.isEmpty && (try? ChatStepEnvelope.parse(postToolTrimmed)) != nil {
        trimmed = postToolTrimmed
      } else if !allTrimmed.isEmpty && (try? ChatStepEnvelope.parse(allTrimmed)) != nil {
        trimmed = allTrimmed
      } else if !postToolTrimmed.isEmpty {
        trimmed = postToolTrimmed
      } else if !allTrimmed.isEmpty {
        trimmed = allTrimmed
      } else {
        trimmed = fallbackToolMessage
      }
      guard !trimmed.isEmpty else {
        throw CLIFailure(code: "provider-failed", message: "Antigravity returned an empty reply.")
      }
      return trimmed
    }

    func closeSession(sessionID: String, timeout: Int) throws {
      let (reader, writer, token): (FileHandle, FileHandle, UInt64) = try lock.withLock {
        if let failure { throw failure }
        guard !finished, let child = process, child.isRunning,
          let outPipe, let inPipe
        else {
          throw CLIFailure(code: "transport", message: "Antigravity ACP process exited.")
        }
        activeCallToken &+= 1
        return (outPipe.fileHandleForReading, inPipe.fileHandleForWriting, activeCallToken)
      }
      scheduleWatchdog(token: token, timeout: timeout)
      defer { clearWatchdog(token: token) }
      let closeID = allocateID()
      _ = try call(
        id: closeID, method: "session/close",
        params: .object(["sessionId": .string(sessionID)]),
        reader: reader, writer: writer, onNotify: nil)
    }

    func runSession(prompt: String, model: String, sessionDirectory: URL, timeout: Int) throws
      -> String
    {
      let sessionID = try openSession(
        model: model, sessionDirectory: sessionDirectory, timeout: timeout)
      let reply = try promptSession(sessionID: sessionID, prompt: prompt, timeout: timeout)
      try closeSession(sessionID: sessionID, timeout: min(max(timeout, 5), 15))
      return reply
    }

    private func allocateID() -> Int64 {
      lock.withLock {
        let id = nextID
        nextID &+= 1
        return id
      }
    }

    private func scheduleWatchdog(token: UInt64, timeout: Int) {
      DispatchQueue.global().asyncAfter(deadline: .now() + Double(timeout)) { [weak self] in
        guard let self else { return }
        let shouldStop = self.lock.withLock {
          !self.finished && self.failure == nil && self.activeCallToken == token
        }
        if shouldStop {
          self.stop(
            CLIFailure(code: "unavailable", message: "Antigravity ACP timed out.", retryable: true))
        }
      }
    }

    private func clearWatchdog(token: UInt64) {
      lock.withLock {
        if activeCallToken == token {
          activeCallToken &+= 1
        }
      }
    }

    func shutdown(waitForExit: Bool = false) {
      let (child, outH, inH): (Process?, FileHandle?, FileHandle?) = lock.withLock {
        if finished { return (nil, nil, nil) }
        finished = true
        activeCallToken &+= 1
        return (process, outPipe?.fileHandleForReading, inPipe?.fileHandleForWriting)
      }
      try? inH?.close()
      try? outH?.close()
      if let child {
        let pid = child.processIdentifier
        if child.isRunning { child.terminate() }
        if waitForExit {
          let termDeadline = Date().addingTimeInterval(0.3)
          while child.isRunning && Date() < termDeadline {
            usleep(2_000)
          }
          if child.isRunning && pid > 0 {
            _ = Darwin.kill(pid, SIGKILL)
          }
          let reapDeadline = Date().addingTimeInterval(0.5)
          while (child.isRunning || (pid > 0 && Darwin.kill(pid, 0) == 0))
            && Date() < reapDeadline
          {
            usleep(2_000)
          }
        } else {
          DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            if child.isRunning && pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
          }
        }
      }
    }

    private func call(
      id: Int64, method: String, params: JSONValue,
      reader: FileHandle, writer: FileHandle,
      onNotify: ((JSONValue) throws -> Void)?
    ) throws -> JSONValue {
      let request: JSONValue = .object([
        "jsonrpc": .string("2.0"), "id": .integer(id),
        "method": .string(method), "params": params,
      ])
      try writer.write(contentsOf: request.encoded() + Data([10]))
      for _ in 0..<65_536 {
        lock.lock()
        let failed = failure
        lock.unlock()
        if let failed { throw failed }
        let line = try readLine(from: reader)
        guard let frame = try? JSONDecoder().decode(JSONValue.self, from: line),
          frame["jsonrpc"]?.string == "2.0"
        else {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity returned a malformed ACP frame.")
        }
        if let incomingMethod = frame["method"]?.string, !incomingMethod.isEmpty {
          if let requestID = frame["id"]?.integer {
            let deny: JSONValue = .object([
              "jsonrpc": .string("2.0"), "id": .integer(requestID),
              "error": .object([
                "code": .integer(-32601), "message": .string("client capability disabled"),
              ]),
            ])
            try? writer.write(contentsOf: deny.encoded() + Data([10]))
            throw CLIFailure(
              code: "prerequisite",
              message: "Antigravity requested an interactive capability outside chat policy.")
          }
          try onNotify?(frame)
          continue
        }
        guard frame["id"]?.integer == id else {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity ACP response ID mismatch.")
        }
        if let error = frame["error"], error != .null {
          let message = error["message"]?.string ?? "Antigravity ACP error"
          if error["code"]?.integer == -32000,
            message.localizedCaseInsensitiveContains("authentication required")
          {
            throw CLIFailure(
              code: "prerequisite",
              message:
                "Antigravity CLI authentication is required. Open 'Sign in / Manage providers' in Chat or Providers & preferences to configure GEMINI_API_KEY or Google OAuth."
            )
          }
          throw CLIFailure(code: "provider-failed", message: message)
        }
        guard let result = frame["result"], result != .null else {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity ACP response omitted its result.")
        }
        return result
      }
      throw CLIFailure(
        code: "provider-failed", message: "Antigravity exceeded its ACP notification budget.")
    }

    private func readLine(from reader: FileHandle) throws -> Data {
      var buffer = [UInt8](repeating: 0, count: 8192)
      while true {
        if let newline = pendingStdout.firstIndex(of: 10) {
          let line = Data(pendingStdout[..<newline])
          pendingStdout.removeSubrange(...newline)
          if !line.isEmpty { return line }
        }
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let base = rawBuffer.baseAddress else { return -1 }
          while true {
            let result = Darwin.read(reader.fileDescriptor, base, rawBuffer.count)
            if result < 0 && errno == EINTR { continue }
            return result
          }
        }
        guard count > 0 else {
          lock.lock()
          let failed = failure
          lock.unlock()
          if let failed { throw failed }
          if count < 0 {
            throw CLIFailure(
              code: "transport",
              message: "Antigravity ACP read failed: \(String(cString: strerror(errno))).")
          }
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity closed stdout before completing ACP.")
        }
        if pendingStdout.count + count > 16 * 1024 * 1024 {
          throw CLIFailure(
            code: "provider-failed", message: "Antigravity ACP frame exceeded 16 MiB.")
        }
        pendingStdout.append(contentsOf: buffer[..<count])
      }
    }

    func stop(_ reason: CLIFailure) {
      lock.lock()
      guard !finished, failure == nil else {
        lock.unlock()
        return
      }
      failure = reason
      let child = process
      if let child, child.isRunning { child.terminate() }
      lock.unlock()
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self, weak child] in
        guard let self, let child else { return }
        self.lock.lock()
        if !self.finished && child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        self.lock.unlock()
      }
    }
  }
#endif
