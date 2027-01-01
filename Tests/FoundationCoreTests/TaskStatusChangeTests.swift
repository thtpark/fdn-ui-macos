import Foundation
import XCTest

@testable import FoundationCore

private actor StatusFixtureCLI: AgentCLI {
  let preview = PreviewCLI()
  let failure: String?
  private(set) var sent: [Mutation] = []

  init(failure: String? = nil) { self.failure = failure }

  func query(_ query: ReadQuery) async throws -> CLIResponse { try await preview.query(query) }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    sent.append(mutation)
    if let failure { throw CLIFailure(code: failure, message: "Simulated write failure.") }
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
final class TaskStatusChangeTests: XCTestCase {
  private func task(_ overrides: [String: JSONValue] = [:]) -> JSONValue {
    let fields: [String: JSONValue] = [
      "id": .string(PreviewIDs.projectBrief), "project_id": .string(PreviewIDs.project),
      "status": .string("paused"), "title": .string("Review project brief"),
      "revision": .integer(12), "spec_generation": .integer(2),
      "discussion_generation": .integer(3), "updated_at": .integer(100),
    ]
    return .object(fields.merging(overrides) { _, updated in updated })
  }

  private func change(_ status: String = "todo", revision: Int64 = 12) -> Mutation {
    Mutation(
      .taskChange, target: PreviewIDs.projectBrief,
      body: .object([
        "kind": .string("status"), "status": .string(status), "reason": .string("Reprioritized"),
      ]), revision: revision)
  }

  func testOnlyMetadataCanAdvanceTheReviewedRevision() throws {
    let newer = task([
      "revision": .integer(15), "discussion_generation": .integer(6), "updated_at": .integer(119),
    ])
    XCTAssertEqual(
      TaskStatusChange.changedFields(from: task(), to: newer),
      ["discussion_generation", "revision", "updated_at"])
    XCTAssertEqual(
      try TaskStatusChange.prepare(change(), reviewed: task(), current: task()), change())
    XCTAssertEqual(
      try TaskStatusChange.prepare(change(), reviewed: task(), current: newer),
      change(revision: 15))

    let changes: [String: JSONValue] = [
      "status": .string("backlogged"), "id": .string(PreviewIDs.task),
      "project_id": .string("project_foundation"), "assignee_id": .string(PreviewIDs.ember),
      "spec_generation": .integer(3), "result_generation": .integer(1),
      "policy": .object([:]), "title": .string("New scope"), "unknown_future_key": .bool(true),
      "active_run": .object([:]), "waiting": .object(["kind": .string("clarification")]),
      "archived_at": .integer(101), "readiness": .object([:]), "result": .object([:]),
      "discussion_generation": .integer(2), "updated_at": .integer(99),
    ]
    for (key, value) in changes {
      let current = task(["revision": .integer(13), key: value])
      XCTAssertThrowsError(
        try TaskStatusChange.prepare(change(), reviewed: task(), current: current), key)
    }
    let clear = task(["clarity": .object(["actor_id": .string(PreviewIDs.ember)])])
    XCTAssertThrowsError(try TaskStatusChange.prepare(change(), reviewed: clear, current: newer))
    XCTAssertThrowsError(
      try TaskStatusChange.prepare(
        change(), reviewed: task(), current: task(["revision": .integer(11)])))
    XCTAssertThrowsError(
      try TaskStatusChange.prepare(change(revision: 11), reviewed: task(), current: newer))
    XCTAssertThrowsError(
      try TaskStatusChange.prepare(change("done"), reviewed: task(), current: newer))
    var extra = try XCTUnwrap(change().body.object)
    extra["title"] = .string("Extra edit")
    let mixed = Mutation(
      .taskChange, target: PreviewIDs.projectBrief, body: .object(extra), revision: 12)
    XCTAssertThrowsError(try TaskStatusChange.prepare(mixed, reviewed: task(), current: newer))
  }

  func testTransitionsRespectHoldsOwnershipAndTerminalStates() throws {
    XCTAssertEqual(
      TaskStatusChange.availableStatuses(for: task()), ["todo", "backlogged", "cancelled"])
    for kind in ["clarification", "retry", "direction", "future"] {
      let waiting: JSONValue = .object(["kind": .string(kind)])
      let held = task(["waiting": waiting])
      let latest = task(["waiting": waiting, "revision": .integer(13)])
      XCTAssertEqual(TaskStatusChange.availableStatuses(for: held), ["backlogged", "cancelled"])
      XCTAssertThrowsError(try TaskStatusChange.prepare(change(), reviewed: held, current: held))
      XCTAssertEqual(
        try TaskStatusChange.prepare(change("cancelled"), reviewed: held, current: held),
        change("cancelled"))
      XCTAssertThrowsError(
        try TaskStatusChange.prepare(change("cancelled"), reviewed: held, current: latest))
    }
    let managed = task(["management_key": .string("fixed")])
    XCTAssertEqual(TaskStatusChange.availableStatuses(for: managed), ["cancelled"])
    for blocked in [
      task(["active_run": .object([:])]), task(["archived_at": .integer(1)]),
      task(["status": .string("completed")]), task(["status": .string("done")]),
    ] {
      XCTAssertTrue(TaskStatusChange.availableStatuses(for: blocked).isEmpty)
    }
  }

  private func model(_ client: StatusFixtureCLI) async throws -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Status-\(UUID())")
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: root), client: client)
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    return model
  }

  func testHeldTaskCannotDefaultToCancellationOrRestoreToDo() throws {
    let held = task(["waiting": .object(["kind": .string("clarification")])])
    let request = EditorRequest(.taskStatus, target: PreviewIDs.projectBrief, basis: held)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    XCTAssertTrue(draft.choice.isEmpty)
    draft.reason = "Already answered."
    draft.choice = "todo"
    XCTAssertThrowsError(try draft.mutation(for: request))
    draft.choice = "backlogged"
    XCTAssertEqual(try draft.mutation(for: request).body["status"]?.string, "backlogged")
    draft.reason = " "
    XCTAssertThrowsError(try draft.mutation(for: request))
  }

  func testFreshTaskRequiresReviewAfterReassignmentEvenWhenPauseIsStillAllowed() async throws {
    let client = StatusFixtureCLI()
    let model = try await model(client)
    defer { model.disconnect() }
    var previous = try await previousTask(client).object!
    previous["assignee_id"] = .string(PreviewIDs.ember)
    let intent = change("paused", revision: 11)
    do {
      _ = try await model.performTaskStatus(intent, reviewedTask: .object(previous))
      XCTFail("Reassignment requires review")
    } catch let error as CLIFailure { XCTAssertEqual(error.code, "conflict") }
    let sent = await client.sent
    XCTAssertTrue(sent.isEmpty)
    XCTAssertTrue(model.proposals.isEmpty)
    let latest = try await model.inspectBasis(intent)
    XCTAssertEqual(latest?["assignee_id"]?.string, PreviewIDs.mira)
  }

  private func previousTask(_ client: StatusFixtureCLI) async throws -> JSONValue {
    let result = try await client.query(ReadQuery(.task, id: PreviewIDs.projectBrief))
    var fields = try XCTUnwrap(result.data.object)
    fields["revision"] = .integer(11)
    fields["discussion_generation"] = .integer(0)
    return .object(fields)
  }

  func testRefreshOnlyInStatusEditorAndPersistTheActualRevision() async throws {
    let client = StatusFixtureCLI()
    let model = try await model(client)
    defer { model.disconnect() }
    let previous = try await previousTask(client)
    let intent = change("paused", revision: 11)
    do {
      _ = try await model.perform(intent)
      XCTFail("Ordinary writes must retain strict revision checks")
    } catch let error as CLIFailure { XCTAssertEqual(error.code, "conflict") }
    XCTAssertTrue(model.proposals.isEmpty)
    let proposal = try await model.performTaskStatus(
      intent, reviewedTask: previous, draftKey: "status")
    XCTAssertEqual(proposal.state, .accepted)
    XCTAssertEqual(proposal.draftKey, "status")
    XCTAssertEqual(proposal.mutation, change("paused"))
    XCTAssertEqual(proposal.result?["status"], .string("paused"))
    let sent = await client.sent
    XCTAssertEqual(sent, [proposal.mutation])
    let binding = try XCTUnwrap(model.binding)
    let stored = try await model.privateStore.proposals(binding: binding)
    XCTAssertEqual(stored.map(\.mutation), sent)
  }

  func testNoRetryAfterDispatchOrReplacementOfAnUncertainWrite() async throws {
    for code in ["conflict", "unavailable"] {
      let client = StatusFixtureCLI(failure: code)
      let model = try await model(client)
      defer { model.disconnect() }
      let previous = try await previousTask(client)
      let intent = change("paused", revision: 11)
      do {
        _ = try await model.performTaskStatus(intent, reviewedTask: previous)
        XCTFail("The transport failure must be surfaced")
      } catch let error as CLIFailure { XCTAssertEqual(error.code, code) }
      if code == "unavailable" {
        XCTAssertEqual(model.unresolved.map(\.mutation), [change("paused")])
        do {
          _ = try await model.performTaskStatus(intent, reviewedTask: previous)
          XCTFail("An uncertain status proposal must be reconciled first")
        } catch let error as CLIFailure { XCTAssertEqual(error.code, "prerequisite") }
      }
      let sent = await client.sent
      XCTAssertEqual(sent, [change("paused")])
    }
  }
}
