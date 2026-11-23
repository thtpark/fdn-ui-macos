import Darwin
import Foundation

public enum ChatCommandRisk: Equatable, Sendable {
  case nonDestructive
  case requiresConfirmation(String)
  case forbidden(String)
}

public struct ChatPendingConfirmation: Equatable, Identifiable, Sendable {
  public let id: String
  public let title: String
  public let summary: String
  public let commandPreview: String
  public let directory: String?
  public let reason: String

  public init(
    id: String = "confirm_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    title: String,
    summary: String,
    commandPreview: String,
    directory: String? = nil,
    reason: String
  ) {
    self.id = id
    self.title = title
    self.summary = summary
    self.commandPreview = commandPreview
    self.directory = directory
    self.reason = reason
  }
}

public protocol ChatShellExecuting: Sendable {
  var isSupported: Bool { get }
  func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue
}

public struct PreviewChatShellExecutor: ChatShellExecuting {
  public init() {}
  public var isSupported: Bool { true }

  public func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue {
    .object([
      "command": .string(command),
      "directory": .string(directory ?? "/FICTIONAL/preview"),
      "exit_status": .integer(0),
      "stdout": .string("Preview mode simulated command; no host process was started."),
      "stderr": .string(""),
    ])
  }
}

public struct UnsupportedChatShellExecutor: ChatShellExecuting {
  public init() {}
  public var isSupported: Bool { false }

  public func execute(command: String, directory: String?, timeout: Int) async throws -> JSONValue {
    throw CLIFailure(
      code: "prerequisite",
      message:
        "Local OS shell commands are available on macOS only. Use Foundation 'read', 'mutate', or 'cli' actions on iOS."
    )
  }
}

public enum ChatCommandPolicy {
  private static let forbiddenExecutables: Set<String> = [
    "sudo", "su", "doas", "pkexec", "passwd", "visudo", "dscl",
  ]

  private static let interactiveTUIExecutables: Set<String> = [
    "vim", "nvim", "vi", "view", "nano", "emacs", "pico", "less", "more", "man", "htop",
  ]

  private static let simpleReadExecutables: Set<String> = [
    "ls", "pwd", "whoami", "id", "groups", "uname", "sw_vers", "arch", "hostname", "date",
    "uptime", "df", "du", "ps", "vm_stat", "lsof", "which", "whereis", "type", "true", "false",
    "echo", "printf", "cat", "nl", "head", "wc", "uniq", "cut", "tr", "paste", "column", "fold",
    "fmt", "rev", "tac", "jq", "tree", "realpath", "readlink", "dirname", "basename", "diff",
    "cmp", "comm", "stat", "file", "shasum", "sha256sum", "sha1sum", "md5", "xxd", "hexdump",
    "od", "strings", "otool", "nm", "size", "pagestuff", "printenv", "grep", "egrep", "fgrep",
    "rg", "ag",
  ]

  private static let destructiveExecutables: [String: String] = [
    "rm": "Deletes files or directories.",
    "rmdir": "Removes directories.",
    "unlink": "Deletes a file.",
    "shred": "Overwrites and deletes files.",
    "mv": "Moves or renames files on disk.",
    "cp": "Copies or overwrites files on disk.",
    "ditto": "Copies or overwrites files or bundles.",
    "rsync": "Synchronizes or overwrites files.",
    "mkdir": "Creates directories on disk.",
    "touch": "Creates or updates files on disk.",
    "ln": "Creates filesystem links.",
    "chmod": "Changes file permissions.",
    "chown": "Changes file ownership.",
    "chgrp": "Changes file group ownership.",
    "xattr": "Modifies extended file attributes.",
    "kill": "Terminates a running process.",
    "killall": "Terminates running processes by name.",
    "pkill": "Terminates matching running processes.",
    "dd": "Writes raw blocks.",
    "tee": "Writes command output to files.",
    "truncate": "Truncates or resizes files.",
    "mkfs": "Formats a filesystem.",
    "diskutil": "Operates on system disks or volumes.",
    "launchctl": "Modifies launchd services.",
    "systemctl": "Modifies systemd services.",
    "reboot": "Reboots the computer.",
    "shutdown": "Shuts down the computer.",
    "halt": "Halts the computer.",
  ]

  public static func classifyShell(command: String) throws -> ChatCommandRisk {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw CLIFailure.invalid("Provide a nonempty shell command.")
    }
    guard trimmed.utf8.count <= 16_384, !trimmed.contains("\0") else {
      throw CLIFailure.invalid("Shell command must be bounded UTF-8 (up to 16 KiB) without NUL.")
    }

    let parsed = try parseShellSegments(trimmed)
    var confirmationReason: String?
    if parsed.hasCommandSubstitution {
      confirmationReason = "Uses shell command substitution ($() or backticks)."
    } else if parsed.hasFileRedirection {
      confirmationReason = "Redirects or writes output to a file."
    }
    if parsed.segments.isEmpty {
      throw CLIFailure.invalid("Provide a nonempty shell command.")
    }

    for segment in parsed.segments {
      let risk = classifySegment(segment)
      switch risk {
      case .forbidden:
        return risk
      case .requiresConfirmation(let reason):
        if confirmationReason == nil { confirmationReason = reason }
      case .nonDestructive:
        break
      }
    }

