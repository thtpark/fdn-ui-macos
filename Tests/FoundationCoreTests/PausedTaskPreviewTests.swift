import XCTest

@testable import FoundationCore

@MainActor
final class PausedTaskPreviewTests: XCTestCase {
  func testAnswerLinksToQuestionAndLeavesTaskPausedForAssigneeReview() async throws {
    let preview = PreviewCLI()
    let id = PreviewIDs.reviewChecklist
    let task = try await preview.query(ReadQuery(.task, id: id)).data
    let page = try await preview.query(ReadQuery(.discussion, id: id)).data
    let entries = try XCTUnwrap(page["items"]?.array)
    let wait = try XCTUnwrap(
      TaskClarification(task: task, entries: entries, actorID: PreviewIDs.mira))
    XCTAssertFalse(wait.allAnswered)
    let row = try XCTUnwrap(wait.questions.first)
    let question = try XCTUnwrap(row.entry)
    XCTAssertTrue(row.canAnswer)
    XCTAssertEqual(task["assignee_id"]?.string, PreviewIDs.ember)
    XCTAssertEqual(question["author_id"], task["assignee_id"])

    let request = EditorRequest(.comment, target: id, basis: question)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.body = "Check the field test report and screenshots for every acceptance criterion."
    let reply = try draft.mutation(for: request)
    XCTAssertEqual(try reply.arguments(), ["comment", "add", id, "--input", "-"])
    XCTAssertEqual(reply.body["parent_id"]?.string, row.id)
    let posted = try await preview.mutate(reply, operationID: "preview_answer").data
    XCTAssertEqual(posted["parent_id"]?.string, row.id)
    XCTAssertEqual(posted["author_id"]?.string, PreviewIDs.mira)

    let updated = try await preview.query(ReadQuery(.task, id: id)).data
    XCTAssertEqual(updated["status"]?.string, "paused")
    XCTAssertEqual(updated["waiting"], task["waiting"])
    XCTAssertFalse(TaskStatusChange.availableStatuses(for: updated).contains("todo"))
    for field in ["revision", "discussion_generation"] {
      XCTAssertEqual(try updated.requiredInteger(field), try task.requiredInteger(field) + 1)
    }
    let full = try await preview.query(ReadQuery(.discussion, id: id, limit: 200)).data
    let answered = try XCTUnwrap(
      TaskClarification(
        task: updated, entries: try XCTUnwrap(full["items"]?.array), actorID: PreviewIDs.mira))
    XCTAssertTrue(answered.allAnswered)
    XCTAssertEqual(answered.questions.first?.answer, posted)
  }

  func testOnlyNewCommentMutationsAdvanceTaskRevision() async throws {
    let preview = PreviewCLI()
    let id = PreviewIDs.projectBrief
    let query = ReadQuery(.task, id: id)
    let before = try await preview.query(query).data
    let comment = Mutation(.commentAdd, target: id, body: .object(["body": .string("Draft")]))
    let posted = try await preview.mutate(comment, operationID: "preview_comment").data
    let added = try await preview.query(query).data
    _ = try await preview.mutate(comment, operationID: "preview_comment")
    let replayed = try await preview.query(query).data
    XCTAssertEqual(replayed, added)
    let edit = Mutation(
      .commentEdit, target: try posted.requiredString("id"),
      body: .object(["body": .string("Revised")]), revision: 1)
    _ = try await preview.mutate(edit, operationID: "preview_edit")
    let edited = try await preview.query(query).data
    for field in ["revision", "discussion_generation"] {
      XCTAssertEqual(try edited.requiredInteger(field), try before.requiredInteger(field) + 2)
    }
    let worklog = Mutation(.worklog, target: id, body: .object(["body": .string("Reviewed")]))
    _ = try await preview.mutate(worklog, operationID: "preview_worklog")
    let after = try await preview.query(query).data
    XCTAssertEqual(after, edited)
  }
}
