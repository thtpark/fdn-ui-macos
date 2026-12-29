#if os(macOS)
  import CryptoKit
  import Darwin
  import Foundation

  public enum FoundationUpdateState: String, Sendable, Codable {
    case ready, current, running, blocked, completed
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

  public struct FoundationUpdateSnapshot: Sendable, Codable, Equatable {
    public var server: FoundationUpdateTarget
    public var founder: FoundationUpdateTarget
    public var workers: [FoundationUpdateTarget]
    // Display only. Manual accounts have no implicit authority to receive maintenance.
    public var manualAccounts: [String]?
    // Optional so existing single-target journals always retain their original semantics.
    public var followServer: Bool?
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
  /// Capable servers receive one explicit server-first approval. Older servers still
  /// receive isolated single-target plans. The Founder only installs locally.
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
      guard let request = try store.pending(), request.snapshot.followServer == true,
        request.snapshot.founder.needsUpdate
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
      let result = try await command(["upgrade", "check"])
      return try summary(result, founder)
    }

    public func check() async throws -> FoundationUpdateSnapshot {
      if let pending = try await status() { return pending }
      return try await inventory().snapshot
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
        fresh = try await inventory()
      }
      try match(approved, fresh.snapshot)
      try require(
        approved.followServer == fresh.snapshot.followServer,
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
        timeout: args.first == "upgrade" ? 300 : 30, operationID: operation)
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
      if founder.needsUpdate { founder.phase = "separate" }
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

    private func roster() async throws -> (workers: [AgentSnapshot], manual: [String]) {
      let people = try await command(["agent", "list"])
      let agents = try (people.array ?? []).map(AgentSnapshot.init).filter(\.active)
      let workers = agents.filter { !$0.founder && $0.mode == "ai" }
      try require(
        workers.count < 32 && Set(agents.map(\.id)).count == agents.count
          && agents.filter(\.founder).map(\.id) == [binding.agentID]
          && agents.allSatisfy({ $0.id != binding.instanceID && validID($0.id) }),
        "The enrolled roster is missing, ambiguous or exceeds 32 remote targets.")
      // The agent directory includes human and inactive manual profiles. Decide scope
      // from mode before polling any computers. A stale AI worker must still block.
      let manual = agents.filter { !$0.founder && $0.mode == "manual" }.map(\.name).sorted()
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

    private func inventory() async throws -> Inventory {
      var stage = CheckStage.founder
      defer { try? saveCheckStage(stage) }
      let founder = try await authority()
      try require(
        ["linux-amd64", "linux-arm64"].contains(serverPlatform), "Unsupported server platform.")
      stage = .roster
      let (agents, manual) = try await roster()
      stage = .computers
      var platforms = [binding.instanceID: serverPlatform]
      var generations = [binding.instanceID: Int64(1)]
      var free: [String: Int64] = [:]
      for agent in agents {
        let env = try await command(["agent", "environment", agent.id])
        guard env["agent_id"]?.string == agent.id, let computers = env["computers"]?.array,
          computers.count == 1, let computer = computers.first,
          computer["binding_id"]?.string == agent.id, computer["stale"]?.boolean == false,
          let now = env["server_observed_at"]?.integer,
          let received = computer["received_at"]?.integer,
          received > 0, now >= received, now - received <= 90,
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
        platforms[agent.id] = platform
        generations[agent.id] = gen
        free[agent.id] = computer["observation"]?["disk"]?["available_bytes"]?.integer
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

    private func submit(_ fresh: Inventory, _ store: UpdateJournal) async throws -> Snapshot {
      let current = fresh.snapshot
      let remaining = current.workers.filter(\.needsUpdate)
      let worker = remaining.max { (fresh.freeBytes[$0.id] ?? -1) < (fresh.freeBytes[$1.id] ?? -1) }
      guard current.canStart, let target = current.server.needsUpdate ? current.server : worker
      else {
        throw CLIFailure.invalid("No eligible remote installation remains.")
      }
      let op = "op_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
      let folder = try store.create(op)
      let targets = folder.appendingPathComponent("targets.json")
      let url = folder.appendingPathComponent("plan.json")
      let selected = current.followServer == true ? [current.server] + remaining : [target]
      try writeTargets(selected.map { route($0.id, $0.platform) }, to: targets)
      _ = try await authority(forWrite: true)
      try await requireQuiet(target)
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
          && plan["follow_server"] == nil,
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
      let active = try await roster().workers
      try require(
        active.map(\.id) == current.workers.map(\.id)
          && zip(active, current.workers).allSatisfy { $0.mode == $1.mode },
        "An agent or its mode changed during planning.")
      try await requireQuiet(target)
      _ = try await authority(forWrite: true)
      try require(try privateJSON(url) == plan, "Native plan changed before approval.")
      let pending = UpdateJournal.Intent(
        operation: op, planID: planID, target: target.id,
        profile: store.profile, snapshot: current, digest: try fingerprint(plan))
      try Task.checkCancellation()
      try store.record(pending)
      do {
        var args = ["upgrade", "apply", "--input", url.path, "--rollout-window", "4h"]
        if current.followServer == true { args.append("--follow-server") }
        _ = try await command(args)
      } catch {
        // A lost process or transport response cannot authorize another apply.
        if Task.isCancelled { throw CancellationError() }
      }
      return try await inspect(pending, store).snapshot
    }

    private func inspect(_ request: UpdateJournal.Intent, _ store: UpdateJournal) async throws
      -> Inspection
    {
      let url = try store.plan(request)
      let plan = try privateJSON(url)
      var result = request.snapshot
      result.state = .running
      let combined = request.snapshot.followServer == true
      let selected = request.snapshot.remote.filter {
        combined ? $0.needsUpdate : $0.id == request.target
      }
      guard let items = plan["items"]?.array, selected.first?.id == request.target,
        items.count == selected.count,
        !combined || (selected.count > 1 && request.target == binding.instanceID),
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
        plan["follow_server"] == (combined ? .bool(true) : nil)
      else {
        result.state = .blocked
        result.mark(request.target, "blocked")
        result.message =
          "The CLI could not confirm submission. Keep the original plan for inspection."
        return Inspection(snapshot: result)
      }

      let reply: JSONValue
      do {
        _ = try await authority()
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
          if phase == "completed" {
            let pending = reason.isEmpty || reason == "Final verification pending."
            display = state == "running" && pending ? "verifying" : "blocked"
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
      do { fresh = try await inventory() } catch let fault as CLIFailure
        where ["internal", "transport", "unavailable"].contains(fault.code)
      {
        for id in verified { result.mark(id, "verifying") }
        result.message = "The installation finished. Waiting for a fresh inventory."
        return try retain(result)
      }
      var observed = fresh.snapshot
      try match(request.snapshot, observed, verified: verified)
      if combined {
        observed.followServer = true
        try require(
          confirmedFounderOperation != request.operation || !observed.founder.needsUpdate,
          "The Founder no longer matches its verified receipt. Inspect the local installation.")
      }
      if request.snapshot.founder.needsUpdate && !observed.founder.needsUpdate {
        observed.founder.phase = "verify-local"
      }
      for id in verified { observed.mark(id, "verified") }
      let unresolved = observed.workers.filter {
        verified.contains($0.id) && ($0.officialRollbacks != 1 || $0.currentRollback != true)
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
      if combined && request.snapshot.founder.needsUpdate {
        if observed.founder.needsUpdate || confirmedFounderOperation != request.operation {
          observed.state = .ready
          observed.message =
            observed.founder.needsUpdate
            ? "The remote updates finished. Continue to update the Founder on this Mac."
            : "The remote updates finished. Continue to verify the Founder on this Mac."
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
    return Data(SHA256.hash(data: try JSONValue.object(fields).encoded()))
  }

  private func validID(_ value: String) -> Bool {
    value.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z"#, options: .regularExpression) != nil
  }

  private func hex(_ value: String, _ count: Int) -> Bool {
    value.utf8.count == count
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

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
