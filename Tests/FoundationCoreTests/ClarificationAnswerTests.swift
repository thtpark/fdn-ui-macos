import Foundation
import XCTest

@testable import FoundationCore

private actor ClarificationFixture: AgentCLI {
  enum State { case open, answered, edited, resumed, changedWhileReading, repeatingCursor }
  static let questionID = "entry_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  static let task: JSONValue = .object([
    "id": .string(PreviewIDs.reviewChecklist), "project_id": .string(PreviewIDs.project),
    "title": .string("Review the checklist"),
    "status": .string("paused"), "assignee_id": .string(PreviewIDs.ember),
    "spec_generation": .integer(7), "revision": .integer(12), "discussion_generation": .integer(1),
    "waiting": .object([
      "kind": .string("clarification"), "question_ids": .array([.string(questionID)]),
      "requested_ids": .array([.string(PreviewIDs.mira)]),
    ]),
  ])
  static let question: JSONValue = .object([
    "id": .string(questionID), "task_id": .string(PreviewIDs.reviewChecklist),
    "kind": .string("comment"), "author_id": .string(PreviewIDs.ember),
    "mentions": .array([.string(PreviewIDs.mira)]), "body": .string("@{Mira} Which evidence?"),
    "created_at": .integer(10), "updated_at": .integer(10),
    "revision": .integer(1), "generation": .integer(1),
  ])

  let preview = PreviewCLI()
  let state: State
  private(set) var pages: [String] = []
  private(set) var sent: [Mutation] = []
  private var posted: JSONValue?

  init(_ state: State) { self.state = state }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    guard query.id == PreviewIDs.reviewChecklist else { return try await preview.query(query) }
    if query.kind == .task {
      var task = Self.task.object!
      if state == .resumed { task["status"] = .string("todo") }
      if state == .changedWhileReading && !pages.isEmpty {
        task["revision"] = .integer(13)
        task["discussion_generation"] = .integer(2)
      }
      return CLIResponse(data: .object(task), operationID: nil, warnings: [])
    }
    guard query.kind == .discussion else { return try await preview.query(query) }
    pages.append(query.cursor)
    if state == .repeatingCursor && pages.count > 2 {
      XCTFail("A repeated cursor must be rejected before requesting a third page")
      throw CLIFailure.invalid("Too many reads")
    }
    var question = Self.question.object!
    if state == .edited {
      question["body"] = .string("@{Mira} Which approval?")
      question["generation"] = .integer(2)
      question["revision"] = .integer(2)
      question["updated_at"] = .integer(11)
    }
    var page: [String: JSONValue] = [:]
    if query.cursor.isEmpty {
      page["items"] = .array([.object(question)])
      page["next_cursor"] = .string("second")
    } else {
      let reply: JSONValue = .object([
        "id": .string("entry_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"), "kind": .string("comment"),
        "task_id": .string(query.id), "parent_id": .string(Self.questionID),
        "author_id": .string(PreviewIDs.mira), "body": .string("Use test results."),
        "created_at": .integer(12), "updated_at": .integer(12),
        "generation": .integer(1), "revision": .integer(1),
      ])
      let answer = state == .answered ? reply : posted
      page["items"] = .array(answer.map { [$0] } ?? [])
      if state == .repeatingCursor { page["next_cursor"] = .string("second") }
    }
    return CLIResponse(data: .object(page), operationID: nil, warnings: [])
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    sent.append(mutation)
    let result = try await preview.mutate(mutation, operationID: operationID)
    posted = result.data
    return result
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
final class ClarificationAnswerTests: XCTestCase {
  private func model(_ client: ClarificationFixture) async -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Answers-\(UUID())")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: root), client: client)
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    return model
  }

  private func answer() throws -> (EditorRequest, Mutation) {
    let request = EditorRequest.clarificationAnswer(
      task: ClarificationFixture.task, question: ClarificationFixture.question)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.body = "Use test results."
    return (request, try draft.mutation(for: request))
  }

  func testAnswerDraftPreservesItsGuardsAndRequiresText() throws {
    let (request, _) = try answer()
    let restored = try JSONDecoder().decode(
      EditorRequest.self, from: JSONEncoder().encode(request))
    XCTAssertNotNil(restored.clarification)
    XCTAssertEqual(restored.clarification, request.clarification)
    XCTAssertEqual(restored.draftKey, request.draftKey)
    let ordinary = EditorRequest(.comment, target: request.target, basis: request.basis)
    XCTAssertNotEqual(request.draftKey, ordinary.draftKey)
    var draft = EditorDraft(request: restored, actorID: PreviewIDs.mira)
    draft.attachmentIDs = ["file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
    draft.body = " \n "
    XCTAssertThrowsError(try draft.mutation(for: restored))
  }

  func testOnlyPostsALinkedAnswerThenWaitsForTheAssignee() async throws {
    let client = ClarificationFixture(.open)
    let model = await model(client)
    defer { model.disconnect() }
    let (request, mutation) = try answer()
    let receipt = try await model.performClarificationAnswer(
      mutation, request: request, draftKey: "answer")
    XCTAssertEqual(receipt.state, .accepted)
    XCTAssertEqual(receipt.draftKey, "answer")
    XCTAssertEqual(receipt.mutation.kind, .commentAdd)
    XCTAssertEqual(receipt.mutation.target, PreviewIDs.reviewChecklist)
    XCTAssertEqual(receipt.mutation.body["parent_id"]?.string, ClarificationFixture.questionID)
    let wait = try await model.readClarification(for: ClarificationFixture.task)
    XCTAssertTrue(wait.allAnswered)
    let sent = await client.sent
    XCTAssertEqual(sent, [receipt.mutation])
  }

  func testAnswerRequiresAnUnansweredCurrentQuestionOnAPausedTask() async throws {
    for state in [ClarificationFixture.State.answered, .edited, .resumed, .changedWhileReading] {
      let client = ClarificationFixture(state)
      let model = await model(client)
      defer { model.disconnect() }
      let (request, mutation) = try answer()
      do {
        _ = try await model.performClarificationAnswer(mutation, request: request)
        XCTFail("Submitted a stale answer for \(state)")
      } catch is CLIFailure {}
      let sent = await client.sent
      XCTAssertTrue(sent.isEmpty)
      if state == .answered {
        let pages = await client.pages
        XCTAssertTrue(pages.contains("second"))
      }
    }
  }

  func testRepeatedDiscussionCursorStopsTheRead() async throws {
    let client = ClarificationFixture(.repeatingCursor)
    let model = await model(client)
    defer { model.disconnect() }
    do {
      _ = try await model.readClarification(for: ClarificationFixture.task)
      XCTFail("A partial discussion cannot prove the question is open")
    } catch is CLIFailure {}
    let pages = await client.pages
    XCTAssertEqual(pages, ["", "second"])
  }
}
