import Foundation
import XCTest

@testable import FoundationCore

final class TaskCoordinationTests: XCTestCase {
  private let file = "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  private let version = "publication_version_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  private var project: JSONValue {
    .object(["id": .string(PreviewIDs.project), "archived": .bool(false), "epoch": .integer(5)])
  }
  private func task(_ values: [String: JSONValue] = [:]) -> JSONValue {
    let base: [String: JSONValue] = [
      "id": .string(PreviewIDs.task), "title": .string("Coordinate this outcome"),
      "project_id": .string(PreviewIDs.project), "status": .string("todo"),
      "revision": .integer(4), "assignee_id": .string(PreviewIDs.atlas),
    ]
    return .object(base.merging(values) { _, value in value })
  }
  private var policy: TaskCoordination {
    var policy = TaskCoordination()
    policy.owner = PreviewIDs.ember
    policy.dependencies = [PreviewIDs.projectBrief, PreviewIDs.reviewChecklist]
    policy.escalateTo = PreviewIDs.mira
    policy.minutes = "180"
    return policy
  }

  func testCreateKeepsParentRelatedInputsAndAttachmentsDistinct() throws {
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.title = "New task"
    draft.project = PreviewIDs.project
    draft.parentTaskID = PreviewIDs.task
    draft.relatedTaskID = PreviewIDs.reviewChecklist
    draft.taskCoordination = policy
    draft.inputFileIDs = [file]
    draft.publicationVersionIDs = [version]
    let change = try draft.mutation(for: request)
    XCTAssertEqual(change.body["coordination"], try policy.fields())
    XCTAssertEqual(change.body["parent_id"], .string(PreviewIDs.task))
    XCTAssertEqual(change.body["related_task_id"], .string(PreviewIDs.reviewChecklist))
    XCTAssertEqual(change.body["input_file_ids"], .array([.string(file)]))
    XCTAssertEqual(change.body["publication_version_ids"], .array([.string(version)]))
    XCTAssertEqual(change.body["attachment_ids"], .array([]))
    XCTAssertThrowsError(try TaskCoordination.validate(change, supported: false))
    draft.repetitive = true
    XCTAssertThrowsError(try draft.mutation(for: request))
    draft.repetitive = false
    draft.publicationVersionIDs = [file]
    XCTAssertThrowsError(try draft.mutation(for: request))
    draft.publicationVersionIDs = nil
    draft.parentTaskID = file
    XCTAssertThrowsError(try draft.mutation(for: request))
  }

  func testLegacyEditsRetainPinnedVersionsAndFilesUnlessExplicitlyCleared() throws {
    let basis = task([
      "input_files": .array([.object(["id": .string(file)])]),
      "publication_pins": .array([.object(["version_id": .string(version)])]),
    ])
    let request = EditorRequest(.taskEdit, target: PreviewIDs.task, basis: basis)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    XCTAssertEqual(draft.inputFileIDs, [file])
    XCTAssertEqual(draft.publicationVersionIDs, [version])
    draft.reason = "Correct the title"
    draft.title = "Edited"
    draft.inputFileIDs = nil
    draft.publicationVersionIDs = nil
    let restored = try JSONDecoder().decode(EditorDraft.self, from: JSONEncoder().encode(draft))
    let unchanged = try restored.mutation(for: request)
    XCTAssertNil(unchanged.body["input_file_ids"])
    XCTAssertNil(unchanged.body["publication_version_ids"])
    draft.inputFileIDs = []
    draft.publicationVersionIDs = []
    let cleared = try draft.mutation(for: request)
    XCTAssertEqual(cleared.body["input_file_ids"], .array([]))
    XCTAssertEqual(cleared.body["publication_version_ids"], .array([]))
  }

