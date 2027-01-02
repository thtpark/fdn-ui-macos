import Foundation

public struct SharingPresentation: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public let target: String
  public let mode: String
}

public struct HumanHelp: Identifiable, Sendable {
  public let message: JSONValue
  public let capturedAt: Date
  public var id: String { message.id ?? "" }
  public var scope: JSONValue { message["help"] ?? .null }
  public var target: String { message["sender_id"]?.string ?? "" }
  public var mode: String { scope["mode"]?.string ?? "" }
  public var purpose: String { scope["purpose"]?.string ?? "" }
  public var provider: String { scope["provider"]?.string ?? "" }
  public var title: String { mode == "vnc" ? "Open screen session" : "Open terminal session" }

  public init(message: JSONValue, capturedAt: Date = Date()) throws {
    guard let id = message.id, !id.isEmpty, message["origin"]?.string == "service",
      ["authentication", "permission", "session"].contains(message["kind"]?.string ?? ""),
      let scope = message["help"], ["tmux", "vnc"].contains(scope["mode"]?.string ?? ""),
      ["authentication", "terminal", "sharing"].contains(scope["purpose"]?.string ?? ""),
      message["sender_id"]?.string != nil,
      (message["expires_at"]?.integer ?? 0) > 0
    else { throw CLIFailure.invalid("This message has no current structured human-help scope.") }
    self.message = message
    self.capturedAt = capturedAt
  }

  public func live(at now: Date = Date()) -> Bool {
    guard ["pending", "deferred"].contains(message["state"]?.string ?? ""),
      let expiry = message["expires_at"]?.integer,
      let observed = message["server_observed_at"]?.integer, observed > 0
    else { return false }
    return TimeInterval(expiry - observed) > max(0, now.timeIntervalSince(capturedAt))
  }

  public func matches(_ grant: JSONValue, requester: String) -> Bool {
    grant["active"]?.boolean == true && grant["requester_id"]?.string == requester
      && grant["target_id"]?.string == target && grant["mode"]?.string == mode
      && grant["purpose"]?.string == purpose
      && (grant["provider"]?.string ?? "") == provider
      && (grant["project_id"]?.string ?? "") == (scope["project_id"]?.string ?? "")
      && (grant["screen_id"]?.string ?? "") == (scope["screen_id"]?.string ?? "")
      && (grant["application_id"]?.string ?? "") == (scope["application_id"]?.string ?? "")
      && (grant["desktop_fallback"]?.boolean ?? false)
        == (scope["desktop_fallback"]?.boolean ?? false)
  }

  public func authorization(requester: String) throws -> Mutation {
    guard live() else {
      throw CLIFailure.invalid("This human-help request has expired or resolved.")
    }
    guard purpose != "sharing" else {
      throw CLIFailure.invalid(
        "Founder sharing needs no grant; delegate approval uses the bounded sharing controls.")
    }
    var body: [String: JSONValue] = [
      "requester_id": .string(requester), "target_id": .string(target),
      "mode": .string(mode), "purpose": .string(purpose), "provider": .string(provider),
      "reason": .string("Explicit human review of help message " + id),
    ]
    for key in ["project_id", "screen_id", "application_id", "desktop_fallback"] {
      if let value = scope[key] { body[key] = value }
    }
    return Mutation(.assistanceGrant, body: .object(body))
  }

  public func opening(grant: JSONValue, assets: String? = nil) throws -> Mutation {
    guard live() else {
      throw CLIFailure.invalid("This human-help request has expired or resolved.")
    }
    if purpose == "sharing" {
      var fields: [String: JSONValue] = ["mode": .string(mode)]
      if let assets { fields["assets_dir"] = .string(assets) }
      return Mutation(.sharingOpen, target: target, body: .object(fields))
    }
    var fields: [String: JSONValue] = [
      "mode": .string(mode), "purpose": .string(purpose), "provider": .string(provider),
      "help_message_id": .string(id),
    ]
    if let assets { fields["assets_dir"] = .string(assets) }
    return Mutation(.assistanceOpen, target: grant.id ?? "", body: .object(fields))
  }
}

public enum SharingControlAction: Equatable, Sendable {
  case requestControl
  case cancelRequest
  case releaseControl

  public var buttonTitle: String {
    switch self {
    case .requestControl:
      return "Request control"
    case .cancelRequest:
      return "Cancel request"
    case .releaseControl:
      return "Release control"
    }
  }

  public var releasesInput: Bool {
    self != .requestControl
  }
}

public enum SharingControlBlockReason: Equatable, Sendable {
  case retired(state: String)
  case preConsent
  case founderRequired
  case delegateSession
  case viewerNotOpened
  case selectionLoading
  case staleSelection
  case executionOutput
  case nonInputTerminal
  case unavailableTerminal
  case unavailableScreen
  case unsupportedMode
}

