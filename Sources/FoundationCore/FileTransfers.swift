import CryptoKit
import Darwin
import Foundation

public struct FileTransferJournal: Codable, Identifiable, Sendable {
  public struct ChunkReceipt: Codable, Sendable {
    public let offset: Int64
    public let size: Int
    public let sha256: String
    public let operationID: String
  }
  public let id: String
  public let binding: IdentityBinding
  public let settings: ConnectionSettings
  public let direction: String
  public var declaration: JSONValue
  public var source: String?
  public var file: JSONValue?
  public var offset: Int64 = 0
  public var pending: Mutation?
  public var operationID: String?
  public var chunks: [ChunkReceipt] = []
  public var complete = false
  public var receipt: JSONValue?
  public var failure: String?
}

@MainActor
final class FileTransferDriver {
  let store: PrivateStore
  let client: any AgentCLI
  let binding: IdentityBinding
  let settings: ConnectionSettings
  let validate: @MainActor () async throws -> Void
  var afterFinalizeLinkBeforeStageCleanup: (() throws -> Void)?

  init(
    store: PrivateStore, client: any AgentCLI, binding: IdentityBinding,
    settings: ConnectionSettings, validate: @escaping @MainActor () async throws -> Void
  ) {
    self.store = store
    self.client = client
    self.binding = binding
    self.settings = settings
    self.validate = validate
  }

  private func save(_ journal: FileTransferJournal) async throws {
    try await store.saveTransfer(journal)
  }

  private func step(_ mutation: Mutation, journal: inout FileTransferJournal) async throws
    -> JSONValue
  {
    try Task.checkCancellation()
    try await validate()
    if let pending = journal.pending {
      guard pending == mutation, journal.operationID != nil else {
        throw CLIFailure.invalid(
          "Reconcile the retained exact transfer operation before advancing.")
      }
    } else {
      journal.pending = mutation
      journal.operationID = "ui_" + UUID().uuidString.lowercased()
      try await save(journal)
    }
    guard let operation = journal.operationID else {
      throw CLIFailure.protocolError("Transfer omitted its retained operation.")
    }
    if mutation.kind == .fileDownloaded {
      guard let path = mutation.localFilePath else {
        throw CLIFailure.invalid("Retain a usable local file before sending a download receipt.")
      }
      try await persistVerified(URL(fileURLWithPath: path), against: mutation.body)
    }
    let response = try await client.mutate(mutation, operationID: operation)
    guard response.operationID == operation else {
      throw CLIFailure.protocolError("Transfer acknowledgement belongs to another operation.")
    }
    switch mutation.kind {
    case .fileBegin:
      let file = try FileAttachment(response.data)
      guard file.name == journal.declaration["name"]?.string,
        file.sha256 == journal.declaration["sha256"]?.string,
        file.size == journal.declaration["size"]?.integer,
        file.mediaType == journal.declaration["media_type"]?.string,
        ["uploading", "ready"].contains(response.data["state"]?.string ?? "")
      else {
        throw CLIFailure.protocolError("Staged file does not match the original declaration.")
      }
      journal.file = response.data
      journal.offset = response.data["uploaded_bytes"]?.integer ?? 0
      journal.complete = response.data["state"]?.string == "ready"
    case .filePutChunk:
      guard let data = mutation.body["data"]?.string.flatMap({ Data(base64Encoded: $0) }),
        let offset = mutation.body["offset"]?.integer,
        response.data["file_id"]?.string == mutation.target,
        response.data["uploaded_bytes"]?.integer == offset + Int64(data.count)
      else {
        throw CLIFailure.protocolError("Chunk receipt does not match the exact bytes/offset.")
      }
      journal.offset = offset + Int64(data.count)
      journal.chunks.append(
        .init(
          offset: offset, size: data.count,
          sha256: FileAttachment.digest(data), operationID: operation))
    case .fileFinalize:
      let file = try FileAttachment(response.data)
      guard file.id == journal.file?.id, file.sha256 == journal.declaration["sha256"]?.string,
        file.size == journal.declaration["size"]?.integer, response.data["state"]?.string == "ready"
      else { throw CLIFailure.protocolError("Finalized file does not match its immutable upload.") }
      journal.file = response.data
      journal.complete = true
    case .fileDownloaded:
      guard response.data["file_id"]?.string == mutation.target,
        response.data["reader_id"]?.string == binding.agentID,
        response.data["sha256"] == mutation.body["sha256"],
        response.data["size"] == mutation.body["size"],
        response.data["content_deleted"]?.boolean != nil
      else {
        throw CLIFailure.protocolError("Download receipt omitted its exact verified identity.")
      }
      journal.receipt = response.data
      journal.complete = true
    default: throw CLIFailure.invalid("Unsupported file-transfer step.")
    }
    journal.pending = nil
    journal.operationID = nil
    journal.failure = nil
    try await save(journal)
    return response.data
  }

