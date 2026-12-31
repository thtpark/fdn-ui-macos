import XCTest

@testable import FoundationCore

final class FounderMaintenanceTests: XCTestCase {
  let agent = "agent_" + String(repeating: "a", count: 32)
  let device = "device_" + String(repeating: "b", count: 32)
  let settings = ConnectionSettings()

  func binding(_ id: String? = nil) throws -> IdentityBinding {
    try IdentityBinding(
      .object([
        "agent_id": .string(agent), "device_id": .string(id ?? agent),
        "instance_id": .string("local"), "generation": .integer(3),
      ]))
  }

  func identity(_ id: String, _ state: String = "active", generation: Int64 = 3) -> JSONValue {
    .object([
      "agent_id": .string(agent), "device_id": .string(id == agent ? "" : id),
      "instance_id": .string("local"), "generation": .integer(generation), "state": .string(state),
      "auth_key": .string("must never be journaled"),
    ])
  }

  func actor(founder: Bool = true, mode: String = "manual") throws -> AgentSnapshot {
    try AgentSnapshot(
      .object([
        "id": .string(agent), "name": .string("Operator"), "active": .bool(true),
        "founder": .bool(founder), "mode": .string(mode), "revision": .integer(1),
      ]))
  }

  func testRevokingAnotherDeviceRequiresUnchangedGenerationAndActiveFounder() throws {
    let list = JSONValue.array([identity(agent), identity(device)])
    let binding = try binding()
    let devices = try FounderMaintenance.devices(list, binding: binding)
    let change = try devices[1].revoke(reason: "Retired")
    XCTAssertEqual(try change.arguments(), ["device", "revoke", device, "--input", "-"])
    XCTAssertEqual(change.stdinBody, .object(["reason": .string("Retired")]))
    try HumanWritePolicy.check(change, actor: actor(), binding: binding, basis: list)
    for actor in try [actor(founder: false), actor(mode: "ai")] {
      XCTAssertThrowsError(
        try HumanWritePolicy.check(change, actor: actor, binding: binding, basis: list))
    }
    for basis: JSONValue in [
      .array([identity(device)]), .array([identity(agent), identity(device, "revoked")]),
      .array([identity(agent), identity(device, generation: 4)]),
      .array([identity(agent), identity(device), identity(device)]),
    ] {
      XCTAssertThrowsError(
        try HumanWritePolicy.check(change, actor: actor(), binding: binding, basis: basis))
    }
    let selfRevoke = try devices[0].revoke(reason: "Current")
    XCTAssertThrowsError(
      try HumanWritePolicy.check(selfRevoke, actor: actor(), binding: binding, basis: list))
    try HumanWritePolicy.check(
      selfRevoke, actor: actor(), binding: self.binding(device), basis: list)
    XCTAssertThrowsError(try devices[1].revoke(reason: ""))
    XCTAssertThrowsError(try devices[1].revoke(reason: String(repeating: "x", count: 2049)))
    let receipt = try FounderMaintenance.receipt(
      identity(device, "revoked", generation: 4), mutation: change, binding: binding)
    XCTAssertEqual(receipt.object?.count, 3)
    XCTAssertNil(receipt["auth_key"])
    XCTAssertThrowsError(
      try FounderMaintenance.receipt(identity(agent, "revoked"), mutation: change, binding: binding)
    )
  }

  func report(_ name: String, prunable: Bool = true) -> JSONValue {
    .object([
      "observed_at": .integer(10),
      "classes": .array([
        .object(["name": .string(name), "prunable": .bool(prunable)])
      ]),
    ])
  }

  func receipt(_ item: FounderMaintenance.RecordClass, affected: Int64 = 2) throws -> Proposal {
    let preview = try item.preview(ageHours: "24", keep: "10", batch: "5000", reason: "Review")
    var proposed = try Proposal(binding: binding(), settings: settings, mutation: preview)
    proposed.state = .accepted
    var result: [String: JSONValue] = [
      "dry_run": .bool(true), "events_pruned": .integer(0), "audit_pruned": .integer(0),
      "update_feed_pruned": .integer(0),
    ]
    result[item.rawValue + "_pruned"] = .integer(affected)
    proposed.result = .object(result)
    return proposed
  }

