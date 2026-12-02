import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class CreditUsageTests: XCTestCase {
  func testTeamReadableUsageAndFounderOnlyDateRangeQueryAndReset() async throws {
    let preview = PreviewCLI(founder: true)
    let atlas = try await preview.query(ReadQuery(.agent, id: PreviewIDs.atlas)).data
    XCTAssertEqual(CreditUsageFormatting.compactSummary(from: atlas), "1.5 credits · 1 run")

    let usageRaw = try await preview.query(ReadQuery(.usage, id: PreviewIDs.atlas)).data
    let usage = try AgentCreditUsageRecord(usageRaw, expectedAgentID: PreviewIDs.atlas)
    XCTAssertEqual(usage.totals.credits, "1.5")
    XCTAssertEqual(usage.revision, 1)

    let now = Int64(Date().timeIntervalSince1970)
    let query = ReadQuery(.usageQuery, start: String(now - 86_400), end: String(now + 60))
    XCTAssertEqual(
      try query.arguments(),
      [
        "agent", "usage-query", "--start", String(now - 86_400), "--end", String(now + 60),
        "--limit", "50",
      ])
    let rangeRaw = try await preview.query(query).data
    let range = try UsageQueryResultRecord(rangeRaw)
    XCTAssertEqual(range.totals.credits, "1.7")
    XCTAssertEqual(range.byAgent.count, 2)
    XCTAssertEqual(range.events.count, 2)

    let founder = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)

    let request = EditorRequest(.usageReset, target: PreviewIDs.atlas, basis: usageRaw)
    XCTAssertEqual(request.reviewedRevision, 1)
    var draft = EditorDraft(request: request, actorID: founder.id)
    draft.reason = "Reset counter for new sprint"
    let mutation = try draft.mutation(for: request)
    XCTAssertEqual(mutation.kind, .usageReset)
    XCTAssertEqual(mutation.revision, 1)
    XCTAssertEqual(
      try mutation.arguments(), ["agent", "usage-reset", PreviewIDs.atlas, "--input", "-"])
    XCTAssertNoThrow(
      try HumanWritePolicy.check(mutation, actor: founder, binding: binding, basis: usageRaw))

    // Non-Founder cannot submit usageReset even for self.
    var nonFounderObj = try XCTUnwrap(founder.raw.object)
    nonFounderObj["founder"] = .bool(false)
    let nonFounderActor = try AgentSnapshot(.object(nonFounderObj))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        mutation, actor: nonFounderActor, binding: binding, basis: usageRaw))

    // Founder executes reset; active counter becomes 0 while date-range query still retains 1.7 credits.
    let resetResp = try await preview.mutate(mutation, operationID: "op-reset-atlas-1")
    let afterReset = try AgentCreditUsageRecord(
      resetResp.data, expectedAgentID: PreviewIDs.atlas)
    XCTAssertEqual(afterReset.totals.credits, "0")
    XCTAssertEqual(afterReset.revision, 2)
    XCTAssertEqual(afterReset.resetReason, "Reset counter for new sprint")

    let historicalAfterReset = try UsageQueryResultRecord(try await preview.query(query).data)
    XCTAssertEqual(historicalAfterReset.totals.credits, "1.7")
    XCTAssertEqual(historicalAfterReset.events.count, 2)

    // Non-Founder PreviewCLI rejects date-range queries and resets.
    let nonFounderPreview = PreviewCLI(founder: false)
    do {
      _ = try await nonFounderPreview.query(query)
      XCTFail("Expected non-Founder usageQuery to be denied")
    } catch let fault as CLIFailure {
      XCTAssertEqual(fault.code, "permission-denied")
    }
    do {
      _ = try await nonFounderPreview.mutate(mutation, operationID: "op-denied")
      XCTFail("Expected non-Founder usageReset to be denied")
    } catch let fault as CLIFailure {
      XCTAssertEqual(fault.code, "permission-denied")
    }
  }
}