  func upload(source: URL, mediaType: String, recipient: String, deleteAfterDownload: Bool)
    async throws -> JSONValue
  {
    try await validate()
    let directory = try await store.transferDirectory(binding: binding)
    let id = "ui_" + UUID().uuidString.lowercased()
    let owned = directory.appendingPathComponent("source_" + id)
    let access = source.startAccessingSecurityScopedResource()
    defer { if access { source.stopAccessingSecurityScopedResource() } }
    let input = try openFile(source, privateFile: false)
    let output = try createFile(owned)
    var outputOpen = true
    var digest = SHA256()
    var size: Int64 = 0
    do {
      while let data = try input.read(upToCount: FileAttachment.chunkSize), !data.isEmpty {
        try Task.checkCancellation()
        size += Int64(data.count)
        guard size <= FileAttachment.maximumSize else {
          throw CLIFailure.invalid("Files are limited to 1 GiB.")
        }
        digest.update(data: data)
        try output.write(contentsOf: data)
        await Task.yield()
      }
      try input.close()
      try output.synchronize()
      outputOpen = false
      try output.close()
    } catch {
      try cleanup(outputOpen ? output : nil, stage: owned, failure: error)
    }
    var fields: [String: JSONValue] = [
      "name": .string(source.lastPathComponent), "media_type": .string(mediaType),
      "size": .integer(size),
      "sha256": .string(digest.finalize().map { String(format: "%02x", $0) }.joined()),
      "delete_after_download": .bool(deleteAfterDownload),
    ]
    if !recipient.isEmpty { fields["transfer_to"] = .string(recipient) }
    var journal = FileTransferJournal(
      id: id, binding: binding, settings: settings,
      direction: "upload", declaration: .object(fields), source: owned.lastPathComponent)
    try await save(journal)
    return try await advanceUpload(&journal)
  }

  private func advanceUpload(_ journal: inout FileTransferJournal) async throws -> JSONValue {
    do {
      if journal.complete, let file = journal.file { return file }
      let directory = try await store.transferDirectory(binding: binding)
      guard let sourceName = journal.source, !sourceName.contains("/"),
        sourceName.hasPrefix("source_ui_")
      else {
        throw CLIFailure.protocolError(
          "Transfer source does not identify retained private content.")
      }
      let sourceURL = directory.appendingPathComponent(sourceName)
      let source = try openFile(sourceURL, privateFile: true)
      try await verify(source, against: journal.declaration)
      if journal.file == nil {
        _ = try await step(.init(.fileBegin, body: journal.declaration), journal: &journal)
      } else if let pending = journal.pending {
        _ = try await step(pending, journal: &journal)
      }
      guard let file = journal.file, let id = file.id else {
        throw CLIFailure.protocolError("Upload lacks its staged file identity.")
      }
      if !journal.complete {
        try source.seek(toOffset: UInt64(journal.offset))
        while journal.offset < (journal.declaration["size"]?.integer ?? -1) {
          guard let data = try source.read(upToCount: FileAttachment.chunkSize), !data.isEmpty
          else {
            throw CLIFailure.protocolError("Retained upload source ended before its declared size.")
          }
          let body: JSONValue = .object([
            "offset": .integer(journal.offset), "data": .string(data.base64EncodedString()),
            "sha256": .string(FileAttachment.digest(data)),
          ])
          _ = try await step(.init(.filePutChunk, target: id, body: body), journal: &journal)
        }
        _ = try await step(
          .init(
            .fileFinalize, target: id,
            body: .object(["reason": .string("finalize the explicitly requested immutable upload")])
          ), journal: &journal)
      }
      try source.close()
      try removeFile(sourceURL)
      return journal.file ?? file
    } catch {
      journal.failure = error.localizedDescription
      try await save(journal)
      throw error
    }
  }

  private static let partialNamePattern = #"^\.partial_ui_[0-9a-f-]{36}$"#

