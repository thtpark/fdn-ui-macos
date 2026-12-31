import Foundation

public struct ReadQuery: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, CaseIterable, Sendable {
    case foundationHistory, serverHistory
    case responsibilities, responsibility
    case version, help, status, identity, work, agents, agent, projects, project, tasks,
      taskSummary,
      task,
      taskRecurrence, taskOccurrences, taskHistory, runs, run
    case discussion, entry, inbox, message, messageHistory, thread, threadPage, messageDiagnostics,
      rooms, room, roomMessages, roomMessage,
      mentions, note, noteHistory,
      noteContext
    case knowledge, knowledgeItem, knowledgeHistory, workspaces, inventory, inventoryRefresh,
      preferences, provider
    case sessions, session, grants, grant, screens, devices, diagnostics, operation, retention,
      upgrade,
      configuration, guides, guide, doctor, events, additionStatus, assistanceStatus, environment,
      modelOptions, usage, usageQuery,
      announcementAudience
    case files, file, fileChunk, publications, publication, publicationVersions, publicationVersion
    case sharing, sharingSessions, sharingStatus
  }

  public var kind: Kind
  public var id: String
  public var scope: String
  public var project: String
  public var assignee: String
  public var status: String
  public var cursor: String
  public var archived: Bool
  public var urgent: Bool
  public var folder: String
  public var state: String
  public var peer: String
  public var limit: Int
  public var offset: Int64?
  public var publicationKind: String?
  public var start: String?
  public var end: String?
  public var view: FoundationVersionHistory.View?
  public var search: String?
  public var owner: String?
  public var dependsOn: String?
  enum CodingKeys: String, CodingKey {
    case kind, id, scope, project, assignee, status, cursor, archived, urgent, folder, state, peer,
      limit, offset, start, end, view, search
    case publicationKind = "publication_kind"
    case owner
    case dependsOn = "depends_on"
  }

  public init(
    _ kind: Kind, id: String = "", scope: String = "", project: String = "", assignee: String = "",
    status: String = "", cursor: String = "", archived: Bool = false, urgent: Bool = false,
    folder: String = "received", state: String = "all", peer: String = "", limit: Int = 50,
    offset: Int64? = nil, publicationKind: String? = nil, start: String? = nil, end: String? = nil,
    view: FoundationVersionHistory.View? = nil, search: String? = nil,
    owner: String? = nil, dependsOn: String? = nil
  ) {
    self.kind = kind
    self.id = id
    self.scope = scope
    self.project = project
    self.assignee = assignee
    self.status = status
    self.cursor = cursor
    self.archived = archived
    self.urgent = urgent
    self.folder = folder
    self.state = state
    self.peer = peer
    self.limit = limit
    self.offset = offset
    self.publicationKind = publicationKind
    self.start = start
    self.end = end
    self.view = view
    self.search = search
    self.owner = owner
    self.dependsOn = dependsOn
  }

  public var isPaged: Bool {
    [
      .responsibilities, .tasks, .taskOccurrences, .inbox, .messageHistory, .threadPage,
      .roomMessages, .discussion,
      .mentions, .events, .files, .publications, .publicationVersions,
    ].contains(kind)
  }

  public var subscribable: Bool {
    ![
      .foundationHistory, .serverHistory,
      .responsibilities, .responsibility, .provider, .inventoryRefresh, .doctor, .version, .help,
      .upgrade,
      .additionStatus, .assistanceStatus,
      .announcementAudience,
      .fileChunk, .publicationVersion,
      .sharingStatus,
    ]
    .contains(kind)
  }

  public init(observed value: JSONValue) throws {
    guard let name = value["kind"]?.string, let kind = Kind(rawValue: name) else {
      throw CLIFailure.protocolError("Unknown observer resource kind.")
    }
    self.init(
      kind, id: value["id"]?.string ?? "", scope: value["scope"]?.string ?? "",
      project: value["project"]?.string ?? "", assignee: value["assignee"]?.string ?? "",
      status: value["status"]?.string ?? "", cursor: value["cursor"]?.string ?? "",
      archived: value["archived"]?.boolean ?? false, urgent: value["urgent"]?.boolean ?? false,
      folder: value["folder"]?.string ?? "received", state: value["state"]?.string ?? "all",
      peer: value["peer"]?.string ?? "", limit: Int(value["limit"]?.integer ?? 50),
      offset: value["offset"]?.integer, publicationKind: value["publication_kind"]?.string,
      start: value["start"]?.string, end: value["end"]?.string,
      view: value["view"]?.string.flatMap(FoundationVersionHistory.View.init(rawValue:)),
      search: value["search"]?.string, owner: value["owner"]?.string,
      dependsOn: value["depends_on"]?.string)
  }

  public func arguments() throws -> [String] {
    func entity(_ prefix: [String]) throws -> [String] {
      guard !id.isEmpty, !id.hasPrefix("-"), !id.contains("\0") else {
        throw CLIFailure.invalid("Choose a valid item ID.")
      }
      return prefix + [id]
    }
    var args: [String]
    if kind != .tasks && (owner != nil || dependsOn != nil) {
      throw CLIFailure.invalid("Outcome and prerequisite filters apply to task lists only.")
    }
    guard (1...200).contains(limit) else { throw CLIFailure.invalid("Page size must be 1-200.") }
    switch kind {
    case .files:
      args = ["file", "list"] + (archived ? ["--include-deleted"] : [])
    case .file: return try entity(["file", "show"])
    case .fileChunk:
      guard (offset ?? 0) >= 0, (offset ?? 0) <= FileAttachment.maximumSize else {
        throw CLIFailure.invalid("Invalid file chunk offset.")
      }
      return try entity(["file", "chunk"]) + ["--offset", String(offset ?? 0)]
    case .publications:
      args = ["publication", "list"]
      if let publicationKind, !publicationKind.isEmpty { args += ["--kind", publicationKind] }
      if !scope.isEmpty { args += ["--scope", scope] }
      if !id.isEmpty { args += ["--target", id] }
      if archived { args += ["--include-archived"] }
    case .publication: return try entity(["publication", "show"])
    case .publicationVersion: return try entity(["publication", "version"])
    case .publicationVersions: args = try entity(["publication", "versions"])
    case .version: return ["--version"]
    case .foundationHistory, .serverHistory:
      args = kind == .serverHistory ? ["history", "--server"] : ["history"]
      if let start, !start.isEmpty {
        args += ["--from", try FoundationVersionHistory.version(start)]
      }
      if let end, !end.isEmpty {
        args += ["--to", try FoundationVersionHistory.version(end)]
      }
      guard limit <= 100, cursor.isEmpty || FoundationVersionHistory.validCursor(cursor) else {
        throw CLIFailure.invalid("Invalid history page or size.")
      }
      if let view { args += ["--view", view.rawValue] }
      if let search, !search.isEmpty {
        guard search.utf8.count <= 64, search.wholeMatch(of: /[0-9][0-9.]*/) != nil else {
          throw CLIFailure.invalid("Enter the first digits of a version.")
        }
        args += ["--search", search]
      }
    case .help: return ["help"]
    case .status: return ["status"]
    case .identity: return ["agent", "identity"]
    case .work: return ["work", "status"]
    case .responsibilities:
      guard limit <= 100,
        [assignee, project].allSatisfy({ !$0.hasPrefix("-") && !$0.contains("\0") })
      else {
        throw CLIFailure.invalid("Select a valid project, owner and up to 100 responsibilities.")
      }
      args = ["responsibility", "list"]
      if !project.isEmpty { args += ["--project", project] }
      if !assignee.isEmpty { args += ["--owner", assignee] }
    case .responsibility: return try entity(["responsibility", "show"])
    case .agents: return ["agent", "list"]
    case .agent: return try entity(["agent", "show"])
    case .environment: return try entity(["agent", "environment"])
    case .modelOptions: return try entity(["agent", "model-options"])
    case .usage: return try entity(["agent", "usage"])
    case .usageQuery:
      guard let start, !start.isEmpty, !start.hasPrefix("-"), !start.contains("\0"),
        let end, !end.isEmpty, !end.hasPrefix("-"), !end.contains("\0")
      else {
        throw CLIFailure.invalid("Provide valid start and end dates for usage-query.")
      }
      args = ["agent", "usage-query", "--start", start, "--end", end]
      if !id.isEmpty {
        guard !id.hasPrefix("-"), !id.contains("\0") else {
          throw CLIFailure.invalid("Choose a valid agent ID.")
        }
        args += ["--agent", id]
      }
    case .announcementAudience:
      return ["announcement", "audience", "--scope", scope]
        + (project.isEmpty ? [] : ["--project", project])
    case .additionStatus: return try entity(["agent", "add-status"])
    case .assistanceStatus: return try entity(["assistance", "status"])
    case .sharingStatus: return try entity(["share", "status"])
    case .sharing: return try entity(["share", "show"])
    case .sharingSessions: return try entity(["share", "sessions"])
    case .projects: return ["project", "list"]
    case .project: return try entity(["project", "show"])
    case .tasks:
      args = ["task", "list"]
      if !project.isEmpty { args += ["--project", project] }
      if !assignee.isEmpty { args += ["--assignee", assignee] }
      if let owner {
        guard EntityReference(id: owner)?.kind == .agent else {
          throw CLIFailure.invalid("Choose an outcome owner.")
        }
        args += ["--owner", owner]
      }
      if let dependsOn {
        guard EntityReference(id: dependsOn)?.kind == .task else {
          throw CLIFailure.invalid("Choose a prerequisite task.")
        }
        args += ["--depends-on", dependsOn]
      }
      if !status.isEmpty { args += ["--status", status] }
      if archived { args += ["--include-archived"] }
    case .taskSummary:
      args = ["task", "summary"]
      if !project.isEmpty { args += ["--project", project] }
      if !assignee.isEmpty { args += ["--assignee", assignee] }
      if archived { args += ["--include-archived"] }
      return args
    case .task: return try entity(["task", "show"])
    case .taskRecurrence: return try entity(["task", "recurrence"])
    case .taskOccurrences: args = try entity(["task", "occurrences"])
    case .taskHistory: return try entity(["task", "history"])
    case .runs: return try entity(["task", "runs"])
    case .run: return try entity(["task", "run"])
    case .discussion: args = try entity(["discussion", "list"])
    case .entry: return try entity(["discussion", "show"])
    case .inbox:
      args = ["message", "inbox"]
      if urgent { args += ["--urgent"] }
    case .message: return try entity(["message", "show"])
    case .messageHistory:
      args = ["message", "list", "--folder", folder, "--state", state]
      if !peer.isEmpty { args += ["--peer", peer] }
    case .threadPage: args = try entity(["message", "thread-page"])
    case .thread: return try entity(["message", "thread"])
    case .messageDiagnostics: return try entity(["message", "diagnose"])
    case .rooms:
      args = ["room", "list"]
      if !scope.isEmpty { args += ["--kind", scope] }
      if !project.isEmpty { args += ["--project", project] }
      return args
    case .room: return try entity(["room", "show"])
    case .roomMessages: args = try entity(["room", "messages"])
    case .roomMessage: return try entity(["room", "message"])
    case .mentions: args = ["mention", "list"]
    case .note, .noteHistory:
      guard ["company", "project", "agent"].contains(scope) else {
        throw CLIFailure.invalid("Choose a note scope.")
      }
      args = ["note", kind == .note ? "show" : "history", scope]
      if scope != "company" { return try entity(args) }
      guard id.isEmpty else { throw CLIFailure.invalid("Company notes have no target ID.") }
      return args
    case .noteContext:
      return ["note", "context"] + (project.isEmpty ? [] : ["--project", project])
    case .knowledge: return ["knowledge", "list"] + (archived ? ["--include-archived"] : [])
    case .knowledgeItem: return try entity(["knowledge", "show"])
    case .knowledgeHistory: return try entity(["knowledge", "history"])
    case .workspaces: return ["workspace", "list"]
    case .inventory: return ["inventory", "show"]
    case .inventoryRefresh: return ["inventory", "refresh"]
    case .preferences: return ["preferences", "show"]
    case .provider:
      if id.isEmpty { return ["provider", "status"] }
      guard ["codex", "copilot", "antigravity", "local"].contains(id) else {
        throw CLIFailure.invalid("Choose a supported provider.")
      }
      return ["provider", "status", "--provider", id]
    case .sessions: return ["session", "list"]
    case .session: return try entity(["session", "show"])
    case .grants: return ["assistance", "list"]
    case .grant: return try entity(["assistance", "show"])
    case .screens: return ["screen", "list"]
    case .devices: return ["device", "list"]
    case .diagnostics: return try entity(["agent", "diagnose"])
    case .operation: return try entity(["agent", "operation"])
    case .retention: return ["retention", "status"]
    case .upgrade:
      throw CLIFailure.invalid(
        "Upgrade status requires a private plan. Check it in the CLI on the operator computer.")
    case .configuration: return ["config", "show"]
    case .guides: return ["guide", "list"]
    case .guide: return try entity(["guide", "show"])
    case .doctor: return ["doctor"]
    case .events:
      args = ["watch", "--once"]
      if !project.isEmpty { args += ["--project", project] }
    }
    args += ["--limit", String(limit)]
    if !cursor.isEmpty { args += [kind == .events ? "--since" : "--cursor", cursor] }
    return args
  }

  public func validate(_ data: JSONValue) throws {
    if kind == .foundationHistory || kind == .serverHistory {
      try FoundationVersionHistory(data: data).validate(self)
      return
    }
    if kind == .diagnostics { _ = try AgentDiagnosticsRecord(data, agentID: id) }
    if kind == .usage { _ = try AgentCreditUsageRecord(data, expectedAgentID: id) }
    if kind == .usageQuery { _ = try UsageQueryResultRecord(data) }
    if kind == .taskRecurrence {
      guard data["task_id"]?.string == id,
        data["configured"]?.boolean != nil,
        data["eligible"]?.boolean != nil
      else {
        throw CLIFailure.protocolError("Recurrence status lacks task identity or eligibility.")
      }
    }
    if kind == .retention {
      guard data["classes"]?.array != nil, (data["observed_at"]?.integer ?? 0) > 0 else {
        throw CLIFailure.protocolError("Retention report lacks record classes or timestamp.")
      }
    }
    if kind == .operation {
      let operation = try AgentControlOperation(data)
      guard operation.id == id else {
        throw CLIFailure.protocolError("Agent operation belongs to another request.")
      }
    }
    if kind == .run {
      guard data.id == id, data["task_id"]?.string?.isEmpty == false,
        data["agent_id"]?.string?.isEmpty == false, data["state"]?.string?.isEmpty == false,
        data["evidence"]?.array != nil, (data["attempt"]?.integer ?? 0) > 0
      else { throw CLIFailure.protocolError("The run lacks its exact identity, task or evidence.") }
    }
    if kind == .sharing {
      guard data["agent_id"]?.string == id, data["terminals"]?.array != nil,
        data["terminal_id"]?.string != nil, data["screen_id"]?.string != nil,
        (data["selection_revision"]?.integer ?? -1) >= 0,
        (data["server_observed_at"]?.integer ?? 0) > 0
      else {
        throw CLIFailure.protocolError(
          "Sharing lacks the selected target/resource and server observation.")
      }
    }
    if kind == .modelOptions {
      _ = try AuthenticatedModelOptions(
        data, agentID: id, requestStartedUptime: ProcessInfo.processInfo.systemUptime)
    }
    if kind == .environment {
      guard !id.isEmpty, data["agent_id"]?.string == id, data["computers"]?.array != nil,
        (data["server_observed_at"]?.integer ?? 0) > 0
      else {
        throw CLIFailure.protocolError(
          "Agent environment lacks computer-bound observations and a server timestamp.")
      }
      for computer in data["computers"]?.array ?? [] {
        _ = try computer.requiredString("binding_id")
        guard (computer["generation"]?.integer ?? 0) > 0,
          (computer["received_at"]?.integer ?? 0) > 0, computer["stale"]?.boolean != nil,
          computer["observation"]?["system"]?.object != nil
        else {
          throw CLIFailure.protocolError(
            "Computer environment has invalid generation, freshness or system fields.")
        }
      }
    }
    if kind == .announcementAudience {
      _ = try data.requiredString("actor_id")
      guard data["scope"]?.string == scope, data["recipients"]?.array != nil,
        (data["project_id"]?.string ?? "") == project
      else { throw CLIFailure.protocolError("Announcement audience belongs to another scope.") }
    }
    if kind == .additionStatus {
      guard data["operation_id"]?.string == id,
        data["installed"]?.boolean != nil, data["enrolled"]?.boolean != nil,
        data["connected"]?.boolean != nil,
        data["connected"]?.boolean != true || ["ai", "manual"].contains(data["mode"]?.string ?? "")
      else {
        throw CLIFailure.protocolError(
          "Addition status lacks exact operation and observed stage/mode fields.")
      }
    }
    if kind == .assistanceStatus || kind == .sharingStatus {
      _ = try data.requiredString("id")
      guard
        ["requested", "consented", "active", "closed", "expired", "denied", "revoked", "failed"]
          .contains(data["state"]?.string ?? "")
      else {
        throw CLIFailure.protocolError("Assistance status has no observed session state.")
      }
    }
    if isPaged {
      guard data["items"]?.array != nil,
        data["next_cursor"] == nil || data["next_cursor"]?.string != nil
      else {
        throw CLIFailure.protocolError("The CLI did not return a valid items/next_cursor page.")
      }
    }
    let arrayKinds: [Kind] = [
      .agents, .projects, .taskHistory, .runs, .thread, .rooms, .noteHistory, .noteContext,
      .knowledge,
      .knowledgeHistory, .workspaces, .sessions, .grants, .screens, .devices,
      .sharingSessions,
    ]
    if arrayKinds.contains(kind), data.array == nil {
      throw CLIFailure.protocolError(
        "Expected an array for \(kind.rawValue), not an empty fallback.")
    }
    let records = isPaged ? data["items"]?.array ?? [] : data.array ?? [data]
    for record in records {
      if kind == .tasks, !matchesCoordination(record) {
        throw CLIFailure.protocolError("Foundation returned tasks outside the selected filters.")
      }
      if [.responsibilities, .responsibility].contains(kind) {
        try ResponsibilitySettings.validateRecord(record, query: self)
      }
      if [.files, .file].contains(kind) {
        _ = try FileAttachment(record)
        guard ["uploading", "ready", "deleted"].contains(record["state"]?.string ?? ""),
          record["owner_id"]?.string != nil, record["team_readable"]?.boolean != nil
        else { throw CLIFailure.protocolError("File metadata lacks explicit state and audience.") }
      }
      if [.publications, .publication, .publicationVersions, .publicationVersion].contains(kind) {
        let publication =
          [.publicationVersions, .publicationVersion].contains(kind)
          ? record["publication"] ?? .null : record
        _ = try publication.requiredString("id")
        _ = try publication.requiredString("version_id")
        _ = try publication.requiredString("created_by")
        if [.publicationVersions, .publicationVersion].contains(kind) {
          guard record.id == publication["version_id"]?.string,
            record["publication_id"]?.string == publication.id
          else {
            throw CLIFailure.protocolError("Immutable version identity differs from its snapshot.")
          }
        }
        guard ["file", "diary", "skill", "idea"].contains(publication["kind"]?.string ?? ""),
          publication["body"]?.string != nil, publication["attachments"]?.array != nil,
          try publication.requiredInteger("revision") > 0
        else {
          throw CLIFailure.protocolError("Publication lacks its immutable version/provenance.")
        }
      }
      if [.tasks, .task].contains(kind) {
        _ = try record.requiredString("id")
        _ = try record.requiredString("title")
        _ = try record.requiredString("project_id")
        _ = try record.requiredString("status")
        guard try record.requiredInteger("revision") > 0 else {
          throw CLIFailure.protocolError("Task revision must be positive.")
        }
      }
      if [.entry, .discussion].contains(kind) {
        _ = try record.requiredString("id")
        _ = try record.requiredString("task_id")
        _ = try record.requiredString("author_id")
        guard ["comment", "worklog"].contains(record["kind"]?.string ?? ""),
          record["body"]?.string != nil,
          try record.requiredInteger("revision") > 0,
          try record.requiredInteger("generation") > 0,
          try record.requiredInteger("created_at") > 0,
          kind == .entry ? record.id == id : record["task_id"]?.string == id
        else { throw CLIFailure.protocolError("The discussion entry is incomplete.") }
      }
      if [.inbox, .message, .messageHistory, .thread, .threadPage].contains(kind) {
        _ = try record.requiredString("id")
        _ = try record.requiredString("sender_id")
        _ = try record.requiredString("recipient_id")
        guard record["body"]?.string != nil else {
          throw CLIFailure.protocolError("Message body is missing.")
        }
      }
      if [.rooms, .room].contains(kind) {
        _ = try RoomRecord(record)
      }
      if [.roomMessages, .roomMessage].contains(kind) {
        _ = try RoomMessageRecord(record)
      }
      if [.agents, .agent].contains(kind) { _ = try AgentSnapshot(record) }
      if [.projects, .project].contains(kind) {
        _ = try record.requiredString("id")
        _ = try record.requiredString("name")
      }
    }
    if kind == .taskSummary {
      guard try data.requiredInteger("total") >= 0 else {
        throw CLIFailure.protocolError("Task summary total must be nonnegative.")
      }
    }
    if kind == .note {
      _ = try data.requiredString("scope")
      guard data["content"]?.string != nil, try data.requiredInteger("revision") >= 0 else {
        throw CLIFailure.protocolError(
          "A note must contain explicit content and a nonnegative revision.")
      }
    }
    if kind == .status {
      guard let agent = data["agent"] else {
        throw CLIFailure.protocolError("Status is missing its authoritative agent.")
      }
      _ = try AgentSnapshot(agent)
    }
    if kind == .identity { _ = try IdentityBinding(data) }
    if kind == .fileChunk {
      guard data["file_id"]?.string == id, data["offset"]?.integer == (offset ?? 0),
        let encoded = data["data"]?.string, let bytes = Data(base64Encoded: encoded),
        !bytes.isEmpty, bytes.count <= FileAttachment.chunkSize,
        FileAttachment.digest(bytes) == data["sha256"]?.string
      else { throw CLIFailure.protocolError("File chunk identity, size or checksum is invalid.") }
    }
  }
}

