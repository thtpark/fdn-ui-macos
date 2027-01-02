import Foundation
import XCTest

@testable import FoundationCore

private actor DiagnosticLostResponseCLI: AgentCLI {
  let preview = PreviewCLI()
  var lose = true
  private(set) var ids: [String] = []
  private let supportsRecovery: Bool

  init(supportsRecovery: Bool = true) {
    self.supportsRecovery = supportsRecovery
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    let response = try await preview.query(query)
    guard query.kind == .help, !supportsRecovery else { return response }
    var help = response.data.object ?? [:]
    help["commands"] = .array((help["commands"]?.array ?? []).filter { $0.string != "agent recover-work" })
    return CLIResponse(data: .object(help), operationID: nil, warnings: [])
  }
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    ids.append(operationID)
    let result = try await preview.mutate(mutation, operationID: operationID)
    if lose {
      lose = false
      throw CLIFailure(code: "unavailable", message: "Fixture lost the accepted control response.")
    }
    return result
  }
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }
  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }
  func close() async { await preview.close() }
}

@MainActor
final class AgentDiagnosticsModelTests: XCTestCase {
  private func fixture(client: (any AgentCLI)? = nil) -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AgentDiagnosticsModel-\(UUID().uuidString)")
    let model = AppModel(
      preview: true, settings: .init(executable: "/fixture/agent-cli"),
      privateStore: PrivateStore(root: root), client: client)
    model.setVisible(true)
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    return model
  }

  func testSavedPerAgentDiagnosticsSurviveDisconnectAndOfflineReopenWithoutControlAuthority()
    async throws
  {
    let model = fixture()
    await model.connect()
    await model.load(ReadQuery(.diagnostics, id: PreviewIDs.atlas))
    let saved = try XCTUnwrap(model.cachedDiagnostics(PreviewIDs.atlas))
    XCTAssertTrue(
      model.proposals.isEmpty,
      "Reading diagnostics must not submit a control or read acknowledgement.")
    model.openAgentDiagnostics(PreviewIDs.atlas)
    XCTAssertEqual(model.section, .diagnostics)
    model.disconnect()
    XCTAssertEqual(model.selectedDiagnosticsAgentID, PreviewIDs.atlas)
    XCTAssertEqual(model.cachedDiagnostics(PreviewIDs.atlas), saved)
    XCTAssertFalse(model.founderAgentControlsAvailable)
    let reopened = AppModel(
      preview: true, settings: model.settings, privateStore: model.privateStore)
    await reopened.loadDiagnosticCache()
    XCTAssertEqual(reopened.cachedDiagnostics(PreviewIDs.atlas), saved)
    XCTAssertFalse(reopened.founderAgentControlsAvailable)
    reopened.settings = .init(executable: "/other/agent-cli")
    XCTAssertNil(reopened.cachedDiagnostics(PreviewIDs.atlas))
  }

  func testUncertainResetCannotBeReplacedAndExactReplayKeepsTheSameOperationInAIMode() async throws
  {
    let client = DiagnosticLostResponseCLI()
    let model = fixture(client: client)
    await model.connect()
    _ = try await client.preview.mutate(
      Mutation(
        .mode, target: PreviewIDs.mira,
        body: .object(["mode": .string("ai"), "reason": .string("Fixture Founder mode")]),
        revision: 1),
      operationID: "fixture-founder-ai")
    await model.load(ReadQuery(.status))
    let reset = Mutation(
      .runtimeReset, target: PreviewIDs.atlas,
      body: .object(["reason": .string("Reset the retained runtime")]))
    do {
      _ = try await model.perform(reset)
      XCTFail("Expected an uncertain original submission")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let original = try XCTUnwrap(model.unresolved.first)
    do {
      _ = try await model.perform(
        Mutation(
          .runtimeReset, target: PreviewIDs.atlas,
          body: .object(["reason": .string("A different reason")])))
      XCTFail("A new reason must not replace an uncertain reset")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    try await model.replay(original)
    let ids = await client.ids
    XCTAssertEqual(ids, [original.id, original.id])
    XCTAssertTrue(model.unresolved.isEmpty)
    let accepted = try XCTUnwrap(model.diagnosticActions(PreviewIDs.atlas).first)
    let operation = try AgentControlOperation(try XCTUnwrap(model.diagnosticOperation(accepted)))
    XCTAssertEqual(operation.state, "queued")
    XCTAssertEqual(model.actor?.mode, "ai")
    model.disconnect()
    XCTAssertEqual(model.diagnosticActions(PreviewIDs.atlas).first?.id, accepted.id)
  }

  func testRecoverAgentReplaysOnlyTheExactProposalAndTracksTheSelectedAction() async throws {
    let client = DiagnosticLostResponseCLI()
    let model = fixture(client: client)
    await model.connect()
    XCTAssertTrue(model.supportsAgentRecovery)
    let request = Mutation.recoverAgent(PreviewIDs.atlas)
    do {
      _ = try await model.perform(request)
      XCTFail("The initial response was lost")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    let original = try XCTUnwrap(model.unresolved.first)
    XCTAssertTrue(model.recoveryPending(for: PreviewIDs.atlas))
    XCTAssertFalse(model.recoveryPending(for: PreviewIDs.ember))
    try await model.replay(original)
    let accepted = try XCTUnwrap(model.diagnosticActions(PreviewIDs.atlas).first)
    let receipt = try AgentControlOperation(try XCTUnwrap(model.diagnosticOperation(accepted)))
    XCTAssertEqual(receipt.kind, "work-recovery")
    XCTAssertEqual(receipt.state, "queued")
    XCTAssertFalse(receipt.terminal)
    XCTAssertTrue(model.recoveryPending(for: PreviewIDs.atlas))
    do {
      _ = try await model.perform(request)
      XCTFail("A pending recovery cannot be replaced")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    let ids = await client.ids
    XCTAssertEqual(ids, [original.id, original.id])
  }

  func testOldCLIDoesNotFallBackToResetOrRestart() async throws {
    let client = DiagnosticLostResponseCLI(supportsRecovery: false)
    let model = fixture(client: client)
    await model.connect()
    XCTAssertTrue(model.connected)
    XCTAssertFalse(model.supportsAgentRecovery)
    do {
      _ = try await model.perform(.recoverAgent(PreviewIDs.atlas))
      XCTFail("Recovery needs an explicit capability")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "prerequisite") }
    let ids = await client.ids
    XCTAssertTrue(ids.isEmpty)
    XCTAssertTrue(model.proposals.isEmpty)
  }

  func testDiagnosticsRouteAndBackKeepTheOriginalAgentSelection() async throws {
    let model = fixture()
    await model.connect()
    model.section = .agents
    model.selectedAgentID = PreviewIDs.atlas
    model.openAgentDiagnostics(PreviewIDs.atlas)
    XCTAssertEqual(model.selectedDiagnosticsAgentID, PreviewIDs.atlas)
    model.goBack()
    XCTAssertEqual(model.section, .agents)
    XCTAssertEqual(model.selectedAgentID, PreviewIDs.atlas)
  }
}