  private struct ActivePartialStage {
    var record: PartialDownloadRecord
    let url: URL
    let handle: FileHandle
    var digest: SHA256
  }

  private struct VerifiedDestinationIdentity {
    let url: URL
    let dev: dev_t
    let ino: ino_t
    let size: Int64
  }

  private func declarationValue(for attachment: FileAttachment) -> JSONValue {
    .object([
      "id": .string(attachment.id), "name": .string(attachment.name),
      "media_type": .string(attachment.mediaType),
      "size": .integer(attachment.size), "sha256": .string(attachment.sha256),
    ])
  }

  func resume(_ original: FileTransferJournal) async throws -> JSONValue {
    guard original.binding == binding, original.settings == settings else {
      throw CLIFailure.invalid("Transfer belongs to another identity or connection.")
    }
    var journal = original
    if journal.direction == "upload" { return try await advanceUpload(&journal) }
    guard journal.direction == "download" else {
      throw CLIFailure.invalid("Unsupported file-transfer direction.")
    }
    guard let file = journal.file else {
      throw CLIFailure.protocolError("Download has no retained file metadata.")
    }
    let attachment = try FileAttachment(file)
    guard try FileAttachment(journal.declaration) == attachment else {
      throw CLIFailure.protocolError(
        "Download declaration does not match its retained file metadata.")
    }
    if journal.pending != nil || journal.complete {
      let url = try await cache(attachment, retained: true)
      let input = try openFile(url, privateFile: true)
      try await verify(input, against: journal.declaration)
      try input.close()
      if journal.complete, let receipt = journal.receipt { return receipt }
      var mutation =
        journal.pending
        ?? Mutation(
          .fileDownloaded, target: attachment.id,
          body: .object(["size": .integer(attachment.size), "sha256": .string(attachment.sha256)]),
          localFilePath: url.path)
      if mutation.localFilePath == nil {
        mutation = Mutation(
          mutation.kind, target: mutation.target, body: mutation.body,
          revision: mutation.revision, localFilePath: url.path)
        journal.pending = mutation
        try await save(journal)
      }
      guard mutation.localFilePath == url.path else {
        throw CLIFailure.invalid("Retained receipt belongs to a different local destination.")
      }
      do {
        _ = try await step(mutation, journal: &journal)
        return journal.receipt ?? .null
      } catch {
        journal.failure = error.localizedDescription
        try await save(journal)
        throw error
      }
    }
    try await validate()
    journal.failure = nil
    var tracked: FileTransferJournal? = journal
    do {
      let url = try await stageDownload(attachment, retained: false, journal: &tracked)
      if let updated = tracked { journal = updated }
      tracked = nil
      try await save(journal)
      _ = try await step(
        .init(
          .fileDownloaded, target: attachment.id,
          body: .object(["size": .integer(attachment.size), "sha256": .string(attachment.sha256)]),
          localFilePath: url.path),
        journal: &journal)
      return journal.receipt ?? .null
    } catch {
      if let updated = tracked { journal = updated }
      journal.failure = error.localizedDescription
      try await save(journal)
      throw error
    }
  }

  func download(_ attachment: FileAttachment) async throws -> URL {
    try await validate()
    let existingTransfers = try await store.transfers(binding: binding)
    if existingTransfers.contains(where: {
      !$0.complete && $0.pending != nil && $0.declaration["id"]?.string == attachment.id
    }) {
      throw CLIFailure.invalid("Reconcile the retained uncertain transfer before starting another.")
    }
    let file = declarationValue(for: attachment)
    let reusable = existingTransfers.first {
      $0.direction == "download" && !$0.complete && $0.pending == nil
        && $0.settings == settings && (try? FileAttachment($0.declaration)) == attachment
        && ($0.file.flatMap { try? FileAttachment($0) } == attachment)
    }
    let hadExistingJournal = reusable != nil
    var journal =
      reusable
      ?? FileTransferJournal(
        id: "ui_" + UUID().uuidString.lowercased(), binding: binding,
        settings: settings, direction: "download", declaration: file, file: file)
    journal.failure = nil
    var tracked: FileTransferJournal? = journal
    do {
      let url = try await stageDownload(attachment, retained: false, journal: &tracked)
      if let updated = tracked { journal = updated }
      tracked = nil
      try await save(journal)
      _ = try await step(
        .init(
          .fileDownloaded, target: attachment.id,
          body: .object(["size": .integer(attachment.size), "sha256": .string(attachment.sha256)]),
          localFilePath: url.path),
        journal: &journal)
      return url
    } catch {
      if let updated = tracked { journal = updated }
      if hadExistingJournal || journal.offset > 0 || journal.pending != nil {
        journal.failure = error.localizedDescription
        try await save(journal)
      }
      throw error
    }
  }

