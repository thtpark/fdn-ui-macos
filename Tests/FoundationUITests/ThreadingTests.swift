import FoundationCore
import XCTest

@testable import FoundationUI

@MainActor
final class ThreadingTests: XCTestCase {
  private func message(
    _ id: String, root: String, time: Int64, sender: String = PreviewIDs.atlas
  ) -> JSONValue {
    .object([
      "id": .string(id), "thread_id": .string(root), "body": .string("Body of \(id)"),
      "sender_id": .string(sender),
      "recipient_id": .string(sender == PreviewIDs.mira ? PreviewIDs.atlas : PreviewIDs.mira),
      "created_at": .integer(time),
    ])
  }

  private func entry(
    _ id: String, kind: String = "comment", parent: String = "", time: Int64,
    task: String = PreviewIDs.task
  ) -> JSONValue {
    .object([
      "id": .string(id), "task_id": .string(task), "kind": .string(kind),
      "parent_id": .string(parent), "author_id": .string(PreviewIDs.mira),
      "body": .string("Body of \(id)"), "created_at": .integer(time),
      "updated_at": .integer(time), "revision": .integer(1), "generation": .integer(1),
    ])
  }

  func testMessagesGroupByOriginalThreadRatherThanAgentOrLatestReply() {
    let first = message("first", root: "first", time: 10)
    let second = message("second", root: "second", time: 20)
    let reply = message("reply", root: "first", time: 30, sender: PreviewIDs.mira)
    let otherReply = message("other-reply", root: "second", time: 40)
    let groups = MessageConversation.group([otherReply, reply, second, first]) { _ in nil }
    XCTAssertEqual(groups.map(\.id), ["second", "first"])
    XCTAssertEqual(
      groups.map { $0.original?["body"]?.string }, ["Body of second", "Body of first"])
    XCTAssertEqual(groups.map { $0.messages.count }, [2, 2])
    XCTAssertEqual(groups[1].messages.compactMap(\.id), ["first", "reply"])
    for group in groups {
      XCTAssertEqual(
        MessageConversation.otherParty(group.original, actorID: PreviewIDs.mira), PreviewIDs.atlas)
    }
  }

  func testOriginalOutsideMailboxPageAndOverlappingPagesKeepOneConversation() {
    let original = message("original", root: "original", time: 10, sender: PreviewIDs.mira)
    let reply = message("reply", root: "original", time: 30)
    let partial = MessageConversation.group([reply]) { _ in nil }
    XCTAssertNil(partial.first?.original)
    let resolved = MessageConversation.group([reply]) { $0 == "original" ? original : nil }
    XCTAssertEqual(resolved.first?.original, original)
    XCTAssertEqual(
      resolved.first?.messages.count, 1, "Counts must describe matching loaded messages.")
    let merged = MessageConversation.group([reply, original, reply]) { _ in nil }
    XCTAssertEqual(merged.count, 1)
    XCTAssertEqual(merged.first?.id, "original")
    XCTAssertEqual(merged.first?.messages.compactMap(\.id), ["original", "reply"])
    XCTAssertEqual(
      MessageConversation.otherParty(original, actorID: PreviewIDs.mira), PreviewIDs.atlas)
  }

  func testNestedCommentsStayWithFirstCommentAndNeverIncludeWorklogRows() {
    let root = entry("root", time: 10)
    let reply = entry("reply", parent: "root", time: 30)
    let nested = entry("nested", parent: "reply", time: 40)
    let independent = entry("independent", time: 20)
    let log = entry("log", kind: "worklog", time: 25)
    let discussion = TaskDiscussion(
      taskID: PreviewIDs.task, entries: [nested, log, independent, reply, root],
      ancestor: { _ in nil })
    XCTAssertEqual(discussion.threads.map(\.id), ["root", "independent"])
    XCTAssertEqual(discussion.threads.first?.original, root)
    XCTAssertEqual(discussion.threads.first?.replies.compactMap(\.id), ["reply", "nested"])
    XCTAssertEqual(discussion.worklogs.compactMap(\.id), ["log"])
    XCTAssertTrue(
      discussion.threads.flatMap(\.comments).allSatisfy { $0["kind"]?.string == "comment" })
    XCTAssertTrue(discussion.missingAncestorIDs.isEmpty)
    XCTAssertTrue(discussion.issues.isEmpty)
  }

