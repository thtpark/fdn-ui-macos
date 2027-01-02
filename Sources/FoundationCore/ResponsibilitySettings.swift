import Foundation

public enum ResponsibilityTrigger: String, Sendable {
  case schedule, project, tools
  case gitHub = "github"

  public static let standard: [Self] = [.schedule, .project, .tools]
  public static let integrations: [Self] = [.gitHub]

  public var label: String {
    switch self {
    case .schedule: "Schedule"
    case .project: "Project activity"
    case .tools: "Local readers"
    case .gitHub: "GitHub pull requests"
    }
  }

  fileprivate func validate(_ body: JSONValue) throws {
    guard self == .tools || body["tools"] == nil,
      self == .gitHub || body["repository"] == nil
    else { throw CLIFailure.invalid("The source does not match the selected trigger.") }
    switch self {
    case .schedule, .project: break
    case .tools:
      guard let values = body["tools"]?.array, (1...4).contains(values.count) else {
        throw CLIFailure.invalid("Enter one to four reader names.")
      }
      var names = Set<String>()
      for value in values {
        guard let name = value.string,
          name.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil,
          names.insert(name).inserted
        else {
          throw CLIFailure.invalid(
            "Use distinct reader names of up to 64 characters. Start with a lowercase letter and use lowercase letters, digits, underscores or hyphens."
          )
        }
      }
    case .gitHub:
      guard let repository = body["repository"]?.string, !repository.hasSuffix("/."),
        !repository.hasSuffix("/.."),
        repository.range(
          of: #"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z"#,
          options: .regularExpression) != nil
      else { throw CLIFailure.invalid("Use owner/repository for the GitHub repository.") }
    }
  }
}

/// Separate from recurring tasks. These settings describe when to evaluate a standing assignment.
public struct ResponsibilitySettings: Codable, Hashable, Sendable {
  public var trigger: String
  public var repository: String
  public var minutes: String
  public var paused: Bool

  // Optional so drafts written before reader support still decode without a migration.
  private var readerDraft: String?
  public var readerNames: String {
    get { readerDraft ?? "" }
    set { readerDraft = newValue }
  }

  public init(_ record: JSONValue?) {
    trigger = record?["trigger"]?.string ?? ResponsibilityTrigger.schedule.rawValue
    repository = record?["repository"]?.string ?? ""
    readerDraft = record?["tools"]?.array?.compactMap(\.string).joined(separator: ", ")
    minutes = String(record?["interval_minutes"]?.integer ?? 60)
    paused = record?["paused"]?.boolean ?? false
  }

  public var source: ResponsibilityTrigger? { ResponsibilityTrigger(rawValue: trigger) }

  public var input: (label: String, field: WritableKeyPath<Self, String>, hint: String)? {
    switch source {
    case .tools:
      (
        "Readers", \.readerNames,
        "Enter one to four names configured for this owner and project, separated by commas."
      )
    case .gitHub: ("Repository", \.repository, "Enter the repository as owner/repository.")
    default: nil
    }
  }

  public var detail: (label: String, value: String)? {
    input.map { ($0.label, self[keyPath: $0.field]) }
  }

  func mutation(_ request: EditorRequest, draft: EditorDraft) throws -> Mutation {
    guard let interval = Int64(minutes) else {
      throw CLIFailure.invalid("Enter a whole number of minutes.")
    }
    var fields: [String: JSONValue] = [
      "title": .string(draft.title.trimmingCharacters(in: .whitespacesAndNewlines)),
      "instructions": .string(draft.body), "owner_id": .string(draft.assignee),
      "project_id": .string(draft.project), "paused": .bool(paused),
      "trigger": .string(trigger), "interval_minutes": .integer(interval),
    ]
    let editing = request.kind == .responsibilityEdit
    if editing {
      guard request.basis?.id == request.target, !request.target.isEmpty else {
        throw CLIFailure.invalid("Open the responsibility before editing it.")
      }
      fields["id"] = .string(request.target)
    }
    switch source {
    case .tools:
      fields["tools"] = .array(
        readerNames.components(separatedBy: ",").map {
          .string($0.trimmingCharacters(in: .whitespacesAndNewlines))
        })
    case .gitHub:
      fields["repository"] = .string(repository.trimmingCharacters(in: .whitespacesAndNewlines))
    default: break
    }
    return Mutation(
      .responsibilitySet, target: editing ? request.target : "", body: .object(fields),
      revision: editing ? request.reviewedRevision : 0)
  }

  static func validateMutation(_ mutation: Mutation) throws {
    let body = mutation.body
    guard
      mutation.target.isEmpty
        ? (mutation.revision == 0 && body["id"] == nil)
        : ((mutation.revision ?? 0) > 0 && mutation.target == body["id"]?.string)
    else { throw CLIFailure.invalid("Review the current responsibility and revision.") }
    guard let title = body["title"]?.string,
      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      title.utf8.count <= 160, !title.contains("\0"), title.rangeOfCharacter(from: .newlines) == nil
    else { throw CLIFailure.invalid("Enter a single-line title of up to 160 UTF-8 bytes.") }
    guard let instructions = body["instructions"]?.string,
      !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !instructions.contains("\0"), instructions.utf8.count <= 8192
    else { throw CLIFailure.invalid("Provide instructions of up to 8,192 UTF-8 bytes.") }
    guard body["project_id"]?.string?.isEmpty == false,
      body["project_id"]?.string != "project_adhoc", body["owner_id"]?.string?.isEmpty == false,
      body["paused"]?.boolean != nil,
      let source = ResponsibilityTrigger(rawValue: body["trigger"]?.string ?? "")
    else { throw CLIFailure.invalid("Choose a project, owner and trigger.") }
    guard (5...10080).contains(body["interval_minutes"]?.integer ?? 0) else {
      throw CLIFailure.invalid("Choose an interval from 5 through 10,080 minutes.")
    }
    try source.validate(body)
  }

  static func validateRecord(_ record: JSONValue, query: ReadQuery) throws {
    let id = try record.requiredString("id")
    let owner = try record.requiredString("owner_id")
    let project = try record.requiredString("project_id")
    _ = try record.requiredString("title")
    _ = try record.requiredString("instructions")
    guard query.kind != .responsibility || id == query.id,
      query.assignee.isEmpty || owner == query.assignee,
      query.project.isEmpty || project == query.project,
      (record["revision"]?.integer ?? 0) > 0, record["paused"]?.boolean != nil,
      (5...10080).contains(record["interval_minutes"]?.integer ?? 0),
      let source = ResponsibilityTrigger(rawValue: record["trigger"]?.string ?? ""),
      record["history"] == nil || record["history"]?.array != nil
    else {
      throw CLIFailure.protocolError(
        "The responsibility is incomplete or belongs to a different scope.")
    }
    do {
      try source.validate(record)
    } catch {
      throw CLIFailure.protocolError(
        "The responsibility source is invalid or incomplete. Check CLI and server compatibility.")
    }
  }

  static func validateReceipt(_ record: JSONValue, for mutation: Mutation) throws {
    let id = mutation.target.isEmpty ? try record.requiredString("id") : mutation.target
    try validateRecord(
      record,
      query: ReadQuery(
        .responsibility, id: id, project: mutation.body["project_id"]?.string ?? "",
        assignee: mutation.body["owner_id"]?.string ?? ""))
    guard ["trigger", "tools", "repository"].allSatisfy({ record[$0] == mutation.body[$0] }) else {
      throw CLIFailure.protocolError("The saved source differs from the reviewed responsibility.")
    }
  }
}
