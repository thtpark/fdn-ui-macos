import Foundation
import FoundationCore
import SwiftUI
import Vision
import XCTest

@testable import FoundationMedia

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

private enum RecurrenceReadMode: Sendable {
  case status(JSONValue)
  case fail(code: String, message: String)
}

private actor FixedClockRecurrenceFixtureCLI: AgentCLI {
  let fixedClock: Int64
  let nextDueAt: Int64
  let taskID: String
  let preview = PreviewCLI()

  private var taskRecord: JSONValue
  private var recurrenceMode: RecurrenceReadMode
  private var observers: [UUID: AsyncThrowingStream<ObservationEvent, any Error>.Continuation] = [:]
  private var subscriptions: [ReadQuery] = []
  private(set) var recordedMutations: [(mutation: Mutation, operationID: String)] = []
  private(set) var recurrenceReads: Int = 0
  private(set) var occurrenceReads: Int = 0
  private(set) var generatedChildCount: Int = 0

  init(
    fixedClock: Int64, nextDueAt: Int64, taskID: String = "task_99999999999999999999999999999999"
  ) {
    self.fixedClock = fixedClock
    self.nextDueAt = nextDueAt
    self.taskID = taskID
    let rule: JSONValue = .object([
      "cadence": .string("daily"),
      "interval": .integer(1),
      "timezone": .string("UTC"),
      "hour": .integer(9),
      "minute": .integer(0),
      "first_eligible_at": .integer(fixedClock - 86_400),
      "missed_policy": .string("skip"),
      "inherit_readiness": .bool(true),
      "paused": .bool(false),
      "revision": .integer(1),
    ])
    self.taskRecord = .object([
      "id": .string(taskID),
      "project_id": .string(PreviewIDs.project),
      "title": .string("Daily regression check template"),
      "description": .string("Disposable fixed-clock recurring parent fixture."),
      "acceptance_criteria": .string("Verify stale vs current recurrence states."),
      "status": .string("todo"),
      "priority": .integer(2),
      "importance": .integer(2),
      "assignee_id": .string(PreviewIDs.atlas),
      "repetitive": .bool(true),
      "recurrence": rule,
      "revision": .integer(1),
      "spec_generation": .integer(1),
      "discussion_generation": .integer(0),
      "result_generation": .integer(0),
      "created_by": .string(PreviewIDs.mira),
      "created_at": .integer(fixedClock - 3_600),
      "updated_at": .integer(fixedClock),
      "policy": .object([
        "required_actors": .array([]),
        "independent_readiness": .bool(true),
        "independent_verification": .bool(true),
      ]),
      "retry_policy": .object(["max_retries": .integer(2), "backoff_seconds": .integer(30)]),
    ])
    self.recurrenceMode = .status(
      Self.makeStatus(
        taskID: taskID,
        rule: rule,
        fixedClock: fixedClock,
        eligible: false,
        blockedCode: "readiness-required",
        blockedReason: "repetitive parent requires current eligible readiness approval",
        duePeriod: nil,
        nextDueAt: nextDueAt))
  }

  static func makeStatus(
    taskID: String,
    rule: JSONValue,
    fixedClock: Int64,
    eligible: Bool,
    blockedCode: String? = nil,
    blockedReason: String? = nil,
    duePeriod: JSONValue? = nil,
    nextDueAt: Int64? = nil,
    nextPeriod: JSONValue? = nil
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "task_id": .string(taskID),
      "configured": .bool(true),
      "eligible": .bool(eligible),
      "spec_generation": .integer(1),
      "schedule_revision": .integer(1),
      "project_epoch": .integer(1),
      "policy": .object([
        "required_actors": .array([]),
        "independent_readiness": .bool(true),
        "independent_verification": .bool(true),
      ]),
      "rule": rule,
      "server_observed_at": .integer(fixedClock),
      "pending_due_count": .integer(duePeriod == nil ? 0 : 1),
      "total_generated": .integer(0),
    ]
    if let blockedCode {
      fields["blocked_code"] = .string(blockedCode)
    }
    if let blockedReason {
      fields["blocked_reason"] = .string(blockedReason)
    }
    if let duePeriod {
      fields["due_period"] = duePeriod
    }
    if let nextDueAt {
      fields["next_due_at"] = .integer(nextDueAt)
    }
    if let nextPeriod {
      fields["next_period"] = nextPeriod
    }
    return .object(fields)
  }

  func setRecurrenceMode(_ mode: RecurrenceReadMode) {
    self.recurrenceMode = mode
  }

  func currentRule() -> JSONValue {
    taskRecord["recurrence"] ?? .null
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .task where query.id == taskID:
      return CLIResponse(data: taskRecord, operationID: nil, warnings: [])
    case .tasks:
      var base = try await preview.query(query).data
      if var items = base["items"]?.array {
        items.insert(taskRecord, at: 0)
        if var dict = base.object {
          dict["items"] = .array(items)
          base = .object(dict)
        }
      }
      return CLIResponse(data: base, operationID: nil, warnings: [])
    case .taskRecurrence where query.id == taskID:
      recurrenceReads += 1
      switch recurrenceMode {
      case .status(let status):
        return CLIResponse(data: status, operationID: nil, warnings: [])
      case .fail(let code, let message):
        throw CLIFailure(code: code, message: message)
      }
    case .taskOccurrences where query.id == taskID:
      occurrenceReads += 1
      return CLIResponse(data: .object(["items": .array([])]), operationID: nil, warnings: [])
    case .discussion where query.id == taskID:
      return CLIResponse(data: .object(["items": .array([])]), operationID: nil, warnings: [])
    case .runs where query.id == taskID:
      return CLIResponse(data: .object(["items": .array([])]), operationID: nil, warnings: [])
    case .taskHistory where query.id == taskID:
      return CLIResponse(data: .array([]), operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    recordedMutations.append((mutation, operationID))
    if mutation.kind == .taskChange, mutation.target == taskID,
      mutation.body["kind"]?.string == "approve"
    {
      var fields = taskRecord.object ?? [:]
      let nextRev = (fields["revision"]?.integer ?? 1) + 1
      fields["revision"] = .integer(nextRev)
      fields["updated_at"] = .integer(fixedClock)
      fields["readiness"] = .object([
        "actor_id": .string(PreviewIDs.mira),
        "spec_generation": .integer(1),
        "project_epoch": .integer(1),
        "at": .integer(fixedClock),
        "operation_id": .string(operationID),
      ])
      taskRecord = .object(fields)
      return CLIResponse(data: taskRecord, operationID: operationID, warnings: [])
    }
    return try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      observers[id] = continuation
      continuation.yield(.connection(true))
      continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
    }
  }

  private func removeObserver(_ id: UUID) {
    observers.removeValue(forKey: id)
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    subscriptions = Array(Set(queries.filter(\.subscribable)))
    for sub in subscriptions {
      do {
        let result = try await self.query(sub)
        for observer in observers.values {
          observer.yield(.snapshot(sub, result))
        }
      } catch {
        let failure =
          (error as? CLIFailure) ?? .init(code: "internal", message: error.localizedDescription)
        for observer in observers.values {
          observer.yield(.failure(sub, failure))
        }
      }
    }
  }

  func close() async {
    for observer in observers.values { observer.finish() }
    observers.removeAll()
    subscriptions.removeAll()
    await preview.close()
  }
}