  func testMissingAncestorsResolveAndMalformedOrForeignParentsFailExplicitly() {
    let root = entry("root", time: 10)
    let middle = entry("middle", parent: "root", time: 20)
    let leaf = entry("leaf", parent: "middle", time: 30)
    let missing = TaskDiscussion(taskID: PreviewIDs.task, entries: [leaf], ancestor: { _ in nil })
    XCTAssertEqual(missing.missingAncestorIDs, ["middle"])
    XCTAssertNil(missing.threads.first?.original)
    let resolved = TaskDiscussion(taskID: PreviewIDs.task, entries: [leaf]) {
      ["root": root, "middle": middle][$0]
    }
    XCTAssertEqual(resolved.threads.count, 1)
    XCTAssertEqual(resolved.threads.first?.id, "root")
    XCTAssertEqual(resolved.threads.first?.original, root)
    XCTAssertEqual(resolved.threads.first?.comments.compactMap(\.id), ["root", "middle", "leaf"])
    XCTAssertEqual(resolved.threads.first?.loadedCount, 1)
    XCTAssertEqual(resolved.contextIDs, ["middle", "root"])
    XCTAssertTrue(resolved.missingAncestorIDs.isEmpty)
    let foreign = TaskDiscussion(taskID: PreviewIDs.task, entries: [leaf]) {
      $0 == "middle" ? self.entry("middle", time: 10, task: PreviewIDs.projectBrief) : nil
    }
    XCTAssertTrue(foreign.threads.isEmpty)
    XCTAssertFalse(foreign.issues.isEmpty)
    let cycle = TaskDiscussion(
      taskID: PreviewIDs.task,
      entries: [entry("root", parent: "leaf", time: 10), entry("leaf", parent: "root", time: 20)],
      ancestor: { _ in nil })
    XCTAssertTrue(cycle.threads.isEmpty)
    XCTAssertFalse(cycle.issues.isEmpty)
  }

  func testCommentsOnWorklogsRetainContextButWorklogsRemainSeparate() {
    let log = entry("log", kind: "worklog", time: 10)
    let reply = entry("reply", parent: "log", time: 20)
    let discussion = TaskDiscussion(
      taskID: PreviewIDs.task, entries: [reply, log], ancestor: { _ in nil })
    XCTAssertEqual(discussion.worklogs, [log])
    XCTAssertEqual(discussion.threads.first?.original, log)
    XCTAssertEqual(discussion.threads.first?.comments, [reply])
    XCTAssertEqual(discussion.threads.first?.replies, [reply])
    XCTAssertEqual(discussion.threads.first?.loadedCount, 1)
  }

  func testExpandedPreviewHasDistinctTopicsAndSeparateCommentAndWorklogCollections() async throws {
    let preview = PreviewCLI()
    let messagePage = try await preview.query(ReadQuery(.messageHistory, folder: "all", limit: 200))
      .data
    let messages = try XCTUnwrap(messagePage["items"]?.array)
    let groups = MessageConversation.group(messages) { _ in nil }
    XCTAssertEqual(groups.count, 4)
    XCTAssertEqual(groups.map { $0.messages.count }.sorted(), [12, 12, 60, 60])
    for peer in [PreviewIDs.atlas, PreviewIDs.ember] {
      XCTAssertEqual(
        groups.filter {
          MessageConversation.otherParty($0.original, actorID: PreviewIDs.mira) == peer
        }.count, 2)
    }
    for task in [PreviewIDs.task, PreviewIDs.reviewChecklist, PreviewIDs.projectBrief] {
      let page = try await preview.query(ReadQuery(.discussion, id: task, limit: 200)).data
      let discussion = TaskDiscussion(
        taskID: task, entries: try XCTUnwrap(page["items"]?.array), ancestor: { _ in nil })
      XCTAssertEqual(discussion.threads.count, 6)
      XCTAssertEqual(discussion.worklogs.count, 30)
      XCTAssertEqual(Set(discussion.threads.flatMap(\.comments).compactMap(\.id)).count, 30)
      XCTAssertTrue(discussion.threads.allSatisfy { $0.original != nil })
      XCTAssertTrue(discussion.missingAncestorIDs.isEmpty)
      XCTAssertTrue(discussion.issues.isEmpty)
    }
  }
}