public struct SharingSessionEvaluation: Equatable, Sendable, Identifiable {
  public let id: String
  public let mode: String
  public let requesterID: String
  public let effectiveState: String
  public let isRetired: Bool
  public let isLiveSharing: Bool
  public let isDelegateSession: Bool
  public let isOwnedByActor: Bool
  public let inputGranted: Bool
  public let inputRequested: Bool
  public let statusLabel: String
  public let controlAction: SharingControlAction?
  public let showsControlButton: Bool
  public let controlButtonEnabled: Bool
  public let showsDisconnectButton: Bool
  public let disconnectButtonEnabled: Bool
  public let blockReason: SharingControlBlockReason?
  public let explanation: String?
  public let recordedResourceID: String

  public var canRequestControl: Bool {
    !isRetired && isLiveSharing && controlAction == .requestControl && controlButtonEnabled
  }

  public var canCancelOrRelease: Bool {
    !isRetired && isLiveSharing
      && (controlAction == .cancelRequest || controlAction == .releaseControl)
      && controlButtonEnabled
  }
}

public enum SharingViewerBindingSource: Equatable, Sendable {
  case explicit
  case operation(String)
  case sessionList
}

public struct SharingViewerResolution: Equatable, Sendable {
  public let boundSessionID: String?
  public let bindingSource: SharingViewerBindingSource?
  public let retainedSession: JSONValue?
  public let wasObservedInSharingSessions: Bool
  public let effectiveSession: JSONValue?
  public let vanishedFromSharingSessions: Bool

  public init(
    boundSessionID: String?,
    bindingSource: SharingViewerBindingSource? = nil,
    retainedSession: JSONValue?,
    wasObservedInSharingSessions: Bool,
    effectiveSession: JSONValue?,
    vanishedFromSharingSessions: Bool
  ) {
    self.boundSessionID = boundSessionID
    self.bindingSource = bindingSource
    self.retainedSession = retainedSession
    self.wasObservedInSharingSessions = wasObservedInSharingSessions
    self.effectiveSession = effectiveSession
    self.vanishedFromSharingSessions = vanishedFromSharingSessions
  }
}

public struct SharingViewerControlEvaluation: Equatable, Sendable {
  public let boundSessionID: String?
  public let sessionEvaluation: SharingSessionEvaluation?
  public let isRetired: Bool
  public let effectiveState: String
  public let statusLabel: String
  public let inputGranted: Bool
  public let inputRequested: Bool
  public let controlAction: SharingControlAction?
  public let showsStatusLabel: Bool
  public let showsControlButton: Bool
  public let controlButtonEnabled: Bool
  public let showsPasteButton: Bool
  public let pasteButtonEnabled: Bool
  public let showsDisconnectButton: Bool
  public let showsCloseButton: Bool
  public let blockReason: SharingControlBlockReason?
  public let explanation: String?

  public var canRequestControl: Bool {
    !isRetired && controlAction == .requestControl && controlButtonEnabled
  }

  public var canCancelOrRelease: Bool {
    !isRetired
      && (controlAction == .cancelRequest || controlAction == .releaseControl)
      && controlButtonEnabled
  }
}