  func cache(_ attachment: FileAttachment, retained: Bool = false) async throws -> URL {
    var untracked: FileTransferJournal?
    return try await stageDownload(attachment, retained: retained, journal: &untracked)
  }

  private func stageDownload(
    _ attachment: FileAttachment, retained: Bool, journal: inout FileTransferJournal?
  ) async throws -> URL {
    let directory = try await store.transferDirectory(binding: binding)
    let suffix =
      attachment.mediaType == "video/mp4"
      ? ".mp4"
      : attachment.mediaType == "video/quicktime"
        ? ".mov"
        : attachment.mediaType == "video/webm"
          ? ".webm"
          : attachment.inlineImage
            ? "."
              + (attachment.mediaType == "image/jpeg"
                ? "jpg" : String(attachment.mediaType.dropFirst(6)))
            : ".bin"
    let destination = directory.appendingPathComponent(
      attachment.id + "_" + attachment.sha256 + suffix)
    if !retained {
      let metadata = try await client.query(.init(.file, id: attachment.id)).data
      guard try FileAttachment(metadata) == attachment, metadata["state"]?.string == "ready" else {
        throw CLIFailure.protocolError("Attachment changed or its content is unavailable.")
      }
    }
    var info = stat()
    if lstat(destination.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
        info.st_mode & 0o777 == 0o600
      else {
        throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
      }
      let handle = try openFile(destination, privateFile: true)
      var verifiedInfo = stat()
      do {
        guard fstat(handle.fileDescriptor, &verifiedInfo) == 0,
          verifiedInfo.st_dev == info.st_dev,
          verifiedInfo.st_ino == info.st_ino,
          verifiedInfo.st_mode & S_IFMT == S_IFREG,
          verifiedInfo.st_uid == geteuid(),
          verifiedInfo.st_mode & 0o777 == 0o600
        else {
          throw CLIFailure.invalid(
            "Transfer file must be a bounded owned regular file, not a link.")
        }
        try await verify(
          handle,
          against: .object([
            "size": .integer(attachment.size), "sha256": .string(attachment.sha256),
          ]))
        try handle.close()
      } catch {
        try? handle.close()
        throw error
      }
      let verifiedDestination = VerifiedDestinationIdentity(
        url: destination, dev: verifiedInfo.st_dev, ino: verifiedInfo.st_ino,
        size: attachment.size)
      try await cleanupStalePartialIfClaimable(
        for: attachment, in: directory, verifiedDestination: verifiedDestination,
        previousSource: journal?.source)
      var settled = stat()
      guard lstat(destination.path, &settled) == 0,
        settled.st_dev == verifiedDestination.dev,
        settled.st_ino == verifiedDestination.ino,
        settled.st_mode & S_IFMT == S_IFREG,
        settled.st_uid == geteuid(),
        settled.st_mode & 0o777 == 0o600,
        settled.st_nlink == 1
      else {
        throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
      }
      journal?.offset = attachment.size
      journal?.source = nil
      return destination
    }
    guard errno == ENOENT else { throw storageError("Inspect downloaded file") }
    if retained {
      throw CLIFailure.invalid("Retained verified download is missing; no receipt was replayed.")
    }
    let partialKey =
      "\(binding.agentID)|\(binding.instanceID)|\(binding.generation)|\(attachment.id)"
    let claimed = await store.claimPartial(partialKey)
    do {
      let url = try await transferChunks(
        for: attachment, in: directory, destination: destination,
        claimedPartial: claimed, journal: &journal)
      if claimed { await store.releasePartial(partialKey) }
      return url
    } catch {
      if claimed { await store.releasePartial(partialKey) }
      throw error
    }
  }

