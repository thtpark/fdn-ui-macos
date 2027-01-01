import XCTest

@testable import FoundationCore

final class TaskRecoveryTests: XCTestCase {
  let founder = "agent_" + String(repeating: "a", count: 32)
  let worker = "agent_" + String(repeating: "b", count: 32)
  let reviewer = "agent_" + String(repeating: "c", count: 32)
  let projectID = "project_" + String(repeating: "0", count: 32)
  let taskID = "task_" + String(repeating: "1", count: 32)
  let executionID = "run_" + String(repeating: "2", count: 32)
  let reviewID = "run_" + String(repeating: "3", count: 32)

  func agent(_ id: String) throws -> AgentSnapshot {
    try AgentSnapshot(
      .object([
        "id": .string(id), "name": .string(id), "mode": .string("manual"), "revision": .integer(1),
        "active": .bool(true), "founder": .bool(id == founder),
      ]))
  }

  func check(_ mutation: Mutation, on basis: JSONValue, by id: String) throws {
    let binding = try IdentityBinding(
      .object([
        "instance_id": .string("test"), "agent_id": .string(id), "generation": .integer(1),
      ]))
    try HumanWritePolicy.check(
      mutation, actor: agent(id), binding: binding, basis: basis, project: project)
  }

  var project: JSONValue {
    .object([
      "id": .string(projectID), "archived": .bool(false), "epoch": .integer(7),
      "verifiers": .array([.string(reviewer)]),
    ])
  }

  func task(_ changes: [String: JSONValue] = [:]) -> JSONValue {
    let fields: [String: JSONValue] = [
      "id": .string(taskID), "project_id": .string(projectID), "status": .string("paused"),
      "assignee_id": .string(worker), "repetitive": .bool(false), "title": .string("Current"),
      "description": .string("Scope"), "acceptance_criteria": .string("Test"),
      "importance": .integer(2), "priority": .integer(1), "revision": .integer(12),
      "spec_generation": .integer(4), "discussion_generation": .integer(1),
      "attempts": .integer(2), "failures": .integer(1), "unsafe_retry": .bool(true),
      "last_run_id": .string(executionID), "waiting": .object(["kind": .string("retry")]),
      "policy": .object([
        "required_actors": .null, "independent_readiness": .bool(true),
        "independent_verification": .bool(true),
      ]),
      "retry_policy": .object(["max_retries": .integer(2), "backoff_seconds": .integer(30)]),
    ]
    return .object(fields.merging(changes) { _, new in new })
  }

  func runRecord(_ changes: [String: JSONValue] = [:]) -> JSONValue {
    let fields: [String: JSONValue] = [
      "id": .string(executionID), "task_id": .string(taskID), "spec_generation": .integer(4),
      "kind": .string("execution"), "state": .string("interrupted"), "agent_id": .string(worker),
      "attempt": .integer(2), "started_at": .integer(100), "finished_at": .integer(110),
      "discussion_generation": .integer(1), "project_epoch": .integer(7),
    ]
    return .object(fields.merging(changes) { _, new in new })
  }

  func testRetryBoundToSettledRunBudgetAndCurrentRevision() throws {
    let current = task()
    let prior = runRecord()
    let actor = try agent(founder)
    XCTAssertThrowsError(
      try TaskRecovery.mutation(
        .retryApproval, task: current, project: project,
        actor: actor, reason: "Checked", records: [prior], selected: prior))
    let approval = try TaskRecovery.mutation(
      .retryApproval, task: current, project: project,
      actor: actor, reason: "Checked", records: [prior], selected: prior, acknowledged: true)
    XCTAssertEqual(approval.revision, 12)
    XCTAssertEqual(
      approval.body,
      .object([
        "kind": .string("retry-approve"), "reason": .string("Checked"),
        "spec_generation": .integer(4), "attempt": .integer(3), "run_id": .string(executionID),
      ]))
    XCTAssertEqual(try approval.arguments(), ["task", "change", taskID, "--input", "-"])
    try check(approval, on: current, by: founder)
    XCTAssertThrowsError(try check(approval, on: current, by: reviewer))
    for change: [String: JSONValue] in [
      ["failures": .integer(3)], ["last_run_id": .string(reviewID)], ["attempts": .integer(3)],
      ["spec_generation": .integer(5)], ["revision": .integer(13)],
      ["assignee_id": .string(founder)],
      ["policy": .object(["required_actors": .array([.string(reviewer)])])],
      ["retry_approval": .object([:])], ["pending_dependencies": .array([.string(taskID)])],
      ["management_key": .string("inspection")], ["archived_at": .integer(200)],
    ] {
      XCTAssertThrowsError(try check(approval, on: task(change), by: founder))
    }
  }