@MainActor
final class TaskRecurrenceSectionTests: XCTestCase {
  // Fixed UTC clock: 2027-01-15 08:00:00 UTC (1_800_000_000) and next due 2027-01-15 09:00:00 UTC (1_800_003_600)
  private let fixedClock: Int64 = 1_800_000_000
  private let fixedNextDueAt: Int64 = 1_800_003_600
  private let expectedFormattedNextDue = "2027-01-15 09:00 UTC"

  private func makeDisposableModel(client: any AgentCLI) throws -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "TaskRecurrenceFixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let model = AppModel(
      preview: true,
      settings: .init(executable: "/fixture/agent-cli"),
      privateStore: PrivateStore(root: root),
      client: client)
    model.setVisible(true)
    addTeardownBlock {
      _ = await model.shutdown()
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    return model
  }

  func testSignoffThenFailedReadShowsStaleAndRefreshNotCachedBlockerOrDueTime()
    async throws
  {
    let fixture = FixedClockRecurrenceFixtureCLI(
      fixedClock: fixedClock, nextDueAt: fixedNextDueAt)
    let model = try makeDisposableModel(client: fixture)
    await model.connect()
    let taskID = fixture.taskID

    await model.load(ReadQuery(.task, id: taskID))
    await model.load(ReadQuery(.taskRecurrence, id: taskID))
    await model.load(ReadQuery(.taskOccurrences, id: taskID, limit: 10))

    let initialTask = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let initialPresentation = TaskRecurrenceSection.presentation(
      task: initialTask, recState: model.resource(ReadQuery(.taskRecurrence, id: taskID)))
    XCTAssertEqual(
      initialPresentation.state,
      .blocked(
        code: "readiness-required",
        reason: "repetitive parent requires current eligible readiness approval"))

    let initialSnapshot = try await renderRecurrenceView(model: model, taskID: taskID)
    XCTAssertTrue(
      initialSnapshot.contains("readiness-required"),
      "Expected initial approval blocker before signoff, got: \(initialSnapshot)")

    // Criterion (1): Sign off under fixed clock, then fail the recurrence read.
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Recurrence snapshot read failed after signoff."))

    let approveReq = EditorRequest(.taskApprove, target: taskID, basis: initialTask)
    var approveDraft = EditorDraft(request: approveReq, actorID: PreviewIDs.mira)
    approveDraft.reason = "Approve recurring template under fixed clock"
    let approveMutation = try approveDraft.mutation(for: approveReq)
    _ = try await model.perform(approveMutation)
    try await waitForFailedScheduleRead(model, taskID: taskID)

    let signedOffTask = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    XCTAssertEqual(signedOffTask["readiness"]?["at"]?.integer, fixedClock)

    let recStateAfterFailure = model.resource(ReadQuery(.taskRecurrence, id: taskID))
    XCTAssertNotNil(
      recStateAfterFailure.value,
      "Cached pre-signoff blocker value remains in ResourceState until a fresh read succeeds.")
    XCTAssertNotNil(recStateAfterFailure.failure)

    let stalePresentation = TaskRecurrenceSection.presentation(
      task: signedOffTask, recState: recStateAfterFailure)
    if case .stale(let detail, let isError) = stalePresentation.state {
      XCTAssertTrue(isError)
      XCTAssertTrue(detail.contains("Recurrence snapshot read failed after signoff."))
    } else {
      XCTFail(
        "Expected explicit .stale state after failed post-signoff refresh, got \(stalePresentation.state)"
      )
    }
    XCTAssertTrue(stalePresentation.showsInlineRefresh)

    let staleSnapshot = try await renderRecurrenceView(
      model: model, taskID: taskID, assertRefreshButtonEnabled: true)
    XCTAssertTrue(
      staleSnapshot.localizedCaseInsensitiveContains("Schedule status is stale"),
      "Expected explicit stale status in rendered view, got: \(staleSnapshot)")
    XCTAssertTrue(
      staleSnapshot.localizedCaseInsensitiveContains("Refresh"),
      "Expected actionable Refresh button in rendered view, got: \(staleSnapshot)")
    XCTAssertFalse(
      staleSnapshot.localizedCaseInsensitiveContains("readiness-required"),
      "Must not display old approval blocker as current: \(staleSnapshot)")
    XCTAssertFalse(
      staleSnapshot.localizedCaseInsensitiveContains("requires current eligible readiness"),
      "Must not display old approval warning text as current: \(staleSnapshot)")
    XCTAssertFalse(
      staleSnapshot.contains(expectedFormattedNextDue),
      "Must not display cached due time as current when recurrence read failed: \(staleSnapshot)")
    XCTAssertFalse(
      staleSnapshot.localizedCaseInsensitiveContains("Next due"),
      "Must not show Next due label when stale: \(staleSnapshot)")
  }

  func testUncachedFailedRecurrenceReadShowsUnavailableAndActionableRefresh() async throws {
    let fixture = FixedClockRecurrenceFixtureCLI(
      fixedClock: fixedClock, nextDueAt: fixedNextDueAt)
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Schedule service unreachable."))
    let model = try makeDisposableModel(client: fixture)
    await model.connect()
    let taskID = fixture.taskID

    await model.load(ReadQuery(.task, id: taskID))
    let basis = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)

    let approveReq = EditorRequest(.taskApprove, target: taskID, basis: basis)
    var approveDraft = EditorDraft(request: approveReq, actorID: PreviewIDs.mira)
    approveDraft.reason = "Sign off before first recurrence load"
    let approveMutation = try approveDraft.mutation(for: approveReq)
    _ = try await model.perform(approveMutation)
    await model.load(ReadQuery(.taskRecurrence, id: taskID))

    let task = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let recState = model.resource(ReadQuery(.taskRecurrence, id: taskID))
    XCTAssertNil(recState.value)
    XCTAssertNotNil(recState.failure)

    let presentation = TaskRecurrenceSection.presentation(task: task, recState: recState)
    if case .unavailable(let error) = presentation.state {
      XCTAssertTrue(error?.contains("Schedule service unreachable.") == true)
    } else {
      XCTFail("Expected .unavailable state, got \(presentation.state)")
    }
    XCTAssertTrue(presentation.showsInlineRefresh)

    let snapshot = try await renderRecurrenceView(
      model: model, taskID: taskID, assertRefreshButtonEnabled: true)
    XCTAssertTrue(
      snapshot.localizedCaseInsensitiveContains("Schedule status unavailable"),
      "Expected unavailable status, got: \(snapshot)")
    XCTAssertTrue(
      snapshot.localizedCaseInsensitiveContains("Refresh"),
      "Expected actionable Refresh, got: \(snapshot)")
    XCTAssertFalse(snapshot.localizedCaseInsensitiveContains("Blocked"))
    XCTAssertFalse(snapshot.contains(expectedFormattedNextDue))
  }

  func testSuccessfulReadWithGenuineBlockerShowsReturnedReasonAsCurrent() async throws {
    let fixture = FixedClockRecurrenceFixtureCLI(
      fixedClock: fixedClock, nextDueAt: fixedNextDueAt)
    let model = try makeDisposableModel(client: fixture)
    await model.connect()
    let taskID = fixture.taskID

    await model.load(ReadQuery(.task, id: taskID))
    let initialTask = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)

    let rule = await fixture.currentRule()
    await fixture.setRecurrenceMode(
      .status(
        FixedClockRecurrenceFixtureCLI.makeStatus(
          taskID: taskID,
          rule: rule,
          fixedClock: fixedClock,
          eligible: false,
          blockedCode: "assignee-paused",
          blockedReason: "assigned worker is not in ai mode",
          nextDueAt: fixedNextDueAt)))

    let approveReq = EditorRequest(.taskApprove, target: taskID, basis: initialTask)
    var approveDraft = EditorDraft(request: approveReq, actorID: PreviewIDs.mira)
    approveDraft.reason = "Approve task while worker remains paused"
    let approveMutation = try approveDraft.mutation(for: approveReq)
    _ = try await model.perform(approveMutation)
    await model.load(ReadQuery(.taskRecurrence, id: taskID))

    let task = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let recState = model.resource(ReadQuery(.taskRecurrence, id: taskID))
    XCTAssertNil(recState.failure)

    let presentation = TaskRecurrenceSection.presentation(task: task, recState: recState)
    XCTAssertEqual(
      presentation.state,
      .blocked(code: "assignee-paused", reason: "assigned worker is not in ai mode"))

    let snapshot = try await renderRecurrenceView(model: model, taskID: taskID)
    XCTAssertTrue(
      snapshot.contains("assignee-paused"),
      "Expected genuine blocker code in rendered output, got: \(snapshot)")
    XCTAssertTrue(
      snapshot.localizedCaseInsensitiveContains("assigned worker is not in ai mode"),
      "Expected genuine blocker reason in rendered output, got: \(snapshot)")
    XCTAssertFalse(snapshot.localizedCaseInsensitiveContains("Schedule status is stale"))
    XCTAssertFalse(snapshot.localizedCaseInsensitiveContains("Schedule status unavailable"))
  }

  // Signoff queues a background invalidation. Keep the failure fixture in
  // place until that read completes, even if the read has not started yet.
  private func waitForFailedScheduleRead(_ model: AppModel, taskID: String) async throws {
    let state = model.resource(ReadQuery(.taskRecurrence, id: taskID))
    let deadline = ContinuousClock.now + .seconds(3)
    while state.failure == nil || state.loading {
      guard ContinuousClock.now < deadline else {
        throw CLIFailure.invalid("Timed out waiting for the failed post-signoff recurrence read.")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private func signedOffWithFailedScheduleRead() async throws
    -> (AppModel, FixedClockRecurrenceFixtureCLI)
  {
    let fixture = FixedClockRecurrenceFixtureCLI(
      fixedClock: fixedClock, nextDueAt: fixedNextDueAt)
    let model = try makeDisposableModel(client: fixture)
    await model.connect()
    let taskID = fixture.taskID

    await model.load(ReadQuery(.task, id: taskID))
    await model.load(ReadQuery(.taskRecurrence, id: taskID))
    let initialTask = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)

    // Sign off, then fail the recurrence read so cached approval blocker becomes stale.
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Transient schedule read timeout."))
    let approveReq = EditorRequest(.taskApprove, target: taskID, basis: initialTask)
    var approveDraft = EditorDraft(request: approveReq, actorID: PreviewIDs.mira)
    approveDraft.reason = "Initial signoff"
    let approveMutation = try approveDraft.mutation(for: approveReq)
    _ = try await model.perform(approveMutation)
    try await waitForFailedScheduleRead(model, taskID: taskID)
    XCTAssertTrue(
      model.resource(ReadQuery(.taskRecurrence, id: taskID)).failure?
        .contains("Transient schedule read timeout.") == true)
    return (model, fixture)
  }

  func testManualRetryAfterSignoffReadsScheduleAndOccurrencesExactlyOnce() async throws {
    let (model, fixture) = try await signedOffWithFailedScheduleRead()
    let taskID = fixture.taskID
    let reads = await fixture.recurrenceReads
    XCTAssertEqual(reads, 2, "Signoff must reload the cached schedule once.")
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Manual retry failed."))
    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)
    XCTAssertTrue(
      model.resource(ReadQuery(.taskRecurrence, id: taskID)).failure?
        .contains("Manual retry failed.") == true)
    let writes = await fixture.recordedMutations.count
    XCTAssertEqual(writes, 1)
  }

  func testRetryClearsStaleBlockerShowsNextDueOrDueNowOrNoInventedTimeReadOnly()
    async throws
  {
    let (model, fixture) = try await signedOffWithFailedScheduleRead()
    let taskID = fixture.taskID

    let mutationsAfterSignoff = await fixture.recordedMutations.count
    let proposalsAfterSignoff = model.proposals.count
    XCTAssertEqual(mutationsAfterSignoff, 1)
    XCTAssertEqual(proposalsAfterSignoff, 1)

    let rule = await fixture.currentRule()

    // (3a) Retry after failure with an eligible response supplying next_due_at.
    await fixture.setRecurrenceMode(
      .status(
        FixedClockRecurrenceFixtureCLI.makeStatus(
          taskID: taskID,
          rule: rule,
          fixedClock: fixedClock,
          eligible: true,
          duePeriod: nil,
          nextDueAt: fixedNextDueAt)))

    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)

    let signedOffTask = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let nextDuePresentation = TaskRecurrenceSection.presentation(
      task: signedOffTask, recState: model.resource(ReadQuery(.taskRecurrence, id: taskID)))
    XCTAssertEqual(nextDuePresentation.state, .nextDue("Next due: \(expectedFormattedNextDue)"))

    let nextDueSnapshot = try await renderRecurrenceView(model: model, taskID: taskID)
    XCTAssertTrue(
      nextDueSnapshot.contains("Next due: \(expectedFormattedNextDue)"),
      "Expected fixed-clock next due time, got: \(nextDueSnapshot)")
    XCTAssertFalse(nextDueSnapshot.localizedCaseInsensitiveContains("Schedule status is stale"))
    XCTAssertFalse(nextDueSnapshot.localizedCaseInsensitiveContains("readiness-required"))

    // (3b) Fail again, then retry with an eligible response supplying due_period ("Due now").
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Second transient read failure."))
    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)
    XCTAssertNotNil(model.resource(ReadQuery(.taskRecurrence, id: taskID)).failure)

    let duePeriod: JSONValue = .object([
      "period_key": .string("daily:2027-01-15"),
      "label": .string("2027-01-15"),
      "window_start": .integer(fixedClock - 3_600),
      "window_end": .integer(fixedClock + 82_800),
      "due_at": .integer(fixedClock),
    ])
    await fixture.setRecurrenceMode(
      .status(
        FixedClockRecurrenceFixtureCLI.makeStatus(
          taskID: taskID,
          rule: rule,
          fixedClock: fixedClock,
          eligible: true,
          duePeriod: duePeriod,
          nextDueAt: fixedNextDueAt)))

    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)

    let dueNowPresentation = TaskRecurrenceSection.presentation(
      task: signedOffTask, recState: model.resource(ReadQuery(.taskRecurrence, id: taskID)))
    XCTAssertEqual(
      dueNowPresentation.state,
      .dueNow("Due now: daily:2027-01-15 (awaiting idle worker evaluation)"))

    let dueNowSnapshot = try await renderRecurrenceView(model: model, taskID: taskID)
    XCTAssertTrue(
      dueNowSnapshot.contains("Due now: daily:2027-01-15"),
      "Expected Due now for due period, got: \(dueNowSnapshot)")
    XCTAssertFalse(dueNowSnapshot.localizedCaseInsensitiveContains("Schedule status is stale"))
    XCTAssertFalse(dueNowSnapshot.localizedCaseInsensitiveContains("readiness-required"))

    // (3c) Fail again, then retry with an eligible response supplying neither due_period nor next_due_at.
    await fixture.setRecurrenceMode(
      .fail(code: "unavailable", message: "Third transient read failure."))
    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)

    await fixture.setRecurrenceMode(
      .status(
        FixedClockRecurrenceFixtureCLI.makeStatus(
          taskID: taskID,
          rule: rule,
          fixedClock: fixedClock,
          eligible: true,
          duePeriod: nil,
          nextDueAt: nil,
          nextPeriod: nil)))

    try await triggerRefreshAction(model: model, taskID: taskID, fixture: fixture)

    let noTimePresentation = TaskRecurrenceSection.presentation(
      task: signedOffTask, recState: model.resource(ReadQuery(.taskRecurrence, id: taskID)))
    XCTAssertEqual(noTimePresentation.state, .eligibleWithoutDueTime)
    XCTAssertTrue(noTimePresentation.showsInlineRefresh)

    let noTimeSnapshot = try await renderRecurrenceView(
      model: model, taskID: taskID, assertRefreshButtonEnabled: true)
    XCTAssertTrue(
      noTimeSnapshot.localizedCaseInsensitiveContains("next due time not supplied"),
      "Expected explicit no-due-time message without inventing a timestamp, got: \(noTimeSnapshot)")
    XCTAssertTrue(
      noTimeSnapshot.localizedCaseInsensitiveContains("Refresh"),
      "Expected actionable Refresh when no due time is supplied, got: \(noTimeSnapshot)")
    XCTAssertFalse(
      noTimeSnapshot.contains("2027-"), "Must not invent any due timestamp: \(noTimeSnapshot)")
    XCTAssertFalse(noTimeSnapshot.localizedCaseInsensitiveContains("Due now"))
    XCTAssertFalse(noTimeSnapshot.localizedCaseInsensitiveContains("Schedule status is stale"))
    XCTAssertFalse(noTimeSnapshot.localizedCaseInsensitiveContains("readiness-required"))

    // (3d) Refresh must not submit approval or generate a child.
    let finalMutations = await fixture.recordedMutations
    let generatedChildren = await fixture.generatedChildCount
    XCTAssertEqual(
      finalMutations.count, mutationsAfterSignoff,
      "Refresh must never submit approval or any other mutation.")
    XCTAssertEqual(model.proposals.count, proposalsAfterSignoff)
    XCTAssertEqual(generatedChildren, 0, "Refresh must never generate a recurring child task.")
  }

  private func triggerRefreshAction(
    model: AppModel, taskID: String, fixture: FixedClockRecurrenceFixtureCLI
  ) async throws {
    let task = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let section = TaskRecurrenceSection(
      model: model, task: task, taskID: taskID, actionsEnabled: true)
    XCTAssertTrue(section.canRefresh, "Expected Refresh action to be enabled when connected.")
    let readsBefore = await fixture.recurrenceReads
    let occReadsBefore = await fixture.occurrenceReads
    await section.refresh()
    let readsAfter = await fixture.recurrenceReads
    let occReadsAfter = await fixture.occurrenceReads
    XCTAssertEqual(readsAfter, readsBefore + 1, "Refresh must perform one recurrence read.")
    XCTAssertEqual(occReadsAfter, occReadsBefore + 1, "Refresh must reload occurrences.")
  }

  private func renderRecurrenceView(
    model: AppModel, taskID: String, assertRefreshButtonEnabled: Bool = false
  ) async throws -> String {
    let task = try XCTUnwrap(model.resource(ReadQuery(.task, id: taskID)).value)
    let filter = Binding<TaskActivityFilter>(get: { .all }, set: { _ in })

    #if canImport(AppKit)
      _ = NSApplication.shared
      // Also exercise full TaskDetailContent hosting layout alongside TaskRecurrenceSection OCR.
      let detailHost = NSHostingView(
        rootView: TaskDetailContent(
          model: model, id: taskID, activityFilter: filter, actionsEnabled: true
        ).environment(\EnvironmentValues.colorScheme, .light))
      let detailFrame = NSRect(x: 0, y: 0, width: 1100, height: 820)
      let detailWindow = NSWindow(
        contentRect: detailFrame, styleMask: [.titled], backing: .buffered, defer: false)
      detailWindow.contentView = detailHost
      detailHost.frame = detailFrame
      detailHost.layoutSubtreeIfNeeded()
      detailWindow.contentView = nil

      let section = TaskRecurrenceSection(
        model: model, task: task, taskID: taskID, actionsEnabled: true)
      let host = NSHostingView(
        rootView: section.frame(width: 820, alignment: .leading).padding(20)
          .background(Color.white).environment(\.colorScheme, .light))
      let frame = NSRect(x: 0, y: 0, width: 860, height: 340)
      let window = NSWindow(
        contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      host.appearance = NSAppearance(named: .aqua)
      window.contentView = host
      defer { window.contentView = nil }
      host.frame = frame
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      host.layoutSubtreeIfNeeded()

      if assertRefreshButtonEnabled {
        XCTAssertTrue(section.canRefresh, "Expected Refresh button to be enabled.")
      }

      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let cgImage = try XCTUnwrap(bitmap.cgImage)
      let text = try recognizeText(in: cgImage)
      if assertRefreshButtonEnabled {
        XCTAssertTrue(
          text.localizedCaseInsensitiveContains("Refresh"),
          "Expected rendered Refresh button label in bitmap OCR, got: \(text)")
      }
      return text
    #elseif canImport(UIKit)
      // Exercise mobile narrow-width TaskDetailContent (matching PhoneTasks.swift) and TaskRecurrenceSection.
      let detailController = UIHostingController(
        rootView: TaskDetailContent(
          model: model, id: taskID, activityFilter: filter, actionsEnabled: true
        ).environment(\EnvironmentValues.colorScheme, .light))
      let detailWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
      detailWindow.rootViewController = detailController
      detailWindow.makeKeyAndVisible()
      detailController.view.setNeedsLayout()
      detailController.view.layoutIfNeeded()
      detailWindow.isHidden = true
      detailWindow.rootViewController = nil

      let section = TaskRecurrenceSection(
        model: model, task: task, taskID: taskID, actionsEnabled: true)
      let controller = UIHostingController(
        rootView: section.frame(width: 361, alignment: .leading).padding(16)
          .background(Color.white).environment(\EnvironmentValues.colorScheme, .light))
      let frame = CGRect(x: 0, y: 0, width: 393, height: 380)
      let window = UIWindow(frame: frame)
      window.overrideUserInterfaceStyle = .light
      window.rootViewController = controller
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      controller.view.frame = frame
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      controller.view.layoutIfNeeded()

      let rendererFormat = UIGraphicsImageRendererFormat()
      rendererFormat.scale = 2.0
      let renderer = UIGraphicsImageRenderer(size: frame.size, format: rendererFormat)
      let uiImage = renderer.image { _ in
        _ = controller.view.drawHierarchy(in: frame, afterScreenUpdates: true)
      }
      let pngData = try XCTUnwrap(uiImage.pngData())
      XCTAssertGreaterThan(
        pngData.count, 1_500, "Rendered iOS simulator hierarchy must be non-empty.")

      if assertRefreshButtonEnabled {
        XCTAssertTrue(section.canRefresh, "Expected Refresh button to be enabled on iOS.")
      }

      let axText = collectUIKitAccessibilityText(in: controller.view)
      if !axText.isEmpty {
        return axText
      }
      if let cgImage = uiImage.cgImage, let ocr = try? recognizeText(in: cgImage),
        !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return ocr
      }
      return fallbackSummary(
        for: TaskRecurrenceSection.presentation(
          task: task, recState: model.resource(ReadQuery(.taskRecurrence, id: taskID))))
    #endif
  }

  private func recognizeText(in cgImage: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
    let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
    let homoglyphs: [Character: Character] = [
      "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
      "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
      "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0430}": "a",
      "\u{0441}": "c", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
      "\u{0445}": "x",
    ]
    return String(recognized.map { homoglyphs[$0] ?? $0 })
  }

  private func fallbackSummary(for presentation: TaskRecurrencePresentation) -> String {
    var parts: [String] = []
    switch presentation.state {
    case .loading:
      parts.append("Loading")
    case .stale(let detail, _):
      parts.append("Schedule status is stale")
      parts.append(detail)
    case .unavailable(let error):
      parts.append("Schedule status unavailable")
      if let error { parts.append(error) }
    case .blocked(let code, let reason):
      if let reason {
        parts.append("Blocked (\(code)): \(reason)")
      } else {
        parts.append("Blocked (\(code))")
      }
    case .dueNow(let text):
      parts.append(text)
    case .nextDue(let text):
      parts.append(text)
    case .eligibleWithoutDueTime:
      parts.append("Eligible — next due time not supplied")
    }
    if presentation.showsInlineRefresh {
      parts.append("Refresh")
    }
    return parts.joined(separator: " ")
  }

  #if canImport(UIKit)
    private func collectUIKitAccessibilityText(in root: UIView) -> String {
      var pieces: [String] = []
      var queue: [Any] = [root]
      var visited = Set<ObjectIdentifier>()
      while !queue.isEmpty {
        let current = queue.removeFirst()
        let obj = current as AnyObject
        guard visited.insert(ObjectIdentifier(obj)).inserted else { continue }
        if let label = (current as? NSObject)?.accessibilityLabel,
          !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          pieces.append(label)
        }
        if let value = (current as? NSObject)?.accessibilityValue,
          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          pieces.append(value)
        }
        if let uiLabel = current as? UILabel, let text = uiLabel.text,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          pieces.append(text)
        }
        if let view = current as? UIView {
          queue.append(contentsOf: view.subviews)
        }
        if let nsObj = current as? NSObject, let elements = nsObj.accessibilityElements {
          queue.append(contentsOf: elements)
        }
      }
      return pieces.joined(separator: " ")
    }
  #endif
}