  func testCleanupRequiresOneReviewedSupportedClassOnSameConnection() throws {
    for item in FounderMaintenance.RecordClass.allCases {
      let preview = try receipt(item)
      XCTAssertEqual(try preview.mutation.arguments(), ["retention", "prune", "--input", "-"])
      XCTAssertEqual(preview.mutation.body[item.rawValue + "_max_age_seconds"], .integer(86400))
      let live = try FounderMaintenance.prune(after: preview)
      XCTAssertEqual(live.body["dry_run"], .bool(false))
      XCTAssertEqual(live.body["max_rows_per_class"], .integer(2))
      XCTAssertEqual(live.inspectionID, preview.id)
      let binding = try binding()
      try HumanWritePolicy.check(
        live, actor: actor(), binding: binding, basis: report(item.rawValue))
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          live, actor: actor(), binding: binding,
          basis: report(item.rawValue, prunable: false)))
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          live, actor: actor(founder: false), binding: binding,
          basis: report(item.rawValue)))
      try FounderMaintenance.checkPreview(
        live, proposals: [preview], binding: binding, settings: settings)
      XCTAssertThrowsError(
        try FounderMaintenance.checkPreview(
          live, proposals: [], binding: binding, settings: settings))
      XCTAssertThrowsError(
        try FounderMaintenance.checkPreview(
          live, proposals: [preview], binding: self.binding(device), settings: settings))
      let used = Proposal(binding: binding, settings: settings, mutation: live)
      XCTAssertThrowsError(
        try FounderMaintenance.checkPreview(
          live, proposals: [preview, used], binding: binding, settings: settings))
      var changed = try XCTUnwrap(live.body.object)
      changed[item.rawValue + "_min_keep"] = .integer(0)
      let replacement = Mutation(.retentionPrune, body: .object(changed), inspectionID: preview.id)
      XCTAssertThrowsError(
        try FounderMaintenance.checkPreview(
          replacement, proposals: [preview], binding: binding, settings: settings))
      changed["other_max_age_seconds"] = .integer(3600)
      XCTAssertThrowsError(
        try Mutation(.retentionPrune, body: .object(changed), inspectionID: preview.id).validate())
    }
  }

  func testUnsafeRetentionPoliciesAndUnverifiedReceiptsFailClosed() throws {
    let item = FounderMaintenance.RecordClass.events
    for (age, keep, batch) in [
      ("0", "0", "1"), ("1", "-1", "2"), ("1", "0", "50001"), ("1", "0", "0"),
      (String(Int64.max), "1", "1"),
    ] {
      XCTAssertThrowsError(
        try item.preview(ageHours: age, keep: keep, batch: batch, reason: "Review"))
    }
    XCTAssertThrowsError(try FounderMaintenance.prune(after: receipt(item, affected: 0)))
    XCTAssertThrowsError(try FounderMaintenance.prune(after: receipt(item, affected: 5001)))
    var preview = try receipt(item)
    preview.state = .uncertain
    XCTAssertThrowsError(try FounderMaintenance.prune(after: preview))
    preview.state = .accepted
    preview.result = .object([
      "dry_run": .bool(true), "events_pruned": .integer(1),
      "update_feed_pruned": .integer(0), "audit_pruned": .integer(1),
    ])
    XCTAssertThrowsError(try FounderMaintenance.prune(after: preview))
  }

  // Produced offline with Foundation's device.Generate and verified by
  // device.Validate. Only the signed public request is retained.
  private let sample = #"""
    {"version":2,"request_id":"mmMU0Zetv1Mpwt66B9YrEK5ZMyD33Z067pffMP1UbY0","name":"Sample computer","ssh_key":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDnP/TWi3h9IkxLOU4/Q7sTolxmwtRYVoWHf1Wbo8uSd\n","auth_key":"-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEATazWyoC5GuUZc7ILppWKqAOCZ39I2ttkCwr4gmNV7x8=\n-----END PUBLIC KEY-----\n","ssh_proof":"nf8FfaIBMuSESGqPUrosePxm0406VY1Un-67Jf3dPm-23j064odeGRRVmaMV5GBfPIeg6N13MbrCxtrQ7hPHCw","auth_proof":"c7XnrdGzUDHL8EgCfGim_pEd_B4HAX4kI1T0fFeCgVSPXDeHi53vj8ctBt0z0Uy1D1iL7YqH-3gFNj5XKaM6DQ"}
    """#

  func testRegistrationUsesOnlyTheVerifiedRequestAndANewProfilePath() throws {
    let binding = try binding()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("public.json")
    try Data(sample.utf8).write(to: file)
    let request = try FounderMaintenance.Registration(file: file)
    XCTAssertEqual(request.name, "Sample computer")
    let change = try request.proposal(in: folder)
    let output = try XCTUnwrap(change.localFilePath)
    XCTAssertEqual(
      try change.arguments(), ["device", "register", "--output", output, "--input", "-"])
    XCTAssertEqual(
      change.stdinBody, try JSONDecoder().decode(JSONValue.self, from: Data(sample.utf8)))
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
    let basis = JSONValue.array([identity(agent)])
    try HumanWritePolicy.check(change, actor: actor(), binding: binding, basis: basis)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        change, actor: actor(founder: false), binding: binding, basis: basis))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(change, actor: actor(mode: "ai"), binding: binding, basis: basis))
    let profile = URL(fileURLWithPath: output)
    try FileManager.default.createDirectory(
      at: profile.deletingLastPathComponent(), withIntermediateDirectories: false)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(change, actor: actor(), binding: binding, basis: basis))
    var result = try XCTUnwrap(identity(device, "provisioned").object)
    result["request_id"] = .string(request.requestID)
    result["ssh_fingerprint"] = .string(request.sshFingerprint)
    result["auth_fingerprint"] = .string(request.authFingerprint)
    XCTAssertThrowsError(
      try FounderMaintenance.receipt(.object(result), mutation: change, binding: binding))
    let exported = JSONValue.object([
      "identity": .object(result), "ca": .string("public CA"), "known_hosts": .string("host pins"),
    ])
    try exported.encoded().write(to: profile)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profile.path)
    let receipt = try FounderMaintenance.receipt(
      .object(result), mutation: change, binding: binding)
    XCTAssertEqual(receipt["device_id"], .string(device))
    XCTAssertNil(receipt["auth_key"])
    XCTAssertTrue(change.exactReplaySupported)
    result["owner_key"] = .string("invalid")
    try JSONValue.object([
      "identity": .object(result), "ca": .string("public CA"), "known_hosts": .string("host pins"),
    ]).encoded().write(to: profile)
    XCTAssertThrowsError(
      try FounderMaintenance.receipt(.object(result), mutation: change, binding: binding))
  }

  func testRegistrationRejectsExtraFieldsTamperingAndNonRequests() throws {
    let value = try JSONDecoder().decode(JSONValue.self, from: Data(sample.utf8))
    for key in ["private_key", "auth_proof", "request_id", "name", "ssh_key", "auth_key"] {
      var fields = try XCTUnwrap(value.object)
      fields[key] = .string("changed")
      XCTAssertThrowsError(try FounderMaintenance.Registration(.object(fields)))
    }
    XCTAssertThrowsError(try FounderMaintenance.Registration(identity(agent)))
    XCTAssertThrowsError(
      try Mutation(.deviceRegister, body: value, localFilePath: "/tmp/existing.json").validate())
  }
}
