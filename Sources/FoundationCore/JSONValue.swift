import Foundation

public enum JSONValue: Codable, Hashable, Sendable {
  case object([String: JSONValue])
  case array([JSONValue])
  case string(String)
  case integer(Int64)
  case unsigned(UInt64)
  case number(Double)
  case bool(Bool)
  case null

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .integer(value)
    } else if let value = try? container.decode(UInt64.self) {
      self = .unsigned(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .object(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .integer(let value): try container.encode(value)
    case .unsigned(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .bool(let value): try container.encode(value)
    case .null: try container.encodeNil()
    }
  }

  public subscript(_ key: String) -> JSONValue? {
    guard case .object(let object) = self else { return nil }
    return object[key]
  }

  public var string: String? { if case .string(let value) = self { value } else { nil } }
  public var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
  public var boolean: Bool? { if case .bool(let value) = self { value } else { nil } }
  public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
  public var object: [String: JSONValue]? {
    if case .object(let value) = self { value } else { nil }
  }
  public var id: String? {
    self["id"]?.string ?? self["agent_id"]?.string ?? self["entry_id"]?.string
  }

  public func requiredString(_ key: String) throws -> String {
    guard let value = self[key]?.string, !value.isEmpty else {
      throw CLIFailure.protocolError("Required string '\(key)' is missing or invalid.")
    }
    return value
  }

  public func requiredInteger(_ key: String) throws -> Int64 {
    guard let value = self[key]?.integer else {
      throw CLIFailure.protocolError("Required integer '\(key)' is missing or invalid.")
    }
    return value
  }

  public func encoded(pretty: Bool = false) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting =
      pretty
      ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      : [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  public var display: String {
    switch self {
    case .string(let value): value
    case .integer(let value): String(value)
    case .unsigned(let value): String(value)
    case .number(let value): String(value)
    case .bool(let value): value ? "Yes" : "No"
    case .null: "Not supplied"
    case .array(let value): "\(value.count) items"
    case .object(let value): "\(value.count) fields"
    }
  }
}

public struct CLIFailure: Error, LocalizedError, Codable, Hashable, Sendable {
  public let code: String
  public let message: String
  public let retryable: Bool

  public init(code: String, message: String, retryable: Bool = false) {
    self.code = code
    self.message = message
    self.retryable = retryable
  }

  public var errorDescription: String? { "\(code): \(message)" }
  public var outcomeMayBeUnknown: Bool {
    !["invalid", "not-found", "permission-denied", "conflict", "prerequisite"].contains(code)
  }
  public static func protocolError(_ message: String) -> Self {
    .init(code: "incompatible", message: message)
  }
  public static func invalid(_ message: String) -> Self { .init(code: "invalid", message: message) }
  public static func prerequisite(_ message: String) -> Self {
    .init(code: "prerequisite", message: message)
  }
}

public struct CLIResponse: Sendable {
  public let data: JSONValue
  public let operationID: String?
  public let warnings: [String]

  public init(data: JSONValue, operationID: String?, warnings: [String]) {
    self.data = data
    self.operationID = operationID
    self.warnings = warnings
  }

  public static func decode(_ bytes: Data, exitStatus: Int32? = nil) throws -> Self {
    struct Envelope: Decodable {
      let ok: Bool
      let data: JSONValue?
      let operationID: String?
      let warnings: [String]
      let error: CLIFailure?
      enum CodingKeys: String, CodingKey {
        case ok, data, warnings, error
        case operationID = "operation_id"
      }
      init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        data = container.contains(.data) ? try container.decode(JSONValue.self, forKey: .data) : nil
        operationID = try container.decodeIfPresent(String.self, forKey: .operationID)
        warnings = try container.decode([String].self, forKey: .warnings)
        error = try container.decodeIfPresent(CLIFailure.self, forKey: .error)
      }
    }
    let envelope: Envelope
    do { envelope = try JSONDecoder().decode(Envelope.self, from: bytes) } catch {
      throw CLIFailure.protocolError(
        "The CLI did not return a valid structured envelope. No result was accepted.")
    }
    if envelope.ok {
      guard exitStatus == nil || exitStatus == 0, envelope.error == nil, let data = envelope.data
      else {
        throw CLIFailure.protocolError("The CLI success envelope, data and exit status disagree.")
      }
      return Self(data: data, operationID: envelope.operationID, warnings: envelope.warnings)
    }
    guard let fault = envelope.error else {
      throw CLIFailure.protocolError("The CLI error envelope has no fault.")
    }
    let exits: [String: Int32] = [
      "invalid": 2, "not-found": 3, "permission-denied": 4, "conflict": 5,
      "prerequisite": 6, "unavailable": 7, "provider-failed": 8, "internal": 9, "cancelled": 130,
    ]
    guard let expected = exits[fault.code], exitStatus == nil || exitStatus == expected else {
      throw CLIFailure.protocolError("The CLI fault and exit status disagree.")
    }
    throw fault
  }
}

public struct ConnectionSettings: Codable, Hashable, Sendable {
  public var executable: String
  public var configuration: String

  public init(executable: String = "", configuration: String = "") {
    self.executable = executable
    self.configuration = configuration
  }

  public func validate() throws {
    guard executable.hasPrefix("/"), !executable.contains("\0") else {
      throw CLIFailure.invalid("Choose an absolute path to the installed agent-cli executable.")
    }
    guard configuration.isEmpty || (configuration.hasPrefix("/") && !configuration.contains("\0"))
    else {
      throw CLIFailure.invalid(
        "The configuration must be an absolute path, or empty for the CLI default.")
    }
  }

  public func resolvedWorkerConfiguration(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> String {
    try validate()
    if !configuration.isEmpty { return configuration }
    if let scoped = environment["FDN_WORKER_CONFIG"], !scoped.isEmpty {
      guard scoped.hasPrefix("/"), !scoped.contains("\0"), !scoped.contains("\n"),
        !scoped.contains("\r"), Self.cleanAbsolutePath(scoped) == scoped
      else {
        throw CLIFailure.prerequisite(
          "The default CLI worker configuration is invalid. Choose an explicit configuration in Connection."
        )
      }
      return scoped
    }
    guard let rawHome = environment["HOME"], rawHome.hasPrefix("/"), !rawHome.contains("\0"),
      !rawHome.contains("\n"), !rawHome.contains("\r")
    else {
      throw CLIFailure.prerequisite(
        "The default CLI worker configuration is unavailable. Choose an explicit configuration in Connection."
      )
    }
    let home = Self.trimTrailingSlashes(rawHome)
    guard !home.isEmpty, home != "/", Self.cleanAbsolutePath(home) == home else {
      throw CLIFailure.prerequisite(
        "The default CLI worker configuration is unavailable. Choose an explicit configuration in Connection."
      )
    }
    return home + "/.foundation/config/agent.json"
  }

  static func cleanAbsolutePath(_ path: String) -> String {
    guard path.hasPrefix("/") else { return path }
    var stack: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." {
        if !stack.isEmpty { stack.removeLast() }
      } else {
        stack.append(part)
      }
    }
    return "/" + stack.joined(separator: "/")
  }

  private static func trimTrailingSlashes(_ path: String) -> String {
    var end = path.endIndex
    while end > path.startIndex {
      let before = path.index(before: end)
      guard path[before] == "/" else { break }
      if before == path.startIndex { return "/" }
      end = before
    }
    return String(path[..<end])
  }
}

