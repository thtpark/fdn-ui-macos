import CryptoKit
import Darwin
import Foundation

public struct Proposal: Codable, Identifiable, Hashable, Sendable {
  public enum State: String, Codable, Sendable {
    case prepared, sending, accepted, rejected, uncertain
  }
  public let id: String
  public let binding: IdentityBinding
  public let settings: ConnectionSettings
  public let mutation: Mutation
  public let draftKey: String?
  public let createdAt: Date
  public var state: State
  public var result: JSONValue?
  public var failure: CLIFailure?
  public var warnings: [String]?

  public init(
    binding: IdentityBinding, settings: ConnectionSettings, mutation: Mutation,
    draftKey: String? = nil
  ) {
    self.id = "ui_" + UUID().uuidString.lowercased()
    self.binding = binding
    self.settings = settings
    self.mutation = mutation
    self.draftKey = draftKey
    self.createdAt = Date()
    self.state = .prepared
  }
}

struct PartialDownloadRecord: Codable, Sendable {
  let id: String
  let binding: IdentityBinding
  let declaration: JSONValue
  var source: String
  var offset: Int64
  var chunks: [FileTransferJournal.ChunkReceipt]
}

public actor PrivateStore {
  private let root: URL
  private var activePartials: Set<String> = []
  public init(root: URL) { self.root = root }

  public static var defaultRoot: URL {
    #if os(iOS)
      URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
        .appendingPathComponent("Library/Application Support/FoundationMobile", isDirectory: true)
    #else
      FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FoundationDesktop", isDirectory: true)
    #endif
  }

  public func save(_ proposal: Proposal) throws {
    guard proposal.id.range(of: "^ui_[0-9a-f-]{36}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid local proposal identifier.")
    }
    try write(JSONEncoder().encode(proposal), name: "proposal_\(proposal.id).json")
  }

  public func proposals(binding: IdentityBinding) throws -> [Proposal] {
    try ensureDirectory()
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("proposal_ui_") && $0.pathExtension == "json" }
      .map { try JSONDecoder().decode(Proposal.self, from: read($0)) }
      .filter { $0.binding == binding }
      .sorted { $0.createdAt > $1.createdAt }
  }

  public func saveDiagnostics(_ cache: AgentDiagnosticsCache) throws {
    try cache.validate()
    try write(JSONEncoder().encode(cache), name: diagnosticsName(cache.settings))
  }

  public func diagnostics(settings: ConnectionSettings) throws -> AgentDiagnosticsCache? {
    try ensureDirectory()
    let url = root.appendingPathComponent(try diagnosticsName(settings))
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw fileError("Inspect saved diagnostics")
    }
    let cache = try JSONDecoder().decode(AgentDiagnosticsCache.self, from: read(url))
    guard cache.settings == settings else {
      throw CLIFailure.protocolError("Saved diagnostics belong to another connection.")
    }
    try cache.validate()
    return cache
  }

  private func diagnosticsName(_ settings: ConnectionSettings) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return "diagnostics_" + FileAttachment.digest(try encoder.encode(settings)) + ".json"
  }

  public func saveDraft(_ value: JSONValue, key: String, binding: IdentityBinding) throws {
    try write(value.encoded(), name: draftName(key, binding))
  }
  public func transferDirectory(binding: IdentityBinding) throws -> URL {
    try ensureDirectory()
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let name = "files_" + FileAttachment.digest(try encoder.encode(binding))
    let directory = root.appendingPathComponent(name, isDirectory: true)
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      guard errno == ENOENT, mkdir(directory.path, 0o700) == 0 else {
        throw fileError("Create private transfer directory")
      }
      guard lstat(directory.path, &info) == 0 else { throw fileError("Inspect transfer directory") }
    }
    guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700
    else {
      throw CLIFailure.invalid("Transfer directory must be real, owned and private, not a link.")
    }
    return directory
  }
  public func saveTransfer(_ value: FileTransferJournal) throws {
    guard value.id.range(of: "^ui_[0-9a-f-]{36}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid transfer journal identity.")
    }
    try write(JSONEncoder().encode(value), name: "transfer_" + value.id + ".json")
  }
  public func transfers(binding: IdentityBinding) throws -> [FileTransferJournal] {
    try ensureDirectory()
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("transfer_ui_") && $0.pathExtension == "json" }
      .map { try JSONDecoder().decode(FileTransferJournal.self, from: read($0)) }
      .filter { $0.binding == binding }
  }
  func claimPartial(_ name: String) -> Bool {
    activePartials.insert(name).inserted
  }
  func releasePartial(_ name: String) {
    activePartials.remove(name)
  }
  func isPartialActive(_ name: String) -> Bool {
    activePartials.contains(name)
  }
  func savePartialDownload(_ value: PartialDownloadRecord) throws {
    guard value.id.range(of: "^ui_[0-9a-f-]{36}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid partial download identifier.")
    }
    let fileID = try value.declaration.requiredString("id")
    guard fileID.range(of: "^file_[0-9a-f]{32}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid partial download file identity.")
    }
    try write(JSONEncoder().encode(value), name: partialDownloadName(fileID, value.binding))
  }
  func partialDownload(fileID: String, binding: IdentityBinding) throws -> PartialDownloadRecord? {
    guard fileID.range(of: "^file_[0-9a-f]{32}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid partial download file identity.")
    }
    try ensureDirectory()
    let url = root.appendingPathComponent(try partialDownloadName(fileID, binding))
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw fileError("Inspect partial download record")
    }
    let bytes = try read(url)
    guard let record = try? JSONDecoder().decode(PartialDownloadRecord.self, from: bytes),
      record.binding == binding, record.declaration["id"]?.string == fileID
    else {
      try deletePartialDownload(fileID: fileID, binding: binding)
      return nil
    }
    return record
  }
  func deletePartialDownload(fileID: String, binding: IdentityBinding) throws {
    guard fileID.range(of: "^file_[0-9a-f]{32}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid partial download file identity.")
    }
    let url = root.appendingPathComponent(try partialDownloadName(fileID, binding))
    try ensureDirectory()
    if unlink(url.path) != 0 && errno != ENOENT {
      throw fileError("Remove saved partial download record")
    }
  }
  private func partialDownloadName(_ fileID: String, _ binding: IdentityBinding) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let bytes = try encoder.encode(binding) + Data(fileID.utf8)
    return "partial_download_"
      + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() + ".json"
  }
  public func draft(key: String, binding: IdentityBinding) throws -> JSONValue? {
    try ensureDirectory()
    let url = root.appendingPathComponent(try draftName(key, binding))
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw fileError("Inspect draft")
    }
    return try JSONDecoder().decode(JSONValue.self, from: read(url))
  }
  public func deleteDraft(key: String, binding: IdentityBinding) throws {
    let url = root.appendingPathComponent(try draftName(key, binding))
    try ensureDirectory()
    if unlink(url.path) != 0 && errno != ENOENT { throw fileError("Remove saved draft") }
  }
  public func saveChat(_ conversation: ChatConversation) throws {
    guard conversation.id.range(of: "^chat_[0-9a-f]{32}$", options: .regularExpression) != nil
    else {
      throw CLIFailure.invalid("Invalid chat conversation identifier.")
    }
    let compacted = ChatConversation.compactedForStorage(conversation)
    try write(
      JSONEncoder().encode(compacted), name: "chat_\(compacted.id).json",
      maxBytes: 16 * 1024 * 1024)
  }
  public func chats(binding: IdentityBinding, settings: ConnectionSettings) throws
    -> [ChatConversation]
  {
    try ensureDirectory()
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("chat_chat_") && $0.pathExtension == "json" }
      .compactMap { url -> ChatConversation? in
        guard let data = try? read(url, maxBytes: 16 * 1024 * 1024),
          let decoded = try? JSONDecoder().decode(ChatConversation.self, from: data),
          decoded.binding == binding && decoded.settings == settings
        else {
          return nil
        }
        return ChatConversation.compactedForStorage(decoded)
      }
      .sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
  }
  public func deleteChat(id: String, binding: IdentityBinding, settings: ConnectionSettings) throws
  {
    guard id.range(of: "^chat_[0-9a-f]{32}$", options: .regularExpression) != nil else {
      throw CLIFailure.invalid("Invalid chat conversation identifier.")
    }
    try ensureDirectory()
    let url = root.appendingPathComponent("chat_\(id).json")
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return }
      throw fileError("Inspect saved chat")
    }
    let existing = try JSONDecoder().decode(
      ChatConversation.self, from: read(url, maxBytes: 16 * 1024 * 1024))
    guard existing.binding == binding, existing.settings == settings else {
      throw CLIFailure(
        code: "permission-denied", message: "Chat belongs to another identity or connection.")
    }
    if unlink(url.path) != 0 && errno != ENOENT { throw fileError("Remove saved chat") }
  }
  private func draftName(_ key: String, _ binding: IdentityBinding) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let bytes = try encoder.encode(binding) + Data(key.utf8)
    return "draft_" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() + ".json"
  }

  private func ensureDirectory() throws {
    var info = stat()
    if lstat(root.path, &info) != 0 {
      guard errno == ENOENT else { throw fileError("Inspect private app directory") }
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard lstat(root.path, &info) == 0 else { throw fileError("Inspect created app directory") }
    }
    guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700
    else {
      throw CLIFailure(
        code: "permission-denied",
        message:
          "The app data directory must be a real owner-only directory (0700). It was not adopted or chmodded."
      )
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var directory = root
    try directory.setResourceValues(values)
    #if os(iOS)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: root.path)
    #endif
  }

  private func read(_ url: URL, maxBytes: Int = 4 * 1024 * 1024) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw fileError("Open private record") }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw fileError("Inspect private record") }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600,
      info.st_size <= Int64(maxBytes)
    else {
      throw CLIFailure(
        code: "permission-denied",
        message: "Private records must be bounded, owner-only regular files (0600), not links.")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let data = try handle.readToEnd() else { return Data() }
    guard data.count <= maxBytes else {
      throw CLIFailure.invalid("Private record exceeded \(maxBytes / (1024 * 1024)) MiB.")
    }
    return data
  }

  private func write(_ data: Data, name: String, maxBytes: Int = 4 * 1024 * 1024) throws {
    try ensureDirectory()
    guard data.count <= maxBytes else {
      throw CLIFailure.invalid("Private record exceeded \(maxBytes / (1024 * 1024)) MiB.")
    }
    let destination = root.appendingPathComponent(name)
    var info = stat()
    if lstat(destination.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
        info.st_mode & 0o777 == 0o600
      else {
        throw CLIFailure(
          code: "permission-denied", message: "Refusing to overwrite an unsafe private record.")
      }
    } else if errno != ENOENT {
      throw fileError("Inspect private destination")
    }
    let temporary = root.appendingPathComponent(".write-\(UUID().uuidString)")
    let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw fileError("Create private record") }
    var descriptor: Int32? = fd
    do {
      try data.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else {
          throw CLIFailure.invalid("Refusing to persist an empty private record.")
        }
        var offset = 0
        while offset < bytes.count {
          let count = Darwin.write(
            fd, base.advanced(by: offset), bytes.count - offset)
          if count < 0 && errno == EINTR { continue }
          guard count > 0 else { throw fileError("Write private record") }
          offset += count
        }
      }
      guard fsync(fd) == 0 else { throw fileError("Persist private record") }
      let closed = close(fd)
      descriptor = nil
      guard closed == 0 else { throw fileError("Close private record") }
      guard rename(temporary.path, destination.path) == 0 else {
        throw fileError("Commit private record")
      }
      let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
      guard directory >= 0 else { throw fileError("Open app directory for persistence") }
      let synced = fsync(directory)
      close(directory)
      guard synced == 0 else { throw fileError("Persist app directory") }
    } catch {
      if let descriptor { close(descriptor) }
      if unlink(temporary.path) != 0 && errno != ENOENT {
        throw CLIFailure(
          code: "storage",
          message: "Private record write failed and its exact temporary file could not be removed.")
      }
      throw error
    }
  }

  private func fileError(_ action: String) -> CLIFailure {
    .init(code: "storage", message: "\(action) failed: \(String(cString: strerror(errno))).")
  }
}

