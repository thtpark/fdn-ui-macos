import Foundation
import XCTest

@testable import FoundationCore

final class OperationsTests: XCTestCase {
  private var project: JSONValue {
    .object(["id": .string(PreviewIDs.project), "epoch": .integer(5), "archived": .bool(false)])
  }
  private func task(_ overrides: [String: JSONValue] = [:]) -> JSONValue {
    let base: [String: JSONValue] = [
      "id": .string(PreviewIDs.task), "title": .string("Inspect inventory"),
      "project_id": .string(PreviewIDs.project), "assignee_id": .string(PreviewIDs.atlas),
      "revision": .integer(8), "status": .string("todo"), "spec_generation": .integer(2),
      "readiness": .object(["spec_generation": .integer(2), "project_epoch": .integer(5)]),
    ]
    return .object(base.merging(overrides) { _, changed in changed })
  }

  func testClassifiesOnlyCurrentReadyWorkAndAttributesRunsToActualAgent() throws {
    let ready = try XCTUnwrap(WorkloadItem(task(), project: project, now: 5000))
    XCTAssertTrue(ready.ready)
    for fields: [String: JSONValue] in [
      ["readiness": .null], ["spec_generation": .integer(3)], ["next_attempt_at": .integer(5001)],
      ["pending_dependencies": .array([.string("prerequisite")])], ["unsafe_retry": .bool(true)],
      ["assignee_id": .null], ["repetitive": .bool(true)], ["status": .string("paused")],
    ] {
      XCTAssertEqual(WorkloadItem(task(fields), project: project, now: 5000)?.ready, false)
    }
    XCTAssertEqual(WorkloadItem(task(), project: nil, now: 5000)?.ready, false)
    let verifying = try XCTUnwrap(
      WorkloadItem(
        task([
          "status": .string("completed"),
          "active_run": .object(["id": .string("run"), "agent_id": .string(PreviewIDs.ember)]),
        ]), project: project, now: 5000))
    let counts = WorkloadCounts.byWorker([ready, verifying])
    XCTAssertEqual(counts[PreviewIDs.atlas]?.ready, 1)
    XCTAssertEqual(counts[PreviewIDs.ember]?.running, 1)
    XCTAssertEqual(counts[PreviewIDs.ember]?.reviews, 1)
    XCTAssertEqual(counts[PreviewIDs.ember]?.blocked, 0)
  }

  func testBlockerOwnerResponderAndEscalationRemainDistinct() throws {
    let row = task([
      "waiting": .object([
        "requested_ids": .array([.string("approver")]), "reason": .string("Need quantity"),
      ]),
      "coordination": .object([
        "owner_id": .string("planner"), "escalate_after_minutes": .integer(2),
        "escalate_to": .string("delegate"),
      ]), "coordination_since": .integer(100),
    ])
    let first = try XCTUnwrap(WorkloadItem(row, project: project, now: 219))
    XCTAssertTrue(first.blocked)
    XCTAssertEqual(first.owner, "planner")
    XCTAssertFalse(first.overdue)
    XCTAssertEqual(first.reason, "Need quantity")
    XCTAssertEqual(first.responders, ["approver"])
    XCTAssertEqual(WorkloadItem(row, project: project, now: 220)?.overdue, true)
    XCTAssertNil(WorkloadItem(task(["archived_at": .integer(10)]), project: project, now: 500))
  }

  func testRetryReviewTracksExactApprovalAndActiveEscalations() throws {
    var fields: [String: JSONValue] = [
      "attempts": .integer(1), "unsafe_retry": .bool(true), "last_run_id": .string("first"),
      "retry_approval": .object([
        "attempt": .integer(2), "spec_generation": .integer(2),
        "project_epoch": .integer(5), "run_id": .string("first"),
      ]),
    ]
    XCTAssertEqual(WorkloadItem(task(fields), project: project, now: 500)?.needsRetryReview, false)
    fields["last_run_id"] = .string("second")
    XCTAssertEqual(WorkloadItem(task(fields), project: project, now: 500)?.needsRetryReview, true)
    fields["status"] = .string("in-progress")
    fields["coordination_since"] = .integer(10)
    fields["coordination"] = .object([
      "escalate_after_minutes": .integer(1), "escalate_to": .string("lead"),
    ])
    XCTAssertEqual(WorkloadItem(task(fields), project: project, now: 500)?.overdue, false)
  }