  private func cleanupStalePartialIfClaimable(
    for attachment: FileAttachment, in directory: URL,
    verifiedDestination: VerifiedDestinationIdentity, previousSource: String?
  ) async throws {
    let partialKey =
      "\(binding.agentID)|\(binding.instanceID)|\(binding.generation)|\(attachment.id)"
    guard await store.claimPartial(partialKey) else { return }
    do {
      if let existing = try await store.partialDownload(fileID: attachment.id, binding: binding) {
        guard existing.id.range(of: "^ui_[0-9a-f-]{36}$", options: .regularExpression) != nil,
          existing.source == ".partial_" + existing.id
        else {
          throw CLIFailure.protocolError(
            "Transfer source does not identify retained private content.")
        }
        let pairIdentity =
          (try? FileAttachment(existing.declaration)) == attachment ? verifiedDestination : nil
        try removeOwnedPartialFile(
          named: existing.source, in: directory, verifiedDestination: pairIdentity)
        try await store.deletePartialDownload(fileID: attachment.id, binding: binding)
      }
      if let previousSource {
        try removeOwnedPartialFile(
          named: previousSource, in: directory, verifiedDestination: verifiedDestination)
      }
      var remainingDest = stat()
      if lstat(verifiedDestination.url.path, &remainingDest) == 0,
        remainingDest.st_dev == verifiedDestination.dev,
        remainingDest.st_ino == verifiedDestination.ino,
        remainingDest.st_nlink == 2
      {
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where entry.range(of: Self.partialNamePattern, options: .regularExpression) != nil {
          let candidateURL = directory.appendingPathComponent(entry)
          var candidate = stat()
          if lstat(candidateURL.path, &candidate) == 0,
            candidate.st_dev == verifiedDestination.dev,
            candidate.st_ino == verifiedDestination.ino
          {
            try removeOwnedPartialFile(
              named: entry, in: directory, verifiedDestination: verifiedDestination)
            break
          }
        }
      }
      await store.releasePartial(partialKey)
    } catch {
      await store.releasePartial(partialKey)
      throw error
    }
  }

  private func removeOwnedPartialFile(
    named name: String, in directory: URL,
    verifiedDestination: VerifiedDestinationIdentity? = nil
  ) throws {
    guard name.range(of: Self.partialNamePattern, options: .regularExpression) != nil else {
      throw CLIFailure.protocolError("Transfer source does not identify retained private content.")
    }
    let url = directory.appendingPathComponent(name)
    var linfo = stat()
    if lstat(url.path, &linfo) != 0 {
      if errno == ENOENT { return }
      throw storageError("Inspect partial transfer file")
    }
    guard linfo.st_mode & S_IFMT == S_IFREG, linfo.st_uid == geteuid(),
      linfo.st_mode & 0o777 == 0o600
    else {
      throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
    }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    if fd < 0 {
      if errno == ENOENT { return }
      if errno == ELOOP {
        throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
      }
      throw storageError("Open partial transfer file")
    }
    var finfo = stat()
    let fstatStatus = fstat(fd, &finfo)
    close(fd)
    guard fstatStatus == 0, finfo.st_dev == linfo.st_dev, finfo.st_ino == linfo.st_ino,
      finfo.st_mode & S_IFMT == S_IFREG, finfo.st_uid == geteuid(),
      finfo.st_mode & 0o777 == 0o600
    else {
      throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
    }
    if finfo.st_nlink != 1 {
      var currentDest = stat()
      guard let verifiedDestination,
        url.standardizedFileURL.path != verifiedDestination.url.standardizedFileURL.path,
        finfo.st_nlink == 2,
        finfo.st_dev == verifiedDestination.dev,
        finfo.st_ino == verifiedDestination.ino,
        finfo.st_size == verifiedDestination.size,
        lstat(verifiedDestination.url.path, &currentDest) == 0,
        currentDest.st_mode & S_IFMT == S_IFREG,
        currentDest.st_uid == geteuid(),
        currentDest.st_mode & 0o777 == 0o600,
        currentDest.st_nlink == 2,
        currentDest.st_dev == verifiedDestination.dev,
        currentDest.st_ino == verifiedDestination.ino,
        currentDest.st_size == verifiedDestination.size
      else {
        throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
      }
      try removeFile(url)
      try syncDirectory(directory)
      return
    }
    try removeFile(url)
  }

