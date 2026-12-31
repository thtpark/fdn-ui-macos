import Foundation

/// Founder maintenance always uses typed proposals. Local inspection identifiers
/// stay in the journal and never enter the service's JSON payload.
public enum FounderMaintenance {
  public struct Device: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let state: String
    public let generation: Int64

    public init?(_ value: JSONValue, binding: IdentityBinding) {
      guard value["agent_id"]?.string == binding.agentID,
        value["instance_id"]?.string == binding.instanceID,
        let state = value["state"]?.string, let generation = value["generation"]?.integer,
        generation > 0
      else { return nil }
      let raw = value["device_id"]?.string ?? ""
      id = raw.isEmpty ? binding.agentID : raw
      guard EntityReference(id: id)?.kind == (raw.isEmpty ? .agent : .device) else { return nil }
      name = value["device_name"]?.string ?? (raw.isEmpty ? "Original computer" : id)
      self.state = state
      self.generation = generation
    }

    public func canRevoke(from binding: IdentityBinding, devices: [Device]) -> Bool {
      id != binding.deviceID && ["active", "pending", "provisioned"].contains(state)
        && devices.contains(self)
        && devices.contains {
          $0.id == binding.deviceID && $0.state == "active" && $0.generation == binding.generation
        }
    }

    public func revoke(reason: String) throws -> Mutation {
      let change = Mutation(
        .deviceRevoke, target: id,
        body: .object([
          "reason": .string(reason.trimmingCharacters(in: .whitespacesAndNewlines))
        ]), inspectionID: "\(state)-\(generation)")
      try change.validate()
      return change
    }
  }

  public static func devices(_ basis: JSONValue, binding: IdentityBinding) throws -> [Device] {
    let rows = basis.array ?? []
    let devices = rows.compactMap { Device($0, binding: binding) }
    guard !rows.isEmpty, rows.count == devices.count, Set(devices.map(\.id)).count == devices.count
    else { throw CLIFailure.protocolError("The enrolled computers do not match this connection.") }
    return devices
  }

  // The server exposes additional protected classes. Select only those with
  // a supported request field and a current, explicit prunable flag.
  public enum RecordClass: String, CaseIterable, Identifiable, Sendable {
    case events, audit
    case feed = "update_feed"

    public var id: String { rawValue }
    public var title: String {
      switch self {
      case .events: "Events"
      case .audit: "Audit records"
      case .feed: "Update feed"
      }
    }
    public func canPrune(_ report: JSONValue) -> Bool {
      report["classes"]?.array?.contains {
        $0["name"]?.string == rawValue && $0["prunable"]?.boolean == true
      } == true
    }

    public func preview(ageHours: String, keep: String, batch: String, reason: String) throws
      -> Mutation
    {
      guard let hours = Int64(ageHours), hours >= 1, hours <= Int64.max / 3600,
        let keep = Int64(keep), keep >= 0, let batch = Int64(batch), (1...50_000).contains(batch)
      else {
        throw CLIFailure.invalid(
          "Choose at least one hour, a nonnegative minimum and a batch of 1 to 50,000 rows.")
      }
      let request = Mutation(
        .retentionPrune,
        body: .object([
          rawValue + "_max_age_seconds": .integer(hours * 3600),
          rawValue + "_min_keep": .integer(keep),
          "max_rows_per_class": .integer(batch), "dry_run": .bool(true),
          "reason": .string(reason.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]))
      try request.validate()
      return request
    }

    public func count(_ receipt: Proposal) -> Int64? {
      receipt.result?[rawValue + "_pruned"]?.integer
    }
  }

  private static func recordClass(_ request: Mutation) -> RecordClass? {
    RecordClass.allCases.first { request.body[$0.rawValue + "_max_age_seconds"] != nil }
  }

  /// Bound the live batch by the inspected count, even if more rows have aged
  /// into scope since preview. The service re-evaluates age at execution.
  public static func prune(after preview: Proposal) throws -> Mutation {
    guard preview.state == .accepted, preview.mutation.kind == .retentionPrune,
      preview.mutation.body["dry_run"] == .bool(true), var fields = preview.mutation.body.object,
      let receipt = preview.result, let item = recordClass(preview.mutation),
      let count = item.count(preview), count > 0
    else { throw CLIFailure.invalid("Review a successful preview with eligible rows first.") }
    try preview.mutation.validate()
    _ = try self.receipt(receipt, mutation: preview.mutation, binding: preview.binding)
    fields["dry_run"] = .bool(false)
    fields["max_rows_per_class"] = .integer(count)
    let change = Mutation(.retentionPrune, body: .object(fields), inspectionID: preview.id)
    try change.validate()
    return change
  }

  static func validate(_ change: Mutation) throws {
    let body = change.body
    guard change.revision == nil, change.reviewedTaskRevision == nil, change.localFilePath == nil,
      let reason = body["reason"]?.string,
      !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !reason.contains("\0"), reason.utf8.count <= (change.kind == .deviceRevoke ? 2048 : 8192)
    else { throw CLIFailure.invalid("Enter a brief reason without credentials.") }
    if change.kind == .deviceRevoke {
      guard let kind = EntityReference(id: change.target)?.kind, [.agent, .device].contains(kind),
        body.object?.count == 1, let observation = change.inspectionID,
        observation.wholeMatch(of: /(active|provisioned|pending)-[1-9][0-9]*/) != nil
      else {
        throw CLIFailure.invalid("Choose an enrolled computer and inspect its current generation.")
      }
    } else {
      guard change.target.isEmpty, body.object?.count == 5, let item = recordClass(change),
        let dry = body["dry_run"]?.boolean,
        dry ? change.inspectionID == nil : change.inspectionID?.hasPrefix("ui_") == true,
        let age = body[item.rawValue + "_max_age_seconds"]?.integer, age >= 3600,
        let keep = body[item.rawValue + "_min_keep"]?.integer, keep >= 0,
        let batch = body["max_rows_per_class"]?.integer, (1...50_000).contains(batch)
      else {
        throw CLIFailure.invalid("Preview one supported retention class with bounded limits.")
      }
    }
  }

  static func check(_ change: Mutation, binding: IdentityBinding, basis: JSONValue) throws {
    if change.kind == .deviceRegister {
      try Registration.check(change, binding: binding, basis: basis)
    } else if change.kind == .deviceRevoke {
      let list = try devices(basis, binding: binding)
      guard let device = list.first(where: { $0.id == change.target }),
        device.canRevoke(from: binding, devices: list),
        try device.revoke(reason: change.body["reason"]?.string ?? "") == change
      else {
        throw CLIFailure.prerequisite(
          "Review the current list and choose a different enrolled computer.")
      }
    } else {
      guard recordClass(change)?.canPrune(basis) == true else {
        throw CLIFailure.prerequisite("The server does not permit cleanup of this record class.")
      }
    }
  }

  static func checkPreview(
    _ change: Mutation, proposals: [Proposal], binding: IdentityBinding,
    settings: ConnectionSettings
  ) throws {
    guard change.body["dry_run"] == .bool(false) else { return }
    guard let preview = proposals.first(where: { $0.id == change.inspectionID }),
      preview.binding == binding, preview.settings == settings, try prune(after: preview) == change,
      !proposals.contains(where: {
        $0.mutation.kind == .retentionPrune && $0.mutation.inspectionID == preview.id
      })
    else {
      throw CLIFailure.prerequisite("Run a fresh preview on this connection before deleting rows.")
    }
  }

  static func receipt(_ result: JSONValue, mutation: Mutation, binding: IdentityBinding) throws
    -> JSONValue
  {
    switch mutation.kind {
    case .deviceRegister:
      return try Registration.receipt(result, mutation: mutation, binding: binding)
    case .deviceRevoke:
      guard let device = Device(result, binding: binding), device.id == mutation.target,
        device.state == "revoked"
      else {
        throw CLIFailure.protocolError(
          "The device revocation receipt did not identify the selected computer.")
      }
      // Keep only the outcome. The service's identity record includes key material.
      return .object([
        "device_id": .string(device.id), "state": .string(device.state),
        "generation": .integer(device.generation),
      ])
    case .retentionPrune:
      guard let item = recordClass(mutation), result["dry_run"] == mutation.body["dry_run"],
        let batch = mutation.body["max_rows_per_class"]?.integer,
        RecordClass.allCases.allSatisfy({ candidate in
          guard let count = result[candidate.rawValue + "_pruned"]?.integer else { return false }
          return count >= 0 && count <= (candidate == item ? batch : 0)
        })
      else { throw CLIFailure.protocolError("Check the server outcome before another cleanup.") }
      return result
    default: return result
    }
  }
}
