import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ResponsibilitiesTests: XCTestCase {
  func testScopedPagingAndReadValidation() async throws {
    let query = ReadQuery(
      .responsibilities, project: PreviewIDs.project, assignee: PreviewIDs.atlas, cursor: "next",
      limit: 25)
    XCTAssertEqual(
      try query.arguments(),
      [
        "responsibility", "list", "--project", PreviewIDs.project, "--owner", PreviewIDs.atlas,
        "--limit", "25", "--cursor", "next",
      ])
    XCTAssertTrue(query.isPaged)
    XCTAssertFalse(query.subscribable)
    let cli = PreviewCLI()
    let page = try await cli.query(query).data
    try query.validate(page)
    let item = try XCTUnwrap(page["items"]?.array?.first)
    let id = try XCTUnwrap(item.id)
    let show = ReadQuery(.responsibility, id: id)
    XCTAssertEqual(try show.arguments(), ["responsibility", "show", id])
    try show.validate(item)
    XCTAssertEqual(item["history"]?.array?.first?["task_id"]?.string, PreviewIDs.task)
    XCTAssertThrowsError(try ReadQuery(.responsibility, id: "other").validate(item))
    XCTAssertThrowsError(
      try ReadQuery(.responsibilities, assignee: PreviewIDs.ember).validate(page))
    XCTAssertThrowsError(try query.validate(.object([:])))
    XCTAssertThrowsError(try ReadQuery(.responsibilities, limit: 101).arguments())
  }

  func testCreateAndEditUseExactSettingsAndRevision() async throws {
    let assignment = EditorRequest(.responsibilityCreate)
    var draft = EditorDraft(request: assignment, actorID: PreviewIDs.mira)
    draft.title = "Review pull requests"
    draft.assignee = PreviewIDs.ember
    draft.project = PreviewIDs.project
    draft.body = "Identify work waiting for review."
    let oldDraft = Data(
      #"{"trigger":"github","repository":"demo/example","minutes":"15","paused":false}"#.utf8)
    draft.responsibility = try JSONDecoder().decode(ResponsibilitySettings.self, from: oldDraft)
    XCTAssertEqual(draft.responsibility?.readerNames, "")
    XCTAssertEqual(draft.responsibility?.source, .gitHub)
    XCTAssertEqual(draft.responsibility?.detail?.value, "demo/example")
    draft.responsibility?.repository = "https://github.com/demo/example"
    XCTAssertThrowsError(try draft.mutation(for: assignment))
    draft.responsibility?.repository = "demo/example"
    draft.responsibility?.minutes = "4"
    XCTAssertThrowsError(try draft.mutation(for: assignment))
    draft.responsibility?.minutes = "5"
    let create = try draft.mutation(for: assignment)
    XCTAssertEqual(try create.arguments(), ["responsibility", "set", "--input", "-"])
    XCTAssertNil(create.body["id"])
    XCTAssertEqual(create.body["repository"], .string("demo/example"))
    XCTAssertEqual(create.revision, 0)
    let cli = PreviewCLI()
    let saved = try await cli.mutate(create, operationID: "create").data
    try ResponsibilitySettings.validateReceipt(saved, for: create)
    let edit = EditorRequest(.responsibilityEdit, target: try XCTUnwrap(saved.id), basis: saved)
    var change = EditorDraft(request: edit, actorID: PreviewIDs.mira)
    XCTAssertEqual(change.assignee, PreviewIDs.ember)
    XCTAssertEqual(change.responsibility?.minutes, "5")
    let unchanged = try change.mutation(for: edit)
    XCTAssertEqual(unchanged.body["repository"], .string("demo/example"))
    XCTAssertNil(unchanged.body["tools"])
    change.responsibility?.trigger = "schedule"
    change.responsibility?.paused = true
    let pause = try change.mutation(for: edit)
    XCTAssertEqual(pause.body["id"], saved["id"])
    XCTAssertEqual(pause.revision, 1)
    XCTAssertEqual(pause.body["paused"], .bool(true))
    XCTAssertNil(pause.body["repository"])
    let first = try await cli.mutate(pause, operationID: "pause").data
    let replay = try await cli.mutate(pause, operationID: "pause").data
    XCTAssertEqual(first, replay)
    XCTAssertEqual(first["next_check_at"], .integer(0))
    XCTAssertEqual(first["revision"], .integer(2))
    do {
      _ = try await cli.mutate(pause, operationID: "stale")
      XCTFail("An older reviewed revision cannot replace the current assignment.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "conflict")
    }
  }

  func testReaderDraftRoundTripsThroughCreateListAndEdit() async throws {
    let request = EditorRequest(.responsibilityCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    XCTAssertEqual(draft.responsibility?.source, .schedule)
    XCTAssertEqual(ResponsibilityTrigger.standard, [.schedule, .project, .tools])
    XCTAssertTrue(ResponsibilityTrigger.integrations.contains(.gitHub))
    draft.title = "Monitor capacity"
    draft.body = "Identify operations waiting for capacity."
    draft.project = PreviewIDs.project
    draft.assignee = PreviewIDs.atlas
    draft.responsibility?.trigger = "tools"
    draft.responsibility?.readerNames = " pending_orders, capacity-2 "
    draft.responsibility?.repository = "stale/repository"
    let restored = try JSONDecoder().decode(EditorDraft.self, from: JSONEncoder().encode(draft))
    let create = try restored.mutation(for: request)
    XCTAssertEqual(try create.arguments(), ["responsibility", "set", "--input", "-"])
    let readers = JSONValue.array([.string("pending_orders"), .string("capacity-2")])
    XCTAssertEqual(create.stdinBody["trigger"], .string("tools"))
    XCTAssertEqual(create.stdinBody["tools"], readers)
    XCTAssertNil(create.stdinBody["repository"])
    let cli = PreviewCLI()
    let saved = try await cli.mutate(create, operationID: "readers").data
    try ResponsibilitySettings.validateReceipt(saved, for: create)
    let list = ReadQuery(.responsibilities, project: PreviewIDs.project, assignee: PreviewIDs.atlas)
    let page = try await cli.query(list).data
    try list.validate(page)
    XCTAssertTrue(page["items"]?.array?.contains(saved) == true)
    let id = try XCTUnwrap(saved.id)
    let show = ReadQuery(.responsibility, id: id)
    let record = try await cli.query(show).data
    try show.validate(record)
    let edit = EditorRequest(.responsibilityEdit, target: id, basis: record)
    var change = EditorDraft(request: edit, actorID: PreviewIDs.mira)
    XCTAssertEqual(change.responsibility?.detail?.value, "pending_orders, capacity-2")
    change.assignee = PreviewIDs.ember
    change.responsibility?.paused = true
    let move = try change.mutation(for: edit)
    XCTAssertEqual(move.revision, 1)
    XCTAssertEqual(move.body["tools"], readers)
    let moved = try await cli.mutate(move, operationID: "move").data
    try ResponsibilitySettings.validateReceipt(moved, for: move)
    XCTAssertEqual(moved["owner_id"], .string(PreviewIDs.ember))
    change.responsibility?.trigger = "project"
    XCTAssertNil(try change.mutation(for: edit).body["tools"])
  }

  func testReaderScopeChangesClearHistoryAndRejectIncompatibleRecords() async throws {
    let cli = PreviewCLI()
    let list = try await cli.query(ReadQuery(.responsibilities)).data
    let initial = try XCTUnwrap(list["items"]?.array?.first)
    XCTAssertNotNil(initial["history"])
    let id = try XCTUnwrap(initial.id)
    let request = EditorRequest(.responsibilityEdit, target: id, basis: initial)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.responsibility?.trigger = "tools"
    let longest = String(repeating: "a", count: 64)
    for invalid in [
      "", "a,a", "a, ", "a,b,c,d,e", "A", "1abc", "é", "/bin/path", "a arg", longest + "x",
    ] {
      draft.responsibility?.readerNames = invalid
      XCTAssertThrowsError(try draft.mutation(for: request), invalid)
    }
    draft.responsibility?.readerNames = "a, b_c, d-2, " + longest
    let update = try draft.mutation(for: request)
    let saved = try await cli.mutate(update, operationID: "scope").data
    XCTAssertNil(saved["history"])
    XCTAssertNil(saved["last_task_id"])
    let show = ReadQuery(.responsibility, id: id)
    var fields = try XCTUnwrap(saved.object)
    fields["repository"] = .string("demo/example")
    XCTAssertThrowsError(try show.validate(.object(fields)))
    fields["repository"] = nil
    for malformed in [JSONValue.string("a"), .array([.integer(1)]), .array([.string("a\n")])] {
      fields["tools"] = malformed
      XCTAssertThrowsError(try show.validate(.object(fields)))
    }
    fields["tools"] = nil
    XCTAssertThrowsError(try show.validate(.object(fields)))
    fields["trigger"] = .string("schedule")
    try show.validate(.object(fields))
    XCTAssertThrowsError(try ResponsibilitySettings.validateReceipt(.object(fields), for: update)) {
      XCTAssertEqual(($0 as? CLIFailure)?.outcomeMayBeUnknown, true)
    }
  }
}
