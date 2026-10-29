import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class PreviewCLITests: XCTestCase {
  private func allItems(_ query: ReadQuery, from preview: PreviewCLI) async throws -> [JSONValue] {
    var query = query
    var result: [JSONValue] = []
    var ids = Set<String>()
    var cursors = Set<String>()
    for _ in 0..<10 {
      let data = try await preview.query(query).data
      try query.validate(data)
      let items = try XCTUnwrap(data["items"]?.array)
      XCTAssertLessThanOrEqual(items.count, query.limit)
      for item in items {
        XCTAssertTrue(ids.insert(try item.requiredString("id")).inserted, "Pages must not overlap.")
      }
      result.append(contentsOf: items)
      guard let cursor = data["next_cursor"]?.string else { return result }
      guard cursors.insert(cursor).inserted else {
        throw CLIFailure.invalid("Preview returned a repeated page cursor.")
      }
      query.cursor = cursor
    }
    throw CLIFailure.invalid("Preview paging did not terminate.")
  }

  func testEveryPeerHasMultipleReceivedAndSentMessagesWithHistoricalPaging() async throws {
    let preview = PreviewCLI()
    let messages = try await allItems(ReadQuery(.messageHistory, folder: "all"), from: preview)
    XCTAssertEqual(messages.count, 144)
    let times = try messages.map { try $0.requiredInteger("created_at") }
    XCTAssertEqual(times, times.sorted(by: >))
    for peer in [PreviewIDs.atlas, PreviewIDs.ember] {
      for folder in ["received", "sent"] {
        let query = ReadQuery(.messageHistory, folder: folder, peer: peer, limit: 17)
        let items = try await allItems(query, from: preview)
        XCTAssertEqual(items.count, 36)
        let sender = folder == "received" ? peer : PreviewIDs.mira
        let recipient = folder == "received" ? PreviewIDs.mira : peer
        XCTAssertTrue(items.allSatisfy { $0["sender_id"]?.string == sender })
        XCTAssertTrue(items.allSatisfy { $0["recipient_id"]?.string == recipient })
        XCTAssertTrue(items.contains { $0["state"]?.string == "handled" })
        XCTAssertTrue(items.contains { $0["state"]?.string == "pending" })
        XCTAssertEqual(Set(items.compactMap { $0["body"]?.string }).count, 36)
      }
    }
  }

  func testInboxAndBothConversationsHaveMoreThanOnePageWithoutMarkingRead() async throws {
    let preview = PreviewCLI()
    let firstPage = try await preview.query(ReadQuery(.inbox)).data
    XCTAssertEqual(firstPage["items"]?.array?.count, 50)
    XCTAssertNotNil(firstPage["next_cursor"]?.string)
    let inbox = try await allItems(ReadQuery(.inbox), from: preview)
    XCTAssertEqual(inbox.count, 56)
    XCTAssertTrue(inbox.allSatisfy { $0["state"]?.string == "pending" })
    let urgent = try await allItems(ReadQuery(.inbox, urgent: true), from: preview)
    XCTAssertEqual(urgent.count, 6)
    XCTAssertTrue(urgent.allSatisfy { $0["urgent"]?.boolean == true })
    for peer in [PreviewIDs.atlas, PreviewIDs.ember] {
      let selected = try XCTUnwrap(inbox.first { $0["sender_id"]?.string == peer })
      XCTAssertNil(selected["read_at"])
      let id = try selected.requiredString("id")
      let thread = try await allItems(ReadQuery(.threadPage, id: id), from: preview)
      XCTAssertEqual(thread.count, 60)
      XCTAssertEqual(Set(thread.compactMap { $0["thread_id"]?.string }).count, 1)
      XCTAssertEqual(
        Set(thread.compactMap { $0["sender_id"]?.string }), [PreviewIDs.mira, peer])
      let members = Set(thread.compactMap(\.id))
      for message in thread {
        if let parent = message["reply_to_id"]?.string {
          XCTAssertTrue(members.contains(parent))
        }
      }
      let after = try await preview.query(ReadQuery(.message, id: id)).data
      XCTAssertEqual(after, selected, "Browsing a conversation must not acknowledge reading.")
    }
  }

  func testEveryTaskHasPagedCommentsWorklogsRepliesAndEditedTimestamps() async throws {
    let preview = PreviewCLI()
    let tasks = try await allItems(ReadQuery(.tasks), from: preview)
    XCTAssertEqual(tasks.count, 3)
    var allIDs = Set<String>()
    for task in tasks {
      let taskID = try task.requiredString("id")
      let firstPage = try await preview.query(ReadQuery(.discussion, id: taskID)).data
      XCTAssertEqual(firstPage["items"]?.array?.count, 50)
      XCTAssertNotNil(firstPage["next_cursor"]?.string)
      let entries = try await allItems(ReadQuery(.discussion, id: taskID), from: preview)
      XCTAssertEqual(entries.count, 60)
      XCTAssertEqual(entries.filter { $0["kind"]?.string == "comment" }.count, 30)
      XCTAssertEqual(entries.filter { $0["kind"]?.string == "worklog" }.count, 30)
      XCTAssertEqual(
        Set(entries.compactMap { $0["author_id"]?.string }),
        [PreviewIDs.mira, PreviewIDs.atlas, PreviewIDs.ember])
      XCTAssertEqual(Set(entries.compactMap { $0["body"]?.string }).count, 60)
      let ids = try entries.map { try $0.requiredString("id") }
      XCTAssertEqual(ids, ids.sorted(), "Discussion uses the server's ID-keyset order.")
      var previousIDs = Set<String>()
      for entry in entries {
        let id = try entry.requiredString("id")
        XCTAssertTrue(allIDs.insert(id).inserted)
        XCTAssertEqual(entry["task_id"]?.string, taskID)
        XCTAssertGreaterThan(try entry.requiredInteger("created_at"), 0)
        XCTAssertGreaterThanOrEqual(
          try entry.requiredInteger("updated_at"), try entry.requiredInteger("created_at"))
        if let parent = entry["parent_id"]?.string {
          XCTAssertTrue(previousIDs.contains(parent))
        }

        previousIDs.insert(id)
      }
      XCTAssertTrue(entries.contains { $0["parent_id"]?.string != nil })
      XCTAssertTrue(
        entries.contains {
          ($0["updated_at"]?.integer ?? 0) > ($0["created_at"]?.integer ?? 0)
        })
    }
    XCTAssertEqual(allIDs.count, 180)
  }

  func testIndividualEntryLookupRetainsParentAndDoesNotAcknowledgeMentions() async throws {
    let preview = PreviewCLI()
    let page = try await preview.query(ReadQuery(.discussion, id: PreviewIDs.task, limit: 1)).data
    let first = try XCTUnwrap(page["items"]?.array?.first)
    let id = try first.requiredString("id")
    let query = ReadQuery(.entry, id: id)
    XCTAssertEqual(try query.arguments(), ["discussion", "show", id])
    let original = try await preview.query(query).data
    try query.validate(original)
    XCTAssertEqual(original, first)
    let before = try await preview.query(ReadQuery(.mentions)).data
    let full = try await preview.query(ReadQuery(.discussion, id: PreviewIDs.task, limit: 200)).data
    let reply = try XCTUnwrap(full["items"]?.array?.first { $0["parent_id"]?.string != nil })
    let selected = try await preview.query(
      ReadQuery(.entry, id: try reply.requiredString("id"))
    ).data
    XCTAssertEqual(selected, reply)
    let after = try await preview.query(ReadQuery(.mentions)).data
    XCTAssertEqual(before, after)
  }

  func testAddedAndEditedEntriesRetainTimestampsAndExactReplay() async throws {
    let preview = PreviewCLI()
    for kind in [Mutation.Kind.commentAdd, .worklog] {
      let mutation = Mutation(
        kind, target: PreviewIDs.task, body: .object(["body": .string("Fictional added entry")]))
      let operationID = "preview_" + kind.rawValue
      let entry = try await preview.mutate(mutation, operationID: operationID).data
      XCTAssertGreaterThan(try entry.requiredInteger("created_at"), 0)
      XCTAssertEqual(entry["updated_at"], entry["created_at"])
      let replay = try await preview.mutate(mutation, operationID: operationID).data
      XCTAssertEqual(entry, replay)
      if kind == .commentAdd {
        let edit = Mutation(
          .commentEdit, target: try entry.requiredString("id"),
          body: .object(["body": .string("Fictional edited comment")]), revision: 1)
        let edited = try await preview.mutate(edit, operationID: "preview_edit").data
        XCTAssertEqual(edited["created_at"], entry["created_at"])
        XCTAssertGreaterThanOrEqual(
          try edited.requiredInteger("updated_at"), try entry.requiredInteger("created_at"))
        XCTAssertEqual(edited["revision"]?.integer, 2)
        XCTAssertEqual(edited["generation"]?.integer, 2)
      }
    }
    let entries = try await allItems(ReadQuery(.discussion, id: PreviewIDs.task), from: preview)
    XCTAssertEqual(entries.count, 62, "Exact replay must not append another entry.")
  }

  func testInboxAndDiscussionCursorsRejectDifferentScopesAndInvalidLimits() async throws {
    let preview = PreviewCLI()
    let page = try await preview.query(ReadQuery(.discussion, id: PreviewIDs.task)).data
    let cursor = try XCTUnwrap(page["next_cursor"]?.string)
    for query in [
      ReadQuery(.discussion, id: PreviewIDs.reviewChecklist, cursor: cursor),
      ReadQuery(.inbox, cursor: cursor),
      ReadQuery(.inbox, cursor: "not_a_cursor"),
      ReadQuery(.discussion, id: PreviewIDs.task, limit: 0),
    ] {
      do {
        _ = try await preview.query(query)
        XCTFail("Expected invalid preview query to fail explicitly.")
      } catch {
        XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
      }
    }
  }
}