extension PrivateStore {
  private struct HistoryScope: Codable, Equatable {
    let settings: ConnectionSettings
    let binding: IdentityBinding
  }

  private struct HistoryCache: Codable {
    let scope: HistoryScope
    var pages: [SavedHistoryPage]
  }

  private static let historyScopeFile = "version-history-scope.json"
  private static let historyFile = "version-history.json"
  private static let historyBytes = 2 * 1024 * 1024

  // Connection setup checks only this small identity record, never the saved archive.
  private func activeHistoryScope() -> HistoryScope? {
    guard let data = try? read(root.appendingPathComponent(Self.historyScopeFile), maxBytes: 16384)
    else { return nil }
    return try? JSONDecoder().decode(HistoryScope.self, from: data)
  }

  private func readHistoryCache() -> HistoryCache? {
    guard let data = try? read(root.appendingPathComponent(Self.historyFile), maxBytes: Self.historyBytes),
      let cache = try? JSONDecoder().decode(HistoryCache.self, from: data),
      cache.pages.count <= 12 else { return nil }
    return cache
  }

  // Retain only the last authenticated device/account for this private app root.
  // A changed identity invalidates pages even if the profile path stayed the same.
  func bindHistory(settings: ConnectionSettings, binding: IdentityBinding) throws {
    try ensureDirectory()
    let scope = HistoryScope(settings: settings, binding: binding)
    guard activeHistoryScope() != scope else { return }
    try write(JSONEncoder().encode(scope), name: Self.historyScopeFile, maxBytes: 16384)
  }

