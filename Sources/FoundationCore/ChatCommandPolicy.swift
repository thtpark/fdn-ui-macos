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
    id: String = "confirm_"
      + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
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

  private static let alwaysDestructiveExecutables: [String: String] = [
    "rm": "Permanently deletes files or directories.",
    "unlink": "Permanently deletes a file.",
    "shred": "Overwrites and permanently deletes files.",
    "srm": "Securely overwrites and deletes files.",
    "truncate": "Truncates file contents irreversibly.",
    "mkfs": "Formats a filesystem.",
    "newfs": "Formats a filesystem.",
    "killall": "Terminates running processes by name.",
    "pkill": "Terminates matching running processes.",
    "reboot": "Reboots the computer.",
    "shutdown": "Shuts down the computer.",
    "halt": "Halts the computer.",
  ]

  public static func classifyShell(command: String, directory: String? = nil) throws
    -> ChatCommandRisk
  {
    try classifyShellInternal(
      command: command,
      baseDirectory: resolveInitialDirectory(directory),
      depth: 0)
  }

  private static func resolveInitialDirectory(_ raw: String?) -> URL? {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return home
    }
    guard !raw.contains("\0") else { return nil }
    let expanded = (raw as NSString).expandingTildeInPath
    if expanded.hasPrefix("/") {
      return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }
    return home.appendingPathComponent(expanded, isDirectory: true).standardizedFileURL
  }

  private static func classifyShellInternal(
    command: String, baseDirectory: URL?, depth: Int
  ) throws -> ChatCommandRisk {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw CLIFailure.invalid("Provide a nonempty shell command.")
    }
    guard trimmed.utf8.count <= 16_384, !trimmed.contains("\0") else {
      throw CLIFailure.invalid("Shell command must be bounded UTF-8 (up to 16 KiB) without NUL.")
    }
    if depth > 8 {
      return .requiresConfirmation("Uses deeply nested shell command substitution.")
    }

    let parsed = try parseShellSegments(trimmed)
    if parsed.segments.isEmpty && parsed.substitutions.isEmpty && parsed.truncatingRedirects.isEmpty
    {
      throw CLIFailure.invalid("Provide a nonempty shell command.")
    }

    var confirmationReason: String?

    for sub in parsed.substitutions {
      let subTrimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
      if subTrimmed.isEmpty { continue }
      let subRisk = try classifyShellInternal(
        command: subTrimmed, baseDirectory: baseDirectory, depth: depth + 1)
      switch subRisk {
      case .forbidden:
        return subRisk
      case .requiresConfirmation(let reason):
        if confirmationReason == nil { confirmationReason = reason }
      case .nonDestructive:
        break
      }
    }

    var currentDir = baseDirectory
    for segment in parsed.segments {
      for redir in segment.truncatingRedirects {
        if redir.forceClobber
          || wouldOverwriteExistingFile(
            rawPath: redir.target, isDynamic: redir.isDynamic, baseDirectory: currentDir)
        {
          if confirmationReason == nil {
            confirmationReason =
              "Overwrites existing file '\(redir.target.isEmpty ? "target" : redir.target)' via shell redirection."
          }
        }
      }

      let risk = try classifySegment(
        segment.tokens, baseDirectory: currentDir, depth: depth)
      switch risk {
      case .forbidden:
        return risk
      case .requiresConfirmation(let reason):
        if confirmationReason == nil { confirmationReason = reason }
      case .nonDestructive:
        break
      }

      updateWorkingDirectory(&currentDir, for: segment.tokens)
    }

    if let confirmationReason {
      return .requiresConfirmation(confirmationReason)
    }
    return .nonDestructive
  }

  public static func classifyMutation(_ mutation: Mutation) -> ChatCommandRisk {
    switch mutation.kind {
    case .fileDelete:
      return .requiresConfirmation("Permanently deletes a Foundation file and its stored content.")
    case .runtimeReset:
      return .requiresConfirmation(
        "Cancels active runtime work/sessions and resets the target agent runtime.")
    case .usageReset:
      return .requiresConfirmation(
        "Resets the target agent's displayed active credit usage counter to 0.")
    case .nativeRestart:
      return .requiresConfirmation(
        "Restarts native identity and worker services on the target computer.")
    case .projectDelegate:
      return .requiresConfirmation(
        ProjectDelegation.Role(input: mutation.body).warning(revoke: mutation.body["revoke"]?.boolean == true))
    case .deviceRegister, .deviceRevoke, .retentionPrune:
      return .requiresConfirmation("Inspect this operation in the Founder controls.")
    case .messageSend where mutation.body["kind"]?.string == "request":
      return .requiresConfirmation("Sends an operational request to the selected recipient.")
    case .taskChange:
      let changeKind = (mutation.body["kind"]?.string ?? "").lowercased()
      if changeKind == "coordinate" {
        return .requiresConfirmation(
          "Changing prerequisites resets clarity and readiness decisions.")
      }
      if TaskRecovery.Action(rawValue: changeKind) != nil {
        return .requiresConfirmation("Review the task policy and recovery evidence first.")
      }
      let status = (mutation.body["status"]?.string ?? "").lowercased()
      if changeKind == "verification-policy" {
        return .requiresConfirmation("Changes verification and invalidates task approval.")
      }
      if ["archive", "cancel", "wont-do"].contains(changeKind)
        || ["cancelled", "wont-do"].contains(status)
        || mutation.body["archived"]?.boolean == true
      {
        return .requiresConfirmation(
          "Permanently closes or archives a task (cannot be reopened or unarchived).")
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
    case "project delegate":
      return .requiresConfirmation(
        ProjectDelegation.Role(input: input ?? .null).warning(revoke: input?["revoke"]?.boolean == true))
    case "device register":
      return .requiresConfirmation(
        "Review the signed public request before adding a Founder computer.")
    case "device revoke":
      return .requiresConfirmation(
        "Permanently revokes an enrolled Founder device and blocks its credentials.")
    case "retention prune":
      return .requiresConfirmation("Review the retention policy and affected records first.")
    case "agent reset":
      return .requiresConfirmation("Cancels active work/sessions and resets the agent runtime.")
    case "agent usage-reset":
      return .requiresConfirmation("Resets the agent's active credit usage counter to 0.")
    case "agent restart":
      return .requiresConfirmation("Restarts native identity and worker services on the agent.")
    case "agent recover":
      return .requiresConfirmation(
        "Rotates agent identity credentials and permanently retires the prior generation.")
    case "file delete":
      return .requiresConfirmation("Permanently deletes a Foundation file.")
    case "upgrade apply", "software rollout", "software activate":
      return .requiresConfirmation(
        "Applies a Foundation software or schema upgrade that cannot be downgraded.")
    case "message send" where input?["kind"]?.string == "request":
      return .requiresConfirmation("Sends an operational request to the selected recipient.")
    case "task change":
      if let obj = input {
        let kind = (obj["kind"]?.string ?? "").lowercased()
        if kind == "coordinate" {
          return .requiresConfirmation(
            "Changing prerequisites resets clarity and readiness decisions.")
        }
        if TaskRecovery.Action(rawValue: kind) != nil {
          return .requiresConfirmation("Review the task policy and recovery evidence first.")
        }
        let status = (obj["status"]?.string ?? "").lowercased()
        if kind == "verification-policy" {
          return .requiresConfirmation("Changes verification and invalidates task approval.")
        }
        if ["archive", "cancel", "wont-do"].contains(kind)
          || ["cancelled", "wont-do"].contains(status)
          || obj["archived"]?.boolean == true
        {
          return .requiresConfirmation(
            "Permanently closes or archives a task (cannot be reopened or unarchived).")
        }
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
      "agent request-sign-in", "agent usage-reset", "agent usage-report", "local-model init",
      "share request", "share select", "share approve",
      "share revoke",
      "share input", "share release-input", "message read",
    ].contains(pair)
  }

  // MARK: - Shell Parsing & Segment Classification

  private struct RedirectTarget {
    var target: String
    var forceClobber: Bool
    var isDynamic: Bool
  }

  private struct ParsedSegment {
    var tokens: [String]
    var truncatingRedirects: [RedirectTarget]
    var appendRedirects: [RedirectTarget] = []
  }

  private struct ParsedShell {
    var segments: [ParsedSegment]
    var substitutions: [String]
    var truncatingRedirects: [RedirectTarget] {
      segments.flatMap(\.truncatingRedirects)
    }
    var appendRedirects: [RedirectTarget] {
      segments.flatMap(\.appendRedirects)
    }
  }

  private static func parseShellSegments(_ command: String) throws -> ParsedShell {
    var segments: [ParsedSegment] = []
    var currentTokens: [String] = []
    var currentRedirects: [RedirectTarget] = []
    var currentAppendRedirects: [RedirectTarget] = []
    var substitutions: [String] = []
    var pendingHeredocs: [(delimiter: String, stripTabs: Bool, quoted: Bool)] = []
    var current = ""
    var hasQuotedToken = false
    var inSingleQuote = false
    var inDoubleQuote = false
    var escaped = false

    let chars = Array(command)
    var index = 0

    func flushToken() {
      if !current.isEmpty || hasQuotedToken {
        currentTokens.append(current)
        current = ""
        hasQuotedToken = false
      }
    }

    func flushSegment() {
      flushToken()
      if !currentTokens.isEmpty || !currentRedirects.isEmpty || !currentAppendRedirects.isEmpty {
        segments.append(
          ParsedSegment(
            tokens: currentTokens,
            truncatingRedirects: currentRedirects,
            appendRedirects: currentAppendRedirects))
        currentTokens = []
        currentRedirects = []
        currentAppendRedirects = []
      }
    }

    func consumeCommandSubstitution(from dollarIndex: Int) throws -> Int {
      // Called when chars[dollarIndex] == "$" && chars[dollarIndex + 1] == "("
      if dollarIndex + 2 < chars.count && chars[dollarIndex + 2] == "(" {
        // Arithmetic expansion $(( ... )) — scan balanced parens and extract nested substitutions
        var i = dollarIndex + 3
        var parenDepth = 2
        while i < chars.count && parenDepth > 0 {
          let c = chars[i]
          if c == "\\" {
            i += 2
            continue
          }
          if c == "$" && i + 1 < chars.count && chars[i + 1] == "(" {
            i = try consumeCommandSubstitution(from: i)
            continue
          }
          if c == "`" {
            i = try consumeBackticks(from: i)
            continue
          }
          if c == "(" { parenDepth += 1 } else if c == ")" { parenDepth -= 1 }
          i += 1
        }
        if parenDepth > 0 {
          throw CLIFailure.invalid("Shell command has an unterminated arithmetic expansion.")
        }
        return i
      }

      var i = dollarIndex + 2
      var parenDepth = 1
      var subSingle = false
      var subDouble = false
      var subEscaped = false
      var inner = ""
      while i < chars.count && parenDepth > 0 {
        let c = chars[i]
        if subEscaped {
          inner.append(c)
          subEscaped = false
          i += 1
          continue
        }
        if subSingle {
          if c == "'" { subSingle = false }
          inner.append(c)
          i += 1
          continue
        }
        if subDouble {
          if c == "\\" {
            subEscaped = true
          } else if c == "\"" {
            subDouble = false
          }
          inner.append(c)
          i += 1
          continue
        }
        if c == "\\" {
          subEscaped = true
          inner.append(c)
          i += 1
          continue
        }
        if c == "'" {
          subSingle = true
          inner.append(c)
          i += 1
          continue
        }
        if c == "\"" {
          subDouble = true
          inner.append(c)
          i += 1
          continue
        }
        if c == "(" {
          parenDepth += 1
          inner.append(c)
          i += 1
          continue
        }
        if c == ")" {
          parenDepth -= 1
          if parenDepth == 0 {
            i += 1
            break
          }
          inner.append(c)
          i += 1
          continue
        }
        inner.append(c)
        i += 1
      }
      if parenDepth > 0 {
        throw CLIFailure.invalid("Shell command has an unterminated '$(' command substitution.")
      }
      substitutions.append(inner)
      return i
    }

    func consumeBackticks(from tickIndex: Int) throws -> Int {
      var i = tickIndex + 1
      var inner = ""
      var closed = false
      while i < chars.count {
        let c = chars[i]
        if c == "\\" && i + 1 < chars.count {
          let next = chars[i + 1]
          if next == "`" || next == "\\" || next == "$" {
            inner.append(next)
            i += 2
            continue
          }
        }
        if c == "`" {
          closed = true
          i += 1
          break
        }
        inner.append(c)
        i += 1
      }
      if !closed {
        throw CLIFailure.invalid("Shell command has an unterminated backtick substitution.")
      }
      substitutions.append(inner)
      return i
    }

    func consumePendingHeredocs(from lineStart: Int) throws -> Int {
      var i = lineStart
      for heredoc in pendingHeredocs {
        while i < chars.count {
          let start = i
          while i < chars.count && chars[i] != "\n" { i += 1 }
          var line = String(chars[start..<i])
          if i < chars.count && chars[i] == "\n" { i += 1 }
          if heredoc.stripTabs {
            while line.first == "\t" { line.removeFirst() }
          }
          if line == heredoc.delimiter { break }
          if !heredoc.quoted {
            let lineChars = Array(line)
            var li = 0
            while li < lineChars.count {
              if lineChars[li] == "\\" {
                li += 2
                continue
              }
              if lineChars[li] == "$" && li + 1 < lineChars.count && lineChars[li + 1] == "(" {
                // Scan substitutions inside unquoted heredoc line
                let sub = try parseShellSegments("echo " + String(lineChars[li...]))
                substitutions.append(contentsOf: sub.substitutions)
                break
              }
              if lineChars[li] == "`" {
                let sub = try parseShellSegments("echo " + String(lineChars[li...]))
                substitutions.append(contentsOf: sub.substitutions)
                break
              }
              li += 1
            }
          }
        }
      }
      pendingHeredocs.removeAll()
      return i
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
          index += 1
        } else if ch == "\"" {
          inDoubleQuote = false
          index += 1
        } else if ch == "`" {
          index = try consumeBackticks(from: index)
          current.append("$(cmd)")
        } else if ch == "$" && index + 1 < chars.count && chars[index + 1] == "(" {
          index = try consumeCommandSubstitution(from: index)
          current.append("$(cmd)")
        } else {
          current.append(ch)
          index += 1
        }
        continue
      }

      switch ch {
      case "\\":
        escaped = true
        index += 1
      case "'":
        inSingleQuote = true
        hasQuotedToken = true
        index += 1
      case "\"":
        inDoubleQuote = true
        hasQuotedToken = true
        index += 1
      case "`":
        index = try consumeBackticks(from: index)
        current.append("$(cmd)")
      case "$":
        if index + 1 < chars.count && chars[index + 1] == "(" {
          index = try consumeCommandSubstitution(from: index)
          current.append("$(cmd)")
        } else {
          current.append(ch)
          index += 1
        }
      case "(", ")":
        flushSegment()
        index += 1
      case ";":
        flushSegment()
        index += 1
      case "\n":
        flushSegment()
        index += 1
        if !pendingHeredocs.isEmpty {
          index = try consumePendingHeredocs(from: index)
        }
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
          flushToken()
          var next = index + 2
          var isAppend = false
          if next < chars.count && chars[next] == ">" {
            isAppend = true
            next += 1
          }
          let target = try readRedirectWord(chars, from: next, substitutions: &substitutions)
          if target.word != "/dev/null" {
            let redir = RedirectTarget(
              target: target.word, forceClobber: false, isDynamic: target.isDynamic)
            if isAppend {
              currentAppendRedirects.append(redir)
            } else {
              currentRedirects.append(redir)
            }
          }
          index = target.nextIndex
        } else {
          flushSegment()
          index += 1
        }
      case ">":
        // Check preceding numeric fd token (e.g. "2" in "2>&1" or "2>/dev/null")
        if !hasQuotedToken && (current == "1" || current == "2") {
          current = ""
        } else {
          flushToken()
        }
        var next = index + 1
        var isAppend = false
        var forceClobber = false
        if next < chars.count && chars[next] == ">" {
          isAppend = true
          next += 1
        } else if next < chars.count && chars[next] == "|" {
          forceClobber = true
          next += 1
        }
        if next < chars.count && chars[next] == "&" {
          next += 1
          let dup = try readRedirectWord(chars, from: next, substitutions: &substitutions)
          index = dup.nextIndex
          continue
        }
        let target = try readRedirectWord(chars, from: next, substitutions: &substitutions)
        if target.word != "/dev/null" {
          let redir = RedirectTarget(
            target: target.word, forceClobber: forceClobber, isDynamic: target.isDynamic)
          if isAppend {
            currentAppendRedirects.append(redir)
          } else {
            currentRedirects.append(redir)
          }
        }
        index = target.nextIndex
      case "<":
        flushToken()
        var next = index + 1
        if next < chars.count && chars[next] == "<" {
          next += 1
          if next < chars.count && chars[next] == "<" {
            // Here-string <<<
            next += 1
            let target = try readRedirectWord(chars, from: next, substitutions: &substitutions)
            index = target.nextIndex
          } else {
            // Heredoc << or <<-
            var stripTabs = false
            if next < chars.count && chars[next] == "-" {
              stripTabs = true
              next += 1
            }
            let delim = readHeredocDelimiter(chars, from: next)
            if !delim.word.isEmpty {
              pendingHeredocs.append(
                (delimiter: delim.word, stripTabs: stripTabs, quoted: delim.quoted))
            }
            index = delim.nextIndex
          }
        } else {
          let target = try readRedirectWord(chars, from: next, substitutions: &substitutions)
          index = target.nextIndex
        }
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
    return ParsedShell(segments: segments, substitutions: substitutions)
  }

  private static func readHeredocDelimiter(_ chars: [Character], from start: Int) -> (
    word: String, quoted: Bool, nextIndex: Int
  ) {
    var i = start
    while i < chars.count && chars[i].isWhitespace && chars[i] != "\n" { i += 1 }
    var word = ""
    var quoted = false
    while i < chars.count && !chars[i].isWhitespace
      && ![";", "|", "&", ">", "<", "\n"].contains(chars[i])
    {
      if chars[i] == "'" {
        quoted = true
        i += 1
        while i < chars.count && chars[i] != "'" {
          word.append(chars[i])
          i += 1
        }
        if i < chars.count { i += 1 }
      } else if chars[i] == "\"" {
        quoted = true
        i += 1
        while i < chars.count && chars[i] != "\"" {
          if chars[i] == "\\" && i + 1 < chars.count { i += 1 }
          word.append(chars[i])
          i += 1
        }
        if i < chars.count { i += 1 }
      } else if chars[i] == "\\" && i + 1 < chars.count {
        quoted = true
        word.append(chars[i + 1])
        i += 2
      } else {
        word.append(chars[i])
        i += 1
      }
    }
    return (word, quoted, i)
  }

  private static func readRedirectWord(
    _ chars: [Character], from start: Int, substitutions: inout [String]
  ) throws -> (word: String, isDynamic: Bool, nextIndex: Int) {
    var i = start
    while i < chars.count && chars[i].isWhitespace && chars[i] != "\n" { i += 1 }
    var word = ""
    var isDynamic = false
    while i < chars.count && !chars[i].isWhitespace
      && ![";", "|", "&", ">", "<", "(", ")", "\n"].contains(chars[i])
    {
      let ch = chars[i]
      if ch == "'" {
        i += 1
        while i < chars.count && chars[i] != "'" {
          word.append(chars[i])
          i += 1
        }
        guard i < chars.count else {
          throw CLIFailure.invalid("Shell command has an unterminated single quote.")
        }
        i += 1
      } else if ch == "\"" {
        i += 1
        while i < chars.count && chars[i] != "\"" {
          if chars[i] == "\\" && i + 1 < chars.count {
            word.append(chars[i + 1])
            i += 2
          } else if chars[i] == "$" || chars[i] == "`" {
            isDynamic = true
            word.append(chars[i])
            i += 1
          } else {
            word.append(chars[i])
            i += 1
          }
        }
        guard i < chars.count else {
          throw CLIFailure.invalid("Shell command has an unterminated double quote.")
        }
        i += 1
      } else if ch == "\\" && i + 1 < chars.count {
        word.append(chars[i + 1])
        i += 2
      } else {
        if ["$", "`", "*", "?", "["].contains(ch) {
          isDynamic = true
        }
        word.append(ch)
        i += 1
      }
    }
    if word.isEmpty { isDynamic = true }
    return (word, isDynamic, i)
  }

  private static func isDynamicPath(_ path: String) -> Bool {
    path.isEmpty || path.contains("$") || path.contains("`") || path.contains("*")
      || path.contains("?") || path.contains("[")
  }

  private static func resolvePath(_ rawPath: String, baseDirectory: URL?) -> URL? {
    guard !isDynamicPath(rawPath), !rawPath.contains("\0") else { return nil }
    let expanded = (rawPath as NSString).expandingTildeInPath
    if expanded.hasPrefix("/") {
      return URL(fileURLWithPath: expanded).standardizedFileURL
    }
    guard let baseDirectory else { return nil }
    return baseDirectory.appendingPathComponent(expanded).standardizedFileURL
  }

  private static func wouldOverwriteExistingFile(
    rawPath: String, isDynamic: Bool, baseDirectory: URL?
  ) -> Bool {
    if rawPath == "/dev/null" { return false }
    if isDynamic || isDynamicPath(rawPath) { return true }
    guard let resolved = resolvePath(rawPath, baseDirectory: baseDirectory) else {
      return true
    }
    return FileManager.default.fileExists(atPath: resolved.path)
  }

  private static func updateWorkingDirectory(_ currentDir: inout URL?, for tokens: [String]) {
    guard let first = tokens.first else { return }
    if first == "cd" {
      let nonFlag = tokens.dropFirst().filter { !$0.hasPrefix("-") }
      guard let dest = nonFlag.first else {
        currentDir = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return
      }
      if dest == "-" || isDynamicPath(dest) {
        currentDir = nil
      } else {
        currentDir = resolvePath(dest, baseDirectory: currentDir)
      }
    } else if first == "pushd" || first == "popd" {
      currentDir = nil
    }
  }

  private static func classifySegment(
    _ rawTokens: [String], baseDirectory: URL?, depth: Int
  ) throws -> ChatCommandRisk {
    var tokens = rawTokens[...]
    while let first = tokens.first {
      if first == "env" || first == "time" || first == "nohup" {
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
      let sub = (args.first ?? "").lowercased()
      let joined = args.joined(separator: " ").lowercased()
      if sub.hasPrefix("delete-") {
        return .requiresConfirmation("Permanently deletes a keychain item or keychain.")
      }
      if joined.contains("password") || joined.contains("dump-keychain")
        || joined.contains("export") || joined.contains("unlock-keychain")
      {
        return .forbidden("Keychain credential extraction is not permitted in chat.")
      }
      return .nonDestructive
    }
    if let reason = alwaysDestructiveExecutables[exe] {
      return .requiresConfirmation(reason)
    }
    if exe.hasPrefix("mkfs.") || exe.hasPrefix("newfs_") {
      return .requiresConfirmation("Formats a filesystem.")
    }

    if exe == "command" {
      if args.first == "-v" || args.first == "-V" { return .nonDestructive }
      if !args.isEmpty {
        return try classifySegment(args, baseDirectory: baseDirectory, depth: depth)
      }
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

    case "kill":
      if args.first == "-0" || (args.count >= 2 && args[0] == "-s" && args[1] == "0") {
        return .nonDestructive
      }
      return .requiresConfirmation("Terminates a running process.")

    case "mkdir", "rmdir", "touch", "chmod", "chown", "chgrp", "trash":
      return .nonDestructive

    case "mv", "cp", "ditto":
      return classifyMoveOrCopy(exe: exe, args: args, baseDirectory: baseDirectory)

    case "ln":
      let forced = args.contains(where: {
        $0 == "--force"
          || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("f") || $0.contains("F")))
      })
      guard forced else { return .nonDestructive }
      let operands = positionalOperands(from: args)
      if let dest = operands.last, operands.count >= 2 {
        if let resolved = resolvePath(dest, baseDirectory: baseDirectory) {
          var isDir: ObjCBool = false
          if !FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) {
            return .nonDestructive
          }
          if let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
            attrs[.type] as? FileAttributeType == .typeSymbolicLink
          {
            return .nonDestructive
          }
        }
        return .requiresConfirmation("Overwrites existing destination '\(dest)' with 'ln -f'.")
      }
      return .nonDestructive

    case "rsync":
      let deleteFlags: Set<String> = [
        "--delete", "--del", "--delete-before", "--delete-during", "--delete-delay",
        "--delete-after", "--delete-excluded", "--remove-source-files",
      ]
      if args.contains(where: { deleteFlags.contains($0) }) {
        return .requiresConfirmation("'rsync' permanently deletes extraneous or source files.")
      }
      return .nonDestructive

    case "tar":
      if args.contains("--remove-files") {
        return .requiresConfirmation("'tar --remove-files' deletes source files after archiving.")
      }
      return .nonDestructive

    case "dd":
      for arg in args where arg.hasPrefix("of=") {
        let out = String(arg.dropFirst(3))
        if out != "/dev/null" {
          return .requiresConfirmation("Writes raw blocks to '\(out)' with 'dd'.")
        }
      }
      return .nonDestructive

    case "tee":
      let isAppend = args.contains(where: {
        $0 == "-a" || $0 == "--append"
          || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("a"))
      })
      if isAppend { return .nonDestructive }
      for file in positionalOperands(from: args) where file != "/dev/null" {
        if wouldOverwriteExistingFile(
          rawPath: file, isDynamic: isDynamicPath(file), baseDirectory: baseDirectory)
        {
          return .requiresConfirmation("Overwrites existing file '\(file)' with 'tee'.")
        }
      }
      return .nonDestructive

    case "xattr":
      let deletes = args.contains(where: {
        ["-c", "--clear", "-d", "--delete"].contains($0)
      })
      return deletes
        ? .requiresConfirmation("Deletes extended file attributes without backup.")
        : .nonDestructive

    case "diskutil":
      return classifyDiskutil(args)

    case "launchctl":
      let sub = args.first ?? ""
      if sub == "kill" || (sub == "kickstart" && args.contains("-k")) {
        return .requiresConfirmation("Force-terminates a running launchd service.")
      }
      return .nonDestructive

    case "systemctl":
      let sub = args.first ?? ""
      if ["kill", "clean", "reboot", "poweroff", "halt"].contains(sub) {
        return .requiresConfirmation("Executes destructive systemd action 'systemctl \(sub)'.")
      }
      return .nonDestructive

    case "crontab":
      if args.contains(where: {
        $0 == "-r" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("r"))
      }) {
        return .requiresConfirmation("Deletes the current user's crontab.")
      }
      return .nonDestructive

    case "sort":
      if let out = flagArgument(names: ["-o", "--output"], in: args),
        wouldOverwriteExistingFile(
          rawPath: out, isDynamic: isDynamicPath(out), baseDirectory: baseDirectory)
      {
        return .requiresConfirmation("Overwrites existing file '\(out)' with 'sort -o'.")
      }
      return .nonDestructive

    case "sed":
      return classifySed(args)

    case "perl", "ruby":
      if hasBackupFreeInPlaceFlag(args) {
        return .requiresConfirmation("Overwrites files in place with '\(exe) -i' without a backup.")
      }
      return .nonDestructive

    case "awk":
      return classifyAwk(args, baseDirectory: baseDirectory, depth: depth)

    case "find", "fd", "mdfind":
      return try classifyFindOrFd(
        exe: exe, args: args, baseDirectory: baseDirectory, depth: depth)

    case "xargs":
      return try classifyXargs(args, baseDirectory: baseDirectory, depth: depth)

    case "sh", "bash", "zsh":
      if let script = inlineShellScript(args) {
        return try classifyShellInternal(
          command: script, baseDirectory: baseDirectory, depth: depth + 1)
      }
      return .nonDestructive

    case "python", "python3":
      if let code = flagArgument(names: ["-c"], in: args),
        containsDestructivePythonCall(code)
      {
        return .requiresConfirmation("Inline Python script invokes destructive deletion or kill.")
      }
      return .nonDestructive

    case "node":
      if let code = flagArgument(names: ["-e", "--eval"], in: args),
        containsDestructiveNodeCall(code)
      {
        return .requiresConfirmation("Inline Node.js script invokes destructive deletion or kill.")
      }
      return .nonDestructive

    case "defaults":
      guard let sub = args.first else { return .nonDestructive }
      if sub == "delete" {
        return .requiresConfirmation("Deletes macOS user defaults keys or an entire domain.")
      }
      return .nonDestructive

    case "codesign":
      if args.contains("--remove-signature") {
        return .requiresConfirmation("Removes an existing code signature.")
      }
      return .nonDestructive

    case "lipo":
      if let out = flagArgument(names: ["-output", "-o"], in: args),
        wouldOverwriteExistingFile(
          rawPath: out, isDynamic: isDynamicPath(out), baseDirectory: baseDirectory)
      {
        return .requiresConfirmation("Overwrites existing binary '\(out)' with 'lipo'.")
      }
      return .nonDestructive

    case "openssl":
      for flag in ["-out", "-keyout"] {
        if let out = flagArgument(names: [flag], in: args),
          wouldOverwriteExistingFile(
            rawPath: out, isDynamic: isDynamicPath(out), baseDirectory: baseDirectory)
        {
          return .requiresConfirmation("Overwrites existing file '\(out)' with 'openssl'.")
        }
      }
      return .nonDestructive

    case "git":
      return classifyGit(args)

    case "gh":
      return classifyGH(args)

    case "curl":
      return classifyCurl(args, baseDirectory: baseDirectory)

    case "gcloud":
      return classifyGcloud(args)

    case "docker", "podman":
      return classifyContainerCLI(exe: exe, args: args)

    case "kubectl":
      let sub = args.first(where: { !$0.hasPrefix("-") }) ?? ""
      if ["delete", "drain"].contains(sub) {
        return .requiresConfirmation("Executes destructive Kubernetes command 'kubectl \(sub)'.")
      }
      return .nonDestructive

    case "sqlite3", "psql", "mysql":
      let upper = args.joined(separator: " ").uppercased()
      if upper.contains("DROP ") || upper.contains("TRUNCATE ") || upper.contains("DELETE FROM ") {
        return .requiresConfirmation("Executes destructive SQL statement via '\(exe)'.")
      }
      return .nonDestructive

    case "xcrun":
      if args.first == "simctl" {
        let simSub = args.dropFirst().first(where: { !$0.hasPrefix("-") }) ?? ""
        if ["erase", "delete"].contains(simSub) {
          return .requiresConfirmation("Permanently erases or deletes Simulator devices.")
        }
      }
      return .nonDestructive

    case "brew":
      if args.contains("--zap") {
        return .requiresConfirmation(
          "'brew --zap' permanently removes user preferences and support data.")
      }
      return .nonDestructive

    case "npm", "pnpm", "yarn":
      let sub = args.first(where: { !$0.hasPrefix("-") }) ?? ""
      if ["publish", "unpublish"].contains(sub) {
        return .requiresConfirmation(
          "'\(exe) \(sub)' permanently mutates published registry versions.")
      }
      return .nonDestructive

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
      if let classification = try? DirectCLICommand.classify(arguments: cleaned, hasInput: false) {
        switch classification {
        case .read:
          return .nonDestructive
        case .protectedUI(let message):
          return .forbidden(message)
        case .unsupported(let message):
          return .forbidden(message)
        case .write:
          return classifyCLIWrite(arguments: cleaned, input: nil)
        }
      }
      return classifyCLIWrite(arguments: cleaned, input: nil)

    default:
      let destructiveSubcommands: Set<String> = [
        "delete", "destroy", "erase", "purge", "wipe", "drop", "shred",
      ]
      let destructiveFlags: Set<String> = [
        "--delete", "--purge", "--destroy", "--erase", "--wipe", "--force-delete",
      ]
      if let firstSub = args.first(where: { !$0.hasPrefix("-") }),
        destructiveSubcommands.contains(firstSub.lowercased())
      {
        return .requiresConfirmation("Executes destructive action '\(exe) \(firstSub)'.")
      }
      if args.contains(where: { destructiveFlags.contains($0.lowercased()) }) {
        return .requiresConfirmation("Executes '\(exe)' with a destructive deletion flag.")
      }
      return .nonDestructive
    }
  }

  private static func isEnvAssignment(_ token: String) -> Bool {
    guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
    let name = token[..<eq]
    guard let first = name.first, first.isLetter || first == "_" else { return false }
    return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
  }

  private static func positionalOperands(from args: [String]) -> [String] {
    var operands: [String] = []
    var afterDoubleDash = false
    for tok in args {
      if afterDoubleDash {
        operands.append(tok)
      } else if tok == "--" {
        afterDoubleDash = true
      } else if !tok.hasPrefix("-") || tok == "-" {
        operands.append(tok)
      }
    }
    return operands
  }

  private static func flagArgument(names: [String], in args: [String]) -> String? {
    var i = 0
    while i < args.count {
      let tok = args[i]
      if tok == "--" { break }
      if names.contains(tok) {
        return i + 1 < args.count ? args[i + 1] : ""
      }
      for name in names {
        if name.hasPrefix("--") && tok.hasPrefix(name + "=") {
          return String(tok.dropFirst(name.count + 1))
        }
        if !name.hasPrefix("--") && name.count == 2 && tok.hasPrefix(name) && tok.count > 2 {
          return String(tok.dropFirst(2))
        }
      }
      i += 1
    }
    return nil
  }

  private static func classifyMoveOrCopy(
    exe: String, args: [String], baseDirectory: URL?
  ) -> ChatCommandRisk {
    // Check last effective clobber flag (-n / --no-clobber vs -f / --force)
    var noClobber = false
    for tok in args {
      if tok == "--" { break }
      if tok == "--no-clobber" {
        noClobber = true
      } else if tok == "--force" {
        noClobber = false
      } else if tok.hasPrefix("-") && !tok.hasPrefix("--") {
        for ch in tok.dropFirst() {
          if ch == "n" { noClobber = true } else if ch == "f" { noClobber = false }
        }
      }
    }
    if noClobber { return .nonDestructive }

    var filteredArgs: [String] = []
    var i = 0
    while i < args.count {
      let tok = args[i]
      if tok == "--" {
        filteredArgs.append(contentsOf: args[i...])
        break
      }
      if ["-t", "--target-directory", "-S", "--suffix"].contains(tok) {
        i += 2
        continue
      }
      filteredArgs.append(tok)
      i += 1
    }
    let operands = positionalOperands(from: filteredArgs)
    guard operands.count >= 2, let dest = operands.last else {
      return .nonDestructive
    }
    let sources = Array(operands.dropLast())

    if isDynamicPath(dest) {
      let forced = args.contains(where: {
        $0 == "--force" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("f"))
      })
      return forced
        ? .requiresConfirmation("'\(exe) -f' may overwrite existing files at '\(dest)'.")
        : .nonDestructive
    }

    guard let destURL = resolvePath(dest, baseDirectory: baseDirectory) else {
      return .requiresConfirmation("'\(exe)' may overwrite an existing file at '\(dest)'.")
    }
    var isDir: ObjCBool = false
    let destExists = FileManager.default.fileExists(atPath: destURL.path, isDirectory: &isDir)
    if !destExists {
      return .nonDestructive
    }
    if !isDir.boolValue {
      return .requiresConfirmation("Overwrites existing file '\(dest)' with '\(exe)'.")
    }
    // Destination is an existing directory: check whether any source basename already exists inside it.
    for src in sources {
      if isDynamicPath(src) {
        let nonEmpty =
          ((try? FileManager.default.contentsOfDirectory(atPath: destURL.path))?.isEmpty == false)
        if nonEmpty {
          return .requiresConfirmation(
            "'\(exe)' with wildcard source may overwrite existing files inside '\(dest)'.")
        }
      } else {
        let leaf = URL(fileURLWithPath: src).lastPathComponent
        if !leaf.isEmpty && leaf != "." && leaf != ".." {
          let targetInDir = destURL.appendingPathComponent(leaf)
          if FileManager.default.fileExists(atPath: targetInDir.path) {
            return .requiresConfirmation(
              "Overwrites existing path '\(leaf)' inside '\(dest)' with '\(exe)'.")
          }
        }
      }
    }
    return .nonDestructive
  }

  private static func classifyDiskutil(_ args: [String]) -> ChatCommandRisk {
    let nonFlag = args.filter { !$0.hasPrefix("-") }
    guard let first = nonFlag.first?.lowercased() else { return .nonDestructive }
    let destructiveTop: Set<String> = [
      "erasedisk", "erasevolume", "eraseoptical", "zerodisk", "randomdisk", "secureerase",
      "partitiondisk", "reformat", "destroyraid",
    ]
    if destructiveTop.contains(first) {
      return .requiresConfirmation("Erases or repartitions a disk or volume with 'diskutil'.")
    }
    if first == "apfs" || first == "cs" || first == "corestorage" || first == "appleStorage" {
      let second = nonFlag.dropFirst().first?.lowercased() ?? ""
      if second.hasPrefix("delete") || second.hasPrefix("erase") || second == "revert" {
        return .requiresConfirmation(
          "Deletes or erases an APFS/CoreStorage volume or container with 'diskutil'.")
      }
    }
    return .nonDestructive
  }

  private static func classifySed(_ args: [String]) -> ChatCommandRisk {
    var i = 0
    while i < args.count {
      let tok = args[i]
      if tok == "--" { break }
      if tok == "--in-place" || tok == "--in-place=" {
        return .requiresConfirmation(
          "Overwrites files in place with 'sed --in-place' without a backup.")
      }
      if tok.hasPrefix("--in-place=") {
        // Nonempty backup suffix (e.g. --in-place=.bak) is reversible
        return .nonDestructive
      }
      if tok == "-i" {
        let next = i + 1 < args.count ? args[i + 1] : ""
        let remainingAfterNext = args.count - (i + 2)
        if !next.isEmpty && (next.hasPrefix(".") || next.hasPrefix("~") || next.hasPrefix("_"))
          && remainingAfterNext >= 2
        {
          return .nonDestructive
        }
        return .requiresConfirmation("Overwrites files in place with 'sed -i' without a backup.")
      }
      if tok.hasPrefix("-") && !tok.hasPrefix("--") && tok.count > 2 {
        // Check for -i<suffix> or combined flags ending with i
        let chars = Array(tok.dropFirst())
        if let idx = chars.firstIndex(of: "i") {
          let suffix = String(chars[(idx + 1)...])
          if suffix.isEmpty {
            return .requiresConfirmation(
              "Overwrites files in place with 'sed -i' without a backup.")
          }
          return .nonDestructive
        }
      }
      i += 1
    }
    return .nonDestructive
  }

  private static func hasBackupFreeInPlaceFlag(_ args: [String]) -> Bool {
    for tok in args {
      if tok == "--" { break }
      if tok == "-i" { return true }
      if tok.hasPrefix("-") && !tok.hasPrefix("--") {
        let chars = Array(tok.dropFirst())
        if let idx = chars.firstIndex(of: "i") {
          let suffix = String(chars[(idx + 1)...])
          if suffix.isEmpty { return true }
        }
      }
    }
    return false
  }

  private static func classifyAwk(
    _ args: [String], baseDirectory: URL?, depth: Int
  ) -> ChatCommandRisk {
    let joined = args.joined(separator: " ")
    if joined.contains("system(") {
      return .requiresConfirmation("Awk script invokes external shell commands via 'system()'.")
    }
    return .nonDestructive
  }

  private static func classifyFindOrFd(
    exe: String, args: [String], baseDirectory: URL?, depth: Int
  ) throws -> ChatCommandRisk {
    if exe == "find" {
      if args.contains("-delete") {
        return .requiresConfirmation("'find -delete' permanently deletes matched files.")
      }
      var i = 0
      while i < args.count {
        let tok = args[i]
        if ["-exec", "-execdir", "-ok", "-okdir"].contains(tok) {
          var subTokens: [String] = []
          var j = i + 1
          while j < args.count && args[j] != ";" && args[j] != "+" {
            subTokens.append(args[j])
            j += 1
          }
          if !subTokens.isEmpty {
            let subRisk = try classifySegment(
              subTokens, baseDirectory: baseDirectory, depth: depth + 1)
            if subRisk != .nonDestructive { return subRisk }
          }
          i = j + 1
          continue
        }
        i += 1
      }
      return .nonDestructive
    }
    if exe == "fd" {
      let execFlags: Set<String> = ["-x", "--exec", "-X", "--exec-batch"]
      if let idx = args.firstIndex(where: { execFlags.contains($0) }) {
        var subTokens: [String] = []
        var j = idx + 1
        while j < args.count && args[j] != ";" {
          subTokens.append(args[j])
          j += 1
        }
        if !subTokens.isEmpty {
          return try classifySegment(subTokens, baseDirectory: baseDirectory, depth: depth + 1)
        }
      }
    }
    return .nonDestructive
  }

  private static func classifyXargs(
    _ args: [String], baseDirectory: URL?, depth: Int
  ) throws -> ChatCommandRisk {
    var i = 0
    let flagsWithArg: Set<String> = [
      "-I", "-J", "-L", "-n", "-P", "-s", "-E", "-d", "--delimiter", "--max-args", "--max-procs",
      "--replace",
    ]
    while i < args.count {
      let tok = args[i]
      if tok == "--" {
        i += 1
        break
      }
      if flagsWithArg.contains(tok) {
        i += 2
        continue
      }
      if tok.hasPrefix("-") {
        i += 1
        continue
      }
      break
    }
    guard i < args.count else { return .nonDestructive }
    return try classifySegment(Array(args[i...]), baseDirectory: baseDirectory, depth: depth + 1)
  }

  private static func inlineShellScript(_ args: [String]) -> String? {
    var i = 0
    while i < args.count {
      let tok = args[i]
      if tok == "--" { break }
      if tok == "-c" || (tok.hasPrefix("-") && !tok.hasPrefix("--") && tok.hasSuffix("c")) {
        return i + 1 < args.count ? args[i + 1] : nil
      }
      i += 1
    }
    return nil
  }

  private static func containsDestructivePythonCall(_ code: String) -> Bool {
    let patterns = [
      "shutil.rmtree", "os.remove(", "os.unlink(", "os.removedirs(", ".unlink(", "os.kill(",
      "os.killpg(", "signal.SIGKILL",
    ]
    return patterns.contains(where: { code.contains($0) })
  }

  private static func containsDestructiveNodeCall(_ code: String) -> Bool {
    let patterns = [
      "rmSync(", "unlinkSync(", "rmdirSync(", ".rm(", ".unlink(", "process.kill(",
    ]
    return patterns.contains(where: { code.contains($0) })
  }

  private static func classifyContainerCLI(exe: String, args: [String]) -> ChatCommandRisk {
    let nonFlag = args.filter { !$0.hasPrefix("-") }
    guard let first = nonFlag.first?.lowercased() else { return .nonDestructive }
    let second = nonFlag.dropFirst().first?.lowercased() ?? ""
    if ["rm", "rmi", "prune", "kill"].contains(first)
      || ["rm", "prune", "kill"].contains(second)
    {
      return .requiresConfirmation(
        "Deletes or terminates containers, images, or volumes with '\(exe)'.")
    }
    if (first == "compose" && second == "down") || first == "down" {
      if args.contains("-v") || args.contains("--volumes") || args.contains("--rmi") {
        return .requiresConfirmation(
          "Removes persistent volumes or images with '\(exe) compose down'.")
      }
    }
    return .nonDestructive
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
        || tok.hasPrefix("--namespace=")
        || ["--no-pager", "-P", "--paginate", "--bare"].contains(tok)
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

    switch sub {
    case "reset":
      if rest.contains("--hard") || rest.contains("--merge") {
        return .requiresConfirmation(
          "'git reset \(rest.contains("--hard") ? "--hard" : "--merge")' discards uncommitted working-tree changes irreversibly."
        )
      }
      return .nonDestructive

    case "clean":
      if rest.contains("-n") || rest.contains("--dry-run")
        || rest.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("n") })
      {
        return .nonDestructive
      }
      return .requiresConfirmation("'git clean' permanently deletes untracked files.")

    case "checkout":
      if rest.contains("-f") || rest.contains("--force") || rest.contains("--discard-changes") {
        return .requiresConfirmation(
          "'git checkout --force' discards uncommitted local changes irreversibly.")
      }
      if let dashIdx = rest.firstIndex(of: "--"), dashIdx + 1 < rest.count {
        return .requiresConfirmation(
          "'git checkout -- <paths>' overwrites uncommitted working-tree changes irreversibly.")
      }
      return .nonDestructive

    case "switch":
      if rest.contains("-f") || rest.contains("--force") || rest.contains("--discard-changes") {
        return .requiresConfirmation(
          "'git switch --discard-changes' discards uncommitted local changes irreversibly.")
      }
      return .nonDestructive

    case "restore":
      let hasStaged =
        rest.contains("--staged") || rest.contains("-S")
        || rest.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("S") })
      let hasWorktree =
        rest.contains("--worktree") || rest.contains("-W")
        || rest.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("W") })
      if hasStaged && !hasWorktree {
        return .nonDestructive
      }
      return .requiresConfirmation(
        "'git restore' discards uncommitted working-tree changes irreversibly.")

    case "branch":
      let forceDeleteOrMove =
        rest.contains(where: {
          $0 == "-D" || $0 == "-M"
            || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("D") || $0.contains("M")))
        })
        || ((rest.contains("-d") || rest.contains("--delete") || rest.contains("-m")
          || rest.contains("--move"))
          && (rest.contains("-f") || rest.contains("--force")))
      if forceDeleteOrMove {
        return .requiresConfirmation(
          "Force-deletes an unmerged Git branch or overwrites an existing branch.")
      }
      return .nonDestructive

    case "tag":
      let deletesOrOverwrites = rest.contains(where: {
        ["-d", "--delete", "-f", "--force"].contains($0)
          || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("d") || $0.contains("f")))
      })
      if deletesOrOverwrites {
        return .requiresConfirmation("Deletes or overwrites an existing Git tag.")
      }
      return .nonDestructive

    case "stash":
      let stashSub = rest.first ?? ""
      if ["drop", "clear"].contains(stashSub) {
        return .requiresConfirmation("'git stash \(stashSub)' permanently deletes stashed changes.")
      }
      return .nonDestructive

    case "worktree":
      if rest.first == "remove"
        && rest.contains(where: { $0 == "-f" || $0 == "--force" })
      {
        return .requiresConfirmation(
          "'git worktree remove --force' discards uncommitted changes in the worktree.")
      }
      return .nonDestructive

    case "push":
      if rest.contains("-n") || rest.contains("--dry-run") {
        return .nonDestructive
      }
      let forceOrDelete = rest.contains(where: { tok in
        [
          "-f", "--force", "--force-with-lease", "--force-if-includes", "-d", "--delete",
          "--mirror", "--prune",
        ].contains(tok)
          || tok.hasPrefix("--force-with-lease=")
          || (tok.hasPrefix("+") && tok.count > 1 && !tok.hasPrefix("+-"))
          || (tok.hasPrefix(":") && tok.count > 1)
      })
      if forceOrDelete {
        return .requiresConfirmation(
          "'git push' with force or delete overwrites or deletes remote refs.")
      }
      return .nonDestructive

    case "reflog":
      if let refSub = rest.first, ["delete", "expire"].contains(refSub) {
        return .requiresConfirmation("Permanently purges Git reflog recovery entries.")
      }
      return .nonDestructive

    case "prune", "filter-branch", "filter-repo":
      return .requiresConfirmation("'git \(sub)' permanently rewrites history or prunes objects.")

    case "gc":
      if rest.contains(where: { $0.hasPrefix("--prune=now") || $0.hasPrefix("--prune=all") }) {
        return .requiresConfirmation("'git gc' immediately prunes unreachable Git objects.")
      }
      return .nonDestructive

    default:
      return .nonDestructive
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

    if ["delete", "delete-asset"].contains(sub) {
      return .requiresConfirmation("Permanently deletes a GitHub \(group) resource.")
    }
    if ["secret", "variable", "ssh-key", "gpg-key", "deploy-key"].contains(group)
      && ["remove", "delete"].contains(sub)
    {
      return .requiresConfirmation("Permanently deletes a GitHub \(group).")
    }
    if group == "pr" && sub == "merge" {
      return .requiresConfirmation("Merges a pull request (merges cannot be undone on GitHub).")
    }
    if group == "repo" && sub == "edit"
      && rest.contains(where: { $0 == "public" || $0 == "--visibility=public" })
    {
      return .requiresConfirmation("Changes repository visibility to public.")
    }
    if group == "api" {
      var method = "GET"
      var endpoint = ""
      var bodyText = ""
      var idx = 0
      while idx < rest.count {
        let tok = rest[idx]
        if tok == "-X" || tok == "--method", idx + 1 < rest.count {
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
        if ["-f", "-F", "--field", "--raw-field"].contains(tok), idx + 1 < rest.count {
          bodyText += " " + rest[idx + 1]
          idx += 2
          continue
        }
        if tok.hasPrefix("--field=") || tok.hasPrefix("--raw-field=") {
          bodyText += " " + tok
          idx += 1
          continue
        }
        if !tok.hasPrefix("-") && endpoint.isEmpty {
          endpoint = tok
        }
        idx += 1
      }
      if method == "DELETE" {
        return .requiresConfirmation("Executes 'gh api' with HTTP DELETE.")
      }
      if endpoint.lowercased().hasSuffix("/merge") && method != "GET" {
        return .requiresConfirmation("Merges a pull request or branch via 'gh api'.")
      }
      if endpoint == "graphql" {
        let lower = bodyText.lowercased()
        if lower.contains("mutation")
          && (lower.contains("delete") || lower.contains("mergepullrequest")
            || lower.contains("transferrepository"))
        {
          return .requiresConfirmation("Executes a destructive GraphQL mutation via 'gh api'.")
        }
      }
      return .nonDestructive
    }
    return .nonDestructive
  }

  private static func classifyCurl(_ args: [String], baseDirectory: URL?) -> ChatCommandRisk {
    if args.contains("--help") || args.contains("-h") || args.contains("--version")
      || args.contains("-V")
    {
      return .nonDestructive
    }
    var method = "GET"
    var i = 0
    while i < args.count {
      let tok = args[i]
      if tok == "-X" || tok == "--request", i + 1 < args.count {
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
      i += 1
    }
    if method == "DELETE" {
      return .requiresConfirmation("Executes 'curl' with HTTP DELETE.")
    }
    if let out = flagArgument(names: ["-o", "--output"], in: args),
      wouldOverwriteExistingFile(
        rawPath: out, isDynamic: isDynamicPath(out), baseDirectory: baseDirectory)
    {
      return .requiresConfirmation("Overwrites existing file '\(out)' with 'curl -o'.")
    }
    return .nonDestructive
  }

  private static func classifyGcloud(_ args: [String]) -> ChatCommandRisk {
    if args.contains("--help") || args.contains("-h") || args.contains("--version") {
      return .nonDestructive
    }
    let nonFlag = args.filter { !$0.hasPrefix("-") }.map { $0.lowercased() }
    let destructiveVerbs: Set<String> = ["delete", "destroy", "purge", "reset", "wipe"]
    if let verb = nonFlag.first(where: { destructiveVerbs.contains($0) }) {
      return .requiresConfirmation("Executes destructive Google Cloud command ('\(verb)').")
    }
    return .nonDestructive
  }

  public static func isReadOnlyInspectionShell(_ command: String, directory: String? = nil) -> Bool
  {
    isReadOnlyInspectionShellInternal(command, directory: directory, depth: 0)
  }

  private static func isReadOnlyInspectionShellInternal(
    _ command: String, directory: String?, depth: Int
  ) -> Bool {
    if depth > 6 { return false }
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      (try? classifyShell(command: trimmed, directory: directory)) == .nonDestructive,
      let parsed = try? parseShellSegments(trimmed),
      parsed.truncatingRedirects.isEmpty,
      parsed.appendRedirects.isEmpty
    else {
      return false
    }
    for sub in parsed.substitutions {
      let subTrimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
      if !subTrimmed.isEmpty
        && !isReadOnlyInspectionShellInternal(subTrimmed, directory: directory, depth: depth + 1)
      {
        return false
      }
    }
    for segment in parsed.segments {
      if !isReadOnlySegment(
        segment.tokens, fullCommand: trimmed, directory: directory, depth: depth)
      {
        return false
      }
    }
    return true
  }

  private static func isReadOnlySegment(
    _ rawTokens: [String], fullCommand: String, directory: String?, depth: Int
  ) -> Bool {
    var tokens = rawTokens[...]
    while let first = tokens.first {
      if first == "env" || first == "time" {
        tokens = tokens.dropFirst()
        continue
      }
      if isEnvAssignment(first) {
        tokens = tokens.dropFirst()
        continue
      }
      break
    }
    guard let rawExe = tokens.first else { return true }
    let exe = URL(fileURLWithPath: rawExe).lastPathComponent
    let args = Array(tokens.dropFirst())

    if ["cd", "export", "test", "[", "[[", ":", "shift"].contains(exe) {
      return true
    }
    if exe == "command" {
      if args.first == "-v" || args.first == "-V" || args.isEmpty { return true }
      return isReadOnlySegment(
        args, fullCommand: fullCommand, directory: directory, depth: depth + 1)
    }
    if simpleReadExecutables.contains(exe) { return true }

    switch exe {
    case "tail", "sort", "awk":
      return !args.joined(separator: " ").contains("system(")
    case "sed":
      return !args.contains(where: {
        $0 == "-i" || $0.hasPrefix("--in-place")
          || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("i"))
      })
    case "find":
      return !args.contains("-delete") && !args.contains("-exec") && !args.contains("-execdir")
        && !args.contains("-ok") && !args.contains("-okdir")
    case "fd":
      return !args.contains(where: { ["-x", "--exec", "-X", "--exec-batch"].contains($0) })
    case "xargs":
      var i = 0
      let flagsWithArg: Set<String> = [
        "-I", "-J", "-L", "-n", "-P", "-s", "-E", "-d", "--delimiter", "--max-args", "--max-procs",
        "--replace",
      ]
      while i < args.count {
        let tok = args[i]
        if tok == "--" {
          i += 1
          break
        }
        if flagsWithArg.contains(tok) {
          i += 2
          continue
        }
        if tok.hasPrefix("-") {
          i += 1
          continue
        }
        break
      }
      guard i < args.count else { return true }
      return isReadOnlySegment(
        Array(args[i...]), fullCommand: fullCommand, directory: directory, depth: depth + 1)
    case "sh", "bash", "zsh":
      guard let script = inlineShellScript(args) else { return false }
      return isReadOnlyInspectionShellInternal(script, directory: directory, depth: depth + 1)
    case "git":
      return isReadOnlyGit(args)
    case "gh":
      return isReadOnlyGH(args)
    case "curl":
      return isReadOnlyCurl(args)
    case "gcloud":
      return isReadOnlyGcloud(args, fullCommand: fullCommand)
    case "python", "python3":
      return isReadOnlyPython(args: args, fullCommand: fullCommand)
    case "go":
      let sub = args.first(where: { !$0.hasPrefix("-") }) ?? ""
      return ["version", "env", "list", "doc"].contains(sub)
    case "swift":
      if args.contains("--version") || args.contains("-version") { return true }
      return args.prefix(2) == ["package", "describe"]
        || args.prefix(2) == ["package", "dump-package"]
        || args.prefix(2) == ["package", "show-dependencies"]
    case "xcodebuild":
      return args.contains("-version") || args.contains("-showsdks") || args.contains("-list")
    case "dpkg":
      return args.contains(where: { ["-l", "--list", "-s", "--status", "-L"].contains($0) })
    case "systemctl":
      let sub = args.first(where: { !$0.hasPrefix("-") }) ?? ""
      return ["status", "is-active", "is-enabled", "list-units", "list-unit-files", "show", "cat"]
        .contains(sub)
    case "journalctl":
      return !args.contains(where: {
        [
          "--rotate", "--vacuum-time", "--vacuum-size", "--vacuum-files", "--flush",
          "--relinquish-var",
        ]
        .contains($0) || $0.hasPrefix("--vacuum-")
      })
    case "launchctl":
      let sub = args.first(where: { !$0.hasPrefix("-") }) ?? ""
      return ["list", "print", " blame", "error"].map { $0.trimmingCharacters(in: .whitespaces) }
        .contains(sub)
    case "kill":
      return args.first == "-0" || (args.count >= 2 && args[0] == "-s" && args[1] == "0")
    case "tar":
      return args.contains("-t") || args.contains("--list")
        || args.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("t") })
    case "mkdir", "rmdir", "touch", "chmod", "chown", "chgrp", "trash", "mv", "cp", "ditto", "ln",
      "rsync", "dd", "tee", "install", "mktemp", "patch", "npm", "pnpm", "yarn", "pip", "pip3",
      "brew", "apt", "apt-get", "gem", "cargo":
      return false
    case "perl", "ruby":
      return !args.contains(where: {
        $0 == "-i" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("i"))
      })
    default:
      return true
    }
  }

  private static func isReadOnlyGit(_ args: [String]) -> Bool {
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
        || tok.hasPrefix("--namespace=")
        || ["--no-pager", "-P", "--paginate", "--bare"].contains(tok)
      {
        i += 1
        continue
      }
      if ["--version", "-v", "--help", "-h"].contains(tok) { return true }
      break
    }
    guard i < args.count else { return true }
    let sub = args[i]
    let rest = Array(args[(i + 1)...])
    if rest.contains("--help") || rest.contains("-h") { return true }
    let pureReads: Set<String> = [
      "status", "log", "diff", "show", "rev-parse", "rev-list", "ls-files", "ls-tree", "ls-remote",
      "cat-file", "for-each-ref", "describe", "shortlog", "blame", "grep", "name-rev",
      "check-ignore", "verify-commit", "verify-tag",
    ]
    if pureReads.contains(sub) { return true }
    switch sub {
    case "branch":
      return rest.allSatisfy {
        [
          "-a", "--all", "-r", "--remotes", "-v", "-vv", "--list", "--show-current", "--contains",
          "--merged", "--no-merged",
        ]
        .contains($0)
      }
    case "tag":
      return rest.isEmpty || rest.contains("-l") || rest.contains("--list")
    case "remote":
      let rsub = rest.first(where: { !$0.hasPrefix("-") }) ?? ""
      return rsub.isEmpty || rsub == "get-url" || rsub == "show"
    case "config":
      return rest.contains(where: {
        ["--get", "--get-all", "--get-regexp", "-l", "--list"].contains($0)
      })
    case "stash":
      return (rest.first ?? "list") == "list" || rest.first == "show"
    case "worktree":
      return rest.first == "list"
    default:
      return false
    }
  }

  private static func isReadOnlyGH(_ args: [String]) -> Bool {
    if args.isEmpty || args.contains("--help") || args.contains("-h")
      || ["--version", "version", "status"].contains(args.first ?? "")
    {
      return true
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
    guard let group = filtered.first else { return true }
    let rest = Array(filtered.dropFirst())
    let sub = rest.first ?? ""
    if group == "auth" && sub == "status" { return true }
    if ["pr", "issue", "run", "repo", "release", "workflow"].contains(group)
      && ["view", "list", "status", "checks", "diff"].contains(sub)
    {
      return true
    }
    if group == "api" {
      var method = "GET"
      var hasField = false
      var bodyText = ""
      var endpoint = ""
      var idx = 0
      while idx < rest.count {
        let tok = rest[idx]
        if tok == "-X" || tok == "--method", idx + 1 < rest.count {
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
        if ["--input"].contains(tok) || tok.hasPrefix("--input=") {
          return false
        }
        if ["-f", "-F", "--field", "--raw-field"].contains(tok), idx + 1 < rest.count {
          hasField = true
          bodyText += " " + rest[idx + 1]
          idx += 2
          continue
        }
        if tok.hasPrefix("--field=") || tok.hasPrefix("--raw-field=") {
          hasField = true
          bodyText += " " + tok
          idx += 1
          continue
        }
        if !tok.hasPrefix("-") && endpoint.isEmpty { endpoint = tok }
        idx += 1
      }
      if endpoint == "graphql" {
        return !bodyText.lowercased().contains("mutation")
      }
      return method == "GET" && !hasField
    }
    return false
  }

  private static func isReadOnlyCurl(_ args: [String]) -> Bool {
    var method = "GET"
    var i = 0
    while i < args.count {
      let tok = args[i]
      if [
        "-o", "--output", "-O", "--remote-name", "-d", "--data", "--data-raw", "--data-binary",
        "--data-urlencode", "-F", "--form", "-T", "--upload-file",
      ].contains(tok)
        || tok.hasPrefix("--output=") || tok.hasPrefix("--data") || tok.hasPrefix("--form=")
      {
        return false
      }
      if tok == "-X" || tok == "--request", i + 1 < args.count {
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
      i += 1
    }
    return method == "GET" || method == "HEAD"
  }

  private static func isReadOnlyGcloud(_ args: [String], fullCommand: String) -> Bool {
    if args.contains("--help") || args.contains("-h") || args.contains("--version") {
      return true
    }
    let nonFlag = args.filter { !$0.hasPrefix("-") }.map { $0.lowercased() }
    let mutatingVerbs: Set<String> = [
      "create", "update", "delete", "destroy", "purge", "reset", "wipe", "start", "stop",
      "restart", "scp", "copy-files", "deploy", "apply", "import", "export", "restore",
    ]
    if nonFlag.contains(where: {
      mutatingVerbs.contains($0) || $0.hasPrefix("add-") || $0.hasPrefix("remove-")
        || $0.hasPrefix("set-")
    }) {
      return false
    }
    if nonFlag.contains("ssh") {
      let lower = fullCommand.lowercased()
      if lower.range(
        of: #"systemctl\s+(?:--\S+\s+)*(?:restart|stop|start|enable|disable|reload|mask|unmask)\b"#,
        options: .regularExpression) != nil
      {
        return false
      }
      let remoteMutations = [
        "rm -", "rm /", "mv ", "cp ", "tee ", "sed -i", "chmod ", "chown ",
        "apt ", "apt-get ", "dpkg -i",
      ]
      return !remoteMutations.contains(where: { lower.contains($0) })
    }
    return nonFlag.contains(where: {
      ["list", "describe", "get-serial-port-output", "get-value", "info", "version"].contains($0)
    })
  }

  private static func isReadOnlyPython(args: [String], fullCommand: String) -> Bool {
    if args.contains("-m") {
      let mod = flagArgument(names: ["-m"], in: args) ?? ""
      if !["json.tool"].contains(mod) { return false }
    }
    let lower = fullCommand.lowercased()
    let writeMarkers = [
      "write_text(", "write_bytes(", ".write(", "os.remove(", "os.unlink(", "os.rename(",
      "os.replace(", "os.mkdir(", "os.makedirs(", "os.chmod(", "os.chown(", "shutil.",
      "systemctl restart", "systemctl stop", "systemctl start", "insert into ", "update ",
      "delete from ", "drop table ", "alter table ",
    ]
    if writeMarkers.contains(where: { lower.contains($0) }) {
      return false
    }
    if lower.range(
      of: #"systemctl\s+(?:--\S+\s+)*(?:restart|stop|start|enable|disable|reload)\b"#,
      options: .regularExpression) != nil
    {
      return false
    }
    if lower.range(
      of: #"open\([^)]*,\s*['"][wax+]"#, options: .regularExpression) != nil
    {
      return false
    }
    return true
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
        limit: limit, owner: flagValue("--owner", in: rest),
        dependsOn: flagValue("--depends-on", in: rest))
    case "task summary":
      return ReadQuery(
        .taskSummary,
        project: flagValue("--project", in: rest) ?? "",
        assignee: flagValue("--assignee", in: rest) ?? "",
        archived: rest.contains("--include-archived"))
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
    case "room list":
      return ReadQuery(
        .rooms,
        scope: flagValue("--kind", in: rest) ?? "",
        project: flagValue("--project", in: rest) ?? "")
    case "room show": return target.isEmpty ? nil : ReadQuery(.room, id: target)
    case "room messages":
      return target.isEmpty
        ? nil : ReadQuery(.roomMessages, id: target, cursor: cursor, limit: limit)
    case "room message": return target.isEmpty ? nil : ReadQuery(.roomMessage, id: target)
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
