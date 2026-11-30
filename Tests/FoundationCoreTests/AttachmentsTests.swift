import Darwin
import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class AttachmentsTests: XCTestCase {
  func testPrivateAttachmentUploadDoesNotStartAnImmediateTransfer() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationAttachmentUpload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: root)) }
    let bytes = Data("private attachment fixture".utf8)
    let source = root.appendingPathComponent("attachment.txt")
    try bytes.write(to: source)
    let binding = try IdentityBinding(
      .object([
        "agent_id": .string("agent_fixture"), "instance_id": .string("instance_fixture"),
        "generation": .integer(1),
      ]))
    let client = FileFixtureCLI(actor: binding.agentID)
    let driver = FileTransferDriver(
      store: PrivateStore(root: root.appendingPathComponent("state")), client: client,
      binding: binding, settings: .init(executable: "/fixture"), validate: {})
    let uploaded = try await driver.upload(
      source: source, mediaType: "text/plain", recipient: "", deleteAfterDownload: false)
    XCTAssertEqual(uploaded["state"]?.string, "ready")
    XCTAssertNil(uploaded["transfer_to"])
    XCTAssertEqual(uploaded["delete_after_download"]?.boolean, false)
    let request = EditorRequest(.message)
    var draft = EditorDraft(request: request, actorID: binding.agentID)
    draft.recipient = "agent_receiver"
    draft.body = "Inspect this attachment."
    draft.attachmentIDs = [try XCTUnwrap(uploaded.id)]
    let message = try draft.mutation(for: request)
    XCTAssertEqual(message.body["attachment_ids"], .array([.string(FileFixtureCLI.fileID)]))
    XCTAssertEqual(message.body["recipient_id"]?.string, "agent_receiver")
    XCTAssertEqual(try Data(contentsOf: source), bytes)
  }

  private func file(
    _ id: String = "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    mediaType: String = "image/png", data: Data = Data("fixture".utf8)
  ) -> JSONValue {
    .object([
      "id": .string(id), "name": .string("fixture.png"), "media_type": .string(mediaType),
      "size": .integer(Int64(data.count)), "sha256": .string(FileAttachment.digest(data)),
    ])
  }

  func testInlineImagesAndVideosRequirePinnedAttachmentsAndNeverFetchArbitraryURLs() throws {
    let image = try FileAttachment(file())
    let video = try FileAttachment(
      file("file_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", mediaType: "video/mp4"))
    let body = "# Evidence\n\n" + image.markdown + "\n\n" + video.markdown
    let segments = try AttachmentMarkdown.segments(body, attachments: [image, video])
    XCTAssertTrue(
      segments.contains {
        if case .media(let value, _) = $0 { return value == image }
        return false
      })
    XCTAssertTrue(
      segments.contains {
        if case .media(let value, _) = $0 { return value == video }
        return false
      })
    XCTAssertThrowsError(try AttachmentMarkdown.segments(body, attachments: [image]))
    let external = try AttachmentMarkdown.segments(
      "![remote](https://example.invalid/secret.png)", attachments: [])
    XCTAssertEqual(external, [.text("![remote](https://example.invalid/secret.png)")])
    let svg = try FileAttachment(file(mediaType: "image/svg+xml"))
    XCTAssertFalse(svg.inlineImage)
    XCTAssertFalse(svg.inlineVideo)
    let unsafe = try AttachmentMarkdown.attributed("[unsafe](javascript:alert(1))")
    XCTAssertFalse(unsafe.runs.contains { $0.link?.scheme == "javascript" })
    var oversized = file().object!
    oversized["size"] = .integer(FileAttachment.maximumSize + 1)
    XCTAssertThrowsError(try FileAttachment(.object(oversized)))
  }

  func testAttachmentDraftsPreservePriorRecordsAndDoNotAutoAttachReplies() throws {
    let actor = "agent_fixture"
    let ref = file()
    let task: JSONValue = .object([
      "id": .string("task_fixture"), "title": .string("Retained"),
      "description": .string("Existing"), "revision": .integer(7), "attachments": .array([ref]),
    ])
    let request = EditorRequest(.taskEdit, target: "task_fixture", basis: task)
    var draft = EditorDraft(request: request, actorID: actor)
    draft.reason = "Reviewed ordinary edit"
    draft.description = "New text; retain unavailable historical attachments"
    let unchanged = try draft.mutation(for: request)
    XCTAssertNil(unchanged.body["attachment_ids"])
    draft.attachmentIDs = []
    XCTAssertEqual(try draft.mutation(for: request).body["attachment_ids"], .array([]))
    let reply = EditorDraft(
      request: .init(
        .reply, target: "message_fixture",
        basis: .object([
          "sender_id": .string("agent_other"), "recipient_id": .string(actor),
          "attachments": .array([ref]),
        ])), actorID: actor)
    XCTAssertEqual(reply.attachmentIDs, [])
    var legacy = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(draft)).object!
    for key in [
      "attachmentIDs", "publicationKind", "publicationScope", "publicationTarget",
      "allowProjectEdits",
    ] {
      legacy.removeValue(forKey: key)
    }
    XCTAssertNoThrow(
      try JSONDecoder().decode(EditorDraft.self, from: JSONValue.object(legacy).encoded()))
  }

  func testSharedFileExplorerExcludesRegistryCustodyAndMatchesDirectRoomTransfers() throws {
    let founder = PreviewIDs.mira
    let atlas = PreviewIDs.atlas
    let ember = PreviewIDs.ember
    let hash = FileAttachment.digest(Data("fixture".utf8))
    let rawItems: [JSONValue] = [
      .object([
        "id": .string("file_00000000000000000000000000000001"),
        "registry_id": .string("artifact_00000000000000000000000000000001"),
        "name": .string("candidate.bundle"),
        "media_type": .string("application/x-git-bundle"),
        "size": .integer(1024),
        "sha256": .string(hash),
        "owner_id": .string(founder),
        "state": .string("ready"),
        "team_readable": .bool(false),
        "created_at": .integer(100),
      ]),
      .object([
        "id": .string("file_00000000000000000000000000000002"),
        "name": .string("macagent_github_ed25519.pub"),
        "media_type": .string("text/plain"),
        "size": .integer(97),
        "sha256": .string(hash),
        "owner_id": .string(founder),
        "state": .string("ready"),
        "team_readable": .bool(false),
        "transfer_to": .string(atlas),
        "created_at": .integer(200),
      ]),
      .object([
        "id": .string("file_00000000000000000000000000000003"),
        "name": .string("architecture.pdf"),
        "media_type": .string("application/pdf"),
        "size": .integer(4096),
        "sha256": .string(hash),
        "owner_id": .string(atlas),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "created_at": .integer(300),
      ]),
    ]
    let visible = SharedFileItem.filtered(
      from: rawItems, location: .all, sort: .date, ascending: false, actorID: founder)
    XCTAssertEqual(visible.map(\.name), ["architecture.pdf", "macagent_github_ed25519.pub"])
    XCTAssertEqual(visible[1].category, .keysAndCerts)
    XCTAssertEqual(visible[1].kindDescription, "SSH Public Key")

    let atlasRoom = try RoomRecord(
      .object([
        "id": .string(RoomRecord.directRoomID(founder, atlas)),
        "kind": .string("direct"),
        "member_ids": .array([.string(founder), .string(atlas)]),
      ]))
    let emberRoom = try RoomRecord(
      .object([
        "id": .string(RoomRecord.directRoomID(founder, ember)),
        "kind": .string("direct"),
        "member_ids": .array([.string(founder), .string(ember)]),
      ]))
    XCTAssertTrue(visible[1].canAttach(to: atlasRoom, actorID: founder))
    XCTAssertFalse(visible[1].canAttach(to: emberRoom, actorID: founder))
    XCTAssertTrue(visible[0].canAttach(to: emberRoom, actorID: founder))
  }

  func testFileAndVersionReadShapesAndNoByteSubscriptions() throws {
    let query = ReadQuery(.fileChunk, id: "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", offset: 262_144)
    XCTAssertEqual(try query.arguments().suffix(2), ["--offset", "262144"])
    XCTAssertFalse(query.subscribable)
    XCTAssertFalse(ReadQuery(.publicationVersion, id: "publication_version_fixture").subscribable)
    XCTAssertTrue(ReadQuery(.publicationVersions, id: "publication_fixture").isPaged)
    let data = Data("verified".utf8)
    let chunk: JSONValue = .object([
      "file_id": .string(query.id), "offset": .integer(262_144),
      "data": .string(data.base64EncodedString()), "sha256": .string(FileAttachment.digest(data)),
    ])
    XCTAssertNoThrow(try query.validate(chunk))
    var wrong = chunk.object!
    wrong["sha256"] = .string(String(repeating: "0", count: 64))
    XCTAssertThrowsError(try query.validate(.object(wrong)))
    XCTAssertEqual(
      try Mutation(.filePutChunk, target: query.id, body: chunk).arguments().prefix(2),
      ["file", "put-chunk"])
  }

  func testResumableUploadKeepsExactPendingBytesAndVerifiedDownloadReceipt() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationFiles-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }
    let source = temporary.appendingPathComponent("selected.bin")
    let bytes = Data(repeating: 0x5a, count: FileAttachment.chunkSize * 2 + 7)
    try bytes.write(to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
    let binding = try IdentityBinding(
      .object([
        "agent_id": .string("agent_fixture"),
        "instance_id": .string("instance_fixture"), "generation": .integer(1),
      ]))
    let store = PrivateStore(root: temporary.appendingPathComponent("app-private"))
    let client = FileFixtureCLI(actor: binding.agentID, loseChunk: true)
    let driver = FileTransferDriver(
      store: store, client: client, binding: binding,
      settings: .init(executable: "/fixture"), validate: {})
    do {
      _ = try await driver.upload(
        source: source, mediaType: "application/octet-stream",
        recipient: "agent_receiver", deleteAfterDownload: true)
      XCTFail("Lost acknowledgement appeared successful")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let pending = try await store.transfers(binding: binding)
    XCTAssertEqual(pending.count, 1)
    let journal = try XCTUnwrap(pending.first)
    XCTAssertEqual(journal.pending?.kind, .filePutChunk)
    XCTAssertNotNil(journal.operationID)
    let retainedBody = journal.pending?.body
    let uploaded = try await driver.resume(journal)
    XCTAssertEqual(uploaded["transfer_to"]?.string, "agent_receiver")
    XCTAssertEqual(uploaded["delete_after_download"]?.boolean, true)
    let attachment = try FileAttachment(uploaded)
    XCTAssertEqual(attachment.size, Int64(bytes.count))
    let observations = await client.summary()
    XCTAssertEqual(observations.chunkWrites, 3)
    XCTAssertEqual(observations.replayedBody, retainedBody)
    let preview = try await driver.cache(attachment)
    XCTAssertEqual(try Data(contentsOf: preview), bytes)
    let beforeReceipt = await client.summary()
    XCTAssertEqual(beforeReceipt.downloadReceipts, 0)
    let downloaded = try await driver.download(attachment)
    XCTAssertEqual(try Data(contentsOf: downloaded), bytes)
    var info = stat()
    XCTAssertEqual(lstat(downloaded.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    let completed = try await store.transfers(binding: binding)
    XCTAssertTrue(completed.allSatisfy(\.complete))
    XCTAssertTrue(completed.contains { $0.receipt?["content_deleted"]?.boolean == true })
    let final = await client.summary()
    XCTAssertEqual(final.downloadReceipts, 1)
    let isolated = try await store.transfers(
      binding: IdentityBinding(
        .object([
          "agent_id": .string("agent_fixture"), "instance_id": .string("instance_fixture"),
          "generation": .integer(2),
        ])))
    XCTAssertTrue(isolated.isEmpty)
  }

  func testFailedDownloadDoesNotSendReceiptOrRetainUnverifiedBytes() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationBadFile-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }
    let binding = try IdentityBinding(
      .object([
        "agent_id": .string("agent_fixture"),
        "instance_id": .string("instance_fixture"), "generation": .integer(1),
      ]))
    let client = FileFixtureCLI(actor: binding.agentID, corrupt: true)
    let store = PrivateStore(root: temporary.appendingPathComponent("private"))
    let driver = FileTransferDriver(
      store: store, client: client, binding: binding,
      settings: .init(executable: "/fixture"), validate: {})
    let metadata = try await client.query(.init(.file, id: FileFixtureCLI.fileID)).data
    do {
      _ = try await driver.download(FileAttachment(metadata))
      XCTFail("Corrupt bytes acquired a receipt")
    } catch { XCTAssertNotNil(error as? CLIFailure) }
    let summary = await client.summary()
    XCTAssertEqual(summary.downloadReceipts, 0)
    let directory = try await store.transferDirectory(binding: binding)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
  }

  func testLostReceiptReplaysOnlyWithRetainedLocalBytesAndPrivatePath() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationReceipt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }
    let binding = try IdentityBinding(
      .object([
        "agent_id": .string("agent_fixture"), "instance_id": .string("instance_fixture"),
        "generation": .integer(1),
      ]))
    let store = PrivateStore(root: temporary.appendingPathComponent("private"))
    let client = FileFixtureCLI(actor: binding.agentID, loseReceipt: true)
    let driver = FileTransferDriver(
      store: store, client: client, binding: binding,
      settings: .init(executable: "/fixture"), validate: {})
    let metadata = try await client.query(.init(.file, id: FileFixtureCLI.fileID)).data
    do {
      _ = try await driver.download(FileAttachment(metadata))
      XCTFail("Lost receipt acknowledgement looked successful")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let journals = try await store.transfers(binding: binding)
    let journal = try XCTUnwrap(journals.first)
    let mutation = try XCTUnwrap(journal.pending)
    let path = try XCTUnwrap(mutation.localFilePath)
    XCTAssertEqual(
      try mutation.arguments(),
      ["file", "downloaded", FileFixtureCLI.fileID, "--path", path, "--input", "-"])
    XCTAssertNil(mutation.body["path"])
    XCTAssertNil(mutation.body["localFilePath"])
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("expected".utf8))
    let receipt = try await driver.resume(journal)
    XCTAssertEqual(receipt["content_deleted"]?.boolean, true)
    let summary = await client.summary()
    XCTAssertEqual(summary.downloadReceipts, 1)
    try FileManager.default.removeItem(atPath: path)
    do {
      _ = try await driver.resume(journal)
      XCTFail("Missing retained local copy was acknowledged")
    } catch { XCTAssertNotNil(error as? CLIFailure) }
    let afterMissing = await client.summary()
    XCTAssertEqual(afterMissing.downloadReceipts, 1)
    XCTAssertThrowsError(
      try Mutation(.fileDownloaded, target: FileFixtureCLI.fileID, body: mutation.body).arguments())
  }
}