  func saveHistory(_ page: FoundationVersionHistory, query: ReadQuery,
    settings: ConnectionSettings, binding: IdentityBinding) throws {
    try ensureDirectory()
    guard query.kind == .serverHistory, query.search == nil, !page.entries.isEmpty,
      let scope = activeHistoryScope(), scope.settings == settings, scope.binding == binding
    else { return }
    try page.validate(query)
    let old = readHistoryCache()
    var cache = HistoryCache(scope: scope, pages: old?.scope == scope ? old?.pages ?? [] : [])
    cache.pages.removeAll { $0.query == query }
    cache.pages.insert(.init(id: UUID(), savedAt: Date(), report: page, query: query), at: 0)
    cache.pages = Array(cache.pages.prefix(12))
    while !cache.pages.isEmpty {
      let data = try JSONEncoder().encode(cache)
      if data.count <= Self.historyBytes {
        try write(data, name: Self.historyFile, maxBytes: Self.historyBytes)
        break
      }
      cache.pages.removeLast()
    }
  }

  func savedHistory(settings: ConnectionSettings, binding: IdentityBinding?) -> [SavedHistoryPage] {
    guard (try? ensureDirectory()) != nil,
      let scope = activeHistoryScope(), scope.settings == settings,
      binding == nil || binding == scope.binding, let cache = readHistoryCache(),
      cache.scope == scope else { return [] }
    return cache.pages.filter {
      $0.query.kind == .serverHistory && (try? $0.report.validate($0.query)) != nil
    }
  }
}
