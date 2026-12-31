import CryptoKit
import Darwin
import Foundation

extension FounderMaintenance {
  /// Only Foundation's signed v2 public request is journaled. The input path
  /// and all unrecognized fields stay out of the proposal and CLI arguments.
  public struct Registration: Sendable {
    public let name: String
    public let requestID: String
    public let sshFingerprint: String
    public let authFingerprint: String
    private let request: JSONValue

    public init(file: URL) throws {
      guard let value = Self.read(file, limit: 16_384) else {
        throw CLIFailure.invalid(
          "Choose a signed public device request generated on the new computer.")
      }
      try self.init(value)
    }

    private static func read(_ file: URL, limit: Int, ownerOnly: Bool = false) -> JSONValue? {
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else { return nil }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
        !ownerOnly || (info.st_uid == geteuid() && info.st_mode & 0o077 == 0),
        info.st_size <= limit, let data = try? handle.read(upToCount: limit + 1),
        data.count == info.st_size,
        let value = try? JSONDecoder().decode(JSONValue.self, from: data)
      else { return nil }
      return value
    }

    init(_ request: JSONValue) throws {
      let invalid = CLIFailure.invalid(
        "The file must contain only a valid signed Foundation v2 public device request.")
      guard request.object?.count == 7, request["version"]?.integer == 2,
        let name = request["name"]?.string, name.utf8.count <= 128,
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        name.rangeOfCharacter(from: .controlCharacters) == nil,
        let id = request["request_id"]?.string, Self.raw(id)?.count == 32,
        let ssh = request["ssh_key"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
        ssh.hasPrefix("ssh-ed25519 "), let sshData = Data(base64Encoded: String(ssh.dropFirst(12))),
        sshData.count == 51,
        sshData.prefix(19) == Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]),
        let auth = request["auth_key"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
        auth.hasPrefix("-----BEGIN PUBLIC KEY-----\n"),
        auth.hasSuffix("\n-----END PUBLIC KEY-----"),
        let authData = Data(base64Encoded: String(auth.dropFirst(27).dropLast(25))),
        authData.count == 44,
        authData.prefix(12) == Data([48, 42, 48, 5, 6, 3, 43, 101, 112, 3, 33, 0]),
        sshData.suffix(32) != authData.suffix(32),
        let sshProof = Self.raw(request["ssh_proof"]?.string),
        let authProof = Self.raw(request["auth_proof"]?.string),
        let sshKey = try? Curve25519.Signing.PublicKey(rawRepresentation: sshData.suffix(32)),
        let authKey = try? Curve25519.Signing.PublicKey(rawRepresentation: authData.suffix(32))
      else { throw invalid }
      // Same length-prefixed fields as Foundation's device.request.v2.
      var payload = Data()
      for field in [
        Data("foundation.device.request.v2".utf8), Data("2".utf8), Data(name.utf8), Data(id.utf8),
        sshData, authData,
      ] {
        withUnsafeBytes(of: UInt32(field.count).bigEndian) { payload.append(contentsOf: $0) }
        payload.append(field)
      }
      guard sshKey.isValidSignature(sshProof, for: payload),
        authKey.isValidSignature(authProof, for: payload)
      else { throw invalid }
      self.name = name
      requestID = id
      self.request = request
      sshFingerprint = Self.fingerprint(sshData)
      authFingerprint = Self.fingerprint(authData)
    }

    private static func raw(_ value: String?) -> Data? {
      guard let value, [43, 86].contains(value.utf8.count),
        value.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil
      else { return nil }
      let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
        of: "_", with: "/")
      let padded = base + String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
      guard let data = Data(base64Encoded: padded), data.base64EncodedString() == padded else {
        return nil
      }
      return data
    }

    private static func fingerprint(_ key: Data) -> String {
      "SHA256:"
        + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    public func proposal(in destination: URL) throws -> Mutation {
      let output = destination.resolvingSymlinksInPath()
        .appendingPathComponent("Foundation-" + UUID().uuidString, isDirectory: true)
        .appendingPathComponent("profile.json")
      let change = Mutation(.deviceRegister, body: request, localFilePath: output.path)
      try Self.checkOutput(change, fresh: true)
      return change
    }

    static func checkOutput(_ change: Mutation, fresh: Bool) throws {
      guard let path = change.localFilePath, path.hasPrefix("/"),
        path.rangeOfCharacter(from: .controlCharacters) == nil, path.utf8.count < Int(PATH_MAX),
        change.revision == nil, change.target.isEmpty, change.inspectionID == nil,
        change.reviewedTaskRevision == nil
      else { throw CLIFailure.invalid("Choose a new destination for the public profile.") }
      let file = URL(fileURLWithPath: path)
      let folder = file.deletingLastPathComponent()
      let parent = folder.deletingLastPathComponent()
      guard file.lastPathComponent == "profile.json",
        folder.lastPathComponent.hasPrefix("Foundation-"),
        UUID(uuidString: String(folder.lastPathComponent.dropFirst("Foundation-".count))) != nil,
        file.standardizedFileURL.path == path, parent.resolvingSymlinksInPath().path == parent.path
      else { throw CLIFailure.invalid("Use the new profile location shown in the review.") }
      if fresh {
        var info = stat()
        guard FileManager.default.isWritableFile(atPath: parent.path),
          lstat(folder.path, &info) != 0, errno == ENOENT
        else { throw CLIFailure.invalid("Choose a writable destination and a new profile folder.") }
      }
    }

    static func check(_ change: Mutation, binding: IdentityBinding, basis: JSONValue) throws {
      try checkOutput(change, fresh: true)
      let request = try Registration(change.body)
      let list = try FounderMaintenance.devices(basis, binding: binding)
      guard
        list.contains(where: {
          $0.id == binding.deviceID && $0.state == "active" && $0.generation == binding.generation
        }),
        !(basis.array ?? []).contains(where: {
          $0["request_id"]?.string == request.requestID
            || $0["ssh_fingerprint"]?.string == request.sshFingerprint
            || $0["auth_fingerprint"]?.string == request.authFingerprint
        })
      else {
        throw CLIFailure.prerequisite(
          "Check the current device and use a fresh request with independent keys.")
      }
    }

    static func receipt(_ value: JSONValue, mutation: Mutation, binding: IdentityBinding) throws
      -> JSONValue
    {
      let request = try Registration(mutation.body)
      guard let device = Device(value, binding: binding), device.id != binding.agentID,
        ["provisioned", "pending", "active"].contains(device.state),
        value["request_id"]?.string == request.requestID,
        value["ssh_fingerprint"]?.string == request.sshFingerprint,
        value["auth_fingerprint"]?.string == request.authFingerprint,
        let path = mutation.localFilePath,
        let profile = read(URL(fileURLWithPath: path), limit: 1_048_576, ownerOnly: true),
        let enrolled = profile["identity"], Device(enrolled, binding: binding) == device,
        enrolled["request_id"] == value["request_id"],
        enrolled["ssh_fingerprint"] == value["ssh_fingerprint"],
        enrolled["auth_fingerprint"] == value["auth_fingerprint"],
        (enrolled["owner_key"]?.string ?? "").isEmpty,
        (enrolled["owner_generation"]?.integer ?? 0) == 0,
        profile["ca"]?.string?.isEmpty == false, profile["known_hosts"]?.string?.isEmpty == false
      else {
        throw CLIFailure.protocolError(
          "Check the device list and reconcile the original enrollment in Diagnostics.")
      }
      return .object([
        "device_id": .string(device.id), "generation": .integer(device.generation),
        "state": .string(device.state),
      ])
    }
  }
}