  private func preparePartialStage(
    for attachment: FileAttachment, declaration: JSONValue, in directory: URL,
    previousSource: String?
  ) async throws -> ActivePartialStage {
    if let previousSource {
      guard previousSource.range(of: Self.partialNamePattern, options: .regularExpression) != nil
      else {
        throw CLIFailure.protocolError(
          "Transfer source does not identify retained private content.")
      }
    }
    if let existing = try await store.partialDownload(fileID: attachment.id, binding: binding) {
      guard existing.id.range(of: "^ui_[0-9a-f-]{36}$", options: .regularExpression) != nil,
        existing.source == ".partial_" + existing.id
      else {
        throw CLIFailure.protocolError(
          "Transfer source does not identify retained private content.")
      }
      let chunkSize = Int64(FileAttachment.chunkSize)
      let expectedChunkCount =
        existing.offset > 0 && existing.offset % chunkSize == 0
        ? Int(existing.offset / chunkSize) : -1
      let metadataMatches =
        (try? FileAttachment(existing.declaration)) == attachment
        && existing.offset > 0 && existing.offset < attachment.size
        && expectedChunkCount > 0 && existing.chunks.count == expectedChunkCount
        && existing.chunks.enumerated().allSatisfy { index, receipt in
          receipt.offset == Int64(index) * chunkSize
            && receipt.size == FileAttachment.chunkSize
            && receipt.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        }
      if metadataMatches {
        let stageURL = directory.appendingPathComponent(existing.source)
        var linfo = stat()
        if lstat(stageURL.path, &linfo) == 0 {
          guard linfo.st_mode & S_IFMT == S_IFREG, linfo.st_uid == geteuid(),
            linfo.st_mode & 0o777 == 0o600, linfo.st_nlink == 1
          else {
            throw CLIFailure.invalid(
              "Transfer file must be a bounded owned regular file, not a link.")
          }
          let fd = open(stageURL.path, O_RDWR | O_NOFOLLOW)
          guard fd >= 0 else { throw storageError("Open partial transfer file") }
          var finfo = stat()
          guard fstat(fd, &finfo) == 0, finfo.st_dev == linfo.st_dev, finfo.st_ino == linfo.st_ino,
            finfo.st_mode & S_IFMT == S_IFREG, finfo.st_uid == geteuid(),
            finfo.st_mode & 0o777 == 0o600, finfo.st_nlink == 1
          else {
            close(fd)
            throw CLIFailure.invalid(
              "Transfer file must be a bounded owned regular file, not a link.")
          }
          let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
          if finfo.st_size == existing.offset {
            try handle.seek(toOffset: 0)
            var digest = SHA256()
            var chunksIntact = true
            for receipt in existing.chunks {
              try Task.checkCancellation()
              guard let chunkData = try handle.read(upToCount: receipt.size),
                chunkData.count == receipt.size,
                FileAttachment.digest(chunkData) == receipt.sha256
              else {
                chunksIntact = false
                break
              }
              digest.update(data: chunkData)
              await Task.yield()
            }
            if chunksIntact {
              try handle.seek(toOffset: UInt64(existing.offset))
              if let previousSource, previousSource != existing.source {
                try removeOwnedPartialFile(named: previousSource, in: directory)
              }
              return ActivePartialStage(
                record: existing, url: stageURL, handle: handle, digest: digest)
            }
          }
          try handle.close()
          try removeFile(stageURL)
          try await store.deletePartialDownload(fileID: attachment.id, binding: binding)
        } else if errno == ENOENT {
          try await store.deletePartialDownload(fileID: attachment.id, binding: binding)
        } else {
          throw storageError("Inspect partial transfer file")
        }
      } else {
        try removeOwnedPartialFile(named: existing.source, in: directory)
        try await store.deletePartialDownload(fileID: attachment.id, binding: binding)
      }
    }
    if let previousSource {
      try removeOwnedPartialFile(named: previousSource, in: directory)
    }
    let partialID = "ui_" + UUID().uuidString.lowercased()
    let sourceName = ".partial_" + partialID
    let stageURL = directory.appendingPathComponent(sourceName)
    let handle = try createFile(stageURL)
    let fresh = PartialDownloadRecord(
      id: partialID, binding: binding, declaration: declaration,
      source: sourceName, offset: 0, chunks: [])
    return ActivePartialStage(record: fresh, url: stageURL, handle: handle, digest: SHA256())
  }

