#if os(macOS)
  import Foundation

  /// Read-only observations from this Foundation. Neither value selects an installation source.
  public struct HostedFoundation: Sendable {
    private let settings: ConnectionSettings
    private let binding: IdentityBinding
    private let runner: any ProcessRunning

    public init(settings: ConnectionSettings, binding: IdentityBinding) {
      self.init(settings: settings, binding: binding, runner: NativeProcessRunner())
    }

    init(settings: ConnectionSettings, binding: IdentityBinding, runner: any ProcessRunning) {
      self.settings = settings
      self.binding = binding
      self.runner = runner
    }

    /// The authenticated service's own health response also works when GitHub is unavailable.
    public func runningVersion() async throws -> String {
      try await checkFounder()
      let result = try await read(["doctor"])
      guard result["agent_id"]?.string == binding.agentID,
        result["tls_and_authentication"]?.string == "verified",
        let version = result["service"]?["version"]?.string,
        version.utf8.count <= 128,
        version.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9.+_-]*/) != nil
      else { throw CLIFailure.protocolError("Foundation did not report a valid running version.") }
      try await checkIdentity()
      return version
    }

    /// The registry is ordered by ID, not by version. Only an unambiguous, locally built
    /// Foundation product with an unrevoked stable release can supply this label.
    public func hostedVersion() async throws -> String? {
      try await checkFounder()
      let version = try await catalogVersion()
      try await checkIdentity()
      return version
    }

    private func catalogVersion() async throws -> String? {
      var product: JSONValue?
      try await scan(["software", "list"]) { item in
        let kind = try item.requiredString("kind")
        guard kind == "foundation" else { return }
        let provenance = try item.requiredString("provenance")
        guard provenance == "internal" || provenance == "fork" else { return }
        guard product == nil else {
          throw CLIFailure(code: "conflict", message: "Multiple hosted Foundation products found.")
        }
        product = item
      }
      guard let product else { return nil }
      let id = try product.requiredString("id")
      let project = try product.requiredString("project_id")
      let repository = try product.requiredString("repository_id")
      guard id.wholeMatch(of: /product_[0-9a-f]{32}/) != nil else { throw Self.invalidCatalog }
      var versions: [String: String] = [:]
      var latest: (components: [UInt64], label: String)?
      try await scan(["release", "list", "--product", id]) { item in
        let releaseID = try item.requiredString("id")
        guard let revoked = item["revoked"]?.boolean, let manifest = item["manifest"],
          manifest["format_version"]?.integer == 1,
          manifest["instance_id"]?.string == binding.instanceID,
          manifest["release_id"]?.string == releaseID,
          manifest["kind"]?.string == "foundation", manifest["product_id"]?.string == id,
          manifest["project_id"]?.string == project,
          manifest["source"]?["repository_id"]?.string == repository
        else { throw Self.invalidCatalog }
        guard !revoked else { return }
        let version = try manifest.requiredString("version")
        guard let components = Self.stableComponents(version) else { return }
        guard let commit = manifest["source"]?["commit"]?.string,
          commit.wholeMatch(of: /[0-9a-f]{40}/) != nil,
          versions[version] == nil || versions[version] == commit,
          item["key_id"]?.string?.isEmpty == false,
          item["signature"]?.string?.isEmpty == false
        else { throw Self.invalidCatalog }
        versions[version] = commit
        if latest?.components.lexicographicallyPrecedes(components) ?? true {
          latest = (components, version)
        }
      }
      return latest?.label
    }

    private static func stableComponents(_ version: String) -> [UInt64]? {
      guard version.utf8.count <= 128 else { return nil }
      let parts = version.split(separator: ".", omittingEmptySubsequences: false)
      let numbers = parts.compactMap { UInt64($0) }
      guard parts.count == 3, numbers.count == 3,
        numbers.map({ String($0) }).joined(separator: ".") == version
      else { return nil }
      return numbers
    }

    private static let invalidCatalog = CLIFailure.protocolError(
      "The hosted Foundation catalog is incomplete or inconsistent.")

    private func scan(_ command: [String], visit: (JSONValue) throws -> Void) async throws {
      var cursors = Set<String>()
      var cursor: [String] = []
      for _ in 0..<8 {
        let page = try await read(command + ["--limit", "50"] + cursor)
        guard let items = page["items"]?.array, items.count <= 50 else { throw Self.invalidCatalog }
        for item in items { try visit(item) }
        guard let next = page["next_cursor"] else { return }
        guard let token = next.string, token.utf8.count <= 4096,
          token.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil, cursors.insert(token).inserted
        else { throw Self.invalidCatalog }
        cursor = ["--cursor", token]
      }
      throw Self.invalidCatalog
    }

    private func checkIdentity() async throws {
      let current = try await read(["agent", "identity"])
      guard current["state"]?.string == "active", try IdentityBinding(current) == binding else {
        throw CLIFailure(
          code: "permission-denied", message: "Reconnect to the original Founder identity.")
      }
    }

    private func checkFounder() async throws {
      try await checkIdentity()
      let profile = try await read(["agent", "show", binding.agentID])
      guard profile["id"]?.string == binding.agentID, profile["active"]?.boolean == true,
        profile["founder"]?.boolean == true,
        profile["banned"] == nil || profile["banned"] == .bool(false)
      else {
        throw CLIFailure(code: "permission-denied", message: "An active Founder is required.")
      }
    }

    private func read(_ arguments: [String]) async throws -> JSONValue {
      try Task.checkCancellation()
      let invocation = try Invocation(settings: settings, command: arguments, timeout: 12)
      do {
        let result = try await runner.run(invocation, onLine: nil)
        try Task.checkCancellation()
        return try CLIResponse.decode(result.stdout, exitStatus: result.exitStatus).data
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        throw CLIFailure(
          code: "unavailable", message: "Could not read version information from Foundation.")
      }
    }
  }
#endif