  func testReplacementUsesCurrentRevisionAndSupportsExplicitClear() throws {
    let edit = try policy.mutation(
      task: task(), reason: "Review needs source data", projectEpoch: 5)
    XCTAssertEqual(edit.body["kind"], .string("coordinate"))
    XCTAssertEqual(edit.body["project_epoch"], .integer(5))
    XCTAssertEqual(edit.revision, 4)
    XCTAssertNotEqual(ChatCommandPolicy.classifyMutation(edit), .nonDestructive)
    XCTAssertNotEqual(
      ChatCommandPolicy.classifyCLIWrite(arguments: try edit.arguments(), input: edit.body),
      .nonDestructive)
    let current = task(["coordination": try policy.fields()])
    XCTAssertEqual(TaskCoordination(current).dependencies, policy.dependencies.sorted())
    XCTAssertEqual(edit.body["coordination"]?["escalate_after_minutes"], .integer(180))
    XCTAssertThrowsError(try policy.mutation(task: current, reason: "No change"))
    let clear = try TaskCoordination().mutation(task: current, reason: "No longer needed")
    XCTAssertEqual(clear.body["coordination"], .object([:]))
    XCTAssertThrowsError(try policy.mutation(task: task(["revision": .null]), reason: "Stale"))
    XCTAssertThrowsError(try policy.mutation(task: task(), reason: " "))
    XCTAssertFalse(
      TaskCoordination.canEdit(task(["coordination": .object(["future": .bool(true)])])))
    XCTAssertFalse(TaskCoordination.canEdit(task(["active_run": .object([:])])))
    XCTAssertFalse(TaskCoordination.canEdit(task(["project_id": .string("project_adhoc")])))
  }

  func testTaskGatesAndDependencyValidation() throws {
    var invalid = policy
    invalid.dependencies = [PreviewIDs.task]
    XCTAssertThrowsError(try invalid.mutation(task: task(), reason: "Self"))
    invalid.dependencies = [PreviewIDs.projectBrief, PreviewIDs.projectBrief]
    XCTAssertThrowsError(try invalid.fields())
    invalid.dependencies = (1...33).map { String(format: "task_%032x", $0) }
    XCTAssertThrowsError(try invalid.fields())
    invalid.dependencies = []
    invalid.minutes = "525601"
    XCTAssertThrowsError(try invalid.fields())
    for field in [
      "waiting", "result", "last_run_id", "attempts", "unsafe_retry", "recovery_run_id",
    ] {
      let hold = task([
        field: field == "attempts"
          ? .integer(2) : field == "unsafe_retry" ? .bool(true) : .string("present")
      ])
      XCTAssertThrowsError(try policy.mutation(task: hold, reason: "Add tasks"))
      var owner = policy
      owner.dependencies = []
      XCTAssertNoThrow(try owner.mutation(task: hold, reason: "Change only owner and alert"))
    }
    for status in ["cancelled", "wont-do"] {
      XCTAssertFalse(
        TaskCoordination.canSelect(
          task(["status": .string(status)]), project: PreviewIDs.project, excluding: nil))
    }
    XCTAssertTrue(
      TaskCoordination.canSelect(
        task(["status": .string("done"), "archived_at": .integer(42)]), project: PreviewIDs.project,
        excluding: nil))
    XCTAssertFalse(TaskCoordination.canSelect(task(), project: "project_adhoc", excluding: nil))
    XCTAssertFalse(
      TaskCoordination.canSelect(task(), project: PreviewIDs.project, excluding: PreviewIDs.task))
  }

  func testOwnerAndPrerequisiteFiltersRoundTripAndRejectUnfilteredResponses() throws {
    var filters = TaskFilters()
    filters.project = PreviewIDs.project
    filters.mine = false
    filters.owner = PreviewIDs.ember
    filters.dependsOn = PreviewIDs.projectBrief
    let match = task(["coordination": try policy.fields()])
    for query in [filters.query(actorID: nil), filters.boardQuery(actorID: nil)] {
      let args = try query.arguments()
      XCTAssertTrue(args.contains("--owner"))
      XCTAssertTrue(args.contains("--depends-on"))
      XCTAssertEqual(DirectCLICommand.equivalentReadQuery(arguments: args), query)
      let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(query))
      XCTAssertEqual(try ReadQuery(observed: json), query)
      XCTAssertTrue(query.matchesCoordination(match))
      XCTAssertFalse(query.matchesCoordination(task()))
      XCTAssertThrowsError(try query.validate(.object(["items": .array([task()])])))
    }
    XCTAssertThrowsError(try ReadQuery(.tasks, owner: PreviewIDs.task).arguments())
    XCTAssertThrowsError(try ReadQuery(.taskSummary, dependsOn: PreviewIDs.task).arguments())
    XCTAssertFalse(TaskCoordination.supported(by: "0.3.97"))
    XCTAssertTrue(TaskCoordination.supported(by: "0.3.98"))
    XCTAssertTrue(TaskCoordination.supported(by: "0.3.100"))
    XCTAssertFalse(TaskCoordination.supported(by: nil))
    filters.selectProject("project_foundation")
    XCTAssertNil(filters.dependsOn)
    let legacy = Data(
      #"{"project":"","status":"","assignee":"","mine":true,"archived":false,"search":""}"#.utf8)
    XCTAssertFalse(try JSONDecoder().decode(TaskFilters.self, from: legacy).hasCoordinationFilter)
  }

