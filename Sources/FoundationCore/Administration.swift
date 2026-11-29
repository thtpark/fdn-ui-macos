import Foundation

public struct AgentAdditionRequest: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public var draft: AgentAdditionDraft

  public init(draft: AgentAdditionDraft = .init()) {
    self.draft = draft
  }
}

public struct AgentAdditionDraft: Equatable, Sendable {
  public var name = ""
  public var host = ""
  public var user = ""
  public var port = "22"
  public var identityFile = ""
  public var viaFoundation = false

  public init() {}

  public static func from(mutation: Mutation) -> AgentAdditionDraft {
    var draft = AgentAdditionDraft()
    draft.name = mutation.body["name"]?.string ?? ""
    draft.host = mutation.body["host"]?.string ?? ""
    draft.user = mutation.body["user"]?.string ?? ""
    if let port = mutation.body["port"]?.integer {
      draft.port = String(port)
    }
    draft.identityFile = mutation.body["identity_file"]?.string ?? ""
    draft.viaFoundation = mutation.body["via_foundation"]?.boolean == true
    return draft
  }

  public func mutation() throws -> Mutation {
    guard let port = Int(port), (1...65535).contains(port),
      name.range(of: "^[A-Za-z][A-Za-z0-9 _.-]{0,63}$", options: .regularExpression) != nil,
      user.range(of: "^[A-Za-z_][A-Za-z0-9._-]{0,63}$", options: .regularExpression) != nil,
      user != "root", !host.isEmpty, host.utf8.count <= 64,
      host.unicodeScalars.allSatisfy({
        CharacterSet(charactersIn: "0123456789abcdefABCDEF.:").contains($0)
      }),
      identityFile.isEmpty || (identityFile.hasPrefix("/") && !identityFile.contains("\0"))
    else {
      throw CLIFailure.invalid(
        "Provide an agent name, literal IP, existing non-root SSH username, port 1-65535 and an optional absolute key-file path."
      )
    }
    var fields: [String: JSONValue] = [
      "name": .string(name), "host": .string(host), "user": .string(user),
      "port": .integer(Int64(port)), "identity_file": .string(identityFile),
    ]
    if viaFoundation { fields["via_foundation"] = .bool(true) }
    return Mutation(.agentAdd, body: .object(fields))
  }
}

public struct AssistanceAuthorization: Sendable {
  public var target = ""
  public var provider = "codex"
  public var mode = "tmux"
  public var reason = ""
  public var screen: JSONValue?
  public var application = ""
  public var desktopFallback = false

  public init(target: String = "") { self.target = target }

  public func mutation(requester: String) throws -> Mutation {
    var fields: [String: JSONValue] = [
      "requester_id": .string(requester), "target_id": .string(target),
      "provider": .string(provider), "mode": .string(mode),
      "purpose": .string("authentication"), "reason": .string(reason),
    ]
    if mode == "vnc" {
      guard let screen, let id = screen.id ?? screen["id"]?.string,
        (screen["width"]?.integer ?? 0) > 0, (screen["height"]?.integer ?? 0) > 0,
        ["screen", "desktop"].contains(screen["scope"]?.string ?? ""),
        !application.isEmpty,
        screen["applications"]?.array?.contains(.string(application)) == true,
        screen["scope"]?.string != "desktop" || desktopFallback
      else {
        throw CLIFailure.invalid(
          "VNC requires an advertised real screen and configured application. Whole-desktop capture needs explicit fallback authorization; headless targets cannot use VNC."
        )
      }
      fields["screen_id"] = .string(id)
      fields["application_id"] = .string(application)
      fields["desktop_fallback"] = .bool(desktopFallback)
    }
    let mutation = Mutation(.assistanceGrant, body: .object(fields))
    try mutation.validate()
    return mutation
  }
}

public struct ProtectedInvocation: Sendable {
  public let settings: ConnectionSettings
  public let arguments: [String]
  public let operationID: String
  public let vnc: Bool
  public let kind: Mutation.Kind
  public let target: String

  public init(settings: ConnectionSettings, mutation: Mutation, operationID: String) throws {
    try settings.validate()
    try mutation.validate()
    guard mutation.requiresProtectedTerminal,
      operationID.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", options: .regularExpression)
        != nil
    else { throw CLIFailure.invalid("Choose an explicit protected action and operation.") }
    var prefix =
      mutation.kind == .sharingOpen
      ? ["--operation-id", operationID] : ["--timeout", "300", "--operation-id", operationID]
    if !settings.configuration.isEmpty { prefix += ["--config", settings.configuration] }
    self.settings = settings
    self.arguments = prefix + (try mutation.arguments())
    self.operationID = operationID
    self.kind = mutation.kind
    self.target = mutation.target
    self.vnc =
      [.assistanceOpen, .sharingOpen].contains(mutation.kind)
      && mutation.body["mode"]?.string == "vnc"
  }
}
