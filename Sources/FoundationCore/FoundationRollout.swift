#if os(macOS)
  import CryptoKit
  import Darwin
  import Foundation

  public enum FoundationUpdateState: String, Sendable, Codable {
    case ready, current, running, blocked, completed
  }

  /// Independent of the Founder's approval. A report is a partition of enrolled
  /// workers, never a list of installation targets or a condition for submission.
  public struct FoundationFleetStatus: Sendable, Equatable {
    public let total, current, verified, waiting, updating, blocked, manual: Int64

    init(_ data: JSONValue) throws {
      func count(_ name: String) throws -> Int64 {
        let value = try data.requiredInteger(name)
        try require((0...Int64(Int32.max)).contains(value), "Invalid worker count.")
        return value
      }
      total = try count("total")
      current = try count("current")
      verified = try count("verified")
      waiting = try count("waiting")
      updating = try count("updating")
      blocked = try count("blocked")
      manual = try count("manual")
      try require(
        total == current + verified + waiting + updating + blocked + manual,
        "Incomplete worker counts.")
    }
  }

  public struct FoundationUpdateTarget: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public var name: String
    public var platform: String
    public var version: String
    public var commit: String
    public var phase: String
    public var needsUpdate: Bool
    public var officialRollbacks: Int?
    public var protectedArchives: Int?
    public var currentRollback: Bool?
    public var mode: String?
    public var generation: Int64?

    public init(
      id: String, name: String, platform: String, version: String, commit: String, phase: String,
      needsUpdate: Bool = false, officialRollbacks: Int? = nil, protectedArchives: Int? = nil,
      currentRollback: Bool? = nil, mode: String? = nil, generation: Int64? = nil
    ) {
      self.id = id
      self.name = name
      self.platform = platform
      self.version = version
      self.commit = commit
      self.phase = phase
      self.needsUpdate = needsUpdate
      self.officialRollbacks = officialRollbacks
      self.protectedArchives = protectedArchives
      self.currentRollback = currentRollback
      self.mode = mode
      self.generation = generation
    }
  }

  // A failed pre-lease worker has a specific, temporary pause. No other
  // manual account or blocked request is eligible for the recovery control.
  struct WorkerRecovery: Codable, Sendable, Equatable {
    let planID, targetID, permit, messageID: String
    var challengeID: String?
    var pausedAt: Int64
    let originalMiB, budgetMiB: Int64
    var minimumMiB: Int64 { budgetMiB + 1025 }

    static func shortage(_ message: String) -> (Int64, Int64)? {
      let format =
        /Insufficient backup space before service shutdown \(([0-9]{1,13}) MiB available, ([0-9]{1,13}) MiB budgeted\)\. Free space and request a fresh upgrade\./
      guard let match = message.wholeMatch(of: format),
        let available = Int64(match.1), let needed = Int64(match.2),
        String(available) == match.1, String(needed) == match.2,
        available < needed
      else { return nil }
      return (available, needed)
    }
  }

  // Compare the exact terminal observation that the Founder saw, even when
  // two failures could otherwise look like the same request for the same build.
  struct ServerRetryProof: Codable, Sendable, Equatable {
    enum Cause: String, Codable { case expiredWait, backupSpace }
    let planID: String
    let cause: Cause
    let recordDigest: Data
  }

  public struct FoundationUpdateSnapshot: Sendable, Codable, Equatable {
    public var server: FoundationUpdateTarget
    public var founder: FoundationUpdateTarget
    public var workers: [FoundationUpdateTarget]
    // Display only. Manual accounts have no implicit authority to receive maintenance.
    public var manualAccounts: [String]?
    // Optional so existing single-target journals always retain their original semantics.
    public var followServer: Bool?
    public var automaticWorkers: Bool?
    // An older receiver must first install the release that adds self-updates.
    // This is only a presentation hint. Authority comes from discovery or the
    // saved request, never from a prospective version number.
    public var isAgentTransition: Bool {
      guard automaticWorkers != true, followServer != true,
        (try? versionLess(latestVersion, automaticWorkerVersion)) == false
      else { return false }
      return [server, founder].contains {
        (try? versionLess($0.version, automaticWorkerVersion)) == true
      }
        || workers.contains {
          (try? versionLess($0.version, automaticWorkerVersion)) == true
        }
    }
    var delegatesAfterServer: Bool { automaticWorkers == true || followServer == true }
    var recovery: WorkerRecovery?
    var freeMiB: Int64?
    public var mayRecover: Bool {
      guard state == .blocked, inventoryComplete, let recovery, let freeMiB else { return false }
      return freeMiB >= recovery.minimumMiB
    }
    public var hasCapacityFailure: Bool { recovery != nil && state == .blocked }
    // Display hints only. Neither the Mac clock nor a saved observation can
    // establish that a server request expired before dispatch.
    public internal(set) var serverStartDeadline: Int64?
    var serverRetry: ServerRetryProof?
    public var canRetryServer: Bool {
      guard state == .blocked, automaticWorkers == true, followServer != true,
        server.needsUpdate, workers.isEmpty, founder.mode == "manual",
        inventoryComplete, let serverRetry
      else { return false }
      return server.phase == (serverRetry.cause == .expiredWait ? "blocked" : "failed")
    }
    public var canRetryServerWait: Bool {
      canRetryServer && serverRetry?.cause == .expiredWait
    }
    public var latestVersion: String
    public var latestCommit: String
    public var state: FoundationUpdateState
    public var message: String?
    public var inventoryComplete: Bool
    public var canStart: Bool {
      inventoryComplete && state == .ready && founder.mode == "manual"
        && (server.needsUpdate || workers.contains(where: \.needsUpdate))
    }

    public init(
      server: FoundationUpdateTarget, founder: FoundationUpdateTarget,
      workers: [FoundationUpdateTarget], latestVersion: String, latestCommit: String,
      state: FoundationUpdateState, message: String? = nil, inventoryComplete: Bool = true
    ) {
      self.server = server
      self.founder = founder
      self.workers = workers
      self.latestVersion = latestVersion
      self.latestCommit = latestCommit
      self.state = state
      self.message = message
      self.inventoryComplete = inventoryComplete
    }

    fileprivate var remote: [FoundationUpdateTarget] { [server] + workers }
    fileprivate mutating func mark(_ id: String, _ phase: String) {
      if server.id == id { server.phase = phase }
      if let i = workers.firstIndex(where: { $0.id == id }) { workers[i].phase = phase }
    }

    fileprivate mutating func verified(_ id: String) {
      let version = latestVersion
      let commit = latestCommit
      func update(_ target: inout FoundationUpdateTarget) {
        target.phase = "verified"
        target.version = version
        target.commit = commit
        target.needsUpdate = false
        // Only a new receiver inventory can report retention after activation.
        target.officialRollbacks = nil
        target.protectedArchives = nil
        target.currentRollback = nil
      }
      if server.id == id { update(&server) }
      if let i = workers.firstIndex(where: { $0.id == id }) { update(&workers[i]) }
    }
  }

  /// The CLI owns release discovery, private recovery keys and all maintenance authority.
  /// New servers receive one server-only approval. Older approvals keep their
  /// exact scope and protocol across upgrades. The Founder only installs locally.
  public actor FoundationRollout {
    private let settings: ConnectionSettings
    private let binding: IdentityBinding
    private let serverPlatform: String
    private let runner: any ProcessRunning
    private let root: URL
    private var retentionChecks: [String: Int] = [:]
    // Never restore this from disk. A reopened app rechecks the native Founder receipt.
    private var confirmedFounderOperation: String?

    public init(
      settings: ConnectionSettings, binding: IdentityBinding, serverPlatform: String = "linux-amd64"
    ) {
      self.init(
        settings: settings, binding: binding, serverPlatform: serverPlatform,
        root: PrivateStore.defaultRoot, runner: NativeProcessRunner())
    }

    init(
      settings: ConnectionSettings, binding: IdentityBinding,
      serverPlatform: String = "linux-amd64",
      root: URL, runner: any ProcessRunning
    ) {
      self.settings = settings
      self.binding = binding
      self.serverPlatform = serverPlatform
      self.runner = runner
      self.root = root
    }

    private typealias Snapshot = FoundationUpdateSnapshot
    private typealias Target = FoundationUpdateTarget
    private struct Inventory {
      let snapshot: Snapshot
      let releases: [String: JSONValue]
      let freeBytes: [String: Int64]
    }

    private struct Inspection {
      let snapshot: Snapshot
      var inventory: Inventory?
    }

    func confirmFounder(_ receipt: FounderInstallation.Report) throws {
      let store = try journal()
      defer { store.unlock() }
      guard !binding.isSecondaryDevice, let request = try store.pending(),
        request.snapshot.delegatesAfterServer, request.snapshot.founder.needsUpdate
      else {
        throw CLIFailure.invalid("The original Foundation request is unavailable.")
      }
      try receipt.validate(for: request.snapshot, mode: .status)
      confirmedFounderOperation = request.operation
    }

    // Keep one local diagnostic for checks that stop before a plan exists. No
    // commands, identifiers, paths or CLI output. Never read for authorization.
    private enum CheckStage: String {
      case founder, release, roster, computers, inventory, ready
    }

    private func saveCheckStage(_ stage: CheckStage) throws {
      guard !Task.isCancelled else { return }
      let folder = try directory()
      let temp = folder.appendingPathComponent(UUID().uuidString)
      let last = folder.appendingPathComponent("last-check.json")
      try privateWrite(JSONEncoder().encode(["stage": stage.rawValue]), temp)
      if rename(temp.path, last.path) != 0 { try? FileManager.default.removeItem(at: temp) }
    }

    public func versions() async throws -> FoundationUpdateSnapshot {
      var stage = CheckStage.founder
      defer { try? saveCheckStage(stage) }
      let founder = try await authority()
      stage = .release
      let snapshot = try await discover(founder).snapshot
      if snapshot.inventoryComplete { stage = .ready }
      return snapshot
    }

    public func fleet() async throws -> FoundationFleetStatus {
      try await FoundationFleetStatus(command(["upgrade", "fleet"]))
    }

    public func check(requireAutomatic: Bool = false) async throws -> FoundationUpdateSnapshot {
      if let pending = try await status() { return pending }
      return try await inventory(scope: requireAutomatic ? .server : .discover).snapshot
    }

    /// Does not create, apply or resume an installation. A missing journal requires
    /// no CLI or network request. Interrupted requests are always observed by ID.
    public func status() async throws -> FoundationUpdateSnapshot? {
      let store = try journal()
      defer { store.unlock() }
      guard let request = try store.pending() else { return nil }
      return try await inspect(request, store).snapshot
    }

    public func start(_ approved: FoundationUpdateSnapshot) async throws -> FoundationUpdateSnapshot
    {
      try require(approved.canStart, "Refresh the complete inventory as the manual Founder.")
      let store = try journal()
      defer { store.unlock() }
      let fresh: Inventory
      if let pending = try store.pending() {
        let verified = try await inspect(pending, store)
        guard verified.snapshot.canStart, let inventory = verified.inventory else {
          return verified.snapshot
        }
        fresh = inventory
      } else {
        fresh = try await inventory(scope: approved.automaticWorkers == true ? .server : .discover)
      }
      try match(approved, fresh.snapshot)
      try require(
        approved.followServer == fresh.snapshot.followServer
          && approved.automaticWorkers == fresh.snapshot.automaticWorkers,
        "The server update capability changed. Check versions again.")
      return try await submit(fresh, store)
    }

    /// Called only while the original explicit, user-initiated update is active.
    /// On relaunch use status() and show the verified remaining scope for review.
    public func advance() async throws -> FoundationUpdateSnapshot? {
      let store = try journal()
      defer { store.unlock() }
      guard let request = try store.pending() else { return nil }
      let verified = try await inspect(request, store)
      // inspect has just validated the same live inventory, including original
      // modes and generation. Reuse it only under this lock, never across polls.
      guard verified.snapshot.canStart, let inventory = verified.inventory else {
        return verified.snapshot
      }
      return try await submit(inventory, store)
    }

    private func command(_ args: [String], operation: String? = nil) async throws -> JSONValue {
      try Task.checkCancellation()
      let invocation = try Invocation(
        settings: settings, command: args,
        timeout: args.first == "upgrade" && args != ["upgrade", "fleet"] ? 300 : 30,
        operationID: operation)
      let output = try await runner.run(invocation, onLine: nil)
      return try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus).data
    }

    private func authority(forWrite: Bool = false) async throws -> AgentSnapshot {
      let identity = try await command(["agent", "identity"])
      try require(
        try IdentityBinding(identity) == binding && identity["state"]?.string == "active",
        "The connected Founder identity has changed.")
      let status = try await command(["status"])
      let me = try AgentSnapshot(status["agent"] ?? .null)
      try require(
        me.id == binding.agentID && me.active && me.founder, "An active Founder is required.")
      if forWrite {
        let local = status["local"]
        try require(
          me.mode == "manual" && local?["pending_invocations"]?.array?.isEmpty == true
            && local?["work"]?["pending_reports"]?.integer == 0
            && local?["session_fence"]?["active"]?.boolean == false,
          "Wait for Founder activity to finish and use manual mode.")
      }
      return me
    }

    private func summary(_ data: JSONValue, _ actor: AgentSnapshot) throws -> Snapshot {
      let latest = data["latest"] ?? .null
      let version = try latest.requiredString("version")
      let commit = try latest.requiredString("commit")
      let server = try target(
        binding.instanceID, "Foundation", serverPlatform, nil, 1,
        data.requiredString("foundation_version"), data.requiredString("foundation_commit"),
        version, commit)
      try require(
        data["foundation_upgrade_available"]?.boolean == server.needsUpdate,
        "The server version and update availability disagree.")
      var founder = try target(
        binding.agentID, actor.name, "darwin-arm64", actor.mode, binding.generation,
        data.requiredString("local_version"), data.requiredString("local_commit"),
        version, commit)
      if founder.needsUpdate {
        founder.phase = binding.isSecondaryDevice ? "manual-device" : "separate"
      }
      return Snapshot(
        server: server, founder: founder, workers: [], latestVersion: version,
        latestCommit: commit, state: server.needsUpdate ? .ready : .current,
        inventoryComplete: false)
    }

    private func target(
      _ id: String, _ name: String, _ platform: String, _ mode: String?, _ generation: Int64,
      _ version: String, _ source: String, _ latest: String, _ commit: String
    ) throws -> Target {
      let upgrade = try versionLess(version, latest)
      try require(
        hex(source, 40) && hex(commit, 40) && (upgrade || version == latest && source == commit),
        "\(name) is ahead of the release or has a different source. Refresh before updating.")
      return Target(
        id: id, name: name, platform: platform, version: version, commit: source,
        phase: upgrade ? "available" : "current", needsUpdate: upgrade, mode: mode,
        generation: generation)
    }

    private func roster(recovering pause: WorkerRecovery? = nil, readingPause: Bool = false)
      async throws -> (
        workers: [AgentSnapshot], manual: [String]
      )
    {
      let people = try await command(["agent", "list"])
      let agents = try (people.array ?? []).map(AgentSnapshot.init).filter(\.active)
      if let pause {
        let reason =
          "Temporary Founder-authorized upgrade " + pause.planID
          + "; prior AI intent will resume only after exact verified maintenance"
        guard let agent = agents.first(where: { $0.id == pause.targetID }),
          !agent.founder, agent.mode == "manual",
          agent.raw["mode_requested_by"]?.string == binding.agentID,
          agent.raw["mode_reason"]?.string == reason,
          let stamp = agent.raw["mode_changed_at"]?.integer, stamp >= pause.pausedAt,
          stamp == pause.pausedAt || (readingPause && stamp - pause.pausedAt == 1)
        else {
          throw CLIFailure.invalid("The original worker pause could not be verified.")
        }
      }
      let workers = agents.filter { !$0.founder && ($0.mode == "ai" || $0.id == pause?.targetID) }
      try require(
        workers.count < 32 && Set(agents.map(\.id)).count == agents.count
          && agents.filter(\.founder).map(\.id) == [binding.agentID]
          && agents.allSatisfy({ $0.id != binding.instanceID && validID($0.id) }),
        "The enrolled roster is missing, ambiguous or exceeds 32 remote targets.")
      // The agent directory includes human and inactive manual profiles. Decide scope
      // from mode before polling any computers. A stale AI worker must still block.
      let manual = agents.filter { !$0.founder && $0.mode == "manual" && $0.id != pause?.targetID }
        .map(\.name).sorted()
      return (workers.sorted { $0.id < $1.id }, manual)
    }

    // Only live work is a reason to defer. A completed scan with task-specific
    // holds can retain a last action or a blocker on a 0.3.92 agent.
    private func requireQuiet(_ target: Target) async throws {
      let sessions = try await command(["session", "list"])
      try require(
        sessions.array?.isEmpty == true, "Finish the active assistance session before updating.")
      for state in ["in-progress", "paused", "completed"] {
        var cursor = ""
        var seen = Set<String>()
        repeat {
          let page = try await command([
            "task", "list", "--include-archived", "--status", state,
            "--limit", "50", "--cursor", cursor,
          ])
          guard let items = page["items"]?.array, items.count <= 50 else {
            throw CLIFailure.protocolError("Incomplete task activity report.")
          }
          for item in items {
            guard let run = item["active_run"], run != .null else { continue }
            let agent = try run.requiredString("agent_id")
            try require(
              target.id != binding.instanceID && agent != target.id,
              "Wait for active work to finish before updating \(target.name).")
          }
          guard let next = page["next_cursor"] else { break }
          guard let token = next.string, token.utf8.count <= 4096, seen.insert(token).inserted
          else {
            throw CLIFailure.protocolError("Task activity pagination did not advance.")
          }
          cursor = token
        } while !cursor.isEmpty
      }
    }

    private func computer(_ agent: AgentSnapshot, after earliest: Int64 = 0) async throws -> (
      String, Int64, Int64?
    ) {
      let env = try await command(["agent", "environment", agent.id])
      guard env["agent_id"]?.string == agent.id, let computers = env["computers"]?.array,
        computers.count == 1, let computer = computers.first,
        computer["binding_id"]?.string == agent.id, computer["stale"]?.boolean == false,
        let now = env["server_observed_at"]?.integer,
        let received = computer["received_at"]?.integer,
        received > earliest, now >= received, now - received <= 90,
        let gen = computer["generation"]?.integer, gen > 0,
        let system = computer["observation"]?["system"]
      else {
        throw CLIFailure(
          code: "unavailable", message: "Waiting for a fresh computer report from \(agent.name).",
          retryable: true)
      }
      let platform = try system.requiredString("os") + "-" + system.requiredString("architecture")
      try require(
        ["linux-amd64", "linux-arm64", "darwin-arm64"].contains(platform),
        "\(agent.name) has an unsupported native platform.")
      return (platform, gen, computer["observation"]?["disk"]?["available_bytes"]?.integer)
    }

    // No target file for capability discovery. On an automatic server this one
    // response supplies the exact server package and both installed versions.
    private func discover(_ founder: AgentSnapshot) async throws -> Inventory {
      let data = try await command(["upgrade", "check", "--platform", serverPlatform])
      var result = try summary(data, founder)
      var releases: [String: JSONValue] = [:]
      let modern =
        try !versionLess(result.server.version, automaticWorkerVersion)
        && !versionLess(result.founder.version, automaticWorkerVersion)
      if data["autonomous_workers_supported"]?.boolean == true {
        guard modern,
          let latest = data["latest"], validPackage(latest, serverPlatform, result)
        else { throw CLIFailure.protocolError("The server update capability or package changed.") }
        result.automaticWorkers = true
        result.inventoryComplete = true
        releases[binding.instanceID] = latest
      } else if modern {
        // A missing capability must never turn a new server approval into an
        // enumerated worker plan. Saved plans still use their original scope.
        throw CLIFailure.protocolError(
          "Foundation couldn’t confirm automatic agent updates. Check the connection and refresh.")
      }
      return Inventory(snapshot: result, releases: releases, freeBytes: [:])
    }

    private func validPackage(_ package: JSONValue, _ platform: String, _ snapshot: Snapshot)
      -> Bool
    {
      let version = snapshot.latestVersion
      let url =
        "https://github.com/thtpark/fdn/releases/download/v\(version)/fdn-\(version)-\(platform).zip"
      return package["version"]?.string == version
        && package["commit"]?.string == snapshot.latestCommit
        && package["platform"]?.string == platform && package["bundle_url"]?.string == url
        && hex(package["bundle_sha256"]?.string ?? "", 64)
        && (1...268_435_456).contains(package["bundle_bytes"]?.integer ?? 0)
    }

    private enum InventoryScope { case discover, server, legacy }

    private func inventory(scope: InventoryScope = .legacy, recovering pause: WorkerRecovery? = nil)
      async throws -> Inventory
    {
      var stage = CheckStage.founder
      defer { try? saveCheckStage(stage) }
      let founder = try await authority()
      try require(
        ["linux-amd64", "linux-arm64"].contains(serverPlatform), "Unsupported server platform.")
      if scope != .legacy {
        stage = .release
        let summary = try await discover(founder)
        if summary.snapshot.automaticWorkers == true {
          stage = .ready
          return summary
        }
        try require(
          scope != .server, "Automatic worker support changed. Refresh the server status.")
      }
      stage = .roster
      let (agents, manual) = try await roster(recovering: pause)
      stage = .computers
      var platforms = [binding.instanceID: serverPlatform]
      var generations = [binding.instanceID: Int64(1)]
      var free: [String: Int64] = [:]
      for agent in agents {
        let (platform, gen, bytes) = try await computer(
          agent,
          after: agent.id == pause?.targetID ? (pause?.pausedAt ?? 0) : 0)
        platforms[agent.id] = platform
        generations[agent.id] = gen
        free[agent.id] = bytes
      }

      stage = .inventory
      let ids = [binding.instanceID] + agents.map(\.id)
      let targets = ids.map { route($0, platforms[$0] ?? "") }
      let url = try directory().appendingPathComponent(UUID().uuidString + ".json")
      try writeTargets(targets, to: url)
      defer { try? FileManager.default.removeItem(at: url) }
      let data = try await command(["upgrade", "check", "--input", url.path, "--via-foundation"])
      var result = try summary(data, founder)
      result.manualAccounts = manual
      guard let rows = data["targets"]?.array, rows.count == ids.count else {
        throw CLIFailure.protocolError("Incomplete native inventory.")
      }
      var releases: [String: JSONValue] = [:]
      for (index, row) in rows.enumerated() {
        let id = ids[index]
        let expected = targets[index]
        guard let release = row["latest"], let platform = platforms[id],
          let generation = generations[id],
          row["role"] == expected["role"], row["target_id"]?.string == id,
          release["version"]?.string == result.latestVersion,
          release["commit"]?.string == result.latestCommit,
          release["platform"]?.string == platform
        else {
          throw CLIFailure.protocolError("Native observations refer to another target or release.")
        }
        releases[id] = release
        let agent = index == 0 ? nil : agents[index - 1]
        var installed = try target(
          id, agent?.name ?? "Foundation", platform, agent?.mode, generation,
          row.requiredString("version"), row.requiredString("commit"),
          result.latestVersion, result.latestCommit)
        try require(
          row["upgrade_available"]?.boolean == installed.needsUpdate,
          "Native inventory returned conflicting versions.")
        if index == 0 {
          try require(
            installed == result.server, "The running Foundation and its receiver disagree.")
        } else {
          if let count = row["official_rollbacks"]?.integer,
            let protected = row["protected_archives"]?.integer,
            let current = row["current_rollback"]?.boolean, (0...1024).contains(count),
            (0...(1024 - count)).contains(protected), count > 0 || !current
          {
            installed.officialRollbacks = Int(count)
            installed.protectedArchives = Int(protected)
            installed.currentRollback = current
          }
          result.workers.append(installed)
        }
      }
      if data["follow_server_supported"]?.boolean == true, result.server.needsUpdate,
        result.workers.contains(where: \.needsUpdate)
      {
        result.followServer = true
      }
      result.inventoryComplete = true
      result.state = result.remote.contains(where: \.needsUpdate) ? .ready : .current
      stage = .ready
      return Inventory(snapshot: result, releases: releases, freeBytes: free)
    }

    private func route(_ id: String, _ platform: String) -> JSONValue {
      .object([
        "role": .string(id == binding.instanceID ? "foundation" : "agent"),
        "target_id": .string(id), "platform": .string(platform),
      ])
    }

    private func writeTargets(_ targets: [JSONValue], to url: URL) throws {
      try privateWrite(try JSONValue.object(["targets": .array(targets)]).encoded(), url)
    }

    private func match(_ approved: Snapshot, _ current: Snapshot, verified ids: Set<String> = [])
      throws
    {
      try require(
        approved.latestVersion == current.latestVersion
          && approved.latestCommit == current.latestCommit
          && approved.remote.count == current.remote.count,
        "The release or enrolled roster changed. Review the new inventory.")
      for (old, new) in zip(
        approved.remote + [approved.founder], current.remote + [current.founder])
      {
        let upgraded = ids.contains(old.id) || old.id == binding.agentID && !new.needsUpdate
        try require(
          old.id == new.id && old.name == new.name && old.mode == new.mode
            && old.generation == new.generation && old.platform == new.platform
            && (upgraded
              ? new.version == approved.latestVersion && new.commit == approved.latestCommit
              : new.version == old.version && new.commit == old.commit
                && new.needsUpdate == old.needsUpdate),
          "\(old.name) changed its identity, mode or software. Inspect the update before continuing."
        )
      }
    }

    private struct Recovery {
      let request: UpdateJournal.Intent
      let plan: JSONValue
      let url: URL
      let proof: WorkerRecovery
    }

    // Called only for a validated, blocked rollout and its exact, retained plan.
    // Never assume an ordinary capacity error grants authority over a manual agent.
    private func recoveryOffer(
      _ intent: UpdateJournal.Intent, record: JSONValue, verified: Set<String>
    ) async throws -> Inspection? {
      let original = intent.snapshot
      let following = original.followServer == true
      let scope = original.remote.filter(\.needsUpdate)
      guard intent.recoveryRolloutID == nil,
        following
          ? verified.contains(binding.instanceID)
          : scope.map(\.id) == [intent.target] && !original.server.needsUpdate
            && (!original.founder.needsUpdate || binding.isSecondaryDevice),
        original.founder.mode == "manual",
        original.workers.allSatisfy({ $0.mode == "ai" }),
        record["state"]?.string == "blocked",
        record["reason"]?.string?.hasPrefix(
          "The first worker failed before Foundation issued a start lease.") == true,
        let when = record["created_at"]?.integer, when > 0,
        let steps = record["steps"]?.array, steps.count == scope.count,
        verified.count + 1 == scope.count,
        let index = scope.firstIndex(where: { !verified.contains($0.id) }),
        let i = original.workers.firstIndex(where: { $0.id == scope[index].id })
      else { return nil }
      let step = steps[index]
      let target = original.workers[i]
      guard
        step["state"]?.string == "failed", step["result"] == nil || step["result"] == .null,
        let actual = step["challenge_id"]?.string, validID(actual),
        let permit = step["permit_sha256"]?.string, hex(permit, 64),
        let message = step["message_id"]?.string, validID(message),
        let challenge = step["proposal"]?["challenge"],
        challenge["id"]?.string == intent.planID + "." + String(index),
        challenge["role"]?.string == "agent",
        challenge["target_id"]?.string == target.id,
        challenge["generation"]?.integer == target.generation,
        challenge["current_version"]?.string == target.version,
        challenge["current_commit"]?.string == target.commit,
        let (before, budget) = WorkerRecovery.shortage(step["reason"]?.string ?? "")
      else { return nil }
      // The signed parent plan still names the original preflight. The actual
      // follower permit must use a fresh, independent challenge.
      if following {
        guard !steps.contains(where: { $0["proposal"]?["challenge"]?["id"]?.string == actual }),
          steps.indices.allSatisfy({ j in
            j == index
              || (steps[j]["challenge_id"]?.string != actual
                && steps[j]["permit_sha256"]?.string != permit
                && steps[j]["message_id"]?.string != message)
          })
        else { return nil }
      } else if actual != intent.planID + ".0" {
        return nil
      }
      var proof = WorkerRecovery(
        planID: intent.planID, targetID: target.id, permit: permit,
        messageID: message, challengeID: actual, pausedAt: when, originalMiB: before,
        budgetMiB: budget)
      // Foundation reads its clock twice in the same transaction. Allow a second
      // boundary only on first observation, then bind the exact recorded pause.
      let active = try await roster(recovering: proof, readingPause: true).workers
      try require(
        active.map(\.id) == original.workers.map(\.id)
          && zip(active, original.workers).allSatisfy { $0.name == $1.name },
        "The worker roster changed since the failed update.")
      proof.pausedAt = try active[i].raw.requiredInteger("mode_changed_at")
      var result = original
      result.state = .blocked
      result.workers[i].mode = "manual"
      var inventory: Inventory?
      let bytes: Int64?
      if following {
        let fresh = try await self.inventory(recovering: proof)
        try match(result, fresh.snapshot, verified: verified)
        result = fresh.snapshot
        result.state = .blocked
        result.followServer = true
        result.mark(target.id, "failed")
        for id in verified { result.mark(id, "verified") }
        if let missing = result.workers.first(where: {
          verified.contains($0.id) && ($0.officialRollbacks != 1 || $0.currentRollback != true)
        }) {
          result.message = "Confirm one verified rollback on \(missing.name) before recovery."
          return Inspection(snapshot: result)
        }
        if !binding.isSecondaryDevice && original.founder.needsUpdate {
          if confirmedFounderOperation != intent.operation {
            result.state = .ready
            if !result.founder.needsUpdate { result.founder.phase = "verify-local" }
            result.message =
              "Continue to finish verifying the Founder before recovering \(target.name)."
            return Inspection(snapshot: result)
          }
          try require(!result.founder.needsUpdate, "The Founder no longer matches its receipt.")
          result.founder.phase = "verified"
        }
        bytes = fresh.freeBytes[target.id]
        inventory = fresh
      } else {
        let computer = try await computer(active[i], after: proof.pausedAt)
        try require(
          computer.0 == target.platform && computer.1 == target.generation,
          "The original worker could not be verified.")
        bytes = computer.2
      }
      guard let bytes, bytes >= 0 else {
        throw CLIFailure.invalid("The worker’s available storage could not be verified.")
      }
      let available = bytes / 1_048_576
      result.recovery = proof
      result.freeMiB = available
      result.mark(target.id, result.mayRecover ? "recoverable" : "blocked")
      result.message =
        result.mayRecover
        ? "\(target.name) stopped before shutdown. \(available) MiB is now available. Recovery updates only this worker and restores AI mode after verification."
        : "\(target.name) stopped before shutdown. \(available) MiB available. Free another \(proof.minimumMiB - available) MiB and refresh to recover."
      return Inspection(snapshot: result, inventory: inventory)
    }

    private func requirePausedHeartbeat(_ proof: WorkerRecovery) async throws {
      let report = try await command(["agent", "diagnose", proof.targetID])
      guard report["agent_id"]?.string == proof.targetID, report["mode"]?.string == "manual",
        report["stale"]?.boolean == false, report["state"]?.string == "paused",
        report["reason"]?.string == "founder-paused",
        let received = report["received_at"]?.integer, received >= proof.pausedAt,
        let health = report["health"], health["mode"]?.string == "manual",
        health["pending_reports"]?.integer == 0,
        ["paused", "idle", "checking"].contains(health["phase"]?.string ?? ""),
        ["", "founder-paused"].contains(health["blocker"]?.string ?? ""),
        (health["journal_id"]?.string ?? "").isEmpty, (health["action_kind"]?.string ?? "").isEmpty
      else {
        throw CLIFailure.invalid("Wait for a fresh, idle worker report under the original pause.")
      }
    }

    // A fresh approval is accepted only by the explicit recovery action. The CLI
    // revalidates both recovery keys, and Foundation atomically checks pause
    // revisions and consumes the old, never-leased authorization.
    func recover(_ approved: FoundationUpdateSnapshot) async throws -> FoundationUpdateSnapshot {
      let store = try journal()
      defer { store.unlock() }
      guard approved.mayRecover, let proof = approved.recovery, let request = try store.pending(),
        request.planID == proof.planID,
        request.snapshot.followServer == true || request.target == proof.targetID
      else {
        throw CLIFailure.invalid("Refresh the original blocked request before recovering.")
      }
      let inspected = try await inspect(request, store)
      let live = inspected.snapshot
      try require(
        live.mayRecover && live.recovery == proof,
        "The original failure, pause or available storage changed. Refresh status.")
      try match(approved, live)
      let url = try store.plan(request)
      let recovery = Recovery(request: request, plan: try privateJSON(url), url: url, proof: proof)
      let fresh: Inventory
      if let inventory = inspected.inventory {
        fresh = inventory
      } else {
        fresh = try await inventory(recovering: proof)
      }
      try match(live, fresh.snapshot)
      try require(
        (fresh.freeBytes[proof.targetID] ?? 0) / 1_048_576 >= proof.minimumMiB,
        "The worker no longer has enough free space.")
      try await requirePausedHeartbeat(proof)
      return try await submit(fresh, store, recovery: recovery)
    }

    public func retryServerWait(_ approved: FoundationUpdateSnapshot) async throws
      -> FoundationUpdateSnapshot
    {
      try require(approved.canRetryServerWait, "Refresh the expired Foundation update.")
      return try await retryServer(approved)
    }

    // Only a new, explicit Founder approval can replace this terminal request.
    public func retryServer(_ approved: FoundationUpdateSnapshot) async throws
      -> FoundationUpdateSnapshot
    {
      let store = try journal()
      defer { store.unlock() }
      guard approved.canRetryServer, let proof = approved.serverRetry,
        let request = try store.pending(), proof.planID == request.planID
      else { throw CLIFailure.invalid("Refresh the original Foundation update.") }
      let live = try await inspect(request, store).snapshot
      try require(
        live.canRetryServer && live.serverRetry == proof,
        "The original update has changed. Refresh its status.")
      try match(approved, live)
      let fresh = try await inventory(scope: .server)
      try match(live, fresh.snapshot)
      try require(
        fresh.snapshot.founder.needsUpdate == live.founder.needsUpdate,
        "The local Founder installation changed. Check versions again.")
      return try await submit(fresh, store, replacingServer: (request, proof))
    }

    private func validateReplacement(
      _ new: JSONValue, replacing old: JSONValue, challengeID: String?
    ) throws {
      guard let item = new["items"]?.array?.first, let priorItems = old["items"]?.array,
        let prior = priorItems.first(where: { $0["target"] == item["target"] }),
        new["id"] != old["id"], new["operation_id"] != old["operation_id"],
        new["recovery_key"] != old["recovery_key"],
        new["backup_recipient"] != old["backup_recipient"],
        !priorItems.contains(where: { $0["preflight_id"] == item["preflight_id"] }),
        item["proposal"]?["release"] == prior["proposal"]?["release"],
        var fresh = item["proposal"]?["challenge"]?.object,
        let previous = prior["proposal"]?["challenge"]?.object,
        fresh["id"]?.string != challengeID,
        let nonce = fresh["nonce"]?.string, nonce.utf8.count == 43,
        !priorItems.contains(where: { $0["proposal"]?["challenge"]?["nonce"] == fresh["nonce"] }),
        fresh["expires_at"]?.integer != nil
      else {
        throw CLIFailure.invalid(
          "Recovery requires a fresh challenge and key for the same release.")
      }
      for key in ["id", "nonce", "expires_at"] { fresh[key] = previous[key] }
      try require(fresh == previous, "The target source, identity or native policy changed.")
    }

    private func submit(
      _ fresh: Inventory, _ store: UpdateJournal, recovery: Recovery? = nil,
      replacingServer: (UpdateJournal.Intent, ServerRetryProof)? = nil
    )
      async throws -> Snapshot
    {
      let current = fresh.snapshot
      let automatic = current.automaticWorkers == true
      try require(replacingServer == nil || automatic, "Automatic server updates are unavailable.")
      if automatic {
        try require(
          current.server.needsUpdate && current.workers.isEmpty && current.followServer == nil
            && recovery == nil, "Only Foundation can be selected for this approval.")
      }
      let remaining = current.workers.filter(\.needsUpdate)
      let worker = remaining.max { (fresh.freeBytes[$0.id] ?? -1) < (fresh.freeBytes[$1.id] ?? -1) }
      guard current.canStart, let target = current.server.needsUpdate ? current.server : worker
      else {
        throw CLIFailure.invalid("No eligible remote installation remains.")
      }
      if let recovery {
        try require(
          !current.server.needsUpdate
            && (!current.founder.needsUpdate || binding.isSecondaryDevice)
            && remaining.count == 1 && target.id == recovery.proof.targetID
            && target.mode == "manual",
          "Only the original worker is eligible for recovery.")
      }
      let op = "op_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
      let folder = try store.create(op)
      let targets = folder.appendingPathComponent("targets.json")
      let url = folder.appendingPathComponent("plan.json")
      let selected = current.followServer == true ? [current.server] + remaining : [target]
      try writeTargets(selected.map { route($0.id, $0.platform) }, to: targets)
      _ = try await authority(forWrite: true)
      if !automatic { try await requireQuiet(target) }
      let response = try await command(
        ["upgrade", "plan", "--input", targets.path, "--output", url.path, "--via-foundation"],
        operation: op)
      let plan = try privateJSON(url)
      guard response["applied"]?.boolean == false, response["plan"] == plan,
        let items = plan["items"]?.array, items.count == selected.count,
        let planID = plan["id"]?.string
      else {
        throw CLIFailure.protocolError("No matching, unsubmitted native plan was returned.")
      }
      try require(
        plan["state"]?.string == "planned" && plan["version"]?.integer == 2
          && plan["operation_id"]?.string == op && plan["founder_id"]?.string == binding.agentID
          && plan["instance_id"]?.string == binding.instanceID
          && planID.hasPrefix("upgrade_") && hex(String(planID.dropFirst(8)), 32)
          && plan["recovery_key"]?.string == url.path + ".agekey"
          && plan["rollout_window_seconds"] == nil && plan["recovery_rollout_id"] == nil
          && plan["follow_server"] == nil && plan["automatic_workers"] == nil
          && plan["worker_releases"] == nil,
        "The plan identity, approval or recovery key location changed.")
      var preflights = Set<String>()
      for (index, target) in selected.enumerated() {
        let request = items[index]
        guard let proposal = request["proposal"], let challenge = proposal["challenge"],
          let route = request["target"], let release = fresh.releases[target.id],
          let preflight = request["preflight_id"]?.string, preflight.hasPrefix("preflight_"),
          preflights.insert(preflight).inserted
        else {
          throw CLIFailure.protocolError("Missing or repeated native preflight.")
        }
        let role = target.id == binding.instanceID ? "foundation" : "agent"
        let ssh = route["ssh"]?.object ?? [:]
        try require(
          route["role"]?.string == role && route["target_id"]?.string == target.id
            && route["platform"]?.string == target.platform
            && route["via_foundation"]?.boolean == true
            && (route["helper"]?.string ?? "").isEmpty
            && (route["policy_file"]?.string ?? "").isEmpty
            && route["sudo"]?.boolean != true
            && ssh.values.allSatisfy { $0 == .string("") || $0 == .integer(0) }
            && request["message_id"] == nil && request["permit"] == nil && request["result"] == nil,
          "This plan requires a Foundation-only route and an unused preflight.")
        try require(
          challenge["id"]?.string == planID + "." + String(index)
            && challenge["role"]?.string == role
            && challenge["target_id"]?.string == target.id
            && challenge["instance_id"]?.string == binding.instanceID
            && challenge["generation"]?.integer == target.generation
            && challenge["current_version"]?.string == target.version
            && challenge["current_commit"]?.string == target.commit
            && proposal["release"] == release
            && proposal["backup_recipient"] == plan["backup_recipient"]
            && plan["backup_recipient"]?.string?.isEmpty == false,
          "Target, generation, current source or release changed during preflight.")
      }

      // Revalidate before the single write. The CLI then verifies the private key,
      // published bundle, policy, current authority and admission constraints.
      if !automatic {
        let active = try await roster(recovering: recovery?.proof).workers
        try require(
          active.map(\.id) == current.workers.map(\.id)
            && zip(active, current.workers).allSatisfy { $0.mode == $1.mode },
          "An agent or its mode changed during planning.")
        try await requireQuiet(target)
      }
      if let recovery {
        try validateReplacement(
          plan, replacing: recovery.plan, challengeID: recovery.proof.challengeID)
        try await requirePausedHeartbeat(recovery.proof)
        let latest = try await inspect(recovery.request, store).snapshot
        try require(
          latest.mayRecover && latest.recovery == recovery.proof,
          "The original failure or the recovery requirements changed.")
        try match(current, latest)
        try require(try privateJSON(recovery.url) == recovery.plan, "The original plan changed.")
        try store.preserve(recovery.request)
      }
      if let (request, proof) = replacingServer {
        let original = try privateJSON(store.plan(request))
        try validateReplacement(plan, replacing: original, challengeID: request.planID + ".0")
        let latest = try await inspect(request, store, forWrite: true).snapshot
        try require(
          latest.canRetryServer && latest.serverRetry == proof,
          "The original server failure changed. Refresh before retrying.")
        try match(current, latest)
        try require(try privateJSON(store.plan(request)) == original, "The prior plan changed.")
        try store.preserve(request)
      } else {
        _ = try await authority(forWrite: true)
      }
      try require(try privateJSON(url) == plan, "Native plan changed before approval.")
      var baseline = recovery?.request.snapshot ?? current
      var recoveryPeers: [String]?
      if let recovery, baseline.followServer == true {
        // The new plan covers just the failed worker. Keep the successful
        // siblings' current sources and recheck their retention at completion.
        recoveryPeers = baseline.workers.filter {
          $0.needsUpdate && $0.id != recovery.proof.targetID
        }.map(\.id)
        baseline = current
        guard let index = baseline.workers.firstIndex(where: { $0.id == target.id }) else {
          throw CLIFailure.invalid("The worker is missing from the recovery scope.")
        }
        baseline.workers[index].mode = "ai"
      }
      let pending = UpdateJournal.Intent(
        operation: op, planID: planID, target: target.id,
        profile: store.profile, snapshot: baseline,
        digest: try fingerprint(plan), recoveryRolloutID: recovery?.request.planID,
        recoveryPeers: recoveryPeers)
      try Task.checkCancellation()
      try store.record(pending)
      do {
        var args = ["upgrade", "apply", "--input", url.path, "--rollout-window", "4h"]
        if automatic { args.append("--automatic-workers") }
        if current.followServer == true { args.append("--follow-server") }
        if let recovery { args += ["--recover-from", recovery.url.path] }
        _ = try await command(args)
      } catch {
        // A lost process or transport response cannot authorize another apply.
        if Task.isCancelled { throw CancellationError() }
      }
      return try await inspect(pending, store).snapshot
    }

    // Apply records the platform releases separately from the single server
    // proposal. The CLI verifies their catalog hashes and the server record.
    private func validWorkerReleases(_ plan: JSONValue, _ snapshot: Snapshot) -> Bool {
      guard snapshot.automaticWorkers == true else {
        return plan["automatic_workers"] == nil && plan["worker_releases"] == nil
      }
      let platforms = ["linux-amd64", "linux-arm64", "darwin-arm64"]
      guard plan["automatic_workers"]?.boolean == true,
        let packages = plan["worker_releases"]?.array, packages.count == platforms.count,
        let primary = plan["items"]?.array?.first?["proposal"]?["release"],
        packages.contains(primary)
      else { return false }
      return zip(packages, platforms).allSatisfy { validPackage($0, $1, snapshot) }
    }

    private func undispatched(_ step: JSONValue) -> Bool {
      ["challenge_id", "message_id", "permit_sha256"].allSatisfy {
        step[$0] == nil || step[$0] == .string("")
      } && (step["result"] == nil || step["result"] == .null)
    }

    // A capacity refusal can occur on either side of lease issuance, but
    // always before shutdown. Require the authenticated terminal failure of
    // this exact dispatch. Never infer it from a clock, low disk or a timeout.
    private func serverRetryProof(_ request: UpdateJournal.Intent, _ record: JSONValue)
      throws -> ServerRetryProof?
    {
      guard request.snapshot.automaticWorkers == true, request.snapshot.server.needsUpdate,
        request.target == binding.instanceID, record["state"]?.string == "blocked",
        let steps = record["steps"]?.array, steps.count == 1, let step = steps.first
      else { return nil }
      let expired =
        "The server challenge expired while waiting for active work. No installation started or modes changed."
      let failed =
        "The native upgrade request ended with state failed. No modes were restored. Inspect the original request and target before authorizing more work."
      let cause: ServerRetryProof.Cause
      if record["reason"]?.string == expired, step["state"]?.string == "blocked",
        step["reason"]?.string == expired, undispatched(step)
      {
        cause = .expiredWait
      } else if record["reason"]?.string == failed, step["state"]?.string == "failed",
        step["result"] == nil || step["result"] == .null,
        let challenge = step["proposal"]?["challenge"],
        challenge["role"]?.string == "foundation",
        challenge["target_id"]?.string == binding.instanceID,
        challenge["id"]?.string == request.planID + ".0",
        step["challenge_id"] == challenge["id"],
        let message = step["message_id"]?.string, message.hasPrefix("message_"),
        hex(String(message.dropFirst("message_".count)), 32),
        let permit = step["permit_sha256"]?.string, hex(permit, 64),
        WorkerRecovery.shortage(step["reason"]?.string ?? "") != nil
      {
        cause = .backupSpace
      } else {
        return nil
      }
      return ServerRetryProof(
        planID: request.planID, cause: cause,
        recordDigest: Data(SHA256.hash(data: try record.encoded())))
    }

    private func inspect(
      _ request: UpdateJournal.Intent, _ store: UpdateJournal, forWrite: Bool = false
    ) async throws -> Inspection {
      let url = try store.plan(request)
      let plan = try privateJSON(url)
      var result = request.snapshot
      result.serverRetry = nil
      result.serverStartDeadline = nil
      result.state = .running
      let combined = request.snapshot.followServer == true
      let automatic = request.snapshot.automaticWorkers == true
      let selected = request.snapshot.remote.filter {
        combined ? $0.needsUpdate : $0.id == request.target
      }
      guard let items = plan["items"]?.array, selected.first?.id == request.target,
        items.count == selected.count,
        !combined || (selected.count > 1 && request.target == binding.instanceID),
        !automatic
          || (!combined && request.target == binding.instanceID
            && request.recoveryRolloutID == nil && request.snapshot.workers.isEmpty),
        zip(selected, items).allSatisfy({ $0.id == $1["target"]?["target_id"]?.string })
      else { throw CLIFailure.invalid("The retained update scope changed.") }
      for target in selected {
        result.mark(target.id, target.id == request.target ? "queued" : "waiting")
      }
      try require(
        try fingerprint(plan) == request.digest && plan["id"]?.string == request.planID
          && plan["operation_id"]?.string == request.operation
          && plan["founder_id"]?.string == binding.agentID
          && plan["instance_id"]?.string == binding.instanceID
          && plan["items"]?.array?.first?["target"]?["target_id"]?.string == request.target,
        "The retained approval changed. No installation was requested.")
      guard let state = plan["state"]?.string,
        ["rollout-submitting", "rollout-accepted"].contains(state),
        plan["rollout_window_seconds"]?.integer == 14400,
        plan["follow_server"] == (combined ? .bool(true) : nil),
        validWorkerReleases(plan, request.snapshot),
        plan["recovery_rollout_id"] == request.recoveryRolloutID.map(JSONValue.string)
      else {
        result.state = .blocked
        result.mark(request.target, "blocked")
        result.message =
          "The CLI could not confirm submission. Keep the original plan for inspection."
        return Inspection(snapshot: result)
      }

      let reply: JSONValue
      do {
        _ = try await authority(forWrite: forWrite)
        reply = try await command(["upgrade", "status", "--input", url.path])
      } catch let error as CLIFailure
        where
        ["transport", "internal", "unavailable", "not-found"].contains(error.code)
      {
        result.message = "Waiting for Foundation to report the original request."
        return Inspection(snapshot: result)
      }
      guard let record = reply["rollout"], record["id"]?.string == request.planID,
        record["founder_id"]?.string == binding.agentID, record["window_seconds"]?.integer == 14400,
        let steps = record["steps"]?.array, steps.count == selected.count,
        zip(steps, items).allSatisfy({ $0["proposal"] == $1["proposal"] }),
        let state = record["state"]?.string
      else {
        throw CLIFailure.protocolError("Foundation returned a different update request.")
      }
      // Preserve a small, private, per-plan observation even after the next
      // target becomes active. Never use observations to authorize a write.
      func retain(_ value: Snapshot, inventory: Inventory? = nil) throws -> Inspection {
        let file = url.deletingLastPathComponent().appendingPathComponent("observation.json")
        let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let encoded = try JSONEncoder().encode(value)
        try privateWrite(encoded, temp)
        try require(rename(temp.path, file.path) == 0, "Could not retain the update observation.")
        return Inspection(snapshot: value, inventory: inventory)
      }

      var verified = Set<String>()
      var challengeIDs = Set(
        items.dropFirst().compactMap { $0["proposal"]?["challenge"]?["id"]?.string })
      var permits = Set<String>()
      for (index, step) in steps.enumerated() {
        let id = selected[index].id
        let phase = try step.requiredString("state")
        if index > 0 && !verified.contains(request.target) {
          try require(
            ["waiting", "blocked"].contains(phase),
            "Foundation has not verified the server before releasing workers.")
        }
        guard phase == "completed", step["reason"]?.string == "Final verification passed." else {
          let reason = step["reason"]?.string ?? ""
          var display = phase
          if automatic && index == 0 && phase == "waiting" {
            // The original server approval can wait for active work before
            // any installation permit exists. This is observation only.
            try require(
              undispatched(step),
              "Unexpected installation evidence while waiting for active work.")
            if state == "running" {
              result.message = "Waiting for active work and assistance to finish."
              if let expires = step["proposal"]?["challenge"]?["expires_at"]?.integer,
                expires > 30, (record["expires_at"]?.integer ?? expires) > 30
              {
                result.serverStartDeadline =
                  min(expires, record["expires_at"]?.integer ?? expires) - 30
              }
            } else if state == "blocked" {
              display = "blocked"
            }
          } else if phase == "completed" {
            let pending = reason.isEmpty || reason == "Final verification pending."
            display = state == "running" && pending ? "verifying" : "blocked"
          } else if ["queued", "accepted"].contains(phase) && reason.hasPrefix("Blocked. ") {
            display = "blocked"
          }
          result.mark(id, display)
          if result.message == nil
            && ["blocked", "failed", "declined", "deferred"].contains(display)
            && !reason.isEmpty
          {
            result.message = reason
          }
          continue
        }
        // The first target keeps its original challenge. Foundation issues each
        // worker a fresh challenge for its approved proposal after server verification.
        guard let challenge = step["challenge_id"]?.string, validID(challenge),
          let original = step["proposal"]?["challenge"]?["id"]?.string,
          index == 0 ? challenge == original : challenge != original,
          challengeIDs.insert(challenge).inserted,
          let receipt = step["result"], receipt["resume_safe"]?.boolean == true,
          receipt["version"]?.string == result.latestVersion,
          receipt["commit"]?.string == result.latestCommit,
          receipt["challenge_id"]?.string == challenge,
          let permit = step["permit_sha256"]?.string, hex(permit, 64),
          permits.insert(permit).inserted, receipt["permit_sha256"]?.string == permit,
          hex(receipt["backup_sha256"]?.string ?? "", 64)
        else {
          throw CLIFailure.protocolError(
            "The installation or its rollback has no verified receipt.")
        }
        verified.insert(id)
        result.verified(id)
      }
      switch state {
      case "blocked":
        result.serverRetry = try serverRetryProof(request, record)
        if let offer = try await recoveryOffer(request, record: record, verified: verified) {
          return try retain(offer.snapshot, inventory: offer.inventory)
        }
        result.state = .blocked
        result.message =
          result.message ?? record["reason"]?.string
          ?? "Foundation stopped this update. Check its original request."
        return try retain(result)
      case "running":
        return try retain(result)
      case "completed":
        try require(
          verified.count == selected.count, "Final verification is missing for an installation.")
      default: throw CLIFailure.protocolError("Unknown Foundation rollout state.")
      }

      // Temporary manual pauses are expected during the rollout. Check the fleet
      // only after all selected receivers have finished and modes are restored.
      let fresh: Inventory
      do { fresh = try await inventory(scope: automatic ? .server : .legacy) } catch let fault
        as CLIFailure
        where ["internal", "transport", "unavailable"].contains(fault.code)
      {
        for id in verified { result.mark(id, "verifying") }
        result.message = "The installation finished. Waiting for a fresh inventory."
        return try retain(result)
      }
      var observed = fresh.snapshot
      try match(request.snapshot, observed, verified: verified)
      if combined { observed.followServer = true }
      if combined || automatic {
        try require(
          confirmedFounderOperation != request.operation || !observed.founder.needsUpdate,
          "The Founder no longer matches its verified receipt. Inspect the local installation.")
      }
      if !binding.isSecondaryDevice && request.snapshot.founder.needsUpdate
        && !observed.founder.needsUpdate
      {
        observed.founder.phase = "verify-local"
      }
      for id in verified { observed.mark(id, "verified") }
      let retentionTargets = verified.union(request.recoveryPeers ?? [])
      let unresolved = observed.workers.filter {
        retentionTargets.contains($0.id)
          && ($0.officialRollbacks != 1 || $0.currentRollback != true)
      }
      if !unresolved.isEmpty, try combined || !versionLess(observed.founder.version, "0.3.93") {
        retentionChecks[request.operation, default: 0] += 1
        let waiting = (retentionChecks[request.operation] ?? 0) <= 10
        for worker in unresolved { observed.mark(worker.id, waiting ? "verifying" : "blocked") }
        observed.state = waiting ? .running : .blocked
        let names = unresolved.map(\.name).joined(separator: ", ")
        observed.message =
          waiting
          ? "Waiting for \(names) to confirm one verified rollback."
          : "Rollback retention remains unconfirmed for \(names). Refresh status."
        return try retain(observed)
      }
      retentionChecks[request.operation] = nil
      if !binding.isSecondaryDevice && (combined || automatic)
        && request.snapshot.founder.needsUpdate
      {
        if observed.founder.needsUpdate || confirmedFounderOperation != request.operation {
          observed.state = .ready
          let verified = automatic ? "Foundation verified." : "The remote updates finished."
          let action = observed.founder.needsUpdate ? "update" : "verify"
          observed.message = "\(verified) Continue to \(action) the Founder on this Mac."
          return try retain(observed)
        }
        observed.founder.phase = "verified"
      }
      if observed.state == .current {
        observed.state = .completed
        let done = try retain(observed)
        try store.finish(request)
        confirmedFounderOperation = nil
        return done
      }
      return try retain(observed, inventory: fresh)
    }

    private func directory() throws -> URL {
      let updates = root.appendingPathComponent("Updates", isDirectory: true)
      let identity = SHA256.hash(data: Data((binding.instanceID + "\0" + binding.agentID).utf8))
      let folder = updates.appendingPathComponent(
        Data(identity).map { String(format: "%02x", $0) }.joined())
      for directory in [root, updates, folder] { try privateDirectory(directory, create: true) }
      return folder
    }

    private func journal() throws -> UpdateJournal {
      let profile = UpdateJournal.Profile(
        settings: settings, binding: binding, platform: serverPlatform)
      return try UpdateJournal(directory: directory(), profile: profile)
    }
  }

  // The CLI owns the plan and key. This app-owned write-ahead record preserves
  // the approved scope before dispatch and survives a crash or a second window.
  private struct UpdateJournal {
    struct Profile: Codable, Equatable {
      let settings: ConnectionSettings
      let binding: IdentityBinding
      let platform: String
    }
    struct Intent: Codable, Equatable {
      let operation: String
      let planID: String
      let target: String
      let profile: Profile
      let snapshot: FoundationUpdateSnapshot
      let digest: Data
      var recoveryRolloutID: String?
      var recoveryPeers: [String]?
    }

    let directory: URL
    let profile: Profile
    let fd: Int32
    var marker: URL { directory.appendingPathComponent("active.json") }

    init(directory: URL, profile: Profile) throws {
      self.directory = directory
      self.profile = profile
      let handle = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
      guard handle >= 0 else {
        throw CLIFailure.invalid("Cannot open the private updates directory.")
      }
      guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
        close(handle)
        throw CLIFailure(
          code: "unavailable", message: "An update check is already running.", retryable: true)
      }
      fd = handle
    }

    func unlock() { close(fd) }

    func pending() throws -> Intent? {
      var info = stat()
      if lstat(marker.path, &info) != 0 && errno == ENOENT { return nil }
      let request = try JSONDecoder().decode(Intent.self, from: privateRead(marker))
      try require(
        request.profile == profile,
        "Reconnect to the original Founder profile to inspect this update.")
      return request
    }

    func create(_ operation: String) throws -> URL {
      let path = directory.appendingPathComponent(operation)
      try require(
        mkdir(path.path, 0o700) == 0, "Could not reserve a fresh private update directory.")
      return path
    }

    func plan(_ request: Intent) throws -> URL {
      try require(
        request.operation.hasPrefix("op_") && hex(String(request.operation.dropFirst(3)), 32),
        "Invalid retained operation identifier.")
      let path = directory.appendingPathComponent(request.operation)
      try privateDirectory(path)
      return path.appendingPathComponent("plan.json")
    }

    func preserve(_ request: Intent) throws {
      try require(try pending() == request, "The original approval changed during recovery.")
      let retained = try plan(request).deletingLastPathComponent().appendingPathComponent(
        "original-intent.json")
      let bytes = try privateRead(marker)
      if FileManager.default.fileExists(atPath: retained.path) {
        try require(try privateRead(retained) == bytes, "The retained original approval changed.")
      } else {
        try privateWrite(bytes, retained)
      }
    }

    func record(_ request: Intent) throws {
      let path = try plan(request).deletingLastPathComponent()
      let temp = path.appendingPathComponent("intent.json")
      try privateWrite(JSONEncoder().encode(request), temp)
      try require(
        rename(temp.path, marker.path) == 0 && fsync(fd) == 0,
        "Could not retain the approval before submission.")
    }

    func finish(_ request: Intent) throws {
      try require(try pending() == request, "The active update changed while checking completion.")
      let receipt = try plan(request).deletingLastPathComponent().appendingPathComponent(
        "verified.json")
      try require(rename(marker.path, receipt.path) == 0, "Could not retain the verified approval.")
    }
  }

  private func require(_ value: Bool, _ message: String) throws {
    if !value { throw CLIFailure.invalid(message) }
  }

  private func privateDirectory(_ url: URL, create: Bool = false) throws {
    var info = stat()
    if lstat(url.path, &info) != 0 && errno == ENOENT && create {
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }
    try require(
      lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        && info.st_uid == geteuid() && info.st_mode & 0o777 == 0o700
        && url.resolvingSymlinksInPath().path == url.path,
      "The local update directory must be private to this account.")
  }

  private func privateWrite(_ data: Data, _ url: URL) throws {
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CLIFailure.invalid("Unable to create a private update record.") }
    defer { close(fd) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    try file.write(contentsOf: data)
    try file.synchronize()
  }

  private func privateRead(_ url: URL) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CLIFailure.invalid("Unable to read the original update record.") }
    defer { close(fd) }
    var info = stat()
    let limit = 4 * 1024 * 1024
    try require(
      fstat(fd, &info) == 0 && info.st_uid == geteuid() && info.st_mode & S_IFMT == S_IFREG
        && info.st_nlink == 1 && info.st_mode & 0o777 == 0o600 && info.st_size > 0
        && info.st_size <= Int64(limit), "The original update record is missing or unsafe.")
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let data = try file.read(upToCount: limit + 1), Int64(data.count) == info.st_size else {
      throw CLIFailure.invalid("The original update record changed while reading.")
    }
    return data
  }

  private func privateJSON(_ url: URL) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: privateRead(url))
  }

  private func fingerprint(_ plan: JSONValue) throws -> Data {
    var fields = plan.object ?? [:]
    // These are the only fields the CLI changes while submitting a rollout.
    fields.removeValue(forKey: "state")
    fields.removeValue(forKey: "rollout_window_seconds")
    // Checked independently against the immutable approval scope.
    fields.removeValue(forKey: "follow_server")
    fields.removeValue(forKey: "automatic_workers")
    fields.removeValue(forKey: "worker_releases")
    fields.removeValue(forKey: "recovery_rollout_id")
    return Data(SHA256.hash(data: try JSONValue.object(fields).encoded()))
  }

  private func validID(_ value: String) -> Bool {
    value.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z"#, options: .regularExpression) != nil
  }

  private func hex(_ value: String, _ count: Int) -> Bool {
    value.utf8.count == count
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private let automaticWorkerVersion = "0.3.94"

  private func versionLess(_ first: String, _ second: String) throws -> Bool {
    func components(_ version: String) throws -> [UInt64] {
      let split = version.split(separator: ".", omittingEmptySubsequences: false)
      let parts = split.compactMap { UInt64($0) }
      try require(
        parts.count == 3 && parts.map(String.init).joined(separator: ".") == version,
        "Foundation updates require a stable release version.")
      return parts
    }
    return try components(first).lexicographicallyPrecedes(components(second))
  }
#endif