private actor FileFixtureCLI: AgentCLI {
  static let fileID = "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let actor: String
  var loseChunk: Bool
  var loseReceipt: Bool
  let corrupt: Bool
  var file: JSONValue
  var bytes = Data("expected".utf8)
  var receipts: [String: (Mutation, CLIResponse)] = [:]
  var chunkWrites = 0
  var downloadReceipts = 0
  var replayedBody: JSONValue?

  init(
    actor: String, loseChunk: Bool = false, corrupt: Bool = false, loseReceipt: Bool = false
  ) {
    self.actor = actor
    self.loseChunk = loseChunk
    self.loseReceipt = loseReceipt
    self.corrupt = corrupt
    file = .object([
      "id": .string(Self.fileID), "name": .string("fixture.bin"),
      "media_type": .string("application/octet-stream"), "size": .integer(8),
      "sha256": .string(FileAttachment.digest(Data("expected".utf8))), "state": .string("ready"),
      "owner_id": .string(actor), "team_readable": .bool(false), "revision": .integer(1),
    ])
  }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    if query.kind == .file { return .init(data: file, operationID: nil, warnings: []) }
    guard query.kind == .fileChunk, let offset = query.offset else {
      throw CLIFailure.invalid("Unexpected fixture query.")
    }
    let data =
      corrupt
      ? Data("corrupt!".utf8)
      : bytes.subdata(in: Int(offset)..<min(bytes.count, Int(offset) + FileAttachment.chunkSize))
    return .init(
      data: .object([
        "file_id": .string(Self.fileID), "offset": .integer(offset),
        "data": .string(data.base64EncodedString()),
        "sha256": .string(
          corrupt ? FileAttachment.digest(Data("expected".utf8)) : FileAttachment.digest(data)),
      ]),
      operationID: nil, warnings: [])
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    if let (original, result) = receipts[operationID] {
      guard original == mutation else { throw CLIFailure.invalid("Changed exact operation.") }
      replayedBody = mutation.body
      return result
    }
    let data: JSONValue
    switch mutation.kind {
    case .fileBegin:
      bytes = Data()
      var fields = mutation.body.object!
      fields["id"] = .string(Self.fileID)
      fields["state"] = .string("uploading")
      fields["owner_id"] = .string(actor)
      fields["uploaded_bytes"] = .integer(0)
      fields["team_readable"] = .bool(false)
      file = .object(fields)
      data = file
    case .filePutChunk:
      let chunk = try XCTUnwrap(mutation.body["data"]?.string.flatMap { Data(base64Encoded: $0) })
      guard mutation.body["offset"]?.integer == Int64(bytes.count) else {
        throw CLIFailure.invalid("Wrong append offset.")
      }
      bytes.append(chunk)
      chunkWrites += 1
      data = .object([
        "file_id": .string(Self.fileID), "uploaded_bytes": .integer(Int64(bytes.count)),
      ])
    case .fileFinalize:
      guard FileAttachment.digest(bytes) == file["sha256"]?.string else {
        throw CLIFailure.invalid("Wrong final digest.")
      }
      var fields = file.object!
      fields["state"] = .string("ready")
      fields["uploaded_bytes"] = .integer(Int64(bytes.count))
      file = .object(fields)
      data = file
    case .fileDownloaded:
      let path = try XCTUnwrap(mutation.localFilePath)
      guard try Data(contentsOf: URL(fileURLWithPath: path)) == bytes else {
        throw CLIFailure.invalid("Receipt preceded usable receiver-local content.")
      }
      downloadReceipts += 1
      data = .object([
        "file_id": .string(Self.fileID), "reader_id": .string(actor),
        "size": file["size"]!, "sha256": file["sha256"]!, "content_deleted": .bool(true),
        "notification_id": .string("message_receipt"),
      ])
    default: throw CLIFailure.invalid("Unexpected fixture mutation.")
    }
    let response = CLIResponse(data: data, operationID: operationID, warnings: [])
    receipts[operationID] = (mutation, response)
    if mutation.kind == .filePutChunk && loseChunk {
      loseChunk = false
      throw CLIFailure(code: "unavailable", message: "Lost chunk acknowledgement", retryable: true)
    }
    if mutation.kind == .fileDownloaded && loseReceipt {
      loseReceipt = false
      throw CLIFailure(code: "unavailable", message: "Lost download receipt", retryable: true)
    }
    return response
  }
  func summary() -> (chunkWrites: Int, downloadReceipts: Int, replayedBody: JSONValue?) {
    (chunkWrites, downloadReceipts, replayedBody)
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    AsyncThrowingStream { $0.finish() }
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { $0.finish() }
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async {}
}
