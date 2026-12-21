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

  private func deterministicPayload(size: Int = 600_000, seed: Int = 16) -> Data {
    var buffer = [UInt8](repeating: 0, count: size)
    for index in 0..<size {
      let chunk = index / FileAttachment.chunkSize
      buffer[index] = UInt8((index &* 31 &+ chunk &* 53 &+ seed) & 0xff)
    }
    return Data(buffer)
  }

  func testDownloadDisconnectAfterFirstChunkRelaunchesAndResumesAt262144() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationResumeDownload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }

    let stateRoot = temporary.appendingPathComponent("state")
    let settings = ConnectionSettings(executable: "/fixture")
    let payload1 = deterministicPayload(size: 600_000, seed: 16)
    let fileID1 = "file_11111111111111111111111111111111"
    let payload2 = deterministicPayload(size: 600_000, seed: 99)
    let fileID2 = "file_22222222222222222222222222222222"
    let client = MultiChunkTransferFixtureCLI(
      files: [
        (
          id: fileID1, name: "pass16-bundle.bin", mediaType: "application/octet-stream",
          data: payload1
        ),
        (
          id: fileID2, name: "pass16-second.bin", mediaType: "application/octet-stream",
          data: payload2
        ),
      ])

    let attachment1 = try FileAttachment(await client.fileMetadata(id: fileID1))
    await client.failNextChunkRead(atOffset: 262_144)

    let app1 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app1.connect()
    XCTAssertTrue(app1.connected)
    let binding = try XCTUnwrap(app1.binding)

    do {
      _ = try await app1.downloadFile(attachment1)
      XCTFail("Expected transport drop at offset 262144")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }

    let firstPassStats = await client.stats()
    XCTAssertEqual(firstPassStats.chunkReadOffsets, [0, 262_144])
    XCTAssertEqual(firstPassStats.downloadReceipts, 0)

    let transferDir = try await PrivateStore(root: stateRoot).transferDirectory(binding: binding)
    let stagedEntries = try FileManager.default.contentsOfDirectory(atPath: transferDir.path)
    XCTAssertEqual(stagedEntries.count, 1)
    let partialName = try XCTUnwrap(stagedEntries.first)
    XCTAssertTrue(partialName.hasPrefix(".partial_ui_"))
    XCTAssertFalse(stagedEntries.contains { $0.hasPrefix(fileID1) })
    let partialURL = transferDir.appendingPathComponent(partialName)
    XCTAssertEqual(try Data(contentsOf: partialURL), payload1.prefix(262_144))
    var partialStat = stat()
    XCTAssertEqual(lstat(partialURL.path, &partialStat), 0)
    XCTAssertEqual(partialStat.st_mode & 0o777, 0o600)

    XCTAssertEqual(app1.transferJournals.count, 1)
    let interrupted = try XCTUnwrap(app1.transferJournals.first)
    XCTAssertFalse(interrupted.complete)
    XCTAssertNil(interrupted.pending)
    XCTAssertEqual(interrupted.direction, "download")
    XCTAssertEqual(interrupted.offset, 262_144)
    XCTAssertEqual(interrupted.chunks.count, 1)
    XCTAssertNotNil(interrupted.failure)
    await app1.shutdown()

    // Cold relaunch 1: resume via resumeTransfer(journal)
    await client.resetQueryStats()
    let app2 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app2.connect()
    let restoredJournal = try XCTUnwrap(app2.transferJournals.first { !$0.complete })
    XCTAssertEqual(restoredJournal.offset, 262_144)
    try await app2.resumeTransfer(restoredJournal)

    let resumedStats = await client.stats()
    XCTAssertEqual(resumedStats.chunkReadOffsets, [262_144, 524_288])
    XCTAssertFalse(resumedStats.chunkReadOffsets.contains(0))
    XCTAssertEqual(resumedStats.downloadReceipts, 1)
    XCTAssertTrue(app2.transferJournals.allSatisfy(\.complete))

    let finalURL1 = transferDir.appendingPathComponent("\(fileID1)_\(attachment1.sha256).bin")
    XCTAssertEqual(try Data(contentsOf: finalURL1), payload1)
    var finalStat1 = stat()
    XCTAssertEqual(lstat(finalURL1.path, &finalStat1), 0)
    XCTAssertEqual(finalStat1.st_mode & 0o777, 0o600)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: transferDir.path),
      [finalURL1.lastPathComponent])
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: stateRoot.path)
        .contains { $0.hasPrefix("partial_download_") })

    // Second interrupted download resumed after relaunch via downloadFile(attachment)
    let attachment2 = try FileAttachment(await client.fileMetadata(id: fileID2))
    await client.failNextChunkRead(atOffset: 262_144)
    do {
      _ = try await app2.downloadFile(attachment2)
      XCTFail("Expected transport drop at offset 262144 for second attachment")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }
    await app2.shutdown()

    await client.resetQueryStats()
    let app3 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app3.connect()
    let finalURL2 = try await app3.downloadFile(attachment2)
    let secondResumedStats = await client.stats()
    XCTAssertEqual(secondResumedStats.chunkReadOffsets, [262_144, 524_288])
    XCTAssertEqual(try Data(contentsOf: finalURL2), payload2)
    XCTAssertTrue(app3.transferJournals.allSatisfy(\.complete))
    XCTAssertEqual(app3.transferJournals.count, 2)
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: transferDir.path)),
      Set([finalURL1.lastPathComponent, finalURL2.lastPathComponent]))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: stateRoot.path)
        .contains { $0.hasPrefix("partial_download_") })
    await app3.shutdown()
  }

  func testInvalidAndMismatchedPartialsAreRejectedSafelyBeforeExposingBytesOrReceipt() async throws
  {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationInvalidPartials-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }

    let binding = try IdentityBinding(
      .object([
        "agent_id": .string(PreviewIDs.mira), "instance_id": .string("instance_preview"),
        "generation": .integer(1),
      ]))
    let settings = ConnectionSettings(executable: "/fixture")
    let payload = deterministicPayload(size: 600_000, seed: 42)
    let fileID = "file_33333333333333333333333333333333"

    // 1. Mismatched declaration (stale SHA-256 in PartialDownloadRecord): rejected, restarts at 0
    do {
      let stateRoot = temporary.appendingPathComponent("case-mismatch")
      let client = MultiChunkTransferFixtureCLI(
        files: [
          (id: fileID, name: "artifact.bin", mediaType: "application/octet-stream", data: payload)
        ])
      let attachment = try FileAttachment(await client.fileMetadata(id: fileID))
      await client.failNextChunkRead(atOffset: 262_144)
      let driver1 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver1.download(attachment)
        XCTFail("Expected drop")
      } catch {}

      let reopenedStore = PrivateStore(root: stateRoot)
      let loadedMismatchRecord = try await reopenedStore.partialDownload(
        fileID: fileID, binding: binding)
      var record = try XCTUnwrap(loadedMismatchRecord)
      var mismatchedDecl = record.declaration.object!
      mismatchedDecl["sha256"] = .string(String(repeating: "f", count: 64))
      record = PartialDownloadRecord(
        id: record.id, binding: binding, declaration: .object(mismatchedDecl),
        source: record.source, offset: record.offset, chunks: record.chunks)
      try await reopenedStore.savePartialDownload(record)

      await client.resetQueryStats()
      let driver2 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      let downloaded = try await driver2.download(attachment)
      let stats = await client.stats()
      XCTAssertEqual(stats.chunkReadOffsets, [0, 262_144, 524_288])
      XCTAssertEqual(try Data(contentsOf: downloaded), payload)
      XCTAssertEqual(stats.downloadReceipts, 1)
    }

    // 2. Corrupted partial bytes on disk (fails ChunkReceipt SHA-256): rejected, restarts at 0
    do {
      let stateRoot = temporary.appendingPathComponent("case-corrupt-bytes")
      let client = MultiChunkTransferFixtureCLI(
        files: [
          (id: fileID, name: "artifact.bin", mediaType: "application/octet-stream", data: payload)
        ])
      let attachment = try FileAttachment(await client.fileMetadata(id: fileID))
      await client.failNextChunkRead(atOffset: 262_144)
      let driver1 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver1.download(attachment)
        XCTFail("Expected drop")
      } catch {}

      let store2 = PrivateStore(root: stateRoot)
      let loadedCorruptRecord = try await store2.partialDownload(fileID: fileID, binding: binding)
      let record = try XCTUnwrap(loadedCorruptRecord)
      let dir = try await store2.transferDirectory(binding: binding)
      let partialURL = dir.appendingPathComponent(record.source)
      var tampered = try Data(contentsOf: partialURL)
      tampered[128] ^= 0xff
      try tampered.write(to: partialURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: partialURL.path)

      await client.resetQueryStats()
      let loadedTransfers = try await store2.transfers(binding: binding)
      let journal = try XCTUnwrap(loadedTransfers.first)
      let driver2 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      _ = try await driver2.resume(journal)
      let stats = await client.stats()
      XCTAssertEqual(stats.chunkReadOffsets, [0, 262_144, 524_288])
      let finalURL = dir.appendingPathComponent("\(fileID)_\(attachment.sha256).bin")
      XCTAssertEqual(try Data(contentsOf: finalURL), payload)
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: dir.path), [finalURL.lastPathComponent])
    }

    // 3. Truncated partial file (< recorded 262144 offset): rejected, restarts at 0
    do {
      let stateRoot = temporary.appendingPathComponent("case-truncated")
      let client = MultiChunkTransferFixtureCLI(
        files: [
          (id: fileID, name: "artifact.bin", mediaType: "application/octet-stream", data: payload)
        ])
      let attachment = try FileAttachment(await client.fileMetadata(id: fileID))
      await client.failNextChunkRead(atOffset: 262_144)
      let driver1 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver1.download(attachment)
        XCTFail("Expected drop")
      } catch {}

      let store2 = PrivateStore(root: stateRoot)
      let loadedTruncatedRecord = try await store2.partialDownload(fileID: fileID, binding: binding)
      let record = try XCTUnwrap(loadedTruncatedRecord)
      let dir = try await store2.transferDirectory(binding: binding)
      let partialURL = dir.appendingPathComponent(record.source)
      try payload.prefix(100_000).write(to: partialURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: partialURL.path)

      await client.resetQueryStats()
      let driver2 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      let downloaded = try await driver2.download(attachment)
      let stats = await client.stats()
      XCTAssertEqual(stats.chunkReadOffsets, [0, 262_144, 524_288])
      XCTAssertEqual(try Data(contentsOf: downloaded), payload)
    }

    // 4. Forged partial bytes + forged matching chunk receipt: caught by final SHA-256 before expose/receipt
    do {
      let stateRoot = temporary.appendingPathComponent("case-forged-final-sha")
      let client = MultiChunkTransferFixtureCLI(
        files: [
          (id: fileID, name: "artifact.bin", mediaType: "application/octet-stream", data: payload)
        ])
      let attachment = try FileAttachment(await client.fileMetadata(id: fileID))
      await client.failNextChunkRead(atOffset: 262_144)
      let driver1 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver1.download(attachment)
        XCTFail("Expected drop")
      } catch {}

      let store2 = PrivateStore(root: stateRoot)
      let loadedForgedRecord = try await store2.partialDownload(fileID: fileID, binding: binding)
      var record = try XCTUnwrap(loadedForgedRecord)
      let dir = try await store2.transferDirectory(binding: binding)
      let partialURL = dir.appendingPathComponent(record.source)
      var forgedChunk = try Data(contentsOf: partialURL)
      forgedChunk[0] ^= 0xff
      try forgedChunk.write(to: partialURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: partialURL.path)
      record.chunks[0] = .init(
        offset: 0, size: FileAttachment.chunkSize, sha256: FileAttachment.digest(forgedChunk),
        operationID: "chunk_0")
      try await store2.savePartialDownload(record)

      let driver2 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver2.download(attachment)
        XCTFail("Forged partial passed final SHA-256 verification")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "incompatible")
      }
      let stats = await client.stats()
      XCTAssertEqual(stats.downloadReceipts, 0)
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
      let cleanedRecord = try await store2.partialDownload(fileID: fileID, binding: binding)
      XCTAssertNil(cleanedRecord)
    }

    // 5. Non-0600 permissions or symlink partial file: rejected without following symlink or exposing bytes
    do {
      let stateRoot = temporary.appendingPathComponent("case-symlink")
      let outsideTarget = temporary.appendingPathComponent("outside-target.bin")
      try payload.prefix(262_144).write(to: outsideTarget)
      let client = MultiChunkTransferFixtureCLI(
        files: [
          (id: fileID, name: "artifact.bin", mediaType: "application/octet-stream", data: payload)
        ])
      let attachment = try FileAttachment(await client.fileMetadata(id: fileID))
      await client.failNextChunkRead(atOffset: 262_144)
      let driver1 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver1.download(attachment)
        XCTFail("Expected drop")
      } catch {}

      let store2 = PrivateStore(root: stateRoot)
      let loadedSymlinkRecord = try await store2.partialDownload(fileID: fileID, binding: binding)
      let record = try XCTUnwrap(loadedSymlinkRecord)
      let dir = try await store2.transferDirectory(binding: binding)
      let partialURL = dir.appendingPathComponent(record.source)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: partialURL.path)

      await client.resetQueryStats()
      let insecureDriver = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await insecureDriver.download(attachment)
        XCTFail("Non-private 0644 partial was accepted")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
      }

      try FileManager.default.removeItem(at: partialURL)
      try FileManager.default.createSymbolicLink(at: partialURL, withDestinationURL: outsideTarget)

      let driver2 = FileTransferDriver(
        store: PrivateStore(root: stateRoot), client: client, binding: binding,
        settings: settings, validate: {})
      do {
        _ = try await driver2.download(attachment)
        XCTFail("Symlink partial was accepted")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: outsideTarget.path))
      let stats = await client.stats()
      XCTAssertEqual(stats.chunkReadOffsets, [])
      XCTAssertEqual(stats.downloadReceipts, 0)
    }
  }

  func testReceiptOnlyRecoveryWithoutRedownloadAndMultiChunkUploadRegression() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationReceiptAndUpload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }

    let stateRoot = temporary.appendingPathComponent("state")
    let settings = ConnectionSettings(executable: "/fixture")
    let downloadPayload = deterministicPayload(size: 600_000, seed: 7)
    let downloadID = "file_44444444444444444444444444444444"
    let client = MultiChunkTransferFixtureCLI(
      files: [
        (
          id: downloadID, name: "receipt-recovery.bin", mediaType: "application/octet-stream",
          data: downloadPayload
        )
      ])
    await client.failNextReceipt()

    let app1 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app1.connect()
    let binding = try XCTUnwrap(app1.binding)
    let attachment = try FileAttachment(await client.fileMetadata(id: downloadID))

    do {
      _ = try await app1.downloadFile(attachment)
      XCTFail("Expected lost receipt acknowledgement")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }

    let pendingReceiptJournal = try XCTUnwrap(app1.transferJournals.first)
    XCTAssertFalse(pendingReceiptJournal.complete)
    XCTAssertEqual(pendingReceiptJournal.pending?.kind, .fileDownloaded)
    let retainedOpID = try XCTUnwrap(pendingReceiptJournal.operationID)
    await app1.shutdown()

    // Relaunch and verify receipt-only recovery performs zero .file or .fileChunk queries
    await client.resetQueryStats()
    let app2 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app2.connect()
    let restoredReceiptJournal = try XCTUnwrap(app2.transferJournals.first { !$0.complete })
    try await app2.resumeTransfer(restoredReceiptJournal)

    let receiptStats = await client.stats()
    XCTAssertEqual(receiptStats.fileMetadataQueries, 0)
    XCTAssertEqual(receiptStats.chunkReadOffsets, [])
    XCTAssertEqual(receiptStats.downloadReceipts, 1)
    XCTAssertEqual(receiptStats.replayedOperationIDs, [retainedOpID])
    XCTAssertTrue(app2.transferJournals.allSatisfy(\.complete))

    let transferDir = try await PrivateStore(root: stateRoot).transferDirectory(binding: binding)
    let finalDownloadURL = transferDir.appendingPathComponent(
      "\(downloadID)_\(attachment.sha256).bin")
    XCTAssertEqual(try Data(contentsOf: finalDownloadURL), downloadPayload)

    // Multi-chunk 600,000-byte upload regression across disconnect + relaunch
    let uploadPayload = deterministicPayload(size: 600_000, seed: 88)
    let uploadSource = temporary.appendingPathComponent("upload-600k.bin")
    try uploadPayload.write(to: uploadSource)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: uploadSource.path)
    await client.failNextUploadChunk(atOffset: 262_144)

    do {
      _ = try await app2.uploadFile(
        source: uploadSource, mediaType: "application/octet-stream",
        recipient: PreviewIDs.atlas, deleteAfterDownload: true)
      XCTFail("Expected upload disconnect at offset 262144")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }
    let incompleteUpload = try XCTUnwrap(app2.transferJournals.first { !$0.complete })
    XCTAssertEqual(incompleteUpload.direction, "upload")
    XCTAssertEqual(incompleteUpload.offset, 262_144)
    let retainedUploadOp = try XCTUnwrap(incompleteUpload.operationID)
    await app2.shutdown()

    let app3 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app3.connect()
    let restoredUpload = try XCTUnwrap(app3.transferJournals.first { !$0.complete })
    try await app3.resumeTransfer(restoredUpload)
    let uploadStats = await client.stats()
    XCTAssertEqual(uploadStats.uploadChunkWrites, 3)
    XCTAssertTrue(uploadStats.replayedOperationIDs.contains(retainedUploadOp))
    let finalUploaded = await client.uploadedData()
    XCTAssertEqual(finalUploaded, uploadPayload)
    XCTAssertTrue(app3.transferJournals.allSatisfy(\.complete))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: transferDir.path),
      [finalDownloadURL.lastPathComponent])
    await app3.shutdown()
  }

  func testRelaunchRecoversInterruptedFinalizationHardLinkedStagePairWithoutRelaxingLinkChecks()
    async throws
  {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationPostLinkRelaunch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: temporary)) }

    let stateRoot = temporary.appendingPathComponent("state")
    let settings = ConnectionSettings(executable: "/fixture")
    let payload1 = deterministicPayload(size: 600_000, seed: 31)
    let fileID1 = "file_55555555555555555555555555555555"
    let payload2 = deterministicPayload(size: 600_000, seed: 63)
    let fileID2 = "file_66666666666666666666666666666666"
    let client = MultiChunkTransferFixtureCLI(
      files: [
        (
          id: fileID1, name: "post-link-resume.bin", mediaType: "application/octet-stream",
          data: payload1
        ),
        (
          id: fileID2, name: "post-link-redownload.bin", mediaType: "application/octet-stream",
          data: payload2
        ),
      ])

    let app0 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app0.connect()
    let binding = try XCTUnwrap(app0.binding)
    await app0.shutdown()

    // 1. Multi-chunk download stops after link() + directory sync and before stage removal
    let attachment1 = try FileAttachment(await client.fileMetadata(id: fileID1))
    let interruptedDriver1 = FileTransferDriver(
      store: PrivateStore(root: stateRoot), client: client, binding: binding,
      settings: settings, validate: {})
    interruptedDriver1.afterFinalizeLinkBeforeStageCleanup = {
      throw CLIFailure(
        code: "unavailable",
        message: "Simulated interruption after link() before removing stage",
        retryable: true)
    }
    do {
      _ = try await interruptedDriver1.download(attachment1)
      XCTFail("Expected post-link interruption before stage removal")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }

    let inspectStore = PrivateStore(root: stateRoot)
    let transferDir = try await inspectStore.transferDirectory(binding: binding)
    let checkpoint1 = try await inspectStore.partialDownload(fileID: fileID1, binding: binding)
    let retainedCheckpoint1 = try XCTUnwrap(checkpoint1)
    let stageURL1 = transferDir.appendingPathComponent(retainedCheckpoint1.source)
    let destinationURL1 = transferDir.appendingPathComponent("\(fileID1)_\(attachment1.sha256).bin")

    var stageStat1 = stat()
    var destStat1 = stat()
    XCTAssertEqual(lstat(stageURL1.path, &stageStat1), 0)
    XCTAssertEqual(lstat(destinationURL1.path, &destStat1), 0)
    XCTAssertEqual(stageStat1.st_dev, destStat1.st_dev)
    XCTAssertEqual(stageStat1.st_ino, destStat1.st_ino)
    XCTAssertEqual(stageStat1.st_nlink, 2)
    XCTAssertEqual(destStat1.st_nlink, 2)
    XCTAssertEqual(destStat1.st_mode & 0o777, 0o600)
    XCTAssertEqual(destStat1.st_size, Int64(payload1.count))
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(atPath: stateRoot.path)
        .contains { $0.hasPrefix("partial_download_") })
    let preRelaunchStats1 = await client.stats()
    XCTAssertEqual(preRelaunchStats1.downloadReceipts, 0)

    // Cold relaunch via AppModel.resumeTransfer: 0 chunk reads, 1 receipt, intact dest, no stage/checkpoint
    await client.resetQueryStats()
    let app1 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app1.connect()
    let restoredJournal1 = try XCTUnwrap(app1.transferJournals.first { !$0.complete })
    try await app1.resumeTransfer(restoredJournal1)

    let recoveredStats1 = await client.stats()
    XCTAssertEqual(recoveredStats1.chunkReadOffsets, [])
    XCTAssertEqual(recoveredStats1.downloadReceipts, 1)
    XCTAssertTrue(app1.transferJournals.allSatisfy(\.complete))
    XCTAssertEqual(try Data(contentsOf: destinationURL1), payload1)
    var settledStat1 = stat()
    XCTAssertEqual(lstat(destinationURL1.path, &settledStat1), 0)
    XCTAssertEqual(settledStat1.st_nlink, 1)
    XCTAssertEqual(settledStat1.st_mode & 0o777, 0o600)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stageURL1.path))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: transferDir.path),
      [destinationURL1.lastPathComponent])
    let clearedCheckpoint1 = try await PrivateStore(root: stateRoot).partialDownload(
      fileID: fileID1, binding: binding)
    XCTAssertNil(clearedCheckpoint1)
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: stateRoot.path)
        .contains { $0.hasPrefix("partial_download_") })
    await app1.shutdown()

    // 2. Cold relaunch via AppModel.downloadFile with both names and checkpoint present
    let attachment2 = try FileAttachment(await client.fileMetadata(id: fileID2))
    let interruptedDriver2 = FileTransferDriver(
      store: PrivateStore(root: stateRoot), client: client, binding: binding,
      settings: settings, validate: {})
    interruptedDriver2.afterFinalizeLinkBeforeStageCleanup = {
      throw CLIFailure(
        code: "unavailable",
        message: "Simulated interruption after link() before removing stage",
        retryable: true)
    }
    do {
      _ = try await interruptedDriver2.download(attachment2)
      XCTFail("Expected post-link interruption for second attachment")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "unavailable")
    }

    let checkpoint2 = try await PrivateStore(root: stateRoot).partialDownload(
      fileID: fileID2, binding: binding)
    let stageURL2 = transferDir.appendingPathComponent(try XCTUnwrap(checkpoint2).source)
    let destinationURL2 = transferDir.appendingPathComponent("\(fileID2)_\(attachment2.sha256).bin")
    var destStat2 = stat()
    XCTAssertEqual(lstat(destinationURL2.path, &destStat2), 0)
    XCTAssertEqual(destStat2.st_nlink, 2)

    await client.resetQueryStats()
    let app2 = AppModel(
      preview: false, settings: settings, privateStore: PrivateStore(root: stateRoot),
      client: client)
    await app2.connect()
    let recoveredURL2 = try await app2.downloadFile(attachment2)
    XCTAssertEqual(recoveredURL2.standardizedFileURL, destinationURL2.standardizedFileURL)
    let recoveredStats2 = await client.stats()
    XCTAssertEqual(recoveredStats2.chunkReadOffsets, [])
    XCTAssertEqual(recoveredStats2.downloadReceipts, 2)
    XCTAssertEqual(try Data(contentsOf: destinationURL2), payload2)
    var settledStat2 = stat()
    XCTAssertEqual(lstat(destinationURL2.path, &settledStat2), 0)
    XCTAssertEqual(settledStat2.st_nlink, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stageURL2.path))
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: transferDir.path)),
      Set([destinationURL1.lastPathComponent, destinationURL2.lastPathComponent]))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: stateRoot.path)
        .contains { $0.hasPrefix("partial_download_") })
    await app2.shutdown()

    // 3. Unrelated hard links are still rejected without sending receipts or unlinking outside files
    do {
      let unrelatedRoot = temporary.appendingPathComponent("unrelated-links")
      let outsideFile = temporary.appendingPathComponent("outside-hardlink.bin")
      try payload1.write(to: outsideFile)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: outsideFile.path)

      let guardClient = MultiChunkTransferFixtureCLI(
        files: [
          (
            id: fileID1, name: attachment1.name, mediaType: attachment1.mediaType,
            data: payload1
          )
        ])
      let guardStore = PrivateStore(root: unrelatedRoot)
      let guardDir = try await guardStore.transferDirectory(binding: binding)
      let destURL = guardDir.appendingPathComponent("\(fileID1)_\(attachment1.sha256).bin")
      try payload1.write(to: destURL)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destURL.path)

      // 3a. Stage has 2 links to a DIFFERENT inode than destination -> reject
      let partialID = "ui_" + UUID().uuidString.lowercased()
      let stageName = ".partial_" + partialID
      let stageURL = guardDir.appendingPathComponent(stageName)
      XCTAssertEqual(link(outsideFile.path, stageURL.path), 0)
      let declaration: JSONValue = .object([
        "id": .string(attachment1.id), "name": .string(attachment1.name),
        "media_type": .string(attachment1.mediaType), "size": .integer(attachment1.size),
        "sha256": .string(attachment1.sha256),
      ])
      try await guardStore.savePartialDownload(
        PartialDownloadRecord(
          id: partialID, binding: binding, declaration: declaration, source: stageName,
          offset: 262_144,
          chunks: [
            .init(
              offset: 0, size: 262_144,
              sha256: FileAttachment.digest(payload1.prefix(262_144)), operationID: "chunk_0")
          ]))
      let guardDriver = FileTransferDriver(
        store: guardStore, client: guardClient, binding: binding, settings: settings, validate: {})
      do {
        _ = try await guardDriver.download(attachment1)
        XCTFail("Unrelated hard-linked partial stage was accepted")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
        XCTAssertTrue((error as? CLIFailure)?.message.contains("not a link") == true)
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: stageURL.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))

      // 3b. Stage and destination share an inode, PLUS a 3rd link exists (st_nlink == 3) -> reject
      try FileManager.default.removeItem(at: stageURL)
      let thirdLink = temporary.appendingPathComponent("third-link.bin")
      XCTAssertEqual(link(destURL.path, stageURL.path), 0)
      XCTAssertEqual(link(destURL.path, thirdLink.path), 0)
      do {
        _ = try await guardDriver.download(attachment1)
        XCTFail("Three-link shared inode was accepted")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
        XCTAssertTrue((error as? CLIFailure)?.message.contains("not a link") == true)
      }

      // 3c. Destination has an external link (st_nlink == 2) without a paired partial stage -> reject
      try FileManager.default.removeItem(at: stageURL)
      try await guardStore.deletePartialDownload(fileID: fileID1, binding: binding)
      do {
        _ = try await guardDriver.download(attachment1)
        XCTFail("Externally hard-linked destination was accepted")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
        XCTAssertTrue((error as? CLIFailure)?.message.contains("not a link") == true)
      }
      let guardStats = await guardClient.stats()
      XCTAssertEqual(guardStats.chunkReadOffsets, [])
      XCTAssertEqual(guardStats.downloadReceipts, 0)
    }
  }
}