  func testBulkActionsAreNarrowRevisionBoundAndFailClosed() throws {
    func plan(_ action: TaskBatchAction, _ tasks: [JSONValue], canVerify: Bool = true) throws
      -> [Mutation]
    {
      try action.mutations(
        for: tasks, priority: 4, assignee: PreviewIDs.ember, reason: "Reviewed by owner"
      ) { _ in canVerify }
    }
    let priority = try XCTUnwrap(plan(.priority, [task()]).first)
    XCTAssertEqual(priority.revision, 8)
    XCTAssertEqual(priority.body["priority"], .integer(4))
    XCTAssertNil(priority.body["title"])
    XCTAssertThrowsError(try plan(.priority, [task(), task()]))
    XCTAssertThrowsError(try plan(.priority, [task(["active_run": .object([:])])]))
    XCTAssertThrowsError(try plan(.priority, [task(["revision": .integer(0)])]))
    XCTAssertThrowsError(try plan(.assign, [task(["workspace_ref": .string("bound")])]))
    XCTAssertThrowsError(try plan(.assign, [task(["provider": .string("pinned")])]))
    XCTAssertThrowsError(
      try plan(.assign, [task(["status": .string("paused"), "unsafe_retry": .bool(true)])]))
    XCTAssertThrowsError(try plan(.assign, [task(["attempts": .integer(1)])]))
    XCTAssertEqual(try plan(.assign, [task()]).first?.body["agent_id"], .string(PreviewIDs.ember))
    XCTAssertEqual(try plan(.assign, [task()]).first?.body["provider"], .string(""))
    XCTAssertEqual(try plan(.assign, [task()]).first?.body["model"], .string(""))
    XCTAssertThrowsError(try plan(.archive, [task()]))
    XCTAssertEqual(
      try plan(.archive, [task(["status": .string("done")])]).first?.body["kind"],
      .string("archive"))
    let result = task([
      "status": .string("completed"), "result_generation": .integer(6),
      "result": .object(["summary": .string("Inventory checked"), "spec_generation": .integer(2)]),
    ])
    XCTAssertThrowsError(try plan(.accept, [result], canVerify: false))
    var waiting = try XCTUnwrap(result.object)
    waiting["waiting"] = .object(["kind": .string("direction")])
    XCTAssertThrowsError(try plan(.accept, [.object(waiting)]))
    XCTAssertThrowsError(try plan(.accept, [task()]))
    let verify = try XCTUnwrap(plan(.accept, [result]).first)
    XCTAssertEqual(verify.body["kind"], .string("verify"))
    XCTAssertEqual(verify.body["spec_generation"], .integer(2))
    XCTAssertEqual(verify.body["result_generation"], .integer(6))
    XCTAssertEqual(verify.body["decision"], .string("accept"))
    XCTAssertNil(verify.body["status"])
  }

  func testOperationsReadRejectsMisboundReportsAndPaths() throws {
    XCTAssertEqual(try OperationsRead.fleet.arguments(), ["upgrade", "fleet", "--details"])
    XCTAssertEqual(try OperationsRead.capabilities.arguments(), ["protocol"])
    let row = JSONValue.object([
      "state": .string("waiting"), "context_key": .string(PreviewIDs.atlas),
    ])
    try OperationsRead.fleet.validate(.array([row]))
    XCTAssertThrowsError(try OperationsRead.fleet.validate(.array([row, row])))
    XCTAssertThrowsError(try OperationsRead.fleet.validate(.object(["total": .integer(0)])))
    XCTAssertThrowsError(
      try OperationsRead.policy(XCTUnwrap(URL(string: "https://example.org"))).arguments())
    let url = URL(fileURLWithPath: "/tmp/Checkout 1")
    XCTAssertEqual(
      try OperationsRead.assessment(url, "product").arguments(),
      ["release", "check", "--root", "/tmp/Checkout 1", "--product", "product"])
    XCTAssertThrowsError(try OperationsRead.assessment(url, "--help").arguments())
    XCTAssertThrowsError(
      try OperationsRead.build("selected").validate(.object(["id": .string("other")])))
    XCTAssertThrowsError(
      try OperationsRead.releases("selected", "").validate(
        .object([
          "items": .array([
            .object(["id": .string("item"), "manifest": .object(["product_id": .string("other")])])
          ])
        ])))
  }

  @MainActor func testReaderResponsibilitiesRoundTripWithoutExecutableOrHostAssumptions()
    async throws
  {
    let request = EditorRequest(.responsibilityCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.title = "Check for updated work"
    draft.body = "Report changes that require a follow-up."
    draft.project = PreviewIDs.project
    draft.assignee = PreviewIDs.ember
    draft.responsibility?.trigger = "tools"
    for bad in [
      "", "reader,reader", "/bin/reader", "read now", "one,two,three,four,five", "a,,b", "x=1",
      "internal; run",
    ] {
      draft.responsibility?.readerNames = bad
      XCTAssertThrowsError(try draft.mutation(for: request))
    }
    draft.responsibility?.readerNames = "changes, inventory_2"
    let change = try draft.mutation(for: request)
    XCTAssertNil(change.body["repository"])
    XCTAssertEqual(change.body["tools"], .array([.string("changes"), .string("inventory_2")]))
    let record = try await PreviewCLI().mutate(change, operationID: "reader-test").data
    try ReadQuery(.responsibilities).validate(.object(["items": .array([record])]))
    let edit = EditorRequest(.responsibilityEdit, target: try XCTUnwrap(record.id), basis: record)
    var saved = EditorDraft(request: edit, actorID: PreviewIDs.mira)
    XCTAssertEqual(saved.responsibility?.readerNames, "changes, inventory_2")
    saved.responsibility?.trigger = "schedule"
    XCTAssertNil(try saved.mutation(for: edit).body["tools"])
    var future = try XCTUnwrap(record.object)
    future["trigger"] = .string("new-kind")
    try ReadQuery(.responsibilities).validate(.object(["items": .array([.object(future)])]))
    XCTAssertFalse(ResponsibilitySettings.editable(.object(future)))
  }
}
