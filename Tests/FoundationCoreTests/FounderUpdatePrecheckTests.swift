#if os(macOS)
  import Darwin
  import Foundation
  import XCTest

  @testable import FoundationCore

  private struct HelperInvocationRecord: Decodable, Equatable {
    let home: String
    let args: [String]
  }

  private actor PrecheckCLIRunner: ProcessRunning {
    let rollout = RolloutFixture()
    let helperLogURL: URL
    var defaultIdentity: JSONValue
    var identitiesByConfig: [String: JSONValue] = [:]
    var failingConfigs: [String: CLIFailure] = [:]
    var identityConfigs: [String?] = []
    var allCommands: [([String], String?)] = []

    init(helperLogURL: URL, identity: JSONValue = RolloutFixture.identity) {
      self.helperLogURL = helperLogURL
      self.defaultIdentity = identity
    }

    func setDefaultIdentity(_ value: JSONValue) { defaultIdentity = value }
    func setIdentity(_ value: JSONValue, forConfig path: String) {
      identitiesByConfig[path] = value
    }
    func setFailure(_ failure: CLIFailure, forConfig path: String) {
      failingConfigs[path] = failure
    }

    private func helperCompletedApply() -> Bool {
      guard let raw = try? String(contentsOf: helperLogURL, encoding: .utf8) else { return false }
      return raw.split(separator: "\n").contains { line in
        guard
          let entry = try? JSONDecoder().decode(HelperInvocationRecord.self, from: Data(line.utf8)),
          let modeIndex = entry.args.firstIndex(of: "--mode"), modeIndex + 1 < entry.args.count
        else { return false }
        return entry.args[modeIndex + 1] == "apply"
      }
    }

    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      var args = invocation.arguments
      var configPath: String?
      if let idx = args.firstIndex(of: "--config"), idx + 1 < args.count {
        configPath = args[idx + 1]
        args.removeSubrange(idx...(idx + 1))
      }
      var dropCount = 4
      if args.contains("--operation-id") { dropCount += 2 }
      if args.contains("--expected-rev") { dropCount += 2 }
      let command = Array(args.dropFirst(min(dropCount, args.count)))
      allCommands.append((command, configPath))

      if helperCompletedApply() {
        await rollout.finishFounder()
      }

      if let configPath, let fault = failingConfigs[configPath] {
        let codes: [String: Int32] = [
          "invalid": 2, "not-found": 3, "permission-denied": 4, "conflict": 5,
          "prerequisite": 6, "unavailable": 7,
        ]
        let envelope: JSONValue = .object([
          "ok": .bool(false),
          "error": .object([
            "code": .string(fault.code),
            "message": .string(fault.message),
            "retryable": .bool(fault.retryable),
          ]),
          "warnings": .array([]),
        ])
        return ProcessOutput(stdout: try envelope.encoded(), exitStatus: codes[fault.code] ?? 6)
      }

      if command == ["agent", "identity"] {
        identityConfigs.append(configPath)
        let chosen = configPath.flatMap { identitiesByConfig[$0] } ?? defaultIdentity
        let envelope: JSONValue = .object([
          "ok": .bool(true), "data": chosen, "warnings": .array([]),
        ])
        return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
      }

      if command.first == "upgrade", command.contains("status") {
        await rollout.finish()
      }

      var opID: String?
      if let opIdx = args.firstIndex(of: "--operation-id"), opIdx + 1 < args.count {
        opID = args[opIdx + 1]
      }
      let timeout: Int
      if let tIdx = args.firstIndex(of: "--timeout"), tIdx + 1 < args.count,
        let parsed = Int(args[tIdx + 1])
      {
        timeout = parsed
      } else {
        timeout = invocation.timeout
      }
      let stripped = try Invocation(
        settings: ConnectionSettings(executable: invocation.settings.executable),
        command: command,
        input: invocation.input,
        timeout: timeout,
        operationID: opID,
        streaming: invocation.streaming
      )
      return try await rollout.run(stripped, onLine: onLine)
    }
  }

  @MainActor
  final class FounderUpdatePrecheckTests: XCTestCase {
    private var root: URL!
    private var homeDir: URL!
    private var helperURL: URL!
    private var helperLogURL: URL!
    private let oldCommit = String(repeating: "a", count: 40)
    private let newCommit = String(repeating: "b", count: 40)

    override func setUp() async throws {
      root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("FounderPrecheck-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      homeDir = root.appendingPathComponent("home", isDirectory: true)
      try FileManager.default.createDirectory(
        at: homeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      helperLogURL = root.appendingPathComponent("helper-calls.jsonl")
      helperURL = try makeStubHelper(in: root, logFile: helperLogURL)
    }

    override func tearDown() async throws {
      if let root, FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }

    @discardableResult
    private func writeWorkerConfig(prefix: URL, permissions: Int = 0o600) throws -> URL {
      let configDir = prefix.appendingPathComponent("config", isDirectory: true)
      try FileManager.default.createDirectory(
        at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var current = prefix
      while current.path != root.path && current.path != "/" {
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o700], ofItemAtPath: current.path)
        current = current.deletingLastPathComponent()
      }
      let file = configDir.appendingPathComponent("agent.json")
      let body = #"{"mode":"manual","provider":"codex"}"# + "\n"
      try Data(body.utf8).write(to: file)
      try FileManager.default.setAttributes(
        [.posixPermissions: permissions], ofItemAtPath: file.path)
      return file
    }

    private func makeStubHelper(in directory: URL, logFile: URL) throws -> URL {
      let scriptURL = directory.appendingPathComponent("FoundationFounderUpdate")
      let script = """
        #!/bin/sh
        set -eu
        umask 077
        log_path='\(logFile.path)'
        mode=''
        version=''
        commit=''
        args_json=''
        sep=''
        while [ "$#" -gt 0 ]; do
          arg="$1"
          args_json="${args_json}${sep}\\"${arg}\\""
          sep=','
          case "$arg" in
            --mode) mode="$2" ;;
            --version) version="$2" ;;
            --commit) commit="$2" ;;
          esac
          shift
        done
        printf '{"home":"%s","args":[%s]}\\n' "${HOME:-}" "$args_json" >> "$log_path"
        if [ "$mode" = "precheck" ]; then
          printf '{"phase":"checking","message":"Checking stub Founder."}\\n'
          printf '{"phase":"ready","message":"Founder is ready."}\\n'
        else
          printf '{"phase":"verifying","message":"Checking stub receipt."}\\n'
          printf '{"phase":"verified","message":"Founder and rollback verified.","version":"%s","commit":"%s","official_rollbacks":1,"protected_archives":0,"current_rollback":true}\\n' "$version" "$commit"
        fi
        """
      try Data(script.utf8).write(to: scriptURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
      return scriptURL
    }

    private func helperInvocations() throws -> [HelperInvocationRecord] {
      guard FileManager.default.fileExists(atPath: helperLogURL.path) else { return [] }
      let text = try String(contentsOf: helperLogURL, encoding: .utf8)
      return try text.split(separator: "\n").map { line in
        try JSONDecoder().decode(HelperInvocationRecord.self, from: Data(line.utf8))
      }
    }

    private func makeSnapshot(
      serverID: String = "server",
      founderID: String = "founder",
      generation: Int64? = 2,
      serverUpdated: Bool = false,
      founderUpdated: Bool = false
    ) -> FoundationUpdateSnapshot {
      var snap = FoundationUpdateSnapshot(
        server: .init(
          id: serverID, name: "Foundation", platform: "linux-amd64",
          version: serverUpdated ? "0.3.95" : "0.3.94",
          commit: serverUpdated ? newCommit : oldCommit,
          phase: serverUpdated ? "verified" : "available",
          needsUpdate: !serverUpdated, generation: 1),
        founder: .init(
          id: founderID, name: "Founder", platform: "darwin-arm64",
          version: founderUpdated ? "0.3.95" : "0.3.94",
          commit: founderUpdated ? newCommit : oldCommit,
          phase: founderUpdated ? "current" : "separate",
          needsUpdate: !founderUpdated, mode: "manual", generation: generation),
        workers: [],
        latestVersion: "0.3.95",
        latestCommit: newCommit,
        state: serverUpdated ? .current : .ready
      )
      snap.automaticWorkers = true
      return snap
    }

    private func assertNonSecretPrerequisite(
      _ message: String?, file: StaticString = #filePath, line: UInt = #line
    ) {
      guard let message else {
        XCTFail("Expected non-nil prerequisite failure message", file: file, line: line)
        return
      }
      XCTAssertFalse(message.isEmpty, file: file, line: line)
      XCTAssertFalse(
        message.contains("/"), "Message leaked a file path: \(message)", file: file, line: line)
      XCTAssertFalse(message.contains("\n"), file: file, line: line)
      XCTAssertLessThanOrEqual(message.count, 220, file: file, line: line)
    }

    func testEmptyConfigurationResolvesHomeDefaultAndCompletesUpdateEndToEnd() async throws {
      let defaultConfig = try writeWorkerConfig(
        prefix: homeDir.appendingPathComponent(".foundation", isDirectory: true))
      let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
      await cli.rollout.autonomous()
      let storeDir = root.appendingPathComponent("updates-store", isDirectory: true)
      try FileManager.default.createDirectory(
        at: storeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

      let settings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")
      let binding = try IdentityBinding(RolloutFixture.identity)
      let installer = FounderInstallation(
        binding: binding, settings: settings, executable: helperURL, runner: cli,
        environment: ["HOME": homeDir.path])
      let remote = FoundationRollout(
        settings: settings, binding: binding, root: storeDir, runner: cli)
      let center = FoundationUpdates(
        settings: settings, binding: binding, preview: false, source: remote,
        founder: installer, delay: .milliseconds(1))

      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertNil(center.failure)
      XCTAssertTrue(center.canStart)

      let approved = try XCTUnwrap(center.snapshot)
      await center.install(approved)

      XCTAssertNil(center.failure)
      XCTAssertTrue(center.upToDate)
      let invocations = try helperInvocations()
      XCTAssertEqual(invocations.count, 2)
      XCTAssertEqual(invocations[0].home, homeDir.path)
      XCTAssertTrue(invocations[0].args.contains("--mode"))
      XCTAssertTrue(invocations[0].args.contains("precheck"))
      XCTAssertTrue(invocations[0].args.contains(defaultConfig.path))
      XCTAssertTrue(invocations[0].args.contains("--server-only"))
      XCTAssertTrue(invocations[1].args.contains("apply"))
      XCTAssertTrue(invocations[1].args.contains(defaultConfig.path))

      let identityConfigs = await cli.identityConfigs
      XCTAssertTrue(identityConfigs.contains(defaultConfig.path))
    }

    func testEmptyConfigurationHonorsScopedWorkerConfigAndExplicitConfigurationOverridesBoth()
      async throws
    {
      let homeConfig = try writeWorkerConfig(
        prefix: homeDir.appendingPathComponent(".foundation", isDirectory: true))
      let scopedConfig = try writeWorkerConfig(
        prefix: root.appendingPathComponent("scoped-foundation", isDirectory: true))
      let explicitConfig = try writeWorkerConfig(
        prefix: root.appendingPathComponent("explicit-foundation", isDirectory: true))

      let wrongHomeIdentity: JSONValue = .object([
        "state": .string("active"), "instance_id": .string("other_server"),
        "agent_id": .string("other_founder"), "generation": .integer(99),
      ])
      let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
      await cli.setIdentity(wrongHomeIdentity, forConfig: homeConfig.path)
      await cli.setIdentity(RolloutFixture.identity, forConfig: scopedConfig.path)
      await cli.setIdentity(RolloutFixture.identity, forConfig: explicitConfig.path)

      let binding = try IdentityBinding(RolloutFixture.identity)
      let snapshot = makeSnapshot()
      let env = ["HOME": homeDir.path, "FDN_WORKER_CONFIG": scopedConfig.path]

      // Empty Connection configuration resolves FDN_WORKER_CONFIG rather than falling back to HOME.
      let emptySettings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")
      XCTAssertEqual(
        try emptySettings.resolvedWorkerConfiguration(environment: env), scopedConfig.path)
      let scopedInstaller = FounderInstallation(
        binding: binding, settings: emptySettings, executable: helperURL, runner: cli,
        environment: env)
      let scopedReport = try await scopedInstaller.run(.precheck, approved: snapshot) { _ in }
      XCTAssertEqual(scopedReport.phase, "ready")

      // Explicit Connection configuration keeps its existing behavior and overrides FDN_WORKER_CONFIG & HOME.
      let explicitSettings = ConnectionSettings(
        executable: "/fixture/agent-cli", configuration: explicitConfig.path)
      XCTAssertEqual(
        try explicitSettings.resolvedWorkerConfiguration(environment: env), explicitConfig.path)
      await cli.setIdentity(wrongHomeIdentity, forConfig: scopedConfig.path)
      let explicitInstaller = FounderInstallation(
        binding: binding, settings: explicitSettings, executable: helperURL, runner: cli,
        environment: env)
      let explicitReport = try await explicitInstaller.run(.precheck, approved: snapshot) { _ in }
      XCTAssertEqual(explicitReport.phase, "ready")

      let records = try helperInvocations()
      XCTAssertEqual(records.count, 2)
      XCTAssertTrue(records[0].args.contains(scopedConfig.path))
      XCTAssertTrue(records[1].args.contains(explicitConfig.path))

      // Unsupported or relative FDN_WORKER_CONFIG never falls back to HOME.
      await cli.setIdentity(RolloutFixture.identity, forConfig: homeConfig.path)
      for badScoped in [
        "relative/config/agent.json",
        root.appendingPathComponent("custom.json").path,
        root.appendingPathComponent("scoped-foundation/../scoped-foundation/config/agent.json")
          .path,
      ] {
        let badInstaller = FounderInstallation(
          binding: binding, settings: emptySettings, executable: helperURL, runner: cli,
          environment: ["HOME": homeDir.path, "FDN_WORKER_CONFIG": badScoped])
        do {
          _ = try await badInstaller.run(.precheck, approved: snapshot) { _ in }
          XCTFail("Expected refusal for unsupported FDN_WORKER_CONFIG: \(badScoped)")
        } catch let failure as CLIFailure {
          XCTAssertEqual(failure.code, "prerequisite")
          assertNonSecretPrerequisite(failure.message)
        }
      }
      XCTAssertEqual(try helperInvocations().count, 2)
    }

    func testMissingOrUnsafeConfigurationFailsPrecheckBeforeAnyInstallationAction() async throws {
      let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
      await cli.rollout.autonomous()
      let binding = try IdentityBinding(RolloutFixture.identity)
      let storeDir = root.appendingPathComponent("missing-config-store", isDirectory: true)
      try FileManager.default.createDirectory(
        at: storeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

      // 1. Empty Connection configuration when <HOME>/.foundation/config/agent.json does not exist.
      let emptySettings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")
      let missingDefaultInstaller = FounderInstallation(
        binding: binding, settings: emptySettings, executable: helperURL, runner: cli,
        environment: ["HOME": homeDir.path])
      let remote = FoundationRollout(
        settings: emptySettings, binding: binding, root: storeDir, runner: cli)
      let center = FoundationUpdates(
        settings: emptySettings, binding: binding, preview: false, source: remote,
        founder: missingDefaultInstaller, delay: .milliseconds(1))
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      let approved = try XCTUnwrap(center.snapshot)
      await center.install(approved)

      assertNonSecretPrerequisite(center.failure)
      let scopes = await cli.rollout.scopes
      let applied = await cli.rollout.applied
      XCTAssertTrue(scopes.isEmpty, "Precheck failure must stop before submitting server rollout")
      XCTAssertTrue(applied.isEmpty)
      XCTAssertTrue(try helperInvocations().isEmpty)

      // 2. Missing explicit configuration, missing HOME, world-readable config, and symlinked config.
      let missingExplicit = ConnectionSettings(
        executable: "/fixture/agent-cli",
        configuration: root.appendingPathComponent("absent/config/agent.json").path)
      let groupReadable = try writeWorkerConfig(
        prefix: root.appendingPathComponent("readable", isDirectory: true), permissions: 0o644)
      let realTarget = try writeWorkerConfig(
        prefix: root.appendingPathComponent("real-target", isDirectory: true))
      let symlinkDir = root.appendingPathComponent("symlink-prefix/config", isDirectory: true)
      try FileManager.default.createDirectory(
        at: symlinkDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: symlinkDir.deletingLastPathComponent().path)
      let symlinkConfig = symlinkDir.appendingPathComponent("agent.json")
      try FileManager.default.createSymbolicLink(at: symlinkConfig, withDestinationURL: realTarget)

      let invalidInstallers: [FounderInstallation] = [
        FounderInstallation(
          binding: binding, settings: missingExplicit, executable: helperURL, runner: cli,
          environment: ["HOME": homeDir.path]),
        FounderInstallation(
          binding: binding, settings: emptySettings, executable: helperURL, runner: cli,
          environment: [:]),
        FounderInstallation(
          binding: binding,
          settings: ConnectionSettings(
            executable: "/fixture/agent-cli", configuration: groupReadable.path),
          executable: helperURL, runner: cli, environment: ["HOME": homeDir.path]),
        FounderInstallation(
          binding: binding,
          settings: ConnectionSettings(
            executable: "/fixture/agent-cli", configuration: symlinkConfig.path),
          executable: helperURL, runner: cli, environment: ["HOME": homeDir.path]),
      ]

      for candidate in invalidInstallers {
        do {
          _ = try await candidate.run(.precheck, approved: approved) { _ in }
          XCTFail("Expected precheck prerequisite failure")
        } catch let failure as CLIFailure {
          XCTAssertEqual(failure.code, "prerequisite")
          assertNonSecretPrerequisite(failure.message)
        }
      }
      XCTAssertTrue(try helperInvocations().isEmpty)
    }

    func testPrecheckRejectsWrongInstanceFounderComputerOrGenerationBeforeInstallation()
      async throws
    {
      let configFile = try writeWorkerConfig(
        prefix: homeDir.appendingPathComponent(".foundation", isDirectory: true))
      let settings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")
      let binding = try IdentityBinding(RolloutFixture.identity)

      // 1. Snapshot/binding mismatches block both canStart and FounderInstallation.run.
      for badSnapshot in [
        makeSnapshot(serverID: "wrong_instance"),
        makeSnapshot(founderID: "wrong_founder"),
        makeSnapshot(generation: 99),
      ] {
        let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
        let installer = FounderInstallation(
          binding: binding, settings: settings, executable: helperURL, runner: cli,
          environment: ["HOME": homeDir.path])
        do {
          _ = try await installer.run(.precheck, approved: badSnapshot) { _ in }
          XCTFail("Expected mismatch refusal")
        } catch let failure as CLIFailure {
          XCTAssertEqual(failure.code, "prerequisite")
          assertNonSecretPrerequisite(failure.message)
        }
      }

      // 2. Resolved configuration reporting a different instance, Founder, computer, generation, or inactive state
      // fails during precheck before any server rollout or local helper invocation.
      let mismatchedIdentities: [JSONValue] = [
        .object([
          "state": .string("active"), "instance_id": .string("other_instance"),
          "agent_id": .string("founder"), "generation": .integer(2),
        ]),
        .object([
          "state": .string("active"), "instance_id": .string("server"),
          "agent_id": .string("other_founder"), "generation": .integer(2),
        ]),
        .object([
          "state": .string("active"), "instance_id": .string("server"),
          "agent_id": .string("founder"), "device_id": .string("device_secondary_mac"),
          "generation": .integer(2),
        ]),
        .object([
          "state": .string("active"), "instance_id": .string("server"),
          "agent_id": .string("founder"), "generation": .integer(3),
        ]),
        .object([
          "state": .string("revoked"), "instance_id": .string("server"),
          "agent_id": .string("founder"), "generation": .integer(2),
        ]),
      ]

      for badIdentity in mismatchedIdentities {
        let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
        await cli.rollout.autonomous()
        let storeDir = root.appendingPathComponent(
          "mismatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
          at: storeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let remote = FoundationRollout(
          settings: settings, binding: binding, root: storeDir, runner: cli)
        let installer = FounderInstallation(
          binding: binding, settings: settings, executable: helperURL, runner: cli,
          environment: ["HOME": homeDir.path])
        let center = FoundationUpdates(
          settings: settings, binding: binding, preview: false, source: remote,
          founder: installer, delay: .milliseconds(1))
        center.refresh()
        for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
        let approved = try XCTUnwrap(center.snapshot)
        XCTAssertTrue(center.canStart)

        // Inject the mismatch on the resolved configuration file before install runs precheck.
        await cli.setIdentity(badIdentity, forConfig: configFile.path)
        await center.install(approved)

        assertNonSecretPrerequisite(center.failure)
        XCTAssertFalse(center.upToDate)
        let scopes = await cli.rollout.scopes
        XCTAssertTrue(scopes.isEmpty, "Mismatched precheck must stop before server start")
        XCTAssertTrue(try helperInvocations().isEmpty)
      }
    }

    func testSecondaryFounderPreservesServerOnlyFlowAndNeverOffersOrRunsLocalInstall() async throws
    {
      _ = try writeWorkerConfig(
        prefix: homeDir.appendingPathComponent(".foundation", isDirectory: true))
      let secondaryIdentity: JSONValue = .object([
        "state": .string("active"), "instance_id": .string("server"),
        "agent_id": .string("founder"), "device_id": .string("device_secondary_mac"),
        "generation": .integer(2),
      ])
      let secondaryBinding = try IdentityBinding(secondaryIdentity)
      XCTAssertTrue(secondaryBinding.isSecondaryDevice)
      XCTAssertFalse(secondaryBinding.isOriginalComputer)

      let cli = PrecheckCLIRunner(helperLogURL: helperLogURL, identity: secondaryIdentity)
      await cli.rollout.autonomous()
      let settings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")

      // Direct FounderInstallation precheck always refuses a secondary Founder device before helper execution.
      let directInstaller = FounderInstallation(
        binding: secondaryBinding, settings: settings, executable: helperURL, runner: cli,
        environment: ["HOME": homeDir.path])
      do {
        _ = try await directInstaller.run(.precheck, approved: makeSnapshot()) { _ in }
        XCTFail("Expected secondary Founder device refusal")
      } catch let failure as CLIFailure {
        XCTAssertEqual(failure.code, "prerequisite")
        assertNonSecretPrerequisite(failure.message)
      }
      XCTAssertTrue(try helperInvocations().isEmpty)

      // FoundationUpdates on a secondary Founder device preserves the server-only flow without needing a helper.
      let storeDir = root.appendingPathComponent("secondary-store", isDirectory: true)
      try FileManager.default.createDirectory(
        at: storeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      let remote = FoundationRollout(
        settings: settings, binding: secondaryBinding, root: storeDir, runner: cli)
      let center = FoundationUpdates(
        settings: settings, binding: secondaryBinding, preview: false, source: remote,
        founder: nil, delay: .milliseconds(1))

      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertNil(center.failure)
      XCTAssertTrue(center.isSecondaryFounderDevice)
      XCTAssertFalse(center.needsLocalHelper)
      XCTAssertTrue(
        center.canStart, "Server-only update must remain available on secondary Founder")
      XCTAssertEqual(center.targets[1].phase, "manual-device")

      let approved = try XCTUnwrap(center.snapshot)
      await center.install(approved)

      XCTAssertNil(center.failure)
      let scopes = await cli.rollout.scopes
      XCTAssertEqual(scopes, [["server"]])
      XCTAssertTrue(try helperInvocations().isEmpty)
      XCTAssertTrue(center.remoteUpToDate)
      XCTAssertFalse(
        center.upToDate, "Secondary device cannot claim original Founder is up to date")
      XCTAssertFalse(center.canStart, "Secondary device must not offer local Founder installation")

      // Refreshing again when server is already current never offers local Founder installation.
      center.refresh()
      for _ in 0..<500 where center.checking { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertNil(center.failure)
      XCTAssertTrue(center.remoteUpToDate)
      XCTAssertFalse(center.upToDate)
      XCTAssertFalse(center.canStart)
      let currentSnapshot = try XCTUnwrap(center.snapshot)
      await center.install(currentSnapshot)
      let scopesAfter = await cli.rollout.scopes
      XCTAssertEqual(scopesAfter, [["server"]])
    }

    func testUnavailableHelperAndPreviewModeNeverInvokeUpdaterOrRollout() async throws {
      _ = try writeWorkerConfig(
        prefix: homeDir.appendingPathComponent(".foundation", isDirectory: true))
      let settings = ConnectionSettings(executable: "/fixture/agent-cli", configuration: "")
      let originalBinding = try IdentityBinding(RolloutFixture.identity)
      let cli = PrecheckCLIRunner(helperLogURL: helperLogURL)
      await cli.rollout.autonomous()

      // Non-existent, non-executable, group-writable, and symlinked helpers are rejected.
      let nonExec = root.appendingPathComponent("nonexec-helper")
      try Data("stub".utf8).write(to: nonExec)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nonExec.path)

      let groupWritable = root.appendingPathComponent("writable-helper")
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: groupWritable)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o775], ofItemAtPath: groupWritable.path)

      let linkedHelper = root.appendingPathComponent("linked-helper")
      try FileManager.default.createSymbolicLink(at: linkedHelper, withDestinationURL: helperURL)

      for candidate in [
        nil,
        root.appendingPathComponent("missing-helper"),
        nonExec,
        groupWritable,
        linkedHelper,
      ] {
        if let candidate {
          XCTAssertNil(FounderInstallation.validatedExecutable(candidate))
        }
        let installer = FounderInstallation(
          binding: originalBinding, settings: settings, executable: candidate, runner: cli,
          environment: ["HOME": homeDir.path])
        do {
          _ = try await installer.run(.precheck, approved: makeSnapshot()) { _ in }
          XCTFail("Expected unavailable helper refusal")
        } catch let failure as CLIFailure {
          XCTAssertEqual(failure.code, "prerequisite")
          assertNonSecretPrerequisite(failure.message)
        }
      }

      // Preview mode on both original and secondary Founder bindings never starts or flags missing helper.
      let secondaryBinding = try IdentityBinding(
        .object([
          "state": .string("active"), "instance_id": .string("server"),
          "agent_id": .string("founder"), "device_id": .string("device_secondary_mac"),
          "generation": .integer(2),
        ]))
      for binding in [originalBinding, secondaryBinding] {
        let storeDir = root.appendingPathComponent(
          "preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
          at: storeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let remote = FoundationRollout(
          settings: settings, binding: binding, root: storeDir, runner: cli)
        let previewCenter = FoundationUpdates(
          settings: settings, binding: binding, preview: true, source: remote, founder: nil)
        previewCenter.refresh()
        XCTAssertFalse(previewCenter.needsLocalHelper)
        XCTAssertFalse(previewCenter.canStart)
        await previewCenter.install(try XCTUnwrap(previewCenter.snapshot))
      }

      let commands = await cli.allCommands
      XCTAssertTrue(commands.isEmpty)
      XCTAssertTrue(try helperInvocations().isEmpty)
    }
  }
#endif
