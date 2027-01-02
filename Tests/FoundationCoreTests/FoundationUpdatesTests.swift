#if os(macOS)
  import XCTest
  @testable import FoundationCore

  private actor SimulatedFounder: FounderUpdating {
    let cli: RolloutFixture
    var calls: [String] = []
    var installedAtApply: Set<String>?
    let invalidReceipt: Bool
    init(_ cli: RolloutFixture, invalidReceipt: Bool = false) {
      self.cli = cli
      self.invalidReceipt = invalidReceipt
    }
    func run(
      _ mode: FounderInstallation.Mode, approved: FoundationUpdateSnapshot,
      onPhase: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> FounderInstallation.Report {
      calls.append(mode.rawValue)
      if mode == .precheck {
        await onPhase("checking")
        return .init(
          phase: "ready", message: "", version: nil, commit: nil,
          official_rollbacks: nil, protected_archives: nil, current_rollback: nil)
      }
      guard approved.server.commit == approved.latestCommit,
        approved.server.version == approved.latestVersion
      else { throw CLIFailure.invalid("Server has not verified") }
      if mode == .apply {
        await onPhase("installing")
        installedAtApply = await cli.installed
        await cli.finishFounder()
      }
      return .init(
        phase: "verified", message: "", version: approved.latestVersion,
        commit: approved.latestCommit,
        official_rollbacks: invalidReceipt ? 2 : 1, protected_archives: 0, current_rollback: true)
    }
  }

  private actor PostApplyReads {
    var actions: [String] = []
    private var paused = true

    func record(_ action: String) async throws {
      actions.append(action)
      while paused { try await Task.sleep(for: .milliseconds(2)) }
    }

    func resume() { paused = false }
  }

  private struct AutoFinish: ProcessRunning {
    let cli: RolloutFixture
    var firstCompletion = 1
    var postApply: PostApplyReads?
    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      if let postApply, invocation.arguments.contains("upgrade"),
        await cli.installed.contains("founder")
      {
        try await postApply.record(invocation.arguments.contains("status") ? "status" : "check")
      }
      if invocation.arguments.contains("upgrade"), invocation.arguments.contains("status"),
        await cli.scopes.count >= firstCompletion
      {
        await cli.finish()
      }
      return try await cli.run(invocation, onLine: onLine)
    }
  }

  @MainActor
  final class FoundationUpdatesTests: XCTestCase {
    let cli = RolloutFixture()
    let settings = ConnectionSettings(executable: "/fixture/cli")
    private func setup(
      _ found: (any FounderUpdating)?, preview: Bool = false,
      existing: URL? = nil, postApply: PostApplyReads? = nil
    ) async throws
      -> FoundationUpdates
    {
      let dir =
        existing
        ?? FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
      if existing == nil {
        try FileManager.default.createDirectory(
          at: dir, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
      }
      addTeardownBlock { try FileManager.default.removeItem(at: dir) }
      let binding = try IdentityBinding(RolloutFixture.identity)
      let remote = FoundationRollout(
        settings: settings, binding: binding, root: dir,
        runner: AutoFinish(cli: cli, postApply: postApply))
      let center = FoundationUpdates(
        settings: settings, binding: binding, preview: preview,
        source: remote, founder: found, delay: .milliseconds(1))
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertFalse(center.checking)
      XCTAssertNil(center.failure)
      return center
    }

    func testOneClickVerifiesEachInstallationAndOnlyOnce() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      let selected = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(center.canStart)
      let first = Task { await center.install(selected) }
      let second = Task { await center.install(selected) }
      await first.value
      await second.value
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      XCTAssertFalse(center.canStart)
      let targets = await cli.applied
      let local = await helper.calls
      XCTAssertEqual(targets, ["server", "two", "one"])
      XCTAssertEqual(local, ["precheck", "apply"])
      XCTAssertEqual(center.targets[1].officialRollbacks, 1)
    }

    func testDefaultUpdateDoesNotRequestAnyAgentOrProgressData() async throws {
      await cli.autonomous()
      await cli.inject(.offlineAI)
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      XCTAssertFalse(center.showingAgentProgress)
      XCTAssertNil(center.fleetObservationID)
      await center.observeFleet()
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let scopes = await cli.scopes
      let agents = await cli.workerReads
      let reports = await cli.fleetReads
      XCTAssertEqual(scopes, [["server"]])
      XCTAssertEqual(agents, 0)
      XCTAssertEqual(reports, 0)
    }

    func testAutomaticFounderVerifiesThroughOriginalRequestWithOneLiveInventory() async throws {
      await cli.autonomous()
      let helper = SimulatedFounder(cli)
      let reads = PostApplyReads()
      let center = try await setup(helper, postApply: reads)
      let approval = try XCTUnwrap(center.snapshot)
      let task = Task { await center.install(approval) }
      for _ in 0..<500 {
        if !(await reads.actions).isEmpty { break }
        try await Task.sleep(for: .milliseconds(2))
      }
      XCTAssertEqual(center.stage, "Verifying the Founder on this Mac…")
      XCTAssertEqual(center.localPhase, "verifying")
      XCTAssertTrue(center.busy)
      XCTAssertFalse(center.upToDate)
      XCTAssertNil(center.localReceipt)
      await reads.resume()
      await task.value
      let actions = await reads.actions
      let calls = await helper.calls
      XCTAssertEqual(actions, ["status", "check"])
      XCTAssertEqual(calls, ["precheck", "apply"])
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      XCTAssertEqual(center.snapshot?.state, .completed)
      XCTAssertEqual(center.targets[1].currentRollback, true)
    }

    func testAutomaticFounderCannotCompleteOrReapplyAfterUnconfirmedStatus() async throws {
      await cli.autonomous()
      let helper = SimulatedFounder(cli)
      let reads = PostApplyReads()
      let center = try await setup(helper, postApply: reads)
      let approval = try XCTUnwrap(center.snapshot)
      let task = Task { await center.install(approval) }
      for _ in 0..<500 {
        if !(await reads.actions).isEmpty { break }
        try await Task.sleep(for: .milliseconds(2))
      }
      await cli.inject(.blocked)
      await reads.resume()
      await task.value
      XCTAssertNotNil(center.failure)
      XCTAssertNil(center.localReceipt)
      XCTAssertFalse(center.busy)
      XCTAssertFalse(center.canStart)
      XCTAssertFalse(center.upToDate)
      await center.install(approval)
      let actions = await reads.actions
      let calls = await helper.calls
      let scopes = await cli.scopes
      XCTAssertEqual(actions, ["status"])
      XCTAssertEqual(calls, ["precheck", "apply"])
      XCTAssertEqual(scopes, [["server"]])
    }

    func testCurrentAutomaticServerWithOnlyLocalApplyStillChecksLiveVersions() async throws {
      await cli.autonomous()
      await cli.makeCurrent("server")
      let helper = SimulatedFounder(cli)
      let reads = PostApplyReads()
      await reads.resume()
      let center = try await setup(helper, postApply: reads)
      await center.install(try XCTUnwrap(center.snapshot))
      let actions = await reads.actions
      let scopes = await cli.scopes
      XCTAssertEqual(actions, ["check"])
      XCTAssertTrue(scopes.isEmpty)
      XCTAssertTrue(center.upToDate, center.failure ?? "")
    }

    private func reopenServerWait(_ helper: SimulatedFounder, expired: Bool, shortage: Bool = false)
      async throws
      -> FoundationUpdates
    {
      let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      addTeardownBlock { try FileManager.default.removeItem(at: dir) }
      await cli.autonomous()
      await cli.inject(.draining)
      let binding = try IdentityBinding(RolloutFixture.identity)
      let previous = FoundationRollout(settings: settings, binding: binding, root: dir, runner: cli)
      _ = try await previous.start(previous.check())
      if expired { await cli.expireServerWait() }
      if shortage { await cli.failServerBackup() }
      let remote = FoundationRollout(
        settings: settings, binding: binding, root: dir,
        runner: AutoFinish(cli: cli, firstCompletion: 2))
      let center = FoundationUpdates(
        settings: settings, binding: binding, preview: false, source: remote,
        founder: helper, delay: .milliseconds(1))
      center.resumeObservation()
      for _ in 0..<500 where center.snapshot == nil {
        try await Task.sleep(for: .milliseconds(2))
      }
      XCTAssertNil(center.failure)
      return center
    }

    func testServerWaitShowsDeadlineAndStopsOnExpiryUntilExplicitRetry() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopenServerWait(helper, expired: false)
      let waiting = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(center.monitoring)
      XCTAssertEqual(waiting.serverStartDeadline, 1830)
      XCTAssertFalse(center.canStart)
      await cli.expireServerWait()
      for _ in 0..<500 where center.monitoring {
        try await Task.sleep(for: .milliseconds(2))
      }
      let expired = try XCTUnwrap(center.snapshot)
      XCTAssertEqual(expired.state, .blocked)
      XCTAssertTrue(expired.canRetryServerWait)
      XCTAssertNil(expired.serverStartDeadline)
      XCTAssertTrue(center.canStart)
      XCTAssertFalse(center.continuing)
      await center.install(waiting)
      let original = await cli.scopes
      let initialCalls = await helper.calls
      XCTAssertEqual(original, [["server"]])
      XCTAssertTrue(initialCalls.isEmpty)

      let first = Task { await center.install(expired) }
      let second = Task { await center.install(expired) }
      await first.value
      await second.value
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let scopes = await cli.scopes
      let calls = await helper.calls
      let installed = await helper.installedAtApply
      let reads = await cli.workerReads
      XCTAssertEqual(scopes, [["server"], ["server"]])
      XCTAssertEqual(calls, ["precheck", "apply"])
      XCTAssertEqual(installed, ["server"])
      XCTAssertEqual(reads, 0)
      XCTAssertEqual(center.targets[1].currentRollback, true)
    }

    func testReopenedExpiryOnlyObservesAndChangedEvidencePreventsRetry() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopenServerWait(helper, expired: true)
      XCTAssertFalse(center.busy)
      XCTAssertTrue(center.canStart)
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      let offer = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(offer.canRetryServerWait)
      let before = await cli.applyCalls
      XCTAssertEqual(before, 1)
      await cli.inject(.wrongDrainReason)
      await center.install(offer)
      XCTAssertNotNil(center.failure)
      XCTAssertFalse(center.canStart)
      let calls = await helper.calls
      let plans = await cli.plans
      let applies = await cli.applyCalls
      XCTAssertTrue(calls.isEmpty)
      XCTAssertEqual(plans, 1)
      XCTAssertEqual(applies, 1)
    }

    func testReopenedServerShortageWaitsForOneExplicitRetry() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopenServerWait(helper, expired: false, shortage: true)
      XCTAssertFalse(center.busy)
      XCTAssertTrue(center.canStart)
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      let offer = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(offer.canRetryServer)
      XCTAssertFalse(offer.canRetryServerWait)
      let initial = await cli.applyCalls
      XCTAssertEqual(initial, 1)
      let first = Task { await center.install(offer) }
      let second = Task { await center.install(offer) }
      await first.value
      await second.value
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let calls = await helper.calls
      let scopes = await cli.scopes
      let workers = await cli.workerReads
      XCTAssertEqual(calls, ["precheck", "apply"])
      XCTAssertEqual(scopes, [["server"], ["server"]])
      XCTAssertEqual(workers, 0)
    }

    func testAutomaticWorkersNeverBlockServerOrLocalFounder() async throws {
      await cli.autonomous()
      await cli.inject(.unavailableFleet)
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      let discoveries = await cli.discoveries
      XCTAssertEqual(discoveries, 1)
      XCTAssertTrue(center.automaticWorkers)
      center.showAgentProgress(true)
      XCTAssertNotNil(center.fleetObservationID)
      let task = Task { await center.observeFleet() }
      for _ in 0..<100 where !center.fleetUnavailable {
        try await Task.sleep(for: .milliseconds(2))
      }
      task.cancel()
      await task.value
      XCTAssertTrue(center.fleetUnavailable)
      XCTAssertTrue(center.canStart)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let scopes = await cli.scopes
      let calls = await helper.calls
      let installedAtApply = await helper.installedAtApply
      let reads = await cli.workerReads
      XCTAssertEqual(scopes, [["server"]])
      XCTAssertEqual(calls, ["precheck", "apply"])
      XCTAssertEqual(installedAtApply, ["server"])
      XCTAssertEqual(reads, 0)
      XCTAssertEqual(center.targets.count, 2)
    }

    func testCurrentServerReportsPendingWorkersWithoutNewApproval() async throws {
      await cli.autonomous()
      await cli.makeCurrent("server")
      await cli.finishFounder()
      let center = try await setup(nil)
      XCTAssertTrue(center.upToDate)
      XCTAssertFalse(center.canStart)
      center.showAgentProgress(true)
      let task = Task { await center.observeFleet() }
      for _ in 0..<100 where center.fleetStatus == nil {
        try await Task.sleep(for: .milliseconds(2))
      }
      task.cancel()
      await task.value
      XCTAssertEqual(center.fleetStatus?.waiting, 700)
      XCTAssertEqual(center.fleetStatus?.blocked, 50)
      center.showAgentProgress(false)
      XCTAssertNil(center.fleetObservationID)
      XCTAssertNil(center.fleetStatus)
      await center.observeFleet()
      let reports = await cli.fleetReads
      XCTAssertEqual(reports, 1)
      XCTAssertNil(center.failure)
      XCTAssertFalse(center.busy)
      let reads = await cli.workerReads
      let requests = await cli.scopes
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(requests.isEmpty)
    }

    func testTransitionKeepsLegacyChecksUntilReceiversSupportAutomaticUpdates() async throws {
      await cli.inject(.transition)
      let center = try await setup(SimulatedFounder(cli))
      let review = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(review.isAgentTransition)
      XCTAssertFalse(center.automaticWorkers)
      center.showAgentProgress(true)
      XCTAssertFalse(center.showingAgentProgress)
      XCTAssertTrue(center.canStart)
      XCTAssertEqual(review.workers.count, 2)
      await center.install(review)
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let applied = await cli.applied
      XCTAssertEqual(applied, ["server", "two", "one"])
      let reads = await cli.workerReads
      XCTAssertGreaterThan(reads, 0)
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertTrue(center.automaticWorkers)
      XCTAssertTrue(center.upToDate)
      XCTAssertEqual(center.targets.count, 2)
      let finalReads = await cli.workerReads
      XCTAssertEqual(reads, finalReads)
    }

    func testOneCombinedApprovalRunsFounderAsSoonAsServerVerifies() async throws {
      await cli.capability(true)
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let installed = await helper.installedAtApply
      XCTAssertEqual(installed, ["server"])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "one", "two"]])
      let calls = await helper.calls
      XCTAssertEqual(calls, ["precheck", "apply"])
    }

    private func reopened(
      _ helper: SimulatedFounder, alreadyCurrent: Bool, failedFollower: Bool = false,
      automatic: Bool = false
    ) async throws
      -> FoundationUpdates
    {
      let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      await cli.capability(true)
      if automatic { await cli.autonomous() }
      let binding = try IdentityBinding(RolloutFixture.identity)
      let previous = FoundationRollout(settings: settings, binding: binding, root: dir, runner: cli)
      _ = try await previous.start(previous.check())
      for id in ["server", "two"] { await cli.makeCurrent(id) }
      if failedFollower { await cli.diskFailure(free: 17000) } else { await cli.makeCurrent("one") }
      if alreadyCurrent { await cli.finishFounder() }
      let center = try await setup(helper, existing: dir)
      XCTAssertTrue(center.continuing)
      XCTAssertTrue(center.canStart)
      XCTAssertFalse(center.upToDate)
      let initialCalls = await helper.calls
      XCTAssertTrue(initialCalls.isEmpty)
      return center
    }

    func testReopenedCombinedApprovalNeedsExplicitLocalContinuation() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopened(helper, alreadyCurrent: false)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let calls = await helper.calls
      XCTAssertEqual(calls, ["precheck", "apply"])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes.count, 1)
    }

    func testReopenedAutomaticApprovalVerifiesFounderWithoutRepeatingTheServer() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopened(helper, alreadyCurrent: true, automatic: true)
      XCTAssertTrue(center.automaticWorkers)
      XCTAssertEqual(center.snapshot?.founder.phase, "verify-local")
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let calls = await helper.calls
      let scopes = await cli.scopes
      let reads = await cli.workerReads
      XCTAssertEqual(calls, ["status"])
      XCTAssertEqual(scopes, [["server"]])
      XCTAssertEqual(reads, 0)
    }

    func testReopenedCombinedApprovalRechecksExistingFounderReceiptInsteadOfReapplying()
      async throws
    {
      let helper = SimulatedFounder(cli)
      let center = try await reopened(helper, alreadyCurrent: true)
      XCTAssertEqual(center.snapshot?.founder.phase, "verify-local")
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let calls = await helper.calls
      XCTAssertEqual(calls, ["status"])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes.count, 1)
    }

    func testCombinedWorkersContinueAfterLocalReceiptFailure() async throws {
      await cli.capability(true)
      let helper = SimulatedFounder(cli, invalidReceipt: true)
      let center = try await setup(helper)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertFalse(center.upToDate)
      XCTAssertNotNil(center.failure)
      XCTAssertEqual(center.snapshot?.workers.map(\.phase), ["verified", "verified"])
      let calls = await helper.calls
      XCTAssertEqual(calls, ["precheck", "apply"])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes.count, 1)
    }

    func testFollowerRecoveryAfterReopeningRequiresFounderProofThenSeparateApproval() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await reopened(helper, alreadyCurrent: true, failedFollower: true)
      let local = try XCTUnwrap(center.snapshot)
      XCTAssertEqual(local.founder.phase, "verify-local")
      XCTAssertFalse(local.mayRecover)
      await center.install(local)
      XCTAssertNil(center.failure)
      let calls = await helper.calls
      XCTAssertEqual(calls, ["status"])
      let initial = await cli.scopes
      XCTAssertEqual(initial, [["server", "one", "two"]])
      let recovery = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(recovery.mayRecover)
      XCTAssertTrue(center.canStart)
      await center.install(recovery)
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let requests = await cli.scopes
      XCTAssertEqual(requests, [["server", "one", "two"], ["one"]])
    }

    func testInvalidFounderReceiptCannotReleaseFollowerRecovery() async throws {
      let helper = SimulatedFounder(cli, invalidReceipt: true)
      let center = try await reopened(helper, alreadyCurrent: true, failedFollower: true)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertNotNil(center.failure)
      XCTAssertFalse(center.snapshot?.mayRecover ?? true)
      XCTAssertFalse(center.canStart)
      let requests = await cli.scopes
      XCTAssertEqual(requests, [["server", "one", "two"]])
    }

    func testRecoveryRequiresExplicitActionAndNeverStartsAnotherTarget() async throws {
      let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      for id in ["founder", "server", "two"] { await cli.makeCurrent(id) }
      let binding = try IdentityBinding(RolloutFixture.identity)
      let previous = FoundationRollout(settings: settings, binding: binding, root: dir, runner: cli)
      _ = try await previous.start(previous.check())
      await cli.diskFailure(free: 17000)
      let center = try await setup(nil, existing: dir)
      let before = await cli.scopes
      XCTAssertEqual(before, [["one"]])
      let approved = try XCTUnwrap(center.snapshot)
      XCTAssertTrue(approved.mayRecover)
      XCTAssertTrue(center.canStart)
      await center.install(approved)
      XCTAssertTrue(center.upToDate, center.failure ?? "")
      let after = await cli.scopes
      XCTAssertEqual(after, [["one"], ["one"]])
    }

    func testBadLocalReceiptLeavesWorkersUntouched() async throws {
      let center = try await setup(SimulatedFounder(cli, invalidReceipt: true))
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertNotNil(center.failure)
      let applied = await cli.applied
      XCTAssertEqual(applied, ["server"])
      XCTAssertFalse(center.upToDate)
    }

    func testMissingHelperAndPreviewNeverSend() async throws {
      let center = try await setup(nil)
      XCTAssertTrue(center.needsLocalHelper)
      await center.install(try XCTUnwrap(center.snapshot))
      let before = await cli.calls
      let sample = try await setup(nil, preview: true)
      XCTAssertFalse(sample.canStart)
      await sample.install(try XCTUnwrap(sample.snapshot))
      let after = await cli.calls
      let targets = await cli.applied
      XCTAssertEqual(before, after)
      XCTAssertTrue(targets.isEmpty)
    }

    func testServerAndWorkersCurrentOnlyInstallsLocalFounder() async throws {
      for id in ["server", "one", "two"] { await cli.makeCurrent(id) }
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      XCTAssertTrue(center.canStart)
      await center.install(try XCTUnwrap(center.snapshot))
      let remote = await cli.applied
      XCTAssertEqual(remote, [])
      XCTAssertTrue(center.upToDate, center.failure ?? "")
    }

    func testModeChangedAfterReviewStopsBeforePrecheck() async throws {
      let helper = SimulatedFounder(cli)
      let center = try await setup(helper)
      await cli.inject(.modeChanged)
      await center.install(try XCTUnwrap(center.snapshot))
      XCTAssertNotNil(center.failure)
      let actions = await helper.calls
      XCTAssertTrue(actions.isEmpty)
    }
  }
#endif