  func testRecoveryRequiresOneMatchingCheckpointAndCurrentReadiness() throws {
    let current = task([
      "recovery_run_id": .string(reviewID), "recovery_attempts": .integer(1),
      "workspace_ref": .string("current"),
      "readiness": .object([
        "spec_generation": .integer(4), "project_epoch": .integer(7),
      ]),
    ])
    let review = runRecord([
      "kind": .string("recovery"), "id": .string(reviewID), "state": .string("paused"),
      "source_run_id": .string(executionID), "checkpoint": .string("Stopped"),
    ])
    let decision = try TaskRecovery.mutation(
      .recoveryReview, task: current, project: project,
      actor: agent(founder), reason: "Inspect", records: [runRecord(), review], selected: review,
      acknowledged: true)
    XCTAssertEqual(decision.body["attempt"], .integer(2))
    XCTAssertEqual(decision.body["run_id"], .string(reviewID))
    try check(decision, on: current, by: founder)
    XCTAssertTrue(
      TaskRecovery.evidence(
        for: .recoveryReview, task: current, project: project,
        records: [review, review]
      ).isEmpty)
    XCTAssertThrowsError(try check(decision, on: task(), by: founder))
  }

  func testIndependentReviewerCanOnlyRequeueTheSameStoppedResult() throws {
    let current = task([
      "status": .string("completed"), "unsafe_retry": .bool(false),
      "result_generation": .integer(3),
      "waiting": .object(["kind": .string("verification"), "since": .integer(115)]),
      "result": .object(["spec_generation": .integer(4), "run_id": .string(executionID)]),
    ])
    let review = runRecord([
      "id": .string(reviewID), "kind": .string("verification"), "started_at": .integer(105),
      "agent_id": .string(reviewer), "state": .string("stopped"), "result_generation": .integer(3),
    ])
    let actor = try agent(reviewer)
    XCTAssertEqual(
      TaskRecovery.available(task: current, project: project, actor: actor), [.requeue])
    let decision = try TaskRecovery.mutation(
      .requeue, task: current, project: project, actor: actor,
      reason: "Checked output", records: [review, runRecord()], selected: review, acknowledged: true
    )
    XCTAssertEqual(decision.body["project_epoch"], .integer(7))
    XCTAssertEqual(decision.body["external_effects_inspected"], .bool(true))
    try check(decision, on: current, by: reviewer)
    XCTAssertThrowsError(try check(decision, on: current, by: worker))
    XCTAssertTrue(
      TaskRecovery.evidence(
        for: .requeue, task: current, project: project,
        records: [review, runRecord(["started_at": .integer(111)])]
      ).isEmpty)
    var bad = try XCTUnwrap(decision.body.object)
    bad["external_effects_inspected"] = .bool(false)
    XCTAssertThrowsError(
      try Mutation(.taskChange, target: taskID, body: .object(bad), revision: 12).validate())
    bad["external_effects_inspected"] = .bool(true)
    bad["project_epoch"] = .integer(6)
    XCTAssertThrowsError(
      try check(
        Mutation(.taskChange, target: taskID, body: .object(bad), revision: 12), on: current,
        by: reviewer))
  }