private actor MultiChunkTransferFixtureCLI: AgentCLI {
  struct Stats: Sendable {
    var fileMetadataQueries: Int
    var chunkReadOffsets: [Int64]
    var uploadChunkWrites: Int
    var downloadReceipts: Int
    var replayedOperationIDs: [String]
  }

  private let preview = PreviewCLI()
  private let actorID = PreviewIDs.mira
  private var files: [String: (metadata: JSONValue, bytes: Data)] = [:]
  private var failChunkReadOffset: Int64?
  private var failReceiptOnce = false
  private var failUploadOffset: Int64?
  private var fileMetadataQueries = 0
  private var chunkReadOffsets: [Int64] = []
  private var uploadChunkWrites = 0
  private var downloadReceipts = 0
  private var replayedOperationIDs: [String] = []
  private var stagedUploadID = "file_99999999999999999999999999999999"
  private var stagedUploadMeta: JSONValue?
  private var stagedUploadBytes = Data()
  private var mutationReceipts: [String: (Mutation, CLIResponse)] = [:]

  init(files: [(id: String, name: String, mediaType: String, data: Data)]) {
    for entry in files {
      let meta: JSONValue = .object([
        "id": .string(entry.id), "name": .string(entry.name),
        "media_type": .string(entry.mediaType), "size": .integer(Int64(entry.data.count)),
        "sha256": .string(FileAttachment.digest(entry.data)), "state": .string("ready"),
        "owner_id": .string(actorID), "team_readable": .bool(false), "revision": .integer(1),
      ])
      self.files[entry.id] = (meta, entry.data)
    }
  }

  func fileMetadata(id: String) throws -> JSONValue {
    guard let meta = files[id]?.metadata else { throw CLIFailure.invalid("Unknown fixture file.") }
    return meta
  }

  func failNextChunkRead(atOffset offset: Int64) { failChunkReadOffset = offset }
  func failNextReceipt() { failReceiptOnce = true }
  func failNextUploadChunk(atOffset offset: Int64) { failUploadOffset = offset }
  func resetQueryStats() {
    fileMetadataQueries = 0
    chunkReadOffsets = []
    replayedOperationIDs = []
  }
  func stats() -> Stats {
    Stats(
      fileMetadataQueries: fileMetadataQueries, chunkReadOffsets: chunkReadOffsets,
      uploadChunkWrites: uploadChunkWrites, downloadReceipts: downloadReceipts,
      replayedOperationIDs: replayedOperationIDs)
  }
  func uploadedData() -> Data { stagedUploadBytes }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .help:
      let base = try await preview.query(query)
      var commands = base.data["commands"]?.array?.compactMap(\.string) ?? []
      for cmd in ["file list", "file show", "file chunk", "file begin", "file downloaded"]
      where !commands.contains(cmd) {
        commands.append(cmd)
      }
      return CLIResponse(
        data: .object(["commands": .array(commands.map(JSONValue.string))]),
        operationID: nil, warnings: [])
    case .file:
      fileMetadataQueries += 1
      guard let entry = files[query.id] else { throw CLIFailure.invalid("File not found.") }
      return CLIResponse(data: entry.metadata, operationID: nil, warnings: [])
    case .fileChunk:
      guard let offset = query.offset, let entry = files[query.id] else {
        throw CLIFailure.invalid("Invalid file chunk query.")
      }
      chunkReadOffsets.append(offset)
      if failChunkReadOffset == offset {
        failChunkReadOffset = nil
        throw CLIFailure(
          code: "unavailable", message: "Simulated transport drop at offset \(offset)",
          retryable: true)
      }
      let start = Int(offset)
      let end = min(entry.bytes.count, start + FileAttachment.chunkSize)
      let slice = entry.bytes.subdata(in: start..<end)
      return CLIResponse(
        data: .object([
          "file_id": .string(query.id), "offset": .integer(offset),
          "data": .string(slice.base64EncodedString()),
          "sha256": .string(FileAttachment.digest(slice)),
        ]),
        operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    if let (original, saved) = mutationReceipts[operationID] {
      guard original == mutation else {
        throw CLIFailure.invalid("Changed exact retained transfer mutation.")
      }
      replayedOperationIDs.append(operationID)
      return saved
    }
    let data: JSONValue
    switch mutation.kind {
    case .fileBegin:
      stagedUploadBytes = Data()
      var fields = mutation.body.object ?? [:]
      fields["id"] = .string(stagedUploadID)
      fields["state"] = .string("uploading")
      fields["owner_id"] = .string(actorID)
      fields["uploaded_bytes"] = .integer(0)
      fields["team_readable"] = .bool(false)
      let meta = JSONValue.object(fields)
      stagedUploadMeta = meta
      data = meta
    case .filePutChunk:
      guard let encoded = mutation.body["data"]?.string,
        let chunk = Data(base64Encoded: encoded),
        let offset = mutation.body["offset"]?.integer,
        offset == Int64(stagedUploadBytes.count)
      else {
        throw CLIFailure.invalid("Unexpected upload chunk offset or payload.")
      }
      stagedUploadBytes.append(chunk)
      uploadChunkWrites += 1
      data = .object([
        "file_id": .string(stagedUploadID),
        "uploaded_bytes": .integer(Int64(stagedUploadBytes.count)),
      ])
      let response = CLIResponse(data: data, operationID: operationID, warnings: [])
      mutationReceipts[operationID] = (mutation, response)
      if failUploadOffset == offset {
        failUploadOffset = nil
        throw CLIFailure(
          code: "unavailable", message: "Simulated upload acknowledgement drop at \(offset)",
          retryable: true)
      }
      return response
    case .fileFinalize:
      guard var fields = stagedUploadMeta?.object,
        FileAttachment.digest(stagedUploadBytes) == fields["sha256"]?.string
      else {
        throw CLIFailure.invalid("Upload final digest mismatch.")
      }
      fields["state"] = .string("ready")
      fields["uploaded_bytes"] = .integer(Int64(stagedUploadBytes.count))
      let finalized = JSONValue.object(fields)
      stagedUploadMeta = finalized
      files[stagedUploadID] = (finalized, stagedUploadBytes)
      data = finalized
    case .fileDownloaded:
      guard let path = mutation.localFilePath,
        let entry = files[mutation.target],
        try Data(contentsOf: URL(fileURLWithPath: path)) == entry.bytes
      else {
        throw CLIFailure.invalid("Local verified download bytes missing before receipt.")
      }
      downloadReceipts += 1
      data = .object([
        "file_id": .string(mutation.target), "reader_id": .string(actorID),
        "size": entry.metadata["size"]!, "sha256": entry.metadata["sha256"]!,
        "content_deleted": .bool(false), "notification_id": .string("message_receipt_fixture"),
      ])
      let response = CLIResponse(data: data, operationID: operationID, warnings: [])
      mutationReceipts[operationID] = (mutation, response)
      if failReceiptOnce {
        failReceiptOnce = false
        throw CLIFailure(
          code: "unavailable", message: "Simulated lost download receipt", retryable: true)
      }
      return response
    default:
      return try await preview.mutate(mutation, operationID: operationID)
    }
    let response = CLIResponse(data: data, operationID: operationID, warnings: [])
    mutationReceipts[operationID] = (mutation, response)
    return response
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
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
