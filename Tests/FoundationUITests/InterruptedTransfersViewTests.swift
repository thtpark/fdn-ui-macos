import AppKit
import Darwin
import Foundation
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationCore
@testable import FoundationUI

private actor DisposableLibraryTransferCLI: AgentCLI {
  struct Stats: Sendable {
    var chunkReadOffsets: [Int64]
    var uploadChunkWrites: Int
    var downloadReceipts: Int
    var finalizedUploadIDs: [String]
  }

  private let preview = PreviewCLI()
  private let actorID = PreviewIDs.mira
  private var mode: String
  private var files: [String: (metadata: JSONValue, bytes: Data)] = [:]
  private var fileOrder: [String] = []
  private var stagedUploads: [String: (metadata: JSONValue, bytes: Data)] = [:]
  private var nextStagedOrdinal = 1
  private var failChunkReadOffset: Int64?
  private var failUploadOffset: Int64?
  private var nextMutationFailure: (code: String, message: String)?
  private var chunkReadOffsets: [Int64] = []
  private var uploadChunkWrites = 0
  private var downloadReceipts = 0
  private var finalizedUploadIDs: [String] = []
  private var observers: [UUID: AsyncThrowingStream<ObservationEvent, any Error>.Continuation] = [:]
  private var subscriptions: [ReadQuery] = []

  init(
    mode: String = "manual",
    files: [(id: String, name: String, mediaType: String, data: Data)] = []
  ) {
    self.mode = mode
    let now = Int64(Date().timeIntervalSince1970)
    for (idx, entry) in files.enumerated() {
      let timestamp = now - 300 + Int64(idx)
      let meta: JSONValue = .object([
        "id": .string(entry.id),
        "name": .string(entry.name),
        "media_type": .string(entry.mediaType),
        "size": .integer(Int64(entry.data.count)),
        "sha256": .string(FileAttachment.digest(entry.data)),
        "state": .string("ready"),
        "owner_id": .string(actorID),
        "team_readable": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(timestamp),
        "finalized_at": .integer(timestamp),
        "published_at": .integer(timestamp),
      ])
      self.files[entry.id] = (meta, entry.data)
      self.fileOrder.append(entry.id)
    }
  }

  func setMode(_ newMode: String) async {
    mode = newMode
    await publishSubscriptions()
  }

  func failNextChunkRead(atOffset offset: Int64) {
    failChunkReadOffset = offset
  }

  func failNextUploadChunk(atOffset offset: Int64) {
    failUploadOffset = offset
  }

  func failNextTransferMutation(code: String = "unavailable", message: String?) {
    if let message {
      nextMutationFailure = (code, message)
    } else {
      nextMutationFailure = nil
    }
  }

  func resetStats() {
    chunkReadOffsets = []
    uploadChunkWrites = 0
    downloadReceipts = 0
    finalizedUploadIDs = []
  }

  func stats() -> Stats {
    Stats(
      chunkReadOffsets: chunkReadOffsets,
      uploadChunkWrites: uploadChunkWrites,
      downloadReceipts: downloadReceipts,
      finalizedUploadIDs: finalizedUploadIDs
    )
  }

  func fileMetadata(id: String) throws -> JSONValue {
    guard let meta = files[id]?.metadata else {
      throw CLIFailure.invalid("Unknown fixture file.")
    }
    return meta
  }

  private func applyMode(to agent: JSONValue) -> JSONValue {
    guard var obj = agent.object else { return agent }
    if obj["id"]?.string == actorID {
      obj["mode"] = .string(mode)
    }
    return .object(obj)
  }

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

    case .status:
      let base = try await preview.query(query)
      var root = base.data.object ?? [:]
      if let agent = root["agent"] {
        root["agent"] = applyMode(to: agent)
      }
      if var local = root["local"]?.object, var work = local["work"]?.object {
        work["mode"] = .string(mode)
        local["work"] = .object(work)
        root["local"] = .object(local)
      }
      return CLIResponse(data: .object(root), operationID: nil, warnings: [])

    case .work:
      let base = try await preview.query(query)
      var local = base.data.object ?? [:]
      if var work = local["work"]?.object {
        work["mode"] = .string(mode)
        local["work"] = .object(work)
      }
      return CLIResponse(data: .object(local), operationID: nil, warnings: [])

    case .agents:
      let base = try await preview.query(query)
      let items = (base.data.array ?? []).map(applyMode(to:))
      return CLIResponse(data: .array(items), operationID: nil, warnings: [])

    case .agent:
      let base = try await preview.query(query)
      return CLIResponse(data: applyMode(to: base.data), operationID: nil, warnings: [])

    case .files:
      let items = fileOrder.compactMap { id -> JSONValue? in
        guard let meta = files[id]?.metadata else { return nil }
        let isDeleted = meta["state"]?.string == "deleted"
        return query.archived ? (isDeleted ? meta : nil) : (!isDeleted ? meta : nil)
      }
      return CLIResponse(data: .object(["items": .array(items)]), operationID: nil, warnings: [])

    case .file:
      guard let entry = files[query.id] ?? stagedUploads[query.id] else {
        throw CLIFailure(code: "not-found", message: "Fixture file not found.")
      }
      return CLIResponse(data: entry.metadata, operationID: nil, warnings: [])

    case .fileChunk:
      guard let offset = query.offset, let entry = files[query.id] else {
        throw CLIFailure.invalid("Invalid file chunk query.")
      }
      chunkReadOffsets.append(offset)
      if failChunkReadOffset == offset {
        failChunkReadOffset = nil
        throw CLIFailure(
          code: "unavailable",
          message: "Simulated chunk drop at offset \(offset)",
          retryable: true
        )
      }
      let start = Int(offset)
      let end = min(entry.bytes.count, start + FileAttachment.chunkSize)
      let slice = entry.bytes.subdata(in: start..<end)
      return CLIResponse(
        data: .object([
          "file_id": .string(query.id),
          "offset": .integer(offset),
          "data": .string(slice.base64EncodedString()),
          "sha256": .string(FileAttachment.digest(slice)),
        ]),
        operationID: nil, warnings: [])

    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    switch mutation.kind {
    case .fileBegin, .filePutChunk, .fileFinalize, .fileDownloaded:
      if let fault = nextMutationFailure {
        nextMutationFailure = nil
        throw CLIFailure(code: fault.code, message: fault.message, retryable: true)
      }
    default:
      break
    }

    let now = Int64(Date().timeIntervalSince1970)
    switch mutation.kind {
    case .fileBegin:
      let id = String(format: "file_f170%028x", nextStagedOrdinal)
      nextStagedOrdinal += 1
      var fields = mutation.body.object ?? [:]
      fields["id"] = .string(id)
      fields["state"] = .string("uploading")
      fields["owner_id"] = .string(actorID)
      fields["uploaded_bytes"] = .integer(0)
      fields["team_readable"] = .bool(false)
      fields["revision"] = .integer(1)
      fields["created_at"] = .integer(now)
      let meta = JSONValue.object(fields)
      stagedUploads[id] = (meta, Data())
      return CLIResponse(data: meta, operationID: operationID, warnings: [])

    case .filePutChunk:
      guard var staged = stagedUploads[mutation.target],
        let encoded = mutation.body["data"]?.string,
        let chunk = Data(base64Encoded: encoded),
        let offset = mutation.body["offset"]?.integer,
        offset == Int64(staged.bytes.count)
      else {
        throw CLIFailure.invalid("Unexpected fixture upload chunk offset.")
      }
      if failUploadOffset == offset {
        failUploadOffset = nil
        throw CLIFailure(
          code: "unavailable",
          message:
            "Chunk upload failed for /Users/alice/Quarterly Plans/source_ui_11111111-1111-1111-1111-111111111111 with Bearer sk-live-secret123 and password=hunter2pass",
          retryable: true
        )
      }
      staged.bytes.append(chunk)
      uploadChunkWrites += 1
      var fields = staged.metadata.object ?? [:]
      fields["uploaded_bytes"] = .integer(Int64(staged.bytes.count))
      staged.metadata = .object(fields)
      stagedUploads[mutation.target] = staged
      return CLIResponse(
        data: .object([
          "file_id": .string(mutation.target),
          "uploaded_bytes": .integer(Int64(staged.bytes.count)),
        ]),
        operationID: operationID, warnings: [])

    case .fileFinalize:
      guard let staged = stagedUploads[mutation.target],
        var fields = staged.metadata.object,
        FileAttachment.digest(staged.bytes) == fields["sha256"]?.string
      else {
        throw CLIFailure.invalid("Upload final digest mismatch.")
      }
      fields["state"] = .string("ready")
      fields["uploaded_bytes"] = .integer(Int64(staged.bytes.count))
      fields["finalized_at"] = .integer(now)
      let finalized = JSONValue.object(fields)
      stagedUploads[mutation.target] = (finalized, staged.bytes)
      files[mutation.target] = (finalized, staged.bytes)
      if !fileOrder.contains(mutation.target) {
        fileOrder.insert(mutation.target, at: 0)
      }
      finalizedUploadIDs.append(mutation.target)
      await publishSubscriptions()
      return CLIResponse(data: finalized, operationID: operationID, warnings: [])

    case .fileDownloaded:
      guard let path = mutation.localFilePath,
        let entry = files[mutation.target],
        try Data(contentsOf: URL(fileURLWithPath: path)) == entry.bytes
      else {
        throw CLIFailure.invalid("Verified local download bytes missing before receipt.")
      }
      downloadReceipts += 1
      let receipt: JSONValue = .object([
        "file_id": .string(mutation.target),
        "reader_id": .string(actorID),
        "size": entry.metadata["size"] ?? .integer(0),
        "sha256": entry.metadata["sha256"] ?? .string(""),
        "content_deleted": .bool(false),
      ])
      await publishSubscriptions()
      return CLIResponse(data: receipt, operationID: operationID, warnings: [])

    case .fileDelete:
      guard let existing = files[mutation.target], var obj = existing.metadata.object else {
        throw CLIFailure(code: "not-found", message: "Fixture file not found.")
      }
      obj["state"] = .string("deleted")
      obj["deleted_at"] = .integer(now)
      obj["revision"] = .integer((obj["revision"]?.integer ?? 1) + 1)
      files[mutation.target] = (.object(obj), existing.bytes)
      await publishSubscriptions()
      return CLIResponse(data: .object(obj), operationID: operationID, warnings: [])

    default:
      let response = try await preview.mutate(mutation, operationID: operationID)
      await publishSubscriptions()
      return response
    }
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      observers[id] = continuation
      continuation.yield(.connection(true))
      continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
    }
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    subscriptions = Array(Set(queries.filter(\.subscribable)))
    await publishSubscriptions()
  }

  func close() async {
    for observer in observers.values { observer.finish() }
    observers.removeAll()
    subscriptions.removeAll()
    await preview.close()
  }

  private func removeObserver(_ id: UUID) {
    observers.removeValue(forKey: id)
  }

  private func publishSubscriptions() async {
    for query in subscriptions {
      if let response = try? await self.query(query) {
        for observer in observers.values {
          observer.yield(.snapshot(query, response))
        }
      }
    }
  }
}

