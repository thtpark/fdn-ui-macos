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
}
