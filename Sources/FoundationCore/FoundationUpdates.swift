#if os(macOS)
  import Foundation
  import Observation

  protocol UpdateSource: Sendable {
    func versions() async throws -> FoundationUpdateSnapshot
    func check(requireAutomatic: Bool) async throws -> FoundationUpdateSnapshot
    func fleet() async throws -> FoundationFleetStatus
    func status() async throws -> FoundationUpdateSnapshot?
    func start(_ approved: FoundationUpdateSnapshot) async throws -> FoundationUpdateSnapshot
    func retryServerWait(_ approved: FoundationUpdateSnapshot) async throws
      -> FoundationUpdateSnapshot
    func advance() async throws -> FoundationUpdateSnapshot?
    func recover(_ approved: FoundationUpdateSnapshot) async throws -> FoundationUpdateSnapshot
    func confirmFounder(_ receipt: FounderInstallation.Report) async throws
  }
  extension FoundationRollout: UpdateSource {}

  protocol FounderUpdating: Sendable {
    func run(
      _ mode: FounderInstallation.Mode, approved: FoundationUpdateSnapshot,
      onPhase: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> FounderInstallation.Report
  }
  extension FounderInstallation: FounderUpdating {}

  @MainActor @Observable
  public final class FoundationUpdates {
    public private(set) var snapshot: FoundationUpdateSnapshot?
    public private(set) var fleetStatus: FoundationFleetStatus?
    public private(set) var fleetUnavailable = false
    public private(set) var showingAgentProgress = false
    public private(set) var runningVersion: String?
    public private(set) var hostedVersion: String?
    public private(set) var hostedUnavailable = false
    public private(set) var hostedChecked = false
    public private(set) var checking = false
    public private(set) var updating = false
    public private(set) var monitoring = false
    public private(set) var failure: String?
    public private(set) var stage: String?
    public private(set) var checkedAt: Date?
    public private(set) var startedAt: Date?
    public private(set) var continuing = false
    public private(set) var localPhase: String?
    private(set) var localReceipt: FounderInstallation.Report?
    public private(set) var serverPlatform = "linux-amd64"
    public let preview: Bool
    let settings: ConnectionSettings
    public let binding: IdentityBinding
    private var source: any UpdateSource
    private let hosted: HostedFoundation?
    private let founder: (any FounderUpdating)?
    private let delay: Duration
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()

    convenience init(settings: ConnectionSettings, binding: IdentityBinding, preview: Bool) {
      self.init(
        settings: settings, binding: binding, preview: preview,
        source: FoundationRollout(settings: settings, binding: binding),
        hosted: HostedFoundation(settings: settings, binding: binding),
        founder: preview || binding.isSecondaryDevice || FounderInstallation.executable == nil
          ? nil : FounderInstallation(binding: binding, settings: settings))
    }

    init(
      settings: ConnectionSettings, binding: IdentityBinding, preview: Bool = false,
      source: any UpdateSource, hosted: HostedFoundation? = nil,
      founder: (any FounderUpdating)? = nil,
      delay: Duration = .seconds(12)
    ) {
      self.settings = settings
      self.binding = binding
      self.preview = preview
      self.source = source
      self.hosted = hosted
      self.founder = founder
      self.delay = delay
    }

    public var isSecondaryFounderDevice: Bool {
      !preview && binding.isSecondaryDevice
    }
    public var needsLocalHelper: Bool {
      !preview && !isSecondaryFounderDevice
        && (snapshot?.founder.needsUpdate == true || snapshot?.founder.phase == "verify-local")
        && founder == nil
    }
    public var canStart: Bool {
      guard !preview, !checking, !updating, !monitoring, failure == nil, !needsLocalHelper,
        binding.generation > 0, !binding.instanceID.isEmpty, !binding.agentID.isEmpty,
        binding.instanceID != binding.agentID,
        let s = snapshot, s.inventoryComplete, s.server.id == binding.instanceID,
        s.founder.id == binding.agentID,
        s.founder.generation == nil || s.founder.generation == binding.generation,
        s.state != .running
      else { return false }
      if s.state == .blocked {
        return s.founder.mode == "manual" && (s.mayRecover || s.canRetryServerWait)
      }
      if isSecondaryFounderDevice { return s.canStart }
      return s.canStart
        || ((s.founder.needsUpdate || s.founder.phase == "verify-local")
          && matches(s.server, s) && s.founder.mode == "manual")
    }
    public var busy: Bool { updating || monitoring }
    public var automaticWorkers: Bool { snapshot?.automaticWorkers == true }

    // The CLI computes totals from one row per agent. Only request them
    // when the Founder explicitly opens progress, independently of approval.
    public func showAgentProgress(_ visible: Bool) {
      showingAgentProgress = visible && automaticWorkers
      if !showingAgentProgress && !preview {
        fleetStatus = nil
        fleetUnavailable = false
      }
    }

    public var fleetObservationID: String? {
      guard showingAgentProgress, !preview, automaticWorkers, let runningVersion else { return nil }
      return token.uuidString + runningVersion
    }

    public func observeFleet() async {
      guard let id = fleetObservationID else { return }
      while !Task.isCancelled && fleetObservationID == id {
        let report = try? await source.fleet()
        guard !Task.isCancelled, fleetObservationID == id else { return }
        fleetStatus = report
        fleetUnavailable = report == nil
        let active = (report?.waiting ?? 0) > 0 || (report?.updating ?? 0) > 0
        do { try await Task.sleep(for: active ? .seconds(12) : .seconds(60)) } catch { return }
      }
    }
    public var remoteOnly: Bool {
      if isSecondaryFounderDevice, snapshot?.state == .running {
        return automaticWorkers
          || (snapshot?.followServer == true && snapshot?.server.phase == "verified")
      }
      if automaticWorkers, snapshot?.state == .running, snapshot?.founder.needsUpdate == false {
        return true
      }
      guard let snapshot, snapshot.followServer == true, snapshot.state == .running,
        snapshot.server.phase == "verified"
      else { return false }
      return !snapshot.founder.needsUpdate
        || (localReceipt?.version == snapshot.latestVersion
          && localReceipt?.commit == snapshot.latestCommit)
    }
    public var targets: [FoundationUpdateTarget] {
      guard let s = snapshot else { return [] }
      var local = s.founder
      if isSecondaryFounderDevice {
        if local.needsUpdate { local.phase = "manual-device" }
      } else if let receipt = localReceipt, receipt.commit == s.latestCommit,
        receipt.version == s.latestVersion
      {
        local.version = s.latestVersion
        local.commit = s.latestCommit
        local.phase = "verified"
        local.officialRollbacks = receipt.official_rollbacks
        local.protectedArchives = receipt.protected_archives
        local.currentRollback = receipt.current_rollback
        local.needsUpdate = false
      } else if let localPhase {
        local.phase = localPhase == "ready" ? "waiting" : localPhase
      }
      return [s.server, local] + s.workers
    }
    func authorizationFailed() {
      failure = "Couldn’t verify the manual Founder. Check the connection and try again."
    }
    public var remoteUpToDate: Bool {
      guard let s = snapshot, s.inventoryComplete, !checking, !busy, failure == nil,
        s.state == .current || s.state == .completed
      else { return false }
      return ([s.server] + s.workers).allSatisfy { matches($0, s) }
    }
    public var upToDate: Bool {
      guard !isSecondaryFounderDevice, let s = snapshot, s.inventoryComplete, !checking, !busy,
        failure == nil, s.state == .current || s.state == .completed
      else { return false }
      return targets.allSatisfy { matches($0, s) }
    }

    public func changeServerPlatform(_ value: String) {
      guard !busy, !checking, !continuing, snapshot?.state != .blocked, !preview,
        ["linux-amd64", "linux-arm64"].contains(value), value != serverPlatform
      else { return }
      detach()
      snapshot = nil
      serverPlatform = value
      source = FoundationRollout(settings: settings, binding: binding, serverPlatform: value)
      refresh()
    }

    func detach() {
      showAgentProgress(false)
      token = UUID()
      readTask?.cancel()
      readTask = nil
      checking = false
      monitoring = false
    }

    // Reopening the application can resume observation, never an installation.
    func resumeObservation() {
      guard !preview, readTask == nil, !busy else { return }
      let id = token
      readTask = Task { [weak self] in
        guard let self else { return }
        defer { if token == id { readTask = nil } }
        do {
          if let active = try await source.status(), id == token {
            try await observe(active, id: id)
          }
        } catch {
          if id == token { failure = Self.describe(error) }
        }
      }
    }

    public func refresh() {
      guard !busy, !checking else { return }
      if preview {
        showPreview()
        return
      }
      detach()
      let id = token
      checking = true
      failure = nil
      stage = "Checking versions…"
      hostedChecked = false
      hostedUnavailable = false
      hostedVersion = nil
      fleetStatus = nil
      fleetUnavailable = false
      runningVersion = nil
      snapshot = nil
      readTask = Task { [weak self] in
        guard let self else { return }
        defer {
          if id == token {
            checking = false
            readTask = nil
            stage = nil
          }
        }
        if let hosted {
          Task { [weak self] in
            let value = try? await hosted.runningVersion()
            if self?.token == id, self?.runningVersion == nil { self?.runningVersion = value }
          }
          Task { [weak self] in
            do {
              let value = try await hosted.hostedVersion()
              if self?.token == id { self?.hostedVersion = value }
            } catch {
              if self?.token == id { self?.hostedUnavailable = true }
            }
            if self?.token == id { self?.hostedChecked = true }
          }
        }
        do {
          if let active = try await source.status(), id == token {
            checking = false
            stage = nil
            try await observe(active, id: id)
            return
          }
          guard id == token else { return }
          let versions = try await source.versions()
          guard id == token else { return }
          present(versions)
          if versions.automaticWorkers == true {
            checking = false
            stage = nil
            continuing = false
            return
          }
          stage =
            versions.isAgentTransition
            ? "One-time check for automatic agent updates…" : "Checking earlier installations…"
          let list = try await source.check(requireAutomatic: false)
          guard id == token else { return }
          checking = false
          stage = nil
          try await observe(list, id: id, resumed: false)
        } catch {
          if id == token { failure = Self.describe(error) }
        }
      }
    }

    private func present(_ next: FoundationUpdateSnapshot) {
      if runningVersion != next.server.version {
        fleetStatus = nil
        fleetUnavailable = false
      }
      snapshot = next
      runningVersion = next.server.version
      checkedAt = Date()
    }

    private func observe(_ initial: FoundationUpdateSnapshot, id: UUID, resumed: Bool = true)
      async throws
    {
      var value = initial
      defer { if token == id { monitoring = false } }
      while id == token {
        present(value)
        continuing = resumed && value.state == .ready
        guard value.state == .running else { return }
        monitoring = true
        try await Task.sleep(for: delay)
        guard let current = try await source.status() else {
          throw CLIFailure.protocolError(
            "The original update could not be located. Check its receipt.")
        }
        value = current
      }
    }

    private func matches(_ target: FoundationUpdateTarget, _ release: FoundationUpdateSnapshot)
      -> Bool
    {
      target.version == release.latestVersion && target.commit == release.latestCommit
    }

    // This is called only by AppModel after a fresh manual Founder identity check.
    // A user-approved sequence can advance while this task is alive. A relaunch
    // gets a read-only observer and requires an explicit continuation.
    func install(_ approved: FoundationUpdateSnapshot) async {
      guard canStart, snapshot == approved else { return }
      updating = true
      startedAt = Date()
      failure = nil
      localReceipt = nil
      continuing = false
      let activity = ProcessInfo.processInfo.beginActivity(
        options: [.idleSystemSleepDisabled, .userInitiated], reason: "Updating Foundation")
      defer {
        ProcessInfo.processInfo.endActivity(activity)
        updating = false
        localPhase = nil
        stage = nil
      }
      do {
        if approved.mayRecover {
          stage = "Checking the original pause and available storage…"
          var value = try await source.recover(approved)
          while true {
            try requireSameScope(approved, value)
            present(value)
            stage = nil
            guard value.state == .running else { return }
            try await Task.sleep(for: delay)
            guard let next = try await source.status() else {
              throw CLIFailure.protocolError(
                "The original recovery could not be located. Check its receipt.")
            }
            value = next
          }
        }
        stage = "Checking the selected release…"
        var value = try await source.check(requireAutomatic: approved.automaticWorkers == true)
        try requireSameApproval(approved, value)
        if approved.canRetryServerWait {
          guard value.canRetryServerWait, let original = approved.expiredServerPlanID,
            value.expiredServerPlanID == original
          else {
            throw CLIFailure.invalid("The expired request changed. Refresh before retrying.")
          }
        } else if value.state == .running || value.state == .blocked {
          present(value)
          return
        }
        if !isSecondaryFounderDevice {
          if approved.founder.needsUpdate {
            stage = "Checking the local Founder…"
            guard let founder else {
              throw CLIFailure.prerequisite("The signed Founder updater is missing.")
            }
            _ = try await founder.run(.precheck, approved: value) { [weak self] in
              self?.localPhase = $0
            }
            localPhase = nil
          } else if value.founder.phase == "verify-local" {
            guard let founder else {
              throw CLIFailure.prerequisite("The signed Founder updater is missing.")
            }
            stage = "Checking the previous Founder installation…"
            let receipt = try await founder.run(.status, approved: value) { [weak self] in
              self?.localPhase = $0
            }
            try receipt.validate(for: value, mode: .status)
            localReceipt = receipt
            localPhase = nil
          }
        }
        var submitted = false
        var founderConfirmed = false
        // Only the explicit retry action can replace a confirmed, unstarted request.
        // The replacement is observed through the ordinary server and Founder flow.
        if approved.canRetryServerWait {
          stage = "Requesting a new server update…"
          value = try await source.retryServerWait(approved)
        }
        while true {
          try requireSameScope(approved, value)
          present(value)
          if value.state == .blocked { return }
          // On a follow-server rollout, workers proceed independently as soon as
          // the server verifies. This click also authorizes the local Founder then.
          let delegated =
            value.server.phase == "verified"
            && (value.followServer == true
              || (value.automaticWorkers == true && value.state == .ready))
          if !isSecondaryFounderDevice && matches(value.server, approved)
            && approved.founder.needsUpdate && localReceipt == nil
            && failure == nil && (value.state != .running || delegated)
          {
            do {
              guard let founder, value.founder.version == approved.founder.version,
                value.founder.commit == approved.founder.commit
              else {
                throw CLIFailure.invalid("The Founder source changed. Check versions again.")
              }
              stage = "Updating the Founder on this Mac…"
              let receipt = try await founder.run(.apply, approved: value) { [weak self] in
                self?.localPhase = $0
              }
              try receipt.validate(for: value, mode: .apply)
              stage = "Verifying the Founder on this Mac…"
              localPhase = "verifying"
              let verifyRequest =
                delegated && approved.automaticWorkers == true && value.automaticWorkers == true
                && value.state == .ready && value.workers.isEmpty
              let fresh: FoundationUpdateSnapshot
              if verifyRequest {
                // The original automatic request checks live versions and its exact scope
                // after recording this receipt. Do not run a second discovery first.
                try await source.confirmFounder(receipt)
                guard let completed = try await source.status(), completed.state == .completed,
                  completed.automaticWorkers == true, completed.server.phase == "verified",
                  completed.founder.phase == "verified"
                else {
                  throw CLIFailure.protocolError(
                    "The original update is unconfirmed. Refresh to check its receipt.")
                }
                try requireSameScope(approved, completed)
                fresh = completed
              } else {
                fresh = try await source.versions()
              }
              guard matches(fresh.founder, approved), matches(fresh.server, approved),
                fresh.latestCommit == approved.latestCommit,
                fresh.latestVersion == approved.latestVersion
              else {
                throw CLIFailure.protocolError(
                  "The updated Founder or server version could not be verified.")
              }
              localReceipt = receipt
              localPhase = nil
              if verifyRequest {
                present(fresh)
                return
              }
              value.founder = fresh.founder
              present(value)
            } catch {
              // Do not issue a second local apply or interrupt independent workers.
              guard delegated, value.state == .running else { throw error }
              failure = Self.describe(error)
              localPhase = "failed"
            }
          }
          if !isSecondaryFounderDevice, delegated, let receipt = localReceipt, !founderConfirmed {
            try await source.confirmFounder(receipt)
            founderConfirmed = true
          }
          if value.state == .running || (delegated && value.state == .ready && founderConfirmed) {
            stage = nil
            if value.state == .running { try await Task.sleep(for: delay) }
            guard let current = try await source.status() else {
              throw CLIFailure.protocolError(
                "Waiting for the original request. Check status before continuing.")
            }
            value = current
            continue
          }
          guard failure == nil else { return }
          if value.state == .current || value.state == .completed {
            let verifiedTargets =
              isSecondaryFounderDevice
              ? ([value.server] + value.workers)
              : ([value.server, value.founder] + value.workers)
            guard verifiedTargets.allSatisfy({ matches($0, approved) }) else {
              throw CLIFailure.protocolError("One or more installations still need verification.")
            }
            break
          }
          guard !approved.canRetryServerWait, value.state == .ready, value.canStart else {
            throw CLIFailure.protocolError(
              "Foundation has no eligible next step. Check the saved request.")
          }
          stage = "Requesting maintenance through Foundation…"
          if submitted {
            guard let next = try await source.advance() else {
              throw CLIFailure.protocolError(
                "The original approval is unavailable. No new request was sent.")
            }
            value = next
          } else {
            value = try await source.start(value)
            submitted = true
          }
        }
      } catch { failure = Self.describe(error) }
    }

    private func requireSameScope(
      _ approved: FoundationUpdateSnapshot, _ fresh: FoundationUpdateSnapshot
    ) throws {
      guard fresh.inventoryComplete, fresh.server.id == binding.instanceID,
        fresh.founder.id == binding.agentID,
        fresh.founder.generation == nil || fresh.founder.generation == binding.generation,
        fresh.latestVersion == approved.latestVersion, fresh.latestCommit == approved.latestCommit,
        fresh.server.platform == approved.server.platform,
        fresh.workers.count == approved.workers.count,
        Set(fresh.workers.map(\.id)) == Set(approved.workers.map(\.id))
      else {
        throw CLIFailure.invalid(
          approved.automaticWorkers == true
            ? "The Foundation release or server changed. Check versions again."
            : "The release or the enrolled agents changed. Check versions again.")
      }
    }

    private func requireSameApproval(
      _ approved: FoundationUpdateSnapshot, _ fresh: FoundationUpdateSnapshot
    ) throws {
      try requireSameScope(approved, fresh)
      let original = [approved.server, approved.founder] + approved.workers
      let observed = [fresh.server, fresh.founder] + fresh.workers
      guard approved.followServer == fresh.followServer,
        approved.automaticWorkers == fresh.automaticWorkers,
        original.allSatisfy({ a in
          observed.contains(where: { b in
            a.id == b.id && a.version == b.version && a.commit == b.commit
              && a.generation == b.generation
              && a.mode == b.mode && a.platform == b.platform && a.needsUpdate == b.needsUpdate
          })
        })
      else {
        throw CLIFailure.invalid("An installation or agent mode changed. Check versions again.")
      }
    }

    private static func describe(_ error: Error) -> String {
      if let failure = error as? CLIFailure { return failure.message }
      return "Unable to confirm the update. Check the connection and refresh status."
    }

    private func showPreview() {
      let commit = String(repeating: "a", count: 40)
      func item(_ id: String, _ name: String, _ platform: String) -> FoundationUpdateTarget {
        .init(
          id: id, name: name, platform: platform, version: "0.3.94", commit: commit,
          phase: "available", needsUpdate: true)
      }
      var example = FoundationUpdateSnapshot(
        server: item(binding.instanceID, "Foundation", "linux-amd64"),
        founder: item(binding.agentID, "Founder", "darwin-arm64"), workers: [],
        latestVersion: "0.3.95", latestCommit: String(repeating: "b", count: 40), state: .ready)
      example.automaticWorkers = true
      example.founder.phase = "separate"
      present(example)
      fleetStatus = try? FoundationFleetStatus(
        .object([
          "total": .integer(4), "current": .integer(1), "verified": .integer(1),
          "updating": .integer(1), "waiting": .integer(0), "blocked": .integer(0),
          "manual": .integer(1),
        ]))
      hostedVersion = "0.3.94"
      hostedChecked = true
    }
  }
#endif