  func testReleaseRequiresExplicitStopAndExactActiveRun() throws {
    let current = task([
      "active_run": .object(["id": .string(executionID), "agent_id": .string(worker)])
    ])
    let active = runRecord(["state": .string("running"), "finished_at": .null])
    let actor = try agent(founder)
    XCTAssertEqual(
      TaskRecovery.available(task: current, project: project, actor: actor), [.release])
    XCTAssertThrowsError(
      try TaskRecovery.mutation(
        .release, task: current, project: project,
        actor: actor, reason: "Stopped", records: [active], selected: active))
    let release = try TaskRecovery.mutation(
      .release, task: current, project: project,
      actor: actor, reason: "Stopped", records: [active], selected: active, acknowledged: true)
    XCTAssertEqual(release.body["stopped_acknowledged"], .bool(true))
    try check(release, on: current, by: founder)
    XCTAssertThrowsError(try check(release, on: task(), by: founder))
    XCTAssertThrowsError(try check(release, on: current, by: worker))
  }

  func testApprovalPolicyValidatesRolesAndProtectsIndependentWork() throws {
    let current = task(["unsafe_retry": .bool(false)])
    let agents = try [founder, worker, reviewer].map { try agent($0).raw }
    var draft = TaskRecovery.ApprovalDraft(current)
    let unchanged = try draft.policy(task: current, project: project, agents: agents)
    XCTAssertThrowsError(
      try TaskRecovery.mutation(
        .policy, task: current, project: project,
        actor: agent(founder), reason: "Review", policy: unchanged))
    draft.selected = [reviewer]
    XCTAssertThrowsError(try draft.policy(task: current, project: project, agents: agents))
    draft.selected = [founder, worker]
    XCTAssertThrowsError(try draft.policy(task: current, project: project, agents: agents))
    draft.selected = [founder, reviewer]
    draft.readiness = false
    let value = try draft.policy(task: current, project: project, agents: agents)
    let policy = try TaskRecovery.mutation(
      .policy, task: current, project: project,
      actor: agent(founder), reason: "Review", policy: value)
    try check(policy, on: current, by: founder)
    XCTAssertThrowsError(try check(policy, on: task(["source": .object([:])]), by: founder))
    XCTAssertThrowsError(try check(policy, on: current, by: reviewer))
  }

  func testRejectExtraKeysMalformedActionsAndRetryPolicyLimits() throws {
    let current = task()
    let policy = JSONValue.object(["max_retries": .integer(0), "backoff_seconds": .integer(86400)])
    let decision = try TaskRecovery.mutation(
      .retryPolicy, task: current, project: project,
      actor: agent(founder), reason: "Disable retries", acknowledged: true, policy: policy)
    try check(decision, on: current, by: founder)
    for value in [
      current["retry_policy"]!,
      .object(["max_retries": .integer(11), "backoff_seconds": .integer(1)]),
      .object(["max_retries": .integer(2), "backoff_seconds": .integer(0)]),
      .object(["max_retries": .integer(2), "backoff_seconds": .integer(86401)]),
    ] {
      XCTAssertThrowsError(
        try TaskRecovery.mutation(
          .retryPolicy, task: current, project: project,
          actor: agent(founder), reason: "New policy", acknowledged: true, policy: value))
    }
    for action in TaskRecovery.Action.allCases {
      let bad = Mutation(
        .taskChange, target: taskID,
        body: .object([
          "kind": .string(action.rawValue), "reason": .string("Unchecked"),
          "status": .string("done"),
        ]), revision: 12)
      XCTAssertThrowsError(try bad.validate())
    }
  }

  func testRestoreOnlyDifferentContentFromRetainedTaskHistory() throws {
    let current = task()
    func record(_ snapshot: JSONValue) -> JSONValue {
      .object(["source_id": .string(taskID), "sequence": .integer(113), "snapshot": snapshot])
    }
    let changed = record(task(["title": .string("Earlier")]))
    let records = [record(current), record(task(["id": .string("other")])), changed]
    XCTAssertEqual(
      TaskRecovery.evidence(for: .revert, task: current, project: project, records: records),
      [changed])
    let decision = try TaskRecovery.mutation(
      .revert, task: current, project: project,
      actor: agent(founder), reason: "Restore", records: records, selected: changed,
      acknowledged: true)
    XCTAssertEqual(decision.body["history_sequence"], .integer(113))
    XCTAssertNil(decision.body["snapshot"])
    try check(decision, on: current, by: founder)
  }
}
