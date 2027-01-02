import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class TaskOwnershipTests: XCTestCase {
  private var task: [String: JSONValue] {
    [
      "id": .string(PreviewIDs.task), "project_id": .string(PreviewIDs.project),
      "assignee_id": .string(PreviewIDs.atlas), "status": .string("todo"),
      "revision": .integer(5), "priority": .integer(4),
    ]
  }

  func testLegacyAndExplicitCreation() throws {
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.title = "Prepare the report"
    draft.project = PreviewIDs.project
    let legacy = try JSONEncoder().encode(draft)
    XCTAssertNil(try JSONDecoder().decode(EditorDraft.self, from: legacy).completionMode)
    XCTAssertNil(try draft.mutation(for: request).body["completion_mode"])
    draft.completionMode = .reviewOnly
    draft.assignee = PreviewIDs.ember
    let review = try draft.mutation(for: request)
    XCTAssertEqual(review.body["completion_mode"], .string("review-only"))
    XCTAssertNil(review.body["coordination"])
    draft.completionMode = .finishIt
    draft.assignee = ""
    XCTAssertThrowsError(try draft.mutation(for: request))
    draft.assignee = PreviewIDs.ember
    let finish = try draft.mutation(for: request)
    XCTAssertEqual(finish.body["coordination"]?["owner_id"], .string(PreviewIDs.ember))
    XCTAssertEqual(finish.body["priority"], .integer(2))
    XCTAssertNil(finish.body["assignee_id"])
    draft.repetitive = true
    XCTAssertThrowsError(try draft.mutation(for: request))
  }

  func testModeChangeKeepsAssignmentAndPriorityDecisionsSeparate() throws {
    let state = TaskOwnership(.object(task))
    XCTAssertEqual(state.mode, .collaborative)
    let change = try state.changeMode(.finishIt, owner: PreviewIDs.ember)
    XCTAssertEqual(change.revision, 5)
    XCTAssertEqual(try change.arguments(), ["task", "change", PreviewIDs.task, "--input", "-"])
    XCTAssertEqual(change.body["kind"], .string("completion-mode"))
    XCTAssertEqual(change.body["completion_mode"], .string("finish-it"))
    XCTAssertEqual(change.body["agent_id"], .string(PreviewIDs.ember))
    XCTAssertNil(change.body["priority"])
    XCTAssertNil(change.body["skip_verification"])
    let review = try state.changeMode(.reviewOnly, owner: PreviewIDs.ember)
    XCTAssertNil(review.body["agent_id"])
    XCTAssertThrowsError(try state.changeMode(.finishIt, owner: PreviewIDs.project))
    for field in ["active_run", "support_for", "waiting"] {
      var busy = task
      busy[field] = .object(["task_id": .string(PreviewIDs.task)])
      XCTAssertFalse(TaskOwnership(.object(busy)).canChangeMode)
    }
    var future = task
    future["completion_mode"] = .string("later")
    XCTAssertFalse(TaskOwnership(.object(future)).canChangeMode)
  }

  func testSupportRequestLimitsAndAcceptance() throws {
    var parent = task
    parent["completion_mode"] = .string("finish-it")
    parent["coordination"] = .object(["owner_id": .string(PreviewIDs.atlas)])
    let state = TaskOwnership(.object(parent))
    let mutation = try state.request(
      capability: "  Calibration  ", outcome: "Measure drift", acceptance: "Supply readings")
    XCTAssertEqual(mutation.revision, 5)
    XCTAssertEqual(mutation.body["kind"], .string("request-support"))
    XCTAssertEqual(mutation.body["support_request"]?["capability"], .string("Calibration"))
    XCTAssertNil(mutation.body["priority"])
    XCTAssertNil(mutation.body["agent_id"])
    for label in ["", "two\nlines", String(repeating: "π", count: 65)] {
      XCTAssertThrowsError(
        try state.request(capability: label, outcome: "Measure", acceptance: "Log"))
    }
    var support: [String: JSONValue] = [
      "task_id": .string(PreviewIDs.projectBrief), "status": .string("completed"),
    ]
    parent["support_requests"] = .array([.object(support)])
    let waiting = TaskOwnership(.object(parent))
    XCTAssertEqual(waiting.pending.count, 1)
    XCTAssertFalse(waiting.canChangeMode)
    XCTAssertThrowsError(try waiting.dismiss(PreviewIDs.projectBrief, reason: "Skip review"))
    support["status"] = .string("done")
    parent["support_requests"] = .array([.object(support)])
    XCTAssertTrue(TaskOwnership(.object(parent)).pending.isEmpty)
    support["status"] = .string("cancelled")
    parent["support_requests"] = .array([.object(support)])
    let stopped = TaskOwnership(.object(parent))
    XCTAssertThrowsError(try stopped.dismiss(PreviewIDs.projectBrief, reason: " "))
    XCTAssertEqual(
      try stopped.dismiss(PreviewIDs.projectBrief, reason: "Changed scope").body["support_task_id"],
      support["task_id"])
  }

  func testHelperPoolExcludesOwnerAndIneligibleAgents() {
    var helper = task
    helper["support_for"] = .object([
      "task_id": .string(PreviewIDs.projectBrief), "owner_id": .string(PreviewIDs.atlas),
      "capability": .string("Measurement"),
    ])
    var project: [String: JSONValue] = ["id": .string(PreviewIDs.project)]
    let roster: [JSONValue] = [PreviewIDs.atlas, PreviewIDs.ember, PreviewIDs.mira].map {
      .object(["id": .string($0), "active": .bool(true)])
    }
    let state = TaskOwnership(.object(helper))
    XCTAssertEqual(state.helpers(in: roster, project: .object(project)).count, 2)
    project["support_routes"] = .array([
      .object([
        "capability": .string("measurement"),
        "agent_ids": .array([.string(PreviewIDs.atlas), .string(PreviewIDs.ember)]),
      ])
    ])
    XCTAssertEqual(state.helpers(in: roster, project: .object(project)), [roster[1]])
    XCTAssertTrue(state.helpers(in: roster, project: .null).isEmpty)
  }

  func testModeChangeValidationAndChatConfirmation() throws {
    let change = try TaskOwnership(.object(task)).changeMode(.finishIt, owner: PreviewIDs.ember)
    let direct = ChatCommandPolicy.classifyCLIWrite(
      arguments: ["task", "change", PreviewIDs.task], input: change.body)
    XCTAssertEqual(direct, ChatCommandPolicy.classifyMutation(change))
    guard case .requiresConfirmation = direct else { return XCTFail("Missing confirmation") }
    var fields = try XCTUnwrap(change.body.object)
    fields["priority"] = .integer(4)
    let mixed = Mutation(
      .taskChange, target: PreviewIDs.task, body: .object(fields), revision: 5)
    XCTAssertThrowsError(try mixed.validate())
  }

  func testFrictionHintDoesNotChangePriorityOrAuthority() {
    var record = task
    XCTAssertNil(TaskOwnership(.object(record)).recommendation)
    record["rework_count"] = .integer(2)
    XCTAssertNotNil(TaskOwnership(.object(record)).recommendation)
    record["completion_mode"] = .string("finish-it")
    XCTAssertNil(TaskOwnership(.object(record)).recommendation)
    XCTAssertEqual(record["priority"], .integer(4))
  }

  func testRoutesPreserveOtherCapabilitiesAndRequireExplicitClearing() throws {
    var project: [String: JSONValue] = [
      "id": .string(PreviewIDs.project), "revision": .integer(3), "archived": .bool(false),
    ]
    let first = try SupportRoutes.change(
      project: .object(project), replacing: nil, capability: "Measurement",
      agents: [PreviewIDs.ember, PreviewIDs.atlas], automatic: true)
    XCTAssertEqual(first.revision, 3)
    XCTAssertNil(first.body["kind"])
    project["support_routes"] = first.body["support_routes"]
    XCTAssertThrowsError(
      try SupportRoutes.change(
        project: .object(project), replacing: nil, capability: "measurement",
        agents: [PreviewIDs.atlas], automatic: false))
    let next = try SupportRoutes.change(
      project: .object(project), replacing: nil, capability: "Legal review",
      agents: [PreviewIDs.ember], automatic: false)
    XCTAssertEqual(
      next.body["support_routes"]?.array?.first, first.body["support_routes"]?.array?.first)
    let cleared = try SupportRoutes.change(
      project: .object(project), replacing: 0, capability: "", agents: [], automatic: false,
      remove: true)
    XCTAssertEqual(cleared.body["support_routes"], .array([]))
  }

  func testPreviewLinksBothDirectionsAndReplaysWithoutDuplicating() async throws {
    let preview = PreviewCLI()
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.title = "Prepare the briefing"
    draft.project = PreviewIDs.project
    draft.priority = TaskPriorityLevel.p1.rawValue
    let created = try await preview.mutate(
      draft.mutation(for: request), operationID: "example.create")
    let change = try TaskOwnership(created.data).changeMode(.finishIt, owner: PreviewIDs.atlas)
    let updated = try await preview.mutate(change, operationID: "example.mode")
    XCTAssertEqual(updated.data["assignee_id"], .string(PreviewIDs.atlas))
    let requested = try TaskOwnership(updated.data).request(
      capability: "Calibration", outcome: "Measure drift", acceptance: "Supply readings")
    let result = try await preview.mutate(requested, operationID: "example.help")
    let replay = try await preview.mutate(requested, operationID: "example.help")
    XCTAssertEqual(result.data, replay.data)
    XCTAssertEqual(TaskOwnership(result.data).owner, PreviewIDs.atlas)
    let id = try XCTUnwrap(TaskOwnership(result.data).pending.first?["task_id"]?.string)
    let support = try await preview.query(.init(.task, id: id))
    XCTAssertEqual(support.data["support_for"]?["task_id"]?.string, created.data.id)
    XCTAssertEqual(support.data["priority"], .integer(4))
    XCTAssertEqual(support.data["status"], .string("draft"))
  }

  func testPreviewSupportLifecycleSyncEscalationsPriorityAndFences() async throws {
    let preview = PreviewCLI()
    let create = EditorRequest(.taskCreate)

    // Configure a manual capability route for Calibration -> Ember (not Atlas, not Mira).
    let initialProject = try await preview.query(.init(.project, id: PreviewIDs.project)).data
    let addRoute = try SupportRoutes.change(
      project: initialProject, replacing: nil, capability: "Calibration",
      agents: [PreviewIDs.ember], automatic: false)
    _ = try await preview.mutate(addRoute, operationID: "lifecycle.route")

    // Create an ordinary prerequisite task and a Finish-it parent that depends on it.
    var prereqDraft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    prereqDraft.title = "Prepare test bench"
    prereqDraft.description = "Power and zero test bench."
    prereqDraft.criteria = "Bench ready."
    prereqDraft.project = PreviewIDs.project
    prereqDraft.assignee = PreviewIDs.ember
    let prereq = try await preview.mutate(
      prereqDraft.mutation(for: create), operationID: "lifecycle.prereq"
    ).data
    let prereqID = try XCTUnwrap(prereq.id)

    var parentDraft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    parentDraft.title = "Qualify sensor module"
    parentDraft.description = "Complete qualification and archive readings."
    parentDraft.criteria = "Accepted support evidence and bench check."
    parentDraft.project = PreviewIDs.project
    parentDraft.priority = TaskPriorityLevel.p1.rawValue
    parentDraft.completionMode = .finishIt
    parentDraft.assignee = PreviewIDs.atlas
    var parentCreateBody = try XCTUnwrap(parentDraft.mutation(for: create).body.object)
    parentCreateBody["coordination"] = .object([
      "owner_id": .string(PreviewIDs.atlas),
      "depends_on": .array([.string(prereqID)]),
    ])
    var parent = try await preview.mutate(
      Mutation(.taskCreate, body: .object(parentCreateBody)), operationID: "lifecycle.parent"
    ).data
    let parentID = try XCTUnwrap(parent.id)
    XCTAssertEqual(
      parent["pending_dependencies"]?.array?.compactMap(\.string), [prereqID])

    // Finish-it retains accountable owner across assignment attempts.
    do {
      _ = try await preview.mutate(
        Mutation(
          .taskChange, target: parentID,
          body: .object([
            "kind": .string("assign"), "agent_id": .string(PreviewIDs.ember),
            "provider": .string(""), "model": .string(""), "reason": .string("Attempt handoff"),
          ]),
          revision: parent["revision"]?.integer),
        operationID: "lifecycle.reassign.denied")
      XCTFail("Finish-it must reject owner reassignment.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "permission-denied")
    }

    // Request two support items: Calibration (manual route) and Acoustics (unrouted).
    parent = try await preview.mutate(
      TaskOwnership(parent).request(
        capability: "Calibration", outcome: "Measure baseline drift",
        acceptance: "Report drift in mm"),
      operationID: "lifecycle.req1"
    ).data
    parent = try await preview.mutate(
      TaskOwnership(parent).request(
        capability: "Acoustics", outcome: "Measure fan noise",
        acceptance: "Report dBA at 1m"),
      operationID: "lifecycle.req2"
    ).data
    let requests = try XCTUnwrap(parent["support_requests"]?.array)
    XCTAssertEqual(requests.count, 2)
    let child1ID = try XCTUnwrap(requests[0]["task_id"]?.string)
    let child2ID = try XCTUnwrap(requests[1]["task_id"]?.string)
    XCTAssertEqual(
      parent["pending_dependencies"]?.array?.compactMap(\.string),
      [prereqID, child1ID, child2ID])
    XCTAssertEqual(
      requests[0]["escalation"]?.string, "A delegate must schedule this request.")
    XCTAssertEqual(
      requests[1]["escalation"]?.string,
      "No capability route is configured. A delegate must identify a qualified supporter.")

    // Duplicate pending request is rejected with conflict.
    do {
      _ = try await preview.mutate(
        TaskOwnership(parent).request(
          capability: "calibration", outcome: "Measure baseline drift",
          acceptance: "Duplicate"),
        operationID: "lifecycle.req1.dup")
      XCTFail("Duplicate pending support request must fail.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "conflict")
    }

    // Closing Finish-it parent while support is pending is blocked.
    do {
      _ = try await preview.mutate(
        Mutation(
          .taskChange, target: parentID,
          body: .object([
            "kind": .string("status"), "status": .string("cancelled"),
            "reason": .string("Close early"),
          ]),
          revision: parent["revision"]?.integer),
        operationID: "lifecycle.parent.close.blocked")
      XCTFail("Closing Finish-it parent with pending support must fail.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "prerequisite")
    }

    var child1 = try await preview.query(.init(.task, id: child1ID)).data
    // Cannot assign parent owner or off-route agent to Calibration support task.
    for ineligible in [PreviewIDs.atlas, PreviewIDs.mira] {
      do {
        _ = try await preview.mutate(
          Mutation(
            .taskChange, target: child1ID,
            body: .object([
              "kind": .string("assign"), "agent_id": .string(ineligible),
              "provider": .string(""), "model": .string(""),
              "reason": .string("Ineligible helper"),
            ]),
            revision: child1["revision"]?.integer),
          operationID: "lifecycle.assign.denied.\(ineligible)")
        XCTFail("Ineligible helper \(ineligible) must be rejected.")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "permission-denied")
      }
    }

    // Fixed support scope and independent verification cannot be weakened.
    for forbiddenField in ["title", "description", "acceptance_criteria"] {
      do {
        _ = try await preview.mutate(
          Mutation(
            .taskChange, target: child1ID,
            body: .object([
              "kind": .string("edit"), forbiddenField: .string("Changed scope"),
              "reason": .string("Attempt scope edit"),
            ]),
            revision: child1["revision"]?.integer),
          operationID: "lifecycle.scope.denied.\(forbiddenField)")
        XCTFail("Support scope edit of \(forbiddenField) must fail.")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "invalid")
      }
    }
    do {
      _ = try await preview.mutate(
        Mutation(
          .taskChange, target: child1ID,
          body: .object([
            "kind": .string("verification-policy"), "skip_verification": .bool(true),
            "reason": .string("Attempt skip verification"),
          ]),
          revision: child1["revision"]?.integer),
        operationID: "lifecycle.verifypolicy.denied")
      XCTFail("Support verification-policy change must fail.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "permission-denied")
    }

    // Unrouted child2 allows assigning Mira; self-verification by Mira is rejected.
    var child2 = try await preview.query(.init(.task, id: child2ID)).data
    child2 = try await preview.mutate(
      Mutation(
        .taskChange, target: child2ID,
        body: .object([
          "kind": .string("assign"), "agent_id": .string(PreviewIDs.mira),
          "provider": .string(""), "model": .string(""), "reason": .string("Assign Mira"),
        ]),
        revision: child2["revision"]?.integer),
      operationID: "lifecycle.child2.assign.mira"
    ).data
    do {
      _ = try await preview.mutate(
        Mutation(
          .taskChange, target: child2ID,
          body: .object([
            "kind": .string("verify"), "decision": .string("accept"),
            "spec_generation": child2["spec_generation"] ?? .integer(1),
            "reason": .string("Self-verify attempt"),
          ]),
          revision: child2["revision"]?.integer),
        operationID: "lifecycle.child2.selfverify.denied")
      XCTFail("Independent verification must reject self-verification on support tasks.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "permission-denied")
    }
    // Reassign child2 to Ember and check parent summary updates assignee_id and clears escalation.
    child2 = try await preview.mutate(
      Mutation(
        .taskChange, target: child2ID,
        body: .object([
          "kind": .string("assign"), "agent_id": .string(PreviewIDs.ember),
          "provider": .string(""), "model": .string(""), "reason": .string("Assign Ember"),
        ]),
        revision: child2["revision"]?.integer),
      operationID: "lifecycle.child2.assign.ember"
    ).data

    // Assign child1 to Ember (with exact-operation replay check).
    let assignChild1 = Mutation(
      .taskChange, target: child1ID,
      body: .object([
        "kind": .string("assign"), "agent_id": .string(PreviewIDs.ember),
        "provider": .string(""), "model": .string(""), "reason": .string("Schedule specialist"),
      ]),
      revision: child1["revision"]?.integer)
    child1 = try await preview.mutate(assignChild1, operationID: "lifecycle.child1.assign").data
    let replayedAssign = try await preview.mutate(
      assignChild1, operationID: "lifecycle.child1.assign"
    ).data
    XCTAssertEqual(child1, replayedAssign)
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(
      parent["support_requests"]?.array?[0]["assignee_id"]?.string, PreviewIDs.ember)
    XCTAssertNil(parent["support_requests"]?.array?[0]["escalation"])
    XCTAssertEqual(
      parent["support_requests"]?.array?[1]["assignee_id"]?.string, PreviewIDs.ember)
    XCTAssertNil(parent["support_requests"]?.array?[1]["escalation"])

    // Repeated rework on child1: 1st rework has no escalation; 2nd rework sets delegate-review escalation.
    let rework1 = Mutation(
      .taskChange, target: child1ID,
      body: .object([
        "kind": .string("verify"), "decision": .string("rework"),
        "spec_generation": child1["spec_generation"] ?? .integer(2),
        "reason": .string("Include ambient temperature"),
      ]),
      revision: child1["revision"]?.integer)
    child1 = try await preview.mutate(rework1, operationID: "lifecycle.child1.rework1").data
    XCTAssertEqual(child1["status"]?.string, "todo")
    XCTAssertEqual(child1["rework_count"]?.integer, 1)
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertNil(parent["support_requests"]?.array?[0]["escalation"])

    let rework2 = Mutation(
      .taskChange, target: child1ID,
      body: .object([
        "kind": .string("verify"), "decision": .string("rework"),
        "spec_generation": child1["spec_generation"] ?? .integer(3),
        "reason": .string("Include cold-start sweep"),
      ]),
      revision: child1["revision"]?.integer)
    child1 = try await preview.mutate(rework2, operationID: "lifecycle.child1.rework2").data
    let rework2Replay = try await preview.mutate(
      rework2, operationID: "lifecycle.child1.rework2"
    ).data
    XCTAssertEqual(child1, rework2Replay)
    XCTAssertEqual(child1["rework_count"]?.integer, 2)
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(
      parent["support_requests"]?.array?[0]["escalation"]?.string,
      "Repeated attempts need delegate review.")
    XCTAssertTrue(
      parent["pending_dependencies"]?.array?.contains(.string(child1ID)) == true)

    // Pause preserves supporter-decision escalation on parent summary.
    let pauseChild1 = Mutation(
      .taskChange, target: child1ID,
      body: .object([
        "kind": .string("status"), "status": .string("paused"),
        "reason": .string("Waiting on chamber access"),
      ]),
      revision: child1["revision"]?.integer)
    child1 = try await preview.mutate(pauseChild1, operationID: "lifecycle.child1.pause").data
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(parent["support_requests"]?.array?[0]["status"]?.string, "paused")
    XCTAssertEqual(
      parent["support_requests"]?.array?[0]["escalation"]?.string,
      "The supporter needs a decision before continuing.")

    // Verify accept on child1 updates parent status/evidence, clears escalation, and removes ONLY child1 from pending_dependencies.
    let acceptChild1 = Mutation(
      .taskChange, target: child1ID,
      body: .object([
        "kind": .string("verify"), "decision": .string("accept"),
        "spec_generation": child1["spec_generation"] ?? .integer(4),
        "reason": .string("Verified drift 0.002mm"),
      ]),
      revision: child1["revision"]?.integer)
    child1 = try await preview.mutate(acceptChild1, operationID: "lifecycle.child1.accept").data
    let acceptReplay = try await preview.mutate(
      acceptChild1, operationID: "lifecycle.child1.accept"
    ).data
    XCTAssertEqual(child1, acceptReplay)
    // Conflicting proposal with same operationID must be rejected.
    do {
      _ = try await preview.mutate(pauseChild1, operationID: "lifecycle.child1.accept")
      XCTFail("Reusing operationID with different mutation must fail.")
    } catch let failure as CLIFailure {
      XCTAssertEqual(failure.code, "conflict")
    }
    parent = try await preview.query(.init(.task, id: parentID)).data
    let acceptedSummary = try XCTUnwrap(parent["support_requests"]?.array?[0])
    XCTAssertEqual(acceptedSummary["status"]?.string, "done")
    XCTAssertNil(acceptedSummary["escalation"])
    let acceptedEvidence = try XCTUnwrap(acceptedSummary["evidence"]?.string)
    XCTAssertTrue(acceptedEvidence.contains("Measure baseline drift"), acceptedEvidence)
    XCTAssertTrue(acceptedEvidence.contains("Verified drift 0.002mm"), acceptedEvidence)
    XCTAssertEqual(
      parent["pending_dependencies"]?.array?.compactMap(\.string), [prereqID, child2ID])

    // Priority inheritance, explicit child override, and inherit-priority on open child2 (accepted child1 stays untouched).
    parent = try await preview.mutate(
      Mutation(
        .taskChange, target: parentID,
        body: .object([
          "kind": .string("edit"), "priority": .integer(Int64(TaskPriorityLevel.p2.rawValue)),
          "reason": .string("Lower parent to P2"),
        ]),
        revision: parent["revision"]?.integer),
      operationID: "lifecycle.parent.p2"
    ).data
    child2 = try await preview.query(.init(.task, id: child2ID)).data
    XCTAssertEqual(child2["priority"]?.integer, 3)
    XCTAssertNil(child2["support_for"]?["priority_override"])
    XCTAssertEqual(parent["support_requests"]?.array?[1]["priority"]?.integer, 3)
    XCTAssertEqual(parent["support_requests"]?.array?[0]["priority"]?.integer, 4)

    // Explicit child2 override to P1 sets priority_override and updates parent summary.
    child2 = try await preview.mutate(
      Mutation(
        .taskChange, target: child2ID,
        body: .object([
          "kind": .string("edit"), "priority": .integer(Int64(TaskPriorityLevel.p1.rawValue)),
          "reason": .string("Urgent acoustic check"),
        ]),
        revision: child2["revision"]?.integer),
      operationID: "lifecycle.child2.override.p1"
    ).data
    XCTAssertEqual(child2["priority"]?.integer, 4)
    XCTAssertEqual(child2["support_for"]?["priority_override"]?.boolean, true)
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(parent["support_requests"]?.array?[1]["priority"]?.integer, 4)
    XCTAssertEqual(
      parent["support_requests"]?.array?[1]["priority_override"]?.boolean, true)

    // Lowering parent to P4 leaves overridden child2 at P1.
    parent = try await preview.mutate(
      Mutation(
        .taskChange, target: parentID,
        body: .object([
          "kind": .string("edit"), "priority": .integer(Int64(TaskPriorityLevel.p4.rawValue)),
          "reason": .string("Defer parent to P4"),
        ]),
        revision: parent["revision"]?.integer),
      operationID: "lifecycle.parent.p4"
    ).data
    child2 = try await preview.query(.init(.task, id: child2ID)).data
    XCTAssertEqual(child2["priority"]?.integer, 4)

    // inherit-priority restores parent's current P4 rank on both child2 and parent summary (with replay).
    let restoreInherit = try TaskOwnership(child2).inheritPriority()
    child2 = try await preview.mutate(
      restoreInherit, operationID: "lifecycle.child2.inherit"
    ).data
    let restoreReplay = try await preview.mutate(
      restoreInherit, operationID: "lifecycle.child2.inherit"
    ).data
    XCTAssertEqual(child2, restoreReplay)
    XCTAssertEqual(child2["priority"]?.integer, 1)
    XCTAssertNil(child2["support_for"]?["priority_override"])
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(parent["support_requests"]?.array?[1]["priority"]?.integer, 1)
    XCTAssertNil(parent["support_requests"]?.array?[1]["priority_override"])

    // Cancelling child2 records terminal escalation and keeps pending_dependencies blocked until dismissed.
    child2 = try await preview.mutate(
      Mutation(
        .taskChange, target: child2ID,
        body: .object([
          "kind": .string("status"), "status": .string("cancelled"),
          "reason": .string("Rig offline"),
        ]),
        revision: child2["revision"]?.integer),
      operationID: "lifecycle.child2.cancel"
    ).data
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(parent["support_requests"]?.array?[1]["status"]?.string, "cancelled")
    XCTAssertEqual(
      parent["support_requests"]?.array?[1]["escalation"]?.string,
      "Support ended without acceptance. The delegate must replace or dismiss this request.")
    XCTAssertEqual(
      parent["pending_dependencies"]?.array?.compactMap(\.string), [prereqID, child2ID])

    // Dismissing cancelled child2 removes it from support_requests and pending_dependencies while preserving accepted child1 and still-open prereqID.
    let dismissChild2 = try TaskOwnership(parent).dismiss(
      child2ID, reason: "Replaced by bench check")
    parent = try await preview.mutate(
      dismissChild2, operationID: "lifecycle.child2.dismiss"
    ).data
    XCTAssertEqual(parent["support_requests"]?.array?.count, 1)
    XCTAssertEqual(parent["support_requests"]?.array?[0]["task_id"]?.string, child1ID)
    XCTAssertEqual(
      parent["pending_dependencies"]?.array?.compactMap(\.string), [prereqID])
    let dismissedChild2 = try await preview.query(.init(.task, id: child2ID)).data
    XCTAssertEqual(dismissedChild2["support_for"]?["dismissed"]?.boolean, true)

    // Accepting the remaining ordinary prerequisite clears pending_dependencies completely.
    let latestPrereq = try await preview.query(.init(.task, id: prereqID)).data
    _ = try await preview.mutate(
      Mutation(
        .taskChange, target: prereqID,
        body: .object([
          "kind": .string("verify"), "decision": .string("accept"),
          "spec_generation": latestPrereq["spec_generation"] ?? .integer(1),
          "reason": .string("Bench verified"),
        ]),
        revision: latestPrereq["revision"]?.integer),
      operationID: "lifecycle.prereq.accept")
    parent = try await preview.query(.init(.task, id: parentID)).data
    XCTAssertEqual(parent["pending_dependencies"]?.array ?? [], [])

    // Long UTF-8 accepted evidence truncates cleanly at 1024 bytes with an ellipsis.
    parent = try await preview.mutate(
      TaskOwnership(parent).request(
        capability: "Calibration", outcome: "Long spectrum log",
        acceptance: "Attach full spectrum"),
      operationID: "lifecycle.req3"
    ).data
    let child3ID = try XCTUnwrap(parent["support_requests"]?.array?.last?["task_id"]?.string)
    let child3 = try await preview.query(.init(.task, id: child3ID)).data
    let multiByteReason = String(repeating: "Δ", count: 600)
    _ = try await preview.mutate(
      Mutation(
        .taskChange, target: child3ID,
        body: .object([
          "kind": .string("verify"), "decision": .string("accept"),
          "spec_generation": child3["spec_generation"] ?? .integer(1),
          "reason": .string(multiByteReason),
        ]),
        revision: child3["revision"]?.integer),
      operationID: "lifecycle.child3.accept")
    parent = try await preview.query(.init(.task, id: parentID)).data
    let truncated = try XCTUnwrap(parent["support_requests"]?.array?.last?["evidence"]?.string)
    XCTAssertTrue(truncated.hasSuffix("…"))
    XCTAssertLessThanOrEqual(truncated.dropLast().utf8.count, 1024)
  }
}
