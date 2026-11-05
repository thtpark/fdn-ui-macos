import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ProviderPreferenceTests: XCTestCase {
  func testFounderAgentDefaultsUseTheirOwnRevisionAndExactCommand() async throws {
    let preview = PreviewCLI()
    let agent = try await preview.query(ReadQuery(.agent, id: PreviewIDs.atlas)).data
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let request = EditorRequest(.preferences, target: PreviewIDs.atlas, basis: agent)
    XCTAssertEqual(request.reviewedRevision, 1)
    var draft = EditorDraft(request: request, actorID: actor.id)
    XCTAssertEqual(draft.provider, "")
    draft.selectProvider("copilot")
    draft.model = "preferred-model"
    draft.reason = "Use this model by default for new sessions."
    let mutation = try draft.mutation(for: request)
    XCTAssertEqual(mutation.kind, .agentPreferences)
    XCTAssertEqual(mutation.revision, 1)
    XCTAssertEqual(
      try mutation.arguments(), ["agent", "preferences", PreviewIDs.atlas, "--input", "-"])
    XCTAssertTrue(mutation.exactReplaySupported)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(mutation, actor: actor, binding: binding, basis: agent))
    let saved = try await preview.mutate(mutation, operationID: "agent-preferences-fixture")
    XCTAssertEqual(saved.data["model"]?.string, "preferred-model")
    XCTAssertEqual(saved.data["revision"]?.integer, 2)
    let current = try await preview.query(ReadQuery(.agent, id: PreviewIDs.atlas)).data
    XCTAssertEqual(current["mode"], agent["mode"])
    XCTAssertEqual(current["revision"], agent["revision"])
    XCTAssertEqual(current["preferences"]?["model"]?.string, "preferred-model")
    XCTAssertThrowsError(
      try HumanWritePolicy.check(mutation, actor: actor, binding: binding, basis: current))
    var nonFounder = try XCTUnwrap(actor.raw.object)
    nonFounder["founder"] = .bool(false)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mutation, actor: AgentSnapshot(.object(nonFounder)), binding: binding, basis: agent))
    draft.selectProvider("codex")
    XCTAssertEqual(draft.model, "", "Changing provider must not retain an incompatible model.")
  }

  func testTaskModelPreferenceAllowsCurrentProjectDelegatesButNotOtherAgents() async throws {
    let preview = PreviewCLI()
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let data = try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data
    var raw = try XCTUnwrap(data.object)
    raw["founder"] = .bool(false)
    let actor = try AgentSnapshot(.object(raw))
    var project: [String: JSONValue] = [
      "id": .string(PreviewIDs.project), "delegates": .array([.string(actor.id)]),
    ]
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: actor.id)
    draft.title = "Inspect the dependency report"
    draft.project = PreviewIDs.project
    draft.selectProvider("copilot")
    draft.model = "task-model"
    let mutation = try draft.mutation(for: request)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        mutation, actor: actor, binding: binding, project: .object(project)))
    project["delegates"] = .array([])
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mutation, actor: actor, binding: binding, project: .object(project)))
  }

  func testTaskCreationCanInheritOrSpecifyAPreferredProviderModel() throws {
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.title = "Inspect the release checks"
    draft.project = PreviewIDs.project
    let inherited = try draft.mutation(for: request)
    XCTAssertNil(inherited.body["provider"])
    XCTAssertNil(inherited.body["model"])
    draft.selectProvider("copilot")
    draft.model = "task-model"
    let preferred = try draft.mutation(for: request)
    XCTAssertEqual(preferred.body["provider"]?.string, "copilot")
    XCTAssertEqual(preferred.body["model"]?.string, "task-model")
    draft.selectProvider("")
    draft.model = "unbound-model"
    XCTAssertThrowsError(try draft.mutation(for: request))
  }
}
