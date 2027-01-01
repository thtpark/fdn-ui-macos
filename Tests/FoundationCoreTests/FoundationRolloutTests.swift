#if os(macOS)
  import Foundation
  import XCTest
  @testable import FoundationCore

  @MainActor
  final class FoundationRolloutTests: XCTestCase {
    private var root: URL!
    private let cli = RolloutFixture()
    private let settings = ConnectionSettings(executable: "/test/agent-cli")

    override func setUp() async throws {
      root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("Rollout-\(UUID().uuidString)")
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func make(_ settings: ConnectionSettings? = nil) throws -> FoundationRollout {
      try FoundationRollout(
        settings: settings ?? self.settings, binding: IdentityBinding(RolloutFixture.identity),
        root: root, runner: cli)
    }

    func testAutomaticSupportUsesOneServerPlanWithoutWorkerChecksEvenAfterReopen() async throws {
      await cli.autonomous()
      await cli.capability(true)
      await cli.inject(.offlineAI)
      await cli.finishFounder()
      let manager = try make()
      let approved = try await manager.check()
      XCTAssertTrue(approved.canStart)
      XCTAssertEqual(approved.automaticWorkers, true)
      XCTAssertNil(approved.followServer)
      XCTAssertTrue(approved.workers.isEmpty)
      let running = try await manager.start(approved)
      XCTAssertEqual(running.state, .running)
      XCTAssertEqual(running.server.phase, "executing")
      await cli.inject(.activeRun)
      let resumed = try await make().start(approved)
      XCTAssertEqual(resumed.state, .running)
      await cli.finish()
      let done = try await make().status()
      XCTAssertEqual(done?.state, .completed)
      XCTAssertEqual(done?.server.phase, "verified")
      let scopes = await cli.scopes
      let workerReads = await cli.workerReads
      let fleetReads = await cli.fleetReads
      XCTAssertEqual(scopes, [["server"]])
      XCTAssertEqual(workerReads, 0)
      XCTAssertEqual(fleetReads, 0)
    }

    func testCurrentInstallationsCannotSilentlySwitchToAnAgentList() async throws {
      await cli.autonomous(false)
      let manager = try make()
      do {
        _ = try await manager.check()
        XCTFail("A missing automatic capability must not expand the approval")
      } catch let failure as CLIFailure {
        XCTAssertTrue(failure.message.contains("automatic agent updates"))
      }
      let reads = await cli.workerReads
      let reports = await cli.fleetReads
      XCTAssertEqual(reads, 0)
      XCTAssertEqual(reports, 0)
    }

    func testAutomaticApprovalCannotFallBackToRosterOrUnsupportedVersion() async throws {
      await cli.autonomous()
      let manager = try make()
      let approved = try await manager.check()
      await cli.autonomous(false)
      do {
        _ = try await manager.start(approved)
        XCTFail("Lost automatic support")
      } catch is CLIFailure {}
      await cli.autonomous()
      await cli.inject(.unsupportedVersion)
      do {
        _ = try await manager.check()
        XCTFail("Invalid capability on an older installation")
      } catch is CLIFailure {}
      let reads = await cli.workerReads
      let scopes = await cli.scopes
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(scopes.isEmpty)
    }

    func testAutomaticApprovalWaitsForActiveWorkWithoutRetryingOrAdvancingFounder() async throws {
      await cli.autonomous()
      await cli.inject(.draining)
      let manager = try make()
      let approved = try await manager.check()
      let waiting = try await manager.start(approved)
      XCTAssertEqual(waiting.state, .running)
      XCTAssertEqual(waiting.server.phase, "waiting")
      XCTAssertEqual(waiting.message, "Waiting for active work and assistance to finish.")
      XCTAssertEqual(waiting.serverStartDeadline, 1830)
      XCTAssertFalse(waiting.canRetryServerWait)
      XCTAssertTrue(waiting.server.needsUpdate)
      XCTAssertTrue(waiting.founder.needsUpdate)
      let resumed = try await make().advance()
      XCTAssertEqual(resumed?.message, waiting.message)
      XCTAssertEqual(resumed?.serverStartDeadline, waiting.serverStartDeadline)
      await cli.inject(.drainingWithPermit)
      do {
        _ = try await manager.status()
        XCTFail("Unexpected permit on an undispatched server step")
      } catch is CLIFailure {}
      await cli.inject(.none)
      let active = try await make().status()
      XCTAssertEqual(active?.server.phase, "executing")
      XCTAssertNil(active?.message)
      XCTAssertNil(active?.serverStartDeadline)
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server"]])
    }

    func testExpiredAutomaticApprovalStaysBlockedWithoutEvidenceOrRetry() async throws {
      await cli.autonomous()
      await cli.inject(.draining)
      let manager = try make()
      let approved = try await manager.check()
      _ = try await manager.start(approved)
      await cli.inject(.drainExpired)
      let stopped = try await make().status()
      XCTAssertEqual(stopped?.state, .blocked)
      XCTAssertEqual(stopped?.server.phase, "blocked")
      XCTAssertEqual(stopped?.message, "The server challenge expired.")
      XCTAssertFalse(stopped?.mayRecover ?? true)
      XCTAssertFalse(stopped?.canRetryServerWait ?? true)
      let again = try await manager.start(approved)
      XCTAssertEqual(again, stopped)
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server"]])
    }

    private func expiredServerWait() async throws -> FoundationUpdateSnapshot {
      await cli.autonomous()
      await cli.inject(.draining)
      let manager = try make()
      let approved = try await manager.check()
      _ = try await manager.start(approved)
      await cli.expireServerWait()
      let observed = try await make().status()
      let stopped = try XCTUnwrap(observed)
      XCTAssertEqual(stopped.state, .blocked)
      XCTAssertEqual(stopped.server.phase, "blocked")
      XCTAssertFalse(stopped.canStart)
      XCTAssertFalse(stopped.mayRecover)
      XCTAssertTrue(stopped.canRetryServerWait)
      return stopped
    }

    func testExpiredServerWaitNeedsFreshExplicitApprovalAndPreservesOriginal() async throws {
      let stopped = try await expiredServerWait()
      let original = await cli.planPath
      let url = URL(fileURLWithPath: try XCTUnwrap(original))
      let folder = url.deletingLastPathComponent()
      let active = folder.deletingLastPathComponent().appendingPathComponent("active.json")
      let before = try Data(contentsOf: url)
      let intent = try Data(contentsOf: active)
      let observed = try await make().advance()
      XCTAssertEqual(observed, stopped)
      let initialPlans = await cli.plans
      XCTAssertEqual(initialPlans, 1)

      let next = try await make().retryServerWait(stopped)
      XCTAssertEqual(next.state, .running)
      XCTAssertEqual(next.server.phase, "executing")
      XCTAssertEqual(next.automaticWorkers, true)
      XCTAssertTrue(next.workers.isEmpty)
      XCTAssertFalse(next.canRetryServerWait)
      XCTAssertNil(next.serverStartDeadline)
      XCTAssertEqual(try Data(contentsOf: url), before)
      XCTAssertEqual(
        try Data(contentsOf: folder.appendingPathComponent("original-intent.json")), intent)
      XCTAssertNotEqual(try Data(contentsOf: active), intent)
      let attached = try await make().status()
      XCTAssertEqual(attached, next)

      // Even a second expiry on the same release cannot reuse the previous approval.
      await cli.expireServerWait()
      let second = try await make().status()
      XCTAssertTrue(second?.canRetryServerWait == true)
      do {
        _ = try await make().retryServerWait(stopped)
        XCTFail("A stale approval targeted a different server request")
      } catch is CLIFailure {}
      let plans = await cli.plans
      let applies = await cli.applyCalls
      let scopes = await cli.scopes
      let workerReads = await cli.workerReads
      let fleetReads = await cli.fleetReads
      XCTAssertEqual(plans, 2)
      XCTAssertEqual(applies, 2)
      XCTAssertEqual(scopes, [["server"], ["server"]])
      XCTAssertEqual(workerReads, 0)
      XCTAssertEqual(fleetReads, 0)
    }

    func testServerWaitRetryRejectsAmbiguousOrSupersededStatus() async throws {
      let stopped = try await expiredServerWait()
      for condition in [
        RolloutFixture.Condition.drainPermit, .drainChallenge, .drainMessage, .hasResult,
        .wrongDrainReason, .wrongDrainStepReason, .wrongDrainState, .wrongDrainStep,
        .wrongDrainID, .changedProposal,
      ] {
        await cli.inject(condition)
        let current = try? await make().status()
        XCTAssertFalse(current?.canRetryServerWait == true, "Unexpected offer for \(condition)")
        do {
          _ = try await make().retryServerWait(stopped)
          XCTFail("Accepted changed server evidence for \(condition)")
        } catch is CLIFailure {}
      }
      let plans = await cli.plans
      let applies = await cli.applyCalls
      XCTAssertEqual(plans, 1)
      XCTAssertEqual(applies, 1)
    }

    func testServerWaitRetryRequiresFreshPreflightForUnchangedScope() async throws {
      let stopped = try await expiredServerWait()
      for condition in [
        RolloutFixture.Condition.wrongIdentity, .wrongRoute, .wrongSource, .changedPolicy,
        .changedBundle, .reusedKey, .duplicateNonce, .reusedPreflight, .reusedServerID,
        .drainChangedDuringPlan,
      ] {
        await cli.inject(condition)
        do {
          _ = try await make().retryServerWait(stopped)
          XCTFail("Unexpected approval for \(condition)")
        } catch is CLIFailure {}
      }
      await cli.inject(.none)
      await cli.autonomous(false)
      do {
        _ = try await make().retryServerWait(stopped)
        XCTFail("A server-only approval expanded to an inventory of workers")
      } catch is CLIFailure {}
      let applies = await cli.applyCalls
      let workerReads = await cli.workerReads
      XCTAssertEqual(applies, 1)
      XCTAssertEqual(workerReads, 0)
    }

    private func failedServerBackup() async throws -> FoundationUpdateSnapshot {
      await cli.autonomous()
      let manager = try make()
      _ = try await manager.start(manager.check())
      await cli.failServerBackup()
      let observed = try await make().status()
      let failure = try XCTUnwrap(observed)
      XCTAssertEqual(failure.state, .blocked)
      XCTAssertEqual(failure.server.phase, "failed")
      XCTAssertEqual(failure.message, RolloutFixture.serverShortage)
      XCTAssertTrue(failure.canRetryServer)
      XCTAssertFalse(failure.canRetryServerWait)
      XCTAssertFalse(failure.mayRecover)
      XCTAssertFalse(failure.canStart)
      return failure
    }

    func testServerShortageRequiresExplicitFreshPlanAndKeepsFailedApproval() async throws {
      let failure = try await failedServerBackup()
      let path = await cli.planPath
      let original = URL(fileURLWithPath: try XCTUnwrap(path))
      let folder = original.deletingLastPathComponent()
      let marker = folder.deletingLastPathComponent().appendingPathComponent("active.json")
      let plan = try Data(contentsOf: original)
      let intent = try Data(contentsOf: marker)
      let key = original.appendingPathExtension("agekey")
      let earlierKey = Data("test recovery key".utf8)
      try earlierKey.write(to: key)
      let again = try await make().advance()
      XCTAssertEqual(again, failure)
      let plans = await cli.plans
      XCTAssertEqual(plans, 1)
      let replacement = try await make().retryServer(failure)
      XCTAssertEqual(replacement.state, .running)
      XCTAssertFalse(replacement.canRetryServer)
      XCTAssertEqual(try Data(contentsOf: original), plan)
      XCTAssertEqual(try Data(contentsOf: key), earlierKey)
      XCTAssertEqual(
        try Data(contentsOf: folder.appendingPathComponent("original-intent.json")), intent)
      XCTAssertNotEqual(try Data(contentsOf: marker), intent)
      let reopened = try await make().status()
      XCTAssertEqual(reopened, replacement)
      do {
        _ = try await make().retryServer(failure)
        XCTFail("Accepted a stale retry")
      } catch is CLIFailure {}
      let scopes = await cli.scopes
      let applies = await cli.applyCalls
      XCTAssertEqual(scopes, [["server"], ["server"]])
      XCTAssertEqual(applies, 2)
    }

    func testServerShortageRefusesIncompleteOrChangedFailureEvidence() async throws {
      let failure = try await failedServerBackup()
      for condition in [
        RolloutFixture.Condition.drainPermit, .drainMessage, .drainChallenge, .hasResult,
        .wrongDrainReason, .wrongDrainStepReason, .wrongDrainState, .wrongDrainStep,
        .wrongDrainID, .changedProposal, .badFailureText, .lostReply,
      ] {
        await cli.inject(condition)
        let current = try? await make().status()
        XCTAssertFalse(current?.canRetryServer == true, "Unexpected offer for \(condition)")
        await cli.inject(condition)
        do {
          _ = try await make().retryServer(failure)
          XCTFail("Accepted incomplete failure evidence for \(condition)")
        } catch is CLIFailure {}
      }
      for condition in [RolloutFixture.Condition.changedShortage, .changedFailurePermit] {
        await cli.inject(condition)
        do {
          _ = try await make().retryServer(failure)
          XCTFail("Accepted changed evidence for \(condition)")
        } catch is CLIFailure {}
      }
      await cli.expireServerWait()
      do {
        _ = try await make().retryServer(failure)
        XCTFail("Reused a capacity approval for a different failure")
      } catch is CLIFailure {}
      let plans = await cli.plans
      let applies = await cli.applyCalls
      XCTAssertEqual(plans, 1)
      XCTAssertEqual(applies, 1)
    }

    func testServerShortageRechecksEvidenceAndTargetAfterPlanning() async throws {
      let failure = try await failedServerBackup()
      for condition in [
        RolloutFixture.Condition.wrongIdentity, .busy, .wrongRoute, .wrongSource, .changedPolicy,
        .changedBundle, .reusedKey, .duplicateNonce, .reusedPreflight, .reusedServerID,
        .drainChangedDuringPlan, .shortageChangedDuringPlan, .busyDuringPlan,
      ] {
        await cli.inject(condition)
        do {
          _ = try await make().retryServer(failure)
          XCTFail("Unexpected retry for \(condition)")
        } catch is CLIFailure {}
      }
      await cli.inject(.none)
      let unchanged = try await make().status()
      XCTAssertEqual(unchanged, failure)
      let applies = await cli.applyCalls
      XCTAssertEqual(applies, 1)
    }

    func testAutomaticStatusRequiresExactManifestAndDoesNotResubmit() async throws {
      await cli.autonomous()
      let manager = try make()
      let approved = try await manager.check()
      _ = try await manager.start(approved)
      let file = await cli.planPath
      let url = URL(fileURLWithPath: try XCTUnwrap(file))
      let data = try Data(contentsOf: url)
      let plan = try JSONDecoder().decode(JSONValue.self, from: data)
      let original = try XCTUnwrap(plan.object)
      let packages = try XCTUnwrap(original["worker_releases"]?.array)
      var invalid = packages
      var first = try XCTUnwrap(invalid[1].object)
      first["bundle_url"] = .string("https://example.invalid/other.zip")
      invalid[1] = .object(first)
      for field in [JSONValue.array(Array(packages.dropLast())), .array(invalid), .null] {
        var altered = original
        if field == .null {
          altered["automatic_workers"] = nil
        } else {
          altered["worker_releases"] = field
        }
        try JSONValue.object(altered).encoded().write(to: url)
        let result = try await make().start(approved)
        XCTAssertEqual(result.state, .blocked)
      }
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server"]])
    }

    func testFleetStatusRejectsInconsistentCounts() async throws {
      await cli.autonomous()
      let manager = try make()
      let report = try await manager.fleet()
      XCTAssertEqual(report.total, 10000)
      XCTAssertEqual(report.verified + report.current, 8900)
      XCTAssertEqual(report.manual, 150)
      await cli.inject(.invalidFleet)
      do {
        _ = try await manager.fleet()
        XCTFail("Inconsistent counts")
      } catch is CLIFailure {}
      let reads = await cli.workerReads
      XCTAssertEqual(reads, 0)
    }

    func testSeparatePlansVerifyEachInstallationAndLocalFounder() async throws {
      let manager = try make()
      let empty = try await manager.status()
      XCTAssertNil(empty)
      let calls = await cli.calls
      XCTAssertEqual(calls, 0)
      let summary = try await manager.versions()
      XCTAssertFalse(summary.canStart)
      XCTAssertTrue(summary.founder.needsUpdate)
      let fleet = try await manager.check()
      XCTAssertEqual(fleet.workers.map(\.id), ["one", "two"])
      XCTAssertTrue(fleet.canStart)
      let running = try await manager.start(fleet)
      XCTAssertEqual(running.server.phase, "executing")
      XCTAssertFalse(running.canStart)
      await cli.finish()
      let continued = try await make().status()
      XCTAssertEqual(continued?.state, .ready)
      XCTAssertEqual(continued?.server.phase, "verified")
      XCTAssertEqual(continued?.founder.phase, "separate")
      await cli.finishFounder()
      let before = await cli.inventories
      let second = try await manager.advance()
      let afterAdvance = await cli.inventories
      XCTAssertEqual(afterAdvance - before, 1)
      XCTAssertEqual(second?.workers.last?.phase, "executing")
      XCTAssertFalse(second?.founder.needsUpdate ?? true)
      await cli.finish()
      let third = try await manager.advance()
      XCTAssertEqual(third?.workers.first?.phase, "executing")
      await cli.finish()
      let done = try await manager.status()
      XCTAssertEqual(done?.state, .completed)
      XCTAssertEqual(done?.workers.first?.protectedArchives, 1)
      XCTAssertTrue(
        done?.workers.allSatisfy { $0.officialRollbacks == 1 && $0.currentRollback == true } == true
      )
      let after = try await manager.status()
      XCTAssertNil(after)
      let current = try await manager.check()
      XCTAssertEqual(current.state, .current)
      let targets = await cli.applied
      XCTAssertEqual(targets, ["server", "two", "one"])
    }

    func testFollowServerAllowsWorkersToFinishIndependentlyWithoutReadingPausedModes() async throws
    {
      await cli.capability(true)
      await cli.finishFounder()
      let manager = try make()
      let selected = try await manager.check()
      XCTAssertEqual(selected.followServer, true)
      let running = try await manager.start(selected)
      XCTAssertEqual(running.workers.map(\.phase), ["waiting", "waiting"])
      let count = await cli.inventories
      await cli.makeCurrent("server")
      await cli.inject(.waitingServer)
      let checking = try await manager.status()
      XCTAssertEqual(checking?.server.phase, "verifying")
      XCTAssertTrue(checking?.server.needsUpdate == true)
      await cli.inject(.modeChanged)
      await cli.makeCurrent("two")
      let resumed = try await make().status()
      XCTAssertEqual(resumed?.server.phase, "verified")
      XCTAssertEqual(resumed?.workers.map(\.phase), ["executing", "verified"])
      XCTAssertEqual(resumed?.workers.last?.version, "0.3.93")
      let whileRunning = await cli.inventories
      XCTAssertEqual(whileRunning, count)
      await cli.makeCurrent("one")
      do {
        _ = try await manager.status()
        XCTFail("A changed mode was accepted at final verification")
      } catch is CLIFailure {}
      await cli.inject(.missingRetention)
      let waiting = try await manager.status()
      XCTAssertEqual(waiting?.state, .running)
      XCTAssertEqual(waiting?.workers.map(\.phase), ["verified", "verifying"])
      await cli.inject(.none)
      let done = try await manager.status()
      XCTAssertEqual(done?.state, .completed)
      XCTAssertEqual(done?.workers.map(\.officialRollbacks), [1, 1])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "one", "two"]])
    }

    func testFollowServerOnlyUpdatesSelectedWorkersAndPinsCapability() async throws {
      await cli.capability(true)
      await cli.makeCurrent("one")
      let manager = try make()
      let selected = try await manager.check()
      await cli.capability(false)
      do {
        _ = try await manager.start(selected)
        XCTFail("Capability changed since approval")
      } catch is CLIFailure {}
      await cli.capability(true)
      let current = try await manager.start(selected)
      XCTAssertEqual(current.workers.map(\.phase), ["current", "waiting"])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "two"]])
    }

    func testFollowServerRefusesChangedWorkerRouteAndLostFollowFlag() async throws {
      await cli.capability(true)
      let manager = try make()
      let selected = try await manager.check()
      await cli.inject(.badWorkerRoute)
      do {
        _ = try await manager.start(selected)
        XCTFail("Non-Foundation worker route")
      } catch is CLIFailure {}
      await cli.inject(.missingFlag)
      let blocked = try await manager.start(selected)
      XCTAssertEqual(blocked.state, .blocked)
      let again = try await manager.start(selected)
      XCTAssertEqual(again.state, .blocked)
      let scopes = await cli.scopes
      XCTAssertEqual(scopes.count, 1)
    }

    func testFollowServerRejectsMismatchedWorkerEvidenceAndRetainsBlockedPlan() async throws {
      await cli.capability(true)
      let manager = try make()
      _ = try await manager.start(manager.check())
      for id in ["server", "one", "two"] { await cli.makeCurrent(id) }
      for reason in [RolloutFixture.Condition.reusedChallenge, .changedProposal, .wrongReceipt] {
        await cli.inject(reason)
        do {
          _ = try await manager.status()
          XCTFail("Invalid worker evidence \(reason)")
        } catch is CLIFailure {}
      }
      await cli.inject(.blockedWorker)
      let stopped = try await make().advance()
      XCTAssertEqual(stopped?.state, .blocked)
      XCTAssertEqual(stopped?.workers.map(\.phase), ["failed", "verified"])
      XCTAssertEqual(stopped?.message, "Worker failed")
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "one", "two"]])
    }

    func testNoCombinedSubmissionForWorkerOnlyUpdates() async throws {
      await cli.capability(true)
      await cli.makeCurrent("server")
      await cli.finishFounder()
      let manager = try make()
      let selected = try await manager.check()
      XCTAssertNotEqual(selected.followServer, true)
      _ = try await manager.start(selected)
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["two"]])
    }

    func testBlockedFollowerShowsItsOwnReasonWhileOthersRun() async throws {
      await cli.capability(true)
      let manager = try make()
      _ = try await manager.start(manager.check())
      await cli.makeCurrent("server")
      for failure in [RolloutFixture.Condition.expiredPermit, .blockedResume] {
        await cli.inject(failure)
        let state = try await manager.status()
        XCTAssertEqual(state?.state, .running)
        XCTAssertEqual(state?.workers.map(\.phase), ["blocked", "executing"])
        XCTAssertEqual(state?.message, "Blocked. Inspect pause.")
      }
    }

    private func failedFollower() async throws -> FoundationUpdateSnapshot {
      await cli.capability(true)
      await cli.finishFounder()
      let manager = try make()
      _ = try await manager.start(manager.check())
      for id in ["server", "two"] { await cli.makeCurrent(id) }
      await cli.diskFailure(free: 16000)
      let result = try await manager.status()
      return try XCTUnwrap(result)
    }

    func testSingleFollowerRecoveryReplacesOnlyFailedWorkerAndVerifiesAllRollbacks() async throws {
      let offered = try await failedFollower()
      XCTAssertTrue(offered.mayRecover)
      XCTAssertEqual(offered.server.phase, "verified")
      XCTAssertEqual(offered.workers.map(\.phase), ["recoverable", "verified"])
      XCTAssertEqual(offered.workers.map(\.mode), ["manual", "ai"])
      let old = await cli.originalPlan
      let url = URL(fileURLWithPath: try XCTUnwrap(old))
      let retained = try Data(contentsOf: url)
      let running = try await make().recover(offered)
      XCTAssertEqual(running.state, .running)
      XCTAssertNotEqual(running.followServer, true)
      XCTAssertEqual(running.workers.map(\.phase), ["executing", "current"])
      XCTAssertEqual(try Data(contentsOf: url), retained)
      do {
        _ = try await make().recover(offered)
        XCTFail("Repeated follower recovery")
      } catch is CLIFailure {}
      await cli.finish()
      await cli.inject(.missingRetention)
      let pending = try await make().status()
      XCTAssertEqual(pending?.state, .running)
      XCTAssertEqual(pending?.workers.last?.phase, "verifying")
      await cli.inject(.none)
      let done = try await make().status()
      XCTAssertEqual(done?.state, .completed)
      XCTAssertEqual(done?.workers.map(\.mode), ["ai", "ai"])
      XCTAssertEqual(done?.workers.map(\.officialRollbacks), [1, 1])
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "one", "two"], ["one"]])
    }

    func testFollowerRecoveryRejectsAmbiguousEvidenceOrChangesDuringPlanning() async throws {
      let approved = try await failedFollower()
      let manager = try make()
      for fault in [
        RolloutFixture.Condition.noLeaseProof, .hasResult, .badFailureText, .reusedChallenge,
        .duplicatePermit, .missingRetention, .secondFailure, .waitingServer,
        .changedPause, .peerManual, .staleHeartbeat, .generationChanged, .changedPolicy,
        .reusedKey, .duplicateNonce, .replayedChallenge, .capacityRace, .changedPauseAfterPlan,
      ] {
        await cli.inject(fault)
        do {
          _ = try await manager.recover(approved)
          XCTFail("Unexpected permission to recover \(fault)")
        } catch is CLIFailure {}
      }
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["server", "one", "two"]])
    }

    func testManualAccountWithoutAComputerDoesNotBlockOrReceiveMaintenance() async throws {
      await cli.inject(.offlineManual)
      let manager = try make()
      let fleet = try await manager.check()
      XCTAssertEqual(fleet.manualAccounts, ["offline"])
      XCTAssertEqual(fleet.workers.map(\.id), ["one", "two"])
      XCTAssertTrue(fleet.canStart)
      let first = try await manager.start(fleet)
      XCTAssertEqual(first.server.phase, "executing")
      let applied = await cli.applied
      XCTAssertEqual(applied, ["server"])
    }

    func testOfflineAIStillBlocksAndModeChangeDuringPlanningStopsApply() async throws {
      let manager = try make()
      await cli.inject(.offlineAI)
      do {
        _ = try await manager.check()
        XCTFail("Offline AI worker omitted")
      } catch let error as CLIFailure {
        XCTAssertTrue(error.message.contains("fresh computer report from offline"))
      }
      let directory = try XCTUnwrap(
        FileManager.default.contentsOfDirectory(
          at: root.appendingPathComponent("Updates"), includingPropertiesForKeys: nil
        ).first)
      let record = directory.appendingPathComponent("last-check.json")
      func lastCheck() throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: record))
      }
      XCTAssertEqual(try lastCheck(), ["stage": "computers"])
      await cli.inject(.promotedDuringPlan)
      let fleet = try await manager.check()
      XCTAssertEqual(try lastCheck(), ["stage": "ready"])
      XCTAssertEqual(fleet.manualAccounts, ["offline"])
      do {
        _ = try await manager.start(fleet)
        XCTFail("Accepted an AI worker added during planning")
      } catch let error as CLIFailure {
        XCTAssertTrue(error.message.contains("changed during planning"))
      }
      let applied = await cli.applied
      XCTAssertTrue(applied.isEmpty)
    }

    func testLostAcknowledgementAndReopenNeverRepeatApply() async throws {
      let manager = try make()
      let fleet = try await manager.check()
      await cli.inject(.lostReply)
      let after = try await manager.start(fleet)
      XCTAssertEqual(after.state, .running)
      XCTAssertNotNil(after.message)
      let resumed = try await make().start(fleet)
      XCTAssertEqual(resumed.state, .running)
      await cli.inject(.blocked)
      let blocked = try await manager.advance()
      XCTAssertEqual(blocked?.state, .blocked)
      XCTAssertFalse(blocked?.canStart ?? true)
      let applied = await cli.applied
      XCTAssertEqual(applied, ["server"])
    }

    func testRefuseChangedSourceModeAndRoute() async throws {
      let manager = try make()
      let fleet = try await manager.check()
      for condition in [
        RolloutFixture.Condition.modeChanged, .generationChanged, .wrongSource,
        .wrongRoute, .stale, .busy, .wrongIdentity, .assistance, .activeRun,
      ] {
        await cli.inject(condition)
        do {
          _ = try await manager.start(fleet)
          XCTFail("Accepted changed approval \(condition)")
        } catch is CLIFailure {}
      }
      let applied = await cli.applied
      XCTAssertEqual(applied, [])
    }

    func testUnsafeOrDifferentJournalIsNeverAdopted() async throws {
      let manager = try make()
      let approval = try await manager.check()
      _ = try await manager.start(approval)
      let alternate = try make(ConnectionSettings(executable: "/another/cli"))
      do {
        _ = try await alternate.status()
        XCTFail("Wrong connection")
      } catch is CLIFailure {}
      let planPath = await cli.planPath
      let plan = try XCTUnwrap(planPath)
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plan)
      do {
        _ = try await manager.status()
        XCTFail("Bad permissions")
      } catch is CLIFailure {}
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plan)
      try Data("{}".utf8).write(to: URL(fileURLWithPath: plan))
      do {
        _ = try await manager.advance()
        XCTFail("Changed plan")
      } catch is CLIFailure {}
      let applied = await cli.applied
      XCTAssertEqual(applied.count, 1)
    }

    private func capacityFailure(_ free: Int64 = 16000) async throws -> FoundationUpdateSnapshot {
      for id in ["server", "founder", "two"] { await cli.makeCurrent(id) }
      let manager = try make()
      _ = try await manager.start(manager.check())
      await cli.diskFailure(free: free)
      let blocked = try await manager.status()
      return try XCTUnwrap(blocked)
    }

    func testSingleWorkerCapacityRecoveryPreservesOldPlanAndRestoresAI() async throws {
      let blocked = try await capacityFailure(14800)
      XCTAssertTrue(blocked.hasCapacityFailure)
      XCTAssertFalse(blocked.mayRecover)
      let manager = try make()
      do {
        _ = try await manager.recover(blocked)
        XCTFail("Missing recovery headroom")
      } catch is CLIFailure {}
      await cli.diskFailure(free: 14801)
      let checked = try await manager.status()
      let offered = try XCTUnwrap(checked)
      XCTAssertTrue(offered.mayRecover)
      XCTAssertFalse(offered.canStart)
      let old = await cli.originalPlan
      let oldURL = URL(fileURLWithPath: try XCTUnwrap(old))
      let original = try Data(contentsOf: oldURL)
      let result = try await manager.recover(offered)
      XCTAssertEqual(result.state, .running)
      XCTAssertEqual(result.workers.first?.phase, "executing")
      XCTAssertEqual(try Data(contentsOf: oldURL), original)
      let retained = oldURL.deletingLastPathComponent().appendingPathComponent(
        "original-intent.json")
      XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
      let attached = try await make().status()
      XCTAssertEqual(attached?.state, .running)
      do {
        _ = try await make().recover(offered)
        XCTFail("Recovery was repeated")
      } catch is CLIFailure {}
      await cli.finish()
      let done = try await manager.status()
      XCTAssertEqual(done?.state, .completed)
      XCTAssertEqual(done?.workers.first?.mode, "ai")
      XCTAssertEqual(done?.workers.first?.officialRollbacks, 1)
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["one"], ["one"]])
    }

    func testNoRecoveryFromAmbiguousFailureOrChangedPause() async throws {
      let blocked = try await capacityFailure()
      XCTAssertTrue(blocked.mayRecover)
      let manager = try make()
      for condition in [RolloutFixture.Condition.noLeaseProof, .hasResult, .badFailureText] {
        await cli.inject(condition)
        let check = try await manager.status()
        XCTAssertFalse(check?.hasCapacityFailure ?? true)
      }
      for condition in [
        RolloutFixture.Condition.changedPause, .peerManual, .stale,
        .generationChanged, .oldReading, .staleHeartbeat, .busy, .activeRun, .assistance,
        .changedPolicy, .reusedKey, .duplicateNonce, .capacityRace,
      ] {
        await cli.inject(condition)
        do {
          _ = try await manager.recover(blocked)
          XCTFail("Unexpected recovery authority for \(condition)")
        } catch is CLIFailure {}
      }
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["one"]])
    }

    func testRecoveryBindsObservedPauseAcrossTransactionClockBoundary() async throws {
      await cli.inject(.changedPause)
      await cli.capability(false)
      let blocked = try await capacityFailure()
      XCTAssertTrue(blocked.mayRecover)
      XCTAssertEqual(blocked.recovery?.pausedAt, 961)
      let state = try await make().recover(blocked)
      XCTAssertEqual(state.state, .running)
      let requests = await cli.scopes
      XCTAssertEqual(requests, [["one"], ["one"]])
    }

    func testNoRecoveryAfterPauseChangesDuringPlanning() async throws {
      let blocked = try await capacityFailure()
      await cli.inject(.changedPauseAfterPlan)
      do {
        _ = try await make().recover(blocked)
        XCTFail("Accepted a superseded pause")
      } catch is CLIFailure {}
      let scopes = await cli.scopes
      XCTAssertEqual(scopes, [["one"]])
    }

    func testAlreadyCurrentServerAndProtectedRollback() async throws {
      await cli.finishFounder()
      await cli.makeCurrent("server")
      await cli.makeCurrent("one")
      let manager = try make()
      let fleet = try await manager.check()
      _ = try await manager.start(fleet)
      await cli.finish()
      await cli.inject(.extraRollback)
      let receipt = try await manager.status()
      XCTAssertEqual(receipt?.state, .running)
      XCTAssertEqual(receipt?.workers.last?.phase, "verifying")
      for _ in 0..<9 { _ = try await manager.status() }
      let waiting = try await manager.advance()
      XCTAssertEqual(waiting?.state, .blocked)
      await cli.inject(.none)
      let done = try await manager.status()
      XCTAssertEqual(done?.state, .completed)
      let applied = await cli.applied
      XCTAssertEqual(applied, ["two"])
    }
  }

  actor RolloutFixture: ProcessRunning {
    enum Condition {
      case draining, drainingWithPermit, drainExpired
      case drainPermit, drainChallenge, drainMessage, wrongDrainReason, wrongDrainStepReason,
        wrongDrainState, wrongDrainStep, wrongDrainID, drainChangedDuringPlan
      case changedBundle, reusedPreflight, reusedServerID
      case changedShortage, changedFailurePermit, shortageChangedDuringPlan, busyDuringPlan
      case invalidFleet, unavailableFleet, unsupportedVersion, transition
      case expiredPermit, blockedResume, duplicatePermit, secondFailure, replayedChallenge
      case changedPause, oldReading, staleHeartbeat, noLeaseProof, changedPolicy, reusedKey,
        duplicateNonce,
        capacityRace,
        badFailureText, hasResult, peerManual, changedPauseAfterPlan
      case none, modeChanged, generationChanged, wrongSource, wrongRoute, stale, busy,
        wrongIdentity, lostReply, blocked, extraRollback, assistance, activeRun,
        offlineManual, offlineAI, promotedDuringPlan, blockedWorker, changedProposal,
        reusedChallenge, wrongReceipt, waitingServer, badWorkerRoute, missingFlag, missingRetention
    }
    static let identity: JSONValue = .object([
      "state": .string("active"), "instance_id": .string("server"),
      "agent_id": .string("founder"), "generation": .integer(2),
    ])
    let old = String(repeating: "a", count: 40)
    let new = String(repeating: "b", count: 40)
    let hash = String(repeating: "1", count: 64)
    var applied: [String] = []
    var scopes: [[String]] = []
    var inventories = 0
    var supportsFollow: Bool?
    var supportsAutomatic: Bool?
    var workerReads = 0
    var fleetReads = 0
    var discoveries = 0
    func capability(_ supported: Bool?) { supportsFollow = supported }
    func autonomous(_ enabled: Bool = true) { supportsAutomatic = enabled }
    var calls = 0
    var plans = 0
    var applyCalls = 0
    var planPath: String?
    static let serverShortage =
      "Insufficient backup space before service shutdown (4400 MiB available, 4714 MiB budgeted). Free space and request a fresh upgrade."
    private enum ServerFailure { case expiry, capacity }
    private var serverFailures: [String: ServerFailure] = [:]
    func expireServerWait() {
      if let planPath { serverFailures[planPath] = .expiry }
      condition = .none
    }
    func failServerBackup() {
      if let planPath { serverFailures[planPath] = .capacity }
      condition = .none
    }
    var condition: Condition = .none
    var capacityMiB: Int64?
    var originalPlan: String?
    let originalID = "upgrade_" + String(repeating: "1", count: 32)
    let followerID = "upgrade_" + String(repeating: "3", count: 32)
    func diskFailure(free: Int64) {
      capacityMiB = free
      if originalPlan == nil { originalPlan = planPath }
    }
    var installed: Set<String> = []

    func inject(_ value: Condition) { condition = value }
    func finish() {
      if originalPlan != nil && scopes.count == 1 { return }
      if let id = scopes.last?.first(where: { !installed.contains($0) }) { installed.insert(id) }
    }
    func finishFounder() { installed.insert("founder") }
    func makeCurrent(_ id: String) { installed.insert(id) }

    private func agent(_ id: String) -> JSONValue {
      let paused = id == "one" && originalPlan != nil && !installed.contains(id)
      let manual =
        paused || (id == "two" && condition == .peerManual) || id == "founder"
        || (condition == .modeChanged && id == "one")
        || (id == "offline"
          && (condition == .offlineManual
            || (condition == .promotedDuringPlan && planPath == nil)))
      var fields: [String: JSONValue] = [
        "id": .string(id), "name": .string(id), "active": .bool(true),
        "mode": .string(manual ? "manual" : "ai"),
        "founder": .bool(id == "founder"), "revision": .integer(9),
      ]
      if paused {
        let changed =
          condition == .changedPause
          || (condition == .changedPauseAfterPlan && planPath != originalPlan)
        fields["mode_changed_at"] = .integer(changed ? 961 : 960)
        fields["mode_requested_by"] = .string("founder")
        fields["mode_reason"] = .string(
          "Temporary Founder-authorized upgrade " + originalID
            + "; prior AI intent will resume only after exact verified maintenance")
      }
      return .object(fields)
    }

    private var latest: String {
      if condition == .transition { return "0.3.94" }
      return supportsAutomatic == nil ? "0.3.93" : "0.3.95"
    }
    private func version(_ id: String) -> JSONValue {
      if condition == .transition { return .string(installed.contains(id) ? latest : "0.3.93") }
      let old = supportsAutomatic == nil || condition == .unsupportedVersion ? "0.3.92" : "0.3.94"
      return .string(installed.contains(id) ? latest : old)
    }
    private func commit(_ id: String) -> JSONValue { .string(installed.contains(id) ? new : old) }

    private func release(_ platform: JSONValue) -> JSONValue {
      .object([
        "version": .string(latest), "commit": .string(new), "platform": platform,
        "bundle_url": .string(
          "https://github.com/thtpark/fdn/releases/download/v\(latest)/fdn-\(latest)-\(platform.string!).zip"
        ),
        "bundle_sha256": .string(
          condition == .changedBundle ? String(repeating: "9", count: 64) : hash),
        "bundle_bytes": .integer(100),
      ])
    }

    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      calls += 1
      let argv = invocation.arguments
      guard argv.prefix(2) == ["--json", "--non-interactive"] else {
        throw CLIFailure.invalid("CLI")
      }
      let a = Array(argv.dropFirst(argv.contains("--operation-id") ? 6 : 4))
      if a[0] == "task" || a[0] == "session" || (a[0] == "agent" && a[1] != "identity")
        || (a[0] == "upgrade" && a[1] == "check" && a.contains("--input"))
      {
        workerReads += 1
      }
      let data: JSONValue
      switch a.first {
      case "session":
        data = condition == .assistance ? .array([.object([:])]) : .array([])
      case "task":
        if condition == .activeRun && a[4] == "paused" {
          data = .object([
            "items": .array([.object(["active_run": .object(["agent_id": .string("one")])])])
          ])
        } else {
          data = .object(["items": .array([.object(["status": .string("paused")])])])
        }
      case "status":
        let local: JSONValue = .object([
          "pending_invocations": .array([]),
          "work": .object(["pending_reports": .integer(condition == .busy ? 1 : 0)]),
          "session_fence": .object(["active": .bool(false)]),
        ])
        data = .object(["agent": agent("founder"), "local": local])
      case "agent":
        if a[1] == "identity" {
          var fields = Self.identity.object!
          if condition == .wrongIdentity { fields["generation"] = .integer(3) }
          data = .object(fields)
        } else if a[1] == "list" {
          var ids = ["one", "founder", "two"]
          if [.offlineManual, .offlineAI, .promotedDuringPlan].contains(condition) {
            ids.append("offline")
          }
          data = .array(ids.map(agent))
        } else if a[1] == "diagnose" {
          data = .object([
            "agent_id": .string(a[2]), "mode": .string("manual"),
            "stale": .bool(condition == .staleHeartbeat),
            "state": .string("paused"), "reason": .string("founder-paused"),
            "received_at": .integer(990),
            "health": .object([
              "mode": .string("manual"), "phase": .string("paused"),
              "pending_reports": .integer(0),
            ]),
          ])
        } else if a[1] == "environment" {
          var capacity: Int64 = a[2] == "one" ? 8_000_000_000 : 50_000_000_000
          if a[2] == "one", let capacityMiB {
            capacity = capacityMiB * 1_048_576
            if condition == .capacityRace, planPath != originalPlan { capacity = 0 }
          }
          let observation: JSONValue = .object([
            "system": .object(["os": .string("linux"), "architecture": .string("amd64")]),
            "disk": .object(["available_bytes": .integer(capacity)]),
          ])
          let computer: JSONValue = .object([
            "binding_id": .string(a[2]), "stale": .bool(condition == .stale),
            "generation": .integer(condition == .generationChanged ? 4 : 1),
            "received_at": .integer(condition == .oldReading ? 959 : 980),
            "observation": observation,
          ])
          data = .object([
            "agent_id": .string(a[2]), "server_observed_at": .integer(1000),
            "computers": .array(a[2] == "offline" ? [] : [computer]),
          ])
        } else {
          throw CLIFailure.invalid("Unexpected agent action")
        }
      case "upgrade":
        guard invocation.timeout == (a[1] == "fleet" ? 30 : 300) else {
          throw CLIFailure.invalid("Timeout")
        }
        data = try upgrade(a, operation: argv.contains("--operation-id") ? argv[5] : "")
      default: throw CLIFailure.invalid("Unexpected command")
      }
      let envelope: JSONValue = .object(["ok": .bool(true), "data": data, "warnings": .array([])])
      return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
    }

    private func upgrade(_ a: [String], operation: String) throws -> JSONValue {
      func load(_ path: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
      }
      func write(_ fields: [String: JSONValue], _ path: String) throws {
        try JSONValue.object(fields).encoded().write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      }
      var targets: [JSONValue] = []
      if a[1] == "fleet" {
        fleetReads += 1
        guard a == ["upgrade", "fleet"], condition != .unavailableFleet else {
          throw CLIFailure.invalid("Fleet unavailable")
        }
        return .object([
          "total": .integer(condition == .invalidFleet ? 1 : 10000),
          "current": .integer(8000), "verified": .integer(900), "waiting": .integer(700),
          "updating": .integer(200), "blocked": .integer(50), "manual": .integer(150),
        ])
      }
      if (a[1] == "plan" || a[1] == "check") && a.contains("--input") {
        guard a.last == "--via-foundation", a[2] == "--input" else {
          throw CLIFailure.invalid("Route")
        }
        targets = try load(a[3])["targets"]!.array!
      }
      if a[1] == "check" {
        if !targets.isEmpty {
          inventories += 1
        } else {
          guard a.count == 4, a[2] == "--platform" else { throw CLIFailure.invalid("Discovery") }
          discoveries += 1
        }
        let rows = targets.map { target -> JSONValue in
          var row = target.object!
          let id = row["target_id"]!.string!
          row["latest"] = release(row["platform"]!)
          row["version"] = version(id)
          row["commit"] = commit(id)
          row["upgrade_available"] = .bool(!installed.contains(id))
          if id != "server" && installed.contains(id)
            && !(condition == .missingRetention && id == "two")
          {
            row["official_rollbacks"] = .integer(condition == .extraRollback ? 2 : 1)
            row["protected_archives"] = .integer(id == "one" ? 1 : 0)
            row["current_rollback"] = .bool(true)
          }
          return .object(row)
        }
        var fields: [String: JSONValue] = [
          "foundation_version": version("server"), "foundation_commit": commit("server"),
          "foundation_upgrade_available": .bool(!installed.contains("server")),
          "targets": .array(rows),
          "local_version": version("founder"), "local_commit": commit("founder"),
          "latest": release(.string(targets.isEmpty ? a[3] : "darwin-arm64")),
        ]
        if let supportsFollow { fields["follow_server_supported"] = .bool(supportsFollow) }
        if condition == .transition && installed.isSuperset(of: ["server", "founder"]) {
          fields["autonomous_workers_supported"] = .bool(true)
        } else if let supportsAutomatic {
          fields["autonomous_workers_supported"] = .bool(supportsAutomatic)
        }
        return .object(fields)
      }
      if a[1] == "plan" {
        guard !targets.isEmpty, a[4] == "--output" else { throw CLIFailure.invalid("Plan") }
        plans += 1
        let path = a[5]
        planPath = path
        let retry = !serverFailures.isEmpty
        let replacing = originalPlan != nil || retry
        if condition == .drainChangedDuringPlan { condition = .drainPermit }
        if condition == .shortageChangedDuringPlan { condition = .changedShortage }
        if condition == .busyDuringPlan { condition = .busy }
        let replacementID =
          condition == .replayedChallenge
          ? followerID : "upgrade_" + String(repeating: "2", count: 32)
        let planID = replacing && condition != .reusedServerID ? replacementID : originalID
        let nonce = String(
          repeating: replacing && condition != .duplicateNonce ? "b" : "a", count: 43)
        let recipient = replacing && condition != .reusedKey ? "new-recipient" : "recipient"
        let items = targets.enumerated().map { index, target -> JSONValue in
          var route = target.object!
          route["via_foundation"] = .bool(true)
          if condition == .wrongRoute || (condition == .badWorkerRoute && index == 2) {
            route["helper"] = .string("/other-service")
          }
          let id = route["target_id"]!.string!
          let challenge: JSONValue = .object([
            "id": .string(planID + "." + String(index)), "target_id": .string(id),
            "role": route["role"]!, "instance_id": .string("server"),
            "nonce": .string(nonce), "expires_at": .integer(retry ? 2760 : 1860),
            "policy_sha256": .string(
              condition == .changedPolicy ? String(repeating: "2", count: 64) : hash),
            "current_version": version(id),
            "current_commit": condition == .wrongSource ? .string(new) : commit(id),
            "generation": .integer(1),
          ])
          let proposal: JSONValue = .object([
            "challenge": challenge, "release": release(route["platform"]!),
            "backup_recipient": .string(recipient),
          ])
          return .object([
            "target": .object(route), "proposal": proposal,
            "preflight_id": .string(
              "preflight_" + String(index)
                + String(
                  repeating: replacing && condition != .reusedPreflight ? "2" : "1", count: 31)),
          ])
        }
        let fields: [String: JSONValue] = [
          "id": .string(planID), "state": .string("planned"),
          "operation_id": .string(operation), "items": .array(items),
          "recovery_key": .string(path + ".agekey"),
          "instance_id": .string("server"), "founder_id": .string("founder"),
          "version": .integer(2),
          "backup_recipient": .string(recipient),
        ]
        try write(fields, path)
        return .object(["plan": .object(fields), "applied": .bool(false)])
      }
      var plan = try load(a[3]).object!
      let proposals = plan["items"]!.array!.map { $0["proposal"]! }
      let ids = proposals.map { $0["challenge"]!["target_id"]!.string! }
      let id = ids[0]
      if a[1] == "apply" {
        applyCalls += 1
        var flags = ["--rollout-window", "4h"] + (ids.count > 1 ? ["--follow-server"] : [])
        if supportsAutomatic == true {
          guard ids == ["server"] else { throw CLIFailure.invalid("Only the server is eligible") }
          flags.append("--automatic-workers")
          if condition != .missingFlag { plan["automatic_workers"] = .bool(true) }
          let packages = ["linux-amd64", "linux-arm64", "darwin-arm64"].map { release(.string($0)) }
          plan["worker_releases"] = .array(packages)
        }
        if let originalPlan {
          guard ids == ["one"], scopes == [["one"]] || scopes == [["server", "one", "two"]],
            a[3] != originalPlan
          else {
            throw CLIFailure.invalid("Recovery outside the original scope")
          }
          flags += ["--recover-from", originalPlan]
          plan["recovery_rollout_id"] = .string(originalID)
        }
        let serverRetry =
          supportsAutomatic == true && scopes == [["server"]]
          && serverFailures.count == 1 && serverFailures[a[3]] == nil
        guard Array(a.dropFirst(4)) == flags,
          originalPlan != nil || serverRetry || !applied.contains(id)
        else {
          throw CLIFailure.invalid("Unexpected repeat submission")
        }
        applied.append(id)
        scopes.append(ids)
        if ids.count > 1 && condition != .missingFlag { plan["follow_server"] = .bool(true) }
        plan["state"] = .string("rollout-submitting")
        plan["rollout_window_seconds"] = .integer(14400)
        try write(plan, a[3])
        throw CLIFailure(code: "unavailable", message: "Simulated dropped submit response.")
      }
      guard a[1] == "status", a.count == 4 else { throw CLIFailure.invalid("Status") }
      if condition == .lostReply {
        condition = .none
        throw CLIFailure(code: "not-found", message: "Waiting for receipt")
      }
      if let failure = serverFailures[a[3]] {
        var step: [String: JSONValue] = [
          "proposal": condition == .changedProposal ? .object([:]) : proposals[0]
        ]
        let reason: String
        switch failure {
        case .expiry:
          reason =
            "The server challenge expired while waiting for active work. No installation started or modes changed."
          step["state"] = .string("blocked")
          step["reason"] = .string(reason)
          if condition == .drainPermit { step["permit_sha256"] = .string(hash) }
          if condition == .drainChallenge {
            step["challenge_id"] = proposals[0]["challenge"]?["id"]
          }
          if condition == .drainMessage { step["message_id"] = .string("msg_original") }
        case .capacity:
          reason =
            "The native upgrade request ended with state failed. No modes were restored. Inspect the original request and target before authorizing more work."
          step["state"] = .string("failed")
          var shortage = Self.serverShortage
          if condition == .badFailureText { shortage += " modified" }
          if condition == .changedShortage {
            shortage = shortage.replacingOccurrences(of: "4400", with: "4300")
          }
          step["reason"] = .string(shortage)
          step["challenge_id"] =
            condition == .drainChallenge
            ? .string(followerID + ".0") : proposals[0]["challenge"]?["id"]
          if condition != .drainPermit {
            step["permit_sha256"] = .string(
              condition == .changedFailurePermit ? String(repeating: "2", count: 64) : hash)
          }
          if condition != .drainMessage {
            step["message_id"] = .string("message_" + String(repeating: "1", count: 32))
          }
        }
        if condition == .wrongDrainStep { step["state"] = .string("waiting") }
        if condition == .wrongDrainStepReason { step["reason"] = .string("Expired.") }
        if condition == .hasResult { step["result"] = .object([:]) }
        let created: Int64 = plan["id"]?.string == originalID ? 960 : 1860
        return .object([
          "rollout": .object([
            "id": condition == .wrongDrainID ? .string(followerID) : plan["id"]!,
            "founder_id": .string("founder"), "window_seconds": .integer(14400),
            "created_at": .integer(created), "expires_at": .integer(created + 14400),
            "state": .string(condition == .wrongDrainState ? "running" : "blocked"),
            "reason": .string(condition == .wrongDrainReason ? "Expired." : reason),
            "steps": .array([.object(step)]),
          ])
        ])
      }
      if [.draining, .drainingWithPermit, .drainExpired].contains(condition) {
        let blocked = condition == .drainExpired
        var step: [String: JSONValue] = [
          "proposal": proposals[0], "state": .string(blocked ? "blocked" : "waiting"),
        ]
        if condition == .drainingWithPermit { step["permit_sha256"] = .string(hash) }
        return .object([
          "rollout": .object([
            "id": plan["id"]!, "founder_id": .string("founder"),
            "window_seconds": .integer(14400), "created_at": .integer(960),
            "expires_at": .integer(15360), "state": .string(blocked ? "blocked" : "running"),
            "reason": .string(blocked ? "The server challenge expired." : ""),
            "steps": .array([.object(step)]),
          ])
        ])
      }
      let serverConfirmed = installed.contains("server") && condition != .waitingServer
      let steps = proposals.enumerated().map { index, proposal -> JSONValue in
        let current = ids[index]
        let hash = String(repeating: String(index + 1), count: 64)
        var step: [String: JSONValue] = ["proposal": proposal, "state": .string("executing")]
        if condition == .changedProposal && index == 1 { step["proposal"] = proposals[0] }
        if index > 0 && !serverConfirmed {
          step["state"] = .string("waiting")
        } else if a[3] == originalPlan
          && (current == "one" || current == "two" && condition == .secondFailure)
        {
          let reason =
            "Insufficient backup space before service shutdown (10808 MiB available, 13776 MiB budgeted). Free space and request a fresh upgrade."
          step["state"] = .string("failed")
          step["reason"] = .string(condition == .badFailureText ? reason + " modified" : reason)
          step["challenge_id"] =
            index == 0 || condition == .reusedChallenge
            ? proposal["challenge"]!["id"]! : .string(followerID + ".0")
          step["permit_sha256"] = .string(condition == .duplicatePermit ? self.hash : hash)
          step["message_id"] = .string("msg_original")
          if condition == .hasResult { step["result"] = .object([:]) }
        } else if current == "one" && [.expiredPermit, .blockedResume].contains(condition) {
          step["state"] = .string(condition == .expiredPermit ? "accepted" : "completed")
          step["reason"] = .string("Blocked. Inspect pause.")
        } else if condition == .blocked || (condition == .blockedWorker && current == "one") {
          step["state"] = .string("failed")
          step["reason"] = .string("Worker failed")
        } else if installed.contains(current) {
          let original = proposal["challenge"]!["id"]!
          let challenge =
            index == 0 || condition == .reusedChallenge
            ? original : JSONValue.string("upgrade_refreshed_" + current + ".0")
          step["state"] = .string("completed")
          step["reason"] = .string(
            condition == .waitingServer && index == 0
              ? "Final verification pending." : "Final verification passed.")
          step["challenge_id"] = challenge
          step["permit_sha256"] = .string(hash)
          step["result"] = .object([
            "challenge_id": condition == .wrongReceipt && index == 1 ? original : challenge,
            "permit_sha256": .string(hash),
            "backup_sha256": .string(hash), "resume_safe": .bool(true),
            "version": version(current), "commit": commit(current),
          ])
        }
        return .object(step)
      }
      var state = ids.allSatisfy(installed.contains) ? "completed" : "running"
      if condition == .blocked || (condition == .blockedWorker && installed.contains("two")) {
        state = "blocked"
      }
      if a[3] == originalPlan { state = "blocked" }
      return .object([
        "rollout": .object([
          "id": plan["id"]!, "founder_id": .string("founder"),
          "window_seconds": .integer(14400), "created_at": .integer(960), "state": .string(state),
          "reason": .string(
            a[3] == originalPlan && condition != .noLeaseProof
              ? "The first worker failed before Foundation issued a start lease. The original pauses remain in place."
              : "Failed."),
          "steps": .array(steps),
        ])
      ])
    }
  }
#endif