public struct Mutation: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, CaseIterable, Sendable {
    case taskCreate, taskChange, commentAdd, commentEdit, worklog, messageSend, messageRead,
      messageReceipt, roomCreate, roomChange, roomSend, roomRead, roomMessageRead
    case projectCreate, projectChange, projectDelegate, responsibilitySet, noteSet, knowledgePut,
      status, mode,
      preferences,
      agentPreferences, usageReset, usageReport,
      mentionAcknowledge, requestReport
    case workspaceBind, workspaceEnable, workspaceDisable
    case agentAdd, signInRequest, assistanceGrant, assistanceRevoke, assistanceOpen, sessionClose
    case diagnosticRefresh, sessionRepair, runtimeReset, nativeRestart, localModelInit
    case deviceRegister, deviceRevoke, retentionPrune
    case announcementSend
    case fileBegin, filePutChunk, fileFinalize, filePublish, fileGrant, fileDelete, fileDownloaded
    case publicationCreate, publicationChange
    case sharingOpen, sharingSelect, sharingApprove, sharingRevoke, sharingInput,
      sharingReleaseInput
    case cliCommand
  }
  public let kind: Kind
  public let target: String
  public let body: JSONValue
  public let revision: Int64?
  public let localFilePath: String?
  public let inspectionID: String?
  /// Local preflight for a new work request. Message creation has no wire revision.
  public let reviewedTaskRevision: Int64?

  public init(
    _ kind: Kind, target: String = "", body: JSONValue = .object([:]), revision: Int64? = nil,
    localFilePath: String? = nil, inspectionID: String? = nil, reviewedTaskRevision: Int64? = nil
  ) {
    self.kind = kind
    self.target = target
    self.body = body
    self.revision = revision
    self.localFilePath = localFilePath
    self.inspectionID = inspectionID
    self.reviewedTaskRevision = reviewedTaskRevision
  }

  public static func cliCommand(
    arguments: [String], input: JSONValue? = nil, revision: Int64? = nil
  ) -> Mutation {
    var fields: [String: JSONValue] = ["arguments": .array(arguments.map(JSONValue.string))]
    if let input { fields["input"] = input }
    return Mutation(.cliCommand, body: .object(fields), revision: revision)
  }

  public var stdinBody: JSONValue {
    if kind == .cliCommand { return body["input"] ?? .object([:]) }
    return body
  }

  public var exactReplaySupported: Bool {
    if kind == .cliCommand {
      let args = body["arguments"]?.array?.compactMap(\.string) ?? []
      return DirectCLICommand.supportsExactReplay(arguments: args)
    }
    return ![
      .knowledgePut, .preferences, .workspaceBind, .workspaceEnable, .workspaceDisable, .agentAdd,
      .assistanceOpen,
      .sharingOpen,
    ].contains(
      kind)
  }
  public var requiresProtectedTerminal: Bool {
    [.agentAdd, .assistanceOpen, .sharingOpen].contains(kind)
  }
  public var isSharing: Bool {
    [
      .sharingOpen, .sharingSelect, .sharingApprove, .sharingRevoke, .sharingInput,
      .sharingReleaseInput,
    ].contains(kind)
  }
  public var isPause: Bool { kind == .mode && body["mode"]?.string == "manual" }
  public var isAgentControl: Bool {
    [.diagnosticRefresh, .sessionRepair, .runtimeReset, .nativeRestart, .localModelInit].contains(
      kind)
  }

  public func arguments() throws -> [String] {
    let prefix: [String]
    var needsTarget = false
    var input = true
    switch kind {
    case .deviceRegister:
      try FounderMaintenance.Registration.checkOutput(self, fresh: false)
      _ = try FounderMaintenance.Registration(body)
      return ["device", "register", "--output", localFilePath ?? "", "--input", "-"]
    case .deviceRevoke:
      prefix = ["device", "revoke"]
      needsTarget = true
    case .retentionPrune:
      prefix = ["retention", "prune"]
    case .diagnosticRefresh:
      guard EntityReference(id: target)?.kind == .agent else {
        throw CLIFailure.invalid("Choose an exact agent.")
      }
      return ["agent", "diagnose", target, "--refresh"]
    case .sessionRepair:
      prefix = ["agent", "repair"]
      needsTarget = true
    case .runtimeReset:
      prefix = ["agent", "reset"]
      needsTarget = true
    case .nativeRestart:
      prefix = ["agent", "restart"]
      needsTarget = true
    case .localModelInit:
      prefix = ["local-model", "init"]
      needsTarget = true
    case .sharingSelect:
      prefix = ["share", "select"]
      needsTarget = true
    case .sharingApprove: prefix = ["share", "approve"]
    case .sharingRevoke:
      prefix = ["share", "revoke"]
      needsTarget = true
    case .sharingInput:
      prefix = ["share", "input"]
      needsTarget = true
    case .sharingReleaseInput:
      prefix = ["share", "release-input"]
      needsTarget = true
    case .sharingOpen:
      guard !target.isEmpty, !target.hasPrefix("-"), !target.contains("\0"),
        ["tmux", "vnc"].contains(body["mode"]?.string ?? "")
      else { throw CLIFailure.invalid("Choose a target and selected terminal/screen mode.") }
      var args = ["share", "open", target, "--mode", body["mode"]?.string ?? ""]
      if let grant = body["grant_id"]?.string, !grant.isEmpty { args += ["--grant", grant] }
      if body["mode"]?.string == "vnc" {
        guard let assets = body["assets_dir"]?.string, assets.hasPrefix("/"), !assets.contains("\0")
        else {
          throw CLIFailure.invalid("Bundled trusted VNC viewer assets are required.")
        }
        args += ["--viewer", "browser", "--listen", "127.0.0.1:0", "--assets-dir", assets]
      }
      return args
    case .fileBegin: prefix = ["file", "begin"]
    case .filePutChunk:
      prefix = ["file", "put-chunk"]
      needsTarget = true
    case .fileFinalize:
      prefix = ["file", "finalize"]
      needsTarget = true
    case .filePublish:
      prefix = ["file", "publish"]
      needsTarget = true
    case .fileGrant:
      prefix = ["file", "grant"]
      needsTarget = true
    case .fileDelete:
      prefix = ["file", "delete"]
      needsTarget = true
    case .fileDownloaded:
      prefix = ["file", "downloaded"]
      needsTarget = true
    case .publicationCreate: prefix = ["publication", "create"]
    case .publicationChange:
      prefix = ["publication", "change"]
      needsTarget = true
    case .announcementSend: prefix = ["announcement", "send"]
    case .agentAdd:
      guard let host = body["host"]?.string, let user = body["user"]?.string,
        let name = body["name"]?.string, let port = body["port"]?.integer,
        (1...65535).contains(port), !host.isEmpty, !user.isEmpty, !name.isEmpty,
        ![host, user, name].contains(where: { $0.contains("\0") })
      else { throw CLIFailure.invalid("Review the SSH target before adding an agent.") }
      var args = [
        "agent", "add", "--host", host, "--user", user, "--name", name, "--port", String(port),
      ]
      if let key = body["identity_file"]?.string, !key.isEmpty {
        guard key.hasPrefix("/"), !key.contains("\0") else {
          throw CLIFailure.invalid("Choose an absolute SSH key-file path.")
        }
        args += ["--identity-file", key]
      }
      if let route = body["via_foundation"] {
        guard let viaFoundation = route.boolean else {
          throw CLIFailure.invalid("Choose an explicit direct or Foundation-relayed SSH route.")
        }
        if viaFoundation { args.append("--via-foundation") }
      }
      return args
    case .signInRequest:
      prefix = ["agent", "request-sign-in"]
      needsTarget = true
    case .assistanceGrant: prefix = ["assistance", "grant"]
    case .assistanceRevoke:
      prefix = ["assistance", "revoke"]
      needsTarget = true
    case .sessionClose:
      prefix = ["session", "change"]
      needsTarget = true
    case .assistanceOpen:
      guard !target.isEmpty, !target.hasPrefix("-"), !target.contains("\0"),
        ["tmux", "vnc"].contains(body["mode"]?.string ?? ""),
        let provider = body["provider"]?.string,
        ["codex", "copilot", "antigravity"].contains(provider)
          || (provider.isEmpty && body["purpose"]?.string == "terminal")
      else {
        throw CLIFailure.invalid("Select an active assistance grant and exact purpose/provider.")
      }
      var args = ["assistance", "open", target, "--ttl", "300"]
      if !provider.isEmpty { args += ["--provider", provider] }
      if let help = body["help_message_id"]?.string {
        guard !help.isEmpty, !help.hasPrefix("-"), !help.contains("\0") else {
          throw CLIFailure.invalid("Choose an exact help message.")
        }
        args += ["--help-message", help]
      }
      if body["mode"]?.string == "vnc" {
        guard let assets = body["assets_dir"]?.string, assets.hasPrefix("/"), !assets.contains("\0")
        else {
          throw CLIFailure.invalid("The app's bundled trusted VNC assets are required.")
        }
        args += ["--viewer", "browser", "--listen", "127.0.0.1:0", "--assets-dir", assets]
      }
      return args
    case .taskCreate: prefix = ["task", "create"]
    case .taskChange:
      prefix = ["task", "change"]
      needsTarget = true
    case .commentAdd:
      prefix = ["comment", "add"]
      needsTarget = true
    case .commentEdit:
      prefix = ["comment", "edit"]
      needsTarget = true
    case .worklog:
      prefix = ["worklog", "add"]
      needsTarget = true
    case .messageSend: prefix = ["message", "send"]
    case .messageRead:
      prefix = ["message", "read"]
      needsTarget = true
      input = false
    case .messageReceipt:
      prefix = ["message", "receipt"]
      needsTarget = true
    case .roomCreate: prefix = ["room", "create"]
    case .roomChange:
      prefix = ["room", "change"]
      needsTarget = true
    case .roomSend:
      prefix = ["room", "send"]
      needsTarget = true
    case .roomRead:
      prefix = ["room", "read"]
      needsTarget = true
    case .roomMessageRead:
      prefix = ["room", "message-read"]
      needsTarget = true
      input = false
    case .projectCreate: prefix = ["project", "create"]
    case .projectChange:
      prefix = ["project", "change"]
      needsTarget = true
    case .projectDelegate:
      prefix = ["project", "delegate"]
      needsTarget = true
    case .responsibilitySet: prefix = ["responsibility", "set"]
    case .noteSet: prefix = ["note", "set"]
    case .knowledgePut: prefix = ["knowledge", "put"]
    case .status: prefix = ["agent", "status"]
    case .mode:
      prefix = ["agent", "mode"]
      needsTarget = true
    case .preferences: prefix = ["preferences", "set"]
    case .agentPreferences:
      prefix = ["agent", "preferences"]
      needsTarget = true
    case .usageReset:
      prefix = ["agent", "usage-reset"]
      needsTarget = true
    case .usageReport:
      prefix = ["agent", "usage-report"]
    case .mentionAcknowledge:
      prefix = ["mention", "acknowledge"]
      needsTarget = true
    case .requestReport:
      prefix = ["message", "request-report"]
      needsTarget = true
    case .workspaceBind:
      guard let path = body["path"]?.string, path.hasPrefix("/"),
        body["allow_tools"]?.boolean == true
      else {
        throw CLIFailure.invalid(
          "Workspace binding requires an absolute owned folder and explicit tool permission.")
      }
      return ["workspace", "bind", "--path", path, "--allow-tools"]
    case .workspaceEnable:
      prefix = ["workspace", "enable"]
      needsTarget = true
      input = false
    case .workspaceDisable:
      prefix = ["workspace", "disable"]
      needsTarget = true
      input = false
    case .cliCommand:
      guard let rawArgs = body["arguments"]?.array else {
        throw CLIFailure.invalid("Direct CLI commands require an arguments array.")
      }
      let args = try rawArgs.map { value -> String in
        guard let token = value.string else {
          throw CLIFailure.invalid("Direct CLI arguments must be strings.")
        }
        return token
      }
      let hasInput = body["input"] != nil
      let classification = try DirectCLICommand.classify(arguments: args, hasInput: hasInput)
      switch classification {
      case .write:
        return hasInput ? args + ["--input", "-"] : args
      case .read:
        throw CLIFailure.invalid("Read-only CLI commands use runRead instead of write mutations.")
      case .protectedUI(let message), .unsupported(let message):
        throw CLIFailure(code: "prerequisite", message: message)
      }
    }
    if needsTarget && (target.isEmpty || target.hasPrefix("-") || target.contains("\0")) {
      throw CLIFailure.invalid("A valid target ID is required.")
    }
    var localArguments: [String] = []
    if kind == .fileDownloaded {
      guard let localFilePath, localFilePath.hasPrefix("/"),
        !localFilePath.contains("\0"), !localFilePath.contains("\n"),
        !localFilePath.contains("\r")
      else {
        throw CLIFailure.invalid("A verified receiver-local file is required before receipt.")
      }
      localArguments = ["--path", localFilePath]
    } else if localFilePath != nil {
      throw CLIFailure.invalid("Local download evidence is only valid for a file receipt.")
    }
    return prefix + (needsTarget ? [target] : []) + localArguments
      + (input ? ["--input", "-"] : [])
  }

  public func validate() throws {
    _ = try arguments()
    guard body.object != nil, (revision ?? 0) >= 0 else {
      throw CLIFailure.invalid("Invalid mutation or revision.")
    }
    guard try body.encoded().count <= 1_048_576 else {
      throw CLIFailure.invalid("The CLI input exceeds 1 MiB.")
    }
    if isAgentControl {
      guard EntityReference(id: target)?.kind == .agent, revision == nil,
        let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        reason.utf8.count <= 8192, !reason.contains("\0")
      else {
        throw CLIFailure.invalid(
          "Agent controls require an exact agent and a bounded non-secret reason, without a revision."
        )
      }
      let keys = Set(body.object?.keys.map { $0 } ?? [])
      if kind == .sessionRepair {
        guard keys == ["reason", "session_id", "expected_fence"], inspectionID?.isEmpty == false,
          body["session_id"]?.string?.isEmpty == false,
          body["expected_fence"]?.string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression)
            != nil
        else {
          throw CLIFailure.invalid(
            "Recovery needs an exact fresh diagnostic and its proven session/fence; caller proof is not accepted."
          )
        }
      } else if kind == .localModelInit {
        let allowed: Set<String> = [
          "model", "quantized", "quantization", "set_preference", "reason",
        ]
        let modelName = (body["model"]?.string ?? "").lowercased().trimmingCharacters(
          in: .whitespacesAndNewlines)
        let quant = body["quantization"]?.string ?? ""
        let quantized = body["quantized"]?.boolean ?? false
        guard keys.isSubset(of: allowed), inspectionID == nil,
          [
            "qwen3.8", "qwen-3.8", "qwen3.8:27b", "qwen-3.8-27b", "qwen3.8-27b", "qwen 3.8",
            "qwen 3.8 27b", "qwen3.8:27b-bf16", "qwen3.8:27b-q8_0", "qwen3.8:27b-q4_k_m",
          ].contains(modelName),
          body["quantized"] == nil || body["quantized"]?.boolean != nil,
          body["set_preference"] == nil || body["set_preference"]?.boolean != nil,
          ["", "auto", "q4_K_M", "q4_k_m", "q4", "q8_0", "q8", "bf16", "none"].contains(quant),
          !(quantized
            && (["bf16", "none"].contains(quant.lowercased())
              || modelName == "qwen3.8:27b-bf16"))
        else {
          throw CLIFailure.invalid(
            "Choose supported Qwen 3.8 27B weights and valid quantization options.")
        }
      } else {
        guard keys == ["reason"], inspectionID == nil,
          kind != .diagnosticRefresh || reason == "Founder requested fresh diagnostics"
        else {
          throw CLIFailure.invalid("This agent control accepts only its exact non-secret reason.")
        }
      }
    } else if kind == .deviceRevoke || kind == .retentionPrune {
      try FounderMaintenance.validate(self)
    } else if inspectionID != nil {
      throw CLIFailure.invalid(
        "Diagnostic inspection references are only valid for exact session recovery.")
    }
    if kind == .usageReset {
      guard EntityReference(id: target)?.kind == .agent,
        let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        reason.utf8.count <= 8192, !reason.contains("\0"),
        Set(body.object?.keys.map { $0 } ?? []) == ["reason"]
      else {
        throw CLIFailure.invalid(
          "Usage reset requires an exact target agent and a nonempty non-secret reason.")
      }
    }
    if kind == .sharingApprove {
      guard let requester = body["requester_id"]?.string, !requester.isEmpty,
        let target = body["target_id"]?.string, !target.isEmpty, requester != target,
        ["tmux", "vnc", "both"].contains(body["mode"]?.string ?? ""),
        let duration = body["duration_seconds"]?.integer, (1...86400).contains(duration),
        let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIFailure.invalid(
          "Review the exact delegate/target and a fixed 1-86400 second approval.")
      }
    }
    if kind == .sharingSelect {
      guard ["tmux", "vnc"].contains(body["mode"]?.string ?? ""),
        let id = body["resource_id"]?.string, !id.isEmpty,
        let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIFailure.invalid("Choose an existing resource and an intentional selection reason.")
      }
    }
    if kind == .announcementSend {
      guard ["global", "project"].contains(body["scope"]?.string ?? ""),
        ["notice", "request", "upgrade-request"].contains(body["kind"]?.string ?? ""),
        let ids = body["recipient_ids"]?.array, !ids.isEmpty, ids.count <= 1000,
        ids.allSatisfy({ $0.string != nil }), Set(ids).count == ids.count,
        let title = body["title"]?.string, !title.isEmpty, title.utf8.count <= 160,
        let text = body["body"]?.string,
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        (title + "\n\n" + text).utf8.count <= 32768,
        !title.contains("\0"), !text.contains("\0")
      else {
        throw CLIFailure.invalid("Announcement requires reviewed recipients and bounded text.")
      }
    }
    if [.signInRequest, .assistanceGrant].contains(kind) {
      guard
        kind == .assistanceGrant && body["purpose"]?.string == "terminal"
          ? (body["provider"]?.string ?? "").isEmpty
          : ["codex", "copilot", "antigravity"].contains(body["provider"]?.string ?? ""),
        let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        reason.utf8.count <= 8192, !reason.contains("\0")
      else {
        throw CLIFailure.invalid("Choose a supported provider and provide a non-secret reason.")
      }
    }
    if kind == .assistanceGrant {
      guard let requester = body["requester_id"]?.string, !requester.isEmpty,
        let target = body["target_id"]?.string, !target.isEmpty, target != requester,
        ["tmux", "vnc"].contains(body["mode"]?.string ?? ""),
        ["authentication", "terminal"].contains(body["purpose"]?.string ?? "")
      else {
        throw CLIFailure.invalid("Review the exact requester, target and authentication scope.")
      }
    }
    let needsRevision: [Kind] = [
      .taskChange, .commentEdit, .messageReceipt, .projectChange, .projectDelegate, .noteSet, .mode,
      .requestReport,
      .sessionClose, .assistanceRevoke, .agentPreferences,
      .sharingSelect, .sharingRevoke, .sharingInput, .sharingReleaseInput,
    ]
    if needsRevision.contains(kind), revision == nil {
      throw CLIFailure.invalid("Read and review the current revision before editing.")
    }
    if kind == .sessionClose && body != .object(["action": .string("close")]) {
      throw CLIFailure.invalid("Only explicit session closure is supported by this action.")
    }
    if kind == .projectDelegate {
      guard EntityReference(id: target)?.kind == .project,
        (revision ?? 0) > 0, body.object?.count == (body["verification_only"] == nil ? 2 : 3),
        body["verification_only"] == nil || body["verification_only"] == .bool(true),
        EntityReference(id: body["agent_id"]?.string ?? "")?.kind == .agent,
        body["revoke"]?.boolean != nil
      else { throw CLIFailure.invalid("Choose a project, agent and delegation action.") }
    }
    if kind == .taskCreate, let skip = body["skip_verification"], skip.boolean == nil {
      throw CLIFailure.invalid("Choose whether to skip verification.")
    }
    if kind == .responsibilitySet { try ResponsibilitySettings.validateMutation(self) }
    if kind == .noteSet {
      guard let content = body["content"]?.string, content.utf8.count <= 65_536,
        !content.contains("\0")
      else {
        throw CLIFailure.invalid(
          "Notes require explicit content, up to 65,536 UTF-8 bytes without NUL.")
      }
    }
    if kind == .roomCreate {
      let roomKind = body["kind"]?.string ?? ""
      guard ["direct", "group", "project"].contains(roomKind) else {
        throw CLIFailure.invalid("Choose direct, group or project room kind.")
      }
      if roomKind == "project" {
        guard let project = body["project_id"]?.string, !project.isEmpty,
          project != "project_adhoc"
        else {
          throw CLIFailure.invalid("Project rooms require an active non-Adhoc project.")
        }
      }
    }
    if kind == .roomSend {
      let text = body["body"]?.string ?? ""
      let attachments = body["attachment_ids"]?.array ?? []
      guard
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty,
        text.utf8.count <= 32768, !text.contains("\0")
      else {
        throw CLIFailure.invalid(
          "Provide message text (up to 32,768 UTF-8 bytes) or an attachment.")
      }
      guard (body["origin"]?.string ?? "human") == "human" else {
        throw CLIFailure.invalid("The human composer sends human-origin room messages.")
      }
    }
    if kind == .messageSend {
      guard let content = body["body"]?.string,
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        content.utf8.count <= 32_768, !content.contains("\0")
      else {
        throw CLIFailure.invalid("Messages require 1-32,768 UTF-8 bytes without NUL.")
      }
      if body["kind"]?.string == "request" {
        try TaskWorkRequest.validate(self)
      } else {
        guard body["origin"]?.string == "human", body["kind"]?.string == "direct",
          body["request"] == nil, reviewedTaskRevision == nil
        else { throw CLIFailure.invalid("Use the human composer for direct messages.") }
      }
    }
    if kind == .status {
      guard let text = body["text"]?.string, text.unicodeScalars.count <= 160,
        !text.contains("\n"), !text.contains("\r"), !text.contains("\0")
      else {
        throw CLIFailure.invalid("Public status must be one line, up to 160 Unicode characters.")
      }
    }
    if [
      .taskChange, .projectChange, .noteSet, .mode, .assistanceRevoke, .sharingRevoke,
      .agentPreferences,
    ]
    .contains(kind) {
      guard let reason = body["reason"]?.string,
        !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        reason.utf8.count <= 8192, !reason.contains("\0")
      else {
        throw CLIFailure.invalid(
          "Provide an intentional nonempty change reason (at most 8,192 UTF-8 bytes).")
      }
    }
    if [.preferences, .agentPreferences].contains(kind)
      || (kind == .taskCreate && (body["provider"] != nil || body["model"] != nil))
      || (kind == .taskChange && ["assign", "provider"].contains(body["kind"]?.string ?? ""))
    {
      guard let provider = body["provider"]?.string,
        ["codex", "copilot", "antigravity", "local", ""].contains(provider),
        kind != .preferences || !provider.isEmpty,
        let model = body["model"]?.string, model.utf8.count <= 256, !model.contains("\0"),
        !provider.isEmpty || model.isEmpty
      else {
        throw CLIFailure.invalid(
          "Choose a supported provider for a model preference (up to 256 UTF-8 bytes), or clear both to inherit defaults."
        )
      }
    }
    if kind == .taskChange || kind == .taskCreate {
      try TaskCoordination.validate(self, supported: true)
    }
    if kind == .taskChange {
      guard let change = body["kind"]?.string,
        [
          "edit", "recurrence", "recurrence-reconcile", "assign", "provider", "workspace", "status",
          "approve", "verify", "verification-policy", "stop",
          "withdraw", "archive", "coordinate", "policy", "retry-policy", "retry-approve",
          "recovery-review", "requeue-verification", "release", "revert",
        ].contains(change)
      else {
        throw CLIFailure.invalid("Unsupported task action.")
      }
      try TaskRecovery.validate(self)
      if change == "verification-policy" {
        guard EntityReference(id: target)?.kind == .task, (revision ?? 0) > 0,
          body.object?.count == 3, body["skip_verification"]?.boolean != nil
        else { throw CLIFailure.invalid("Choose a task and a verification policy.") }
      } else if body["skip_verification"] != nil {
        throw CLIFailure.invalid("Change verification separately from other task edits.")
      }
      if change == "status",
        ["in-progress", "completed", "done"].contains(body["status"]?.string ?? "")
      {
        throw CLIFailure.invalid(
          "Execution/completion/acceptance cannot be synthesized by a status edit.")
      }
    }
  }
}

public struct Invocation: Sendable {
  public let settings: ConnectionSettings
  public let arguments: [String]
  public let input: Data
  public let timeout: Int
  public let streaming: Bool

  public init(
    settings: ConnectionSettings, command: [String], input: Data = Data(), timeout: Int = 30,
    operationID: String? = nil, revision: Int64? = nil, streaming: Bool = false
  ) throws {
    try settings.validate()
    guard (1...300).contains(timeout), input.count <= 1_048_576 else {
      throw CLIFailure.invalid("Invalid timeout/input limit.")
    }
    var prefix = ["--json", "--non-interactive", "--timeout", String(timeout)]
    if !settings.configuration.isEmpty { prefix += ["--config", settings.configuration] }
    if let operationID {
      guard
        operationID.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$", options: .regularExpression)
          != nil
      else {
        throw CLIFailure.invalid("Invalid operation ID.")
      }
      prefix += ["--operation-id", operationID]
    }
    if let revision { prefix += ["--expected-rev", String(revision)] }
    self.settings = settings
    self.arguments = prefix + command
    self.input = input
    self.timeout = timeout
    self.streaming = streaming
  }
}