  private func transferChunks(
    for attachment: FileAttachment, in directory: URL, destination: URL, claimedPartial: Bool,
    journal: inout FileTransferJournal?
  ) async throws -> URL {
    let declaration = declarationValue(for: attachment)
    let stage: URL
    let output: FileHandle
    var digest: SHA256
    var offset: Int64
    var record: PartialDownloadRecord?
    var persistedOffset: Int64 = 0
    if claimedPartial {
      let active = try await preparePartialStage(
        for: attachment, declaration: declaration, in: directory, previousSource: journal?.source)
      stage = active.url
      output = active.handle
      digest = active.digest
      offset = active.record.offset
      record = active.record
      persistedOffset = active.record.offset
      if var currentJournal = journal {
        currentJournal.offset = active.record.offset
        currentJournal.chunks = active.record.chunks
        currentJournal.source = active.record.offset > 0 ? active.record.source : nil
        journal = currentJournal
        if active.record.offset > 0 {
          try await save(currentJournal)
        }
      }
    } else {
      stage = directory.appendingPathComponent(".download_" + UUID().uuidString.lowercased())
      output = try createFile(stage)
      digest = SHA256()
      offset = 0
      record = nil
    }
    var outputOpen = true
    var discardPartial = false
    var completedChunks = record?.chunks ?? []
    do {
      while offset < attachment.size {
        try Task.checkCancellation()
        let chunkOffset = offset
        let response = try await client.query(
          .init(.fileChunk, id: attachment.id, offset: chunkOffset))
        try ReadQuery(.fileChunk, id: attachment.id, offset: chunkOffset).validate(response.data)
        guard let encoded = response.data["data"]?.string, let bytes = Data(base64Encoded: encoded),
          Int64(bytes.count) == min(Int64(FileAttachment.chunkSize), attachment.size - chunkOffset)
        else { throw CLIFailure.protocolError("Download chunk has the wrong exact length.") }
        let chunkDigest = FileAttachment.digest(bytes)
        digest.update(data: bytes)
        try output.write(contentsOf: bytes)
        offset += Int64(bytes.count)
        let receipt = FileTransferJournal.ChunkReceipt(
          offset: chunkOffset, size: bytes.count, sha256: chunkDigest,
          operationID: "chunk_\(chunkOffset)")
        completedChunks.append(receipt)
        if var currentRecord = record {
          currentRecord.offset = offset
          currentRecord.chunks = completedChunks
          record = currentRecord
          if offset < attachment.size {
            try output.synchronize()
            try await store.savePartialDownload(currentRecord)
            persistedOffset = offset
            if var currentJournal = journal {
              currentJournal.offset = offset
              currentJournal.chunks = completedChunks
              currentJournal.source = currentRecord.source
              journal = currentJournal
              try await save(currentJournal)
            }
          }
        }
      }
      let checksum = digest.finalize().map { String(format: "%02x", $0) }.joined()
      guard offset == attachment.size, checksum == attachment.sha256 else {
        discardPartial = true
        throw CLIFailure.protocolError(
          "Downloaded size/SHA-256 failed verification; no receipt was sent.")
      }
      try output.synchronize()
      outputOpen = false
      try output.close()
      do {
        let verifier = try openFile(stage, privateFile: true)
        do {
          try await verify(verifier, against: declaration)
          try verifier.close()
        } catch {
          try? verifier.close()
          throw error
        }
      } catch {
        discardPartial = true
        throw error
      }
      if link(stage.path, destination.path) != 0 {
        if errno == EEXIST {
          let existingDest = try openFile(destination, privateFile: true)
          do {
            try await verify(existingDest, against: declaration)
            try existingDest.close()
          } catch {
            try? existingDest.close()
            throw storageError("Finalize without overwriting")
          }
        } else {
          throw storageError("Finalize without overwriting")
        }
      }
      try syncDirectory(directory)
      try afterFinalizeLinkBeforeStageCleanup?()
      try removeFile(stage)
      if claimedPartial {
        try await store.deletePartialDownload(fileID: attachment.id, binding: binding)
      }
      if var currentJournal = journal {
        currentJournal.offset = attachment.size
        currentJournal.chunks = completedChunks
        currentJournal.source = nil
        journal = currentJournal
      }
      return destination
    } catch {
      if !discardPartial && claimedPartial && persistedOffset > 0 {
        var messages = [error.localizedDescription]
        if outputOpen {
          var finfo = stat()
          if fstat(output.fileDescriptor, &finfo) == 0 && finfo.st_size > persistedOffset {
            _ = ftruncate(output.fileDescriptor, persistedOffset)
            _ = fsync(output.fileDescriptor)
          }
          do { try output.close() } catch let closeError {
            messages.append("Closing partial file failed: " + closeError.localizedDescription)
          }
        }
        if var currentJournal = journal,
          let savedRecord = try? await store.partialDownload(
            fileID: attachment.id, binding: binding)
        {
          currentJournal.offset = savedRecord.offset
          currentJournal.chunks = savedRecord.chunks
          currentJournal.source = savedRecord.source
          journal = currentJournal
        }
        if messages.count > 1 {
          throw CLIFailure(code: "storage", message: messages.joined(separator: "\n"))
        }
        throw error
      }
      if claimedPartial {
        try? await store.deletePartialDownload(fileID: attachment.id, binding: binding)
      }
      if var currentJournal = journal {
        currentJournal.offset = 0
        currentJournal.chunks = []
        currentJournal.source = nil
        journal = currentJournal
      }
      try cleanup(outputOpen ? output : nil, stage: stage, failure: error)
    }
  }

