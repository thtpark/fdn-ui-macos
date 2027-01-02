import Foundation
import XCTest

@testable import FoundationCore

final class ControllerReliabilityTests: XCTestCase {
  private func diagnostic(_ overrides: [String: JSONValue] = [:]) throws -> AgentDiagnosticsRecord {
    // The worker clock is deliberately ahead of server time. Its latest heartbeat and poll
    // must never replace the last useful action or manufacture elapsed time.
    let fields: [String: JSONValue] = [
      "agent_id": .string(PreviewIDs.atlas), "name": .string("Worker"), "mode": .string("ai"),
      "state": .string("blocked"), "reason": .string("controller-stalled"), "stale": .bool(false),
      "last_seen": .integer(990), "observed_at": .integer(1_000), "pending_replies": .integer(0),
      "next_action": .string(
        "5 failed attempts without progress (transient, threshold 4). Check delivery of the original report."
      ),
      "health": .object([
        "version": .integer(1), "phase": .string("applying"), "authentication": .string("ready"),
        "observed_at": .integer(11_000), "pending_reports": .integer(1), "problems": .array([]),
        "last_progress_at": .integer(10_999), "last_action_at": .integer(10_012),
        "blocker": .string("controller-error"), "journal_id": .string("private-evidence"),
      ]),
      "incident": .object([
        "state": .string("active"), "kind": .string("controller-stalled"), "since": .integer(891),
      ]),
    ]
    let value = JSONValue.object(fields.merging(overrides) { _, newest in newest })
    try ReadQuery(.diagnostics, id: PreviewIDs.atlas).validate(value)
    return try AgentDiagnosticsRecord(value, agentID: PreviewIDs.atlas)
  }

  func testServerDiagnosisKeepsAttemptGuidanceAndClocksSeparate() throws {
    for state in ["blocked", "unknown"] {
      let record = try diagnostic(["state": .string(state)])
      let notice = try XCTUnwrap(ControllerNotice(record, saved: false))
      XCTAssertEqual(notice.title, "Controller stall reported")
      XCTAssertEqual(notice.incidentSince, 891)
      XCTAssertEqual(notice.lastActionAt, 10_012)
      XCTAssertEqual(
        notice.nextAction,
        "5 failed attempts without progress (transient, threshold 4). Check delivery of the original report."
      )
      XCTAssertFalse(String(describing: notice).contains("private-evidence"))
    }
  }

  func testSavedStaleAndManualDiagnosesNeverPresentLiveInstructions() throws {
    let live = try diagnostic()
    let stored = try JSONDecoder().decode(
      AgentDiagnosticsRecord.self, from: JSONEncoder().encode(live))
    let saved = try XCTUnwrap(ControllerNotice(stored, saved: true))
    XCTAssertNil(saved.nextAction)
    let stale = try diagnostic(["stale": .bool(true)])
    XCTAssertEqual(saved, ControllerNotice(stale, saved: false))
    let manual = try diagnostic(["mode": .string("manual")])
    let paused = try XCTUnwrap(ControllerNotice(manual, saved: false))
    XCTAssertNil(paused.nextAction)
    XCTAssertNotEqual(paused.detail, saved.detail)
    for state in ["healthy", "offline", "queued", "working"] {
      XCTAssertNil(ControllerNotice(try diagnostic(["state": .string(state)]), saved: false))
    }
  }

  func testExistingServersAndNewReasonsPreserveTheirOwnMeaning() throws {
    for reason in [
      "controller-error", "provider-reply-invalid", "invocation-uncertain",
      "report-pending", "unreconciled-claim", "phase-deadline-exceeded", "work-progress-stale",
    ] {
      let record = try diagnostic([
        "health": .null, "reason": .string(reason), "next_action": .string(""),
      ])
      let notice = try XCTUnwrap(ControllerNotice(record, saved: false))
      XCTAssertNil(notice.incidentSince)
      XCTAssertNil(notice.lastActionAt)
      XCTAssertNil(notice.nextAction)
      XCTAssertFalse(notice.detail.isEmpty)
      XCTAssertNotEqual(notice.title, "Controller stall reported")
    }
    for reason in ["authentication-required", "health-stale", "session-fence", "future-reason"] {
      XCTAssertNil(ControllerNotice(try diagnostic(["reason": .string(reason)]), saved: false))
    }
    let resolved = try diagnostic([
      "incident": .object([
        "state": .string("resolved"), "kind": .string("controller-stalled"), "since": .integer(1),
      ])
    ])
    XCTAssertNil(ControllerNotice(resolved, saved: false)?.incidentSince)
  }

  func testRetryFenceIsScopedToAPausedTaskAndClearsOnNewEvidence() {
    var fields: [String: JSONValue] = [
      "status": .string("paused"), "unsafe_retry": .bool(true),
      "waiting": .object(["kind": .string("retry"), "reason": .string("private-evidence")]),
    ]
    func notice(_ changes: [String: JSONValue] = [:]) -> TaskRetryNotice? {
      TaskRetryNotice(.object(fields.merging(changes) { _, newest in newest }))
    }
    XCTAssertEqual(notice(), .review)
    XCTAssertEqual(notice(["waiting": .null]), .review)
    XCTAssertEqual(notice(["unsafe_retry": .bool(false)]), .waiting)
    XCTAssertEqual(notice(["active_run": .object(["kind": .string("recovery")])]), .inspecting)
    XCTAssertNil(notice(["active_run": .object(["kind": .string("execution")])]))
    XCTAssertNil(notice(["waiting": .object(["kind": .string("clarification")])]))
    XCTAssertNil(notice(["waiting": .object([:])]))
    XCTAssertNil(notice(["repetitive": .bool(true)]))
    XCTAssertNil(notice(["retry_approval": .object([:])]))
    XCTAssertNil(notice(["archived_at": .integer(890)]))
    XCTAssertNil(notice(["status": .string("done")]))
    fields.removeValue(forKey: "unsafe_retry")
    XCTAssertEqual(notice(), .waiting)
    XCTAssertNil(notice(["waiting": .null]))
  }
}