public struct IdentityBinding: Codable, Hashable, Sendable {
  public let instanceID: String
  public let agentID: String
  public let deviceID: String
  public let generation: Int64

  public init(_ value: JSONValue) throws {
    instanceID = try value.requiredString("instance_id")
    agentID = try value.requiredString("agent_id")
    let rawDevice = value["device_id"]?.string ?? ""
    deviceID = rawDevice.isEmpty ? agentID : rawDevice
    generation = try value.requiredInteger("generation")
    guard generation > 0 else {
      throw CLIFailure.protocolError("The identity key generation must be positive.")
    }
  }

  public var isOriginalComputer: Bool {
    !agentID.isEmpty && (deviceID.isEmpty || deviceID == agentID)
  }

  public var isSecondaryDevice: Bool {
    !isOriginalComputer
  }
}

public struct AgentSnapshot: Sendable {
  public let raw: JSONValue
  public let id: String
  public let name: String
  public let mode: String
  public let revision: Int64
  public let founder: Bool
  public let active: Bool

  public init(_ value: JSONValue) throws {
    raw = value
    id = try value.requiredString("id")
    name = try value.requiredString("name")
    mode = try value.requiredString("mode")
    revision = try value.requiredInteger("revision")
    guard let founder = value["founder"]?.boolean, let active = value["active"]?.boolean,
      ["ai", "manual"].contains(mode), revision > 0
    else {
      throw CLIFailure.protocolError(
        "The authoritative agent role, state, mode or revision is invalid.")
    }
    self.founder = founder
    self.active = active && value["banned"]?.boolean != true
  }
}
