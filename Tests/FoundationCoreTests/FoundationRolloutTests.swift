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
      let second = try await manager.advance()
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
      case none, modeChanged, generationChanged, wrongSource, wrongRoute, stale, busy,
        wrongIdentity, lostReply, blocked, extraRollback, assistance, activeRun,
        offlineManual, offlineAI, promotedDuringPlan
    }
    static let identity: JSONValue = .object([
      "state": .string("active"), "instance_id": .string("server"),
      "agent_id": .string("founder"), "generation": .integer(2),
    ])
    let old = String(repeating: "a", count: 40)
    let new = String(repeating: "b", count: 40)
    let hash = String(repeating: "1", count: 64)
    var applied: [String] = []
    var calls = 0
    var planPath: String?
    var condition: Condition = .none
    var installed: Set<String> = []

    func inject(_ value: Condition) { condition = value }
    func finish() { if let id = applied.last { installed.insert(id) } }
    func finishFounder() { installed.insert("founder") }
    func makeCurrent(_ id: String) { installed.insert(id) }

    private func agent(_ id: String) -> JSONValue {
      let manual =
        id == "founder" || (condition == .modeChanged && id == "one")
        || (id == "offline"
          && (condition == .offlineManual
            || (condition == .promotedDuringPlan && planPath == nil)))
      return .object([
        "id": .string(id), "name": .string(id), "active": .bool(true),
        "mode": .string(manual ? "manual" : "ai"),
        "founder": .bool(id == "founder"), "revision": .integer(9),
      ])
    }

    private func version(_ id: String) -> JSONValue {
      .string(installed.contains(id) ? "0.3.93" : "0.3.92")
    }
    private func commit(_ id: String) -> JSONValue { .string(installed.contains(id) ? new : old) }

    private func release(_ platform: JSONValue) -> JSONValue {
      .object([
        "version": .string("0.3.93"), "commit": .string(new), "platform": platform,
        "bundle_sha256": .string(hash), "bundle_bytes": .integer(100),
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
        } else if a[1] == "environment" {
          let capacity: Int64 = a[2] == "one" ? 8_000_000_000 : 50_000_000_000
          let observation: JSONValue = .object([
            "system": .object(["os": .string("linux"), "architecture": .string("amd64")]),
            "disk": .object(["available_bytes": .integer(capacity)]),
          ])
          let computer: JSONValue = .object([
            "binding_id": .string(a[2]), "stale": .bool(condition == .stale),
            "generation": .integer(condition == .generationChanged ? 4 : 1),
            "received_at": .integer(980),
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
        guard invocation.timeout == 300 else { throw CLIFailure.invalid("Timeout") }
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
      if (a[1] == "plan" || a[1] == "check") && a.count > 2 {
        guard a.last == "--via-foundation", a[2] == "--input" else {
          throw CLIFailure.invalid("Route")
        }
        targets = try load(a[3])["targets"]!.array!
      }
      if a[1] == "check" {
        let rows = targets.map { target -> JSONValue in
          var row = target.object!
          let id = row["target_id"]!.string!
          row["latest"] = release(row["platform"]!)
          row["version"] = version(id)
          row["commit"] = commit(id)
          row["upgrade_available"] = .bool(!installed.contains(id))
          if id != "server" && installed.contains(id) {
            row["official_rollbacks"] = .integer(condition == .extraRollback ? 2 : 1)
            row["protected_archives"] = .integer(id == "one" ? 1 : 0)
            row["current_rollback"] = .bool(true)
          }
          return .object(row)
        }
        return .object([
          "foundation_version": version("server"), "foundation_commit": commit("server"),
          "foundation_upgrade_available": .bool(!installed.contains("server")),
          "targets": .array(rows),
          "local_version": version("founder"), "local_commit": commit("founder"),
          "latest": release(.string("darwin-arm64")),
        ])
      }
      if a[1] == "plan" {
        guard targets.count == 1, a[4] == "--output" else { throw CLIFailure.invalid("Plan") }
        let path = a[5]
        planPath = path
        let planID = "upgrade_" + String(repeating: "1", count: 32)
        var route = targets[0].object!
        route["via_foundation"] = .bool(true)
        if condition == .wrongRoute { route["helper"] = .string("/other-service") }
        let id = route["target_id"]!.string!
        let challenge: JSONValue = .object([
          "id": .string(planID + ".0"), "target_id": .string(id),
          "role": route["role"]!, "instance_id": .string("server"),
          "current_version": version(id),
          "current_commit": condition == .wrongSource ? .string(new) : commit(id),
          "generation": .integer(1),
        ])
        let proposal: JSONValue = .object([
          "challenge": challenge, "release": release(route["platform"]!),
          "backup_recipient": .string("recipient"),
        ])
        let item: JSONValue = .object([
          "target": .object(route), "proposal": proposal, "preflight_id": .string("preflight_1"),
        ])
        let fields: [String: JSONValue] = [
          "id": .string(planID), "state": .string("planned"),
          "operation_id": .string(operation), "items": .array([item]),
          "recovery_key": .string(path + ".agekey"),
          "instance_id": .string("server"), "founder_id": .string("founder"),
          "version": .integer(2),
          "backup_recipient": .string("recipient"),
        ]
        try write(fields, path)
        return .object(["plan": .object(fields), "applied": .bool(false)])
      }
      var plan = try load(a[3]).object!
      let proposal = plan["items"]!.array![0]["proposal"]!
      let id = proposal["challenge"]!["target_id"]!.string!
      if a[1] == "apply" {
        guard a.suffix(2) == ["--rollout-window", "4h"], !applied.contains(id) else {
          throw CLIFailure.invalid("Unexpected repeat submission")
        }
        applied.append(id)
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
      var step: [String: JSONValue] = ["proposal": proposal, "state": .string("executing")]
      var state = "running"
      if condition == .blocked {
        state = "blocked"
        step["state"] = .string("failed")
      } else if installed.contains(id) {
        state = "completed"
        let challenge = proposal["challenge"]!["id"]!
        step["state"] = .string("completed")
        step["reason"] = .string("Final verification passed.")
        step["challenge_id"] = challenge
        step["permit_sha256"] = .string(hash)
        step["result"] = .object([
          "challenge_id": challenge, "permit_sha256": .string(hash),
          "backup_sha256": .string(hash), "resume_safe": .bool(true),
          "version": version(id), "commit": commit(id),
        ])
      }
      return .object([
        "rollout": .object([
          "id": plan["id"]!, "founder_id": .string("founder"),
          "window_seconds": .integer(14400), "state": .string(state),
          "steps": .array([.object(step)]),
        ])
      ])
    }
  }
#endif