  private func verify(_ source: FileHandle, against value: JSONValue) async throws {
    try source.seek(toOffset: 0)
    var digest = SHA256()
    var size: Int64 = 0
    while let data = try source.read(upToCount: FileAttachment.chunkSize), !data.isEmpty {
      try Task.checkCancellation()
      size += Int64(data.count)
      guard size <= FileAttachment.maximumSize else {
        throw CLIFailure.invalid("File exceeds 1 GiB.")
      }
      digest.update(data: data)
      await Task.yield()
    }
    guard size == value["size"]?.integer,
      digest.finalize().map({ String(format: "%02x", $0) }).joined() == value["sha256"]?.string
    else {
      throw CLIFailure.invalid("Retained file no longer matches its exact transfer proposal.")
    }
    try source.seek(toOffset: 0)
  }

  private func persistVerified(_ url: URL, against value: JSONValue) async throws {
    let handle = try openFile(url, privateFile: true)
    do {
      var pinned = stat()
      guard fstat(handle.fileDescriptor, &pinned) == 0 else {
        throw storageError("Inspect local download")
      }
      guard pinned.st_nlink == 1 else {
        throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
      }
      try await verify(handle, against: value)
      try handle.synchronize()
      var current = stat()
      guard lstat(url.path, &current) == 0, current.st_dev == pinned.st_dev,
        current.st_ino == pinned.st_ino, current.st_mode & S_IFMT == S_IFREG,
        current.st_mode & 0o777 == 0o600, current.st_uid == geteuid(),
        current.st_nlink == 1
      else { throw CLIFailure.invalid("Verified local download changed; no receipt was sent.") }
      try syncDirectory(url.deletingLastPathComponent())
      try handle.close()
    } catch {
      do { try handle.close() } catch let closeError {
        throw CLIFailure(
          code: "storage",
          message: error.localizedDescription + "\nClosing local download failed: "
            + closeError.localizedDescription)
      }
      throw error
    }
  }

  private func openFile(_ url: URL, privateFile: Bool) throws -> FileHandle {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw storageError("Open transfer file") }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
      info.st_size <= FileAttachment.maximumSize, !privateFile || info.st_mode & 0o777 == 0o600
    else {
      close(fd)
      throw CLIFailure.invalid("Transfer file must be a bounded owned regular file, not a link.")
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private func createFile(_ url: URL) throws -> FileHandle {
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw storageError("Create private transfer file") }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }
  private func removeFile(_ url: URL) throws {
    if unlink(url.path) != 0 && errno != ENOENT { throw storageError("Remove owned staging file") }
  }
  private func cleanup(_ handle: FileHandle?, stage: URL, failure: any Error) throws -> Never {
    var messages = [failure.localizedDescription]
    if let handle {
      do { try handle.close() } catch {
        messages.append("Closing staging file failed: " + error.localizedDescription)
      }
    }
    do { try removeFile(stage) } catch {
      messages.append("Staging cleanup failed: " + error.localizedDescription)
    }
    if messages.count > 1 {
      throw CLIFailure(code: "storage", message: messages.joined(separator: "\n"))
    }
    throw failure
  }
  private func syncDirectory(_ url: URL) throws {
    let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw storageError("Open transfer directory") }
    let result = fsync(fd)
    close(fd)
    guard result == 0 else { throw storageError("Persist transfer directory") }
  }
  private func storageError(_ action: String) -> CLIFailure {
    .init(code: "storage", message: "\(action) failed: \(String(cString: strerror(errno))).")
  }
}
