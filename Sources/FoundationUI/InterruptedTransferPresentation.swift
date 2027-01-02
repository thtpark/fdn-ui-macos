import Foundation
import FoundationCore

struct InterruptedTransferPresentation: Equatable, Sendable {
  enum Direction: String, Equatable, Sendable {
    case upload
    case download
    case unknown

    init(raw: String) {
      switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      case "upload": self = .upload
      case "download": self = .download
      default: self = .unknown
      }
    }

    var badgeTitle: String {
      switch self {
      case .upload: "Upload"
      case .download: "Download"
      case .unknown: "Transfer"
      }
    }

    var symbolName: String {
      switch self {
      case .upload: "arrow.up.circle.fill"
      case .download: "arrow.down.circle.fill"
      case .unknown: "exclamationmark.arrow.triangle.2.circlepath"
      }
    }

    var sortRank: Int {
      switch self {
      case .upload: 0
      case .download: 1
      case .unknown: 2
      }
    }

    var voiceOverPrefix: String {
      switch self {
      case .upload: "Interrupted upload"
      case .download: "Interrupted download"
      case .unknown: "Interrupted transfer"
      }
    }

    var actionNoun: String {
      switch self {
      case .upload: "upload"
      case .download: "download"
      case .unknown: "transfer"
      }
    }

    var reconcileButtonTitle: String {
      switch self {
      case .upload: "Reconcile Upload"
      case .download: "Reconcile Download"
      case .unknown: "Reconcile Transfer"
      }
    }