  @MainActor
  func testPreviewShowsBlockedAndDependentTasksAndAppliesClears() async throws {
    let preview = PreviewCLI()
    let reverse = ReadQuery(
      .tasks, project: PreviewIDs.project, owner: PreviewIDs.mira,
      dependsOn: PreviewIDs.reviewChecklist)
    let dependents = try await preview.query(reverse).data
    let current = try XCTUnwrap(dependents["items"]?.array?.first)
    XCTAssertEqual(current.id, PreviewIDs.projectBrief)
    XCTAssertEqual(TaskCoordination.pending(current), [PreviewIDs.reviewChecklist])
    let clear = try TaskCoordination().mutation(task: current, reason: "Inputs are ready")
    let cleared = try await preview.mutate(clear, operationID: "preview_coordination_clear").data
    XCTAssertNil(cleared["coordination"])
    XCTAssertNil(cleared["pending_dependencies"])
    let after = try await preview.query(reverse).data
    XCTAssertEqual(after["items"]?.array, [])
  }

  @MainActor
  func testCoordinationRequiresCurrentAuthorityAndProjectEpoch() async throws {
    let preview = PreviewCLI()
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let edit = try policy.mutation(task: task(), reason: "Requires a review", projectEpoch: 5)
    try HumanWritePolicy.check(
      edit, actor: actor, binding: binding, basis: task(), project: project)
    let previous = try policy.mutation(task: task(), reason: "Reviewed earlier", projectEpoch: 4)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        previous, actor: actor, binding: binding, basis: task(), project: project))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        edit, actor: actor, binding: binding, basis: task(["attempts": .integer(1)]),
        project: project))
    let unprivileged = PreviewCLI(founder: false)
    let member = try AgentSnapshot(
      try await unprivileged.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        edit, actor: member, binding: binding, basis: task(), project: project))
  }

  @MainActor
  func testWorkRequestsBindExactAssigneeProjectAndTaskWithoutApprovalOrUpgrade() async throws {
    let request = try TaskWorkRequest.mutation(task: task(), message: "Please review the inputs.")
    XCTAssertNil(request.revision)
    XCTAssertNotEqual(ChatCommandPolicy.classifyMutation(request), .nonDestructive)
    XCTAssertNotEqual(
      ChatCommandPolicy.classifyCLIWrite(arguments: try request.arguments(), input: request.body),
      .nonDestructive)
    XCTAssertEqual(request.reviewedTaskRevision, 4)
    XCTAssertEqual(request.body["request"]?["kind"], .string("work"))
    XCTAssertEqual(request.body["request"]?["task_id"], .string(PreviewIDs.task))
    XCTAssertEqual(request.body["recipient_id"], .string(PreviewIDs.atlas))
    XCTAssertEqual(request.body["response_requested"], .bool(true))
    XCTAssertEqual(try request.arguments(), ["message", "send", "--input", "-"])
    XCTAssertThrowsError(try TaskWorkRequest.mutation(task: task(), message: "  "))
    var forged = try XCTUnwrap(request.body.object)
    forged["request"] = .object(["kind": .string("upgrade")])
    XCTAssertThrowsError(
      try Mutation(
        .messageSend, target: request.target, body: .object(forged), reviewedTaskRevision: 4
      ).validate())
    let preview = PreviewCLI()
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    try HumanWritePolicy.check(
      request, actor: actor, binding: binding, basis: task(), project: project)
    for changed in [
      task(["revision": .integer(5)]), task(["assignee_id": .string(PreviewIDs.ember)]),
      task(["archived_at": .integer(1)]), task(["project_id": .string("project_foundation")]),
    ] {
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          request, actor: actor, binding: binding, basis: changed, project: project))
    }
    let unprivileged = PreviewCLI(founder: false)
    let member = try AgentSnapshot(
      try await unprivileged.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        request, actor: member, binding: binding, basis: task(), project: project))
  }
}
