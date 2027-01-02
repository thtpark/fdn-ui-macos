import XCTest

@testable import FoundationCore

final class TaskClarificationTests: XCTestCase {
  private func task(
    status: String = "paused", kind: String = "clarification", questions: [String] = ["q"],
    requested: [String] = ["founder"], archived: Bool = false
  ) -> JSONValue {
    .object([
      "id": .string("task"), "status": .string(status),
      "archived_at": .integer(archived ? 12 : 0),
      "waiting": .object([
        "kind": .string(kind), "question_ids": .array(questions.map(JSONValue.string)),
        "requested_ids": .array(requested.map(JSONValue.string)),
      ]),
    ])
  }

  private func comment(
    _ id: String, author: String = "founder", parent: String = "q", mentions: [String] = [],
    body: String = "Proceed with option one.", time: Int64 = 11, generation: Int64 = 1,
    taskID: String = "task", kind: String = "comment"
  ) -> JSONValue {
    .object([
      "id": .string(id), "task_id": .string(taskID), "kind": .string(kind),
      "author_id": .string(author), "parent_id": .string(parent),
      "body": .string(body), "mentions": .array(mentions.map(JSONValue.string)),
      "generation": .integer(generation), "updated_at": .integer(time),
    ])
  }

  private var question: JSONValue {
    comment(
      "q", author: "worker", parent: "", mentions: ["founder", "observer"],
      body: "Please choose an option.", time: 10)
  }

  func testOnlyActiveClarificationWaitsWithIdentifiers() {
    for other in [
      task(status: "todo"), task(archived: true), task(kind: "retry"), task(kind: "direction"),
      task(questions: []), task(requested: []), task(questions: ["q", ""]),
    ] {
      XCTAssertNil(TaskClarification(task: other, entries: [question], actorID: "founder"))
    }
  }

  func testTopLevelCommentsAndUnrelatedRepliesDoNotAnswerTheQuestion() throws {
    let entries = [
      question, comment("top", parent: ""), comment("nested", parent: "top"),
      comment("other", taskID: "other"), comment("log", kind: "worklog"),
      comment("empty", body: " \n\t"), comment("self", author: "worker"),
      comment("observerAnswer", author: "observer"), comment("old", time: 9),
    ]
    let wait = try XCTUnwrap(
      TaskClarification(task: task(), entries: entries, actorID: "founder"))
    let row = try XCTUnwrap(wait.questions.first)
    XCTAssertEqual(row.entry, question)
    XCTAssertEqual(row.respondentIDs, ["founder"])
    XCTAssertTrue(row.canAnswer)
    XCTAssertNil(row.answer)
    XCTAssertFalse(wait.allAnswered)
    XCTAssertEqual(
      TaskClarification(task: task(), entries: entries, actorID: "observer")?.questions.first?
        .canAnswer, false)
    var draft = EditorDraft(
      request: .init(.comment, target: "task", basis: row.entry), actorID: "founder")
    draft.body = "Proceed with option one."
    let mutation = try draft.mutation(for: .init(.comment, target: "task", basis: row.entry))
    XCTAssertEqual(mutation.body["parent_id"]?.string, row.id)
  }

  func testEachBlockingQuestionNeedsItsOwnAddressedReply() throws {
    let two = task(questions: ["second", "q", "q"], requested: ["founder", "lead"])
    let reply = comment("answer")
    var entries = [reply, question, comment("other", parent: "second")]
    var wait = try XCTUnwrap(TaskClarification(task: two, entries: entries, actorID: "lead"))
    XCTAssertEqual(wait.questions.map(\.id), ["second", "q"])
    XCTAssertFalse(wait.allAnswered)
    XCTAssertNil(wait.questions[0].entry)
    XCTAssertFalse(wait.questions[0].canAnswer)
    XCTAssertEqual(wait.questions[1].answer, reply)
    entries.append(comment("second", author: "worker", parent: "", mentions: ["lead"]))
    wait = try XCTUnwrap(TaskClarification(task: two, entries: entries, actorID: "lead"))
    XCTAssertTrue(wait.questions[0].canAnswer)
    XCTAssertFalse(wait.allAnswered)
    entries.append(comment("leadReply", author: "lead", parent: "second"))
    wait = try XCTUnwrap(TaskClarification(task: two, entries: entries, actorID: "founder"))
    XCTAssertTrue(wait.allAnswered)
    XCTAssertFalse(wait.questions.contains(where: \.canAnswer))
  }

  func testLatestGenerationWinsAcrossPagesAndAnswersPredatingEditsStopCounting() throws {
    let updated = comment(
      "q", author: "worker", parent: "", mentions: ["founder"], time: 12, generation: 2)
    let entries = [updated, comment("before"), comment("tied", time: 12), question]
    let open = try XCTUnwrap(
      TaskClarification(task: task(), entries: entries, actorID: "founder"))
    XCTAssertTrue(open.questions[0].canAnswer)
    XCTAssertEqual(open.questions[0].entry, updated)
    let current = comment("answer", time: 17)
    let replies = [
      current, comment("another", time: 16),
      comment("removed", body: " ", time: 20, generation: 2), comment("removed", time: 18),
    ]
    let answered = try XCTUnwrap(
      TaskClarification(task: task(), entries: entries + replies, actorID: "founder"))
    XCTAssertTrue(answered.allAnswered)
    XCTAssertEqual(answered.questions[0].answer, current)
  }
}
