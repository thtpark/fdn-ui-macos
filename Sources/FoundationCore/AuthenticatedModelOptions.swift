import Foundation

public struct AuthenticatedModelProvider: Identifiable, Sendable {
  public let id: String
  public let models: [String]
  public let freshSeconds: Int64
  public var name: String {
    ["codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity CLI", "local": "Local"][
      id] ?? id
  }
}

public struct ModelOptionComputer: Identifiable, Sendable {
  public let id: String
  public let name: String
  public let generation: Int64
  public let providers: [AuthenticatedModelProvider]
  public var binding: JSONValue {
    .object(["binding_id": .string(id), "generation": .integer(generation)])
  }
}

public struct AuthenticatedModelOptions: Sendable {
  public let agentID: String
  public let computers: [ModelOptionComputer]
  public let requestStartedUptime: TimeInterval

  public init(_ value: JSONValue, agentID: String, requestStartedUptime: TimeInterval) throws {
    guard value["agent_id"]?.string == agentID,
      let server = value["server_observed_at"]?.integer, server > 0,
      let reported = value["computers"]?.array
    else { throw CLIFailure.protocolError("Model options lack the exact agent and server clock.") }
    self.agentID = agentID
    self.requestStartedUptime = requestStartedUptime
    var computers: [ModelOptionComputer] = []
    var bindings = Set<String>()
    for computer in reported {
      let id = try computer.requiredString("binding_id")
      guard bindings.insert(id).inserted,
        let generation = computer["generation"]?.integer, generation > 0,
        let received = computer["received_at"]?.integer, received > 0,
        let stale = computer["stale"]?.boolean,
        let observation = computer["observation"],
        observation["version"]?.integer == 1,
        let observed = observation["observed_at"]?.integer, observed > 0,
        let providers = observation["providers"]?.array, providers.count <= 4
      else { throw CLIFailure.protocolError("Model catalog lacks current computer-bound facts.") }
      var choices: [AuthenticatedModelProvider] = []
      var names = Set<String>()
      var total = 0
      for provider in providers {
        let name = try provider.requiredString("provider")
        guard ["codex", "copilot", "antigravity", "local"].contains(name),
          names.insert(name).inserted,
          let auth = provider["authentication"]?.string,
          [
            "unknown", "authenticated", "login-required", "credentials-present-unverified",
            "credentials-rejected", "signed-in", "sign-in-required",
          ].contains(auth),
          let at = provider["observed_at"]?.integer, at > 0, at <= observed,
          let rawModels = provider["models"]?.array
        else { throw CLIFailure.protocolError("Model catalog contains invalid provider facts.") }
        let models = try rawModels.map { value -> String in
          guard let model = value.string,
            model.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._:/+-]{0,255}$", options: .regularExpression)
              != nil
          else { throw CLIFailure.protocolError("Model catalog contains an unsafe model ID.") }
          return model
        }
        total += models.count
        guard total <= 1000, Set(models).count == models.count,
          models.isEmpty
            || (auth == "authenticated"
              && provider["problem_code"] == nil && provider["model_problem"] == nil)
        else {
          throw CLIFailure.protocolError("Model catalog contradicts authentication or its budget.")
        }
        let age = max(0, server - received) + max(0, observed - at)
        if !stale && server >= received && auth == "authenticated"
          && provider["problem_code"] == nil && age <= 90
        {
          choices.append(.init(id: name, models: models, freshSeconds: 90 - age))
        }
      }
      computers.append(
        .init(
          id: id, name: computer["device_name"]?.string ?? id, generation: generation,
          providers: choices))
    }
    self.computers = computers
  }

  public func providers(
    on computer: String, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  )
    -> [AuthenticatedModelProvider]
  {
    guard uptime >= requestStartedUptime else { return [] }
    let elapsed = uptime - requestStartedUptime
    return computers.first { $0.id == computer }?.providers.filter {
      elapsed <= Double($0.freshSeconds)
    } ?? []
  }

  public func binding(
    for computer: String, provider: String, model: String,
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) throws -> JSONValue {
    guard let source = computers.first(where: { $0.id == computer }),
      let option = providers(on: computer, uptime: uptime).first(where: { $0.id == provider }),
      model.isEmpty || option.models.contains(model)
    else {
      throw CLIFailure.invalid(
        "Choose a freshly reported authenticated provider/model on the selected computer.")
    }
    return source.binding
  }
}