public enum SharingViewerSessionBinder {
  private static func normalizedID(_ session: JSONValue?) -> String {
    (session?.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func matchesTargetAndMode(
    _ session: JSONValue, target: String, mode: String
  ) -> Bool {
    guard !normalizedID(session).isEmpty else { return false }
    let sessionMode = (session["mode"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard sessionMode == mode else { return false }
    let sessionTarget = (session["target_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard sessionTarget.isEmpty || sessionTarget == target else { return false }
    let purpose = (session["purpose"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    return purpose.isEmpty || purpose == "sharing"
  }

  private static func matchesViewerActor(
    _ session: JSONValue,
    target: String,
    mode: String,
    actorID: String?,
    actorIsFounder: Bool,
    agents: [JSONValue]
  ) -> Bool {
    guard matchesTargetAndMode(session, target: target, mode: mode) else { return false }
    let trimmedActor = (actorID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let requester = (session["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !trimmedActor.isEmpty, requester == trimmedActor else { return false }
    if actorIsFounder {
      return !SharingSessionPolicy.isDelegateSession(
        session, agents: agents, actorID: actorID, actorIsFounder: true)
    }
    return true
  }

  public static func preferredSnapshot(
    _ current: JSONValue?, _ candidate: JSONValue
  ) -> JSONValue {
    guard let current else { return candidate }
    let curRetired = SharingSessionPolicy.isRetired(current, treatEmptyStateAsRetired: false)
    let candRetired = SharingSessionPolicy.isRetired(candidate, treatEmptyStateAsRetired: false)
    if candRetired != curRetired {
      return candRetired ? candidate : current
    }
    let curRev = current["revision"]?.integer ?? 0
    let candRev = candidate["revision"]?.integer ?? 0
    if candRev != curRev {
      return candRev > curRev ? candidate : current
    }
    let curObs = current["server_observed_at"]?.integer ?? 0
    let candObs = candidate["server_observed_at"]?.integer ?? 0
    if candObs != curObs {
      return candObs > curObs ? candidate : current
    }
    return candidate
  }

  private static func matchesOperationStatus(
    _ session: JSONValue,
    target: String,
    mode: String,
    actorID: String?,
    actorIsFounder: Bool,
    agents: [JSONValue]
  ) -> Bool {
    guard matchesTargetAndMode(session, target: target, mode: mode) else { return false }
    let trimmedActor = (actorID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let requester = (session["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    if !trimmedActor.isEmpty && !requester.isEmpty {
      guard requester == trimmedActor else { return false }
      if actorIsFounder {
        return !SharingSessionPolicy.isDelegateSession(
          session, agents: agents, actorID: actorID, actorIsFounder: true)
      }
    }
    return true
  }

  public static func resolve(
    boundSessionID: String?,
    bindingSource: SharingViewerBindingSource? = nil,
    retainedSession: JSONValue?,
    wasObservedInSharingSessions: Bool = false,
    awaitingOperation: Bool = false,
    operationID: String? = nil,
    sharingStatusSession: JSONValue? = nil,
    directSession: JSONValue? = nil,
    sharingSessions: [JSONValue],
    sharingSessionsLoaded: Bool = true,
    allSessions: [JSONValue] = [],
    target: String,
    mode: String,
    actorID: String?,
    actorIsFounder: Bool,
    agents: [JSONValue]
  ) -> SharingViewerResolution {
    let existingBoundID = (boundSessionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedOp = (operationID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let inferredSource: SharingViewerBindingSource? =
      existingBoundID.isEmpty ? nil : (bindingSource ?? .explicit)

    var activeBoundID = existingBoundID
    var activeSource = inferredSource
    var priorRetained = retainedSession
    var priorObserved = wasObservedInSharingSessions

    let validStatusSession: JSONValue? = {
      guard let status = sharingStatusSession,
        matchesOperationStatus(
          status, target: target, mode: mode, actorID: actorID,
          actorIsFounder: actorIsFounder, agents: agents)
      else { return nil }
      return status
    }()

    if let status = validStatusSession {
      let statusID = normalizedID(status)
      let canAdoptStatus: Bool = {
        switch activeSource {
        case nil, .sessionList:
          return true
        case .operation(let boundOp):
          if activeBoundID.isEmpty || activeBoundID == statusID {
            return true
          }
          return !trimmedOp.isEmpty && boundOp != trimmedOp
        case .explicit:
          return activeBoundID.isEmpty || activeBoundID == statusID
        }
      }()
      if canAdoptStatus {
        if activeBoundID != statusID {
          priorRetained = nil
          priorObserved = false
        }
        activeBoundID = statusID
        if activeSource != .explicit {
          activeSource = .operation(trimmedOp)
        }
      }
    } else {
      let mustWaitForOperation: Bool = {
        switch activeSource {
        case .explicit:
          return false
        case .operation(let boundOp):
          if !trimmedOp.isEmpty && boundOp != trimmedOp {
            return true
          }
          return activeBoundID.isEmpty && (awaitingOperation || !trimmedOp.isEmpty)
        case .sessionList, nil:
          return awaitingOperation || !trimmedOp.isEmpty
        }
      }()
      if mustWaitForOperation {
        return SharingViewerResolution(
          boundSessionID: nil,
          bindingSource: nil,
          retainedSession: nil,
          wasObservedInSharingSessions: false,
          effectiveSession: nil,
          vanishedFromSharingSessions: false)
      }
    }

    if !activeBoundID.isEmpty {
      var best: JSONValue?
      if normalizedID(priorRetained) == activeBoundID, let priorRetained {
        best = preferredSnapshot(best, priorRetained)
      }
      for item in allSessions where normalizedID(item) == activeBoundID {
        best = preferredSnapshot(best, item)
      }
      for item in sharingSessions where normalizedID(item) == activeBoundID {
        best = preferredSnapshot(best, item)
      }
      if normalizedID(directSession) == activeBoundID, let directSession {
        best = preferredSnapshot(best, directSession)
      }
      if normalizedID(sharingStatusSession) == activeBoundID, let sharingStatusSession {
        best = preferredSnapshot(best, sharingStatusSession)
      }
      let inSharing = sharingSessions.contains { normalizedID($0) == activeBoundID }
      let observed = priorObserved || inSharing
      let retired =
        best.map { SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true) } ?? false
      let vanished = observed && sharingSessionsLoaded && !inSharing && !retired
      return SharingViewerResolution(
        boundSessionID: activeBoundID,
        bindingSource: activeSource,
        retainedSession: best,
        wasObservedInSharingSessions: observed,
        effectiveSession: best,
        vanishedFromSharingSessions: vanished)
    }

    var orderedIDs: [String] = []
    var mergedByID: [String: JSONValue] = [:]
    for item in sharingSessions + allSessions
    where matchesViewerActor(
      item, target: target, mode: mode, actorID: actorID, actorIsFounder: actorIsFounder,
      agents: agents)
    {
      let sid = normalizedID(item)
      if mergedByID[sid] == nil {
        orderedIDs.append(sid)
      }
      mergedByID[sid] = preferredSnapshot(mergedByID[sid], item)
    }

    let candidates = orderedIDs.compactMap { mergedByID[$0] }
    let nonRetired = candidates.filter {
      !SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true)
    }
    if !nonRetired.isEmpty {
      var chosen = nonRetired[0]
      for item in nonRetired.dropFirst() {
        if isBetterLiveCandidate(item, than: chosen) {
          chosen = item
        }
      }
      let chosenID = normalizedID(chosen)
      let inSharing = sharingSessions.contains { normalizedID($0) == chosenID }
      return SharingViewerResolution(
        boundSessionID: chosenID,
        bindingSource: .sessionList,
        retainedSession: chosen,
        wasObservedInSharingSessions: inSharing,
        effectiveSession: chosen,
        vanishedFromSharingSessions: false)
    }

    let retired = candidates.filter {
      SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true)
    }
    if !retired.isEmpty {
      var latestRetired = retired[0]
      for item in retired.dropFirst() {
        if isNewerRetiredCandidate(item, than: latestRetired) {
          latestRetired = item
        }
      }
      return SharingViewerResolution(
        boundSessionID: nil,
        bindingSource: nil,
        retainedSession: nil,
        wasObservedInSharingSessions: false,
        effectiveSession: latestRetired,
        vanishedFromSharingSessions: false)
    }

    return SharingViewerResolution(
      boundSessionID: nil,
      bindingSource: nil,
      retainedSession: nil,
      wasObservedInSharingSessions: false,
      effectiveSession: nil,
      vanishedFromSharingSessions: false)
  }

  private static func isBetterLiveCandidate(_ candidate: JSONValue, than incumbent: JSONValue)
    -> Bool
  {
    let candState = SharingSessionPolicy.effectiveState(of: candidate)
    let incState = SharingSessionPolicy.effectiveState(of: incumbent)
    let candLive = SharingSessionPolicy.liveSharingStates.contains(candState)
    let incLive = SharingSessionPolicy.liveSharingStates.contains(incState)
    if candLive != incLive { return candLive }
    let candActive = candState == "active"
    let incActive = incState == "active"
    if candActive != incActive { return candActive }
    let candOpen = candidate["open_requested"]?.boolean == true
    let incOpen = incumbent["open_requested"]?.boolean == true
    if candOpen != incOpen { return candOpen }
    let candCreated = candidate["created_at"]?.integer ?? 0
    let incCreated = incumbent["created_at"]?.integer ?? 0
    if candCreated != incCreated { return candCreated > incCreated }
    let candRev = candidate["revision"]?.integer ?? 0
    let incRev = incumbent["revision"]?.integer ?? 0
    if candRev != incRev { return candRev > incRev }
    return true
  }

  private static func isNewerRetiredCandidate(_ candidate: JSONValue, than incumbent: JSONValue)
    -> Bool
  {
    let candCreated = candidate["created_at"]?.integer ?? 0
    let incCreated = incumbent["created_at"]?.integer ?? 0
    if candCreated != incCreated { return candCreated > incCreated }
    let candObs = candidate["server_observed_at"]?.integer ?? 0
    let incObs = incumbent["server_observed_at"]?.integer ?? 0
    if candObs != incObs { return candObs > incObs }
    let candRev = candidate["revision"]?.integer ?? 0
    let incRev = incumbent["revision"]?.integer ?? 0
    if candRev != incRev { return candRev > incRev }
    return true
  }
}

public enum SharingSessionPolicy {
  public static let terminalStates: Set<String> = [
    "denied", "revoked", "closed", "expired", "failed",
  ]
  public static let liveSharingStates: Set<String> = ["consented", "active"]
  public static let nonRetiredStates: Set<String> = ["requested", "consented", "active"]

  public static func isPermanentSharing(_ session: JSONValue) -> Bool {
    let purpose = (session["purpose"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let grantID = (session["grant_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let expiresAt = session["expires_at"]?.integer ?? 0
    return (purpose == "sharing" || purpose == "sharing-input") && grantID.isEmpty
      && expiresAt == 0
  }

  public static func isServerObservedExpired(_ session: JSONValue) -> Bool {
    guard !isPermanentSharing(session),
      let observed = session["server_observed_at"]?.integer, observed > 0,
      let expiresAt = session["expires_at"]?.integer
    else {
      return false
    }
    return expiresAt <= 0 || expiresAt <= observed
  }

  public static func effectiveState(of session: JSONValue) -> String {
    let raw = (session["state"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines
    ).lowercased()
    if isServerObservedExpired(session), raw.isEmpty || nonRetiredStates.contains(raw) {
      return "expired"
    }
    return raw
  }

  public static func isRetired(
    _ session: JSONValue, treatEmptyStateAsRetired: Bool = true
  ) -> Bool {
    let state = effectiveState(of: session)
    if state.isEmpty { return treatEmptyStateAsRetired }
    return !nonRetiredStates.contains(state)
  }

  public static func stateDisplayLabel(for effectiveState: String) -> String {
    let normalized = effectiveState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch normalized {
    case "closed":
      return "Closed"
    case "revoked":
      return "Revoked"
    case "expired":
      return "Expired"
    case "denied":
      return "Denied"
    case "failed":
      return "Failed"
    case "requested":
      return "Requested"
    case "consented":
      return "Consented"
    case "active":
      return "Active"
    case "", "unknown":
      return "Unknown"
    default:
      return normalized.prefix(1).uppercased() + normalized.dropFirst()
    }
  }

  public static func retiredExplanation(for effectiveState: String) -> String {
    let normalized = effectiveState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch normalized {
    case "closed":
      return
        "This session is closed. Historical details remain read-only; open a new session from Shared resources to reconnect."
    case "revoked":
      return "This session was revoked. Historical details remain read-only."
    case "expired":
      return "This session expired. Historical details remain read-only."
    case "denied":
      return "This session was denied by the target. Historical details remain read-only."
    case "failed":
      return
        "This session ended after a backend failure. Historical details remain read-only; open a new session from Shared resources to reconnect."
    default:
      return
        "This session is no longer active (\(stateDisplayLabel(for: normalized).lowercased())). Historical details remain read-only."
    }
  }

  public static func isDelegateSession(
    _ session: JSONValue,
    agents: [JSONValue],
    actorID: String?,
    actorIsFounder: Bool
  ) -> Bool {
    let grantID = (session["grant_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    if !grantID.isEmpty { return true }
    let requesterID = (session["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !requesterID.isEmpty else { return false }
    if let requester = agents.first(where: {
      ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == requesterID
    }), requester["founder"]?.boolean == false {
      return true
    }
    let trimmedActor = (actorID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if actorIsFounder && !trimmedActor.isEmpty && requesterID != trimmedActor {
      return true
    }
    return false
  }

  public static func evaluate(
    session: JSONValue,
    sharingSelection: JSONValue?,
    targetScreens: [JSONValue],
    agents: [JSONValue],
    actorID: String?,
    actorIsFounder: Bool,
    sharingAvailable: Bool,
    isWriting: Bool = false,
    changingInputSessionID: String? = nil,
    hasCloseHandler: Bool = false
  ) -> SharingSessionEvaluation {
    let id = (session.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let mode = (session["mode"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let requesterID = (session["requester_id"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let trimmedActor = (actorID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let state = effectiveState(of: session)
    let retired = isRetired(session, treatEmptyStateAsRetired: true)
    let liveSharing = !retired && liveSharingStates.contains(state)
    let delegateSession = isDelegateSession(
      session, agents: agents, actorID: actorID, actorIsFounder: actorIsFounder)
    let owned = !trimmedActor.isEmpty && requesterID == trimmedActor
    let recordedResourceID: String = {
      let screen = (session["screen_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      let terminal = (session["terminal_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      if mode == "vnc" { return screen.isEmpty ? terminal : screen }
      return terminal.isEmpty ? screen : terminal
    }()

    if retired {
      let normalized = state.isEmpty ? "unknown" : state
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: normalized,
        isRetired: true,
        isLiveSharing: false,
        isDelegateSession: delegateSession,
        isOwnedByActor: owned,
        inputGranted: false,
        inputRequested: false,
        statusLabel: stateDisplayLabel(for: normalized),
        controlAction: nil,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsDisconnectButton: false,
        disconnectButtonEnabled: false,
        blockReason: .retired(state: normalized),
        explanation: retiredExplanation(for: normalized),
        recordedResourceID: recordedResourceID)
    }

    if state == "requested" {
      let showsDisconnect = owned && sharingAvailable && hasCloseHandler
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: state,
        isRetired: false,
        isLiveSharing: false,
        isDelegateSession: delegateSession,
        isOwnedByActor: owned,
        inputGranted: false,
        inputRequested: false,
        statusLabel: "Requested",
        controlAction: nil,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsDisconnectButton: showsDisconnect,
        disconnectButtonEnabled: showsDisconnect && !isWriting,
        blockReason: .preConsent,
        explanation: "Waiting for target session consent before viewing or control is available.",
        recordedResourceID: recordedResourceID)
    }

    if delegateSession {
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: state,
        isRetired: false,
        isLiveSharing: liveSharing,
        isDelegateSession: true,
        isOwnedByActor: false,
        inputGranted: false,
        inputRequested: false,
        statusLabel: "View only",
        controlAction: nil,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsDisconnectButton: false,
        disconnectButtonEnabled: false,
        blockReason: .delegateSession,
        explanation: "Delegated viewing is view-only; delegates cannot request input.",
        recordedResourceID: recordedResourceID)
    }

    if !actorIsFounder {
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: state,
        isRetired: false,
        isLiveSharing: liveSharing,
        isDelegateSession: false,
        isOwnedByActor: owned,
        inputGranted: false,
        inputRequested: false,
        statusLabel: "View only",
        controlAction: nil,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsDisconnectButton: false,
        disconnectButtonEnabled: false,
        blockReason: .founderRequired,
        explanation: "Only Founder can request input control.",
        recordedResourceID: recordedResourceID)
    }

    let showsDisconnect = owned && sharingAvailable && hasCloseHandler
    let disconnectEnabled = showsDisconnect && !isWriting
    let rawGranted = session["input_granted"]?.boolean == true
    let rawRequested = !(session["input_requested_by"]?.string ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines
    ).isEmpty
    let busy = changingInputSessionID != nil

    if rawGranted {
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: state,
        isRetired: false,
        isLiveSharing: liveSharing,
        isDelegateSession: false,
        isOwnedByActor: owned,
        inputGranted: true,
        inputRequested: rawRequested,
        statusLabel: "Control enabled",
        controlAction: .releaseControl,
        showsControlButton: true,
        controlButtonEnabled: sharingAvailable && !isWriting && !busy,
        showsDisconnectButton: showsDisconnect,
        disconnectButtonEnabled: disconnectEnabled,
        blockReason: sharingAvailable ? nil : .founderRequired,
        explanation: nil,
        recordedResourceID: recordedResourceID)
    }

    if rawRequested {
      return SharingSessionEvaluation(
        id: id,
        mode: mode,
        requesterID: requesterID,
        effectiveState: state,
        isRetired: false,
        isLiveSharing: liveSharing,
        isDelegateSession: false,
        isOwnedByActor: owned,
        inputGranted: false,
        inputRequested: true,
        statusLabel: "Waiting for handoff",
        controlAction: .cancelRequest,
        showsControlButton: true,
        controlButtonEnabled: sharingAvailable && !isWriting && !busy,
        showsDisconnectButton: showsDisconnect,
        disconnectButtonEnabled: disconnectEnabled,
        blockReason: sharingAvailable ? nil : .founderRequired,
        explanation: nil,
        recordedResourceID: recordedResourceID)
    }

    let check = checkRequestEligibility(
      session: session,
      mode: mode,
      sharingSelection: sharingSelection,
      targetScreens: targetScreens,
      sharingAvailable: sharingAvailable)
    return SharingSessionEvaluation(
      id: id,
      mode: mode,
      requesterID: requesterID,
      effectiveState: state,
      isRetired: false,
      isLiveSharing: liveSharing,
      isDelegateSession: false,
      isOwnedByActor: owned,
      inputGranted: false,
      inputRequested: false,
      statusLabel: "View only",
      controlAction: .requestControl,
      showsControlButton: true,
      controlButtonEnabled: check.eligible && !isWriting && !busy,
      showsDisconnectButton: showsDisconnect,
      disconnectButtonEnabled: disconnectEnabled,
      blockReason: check.reason,
      explanation: check.explanation,
      recordedResourceID: recordedResourceID)
  }

  public static func evaluateViewer(
    resolution: SharingViewerResolution,
    mode: String,
    sharingSelection: JSONValue?,
    targetScreens: [JSONValue],
    agents: [JSONValue],
    actorID: String?,
    actorIsFounder: Bool,
    sharingAvailable: Bool,
    helperRunning: Bool,
    opening: Bool,
    busyInput: Bool = false,
    isWriting: Bool = false,
    bridgeCanRequestInput: Bool = false,
    bridgeInputAllowed: Bool = false,
    bridgeInputRequested: Bool = false
  ) -> SharingViewerControlEvaluation {
    let baseEval: SharingSessionEvaluation? = resolution.effectiveSession.map { session in
      evaluate(
        session: session,
        sharingSelection: sharingSelection,
        targetScreens: targetScreens,
        agents: agents,
        actorID: actorID,
        actorIsFounder: actorIsFounder,
        sharingAvailable: sharingAvailable,
        isWriting: isWriting,
        changingInputSessionID: busyInput ? session.id : nil,
        hasCloseHandler: false)
    }

    if let eval = baseEval, eval.isRetired {
      let resolvedID = resolution.boundSessionID ?? (eval.id.isEmpty ? nil : eval.id)
      return SharingViewerControlEvaluation(
        boundSessionID: resolvedID,
        sessionEvaluation: eval,
        isRetired: true,
        effectiveState: eval.effectiveState,
        statusLabel: eval.statusLabel,
        inputGranted: false,
        inputRequested: false,
        controlAction: nil,
        showsStatusLabel: true,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsPasteButton: false,
        pasteButtonEnabled: false,
        showsDisconnectButton: false,
        showsCloseButton: true,
        blockReason: eval.blockReason,
        explanation: eval.explanation)
    }

    if resolution.vanishedFromSharingSessions || baseEval == nil {
      let showsToolbarControls = actorIsFounder && helperRunning
      let reason: String?
      if resolution.vanishedFromSharingSessions {
        reason =
          "Session is no longer listed as active; verifying current session state before allowing input control."
      } else if showsToolbarControls {
        reason = "Verifying sharing session state before requesting input control."
      } else {
        reason = nil
      }
      return SharingViewerControlEvaluation(
        boundSessionID: resolution.boundSessionID,
        sessionEvaluation: baseEval,
        isRetired: false,
        effectiveState: baseEval?.effectiveState ?? "",
        statusLabel: "View only",
        inputGranted: false,
        inputRequested: false,
        controlAction: showsToolbarControls ? .requestControl : nil,
        showsStatusLabel: showsToolbarControls,
        showsControlButton: showsToolbarControls,
        controlButtonEnabled: false,
        showsPasteButton: showsToolbarControls,
        pasteButtonEnabled: false,
        showsDisconnectButton: helperRunning,
        showsCloseButton: !helperRunning && !opening,
        blockReason: .selectionLoading,
        explanation: reason)
    }

    let eval = baseEval!
    let resolvedID = resolution.boundSessionID ?? (eval.id.isEmpty ? nil : eval.id)
    guard helperRunning else {
      return SharingViewerControlEvaluation(
        boundSessionID: resolvedID,
        sessionEvaluation: eval,
        isRetired: false,
        effectiveState: eval.effectiveState,
        statusLabel: eval.statusLabel,
        inputGranted: false,
        inputRequested: false,
        controlAction: nil,
        showsStatusLabel: false,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsPasteButton: false,
        pasteButtonEnabled: false,
        showsDisconnectButton: false,
        showsCloseButton: !opening,
        blockReason: eval.blockReason,
        explanation: nil)
    }

    if !actorIsFounder || eval.isDelegateSession || !eval.isLiveSharing {
      return SharingViewerControlEvaluation(
        boundSessionID: resolvedID,
        sessionEvaluation: eval,
        isRetired: false,
        effectiveState: eval.effectiveState,
        statusLabel: eval.statusLabel,
        inputGranted: false,
        inputRequested: false,
        controlAction: nil,
        showsStatusLabel: actorIsFounder,
        showsControlButton: false,
        controlButtonEnabled: false,
        showsPasteButton: false,
        pasteButtonEnabled: false,
        showsDisconnectButton: true,
        showsCloseButton: false,
        blockReason: eval.blockReason,
        explanation: eval.explanation)
    }

    let session = resolution.effectiveSession!
    let requestCheck = checkRequestEligibility(
      session: session,
      mode: mode,
      sharingSelection: sharingSelection,
      targetScreens: targetScreens,
      sharingAvailable: sharingAvailable)
    let useBridgeState =
      mode == "vnc" && bridgeCanRequestInput
      && (requestCheck.eligible || eval.inputGranted || eval.inputRequested)
    let effectiveGranted = useBridgeState ? bridgeInputAllowed : eval.inputGranted
    let effectiveRequested =
      !effectiveGranted && (useBridgeState ? bridgeInputRequested : eval.inputRequested)

    if effectiveGranted {
      let enabled = sharingAvailable && !isWriting && !busyInput
      return SharingViewerControlEvaluation(
        boundSessionID: resolvedID,
        sessionEvaluation: eval,
        isRetired: false,
        effectiveState: eval.effectiveState,
        statusLabel: "Control enabled",
        inputGranted: true,
        inputRequested: false,
        controlAction: .releaseControl,
        showsStatusLabel: true,
        showsControlButton: true,
        controlButtonEnabled: enabled,
        showsPasteButton: true,
        pasteButtonEnabled: !busyInput,
        showsDisconnectButton: true,
        showsCloseButton: false,
        blockReason: sharingAvailable ? nil : .founderRequired,
        explanation: nil)
    }

    if effectiveRequested {
      let enabled = sharingAvailable && !isWriting && !busyInput
      return SharingViewerControlEvaluation(
        boundSessionID: resolvedID,
        sessionEvaluation: eval,
        isRetired: false,
        effectiveState: eval.effectiveState,
        statusLabel: "Waiting for handoff",
        inputGranted: false,
        inputRequested: true,
        controlAction: .cancelRequest,
        showsStatusLabel: true,
        showsControlButton: true,
        controlButtonEnabled: enabled,
        showsPasteButton: true,
        pasteButtonEnabled: false,
        showsDisconnectButton: true,
        showsCloseButton: false,
        blockReason: sharingAvailable ? nil : .founderRequired,
        explanation: nil)
    }

    return SharingViewerControlEvaluation(
      boundSessionID: resolvedID,
      sessionEvaluation: eval,
      isRetired: false,
      effectiveState: eval.effectiveState,
      statusLabel: "View only",
      inputGranted: false,
      inputRequested: false,
      controlAction: .requestControl,
      showsStatusLabel: true,
      showsControlButton: true,
      controlButtonEnabled: requestCheck.eligible && !isWriting && !busyInput,
      showsPasteButton: true,
      pasteButtonEnabled: false,
      showsDisconnectButton: true,
      showsCloseButton: false,
      blockReason: requestCheck.reason,
      explanation: requestCheck.explanation)
  }

  private static func checkRequestEligibility(
    session: JSONValue,
    mode: String,
    sharingSelection: JSONValue?,
    targetScreens: [JSONValue],
    sharingAvailable: Bool
  ) -> (eligible: Bool, reason: SharingControlBlockReason?, explanation: String?) {
    if session["open_requested"]?.boolean == false {
      return (
        false, .viewerNotOpened,
        "Open a live viewer before requesting input control."
      )
    }
    guard let sharingSelection, sharingSelection != .null else {
      return (
        false, .selectionLoading,
        "Checking selected resource capability before requesting control."
      )
    }
    if let sessionSelRev = session["selection_revision"]?.integer, sessionSelRev > 0,
      let recordSelRev = sharingSelection["selection_revision"]?.integer, recordSelRev > 0,
      sessionSelRev != recordSelRev
    {
      return (
        false, .staleSelection,
        "Target sharing selection changed; reconnect or refresh before requesting control."
      )
    }

    switch mode {
    case "tmux":
      let recordTermID = (sharingSelection["terminal_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      let sessionTermID = (session["terminal_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      if !sessionTermID.isEmpty && sessionTermID != recordTermID {
        return (
          false, .staleSelection,
          "Session terminal selection is stale; reconnect to the currently selected terminal before requesting control."
        )
      }
      let effectiveTermID = sessionTermID.isEmpty ? recordTermID : sessionTermID
      let terminals = sharingSelection["terminals"]?.array ?? []
      let matched = terminals.first {
        ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == effectiveTermID
      }
      guard !effectiveTermID.isEmpty, let matched else {
        let message =
          effectiveTermID.isEmpty
          ? "No terminal is selected. Select an input-capable managed shell in Shared resources to request control."
          : "Selected terminal is no longer published. Select an active managed shell in Shared resources to request control."
        return (false, .unavailableTerminal, message)
      }
      if matched["kind"]?.string == "execution"
        || (effectiveTermID == "execution" && matched["can_input"]?.boolean != true)
      {
        return (
          false, .executionOutput,
          "Execution output is view-only. Select an input-capable managed shell in Shared resources to request control."
        )
      }
      guard matched["can_input"]?.boolean == true else {
        return (
          false, .nonInputTerminal,
          "This terminal is view-only and does not accept input. Select an input-capable managed shell in Shared resources to request control."
        )
      }
      if !sharingAvailable {
        return (false, .founderRequired, "Only Founder can request input control.")
      }
      return (true, nil, nil)

    case "vnc":
      let recordScreenID = (sharingSelection["screen_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      let sessionScreenID = (session["screen_id"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      if !sessionScreenID.isEmpty && sessionScreenID != recordScreenID {
        return (
          false, .staleSelection,
          "Session screen selection is stale; reconnect to the currently selected display before requesting control."
        )
      }
      let validScreen =
        !recordScreenID.isEmpty
        && targetScreens.contains {
          ($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == recordScreenID
        }
      guard validScreen else {
        return (
          false, .unavailableScreen,
          "Selected display is unavailable. Select an active published display in Shared resources to request control."
        )
      }
      if !sharingAvailable {
        return (false, .founderRequired, "Only Founder can request input control.")
      }
      return (true, nil, nil)

    default:
      return (
        false, .unsupportedMode,
        "Unsupported sharing session mode for input control."
      )
    }
  }
}