    if let confirmationReason {
      return .requiresConfirmation(confirmationReason)
    }
    return .nonDestructive
  }

  public static func classifyMutation(_ mutation: Mutation) -> ChatCommandRisk {
    switch mutation.kind {
    case .fileDelete:
      return .requiresConfirmation("Deletes a Foundation file and its stored content.")
    case .runtimeReset:
      return .requiresConfirmation(
        "Cancels active runtime work/sessions and resets the target agent runtime.")
    case .nativeRestart:
      return .requiresConfirmation(
        "Restarts native identity and worker services on the target computer.")
    case .sessionClose:
      return .requiresConfirmation("Closes an interactive session.")
    case .assistanceRevoke:
      return .requiresConfirmation("Revokes an active assistance grant.")
    case .sharingRevoke:
      return .requiresConfirmation("Revokes delegate terminal or screen sharing access.")
    case .workspaceDisable:
      return .requiresConfirmation("Disables an agent workspace binding.")
    case .taskChange:
      let changeKind = (mutation.body["kind"]?.string ?? "").lowercased()
      let status = (mutation.body["status"]?.string ?? "").lowercased()
      if ["archive", "withdraw", "cancel", "wont-do", "stop"].contains(changeKind)
        || ["cancelled", "wont-do"].contains(status)
        || mutation.body["archived"]?.boolean == true
      {
        return .requiresConfirmation("Stops, withdraws, cancels, or archives a task.")
      }
      return .nonDestructive
    case .projectChange:
      if mutation.body["archived"]?.boolean == true {
        return .requiresConfirmation("Archives a project.")
      }
      return .nonDestructive
    case .noteSet:
      let content = (mutation.body["content"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      if content.isEmpty {
        return .requiresConfirmation("Clears the shared note content.")
      }
      return .nonDestructive
    case .cliCommand:
      let args = mutation.body["arguments"]?.array?.compactMap(\.string) ?? []
      return classifyCLIWrite(arguments: args, input: mutation.body["input"])
    default:
      return .nonDestructive
    }
  }

  public static func classifyCLIWrite(arguments: [String], input: JSONValue?) -> ChatCommandRisk {
    guard let first = arguments.first else { return .nonDestructive }
    let second = arguments.count > 1 && !arguments[1].hasPrefix("-") ? arguments[1] : ""
    let pair = second.isEmpty ? first : "\(first) \(second)"
    switch pair {
    case "device revoke":
      return .requiresConfirmation("Revokes an enrolled Founder device and blocks its credentials.")
    case "agent reset":
      return .requiresConfirmation("Cancels active work/sessions and resets the agent runtime.")
    case "agent restart":
      return .requiresConfirmation("Restarts native identity and worker services on the agent.")
    case "agent recover":
      return .requiresConfirmation("Rotates and recovers agent identity credentials.")
    case "file delete":
      return .requiresConfirmation("Deletes a Foundation file.")
    case "assistance revoke", "share revoke":
      return .requiresConfirmation("Revokes an active sharing or assistance grant.")
    case "workspace disable":
      return .requiresConfirmation("Disables a workspace binding.")
    case "upgrade apply", "software rollout", "software activate":
      return .requiresConfirmation("Applies a software or upgrade change.")
    case "service install", "service uninstall":
      return .requiresConfirmation("Modifies host service registration.")
    case "task change":
      if let obj = input {
        let kind = (obj["kind"]?.string ?? "").lowercased()
        let status = (obj["status"]?.string ?? "").lowercased()
        if ["archive", "withdraw", "cancel", "wont-do", "stop"].contains(kind)
          || ["cancelled", "wont-do"].contains(status)
          || obj["archived"]?.boolean == true
        {
          return .requiresConfirmation("Stops, withdraws, cancels, or archives a task.")
        }
      }
      return .nonDestructive
    case "note set":
      if let obj = input,
        (obj["content"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return .requiresConfirmation("Clears shared note content.")
      }
      return .nonDestructive
    default:
      return .nonDestructive
    }
  }

  public static func cliAllowsAIMode(arguments: [String]) -> Bool {
    guard arguments.count >= 2 else { return false }
    let pair = "\(arguments[0]) \(arguments[1])"
    return [
      "agent mode", "agent diagnose", "agent reset", "agent repair", "agent restart",
      "local-model init", "share select", "share approve", "share revoke", "share input",
      "share release-input", "message read",
    ].contains(pair)
  }

  // MARK: - Shell Parsing & Segment Classification

  private struct ParsedShell {
    var segments: [[String]]
    var hasCommandSubstitution: Bool
    var hasFileRedirection: Bool
  }

  private static func parseShellSegments(_ command: String) throws -> ParsedShell {
    var segments: [[String]] = []
    var currentTokens: [String] = []
    var current = ""
    var inSingleQuote = false
    var inDoubleQuote = false
    var escaped = false
    var hasCommandSubstitution = false
    var hasFileRedirection = false

    let chars = Array(command)
    var index = 0

    func flushToken() {
      if !current.isEmpty {
        currentTokens.append(current)
        current = ""
      }
    }

    func flushSegment() {
      flushToken()
      if !currentTokens.isEmpty {
        segments.append(currentTokens)
        currentTokens = []
      }
    }

    while index < chars.count {
      let ch = chars[index]
      if escaped {
        current.append(ch)
        escaped = false
        index += 1
        continue
      }
      if inSingleQuote {
        if ch == "'" {
          inSingleQuote = false
        } else {
          current.append(ch)
        }
        index += 1
        continue
      }
      if inDoubleQuote {
        if ch == "\\" {
          escaped = true
        } else if ch == "\"" {
          inDoubleQuote = false
        } else if ch == "`" {
          hasCommandSubstitution = true
          current.append(ch)
        } else if ch == "$" && index + 1 < chars.count && chars[index + 1] == "(" {
          hasCommandSubstitution = true
          current.append(ch)
        } else {
          current.append(ch)
        }
        index += 1
        continue
      }

      switch ch {
      case "\\":
        escaped = true
        index += 1
      case "'":
        inSingleQuote = true
        index += 1
      case "\"":
        inDoubleQuote = true
        index += 1
      case "`":
        hasCommandSubstitution = true
        current.append(ch)
        index += 1
      case "$":
        if index + 1 < chars.count && chars[index + 1] == "(" {
          hasCommandSubstitution = true
        }
        current.append(ch)
        index += 1
      case "(", ")":
        hasCommandSubstitution = true
        flushSegment()
        index += 1
      case ";", "\n":
        flushSegment()
        index += 1
      case "|":
        if index + 1 < chars.count && chars[index + 1] == "|" {
          flushSegment()
          index += 2
        } else {
          flushSegment()
          index += 1
        }
      case "&":
        if index + 1 < chars.count && chars[index + 1] == "&" {
          flushSegment()
          index += 2
        } else if index + 1 < chars.count && chars[index + 1] == ">" {
          let rest = String(chars[(index + 2)...]).trimmingCharacters(in: .whitespaces)
          if !rest.hasPrefix("/dev/null") {
            hasFileRedirection = true
          }
          flushToken()
          index += 2
          index = skipWord(chars, from: index)
        } else {
          hasCommandSubstitution = true
          flushSegment()
          index += 1
        }
      case ">":
        // Check preceding numeric fd token (e.g. "2" in "2>&1" or "2>/dev/null")
        if current == "1" || current == "2" { current = "" } else { flushToken() }
        var next = index + 1
        if next < chars.count && (chars[next] == ">" || chars[next] == "|") {
          next += 1
        }
        if next < chars.count && chars[next] == "&" {
          next += 1
          next = skipWord(chars, from: next)
          index = next
          continue
        }
        let target = readNextWord(chars, from: next)
        if target.word != "/dev/null" {
          hasFileRedirection = true
        }
        index = target.nextIndex
      case "<":
        flushToken()
        var next = index + 1
        if next < chars.count && chars[next] == "<" { next += 1 }
        index = skipWord(chars, from: next)
      default:
        if ch.isWhitespace {
          flushToken()
        } else {
          current.append(ch)
        }
        index += 1
      }
    }

    if inSingleQuote || inDoubleQuote || escaped {
      throw CLIFailure.invalid("Shell command has an unterminated quote or trailing escape.")
    }
    flushSegment()
    return ParsedShell(
      segments: segments,
      hasCommandSubstitution: hasCommandSubstitution,
      hasFileRedirection: hasFileRedirection)
  }

  private static func skipWord(_ chars: [Character], from start: Int) -> Int {
    readNextWord(chars, from: start).nextIndex
  }

  private static func readNextWord(_ chars: [Character], from start: Int) -> (
    word: String, nextIndex: Int
  ) {
    var i = start
    while i < chars.count && chars[i].isWhitespace && chars[i] != "\n" { i += 1 }
    var word = ""
    while i < chars.count && !chars[i].isWhitespace
      && ![";", "|", "&", ">", "<", "\n"].contains(chars[i])
    {
      if chars[i] != "'" && chars[i] != "\"" { word.append(chars[i]) }
      i += 1
    }
    return (word, i)
  }

  private static func classifySegment(_ rawTokens: [String]) -> ChatCommandRisk {
    var tokens = rawTokens[...]
    while let first = tokens.first {
      if first == "env" {
        tokens = tokens.dropFirst()
        continue
      }
      if isEnvAssignment(first) {
        tokens = tokens.dropFirst()
        continue
      }
      break
    }
    guard let rawExe = tokens.first else { return .nonDestructive }
    let exe = URL(fileURLWithPath: rawExe).lastPathComponent
    let args = Array(tokens.dropFirst())

    if forbiddenExecutables.contains(exe) {
      return .forbidden("Interactive privilege escalation ('\(exe)') is not permitted in chat.")
    }
    if interactiveTUIExecutables.contains(exe) {
      return .forbidden(
        "Interactive terminal application ('\(exe)') cannot run in non-interactive chat.")
    }
    if exe == "top" && !args.contains("-l") {
      return .forbidden("Pass '-l 1' to 'top' on macOS so it exits cleanly without a TTY.")
    }
    if exe == "security" {
      let joined = args.joined(separator: " ").lowercased()
      if joined.contains("password") || joined.contains("dump-keychain")
        || joined.contains("export") || joined.contains("unlock-keychain")
      {
        return .forbidden("Keychain credential extraction is not permitted in chat.")
      }
    }
    if let reason = destructiveExecutables[exe] {
      return .requiresConfirmation(reason)
    }

    if exe == "command" {
      if args.first == "-v" || args.first == "-V" { return .nonDestructive }
      if !args.isEmpty { return classifySegment(args) }
      return .nonDestructive
    }
    if exe == "top" && args.contains("-l") { return .nonDestructive }
    if simpleReadExecutables.contains(exe) { return .nonDestructive }

    switch exe {
    case "tail":
      if args.contains(where: { $0 == "-f" || $0 == "-F" || $0 == "--follow" }) {
        return .forbidden("Streaming 'tail -f' does not terminate; omit '-f' for a bounded read.")
      }
      return .nonDestructive

    case "sort":
      return args.contains(where: { $0 == "-o" || $0 == "--output" || $0.hasPrefix("-o") })
        ? .requiresConfirmation("Writes sorted output to a file.") : .nonDestructive

    case "sed":
      return args.contains(where: {
        $0 == "-i" || $0 == "--in-place" || ($0.hasPrefix("-i") && $0.count > 2)
      })
        ? .requiresConfirmation("Edits files in place with 'sed -i'.") : .nonDestructive

    case "awk":
      let joined = args.joined(separator: " ")
      return (joined.contains("system(") || joined.contains(">"))
        ? .requiresConfirmation("Awk script invokes external commands or file output.")
        : .nonDestructive

    case "find", "fd", "mdfind":
      let mutatingFlags: Set<String> = [
        "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls",
      ]
      if exe == "find" && args.contains(where: { mutatingFlags.contains($0) }) {
        return .requiresConfirmation("'find' deletes files or executes subcommands.")
      }
      if exe == "fd" && args.contains(where: { ["-x", "--exec", "-X", "--exec-batch"].contains($0) })
      {
        return .requiresConfirmation("'fd' executes subcommands on matches.")
      }
      return .nonDestructive

    case "sysctl":
      return args.contains(where: { $0 == "-w" || (!$0.hasPrefix("-") && $0.contains("=")) })
        ? .requiresConfirmation("Modifies kernel sysctl parameters.") : .nonDestructive

    case "defaults":
      guard let sub = args.first else { return .nonDestructive }
      return ["read", "read-type", "domains", "find", "help"].contains(sub)
        ? .nonDestructive
        : .requiresConfirmation("Modifies macOS user defaults.")

    case "plutil":
      return args.allSatisfy({ $0 == "-p" || $0 == "-lint" || !$0.hasPrefix("-") })
        && (args.contains("-p") || args.contains("-lint"))
        ? .nonDestructive
        : .requiresConfirmation("Modifies or converts a property list file.")

    case "codesign":
      let mutating = args.contains(where: {
        ["-s", "--sign", "--remove-signature", "--force", "-f"].contains($0)
      })
      return mutating
        ? .requiresConfirmation("Signs or modifies a code signature.") : .nonDestructive

    case "lipo":
      let readOnly = args.contains(where: {
        ["-info", "-archs", "-detailed_info", "-verify_arch"].contains($0)
      }) && !args.contains("-output") && !args.contains("-o")
      return readOnly
        ? .nonDestructive : .requiresConfirmation("Creates or modifies a Mach-O binary.")

    case "openssl":
      guard let sub = args.first else { return .nonDestructive }
      let writesOut = args.contains("-out") || args.contains("-keyout")
      return (!writesOut && ["version", "dgst", "x509", "verify", "s_client"].contains(sub))
        ? .nonDestructive : .requiresConfirmation("Generates or writes cryptographic material.")

    case "git":
      return classifyGit(args)

    case "gh":
      return classifyGH(args)

    case "curl":
      return classifyCurl(args)

    case "gcloud":
      return classifyGcloud(args)

    case "go":
      guard let sub = args.first else { return .nonDestructive }
      if ["--help", "-h", "help", "version", "env", "list", "doc", "vet"].contains(sub) {
        return .nonDestructive
      }
      return .requiresConfirmation("Runs 'go \(sub)' build/test/install command.")

    case "swift":
      guard let sub = args.first else { return .nonDestructive }
      if ["--version", "-version", "--help", "-h", "help"].contains(sub) { return .nonDestructive }
      if sub == "package", let pkgSub = args.dropFirst().first,
        ["describe", "dump-package", "show-dependencies"].contains(pkgSub)
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Runs 'swift \(sub)' command.")

    case "xcodebuild":
      if args.allSatisfy({ ["-version", "-showsdks", "-list", "-help", "-usage"].contains($0) })
        && !args.isEmpty
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Runs an xcodebuild build, test, or archive action.")

    case "xcrun":
      guard let sub = args.first else { return .nonDestructive }
      if ["--find", "-f", "--show-sdk-path", "--show-sdk-version", "--version", "--help"].contains(
        sub)
      {
        return .nonDestructive
      }
      if sub == "simctl", args.dropFirst().first == "list" {
        return .nonDestructive
      }
      return .requiresConfirmation("Runs 'xcrun \(sub)' command.")

    case "node", "python", "python3", "ruby", "java", "javac", "rustc", "cargo", "npm", "pnpm",
      "yarn", "pip", "pip3", "brew":
      if args.count == 1 && ["--version", "-V", "-v", "version", "--help", "-h"].contains(args[0]) {
        return .nonDestructive
      }
      if exe == "brew", let sub = args.first,
        ["list", "ls", "info", "leaves", "config", "doctor", "search", "deps", "outdated"]
          .contains(sub)
      {
        return .nonDestructive
      }
      if ["npm", "pnpm", "yarn"].contains(exe), let sub = args.first,
        ["list", "ls", "view", "info", "outdated", "why"].contains(sub)
      {
        return .nonDestructive
      }
      if ["pip", "pip3"].contains(exe), let sub = args.first,
        ["list", "show", "freeze", "check"].contains(sub)
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Executes '\(exe)' script or package manager command.")

    case "agent-cli":
      var cleaned: [String] = []
      var i = 0
      while i < args.count {
        let tok = args[i]
        if ["--config", "--operation-id", "--expected-rev", "--timeout"].contains(tok) {
          i += 2
          continue
        }
        if tok.hasPrefix("--config=") || tok.hasPrefix("--operation-id=")
          || tok.hasPrefix("--expected-rev=") || tok.hasPrefix("--timeout=")
          || tok == "--json" || tok == "--non-interactive"
        {
          i += 1
          continue
        }
        cleaned.append(tok)
        i += 1
      }
      if (try? DirectCLICommand.classify(arguments: cleaned, hasInput: false)) == .read {
        return .nonDestructive
      }
      return .requiresConfirmation("Executes state-changing 'agent-cli' command.")

    default:
      return .requiresConfirmation("Executes external command '\(exe)'.")
    }
  }

  private static func isEnvAssignment(_ token: String) -> Bool {
    guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
    let name = token[..<eq]
    guard let first = name.first, first.isLetter || first == "_" else { return false }
    return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
  }

  private static func classifyGit(_ args: [String]) -> ChatCommandRisk {
    var i = 0
    while i < args.count {
      let tok = args[i]
      if ["-C", "-c", "--git-dir", "--work-tree", "--namespace"].contains(tok) {
        i += 2
        continue
      }
      if tok.hasPrefix("-C") && tok.count > 2 {
        i += 1
        continue
      }
      if tok.hasPrefix("--git-dir=") || tok.hasPrefix("--work-tree=")
        || tok.hasPrefix("--namespace=") || ["--no-pager", "-P", "--paginate", "--bare"].contains(tok)
      {
        i += 1
        continue
      }
      if ["--version", "-v", "--help", "-h"].contains(tok) {
        return .nonDestructive
      }
      break
    }
    guard i < args.count else { return .nonDestructive }
    let sub = args[i]
    let rest = Array(args[(i + 1)...])
    if rest.contains("--help") || rest.contains("-h") { return .nonDestructive }

    let readSubcommands: Set<String> = [
      "status", "log", "diff", "show", "rev-parse", "ls-remote", "ls-files", "ls-tree",
      "cat-file", "describe", "shortlog", "blame", "grep", "for-each-ref", "merge-base",
      "rev-list", "check-ignore", "check-attr", "name-rev", "verify-commit", "verify-tag",
      "count-objects", "fsck", "whatchanged", "cherry", "range-diff", "help", "version",
    ]
    if readSubcommands.contains(sub) { return .nonDestructive }

    switch sub {
    case "branch":
      let mutating: Set<String> = [
        "-d", "-D", "--delete", "-m", "-M", "--move", "-c", "-C", "--copy",
        "-u", "--set-upstream-to", "--unset-upstream", "--edit-description", "-f", "--force",
      ]
      if rest.contains(where: { mutating.contains($0) || $0.hasPrefix("--set-upstream-to=") }) {
        return .requiresConfirmation("Deletes, renames, or modifies a Git branch.")
      }
      if rest.isEmpty
        || rest.contains(where: {
          ["-a", "--all", "-r", "--remotes", "-v", "-vv", "--verbose", "-l", "--list",
            "--show-current", "--contains", "--no-contains", "--merged", "--no-merged",
          ].contains($0)
        })
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Creates or modifies a Git branch.")

    case "tag":
      if rest.isEmpty
        || rest.contains(where: {
          ["-l", "--list", "-v", "--verify", "--contains", "--no-contains", "--points-at"]
            .contains($0)
        })
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Creates or deletes a Git tag.")

    case "remote":
      if rest.isEmpty
        || ["-v", "--verbose"].contains(rest.first ?? "")
        || ["show", "get-url"].contains(rest.first ?? "")
      {
        return .nonDestructive
      }
      return .requiresConfirmation("Modifies Git remote configuration.")

    case "stash":
      if ["list", "show"].contains(rest.first ?? "") { return .nonDestructive }
      return .requiresConfirmation("Modifies the Git stash or working tree.")

    case "worktree":
      if rest.first == "list" { return .nonDestructive }
      return .requiresConfirmation("Modifies Git worktrees.")

    case "submodule":
      if rest.isEmpty || ["status", "summary"].contains(rest.first ?? "") {
        return .nonDestructive
      }
      return .requiresConfirmation("Modifies Git submodules.")

    case "reflog":
      if rest.isEmpty || rest.first == "show" { return .nonDestructive }
      return .requiresConfirmation("Modifies Git reflog entries.")

    case "config":
      let readFlags: Set<String> = [
        "-l", "--list", "--get", "--get-all", "--get-regexp", "--get-urlmatch",
      ]
      if rest.contains(where: { readFlags.contains($0) }) { return .nonDestructive }
      return .requiresConfirmation("Modifies Git configuration.")

    default:
      return .requiresConfirmation("Executes mutating Git command 'git \(sub)'.")
    }
  }

  private static func classifyGH(_ args: [String]) -> ChatCommandRisk {
    if args.isEmpty || args.contains("--help") || args.contains("-h")
      || ["--version", "version", "status"].contains(args.first ?? "")
    {
      return .nonDestructive
    }
    var filtered: [String] = []
    var i = 0
    while i < args.count {
      if ["-R", "--repo", "--hostname"].contains(args[i]) {
        i += 2
        continue
      }
      if args[i].hasPrefix("--repo=") || args[i].hasPrefix("--hostname=") {
        i += 1
        continue
      }
      filtered.append(args[i])
      i += 1
    }
    guard let group = filtered.first else { return .nonDestructive }
    let rest = Array(filtered.dropFirst())
    let sub = rest.first ?? ""

    if group == "auth" && sub == "status" { return .nonDestructive }
    if group == "search" { return .nonDestructive }
    if [
      "repo", "pr", "issue", "run", "release", "workflow", "gist", "label", "ruleset",
    ].contains(group),
      ["list", "view", "status", "checks", "diff", "check"].contains(sub)
    {
      return .nonDestructive
    }
    if group == "api" {
      var method = "GET"
      var idx = 0
      while idx < rest.count {
        let tok = rest[idx]
        if (tok == "-X" || tok == "--method"), idx + 1 < rest.count {
          method = rest[idx + 1].uppercased()
          idx += 2
          continue
        }
        if tok.hasPrefix("-X") && tok.count > 2 {
          method = String(tok.dropFirst(2)).uppercased()
          idx += 1
          continue
        }
        if tok.hasPrefix("--method=") {
          method = String(tok.dropFirst("--method=".count)).uppercased()
          idx += 1
          continue
        }
        if ["-f", "-F", "--field", "--raw-field", "--input"].contains(tok)
          || tok.hasPrefix("--field=") || tok.hasPrefix("--raw-field=") || tok.hasPrefix("--input=")
        {
          return .requiresConfirmation("Sends request body fields via 'gh api' (mutating request).")
        }
        idx += 1
      }
      if method == "GET" || method == "HEAD" { return .nonDestructive }
      return .requiresConfirmation("Executes 'gh api' with HTTP \(method).")
    }
    return .requiresConfirmation("Executes mutating GitHub CLI command 'gh \(group) \(sub)'.")
  }

  private static func classifyCurl(_ args: [String]) -> ChatCommandRisk {
    if args.contains("--help") || args.contains("-h") || args.contains("--version")
      || args.contains("-V")
    {
      return .nonDestructive
    }
    var method = "GET"
    var i = 0
    while i < args.count {
      let tok = args[i]
      if (tok == "-X" || tok == "--request"), i + 1 < args.count {
        method = args[i + 1].uppercased()
        i += 2
        continue
      }
      if tok.hasPrefix("-X") && tok.count > 2 {
        method = String(tok.dropFirst(2)).uppercased()
        i += 1
        continue
      }
      if tok.hasPrefix("--request=") {
        method = String(tok.dropFirst("--request=".count)).uppercased()
        i += 1
        continue
      }
      let writeOrBodyFlags: Set<String> = [
        "-d", "--data", "--data-raw", "--data-binary", "--data-ascii", "--data-urlencode",
        "--json", "-F", "--form", "--form-string", "-T", "--upload-file",
        "-o", "-O", "--output", "--remote-name-all", "-K", "--config",
      ]
      if writeOrBodyFlags.contains(tok)
        || writeOrBodyFlags.contains(where: { $0.hasPrefix("--") && tok.hasPrefix($0 + "=") })
      {
        return .requiresConfirmation("'curl' sends request data or writes files to disk.")
      }
      i += 1
    }
    if method == "GET" || method == "HEAD" { return .nonDestructive }
    return .requiresConfirmation("Executes 'curl' with HTTP \(method).")
  }

  private static func classifyGcloud(_ args: [String]) -> ChatCommandRisk {
    if args.contains("--help") || args.contains("-h") || args.contains("--version") {
      return .nonDestructive
    }
    let nonFlag = args.filter { !$0.hasPrefix("-") }
    guard let lastVerb = nonFlag.first(where: {
      ["list", "describe", "info", "version", "get-value"].contains($0)
    }) ?? nonFlag.last else {
      return .nonDestructive
    }
    if ["list", "describe", "info", "version", "get-value"].contains(lastVerb)
      && !nonFlag.contains(where: {
        ["create", "delete", "update", "reset", "stop", "start", "ssh", "scp", "deploy", "set"]
          .contains($0)
      })
    {
      return .nonDestructive
    }
    return .requiresConfirmation("Executes mutating Google Cloud command.")
  }
}

extension DirectCLICommand {
  public static func equivalentReadQuery(arguments: [String]) -> ReadQuery? {
    guard (try? classify(arguments: arguments, hasInput: false)) == .read else { return nil }
    guard let first = arguments.first else { return nil }
    if first == "--version" { return ReadQuery(.version) }
    if first == "help" { return ReadQuery(.help) }
    if first == "status" { return ReadQuery(.status) }
    if first == "doctor" { return ReadQuery(.doctor) }

    func flagValue(_ name: String, in slice: ArraySlice<String>) -> String? {
      var idx = slice.startIndex
      while idx < slice.endIndex {
        let tok = slice[idx]
        if tok == name {
          let next = slice.index(after: idx)
          if next < slice.endIndex { return slice[next] }
        } else if tok.hasPrefix(name + "=") {
          return String(tok.dropFirst(name.count + 1))
        }
        idx = slice.index(after: idx)
      }
      return nil
    }

    if first == "watch" && arguments.contains("--once") {
      let limit = flagValue("--limit", in: arguments.dropFirst()).flatMap(Int.init) ?? 50
      return ReadQuery(.events, limit: limit)
    }

    let second = arguments.count > 1 && !arguments[1].hasPrefix("-") ? arguments[1] : ""
    let pair = second.isEmpty ? first : "\(first) \(second)"
    let rest = arguments.dropFirst(second.isEmpty ? 1 : 2)
    let target = rest.first(where: { !$0.hasPrefix("-") }) ?? ""
    let limit = flagValue("--limit", in: rest).flatMap(Int.init) ?? 50
    let cursor = flagValue("--cursor", in: rest) ?? ""

    switch pair {
    case "agent identity": return ReadQuery(.identity)
    case "agent list": return ReadQuery(.agents)
    case "agent show": return target.isEmpty ? nil : ReadQuery(.agent, id: target)
    case "agent diagnose": return target.isEmpty ? nil : ReadQuery(.diagnostics, id: target)
    case "agent operation": return target.isEmpty ? nil : ReadQuery(.operation, id: target)
    case "agent environment": return target.isEmpty ? nil : ReadQuery(.environment, id: target)
    case "agent model-options": return target.isEmpty ? nil : ReadQuery(.modelOptions, id: target)
    case "project list":
      return ReadQuery(.projects, archived: rest.contains("--include-archived"))
    case "project show": return target.isEmpty ? nil : ReadQuery(.project, id: target)
    case "device list": return ReadQuery(.devices)
    case "task list":
      return ReadQuery(
        .tasks,
        project: flagValue("--project", in: rest) ?? "",
        assignee: flagValue("--assignee", in: rest) ?? "",
        status: flagValue("--status", in: rest) ?? "",
        cursor: cursor,
        archived: rest.contains("--include-archived"),
        limit: limit)
    case "task show": return target.isEmpty ? nil : ReadQuery(.task, id: target)
    case "task history": return target.isEmpty ? nil : ReadQuery(.taskHistory, id: target)
    case "task runs": return target.isEmpty ? nil : ReadQuery(.runs, id: target)
    case "task run": return target.isEmpty ? nil : ReadQuery(.run, id: target)
    case "discussion list":
      return target.isEmpty ? nil : ReadQuery(.discussion, id: target, cursor: cursor, limit: limit)
    case "discussion show": return target.isEmpty ? nil : ReadQuery(.entry, id: target)
    case "mention list": return ReadQuery(.mentions, cursor: cursor, limit: limit)
    case "message inbox":
      return ReadQuery(
        .inbox, cursor: cursor, urgent: rest.contains("--urgent"), limit: limit)
    case "message list":
      return ReadQuery(
        .messageHistory,
        cursor: cursor,
        urgent: rest.contains("--urgent"),
        folder: flagValue("--folder", in: rest) ?? "received",
        state: flagValue("--state", in: rest) ?? "all",
        peer: flagValue("--peer", in: rest) ?? "",
        limit: limit)
    case "message show": return target.isEmpty ? nil : ReadQuery(.message, id: target)
    case "message thread": return target.isEmpty ? nil : ReadQuery(.thread, id: target)
    case "message thread-page":
      return target.isEmpty ? nil : ReadQuery(.threadPage, id: target, cursor: cursor, limit: limit)
    case "message diagnose":
      return target.isEmpty ? nil : ReadQuery(.messageDiagnostics, id: target)
    case "note show":
      let scope = flagValue("--scope", in: rest) ?? "company"
      return ReadQuery(.note, id: target, scope: scope)
    case "note history":
      let scope = flagValue("--scope", in: rest) ?? "company"
      return ReadQuery(.noteHistory, id: target, scope: scope)
    case "note context":
      return ReadQuery(.noteContext, project: flagValue("--project", in: rest) ?? "")
    case "knowledge list": return ReadQuery(.knowledge)
    case "knowledge show": return target.isEmpty ? nil : ReadQuery(.knowledgeItem, id: target)
    case "knowledge history":
      return target.isEmpty ? nil : ReadQuery(.knowledgeHistory, id: target)
    case "file list": return ReadQuery(.files, cursor: cursor, limit: limit)
    case "file show": return target.isEmpty ? nil : ReadQuery(.file, id: target)
    case "publication list":
      return ReadQuery(
        .publications,
        scope: flagValue("--scope", in: rest) ?? "",
        project: flagValue("--project", in: rest) ?? "",
        cursor: cursor,
        limit: limit,
        publicationKind: flagValue("--kind", in: rest))
    case "publication show": return target.isEmpty ? nil : ReadQuery(.publication, id: target)
    case "publication versions":
      return target.isEmpty
        ? nil : ReadQuery(.publicationVersions, id: target, cursor: cursor, limit: limit)
    case "publication version":
      return target.isEmpty ? nil : ReadQuery(.publicationVersion, id: target)
    case "session list": return ReadQuery(.sessions)
    case "session show": return target.isEmpty ? nil : ReadQuery(.session, id: target)
    case "assistance list": return ReadQuery(.grants)
    case "assistance show": return target.isEmpty ? nil : ReadQuery(.grant, id: target)
    case "assistance status":
      return target.isEmpty ? nil : ReadQuery(.assistanceStatus, id: target)
    case "share show": return target.isEmpty ? nil : ReadQuery(.sharing, id: target)
    case "share sessions": return ReadQuery(.sharingSessions)
    case "share status": return target.isEmpty ? nil : ReadQuery(.sharingStatus, id: target)
    case "guide list": return ReadQuery(.guides)
    case "guide show": return target.isEmpty ? nil : ReadQuery(.guide, id: target)
    case "config show": return ReadQuery(.configuration)
    case "work status": return ReadQuery(.work)
    default: return nil
    }
  }
}

#if os(macOS)
  public struct LocalShellRunner: ChatShellExecuting {
    public init() {}
    public var isSupported: Bool { true }

    public func execute(command: String, directory: String?, timeout: Int = 60) async throws
      -> JSONValue
    {
      let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed.utf8.count <= 16_384, !trimmed.contains("\0") else {
        throw CLIFailure.invalid("Provide a valid bounded shell command.")
      }
      let resolvedDir = try resolveWorkingDirectory(directory)
      let boundedTimeout = min(max(timeout, 1), 180)
      let taskRunner = BoundedShellSubprocess(
        command: trimmed, directory: resolvedDir, timeout: boundedTimeout)
      let result = try await withTaskCancellationHandler {
        try await Task.detached(priority: .userInitiated) { try taskRunner.run() }.value
      } onCancel: {
        taskRunner.stop(CLIFailure(code: "cancelled", message: "Shell command was stopped."))
      }
      return ChatRedactor.sanitize(
        .object([
          "command": .string(trimmed),
          "directory": .string(resolvedDir.path),
          "exit_status": .integer(Int64(result.exitStatus)),
          "stdout": .string(result.stdout),
          "stderr": .string(result.stderr),
        ]))
    }

    private func resolveWorkingDirectory(_ raw: String?) throws -> URL {
      let home = FileManager.default.homeDirectoryForCurrentUser
      guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return home
      }
      guard !raw.contains("\0") else {
        throw CLIFailure.invalid("Directory path must not contain NUL.")
      }
      let expanded = (raw as NSString).expandingTildeInPath
      let url =
        expanded.hasPrefix("/")
        ? URL(fileURLWithPath: expanded, isDirectory: true)
        : home.appendingPathComponent(expanded, isDirectory: true)
      var isDir: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue
      else {
        throw CLIFailure(code: "not-found", message: "Directory '\(url.path)' does not exist.")
      }
      return url.standardizedFileURL
    }
  }

  private struct ShellSubprocessResult: Sendable {
    let exitStatus: Int32
    let stdout: String
    let stderr: String
  }

  private final class BoundedShellSubprocess: @unchecked Sendable {
    private let lock = NSLock()
    private let command: String
    private let directory: URL
    private let timeout: Int
    private var process: Process?
    private var finished = false
    private var failure: CLIFailure?
    private var stdoutData = Data()
    private var stderrData = Data()
    private var stdoutTruncated = 0
    private var stderrTruncated = 0
    private static let maxStdout = 131_072
    private static let maxStderr = 65_536

    init(command: String, directory: URL, timeout: Int) {
      self.command = command
      self.directory = directory
      self.timeout = timeout
    }

    func run() throws -> ShellSubprocessResult {
      let child = Process()
      let outPipe = Pipe()
      let errPipe = Pipe()
      let inPipe = Pipe()
      child.executableURL = URL(fileURLWithPath: "/bin/zsh")
      child.arguments = ["-c", command]
      child.currentDirectoryURL = directory
      child.environment = Self.buildEnvironment()
      child.standardOutput = outPipe
      child.standardError = errPipe
      child.standardInput = inPipe
      try? inPipe.fileHandleForWriting.close()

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
          message: "Could not launch shell process: \(error.localizedDescription)")
      }
      lock.unlock()

      let group = DispatchGroup()
      for (handle, isErr) in [
        (outPipe.fileHandleForReading, false), (errPipe.fileHandleForReading, true),
      ] {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
          defer { group.leave() }
          while let chunk = try? handle.read(upToCount: 8192), !chunk.isEmpty {
            self.append(chunk, isErr: isErr)
          }
          try? handle.close()
        }
      }

      DispatchQueue.global().asyncAfter(deadline: .now() + Double(timeout)) { [weak self] in
        self?.stop(
          CLIFailure(
            code: "unavailable",
            message: "Shell command timed out after \(self?.timeout ?? 60)s.",
            retryable: false))
      }

      child.waitUntilExit()
      group.wait()

      lock.lock()
      finished = true
      let failed = failure
      var stdoutText = String(decoding: stdoutData, as: UTF8.self)
      var stderrText = String(decoding: stderrData, as: UTF8.self)
      let outExtra = stdoutTruncated
      let errExtra = stderrTruncated
      lock.unlock()

      if let failed { throw failed }
      if outExtra > 0 {
        stdoutText += "\n...[truncated \(outExtra) additional stdout bytes]"
      }
      if errExtra > 0 {
        stderrText += "\n...[truncated \(errExtra) additional stderr bytes]"
      }
      let status = child.terminationReason == .exit ? child.terminationStatus : 130
      return ShellSubprocessResult(exitStatus: status, stdout: stdoutText, stderr: stderrText)
    }

    private func append(_ chunk: Data, isErr: Bool) {
      lock.lock()
      defer { lock.unlock() }
      if isErr {
        let remaining = Self.maxStderr - stderrData.count
        if remaining > 0 {
          stderrData.append(chunk.prefix(remaining))
          if chunk.count > remaining { stderrTruncated += chunk.count - remaining }
        } else {
          stderrTruncated += chunk.count
        }
      } else {
        let remaining = Self.maxStdout - stdoutData.count
        if remaining > 0 {
          stdoutData.append(chunk.prefix(remaining))
          if chunk.count > remaining { stdoutTruncated += chunk.count - remaining }
        } else {
          stdoutTruncated += chunk.count
        }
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

    private static func buildEnvironment() -> [String: String] {
      var env = ProcessInfo.processInfo.environment
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let standardDirs = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
        "\(home)/.local/bin", "\(home)/go/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
      ]
      let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
      var merged: [String] = []
      for dir in existing + standardDirs where !dir.isEmpty && !merged.contains(dir) {
        merged.append(dir)
      }
      env["PATH"] = merged.joined(separator: ":")
      env["GIT_TERMINAL_PROMPT"] = "0"
      env["GH_PROMPT_DISABLED"] = "1"
      env["GH_PAGER"] = "cat"
      env["PAGER"] = "cat"
      env["NONINTERACTIVE"] = "1"
      env["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
      return env
    }
  }
#endif
