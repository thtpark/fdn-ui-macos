import Foundation
import XCTest

@testable import FoundationCore

private actor ReferenceCountingCLI: AgentCLI {
  let preview = PreviewCLI()
  private var counts: [ReadQuery: Int] = [:]
  func count(_ query: ReadQuery) -> Int { counts[query, default: 0] }
  func query(_ query: ReadQuery) async throws -> CLIResponse {
    counts[query, default: 0] += 1
    return try await preview.query(query)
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
}
