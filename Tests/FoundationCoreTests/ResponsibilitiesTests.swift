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
    draft.responsibility?.trigger = "github"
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
    let edit = EditorRequest(.responsibilityEdit, target: try XCTUnwrap(saved.id), basis: saved)
    var change = EditorDraft(request: edit, actorID: PreviewIDs.mira)
    XCTAssertEqual(change.assignee, PreviewIDs.ember)
    XCTAssertEqual(change.responsibility?.minutes, "5")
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
}
