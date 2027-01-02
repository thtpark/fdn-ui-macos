import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ProjectGovernanceTests: XCTestCase {
  private func model(founder: Bool = true) async throws -> AppModel {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectGovernance-\(UUID().uuidString)")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview"),
      privateStore: PrivateStore(root: root), client: PreviewCLI(founder: founder))
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agents))
    await model.load(ReadQuery(.projects))
    XCTAssertTrue(model.connected)
    return model
  }

  func testOwnerCanRequestSupportWithoutChangingProjectPolicy() async throws {
    let model = try await model(founder: false)
    defer { model.disconnect() }
    let actor = try XCTUnwrap(model.actor)
    let binding = try XCTUnwrap(model.binding)
    let project = try XCTUnwrap(model.projects.first { $0.id == PreviewIDs.project })
    let task: JSONValue = .object([
      "id": .string(PreviewIDs.task), "project_id": .string(PreviewIDs.project),
      "revision": .integer(3), "status": .string("todo"), "assignee_id": .string(actor.id),
      "coordination": .object(["owner_id": .string(actor.id)]),
      "completion_mode": .string("finish-it"),
    ])
    let state = TaskOwnership(task)
    let request = try state.request(
      capability: "Review", outcome: "Measure results", acceptance: "Supply evidence")
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        request, actor: actor, binding: binding, basis: task, project: project))
    let mode = try state.changeMode(.collaborative, owner: "")
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mode, actor: actor, binding: binding, basis: task, project: project))
    let routes = try SupportRoutes.change(
      project: project, replacing: nil, capability: "Review", agents: [PreviewIDs.atlas],
      automatic: true)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        routes, actor: actor, binding: binding, basis: project, project: project))
  }

  func testGrantAndRemoveUseExactProjectAndAgent() async throws {
    let model = try await model()
    defer { model.disconnect() }
    let project = try XCTUnwrap(model.projects.first { $0.id == PreviewIDs.project })
    let agent = try XCTUnwrap(model.agents.first { $0.id == PreviewIDs.ember })
    let grant = try ProjectDelegation.mutation(project: project, agent: agent, revoke: false)
    XCTAssertEqual(
      try grant.arguments(), ["project", "delegate", PreviewIDs.project, "--input", "-"])
    XCTAssertEqual(
      grant.body, .object(["agent_id": .string(PreviewIDs.ember), "revoke": .bool(false)]))
    XCTAssertEqual(grant.revision, 3)
    let addition = try await model.perform(grant)
    let now = try XCTUnwrap(addition.result)
    XCTAssertEqual(now["epoch"], .integer(3))
    XCTAssertEqual(
      now["delegates"], .array([.string(PreviewIDs.atlas), .string(PreviewIDs.ember)]))
    XCTAssertThrowsError(try ProjectDelegation.mutation(project: now, agent: agent, revoke: false))
    do {
      _ = try await model.perform(grant)
      XCTFail("Stale project revision accepted")
    } catch let failure as CLIFailure { XCTAssertEqual(failure.code, "conflict") }
    let revoke = try ProjectDelegation.mutation(project: now, agent: agent, revoke: true)
    XCTAssertEqual(revoke.revision, 4)
    let removed = try await model.perform(revoke)
    XCTAssertEqual(removed.result?["delegates"], project["delegates"])
    XCTAssertEqual(
      model.resource(ReadQuery(.project, id: PreviewIDs.project)).value, removed.result)
  }

  func testRejectsInvalidDelegationAndUnprivilegedChanges() async throws {
    let model = try await model(founder: false)
    defer { model.disconnect() }
    let project = try XCTUnwrap(model.projects.first { $0.id == PreviewIDs.project })
    let agent = try XCTUnwrap(model.agents.first { $0.id == PreviewIDs.ember })
    for key in ["founder", "banned", "active"] {
      var invalid = try XCTUnwrap(agent.object)
      invalid[key] = .bool(key != "active")
      XCTAssertThrowsError(
        try ProjectDelegation.mutation(
          project: project, agent: .object(invalid), revoke: false))
    }
    var archived = try XCTUnwrap(project.object)
    archived["archived"] = .bool(true)
    XCTAssertThrowsError(
      try ProjectDelegation.mutation(
        project: .object(archived), agent: agent, revoke: false))
    let unauthorized = [
      try ProjectDelegation.mutation(
        project: project, agent: agent, revoke: false, role: .verifier),
      try ProjectDelegation.mutation(project: project, agent: agent, revoke: false),
      Mutation(
        .taskCreate,
        body: .object([
          "project_id": .string(PreviewIDs.project), "skip_verification": .bool(true),
        ])),
    ]
    for action in unauthorized {
      do {
        _ = try await model.perform(action)
        XCTFail("Required project authority")
      } catch let failure as CLIFailure { XCTAssertEqual(failure.code, "permission-denied") }
    }
  }

  func testVerificationOnlyGrantPreservesReadinessAndLegacyWireFormat() async throws {
    let model = try await model()
    defer { model.disconnect() }
    let project = try XCTUnwrap(model.projects.first { $0.id == PreviewIDs.project })
    let agent = try XCTUnwrap(model.agents.first { $0.id == PreviewIDs.ember })
    let grant = try ProjectDelegation.mutation(
      project: project, agent: agent, revoke: false, role: .verifier)
    let legacy = try ProjectDelegation.mutation(project: project, agent: agent, revoke: false)
    let direct = Mutation.cliCommand(
      arguments: ["project", "delegate", PreviewIDs.project], input: grant.body)
    XCTAssertTrue(VerificationFeatures.supported(by: "0.3.95"))
    XCTAssertTrue(VerificationFeatures.supported(by: "0.3.100"))
    for version in [nil, "0.3.94", "0.3.95-preview", "unknown"] {
      let supported = VerificationFeatures.supported(by: version)
      XCTAssertFalse(supported)
      XCTAssertNoThrow(try VerificationFeatures.validate(legacy, supported: supported))
      XCTAssertThrowsError(try VerificationFeatures.validate(grant, supported: supported))
      XCTAssertThrowsError(try VerificationFeatures.validate(direct, supported: supported))
      XCTAssertThrowsError(
        try VerificationFeatures.validate(
          Mutation(.taskCreate, body: .object(["skip_verification": .bool(false)])),
          supported: supported))
    }
    XCTAssertNil(legacy.body["verification_only"])
    XCTAssertEqual(grant.body["verification_only"], .bool(true))
    XCTAssertTrue(ProjectDelegation.Role.delegate.explanation.contains("invalidates"))
    XCTAssertTrue(ProjectDelegation.Role.verifier.explanation.contains("no authority"))
    XCTAssertEqual(
      ChatCommandPolicy.classifyMutation(legacy),
      .requiresConfirmation(ProjectDelegation.Role.delegate.explanation))
    for action in [grant, direct] {
      XCTAssertEqual(
        ChatCommandPolicy.classifyMutation(action),
        .requiresConfirmation(ProjectDelegation.Role.verifier.explanation))
    }
    let added = try await model.perform(grant)
    let updated = try XCTUnwrap(added.result)
    XCTAssertEqual(updated["verifiers"], .array([.string(PreviewIDs.ember)]))
    XCTAssertEqual(updated["delegates"], project["delegates"])
    XCTAssertEqual(updated["epoch"], project["epoch"])
    XCTAssertEqual(updated["revision"], .integer(4))
    XCTAssertThrowsError(
      try ProjectDelegation.mutation(project: updated, agent: agent, revoke: false, role: .verifier)
    )
    let revoke = try ProjectDelegation.mutation(
      project: updated, agent: agent, revoke: true, role: .verifier)
    var inactive = try XCTUnwrap(agent.object)
    inactive["active"] = .bool(false)
    XCTAssertEqual(
      try ProjectDelegation.mutation(
        project: updated, agent: .object(inactive), revoke: true, role: .verifier), revoke)
    XCTAssertThrowsError(
      try ProjectDelegation.mutation(
        project: project, agent: .object(inactive), revoke: false, role: .verifier))
    XCTAssertTrue(ProjectDelegation.Role.verifier.warning(revoke: true).contains("stops"))
    XCTAssertEqual(revoke.body["verification_only"], .bool(true))
    XCTAssertEqual(revoke.body["revoke"], .bool(true))
    let removed = try await model.perform(revoke)
    XCTAssertTrue(ProjectDelegation.Role.verifier.members(try XCTUnwrap(removed.result)).isEmpty)
    XCTAssertEqual(removed.result?["epoch"], project["epoch"])
    XCTAssertEqual(removed.result?["delegates"], project["delegates"])
  }

  func testBackupCanOnlyVerifyOtherAgentsResults() async throws {
    let model = try await model(founder: false)
    defer { model.disconnect() }
    let actor = try XCTUnwrap(model.actor)
    let binding = try XCTUnwrap(model.binding)
    var project = try XCTUnwrap(model.projects.first { $0.id == PreviewIDs.project }?.object)
    project["verifiers"] = .array([.string(actor.id)])
    var task: [String: JSONValue] = [
      "project_id": .string(PreviewIDs.project), "id": .string(PreviewIDs.task),
      "status": .string("completed"), "assignee_id": .string(PreviewIDs.atlas),
      "spec_generation": .integer(3), "result_generation": .integer(2), "revision": .integer(8),
    ]
    func decide(_ kind: String) throws {
      var input: [String: JSONValue] = [
        "kind": .string(kind), "spec_generation": .integer(3),
        "reason": .string("Evidence checked."),
      ]
      if kind == "verify" {
        input["result_generation"] = .integer(2)
        input["decision"] = .string("accept")
      }
      try HumanWritePolicy.check(
        Mutation(.taskChange, target: PreviewIDs.task, body: .object(input), revision: 8),
        actor: actor, binding: binding, basis: .object(task), project: .object(project))
    }
    XCTAssertNoThrow(try decide("verify"))
    XCTAssertThrowsError(try decide("approve"))
    task["assignee_id"] = .string(actor.id)
    XCTAssertThrowsError(try decide("verify"))
    task["assignee_id"] = .string(PreviewIDs.atlas)
    task["policy"] = .object(["required_actors": .array([.string(PreviewIDs.ember)])])
    XCTAssertThrowsError(try decide("verify"))
    task["policy"] = nil
    project["verifiers"] = nil
    XCTAssertThrowsError(try decide("verify"))
  }

  func testCreationOverridesAndRecurringDefaults() async throws {
    let create = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    draft.title = "Report progress"
    draft.project = PreviewIDs.project
    XCTAssertFalse(draft.effectiveSkipVerification)
    XCTAssertNil(try draft.mutation(for: create).body["skip_verification"])
    draft.repetitive = true
    XCTAssertTrue(draft.effectiveSkipVerification)
    let recurring = try draft.mutation(for: create)
    XCTAssertTrue(TaskVerificationPolicy.skips(recurring.body))
    draft.skipVerification = false
    XCTAssertFalse(draft.effectiveSkipVerification)
    XCTAssertEqual(try draft.mutation(for: create).body["skip_verification"], .bool(false))
    draft.repetitive = false
    draft.skipVerification = true
    XCTAssertTrue(draft.effectiveSkipVerification)
    let model = try await model()
    defer { model.disconnect() }
    let saved = try await model.perform(draft.mutation(for: create))
    let task = try XCTUnwrap(saved.result)
    XCTAssertTrue(TaskVerificationPolicy.skips(task))
    let change = try TaskVerificationPolicy.mutation(task: task, skip: false)
    XCTAssertEqual(change.body["kind"], .string("verification-policy"))
    XCTAssertEqual(change.body["skip_verification"], .bool(false))
    XCTAssertEqual(change.revision, 1)
    let updated = try await model.perform(change)
    XCTAssertEqual(updated.result?["spec_generation"], .integer(2))
    XCTAssertFalse(TaskVerificationPolicy.skips(try XCTUnwrap(updated.result)))
  }

  func testProtectedAndStartedTasksCannotSkipVerification() throws {
    let template: [String: JSONValue] = [
      "id": .string(PreviewIDs.task), "project_id": .string(PreviewIDs.project),
      "status": .string("todo"), "revision": .integer(4), "repetitive": .bool(true),
    ]
    XCTAssertTrue(TaskVerificationPolicy.editable(.object(template)))
    XCTAssertTrue(TaskVerificationPolicy.skips(.object(template)))
    for (key, value) in [
      ("project_id", JSONValue.string("project_foundation")),
      ("project_id", .string("project_adhoc")),
      ("support_for", .object(["task_id": .string(PreviewIDs.projectBrief)])),
      ("source", .object([:])), ("result_source", .object([:])), ("build_id", .string("build")),
      ("policy", .object(["required_actors": .array([.string(PreviewIDs.atlas)])])),
    ] {
      var task = template
      task[key] = value
      XCTAssertFalse(TaskVerificationPolicy.canSkip(.object(task)))
      XCTAssertFalse(TaskVerificationPolicy.skips(.object(task)))
      XCTAssertFalse(TaskVerificationPolicy.editable(.object(task)))
    }
    for (key, value) in [
      ("status", JSONValue.string("completed")), ("status", .string("done")),
      ("attempts", .integer(1)), ("result", .object([:])), ("active_run", .object([:])),
      ("result_generation", .integer(1)), ("archived_at", .integer(6)),
      ("last_run_id", .string("run")),
    ] {
      var task = template
      task[key] = value
      XCTAssertThrowsError(try TaskVerificationPolicy.mutation(task: .object(task), skip: false))
    }
    XCTAssertThrowsError(
      try Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object([
          "kind": .string("edit"), "skip_verification": .bool(true),
          "reason": .string("Bypass policy"),
        ]), revision: 3
      ).validate())
  }

  func testSupportTasksRequireVerificationWhileOrdinaryTasksStayConfigurable() async throws {
    let preview = PreviewCLI()
    let model = try await model()
    defer { model.disconnect() }

    let create = EditorRequest(.taskCreate)
    var ordinaryDraft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    ordinaryDraft.title = "Ordinary configurable task"
    ordinaryDraft.project = PreviewIDs.project
    let ordinaryProposal = try await model.perform(ordinaryDraft.mutation(for: create))
    let ordinary = try XCTUnwrap(ordinaryProposal.result)
    XCTAssertTrue(TaskVerificationPolicy.canSkip(ordinary))
    XCTAssertTrue(TaskVerificationPolicy.editable(ordinary))
    let ordinarySkip = try TaskVerificationPolicy.mutation(task: ordinary, skip: true)
    let toggledProposal = try await model.perform(ordinarySkip)
    let toggledOrdinary = try XCTUnwrap(toggledProposal.result)
    XCTAssertTrue(TaskVerificationPolicy.skips(toggledOrdinary))

    var parentDraft = EditorDraft(request: create, actorID: PreviewIDs.mira)
    parentDraft.title = "Parent finish-it task"
    parentDraft.description = "Deliver validated readings."
    parentDraft.criteria = "All support evidence accepted."
    parentDraft.project = PreviewIDs.project
    parentDraft.completionMode = .finishIt
    parentDraft.assignee = PreviewIDs.atlas
    let parent = try await preview.mutate(
      parentDraft.mutation(for: create), operationID: "gov.parent"
    ).data
    let requested = try await preview.mutate(
      TaskOwnership(parent).request(
        capability: "Calibration", outcome: "Measure drift", acceptance: "Report drift"),
      operationID: "gov.support"
    ).data
    let childID = try XCTUnwrap(TaskOwnership(requested).pending.first?["task_id"]?.string)
    let child = try await preview.query(ReadQuery(.task, id: childID)).data
    XCTAssertFalse(TaskVerificationPolicy.canSkip(child))
    XCTAssertFalse(TaskVerificationPolicy.skips(child))
    XCTAssertFalse(TaskVerificationPolicy.editable(child))
    XCTAssertThrowsError(try TaskVerificationPolicy.mutation(task: child, skip: true))
    XCTAssertThrowsError(try TaskVerificationPolicy.mutation(task: child, skip: false))

    let actor = try XCTUnwrap(model.actor)
    let binding = try XCTUnwrap(model.binding)
    let project = try await preview.query(ReadQuery(.project, id: PreviewIDs.project)).data
    for skip in [true, false] {
      let directPolicy = Mutation(
        .taskChange, target: childID,
        body: .object([
          "kind": .string("verification-policy"), "skip_verification": .bool(skip),
          "reason": .string("Attempt support verification change"),
        ]),
        revision: child["revision"]?.integer)
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          directPolicy, actor: actor, binding: binding, basis: child, project: project))
      do {
        _ = try await preview.mutate(directPolicy, operationID: "gov.reject.\(skip)")
        XCTFail("PreviewCLI must reject verification-policy mutations on support tasks.")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "permission-denied")
      }
    }
    let afterReject = try await preview.query(ReadQuery(.task, id: childID)).data
    XCTAssertEqual(afterReject["revision"], child["revision"])
    XCTAssertEqual(afterReject["skip_verification"], .bool(false))
  }
}