    var sharedLibraryReconcileButtonTitle: String {
      switch self {
      case .upload: "Reconcile original upload"
      case .download: "Reconcile original download"
      case .unknown: "Reconcile original transfer"
      }
    }
  }

  enum SafeReasonCategory: String, CaseIterable, Equatable, Sendable {
    case storageLimit =
      "Transfer stopped because storage space or the file size limit was exceeded."
    case verification =
      "Transfer verification or receipt check failed; local details hidden."
    case accessDenied =
      "Access or authentication was denied during transfer; private details hidden."
    case localFileUnavailable =
      "Local transfer file could not be accessed; private path details hidden."
    case connectionOrRelay =
      "Connection or relay error interrupted the transfer; private details hidden."
    case fallback =
      "Transfer failed; diagnostic details hidden to protect private paths or credentials."
  }

  struct RowEntry: Identifiable, Sendable {
    let journal: FileTransferJournal
    let presentation: InterruptedTransferPresentation
    var id: String { journal.id }
  }

  static let maxReasonCharacters = 180
  static let maxFileNameCharacters = 64
  static let absentReasonFallback = "Interrupted before completion; no failure reason recorded."
  static let safeErrorFallback = "Transfer failed; reconcile to check status."
  static let unsafeReasonFallback = SafeReasonCategory.fallback.rawValue

  let direction: Direction
  let fileName: String
  let displayTitle: String
  let fullFileName: String
  let reason: String
  let hasRecordedFailure: Bool
  let accessibilitySummaryLabel: String
  let reconcileAccessibilityLabel: String

  init(
    journal: FileTransferJournal,
    retryFailureOverride: String? = nil,
    duplicateOrdinal: Int? = nil,
    duplicateTotal: Int? = nil
  ) {
    let resolvedDirection = Direction(raw: journal.direction)
    self.direction = resolvedDirection
    let resolvedFullName = Self.sanitizeFullFileName(from: journal)
    let resolvedCompactName = Self.abbreviateFileName(resolvedFullName)
    self.fullFileName = resolvedFullName
    self.fileName = resolvedCompactName

    let resolvedDisplayTitle: String
    if let ordinal = duplicateOrdinal, let total = duplicateTotal, total > 1 {
      resolvedDisplayTitle = "\(resolvedCompactName) (\(ordinal) of \(total))"
    } else {
      resolvedDisplayTitle = resolvedCompactName
    }
    self.displayTitle = resolvedDisplayTitle

    let candidateReason: String?
    if let override = retryFailureOverride,
      !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      candidateReason = override
    } else {
      candidateReason = journal.failure
    }

    let sanitized = Self.sanitizeFailureReason(candidateReason)
    self.reason = sanitized.text
    self.hasRecordedFailure = sanitized.hasRecordedFailure
    self.accessibilitySummaryLabel =
      "\(resolvedDirection.voiceOverPrefix), \(resolvedDisplayTitle). \(sanitized.text)"
    self.reconcileAccessibilityLabel =
      "Reconcile \(resolvedDirection.actionNoun) for \(resolvedDisplayTitle)"
  }

  static func entries(
    for journals: [FileTransferJournal],
    retryFailures: [String: String] = [:]
  ) -> [RowEntry] {
    let ordered = sorted(journals: journals)
    struct DisambiguationKey: Hashable {
      let direction: Direction
      let compactName: String
    }
    var totals: [DisambiguationKey: Int] = [:]
    let keys: [DisambiguationKey] = ordered.map { journal in
      let key = DisambiguationKey(
        direction: Direction(raw: journal.direction),
        compactName: sanitizeFileName(from: journal)
      )
      totals[key, default: 0] += 1
      return key
    }
    var seen: [DisambiguationKey: Int] = [:]
    return zip(ordered, keys).map { journal, key in
      let total = totals[key] ?? 1
      let ordinal = (seen[key] ?? 0) + 1
      seen[key] = ordinal
      let presentation = InterruptedTransferPresentation(
        journal: journal,
        retryFailureOverride: retryFailures[journal.id],
        duplicateOrdinal: total > 1 ? ordinal : nil,
        duplicateTotal: total > 1 ? total : nil
      )
      return RowEntry(journal: journal, presentation: presentation)
    }
  }

  static func sorted(journals: [FileTransferJournal]) -> [FileTransferJournal] {
    journals
      .filter { !$0.complete }
      .sorted { lhs, rhs in
        let lhsName = sanitizeFullFileName(from: lhs)
        let rhsName = sanitizeFullFileName(from: rhs)
        let nameOrder = lhsName.localizedStandardCompare(rhsName)
        if nameOrder != .orderedSame {
          return nameOrder == .orderedAscending
        }
        let lhsRank = Direction(raw: lhs.direction).sortRank
        let rhsRank = Direction(raw: rhs.direction).sortRank
        if lhsRank != rhsRank {
          return lhsRank < rhsRank
        }
        return lhs.id < rhs.id
      }
  }

  static func reconcileDisabledNotice(
    preview: Bool,
    connected: Bool,
    actorMode: String?
  ) -> String {
    if preview {
      return "Preview mode — file reconciliation is disabled."
    }
    if !connected {
      return "Connect in manual mode to reconcile interrupted transfers."
    }
    if actorMode != "manual" {
      return "Switch to manual mode to reconcile interrupted transfers."
    }
    return "Manual writes are currently unavailable."
  }

  static func reconcileAccessibilityHint(
    for presentation: InterruptedTransferPresentation,
    canReconcile: Bool,
    preview: Bool,
    writing: Bool
  ) -> String {
    if canReconcile {
      return "Resumes or verifies this interrupted \(presentation.direction.actionNoun)."
    }
    if preview {
      return "Unavailable in preview mode."
    }
    if writing {
      return "Wait for the active operation to finish."
    }
    return "Requires an active connection in manual mode."
  }

  static func sanitizeFullFileName(from journal: FileTransferJournal) -> String {
    let rawDeclarationName = journal.declaration["name"]?.string?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let rawFileName = journal.file?["name"]?.string?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let hasDeclarationName = (rawDeclarationName?.isEmpty == false)
    let hasFileName = (rawFileName?.isEmpty == false)
    if let rawDeclarationName, hasDeclarationName {
      let sanitizedDeclaration = sanitizeFullFileNameString(rawDeclarationName)
      guard sanitizedDeclaration != "Unnamed file" else {
        return "Unnamed file"
      }
      if let rawFileName, hasFileName, sanitizeFullFileNameString(rawFileName) == "Unnamed file" {
        return "Unnamed file"
      }
      return sanitizedDeclaration
    }
    if let rawFileName, hasFileName {
      return sanitizeFullFileNameString(rawFileName)
    }
    return "Unnamed file"
  }

  static func sanitizeFileName(from journal: FileTransferJournal) -> String {
    abbreviateFileName(sanitizeFullFileName(from: journal))
  }

  static func sanitizeFullFileNameString(_ raw: String) -> String {
    let flattened = collapseWhitespace(raw)
    guard !flattened.isEmpty,
      !flattened.hasSuffix("/"),
      !flattened.hasSuffix("\\"),
      !matchesRegex(encodedPathSeparatorRegex, in: flattened),
      !containsExplicitCredentialOrInternalIdentifier(in: flattened)
    else {
      return "Unnamed file"
    }
    let components = flattened.split { $0 == "/" || $0 == "\\" }
      .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard let leaf = components.last,
      leaf != ".",
      leaf != "..",
      !leaf.hasPrefix("."),
      !leaf.hasPrefix("ui_"),
      !leaf.hasPrefix("source_ui_"),
      !leaf.hasPrefix("transfer_ui_"),
      !leaf.hasPrefix("proposal_ui_"),
      !leaf.hasPrefix("partial_download_"),
      !leaf.hasPrefix("draft_"),
      !leaf.hasPrefix("files_"),
      !containsExplicitCredentialOrInternalIdentifier(in: leaf)
    else {
      return "Unnamed file"
    }
    return leaf
  }

  static func abbreviateFileName(_ safeName: String, limit: Int = maxFileNameCharacters) -> String {
    guard safeName != "Unnamed file", safeName.count > limit, limit >= 16 else {
      return safeName
    }
    let headCount = limit == maxFileNameCharacters ? 36 : max(8, (limit - 1) * 36 / 60)
    let tailCount = limit == maxFileNameCharacters ? 24 : max(6, limit - 1 - headCount)
    let head = String(safeName.prefix(headCount)).trimmingCharacters(in: .whitespaces)
    let tail = String(safeName.suffix(tailCount)).trimmingCharacters(in: .whitespaces)
    return "\(head)…\(tail)"
  }

  static func sanitizeFileNameString(_ raw: String) -> String {
    abbreviateFileName(sanitizeFullFileNameString(raw))
  }

  static func redactedFileRecordForDisplay(_ value: JSONValue) -> JSONValue {
    guard var object = value.object else { return value }
    let rawName = object["name"]?.string ?? ""
    let safeFullName = sanitizeFullFileNameString(rawName)
    guard safeFullName != rawName else { return value }
    object["name"] = .string(safeFullName)
    return .object(object)
  }

  static func safeDisplayFileItem(for item: SharedFileItem) -> SharedFileItem {
    let safeFullName = sanitizeFullFileNameString(item.name)
    guard safeFullName != item.name else { return item }
    let redacted = redactedFileRecordForDisplay(item.raw)
    return SharedFileItem(redacted) ?? item
  }

  static func safeKindDescription(for item: SharedFileItem, fullSafeName: String? = nil) -> String {
    let resolvedSafeName = fullSafeName ?? sanitizeFullFileNameString(item.name)
    guard resolvedSafeName == "Unnamed file" else {
      return item.kindDescription
    }
    let lowerMime = item.mediaType.lowercased()
    if lowerMime == "application/pdf" { return "PDF Document" }
    if lowerMime == "text/plain" { return "Plain Text" }
    if lowerMime == "text/markdown" { return "Markdown Document" }
    if lowerMime == "text/csv" { return "CSV Spreadsheet" }
    if lowerMime == "application/json" { return "JSON File" }
    if lowerMime.hasPrefix("image/") { return "Image" }
    if lowerMime.hasPrefix("video/") { return "Video" }
    if lowerMime.hasPrefix("text/") { return "Document" }
    return "Document"
  }

  static func deleteConfirmationButtonTitle(for item: SharedFileItem) -> String {
    let safeName = sanitizeFullFileNameString(item.name)
    return "Delete \"\(safeName)\""
  }

  static func deleteConfirmationMessage(for item: SharedFileItem) -> String {
    let safeName = sanitizeFullFileNameString(item.name)
    return
      "Deletes stored content for \(safeName). Immutable attachment references and receipts remain."
  }

  static func filteredFileItems(
    from rawItems: [JSONValue],
    location: SharedFileLocation = .all,
    search: String = "",
    sort: SharedFileSortField = .date,
    ascending: Bool = false,
    actorID: String? = nil,
    nameFor: (String?) -> String = { $0 ?? "" }
  ) -> [SharedFileItem] {
    filteredFileItems(
      from: SharedFileItem.items(from: rawItems),
      location: location,
      search: search,
      sort: sort,
      ascending: ascending,
      actorID: actorID,
      nameFor: nameFor
    )
  }

  static func filteredFileItems(
    from items: [SharedFileItem],
    location: SharedFileLocation = .all,
    search: String = "",
    sort: SharedFileSortField = .date,
    ascending: Bool = false,
    actorID: String? = nil,
    nameFor: (String?) -> String = { $0 ?? "" }
  ) -> [SharedFileItem] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let matched = items.filter { item in
      guard item.matches(location: location, actorID: actorID) else { return false }
      guard !query.isEmpty else { return true }
      let fullSafeName = sanitizeFullFileNameString(item.name)
      let safeKind = safeKindDescription(for: item, fullSafeName: fullSafeName)
      return fullSafeName.localizedCaseInsensitiveContains(query)
        || item.id.localizedCaseInsensitiveContains(query)
        || safeKind.localizedCaseInsensitiveContains(query)
        || nameFor(item.ownerID).localizedCaseInsensitiveContains(query)
        || (!item.transferTo.isEmpty
          && nameFor(item.transferTo).localizedCaseInsensitiveContains(query))
    }
    return matched.sorted { lhs, rhs in
      let lhsSafeName = sanitizeFullFileNameString(lhs.name)
      let rhsSafeName = sanitizeFullFileNameString(rhs.name)
      let ordered: Bool
      switch sort {
      case .date:
        if lhs.effectiveTimestamp != rhs.effectiveTimestamp {
          ordered = lhs.effectiveTimestamp < rhs.effectiveTimestamp
        } else {
          let cmp = lhsSafeName.localizedStandardCompare(rhsSafeName)
          ordered = cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
        }
      case .name:
        let cmp = lhsSafeName.localizedStandardCompare(rhsSafeName)
        ordered = cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
      case .size:
        if lhs.size != rhs.size {
          ordered = lhs.size < rhs.size
        } else {
          let cmp = lhsSafeName.localizedStandardCompare(rhsSafeName)
          ordered = cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
        }
      case .kind:
        let lhsKind = safeKindDescription(for: lhs, fullSafeName: lhsSafeName)
        let rhsKind = safeKindDescription(for: rhs, fullSafeName: rhsSafeName)
        let cmp = lhsKind.localizedStandardCompare(rhsKind)
        if cmp != .orderedSame {
          ordered = cmp == .orderedAscending
        } else {
          let nameCmp = lhsSafeName.localizedStandardCompare(rhsSafeName)
          ordered = nameCmp == .orderedSame ? lhs.id < rhs.id : nameCmp == .orderedAscending
        }
      }
      return ascending ? ordered : !ordered
    }
  }

  static func sanitizeErrorText(_ raw: String) -> String {
    let result = sanitizeFailureReason(raw)
    return result.hasRecordedFailure ? result.text : safeErrorFallback
  }

  static func sanitizeFailureReason(_ raw: String?) -> (text: String, hasRecordedFailure: Bool) {
    guard let raw else {
      return (absentReasonFallback, false)
    }
    let flattened = collapseWhitespace(raw)
    guard !flattened.isEmpty else {
      return (absentReasonFallback, false)
    }
    if flattened == absentReasonFallback {
      return (absentReasonFallback, false)
    }
    if SafeReasonCategory(rawValue: flattened) != nil || flattened == safeErrorFallback {
      return (flattened, true)
    }
    if containsUnsafeDiagnosticContent(in: flattened) {
      return (categorizedSafeReason(for: flattened).rawValue, true)
    }
    return (truncateReason(flattened, limit: maxReasonCharacters), true)
  }

  static func categorizedSafeReason(for raw: String) -> SafeReasonCategory {
    let lower = raw.lowercased()
    if lower.contains("no space left")
      || lower.contains("disk full")
      || lower.contains("quota")
      || lower.contains("too large")
      || lower.contains("exceeds 1 gib")
      || lower.contains("limited to 1 gib")
    {
      return .storageLimit
    }
    if lower.contains("sha-256")
      || lower.contains("sha256")
      || lower.contains("checksum")
      || lower.contains("digest")
      || lower.contains("receipt rejected")
      || lower.contains("receipt omitted")
      || lower.contains("receipt does not match")
      || lower.contains("does not match")
      || lower.contains("verification failed")
    {
      return .verification
    }
    if lower.contains("permission denied")
      || lower.contains("operation not permitted")
      || lower.contains("don’t have permission")
      || lower.contains("don't have permission")
      || lower.contains("access denied")
      || lower.contains("unauthorized")
      || lower.contains("forbidden")
      || lower.contains("authentication")
      || matchesRegex(httpAuthDeniedRegex, in: lower)
    {
      return .accessDenied
    }
    if lower.contains("no such file")
      || lower.contains("not found")
      || lower.contains("missing")
      || lower.contains("couldn’t be opened")
      || lower.contains("couldn't be opened")
      || lower.contains("does not exist")
      || lower.contains("doesn't exist")
      || lower.contains("open transfer file")
      || lower.contains("inspect local")
      || lower.contains("inspect downloaded")
      || lower.contains("staging")
    {
      return .localFileUnavailable
    }
    if lower.contains("timed out")
      || lower.contains("timeout")
      || lower.contains("offline")
      || lower.contains("network")
      || lower.contains("connection")
      || lower.contains("relay")
      || lower.contains("unreachable")
      || lower.contains("unavailable")
      || lower.contains("chunk upload failed")
      || lower.contains("write failed")
      || matchesRegex(httpGatewayFailureRegex, in: lower)
    {
      return .connectionOrRelay
    }
    return .fallback
  }

  private static func truncateReason(_ text: String, limit: Int) -> String {
    guard text.count > limit, limit > 8 else { return text }
    let budget = limit - 1
    let prefix = String(text.prefix(budget))
    if let spaceIdx = prefix.lastIndex(of: " "),
      prefix.distance(from: prefix.startIndex, to: spaceIdx) >= max(16, budget - 28)
    {
      let candidate = String(prefix[..<spaceIdx])
        .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:")))
      if !candidate.isEmpty {
        return candidate + "…"
      }
    }
    return prefix.trimmingCharacters(in: .whitespaces) + "…"
  }

  private static func collapseWhitespace(_ raw: String) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(raw.unicodeScalars.count)
    var lastWasSpace = true
    for scalar in raw.unicodeScalars {
      if CharacterSet.whitespacesAndNewlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
      {
        if !lastWasSpace {
          scalars.append(" ")
          lastWasSpace = true
        }
      } else {
        scalars.append(scalar)
        lastWasSpace = false
      }
    }
    return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static let allowedSlashTermsRegex: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"\b(?:bytes/offset|size/sha-256|http/(?:1\.[01]|2(?:\.0)?|3)|tcp/ip|tls/ssl|i/o)\b"#,
    options: [.caseInsensitive]
  )

  private static let httpAuthDeniedRegex: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"\b(?:http(?:/\d(?:\.\d)?)?\s+|status\s*[:=]?\s*)(?:401|403)\b"#,
    options: [.caseInsensitive]
  )

  private static let httpGatewayFailureRegex: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"\b(?:http(?:/\d(?:\.\d)?)?\s+|status\s*[:=]?\s*)(?:502|503|504)\b"#,
    options: [.caseInsensitive]
  )

  private static let explicitCredentialAndIdentifierRegexes: [NSRegularExpression] = {
    let specs: [(String, NSRegularExpression.Options)] = [
      (#"-----BEGIN [A-Z0-9 ]*KEY-----"#, []),
      (
        #"(?<![A-Za-z0-9])(?:ssh-(?:rsa|ed25519|dss)|ecdsa-sha2-nistp\d+)(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (#"(?<![A-Za-z0-9])(?:file|https?|ftp|sftp|ssh|ws|wss):"#, [.caseInsensitive]),
      (#"[^\s/:@]+:[^\s/@]+@[^\s/@]+"#, []),
      (#"[^\s/@]+@(?![1-9]\d*x\.[A-Za-z0-9]+(?=$|[\s/\\]))[^\s/@]+\.[A-Za-z]{2,}"#, []),
      (
        #"(?<![A-Za-z0-9])(?:proxy-authorization|www-authenticate|proxy-authenticate|set-cookie|x-api-key|x-goog-api-key|x-auth-token|x-access-token|x-session-token|x-csrf-token|x-xsrf-token|private-token)(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])(?:bearer|dpop|oauth|oauth2|apikey|ntlm|aws4-hmac-sha256)(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])(?:negotiate|authorization)(?:(?:\s+|%20)\S+|\s*[:=]|%3[aA]|%3[dD])"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])basic(?:%20\S+|\s*[:=]|%3[aA]|%3[dD])"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])(?!Basic\b)[Bb][Aa][Ss][Ii][Cc]\s+\S+"#,
        []
      ),
      (
        #"(?<![A-Za-z0-9])Basic\s+(?!(?:[A-Z][a-z]{2,}|Q[1-4])(?:\s+(?:[A-Z][a-z]{1,}|for|and|of|in|to|on|with|Q[1-4]|v\d+|\d{1,4}|\(\d{1,4}\)|-))*\.[A-Za-z0-9]{2,8}$)\S+"#,
        []
      ),
      (
        #"(?<![A-Za-z0-9])digest(?:(?:\s+|%20)[A-Za-z0-9_-]+\s*(?:=|%3[dD])|\s*(?:[:=]|%3[aA]|%3[dD])\s*\S+)"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])(?:private[_ -]?key|ssh[_ -]?key|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|id[_ -]?token|auth[_ -]?token|session[_ -]?token|client[_ -]?secret|bootstrap[_ -]?url|passphrase|password|passwd|pwd|secret|secrets|token|tokens|cookie|cookies|credential|credentials)(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (
        #"--(?:private[_-]?key|ssh[_-]?key|api[_-]?key|apikey|access[_-]?token|refresh[_-]?token|id[_-]?token|auth[_-]?token|session[_-]?token|client[_-]?secret|bootstrap[_-]?url|passphrase|password|passwd|pwd|secret|token|credential|credentials|identity[_-]?file|bearer|auth|cookie)(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (
        #"(?:[?&]|(?<![A-Za-z0-9]))(?:private[_-]?key|ssh[_-]?key|api[_-]?key|apikey|access[_-]?token|refresh[_-]?token|id[_-]?token|auth[_-]?token|session[_-]?token|client[_-]?secret|bootstrap|bootstrap[_-]?url|passphrase|password|passwd|pwd|secret|token|credential|credentials|sig|signature|auth|bearer|x-amz-[a-z0-9-]+|x-goog-[a-z0-9-]+)(?![A-Za-z0-9])["']?\s*[:=]"#,
        [.caseInsensitive]
      ),
      (
        #"(?<![A-Za-z0-9])(?:eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|sk-[A-Za-z0-9_-]+|(?:sk|rk)_(?:live|test)_[A-Za-z0-9_-]+|whsec_[A-Za-z0-9_-]+|gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|glpat-[A-Za-z0-9_-]+|AIza[0-9A-Za-z_-]+|AKIA[0-9A-Z]+|ASIA(?=[0-9A-Z]*[0-9])[0-9A-Z]+|xox[baprs]-[A-Za-z0-9-]+|tok_[A-Za-z0-9_-]+|fdn_[A-Za-z0-9_-]+)(?![A-Za-z0-9])"#,
        []
      ),
      (
        #"(?<![A-Za-z0-9])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![A-Za-z0-9])"#,
        [.caseInsensitive]
      ),
      (
        #"(?:(?<![A-Za-z0-9])(?:ui_[0-9a-f-]{8,}|(?:file|op|agent|task|run|message|room|room_message|project|worklog|comment|invocation|occurrence|responsibility|publication|publication_version|workspace|session|assistance|permission_request|auth_request|device|note)_[0-9a-f]{12,}|source_ui_[0-9a-f-]+|transfer_ui_[0-9a-f-]+(?:\.json)?|proposal_ui_[0-9a-f-]+(?:\.json)?|partial_download_[0-9a-f_-]+(?:\.json)?|draft_[0-9a-f]{12,}(?:\.json)?|files_[0-9a-f]{12,}|NSCocoaErrorDomain|NSPOSIXErrorDomain|NSURLErrorDomain|NSFilePath)(?![A-Za-z0-9])|(?<![A-Za-z0-9])\.(?:foundation|partial_ui_[0-9a-f-]+|download_[0-9a-f-]+))"#,
        [.caseInsensitive]
      ),
    ]
    return specs.compactMap { try? NSRegularExpression(pattern: $0.0, options: $0.1) }
  }()

  private static let encodedPathSeparatorRegex: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"%(?:2[fF]|5[cC])"#,
    options: []
  )

  private static let diagnosticPathAndFileRegexes: [NSRegularExpression] = {
    let specs: [(String, NSRegularExpression.Options)] = [
      (#"(?:^|[\s"'“(])~"#, []),
      (#"%(?:2[fF]|5[cC])"#, []),
      (#"\b[A-Za-z]:(?=[\\/]|[A-Za-z])"#, []),
      (
        #"(?:"[^"]*"|“[^”]*”|`[^`]*`|(?<![A-Za-z0-9])‘[^’]*’|(?<![A-Za-z0-9])'[^']*'(?![A-Za-z0-9]))"#,
        []
      ),
      (#"(?:[A-Za-z0-9_-]\.[A-Za-z]{2,10}\b|(?:^|[\s([<{])\.[A-Za-z][A-Za-z0-9._-]*)"#, []),
      (
        #"(?:\$(?:HOME|TMPDIR)\b|%(?:USERPROFILE|APPDATA|LOCALAPPDATA)%|\b(?:CoreSimulator|Application Support|Group Containers|Mobile Documents|TemporaryItems)\b)"#,
        [.caseInsensitive]
      ),
    ]
    return specs.compactMap { try? NSRegularExpression(pattern: $0.0, options: $0.1) }
  }()

  private static func matchesRegex(_ regex: NSRegularExpression?, in text: String) -> Bool {
    guard let regex else { return false }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.firstMatch(in: text, options: [], range: range) != nil
  }

  static func containsExplicitCredentialOrInternalIdentifier(in text: String) -> Bool {
    explicitCredentialAndIdentifierRegexes.contains { matchesRegex($0, in: text) }
  }

  private static func containsUnsafeDiagnosticContent(in flattened: String) -> Bool {
    if flattened.contains("\\") {
      return true
    }
    if flattened.contains("/") {
      var stripped = flattened
      if let allowedSlashTermsRegex {
        let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
        stripped = allowedSlashTermsRegex.stringByReplacingMatches(
          in: stripped, options: [], range: range, withTemplate: " ")
      }
      if stripped.contains("/") {
        return true
      }
    }
    if containsExplicitCredentialOrInternalIdentifier(in: flattened) {
      return true
    }
    return diagnosticPathAndFileRegexes.contains { matchesRegex($0, in: flattened) }
  }
}