@MainActor
final class InterruptedTransfersViewTests: XCTestCase {
  private struct AccessibilityNodeSnapshot {
    let role: String
    let label: String
    let title: String
    let value: String
    let help: String
    let identifier: String
    let enabled: Bool
  }

  func testInterruptedTransferPresentationCoversDirectionsFallbacksPathsRawIDsAndSecrets()
    throws
  {
    let binding = try IdentityBinding(
      .object([
        "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("device_preview_mac"),
        "device_name": .string("Preview Mac"),
        "instance_id": .string("foundation_preview"),
        "generation": .integer(1),
        "owner_generation": .integer(1),
        "state": .string("active"),
        "assurance": .string("Disposable fixture"),
      ]))
    let settings = ConnectionSettings(
      executable: "/tmp/fixture-agent-cli",
      configuration: "/tmp/fixture-agent.json"
    )

    let sameNameUpload = FileTransferJournal(
      id: "ui_11111111-1111-1111-1111-111111111111",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object(["name": .string("/Users/alice/Private/quarterly-report.pdf")]),
      source: "source_ui_11111111-1111-1111-1111-111111111111",
      failure:
        "Chunk upload failed for /Users/alice/.foundation/workspaces/secret/source_ui_11111111-1111-1111-1111-111111111111 with Authorization: Bearer sk-live-secret123456 and password=hunter2pass"
    )
    let sameNameDownload = FileTransferJournal(
      id: "ui_22222222-2222-2222-2222-222222222222",
      binding: binding,
      settings: settings,
      direction: "download",
      declaration: .object(["name": .string("quarterly-report.pdf")]),
      file: .object(["name": .string("quarterly-report.pdf")]),
      failure:
        "Receipt rejected at /Users/alice/Library/Application Support/Foundation/Drafts/.partial_ui_22222222-2222-2222-2222-222222222222 via https://founder:topsecretpw@relay.fdn.local/v1/files?token=tok_998877&sig=abcd1234 --api-key AIzaSyTestKey1234567890"
    )
    let nilFailureDownload = FileTransferJournal(
      id: "ui_33333333-3333-3333-3333-333333333333",
      binding: binding,
      settings: settings,
      direction: "download",
      declaration: .object(["name": .string("field-notes.txt")]),
      failure: nil
    )
    let missingNameUpload = FileTransferJournal(
      id: "ui_44444444-4444-4444-4444-444444444444",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object([:]),
      failure: "   \n\t  "
    )
    let credentialNameUpload = FileTransferJournal(
      id: "ui_55555555-5555-5555-5555-555555555555",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object(["name": .string("Basic demo")]),
      failure: "Relay rejected Bearer abc123 on op_0123456789abcdef0123456789abcdef"
    )
    let longName =
      "extremely_long_audit_artifact_filename_for_macos_recovery_banner_wrapping_and_middle_truncation_verification_2026_final_v2.pdf"
    let longFailure =
      "Chunk receipt does not match the exact bytes/offset during HTTP/1.1 503 retry: "
      + String(repeating: "upstream gateway timed out while verifying chunk digest ", count: 6)
    let longUpload = FileTransferJournal(
      id: "ui_66666666-6666-6666-6666-666666666666",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object(["name": .string(longName)]),
      failure: longFailure
    )
    var completed = sameNameUpload
    completed.complete = true

    let entries = InterruptedTransferPresentation.entries(
      for: [
        sameNameDownload, completed, credentialNameUpload, longUpload, sameNameUpload,
        nilFailureDownload, missingNameUpload,
      ]
    )
    XCTAssertEqual(entries.count, 6)
    XCTAssertEqual(
      entries.map(\.journal.id),
      [
        longUpload.id,
        nilFailureDownload.id,
        sameNameUpload.id,
        sameNameDownload.id,
        missingNameUpload.id,
        credentialNameUpload.id,
      ]
    )

    let uploadEntry = try XCTUnwrap(entries.first { $0.journal.id == sameNameUpload.id })
    let downloadEntry = try XCTUnwrap(entries.first { $0.journal.id == sameNameDownload.id })
    XCTAssertEqual(uploadEntry.presentation.direction, .upload)
    XCTAssertEqual(downloadEntry.presentation.direction, .download)
    XCTAssertEqual(uploadEntry.presentation.direction.badgeTitle, "Upload")
    XCTAssertEqual(downloadEntry.presentation.direction.badgeTitle, "Download")
    XCTAssertEqual(uploadEntry.presentation.displayTitle, "quarterly-report.pdf")
    XCTAssertEqual(downloadEntry.presentation.displayTitle, "quarterly-report.pdf")
    XCTAssertEqual(
      uploadEntry.presentation.reconcileAccessibilityLabel,
      "Reconcile upload for quarterly-report.pdf"
    )
    XCTAssertEqual(
      downloadEntry.presentation.reconcileAccessibilityLabel,
      "Reconcile download for quarterly-report.pdf"
    )
    XCTAssertEqual(
      uploadEntry.presentation.reason,
      InterruptedTransferPresentation.SafeReasonCategory.connectionOrRelay.rawValue
    )
    XCTAssertEqual(
      downloadEntry.presentation.reason,
      InterruptedTransferPresentation.SafeReasonCategory.verification.rawValue
    )

    // Duplicate same-direction fallback names disambiguate cleanly without raw IDs or leaked credentials.
    let unnamed1 = try XCTUnwrap(entries.first { $0.journal.id == missingNameUpload.id })
    let unnamed2 = try XCTUnwrap(entries.first { $0.journal.id == credentialNameUpload.id })
    XCTAssertEqual(unnamed1.presentation.displayTitle, "Unnamed file (1 of 2)")
    XCTAssertEqual(unnamed2.presentation.displayTitle, "Unnamed file (2 of 2)")
    XCTAssertEqual(
      unnamed1.presentation.reconcileAccessibilityLabel,
      "Reconcile upload for Unnamed file (1 of 2)"
    )
    XCTAssertEqual(
      unnamed2.presentation.reconcileAccessibilityLabel,
      "Reconcile upload for Unnamed file (2 of 2)"
    )
    XCTAssertFalse(unnamed1.presentation.hasRecordedFailure)
    XCTAssertEqual(
      unnamed1.presentation.reason, InterruptedTransferPresentation.absentReasonFallback)
    XCTAssertEqual(
      unnamed2.presentation.reason,
      InterruptedTransferPresentation.SafeReasonCategory.connectionOrRelay.rawValue
    )

    let nilFailureEntry = try XCTUnwrap(entries.first { $0.journal.id == nilFailureDownload.id })
    XCTAssertFalse(nilFailureEntry.presentation.hasRecordedFailure)
    XCTAssertEqual(
      nilFailureEntry.presentation.reason,
      InterruptedTransferPresentation.absentReasonFallback
    )
    XCTAssertEqual(
      nilFailureEntry.presentation.accessibilitySummaryLabel,
      "Interrupted download, field-notes.txt. \(InterruptedTransferPresentation.absentReasonFallback)"
    )

    let longEntry = try XCTUnwrap(entries.first { $0.journal.id == longUpload.id })
    XCTAssertEqual(longEntry.presentation.fullFileName, longName)
    XCTAssertLessThanOrEqual(
      longEntry.presentation.fileName.count,
      InterruptedTransferPresentation.maxFileNameCharacters
    )
    XCTAssertTrue(longEntry.presentation.fileName.contains("…"))
    XCTAssertTrue(longEntry.presentation.fileName.hasSuffix(".pdf"))
    XCTAssertLessThanOrEqual(
      longEntry.presentation.reason.count,
      InterruptedTransferPresentation.maxReasonCharacters
    )
    XCTAssertEqual(
      longEntry.presentation.reason,
      InterruptedTransferPresentation.SafeReasonCategory.verification.rawValue)
    for direction in ["upload", "download"] {
      let secret = FileTransferJournal(
        id: "ui_credential", binding: binding, settings: settings, direction: direction,
        declaration: .object(["name": .string("passcode=123456.pdf")]),
        failure: "Relay rejected otp=123456")
      for failure in [nil, "Custom failure 123456"] as [String?] {
        let row = InterruptedTransferPresentation(journal: secret, retryFailureOverride: failure)
        XCTAssertEqual(row.fullFileName, "Unnamed file")
        for label in [
          row.fullFileName, row.displayTitle, row.reason, row.accessibilitySummaryLabel,
          row.reconcileAccessibilityLabel,
        ] {
          XCTAssertFalse(label.contains("123456"))
        }
      }
    }

    let forbidden = [
      "ui_11111111", "ui_22222222", "ui_33333333", "ui_44444444", "ui_55555555", "ui_66666666",
      "source_ui_", ".partial_ui_", "op_0123456789abcdef", "/Users", "alice", ".foundation",
      "Application Support", "sk-live-secret", "hunter2pass", "topsecretpw", "relay.fdn.local",
      "tok_998877", "AIzaSyTestKey", "Basic demo", "Bearer", "abc123",
    ]
    for entry in entries {
      for token in forbidden {
        XCTAssertFalse(entry.presentation.displayTitle.contains(token), token)
        XCTAssertFalse(entry.presentation.reason.contains(token), token)
        XCTAssertFalse(entry.presentation.accessibilitySummaryLabel.contains(token), token)
        XCTAssertFalse(entry.presentation.reconcileAccessibilityLabel.contains(token), token)
      }
    }

    // Raw IDs, spaced paths, and short credentials in filenames and diagnostics.
    for unsafeName in [
      "", "   ", ".", "..", ".env",
      "ui_11111111-1111-1111-1111-111111111111",
      "file_d0710000000000000000000000000002",
      ".partial_ui_11111111-1111-1111-1111-111111111111",
      "partial_download_12345.json",
      "transfer_ui_11111111-1111-1111-1111-111111111111.json",
      "11111111-2222-3333-4444-555555555555",
      "/Users/alice/Quarterly Plans/",
      "%2FUsers%2Falice%2FQuarterly%20Plans%2Fnotes.txt",
      "Basic demo", "Basic YTpi.pdf", "Bearer abc123", "Negotiate demo9",
      "Digest realm=fdn", "Authorization x1", "password_export.txt", "secret_notes.pdf",
      "token_123.pdf", "sk-123.txt", "ghp_123.txt",
    ] {
      XCTAssertEqual(
        InterruptedTransferPresentation.sanitizeFullFileNameString(unsafeName),
        "Unnamed file",
        "Expected Unnamed file for \(unsafeName)"
      )
    }

    for (safeInput, expectedLeaf) in [
      ("quarterly-report.pdf", "quarterly-report.pdf"),
      ("/Users/alice/Private/quarterly-report.pdf", "quarterly-report.pdf"),
      ("Basic Plan.pdf", "Basic Plan.pdf"),
      ("Basic Plan (2026).pdf", "Basic Plan (2026).pdf"),
      ("Daily Digest (2026).pdf", "Daily Digest (2026).pdf"),
      ("basic-overview.pdf", "basic-overview.pdf"),
      ("icon@2x.png", "icon@2x.png"),
      ("deploy_ed25519.pub", "deploy_ed25519.pub"),
    ] {
      XCTAssertEqual(
        InterruptedTransferPresentation.sanitizeFullFileNameString(safeInput),
        expectedLeaf
      )
    }

    for (unsafeFailure, expectedCategory) in [
      ("Interrupted at /Users/alice/Quarterly Plans/notes.txt", .fallback),
      (
        "Open transfer file failed for /Users/alice/Quarterly Plans/Board Drafts/notes.txt: No such file",
        .localFileUnavailable
      ),
      ("Permission denied while reading Quarterly Plans/notes.txt", .accessDenied),
      (#"Write error on C:\Users\Alice Smith\Quarterly Plans\notes.txt"#, .fallback),
      ("Relay rejected Bearer abc123", .connectionOrRelay),
      ("Unauthorized Bearer z9", .accessDenied),
      ("Relay rejected Basic YTpi", .connectionOrRelay),
      ("Failed reconciling ui_11111111-1111-1111-1111-111111111111", .fallback),
      ("Mismatch on file_d0710000000000000000000000000002", .fallback),
    ] as [(String, InterruptedTransferPresentation.SafeReasonCategory)] {
      XCTAssertEqual(
        InterruptedTransferPresentation.sanitizeErrorText(unsafeFailure),
        expectedCategory.rawValue
      )
    }

    // Long-name search and delete confirmation keep full safe middle tokens while compact display abbreviates.
    let invoiceName =
      String(repeating: "a", count: 60) + "invoice" + String(repeating: "b", count: 40) + ".pdf"
    let receiptName =
      String(repeating: "a", count: 60) + "receipt" + String(repeating: "b", count: 40) + ".pdf"
    XCTAssertEqual(
      InterruptedTransferPresentation.sanitizeFileNameString(invoiceName),
      InterruptedTransferPresentation.sanitizeFileNameString(receiptName)
    )
    let rawFiles: [JSONValue] = [
      .object([
        "id": .string("file_00000000000000000000000000000001"),
        "name": .string(receiptName),
        "media_type": .string("application/pdf"),
        "size": .integer(32),
        "sha256": .string(String(repeating: "a", count: 64)),
        "state": .string("ready"),
        "owner_id": .string(PreviewIDs.mira),
      ]),
      .object([
        "id": .string("file_00000000000000000000000000000002"),
        "name": .string(invoiceName),
        "media_type": .string("application/pdf"),
        "size": .integer(32),
        "sha256": .string(String(repeating: "b", count: 64)),
        "state": .string("ready"),
        "owner_id": .string(PreviewIDs.mira),
      ]),
      .object([
        "id": .string("file_00000000000000000000000000000003"),
        "name": .string("Basic Plan.pdf"),
        "media_type": .string("application/pdf"),
        "size": .integer(32),
        "sha256": .string(String(repeating: "c", count: 64)),
        "state": .string("ready"),
        "owner_id": .string(PreviewIDs.mira),
      ]),
      .object([
        "id": .string("file_00000000000000000000000000000004"),
        "name": .string("Basic demo"),
        "media_type": .string("text/plain"),
        "size": .integer(32),
        "sha256": .string(String(repeating: "d", count: 64)),
        "state": .string("ready"),
        "owner_id": .string(PreviewIDs.mira),
      ]),
    ]
    let invoiceMatches = InterruptedTransferPresentation.filteredFileItems(
      from: rawFiles, search: "invoice")
    XCTAssertEqual(invoiceMatches.map(\.id), ["file_00000000000000000000000000000002"])
    XCTAssertEqual(invoiceMatches.first?.name, invoiceName)
    let receiptMatches = InterruptedTransferPresentation.filteredFileItems(
      from: rawFiles, search: "receipt")
    XCTAssertEqual(receiptMatches.map(\.id), ["file_00000000000000000000000000000001"])
    let basicMatches = InterruptedTransferPresentation.filteredFileItems(
      from: rawFiles, search: "Basic")
    XCTAssertEqual(basicMatches.map(\.id), ["file_00000000000000000000000000000003"])
    XCTAssertTrue(
      InterruptedTransferPresentation.filteredFileItems(from: rawFiles, search: "demo").isEmpty)
    XCTAssertNotEqual(
      InterruptedTransferPresentation.deleteConfirmationButtonTitle(
        for: try XCTUnwrap(invoiceMatches.first)),
      InterruptedTransferPresentation.deleteConfirmationButtonTitle(
        for: try XCTUnwrap(receiptMatches.first))
    )
  }

  func testBothMacLibraryViewsRenderSafelyPreserveHoldsSelectExactJournalsAndHandleRetryFailures()
    async throws
  {
    enableAppKitAccessibility()
    try await verifyLibraryViewFlow(useSharedLibraryWorkspace: false)
    try await verifyLibraryViewFlow(useSharedLibraryWorkspace: true)
  }

  func testUncertainPendingTransferHoldRemainsEnforcedUntilReconciled() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MacInterruptedHold-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }

    let store = PrivateStore(root: root.appendingPathComponent("state"))
    let settings = ConnectionSettings(
      executable: "/tmp/fixture-cli", configuration: "/tmp/fixture-config.json")
    let cli = DisposableLibraryTransferCLI(mode: "manual")
    let app = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    app.setVisible(true)
    await app.connect()
    let binding = try XCTUnwrap(app.binding)

    let pendingJournal = FileTransferJournal(
      id: "ui_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object([
        "name": .string("held-upload.txt"),
        "media_type": .string("text/plain"),
        "size": .integer(4),
        "sha256": .string(FileAttachment.digest(Data("hold".utf8))),
        "delete_after_download": .bool(false),
      ]),
      source: "source_ui_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      pending: Mutation(.fileBegin, body: .object(["name": .string("held-upload.txt")])),
      operationID: "ui_12121212-3434-5656-7878-909090909090"
    )
    try await store.saveTransfer(pendingJournal)
    try await app.refreshTransfers()

    let candidateURL = root.appendingPathComponent("new-file.txt")
    try Data("next".utf8).write(to: candidateURL)
    do {
      _ = try await app.uploadFile(source: candidateURL, mediaType: "text/plain")
      XCTFail("Expected existing uncertain-transfer hold to block new transfers.")
    } catch {
      XCTAssertTrue(
        error.localizedDescription.contains("Reconcile the retained uncertain transfer"),
        "Unexpected error: \(error.localizedDescription)"
      )
    }
    _ = await app.shutdown()
  }

  private func verifyLibraryViewFlow(useSharedLibraryWorkspace: Bool) async throws {
    let prefix = useSharedLibraryWorkspace ? "shared-library" : "files-workspace"
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MacInterruptedView-\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }

    let downloadFileID = "file_d0710000000000000000000000000001"
    let missingNameFileID = "file_d0710000000000000000000000000002"
    let basicPlanFileID = "file_d0710000000000000000000000000003"
    let credNamedFileID = "file_d0710000000000000000000000000004"

    let multiChunkDownloadPayload = Data(
      (0..<600_000).map { UInt8(truncatingIfNeeded: ($0 * 29 + 7) ^ ($0 >> 8)) })
    let missingNameDownloadPayload = Data("missing-name-download-payload".utf8)
    let uploadPayload = Data("same-name-upload-payload-bytes".utf8)
    let longNameUploadPayload = Data("long-name-upload-payload-bytes".utf8)
    let credNameUploadPayload = Data("cred-name-upload-payload-bytes".utf8)

    let cli = DisposableLibraryTransferCLI(
      mode: "manual",
      files: [
        (
          id: downloadFileID,
          name: "quarterly-report.pdf",
          mediaType: "application/pdf",
          data: multiChunkDownloadPayload
        ),
        (
          id: missingNameFileID,
          name: "   ",
          mediaType: "text/plain",
          data: missingNameDownloadPayload
        ),
        (
          id: basicPlanFileID,
          name: "Basic Plan.pdf",
          mediaType: "application/pdf",
          data: Data("basic-plan-bytes".utf8)
        ),
        (
          id: credNamedFileID,
          name: "Basic demo",
          mediaType: "text/plain",
          data: Data("cred-named-ready-file".utf8)
        ),
      ]
    )

    let stateRoot = root.appendingPathComponent("state", isDirectory: true)
    let store = PrivateStore(root: stateRoot)
    let settings = ConnectionSettings(
      executable: "/tmp/fixture-agent-cli",
      configuration: root.appendingPathComponent("agent.json").path
    )

    // Seed real interrupted transfers using AppModel + PrivateStore so resume exercises unchanged FileTransferDriver logic.
    let seeder = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    await seeder.connect()
    let binding = try XCTUnwrap(seeder.binding)
    let transferDir = try await store.transferDirectory(binding: binding)

    // 1. Real 600,000-byte download interrupted after chunk 0 (offset 262,144), then failure cleared to nil to test nil failure + offset resume.
    let downloadAttachment = try FileAttachment(await cli.fileMetadata(id: downloadFileID))
    await cli.failNextChunkRead(atOffset: 262_144)
    do {
      _ = try await seeder.downloadFile(downloadAttachment)
      XCTFail("Expected simulated chunk-1 download drop.")
    } catch {}
    var seededDownloadJournal = try XCTUnwrap(
      seeder.transferJournals.first { $0.direction == "download" && !$0.complete })
    let downloadJournalID = seededDownloadJournal.id
    XCTAssertEqual(seededDownloadJournal.offset, 262_144)
    seededDownloadJournal.failure = nil
    try await store.saveTransfer(seededDownloadJournal)

    // 2. Real interrupted upload of same-name "quarterly-report.pdf" with private spaced path + raw ID + secret failure.
    let spacedFolder = root.appendingPathComponent("Quarterly Plans", isDirectory: true)
    try FileManager.default.createDirectory(at: spacedFolder, withIntermediateDirectories: true)
    let uploadSourceURL = spacedFolder.appendingPathComponent("quarterly-report.pdf")
    try uploadPayload.write(to: uploadSourceURL)
    await cli.failNextUploadChunk(atOffset: 0)
    do {
      _ = try await seeder.uploadFile(source: uploadSourceURL, mediaType: "application/pdf")
      XCTFail("Expected simulated upload chunk failure.")
    } catch {}
    let seededUploadJournal = try XCTUnwrap(
      seeder.transferJournals.first { $0.direction == "upload" && !$0.complete })
    let uploadJournalID = seededUploadJournal.id

    // 3. Missing-name interrupted download with standalone short-credential + raw op ID failure.
    let missingJournalID = "ui_33333333-3333-3333-3333-333333333333"
    let missingMeta = try await cli.fileMetadata(id: missingNameFileID)
    let missingJournal = FileTransferJournal(
      id: missingJournalID,
      binding: binding,
      settings: settings,
      direction: "download",
      declaration: .object([
        "id": .string(missingNameFileID),
        "name": .string("   "),
        "media_type": .string("text/plain"),
        "size": .integer(Int64(missingNameDownloadPayload.count)),
        "sha256": .string(FileAttachment.digest(missingNameDownloadPayload)),
      ]),
      file: .object([
        "id": .string(missingNameFileID),
        "name": .string("   "),
        "media_type": .string("text/plain"),
        "size": .integer(Int64(missingNameDownloadPayload.count)),
        "sha256": .string(FileAttachment.digest(missingNameDownloadPayload)),
      ]),
      receipt: missingMeta,
      failure:
        "Relay rejected Bearer abc123 on op_0123456789abcdef0123456789abcdef"
    )
    try await store.saveTransfer(missingJournal)

    // 4. Long-name interrupted upload with nil failure and retained 0600 source bytes.
    let longName =
      "extremely_long_audit_artifact_filename_for_macos_library_recovery_banner_truncation_and_voiceover_check_2026_final_v2.pdf"
    let longJournalID = "ui_44444444-4444-4444-4444-444444444444"
    let longSourceName = "source_" + longJournalID
    try writePrivateFile(
      longNameUploadPayload, to: transferDir.appendingPathComponent(longSourceName))
    let longJournal = FileTransferJournal(
      id: longJournalID,
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object([
        "name": .string(longName),
        "media_type": .string("application/pdf"),
        "size": .integer(Int64(longNameUploadPayload.count)),
        "sha256": .string(FileAttachment.digest(longNameUploadPayload)),
        "delete_after_download": .bool(false),
      ]),
      source: longSourceName,
      failure: nil
    )
    try await store.saveTransfer(longJournal)

    // 5. Credential-named interrupted upload ("Basic demo") with unquoted spaced-path failure and retained 0600 source bytes.
    let credJournalID = "ui_55555555-5555-5555-5555-555555555555"
    let credSourceName = "source_" + credJournalID
    try writePrivateFile(
      credNameUploadPayload, to: transferDir.appendingPathComponent(credSourceName))
    let credJournal = FileTransferJournal(
      id: credJournalID,
      binding: binding,
      settings: settings,
      direction: "upload",
      declaration: .object([
        "name": .string("Basic demo"),
        "media_type": .string("text/plain"),
        "size": .integer(Int64(credNameUploadPayload.count)),
        "sha256": .string(FileAttachment.digest(credNameUploadPayload)),
        "delete_after_download": .bool(false),
      ]),
      source: credSourceName,
      failure: "Interrupted at /Users/alice/Quarterly Plans/notes.txt"
    )
    try await store.saveTransfer(credJournal)
    _ = await seeder.shutdown()

    // Start in AI mode to verify hold preservation disables reconciliation buttons in both views.
    await cli.setMode("ai")
    await cli.resetStats()
    let app = AppModel(preview: false, settings: settings, privateStore: store, client: cli)
    app.setVisible(true)
    await app.connect()
    app.section = .files
    await app.load(ReadQuery(.files))
    try await app.refreshTransfers()
    XCTAssertFalse(app.manualAvailable)
    XCTAssertEqual(app.transferJournals.filter { !$0.complete }.count, 5)

    let rootView: AnyView =
      useSharedLibraryWorkspace
      ? AnyView(
        SharedLibraryWorkspace(model: app, files: true)
          .background(Color.workspaceCanvas)
          .environment(\.scenePhase, .active)
          .environment(\.colorScheme, .light)
      )
      : AnyView(
        FilesWorkspace(model: app)
          .environment(\.scenePhase, .active)
          .environment(\.colorScheme, .light)
      )

    let host = NSHostingView(rootView: rootView)
    let frame = NSRect(x: 0, y: 0, width: 1360, height: 960)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    host.frame = frame

    try await settleLayout(host)
    let lockedOCR = try captureAndRecognize(host, snapshotName: "\(prefix)-interrupted-locked")
    let lockedAX = collectAccessibilitySnapshots(from: host)

    // Verify AI-mode hold notice and disabled specific actions.
    XCTAssertTrue(
      lockedAX.contains {
        $0.label.contains("Switch to manual mode to reconcile interrupted transfers.")
          || $0.value.contains("Switch to manual mode to reconcile interrupted transfers.")
      } || lockedOCR.contains("Switch to manual mode"),
      "Expected manual-mode hold notice in \(prefix)."
    )

    let expectedReconcileLabels = [
      "Reconcile upload for \(InterruptedTransferPresentation.abbreviateFileName(longName))",
      "Reconcile upload for quarterly-report.pdf",
      "Reconcile download for quarterly-report.pdf",
      "Reconcile upload for Unnamed file",
      "Reconcile download for Unnamed file",
    ]
    for label in expectedReconcileLabels {
      let button = try XCTUnwrap(
        findAccessibilityButton(in: host, label: label),
        "Missing button '\(label)' in \(prefix)"
      )
      XCTAssertFalse(
        axIsEnabled(button),
        "Button '\(label)' must stay disabled while AI mode hold is active in \(prefix)."
      )
    }

    // Verify spoken summaries exist for upload, download, nil failure fallback, and safe reasons.
    let allLockedSpoken = lockedAX.map {
      [$0.label, $0.title, $0.value, $0.help].joined(separator: " ")
    }.joined(separator: "\n")
    for expectedSpoken in [
      "Interrupted upload, quarterly-report.pdf. \(InterruptedTransferPresentation.SafeReasonCategory.connectionOrRelay.rawValue)",
      "Interrupted download, quarterly-report.pdf. \(InterruptedTransferPresentation.absentReasonFallback)",
      "Interrupted download, Unnamed file. \(InterruptedTransferPresentation.SafeReasonCategory.connectionOrRelay.rawValue)",
      "Interrupted upload, Unnamed file. \(InterruptedTransferPresentation.SafeReasonCategory.fallback.rawValue)",
      "Basic Plan.pdf",
    ] {
      XCTAssertTrue(
        allLockedSpoken.contains(expectedSpoken) || lockedOCR.contains(expectedSpoken),
        "Missing '\(expectedSpoken)' in \(prefix)"
      )
    }

    assertNoLeakedIdentifiersPathsOrSecrets(
      axNodes: lockedAX,
      ocrText: lockedOCR,
      extraForbidden: [uploadJournalID, downloadJournalID],
      context: "\(prefix) locked state"
    )

    // Switch to manual mode: buttons become enabled.
    await cli.setMode("manual")
    await app.load(ReadQuery(.status))
    await app.refreshCurrent()
    try await settleLayout(host)
    _ = try captureAndRecognize(host, snapshotName: "\(prefix)-interrupted-manual")

    for label in expectedReconcileLabels {
      let button = try XCTUnwrap(findAccessibilityButton(in: host, label: label))
      XCTAssertTrue(
        axIsEnabled(button),
        "Button '\(label)' should enable in manual mode in \(prefix)."
      )
    }

    // 1. Retry failure handling: press "Reconcile upload for quarterly-report.pdf" with a distinct raw spaced-path + raw-ID + short-Bearer error.
    await cli.failNextTransferMutation(
      code: "unavailable",
      message:
        "Relay retry write failed otp=123456 for /Users/alice/Quarterly Plans/retry-notes.txt on \(uploadJournalID) with Bearer retrysecret999"
    )
    do {
      let uploadButton = try XCTUnwrap(
        findAccessibilityButton(in: host, label: "Reconcile upload for quarterly-report.pdf"))
      XCTAssertTrue(axPerformPress(uploadButton))
    }
    try await waitForCondition {
      !app.writing
        && (app.transferJournals.first { $0.id == uploadJournalID }?.failure?.contains(
          "retrysecret999") == true)
    }
    try await settleLayout(host)
    try await waitForCondition {
      guard
        let btn = self.findAccessibilityButton(
          in: host, label: "Reconcile upload for quarterly-report.pdf")
      else { return false }
      return self.axIsEnabled(btn)
    }

    // Confirm download journal was untouched and upload journal remained incomplete with sanitized UI/AX reason.
    let retryFailureStats = await cli.stats()
    XCTAssertEqual(retryFailureStats.chunkReadOffsets, [])
    XCTAssertFalse(
      try XCTUnwrap(app.transferJournals.first { $0.id == uploadJournalID }).complete)
    let retryFailOCR = try captureAndRecognize(host, snapshotName: "\(prefix)-retry-failure")
    let retryFailAX = collectAccessibilitySnapshots(from: host)
    assertNoLeakedIdentifiersPathsOrSecrets(
      axNodes: retryFailAX,
      ocrText: retryFailOCR,
      extraForbidden: [
        uploadJournalID, downloadJournalID, "retry-notes.txt", "retrysecret999", "otp=123456",
      ],
      context: "\(prefix) retry failure state"
    )
    let retrySpoken = retryFailAX.map { [$0.label, $0.value].joined(separator: " ") }.joined(
      separator: "\n")
    XCTAssertTrue(
      retrySpoken.contains(
        InterruptedTransferPresentation.SafeReasonCategory.connectionOrRelay.rawValue)
        || retryFailOCR.contains("Connection or relay error"),
      "Expected sanitized retry failure category in \(prefix)."
    )

    // 2. Correct journal selection & unchanged multi-chunk download resume behavior:
    // Press "Reconcile download for quarterly-report.pdf" while same-name upload is also present.
    await cli.resetStats()
    do {
      let downloadButton = try XCTUnwrap(
        findAccessibilityButton(in: host, label: "Reconcile download for quarterly-report.pdf"))
      XCTAssertTrue(axPerformPress(downloadButton))
    }
    try await waitForCondition {
      !app.writing
        && (app.transferJournals.first { $0.id == downloadJournalID }?.complete == true)
    }
    try await settleLayout(host)
    try await waitForCondition {
      self.findAccessibilityButton(
        in: host, label: "Reconcile download for quarterly-report.pdf") == nil
    }

    let downloadResumeStats = await cli.stats()
    XCTAssertEqual(
      downloadResumeStats.chunkReadOffsets,
      [262_144, 524_288],
      "Download resume must continue from persisted offset 262,144 without re-fetching chunk 0."
    )
    XCTAssertEqual(downloadResumeStats.downloadReceipts, 1)
    XCTAssertTrue(
      try XCTUnwrap(app.transferJournals.first { $0.id == downloadJournalID }).complete)
    XCTAssertFalse(
      try XCTUnwrap(app.transferJournals.first { $0.id == uploadJournalID }).complete,
      "Pressing Reconcile download must select only the download journal, leaving same-name upload untouched."
    )
    XCTAssertNil(
      findAccessibilityButton(in: host, label: "Reconcile download for quarterly-report.pdf"),
      "Completed download row must clear immediately in \(prefix)."
    )
    XCTAssertNotNil(
      findAccessibilityButton(in: host, label: "Reconcile upload for quarterly-report.pdf"),
      "Same-name upload row must remain visible until reconciled in \(prefix)."
    )

    // 3. Reconcile the remaining three uploads cleanly (same-name upload, long-name upload, credential-named upload).
    for (remainingLabel, expectedJournalID) in [
      ("Reconcile upload for quarterly-report.pdf", uploadJournalID),
      (
        "Reconcile upload for \(InterruptedTransferPresentation.abbreviateFileName(longName))",
        longJournalID
      ),
      ("Reconcile upload for Unnamed file", credJournalID),
    ] {
      try await waitForCondition {
        guard let btn = self.findAccessibilityButton(in: host, label: remainingLabel) else {
          return false
        }
        return self.axIsEnabled(btn)
      }
      do {
        let button = try XCTUnwrap(
          findAccessibilityButton(in: host, label: remainingLabel),
          "Missing remaining button '\(remainingLabel)' in \(prefix)"
        )
        XCTAssertTrue(axPerformPress(button))
      }
      try await waitForCondition {
        !app.writing
          && (app.transferJournals.first { $0.id == expectedJournalID }?.complete == true)
      }
      try await settleLayout(host)
      XCTAssertNil(findAccessibilityButton(in: host, label: remainingLabel))
    }

    let uploadResumeStats = await cli.stats()
    XCTAssertEqual(uploadResumeStats.finalizedUploadIDs.count, 3)
    XCTAssertEqual(
      app.transferJournals.filter { !$0.complete }.map(\.id),
      [missingJournalID],
      "Only the unpressed missing-name download should remain before its own reconcile."
    )
    _ = try captureAndRecognize(host, snapshotName: "\(prefix)-after-uploads-reconciled")

    // 4. Reconcile the remaining missing-name download and confirm the interrupted banner/card clears completely.
    try await waitForCondition {
      guard
        let btn = self.findAccessibilityButton(
          in: host, label: "Reconcile download for Unnamed file")
      else { return false }
      return self.axIsEnabled(btn)
    }
    do {
      let missingDownloadButton = try XCTUnwrap(
        findAccessibilityButton(in: host, label: "Reconcile download for Unnamed file"))
      XCTAssertTrue(axPerformPress(missingDownloadButton))
    }
    try await waitForCondition {
      !app.writing && app.transferJournals.filter { !$0.complete }.isEmpty
    }
    try await settleLayout(host)
    XCTAssertNil(findAccessibilityButton(in: host, label: "Reconcile download for Unnamed file"))
    let clearedOCR = try captureAndRecognize(host, snapshotName: "\(prefix)-all-reconciled")
    let clearedAX = collectAccessibilitySnapshots(from: host)
    assertNoLeakedIdentifiersPathsOrSecrets(
      axNodes: clearedAX,
      ocrText: clearedOCR,
      extraForbidden: [
        uploadJournalID, downloadJournalID, "retry-notes.txt", "retrysecret999", "otp=123456",
      ],
      context: "\(prefix) cleared state"
    )

    // Verify ready file with credential-like name ("Basic demo") still downloads using unmodified attachment metadata.
    let credReadyItem = try XCTUnwrap(
      SharedFileItem.items(from: app.resource(ReadQuery(.files)).items).first {
        $0.id == credNamedFileID
      })
    let downloadedCredReadyURL = try await app.downloadFile(
      try XCTUnwrap(credReadyItem.attachment))
    XCTAssertTrue(FileManager.default.fileExists(atPath: downloadedCredReadyURL.path))

    window.orderOut(nil)
    window.contentView = nil
    try await Task.sleep(for: .milliseconds(40))
    _ = await app.shutdown()
  }

  private func assertNoLeakedIdentifiersPathsOrSecrets(
    axNodes: [AccessibilityNodeSnapshot],
    ocrText: String,
    extraForbidden: [String],
    context: String
  ) {
    let forbidden =
      [
        "ui_11111111", "ui_22222222", "ui_33333333", "ui_44444444", "ui_55555555",
        "source_ui_", ".partial_ui_", "op_0123456789abcdef",
        "/Users", "alice", "Quarterly", "Plans", "notes.txt", ".foundation",
        "Bearer", "abc123", "sk-live-secret", "hunter2pass", "Basic demo",
      ] + extraForbidden

    for token in forbidden {
      XCTAssertFalse(
        ocrText.contains(token),
        "Rendered OCR text leaked '\(token)' in \(context): \(ocrText)"
      )
      for node in axNodes {
        for field in [node.label, node.title, node.value, node.help, node.identifier] {
          if field.hasPrefix("file-tile-file_") || field.hasPrefix("file-row-file_") {
            continue
          }
          XCTAssertFalse(
            field.contains(token),
            "Accessibility tree leaked '\(token)' in \(context) (\(node.role)): \(field)"
          )
        }
      }
    }
  }

  private func settleLayout<V: View>(_ host: NSHostingView<V>) async throws {
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))
    host.layoutSubtreeIfNeeded()
  }

  private func waitForCondition(
    timeoutSeconds: Double = 5.0,
    condition: @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
    while !condition() {
      if ContinuousClock.now >= deadline {
        XCTFail("Timed out waiting for transfer condition.")
        return
      }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  private func enableAppKitAccessibility() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let enhancedSel = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
    if app.responds(to: enhancedSel) {
      _ = app.perform(enhancedSel, with: NSNumber(value: true))
    }
  }

  private func axString(_ object: NSObject, selector: Selector) -> String {
    guard object.responds(to: selector),
      let unmanaged = object.perform(selector)
    else { return "" }
    let raw = unmanaged.takeUnretainedValue()
    if let str = raw as? String { return str }
    return String(describing: raw)
  }

  private func axIsEnabled(_ object: NSObject) -> Bool {
    typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool
    let sel = #selector(NSAccessibilityProtocol.isAccessibilityEnabled)
    guard object.responds(to: sel) else { return true }
    let fn = unsafeBitCast(object.method(for: sel), to: BoolGetter.self)
    return fn(object, sel)
  }

  private func axPerformPress(_ object: NSObject) -> Bool {
    typealias PressFn = @convention(c) (AnyObject, Selector) -> Bool
    let sel = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
    guard object.responds(to: sel) else { return false }
    let fn = unsafeBitCast(object.method(for: sel), to: PressFn.self)
    return fn(object, sel)
  }

  private func axChildren(_ object: NSObject) -> [Any] {
    let sel = #selector(NSAccessibilityProtocol.accessibilityChildren)
    guard object.responds(to: sel),
      let unmanaged = object.perform(sel),
      let items = unmanaged.takeUnretainedValue() as? [Any]
    else { return [] }
    return items
  }

  private func collectAccessibilitySnapshots(from root: Any) -> [AccessibilityNodeSnapshot] {
    var results: [AccessibilityNodeSnapshot] = []
    var visited = Set<ObjectIdentifier>()

    func visit(_ item: Any) {
      let anyObj = item as AnyObject
      let oid = ObjectIdentifier(anyObj)
      guard visited.insert(oid).inserted else { return }

      if let obj = item as? NSObject {
        let role = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityRole))
        let label = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityLabel))
        let title = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityTitle))
        let value = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityValue))
        let help = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityHelp))
        let identifier = axString(
          obj, selector: #selector(NSAccessibilityProtocol.accessibilityIdentifier))
        let enabled = axIsEnabled(obj)
        if !label.isEmpty || !title.isEmpty || !value.isEmpty || !help.isEmpty
          || !identifier.isEmpty
        {
          results.append(
            AccessibilityNodeSnapshot(
              role: role,
              label: label,
              title: title,
              value: value,
              help: help,
              identifier: identifier,
              enabled: enabled
            ))
        }
        for child in axChildren(obj) {
          visit(child)
        }
      }
    }

    visit(root)
    return results
  }

  private func findAccessibilityButton(in root: Any, label: String) -> NSObject? {
    var visited = Set<ObjectIdentifier>()

    func search(_ item: Any) -> NSObject? {
      let anyObj = item as AnyObject
      let oid = ObjectIdentifier(anyObj)
      guard visited.insert(oid).inserted else { return nil }

      if let obj = item as? NSObject {
        let role = axString(obj, selector: #selector(NSAccessibilityProtocol.accessibilityRole))
        if role == NSAccessibility.Role.button.rawValue {
          let axLabel = axString(
            obj, selector: #selector(NSAccessibilityProtocol.accessibilityLabel))
          let axTitle = axString(
            obj, selector: #selector(NSAccessibilityProtocol.accessibilityTitle))
          if axLabel == label || axTitle == label {
            return obj
          }
        }
        for child in axChildren(obj) {
          if let found = search(child) { return found }
        }
      }
      return nil
    }

    return search(root)
  }

  private func captureAndRecognize<V: View>(
    _ host: NSHostingView<V>,
    snapshotName: String
  ) throws -> String {
    let bitmap = try captureRetinaBitmap(host)
    let pngBytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(pngBytes.count, 1024)
    if let dirPath = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"] {
      let outDir = URL(fileURLWithPath: dirPath, isDirectory: true)
      try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
      try pngBytes.write(to: outDir.appendingPathComponent("\(snapshotName).png"), options: .atomic)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }

  private func writePrivateFile(_ data: Data, to url: URL) throws {
    _ = unlink(url.path)
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw CLIFailure(code: "storage", message: "Failed creating private fixture file.")
    }
    defer { Darwin.close(fd) }
    try data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < raw.count {
        let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else {
          throw CLIFailure(code: "storage", message: "Failed writing private fixture file.")
        }
        written += n
      }
    }
  }
}
