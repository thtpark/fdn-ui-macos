import Foundation
import XCTest

@testable import FoundationCore

private actor ReferenceCountingCLI: AgentCLI {
  let preview: PreviewCLI
  private var counts: [ReadQuery: Int] = [:]
  private var mutationCalls = 0
  init(founder: Bool = true) { preview = PreviewCLI(founder: founder) }
  func count(_ query: ReadQuery) -> Int { counts[query, default: 0] }
  func mutations() -> Int { mutationCalls }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    counts[query, default: 0] += 1
    if query == ReadQuery(.responsibility, id: "responsibility_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb") {
      return CLIResponse(
        data: .object([
          "id": .string("responsibility_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
          "project_id": .string(PreviewIDs.project),
          "owner_id": .string(PreviewIDs.mira),
          "title": .string("Triage incoming bugs"),
          "instructions": .string("Check newly filed issues without mutating tasks."),
          "trigger": .string("schedule"),
          "interval_minutes": .integer(60),
          "paused": .bool(false),
          "revision": .integer(1),
        ]),
        operationID: nil, warnings: [])
    }
    return try await preview.query(query)
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    mutationCalls += 1
    return try await preview.mutate(mutation, operationID: operationID)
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

@MainActor
final class EntityLinkTests: XCTestCase {
  private func model(client: (any AgentCLI)? = nil) throws -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationEntityLinks-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, privateStore: PrivateStore(root: root), client: client)
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    return model
  }

  func testNamesResolveOffPageOnceWithoutAcknowledgingMessagesOrWriting() async throws {
    let transport = ReferenceCountingCLI()
    let model = try model(client: transport)
    await model.connect()
    let message = try XCTUnwrap(EntityReference(id: "message_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
    let run = try XCTUnwrap(EntityReference(id: "run_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
    let originalReadAt = try await transport.preview.query(message.query).data["read_at"]
    XCTAssertFalse(model.resource(ReadQuery(.inbox)).items.contains { $0.id == message.id })
    await model.loadReferences([message, run, message, run])
    let messageCount = await transport.count(message.query)
    let runCount = await transport.count(run.query)
    XCTAssertEqual(messageCount, 1)
    XCTAssertEqual(runCount, 1)
    XCTAssertEqual(try model.referenceTitle(message), "Onboarding review")
    XCTAssertEqual(try model.referenceTitle(run), "Fictional preview; no execution occurred.")
    XCTAssertEqual(model.referenceRecord(message)?["read_at"], originalReadAt)
    await model.load(ReadQuery(.inbox))
    let unread = try XCTUnwrap(model.resource(ReadQuery(.inbox)).items.first)
    let unreadReference = try XCTUnwrap(unread.id.flatMap(EntityReference.init(id:)))
    await model.loadReferences([unreadReference])
    XCTAssertNil(model.referenceRecord(unreadReference)?["read_at"])
    XCTAssertTrue(model.proposals.isEmpty)
    await model.loadReferences([message, run])
    let repeatedCount = await transport.count(message.query)
    XCTAssertEqual(repeatedCount, 1)
    model.disconnect()
    XCTAssertNil(model.referenceRecord(message))
    XCTAssertNil(model.referenceRecord(run))
  }

  func testMissingReferencesStayExplicitWithoutAutomaticRetryOrMadeUpNames() async throws {
    let transport = ReferenceCountingCLI()
    let model = try model(client: transport)
    await model.connect()
    let missing = try XCTUnwrap(EntityReference(id: "message_cccccccccccccccccccccccccccccccc"))
    await model.loadReferences([missing, missing])
    XCTAssertNotNil(model.resource(missing.query).failure)
    XCTAssertEqual(try model.referenceTitle(missing), "Message unavailable")
    await model.loadReferences([missing])
    let count = await transport.count(missing.query)
    XCTAssertEqual(count, 1)
    XCTAssertTrue(model.proposals.isEmpty)
  }

  func testDesktopRoutesExactRecordsAndBackRetainsTheOriginalTaskContext() async throws {
    let model = try model()
    await model.connect()
    model.section = .tasks
    model.selectedTaskID = PreviewIDs.task
    model.taskFilters.status = "completed"
    model.taskTab = "Worklogs"
    await Task.yield()
    let message = try XCTUnwrap(EntityReference(id: "message_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
    model.openReference(message)
    XCTAssertEqual(model.section, .reference)
    XCTAssertEqual(model.selectedReference, message)
    await model.load(message.query)
    XCTAssertEqual(model.referenceRecord(message)?.id, message.id)
    model.goBack()
    XCTAssertEqual(model.section, .tasks)
    XCTAssertEqual(model.selectedTaskID, PreviewIDs.task)
    XCTAssertEqual(model.taskTab, "Worklogs")
    XCTAssertEqual(model.taskFilters.status, "completed")
    for (prefix, section) in [
      ("agent", WorkspaceSection.agents), ("project", .projects), ("task", .tasks),
      ("note_agent", .notes), ("run", .reference), ("comment", .reference),
      ("worklog", .reference), ("file", .files), ("publication", .reference),
      ("responsibility", .reference),
    ] {
      let reference = try XCTUnwrap(
        EntityReference(id: "\(prefix)_11111111111111111111111111111111"))
      model.openReference(reference)
      XCTAssertEqual(model.section, section, prefix)
      if section == .reference { XCTAssertEqual(model.selectedReference, reference) }
      if section == .files { XCTAssertEqual(model.selectedFileID, reference.id) }
    }
  }

  func testAgentNamesResolveOnlyWhenUnambiguousAndTitlesDoNotBecomeMarkdown() async throws {
    let model = try model()
    await model.connect()
    XCTAssertEqual(model.agentNamed("atlas")?.id, PreviewIDs.atlas)
    XCTAssertNil(model.agentNamed("Not registered"))
    let task = try XCTUnwrap(EntityReference(id: PreviewIDs.task))
    model.resource(task.query).value = .object([
      "id": .string(task.id), "title": .string("[A literal title](https://example.org)"),
    ])
    let blocks = try AttachmentMarkdown.blocks("@\(task.id)", referenceLabel: model.referenceTitle)
    XCTAssertEqual(String(blocks[0].content.characters), "[A literal title](https://example.org)")
    XCTAssertEqual(blocks[0].content.runs.compactMap(\.link), [task.url])
    model.resource(ReadQuery(.agents)).value = .array([
      .object(["id": .string(PreviewIDs.atlas), "name": .string("Duplicate")]),
      .object(["id": .string(PreviewIDs.ember), "name": .string("duplicate")]),
    ])
    XCTAssertNil(model.agentNamed("DUPLICATE"))
  }

  func testStandingResponsibilityReferencesResolveAuthorizedDetailAndExplicitDeniedOrUnavailable()
    async throws
  {
    let founderTransport = ReferenceCountingCLI(founder: true)
    let founderModel = try model(client: founderTransport)
    await founderModel.connect()
    let responsibility = try XCTUnwrap(
      EntityReference(id: "responsibility_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
    let missing = try XCTUnwrap(
      EntityReference(id: "responsibility_cccccccccccccccccccccccccccccccc"))

    founderModel.section = .tasks
    founderModel.selectedTaskID = PreviewIDs.task
    await founderModel.loadReferences([responsibility, responsibility])
    let showCount = await founderTransport.count(responsibility.query)
    let listCount = await founderTransport.count(ReadQuery(.responsibilities))
    let founderMutations = await founderTransport.mutations()
    XCTAssertEqual(showCount, 1)
    XCTAssertEqual(listCount, 0)
    XCTAssertEqual(founderMutations, 0)
    XCTAssertEqual(try founderModel.referenceTitle(responsibility), "Review field tests")
    XCTAssertEqual(founderModel.referenceRecord(responsibility)?.id, responsibility.id)
    XCTAssertNil(founderModel.editor)
    XCTAssertTrue(founderModel.proposals.isEmpty)

    founderModel.openReference(responsibility)
    XCTAssertEqual(founderModel.section, .reference)
    XCTAssertEqual(founderModel.selectedReference, responsibility)
    XCTAssertNil(founderModel.selectedProjectID)
    XCTAssertNil(founderModel.selectedAgentID)
    founderModel.goBack()
    XCTAssertEqual(founderModel.section, .tasks)
    XCTAssertEqual(founderModel.selectedTaskID, PreviewIDs.task)

    await founderModel.loadReferences([missing, missing])
    let missingCount = await founderTransport.count(missing.query)
    XCTAssertEqual(missingCount, 1)
    XCTAssertNotNil(founderModel.resource(missing.query).failure)
    XCTAssertNil(founderModel.referenceRecord(missing))
    XCTAssertEqual(try founderModel.referenceTitle(missing), "Responsibility unavailable")

    let workerTransport = ReferenceCountingCLI(founder: false)
    let workerModel = try model(client: workerTransport)
    await workerModel.connect()
    let owned = try XCTUnwrap(
      EntityReference(id: "responsibility_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
    await workerModel.loadReferences([owned, owned])
    let ownedCount = await workerTransport.count(owned.query)
    XCTAssertEqual(ownedCount, 1)
    XCTAssertEqual(workerModel.referenceRecord(owned)?.id, owned.id)
    XCTAssertEqual(try workerModel.referenceTitle(owned), "Triage incoming bugs")

    workerModel.openReference(responsibility)
    await workerModel.load(responsibility.query)
    let deniedFailure = try XCTUnwrap(workerModel.resource(responsibility.query).failure)
    XCTAssertTrue(
      deniedFailure.contains("Only the Founder and current owner can read this responsibility"),
      deniedFailure)
    XCTAssertNil(workerModel.referenceRecord(responsibility))
    XCTAssertEqual(try workerModel.referenceTitle(responsibility), "Responsibility unavailable")
    let workerMutations = await workerTransport.mutations()
    XCTAssertEqual(workerMutations, 0)
    XCTAssertNil(workerModel.editor)
    XCTAssertTrue(workerModel.proposals.isEmpty)
  }

  func testPinnedPublicationVersionsStayImmutableAfterV2AndRelaunchWhileErrorsNeverSubstituteHead()
    async throws
  {
    let pubID = "publication_77000000000000000000000000000001"
    let v1ID = "publication_version_77000000000000000000000000000001"
    let v2ID = "publication_version_77000000000000000000000000000002"
    let missingID = "publication_version_77000000000000000000000000000099"
    let deniedID = "publication_version_77000000000000000000000000000088"
    let transport = PinnedPublicationVersionCLI(
      pubID: pubID, v1ID: v1ID, v2ID: v2ID, missingID: missingID, deniedID: deniedID)
    let storeRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "PinnedVersionRelaunch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: storeRoot) }

    let v1Ref = try XCTUnwrap(EntityReference(id: v1ID))
    let pubRef = try XCTUnwrap(EntityReference(id: pubID))
    let missingRef = try XCTUnwrap(EntityReference(id: missingID))
    let deniedRef = try XCTUnwrap(EntityReference(id: deniedID))

    // Initial session before relaunch: v1 is pinned, then v2 is published.
    let firstModel = AppModel(
      preview: true, privateStore: PrivateStore(root: storeRoot), client: transport)
    await firstModel.connect()
    await firstModel.loadReferences([v1Ref])
    XCTAssertEqual(try firstModel.referenceTitle(v1Ref), "Release Checklist v1")
    XCTAssertEqual(
      firstModel.referenceRecord(v1Ref)?["publication"]?["body"]?.string,
      "APPROVED_V1_CHECKLIST")
    let pubReadsBeforeOrdinaryLink = await transport.count(ReadQuery(.publication, id: pubID))
    XCTAssertEqual(pubReadsBeforeOrdinaryLink, 0)

    await transport.publishV2()
    _ = await firstModel.shutdown()

    // Cold relaunch against the same store root after v2 is live on the publication head.
    let relaunched = AppModel(
      preview: true, privateStore: PrivateStore(root: storeRoot), client: transport)
    addTeardownBlock { _ = await relaunched.shutdown() }
    await relaunched.connect()

    // Preload mutable publications list + current head (v2) to prove cache propagation never pollutes v1.
    await relaunched.load(ReadQuery(.publications))
    await relaunched.load(pubRef.query)
    XCTAssertEqual(try relaunched.referenceTitle(pubRef), "Unapproved Draft v2")
    XCTAssertEqual(relaunched.referenceRecord(pubRef)?["body"]?.string, "UNAPPROVED_V2_DRAFT")

    // Both parent and child pins target v1Ref: must resolve immutable v1, while ordinary link opens v2.
    await relaunched.loadReferences([v1Ref])
    XCTAssertEqual(try relaunched.referenceTitle(v1Ref), "Release Checklist v1")
    relaunched.openReference(v1Ref)
    XCTAssertEqual(relaunched.section, .reference)
    XCTAssertEqual(relaunched.selectedReference, v1Ref)
    await relaunched.load(v1Ref.query)
    let v1Snapshot = try XCTUnwrap(relaunched.referenceRecord(v1Ref)?["publication"])
    XCTAssertEqual(v1Snapshot["revision"]?.integer, 1)
    XCTAssertEqual(v1Snapshot["title"]?.string, "Release Checklist v1")
    XCTAssertEqual(v1Snapshot["body"]?.string, "APPROVED_V1_CHECKLIST")

    relaunched.openReference(pubRef)
    XCTAssertEqual(relaunched.section, .reference)
    XCTAssertEqual(relaunched.selectedReference, pubRef)
    let v2Record = try XCTUnwrap(relaunched.referenceRecord(pubRef))
    XCTAssertEqual(v2Record["revision"]?.integer, 2)
    XCTAssertEqual(v2Record["body"]?.string, "UNAPPROVED_V2_DRAFT")

    // Missing and inaccessible versions surface explicit errors and never substitute v2 or cached versions.
    await relaunched.load(ReadQuery(.publicationVersions, id: pubID))
    await relaunched.loadReferences([missingRef, deniedRef])
    XCTAssertNotNil(relaunched.resource(missingRef.query).failure)
    XCTAssertNil(relaunched.resource(missingRef.query).value)
    XCTAssertNil(relaunched.referenceRecord(missingRef))
    XCTAssertEqual(try relaunched.referenceTitle(missingRef), "Publication version unavailable")

    XCTAssertNotNil(relaunched.resource(deniedRef.query).failure)
    XCTAssertNil(relaunched.resource(deniedRef.query).value)
    XCTAssertNil(relaunched.referenceRecord(deniedRef))
    XCTAssertEqual(try relaunched.referenceTitle(deniedRef), "Publication version unavailable")

    // If a previously loaded version later becomes inaccessible on reload, stale cached content is cleared.
    await transport.setRevokeV1Access(true)
    await relaunched.load(v1Ref.query, fresh: true)
    XCTAssertNotNil(relaunched.resource(v1Ref.query).failure)
    XCTAssertNil(relaunched.resource(v1Ref.query).value)
    XCTAssertNil(relaunched.referenceRecord(v1Ref))
    XCTAssertEqual(try relaunched.referenceTitle(v1Ref), "Publication version unavailable")
    XCTAssertTrue(relaunched.proposals.isEmpty)
  }
}

private actor PinnedPublicationVersionCLI: AgentCLI {
  let preview = PreviewCLI(founder: true)
  let pubID: String
  let v1ID: String
  let v2ID: String
  let missingID: String
  let deniedID: String
  private var v2Published = false
  private var v1Revoked = false
  private var counts: [ReadQuery: Int] = [:]

  init(pubID: String, v1ID: String, v2ID: String, missingID: String, deniedID: String) {
    self.pubID = pubID
    self.v1ID = v1ID
    self.v2ID = v2ID
    self.missingID = missingID
    self.deniedID = deniedID
  }

  func publishV2() { v2Published = true }
  func setRevokeV1Access(_ revoked: Bool) { v1Revoked = revoked }
  func count(_ query: ReadQuery) -> Int { counts[query, default: 0] }

  private var v1Publication: JSONValue {
    .object([
      "id": .string(pubID),
      "version_id": .string(v1ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Release Checklist v1"),
      "body": .string("APPROVED_V1_CHECKLIST"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(1),
    ])
  }

  private var v2Publication: JSONValue {
    .object([
      "id": .string(pubID),
      "version_id": .string(v2ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Unapproved Draft v2"),
      "body": .string("UNAPPROVED_V2_DRAFT"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(2),
    ])
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    counts[query, default: 0] += 1
    let activeHead = v2Published ? v2Publication : v1Publication
    switch query.kind {
    case .publications:
      return CLIResponse(
        data: .object(["items": .array([activeHead])]), operationID: nil, warnings: [])
    case .publication where query.id == pubID:
      return CLIResponse(data: activeHead, operationID: nil, warnings: [])
    case .publicationVersions where query.id == pubID:
      var versions: [JSONValue] = [
        .object([
          "id": .string(v1ID), "publication_id": .string(pubID), "publication": v1Publication,
        ])
      ]
      if v2Published {
        versions.insert(
          .object([
            "id": .string(v2ID), "publication_id": .string(pubID), "publication": v2Publication,
          ]), at: 0)
      }
      return CLIResponse(
        data: .object(["items": .array(versions)]), operationID: nil, warnings: [])
    case .publicationVersion where query.id == v1ID:
      if v1Revoked {
        throw CLIFailure(
          code: "permission-denied",
          message: "This publication version is not accessible to the connected identity.")
      }
      return CLIResponse(
        data: .object([
          "id": .string(v1ID), "publication_id": .string(pubID), "publication": v1Publication,
        ]),
        operationID: nil, warnings: [])
    case .publicationVersion where query.id == v2ID && v2Published:
      return CLIResponse(
        data: .object([
          "id": .string(v2ID), "publication_id": .string(pubID), "publication": v2Publication,
        ]),
        operationID: nil, warnings: [])
    case .publicationVersion where query.id == missingID:
      throw CLIFailure(code: "not-found", message: "Publication version not found.")
    case .publicationVersion where query.id == deniedID:
      throw CLIFailure(
        code: "permission-denied",
        message: "This publication version is not accessible to the connected identity.")
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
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
