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
