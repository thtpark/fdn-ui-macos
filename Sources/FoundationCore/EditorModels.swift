import Foundation

public enum EditorKind: String, Codable, Sendable {
  case message, reply, messageRead, messageReceipt, requestReport
  case taskCreate, taskEdit, taskRecurrence, taskRecurrenceReconcile, taskAssign, taskProvider,
    taskWorkspace, taskStatus, taskApprove,
    taskVerify, taskStop, taskWithdraw, taskArchive
  case comment, commentEdit, worklog, note, knowledge, projectCreate, projectEdit, status, mode,
    preferences, mention
  case workspaceBind, workspaceEnable, workspaceDisable
  case signInRequest, modelRequest, usageReset
  case publicationCreate, publicationEdit
  case responsibilityCreate, responsibilityEdit

  public var title: String {
    switch self {
    case .responsibilityCreate: "New responsibility"
    case .responsibilityEdit: "Edit responsibility"
    case .usageReset: "Reset agent credit usage"
    case .publicationCreate: "New publication"
    case .publicationEdit: "Edit publication"
    case .signInRequest: "Request sign-in"
    case .modelRequest: "Ask agent to choose a preferred model"
    case .message: "New message"
    case .reply: "Reply"
    case .messageRead: "Mark message read"
    case .messageReceipt: "Handle message"
    case .requestReport: "Report request state"
    case .taskCreate: "Create task"
    case .taskEdit: "Edit task details"
    case .taskRecurrence: "Configure recurrence schedule"
    case .taskRecurrenceReconcile: "Reconcile restored schedule"
    case .taskAssign: "Assign task"
    case .taskProvider: "Choose task provider"
    case .taskWorkspace: "Set workspace"
    case .taskStatus: "Change task status"
    case .taskApprove: "Approve specification"
    case .taskVerify: "Review result"
    case .taskStop: "Request task stop"
    case .taskWithdraw: "Withdraw current decisions"
    case .taskArchive: "Archive task"
    case .comment: "Add comment"
    case .commentEdit: "Edit comment"
    case .worklog: "Add worklog"
    case .note: "Edit shared notes"
    case .knowledge: "Local knowledge"
    case .projectCreate: "Create project"
    case .projectEdit: "Edit project"
    case .status: "Edit public status"
    case .mode: "Automation mode"
    case .preferences: "Provider & model defaults"
    case .mention: "Update mention"
    case .workspaceBind: "Authorize workspace"
    case .workspaceEnable: "Enable workspace tools"
    case .workspaceDisable: "Disable workspace tools"
    }
  }

  public var submitTitle: String {
    switch self {
    case .message, .reply: "Send"
    case .messageRead: "Mark read"
    case .messageReceipt: "Update disposition"
    case .requestReport: "Send update"
    case .responsibilityCreate: "Assign responsibility"
    case .taskCreate: "Create task"
    case .responsibilityEdit, .taskEdit, .taskRecurrence, .commentEdit, .knowledge, .projectEdit,
      .status, .preferences,
      .publicationEdit:
      "Save changes"
    case .taskRecurrenceReconcile: "Reconcile schedule"
    case .taskAssign: "Assign task"
    case .taskProvider: "Save provider"
    case .taskWorkspace: "Set workspace"
    case .taskStatus: "Change status"
    case .taskApprove: "Approve specification"
    case .taskVerify: "Submit decision"
    case .taskStop: "Request stop"
    case .taskWithdraw: "Withdraw decisions"
    case .taskArchive: "Archive task"
    case .comment: "Post comment"
    case .worklog: "Add worklog"
    case .note, .publicationCreate: "Publish"
    case .projectCreate: "Create project"
    case .mode: "Change mode"
    case .mention: "Update mention"
    case .workspaceBind: "Authorize tools"
    case .workspaceEnable: "Enable tools"
    case .workspaceDisable: "Disable tools"
    case .signInRequest: "Request sign-in"
    case .modelRequest: "Send request"
    case .usageReset: "Reset usage"
    }
  }
}

public struct EditorRequest: Identifiable, Codable, Sendable {
  public var id = UUID()
  public let kind: EditorKind
  public let target: String
  public var basis: JSONValue?
  public private(set) var clarification: TaskClarification.Context?
  public init(_ kind: EditorKind, target: String = "", basis: JSONValue? = nil) {
    self.kind = kind
    self.target = target
    self.basis = basis
  }
  public static func clarificationAnswer(task: JSONValue, question: JSONValue) -> Self {
    var reply = Self(.comment, target: task.id ?? "", basis: question)
    reply.clarification = TaskClarification.Context(task: task)
    return reply
  }
  public var reviewedRevision: Int64? {
    if kind == .signInRequest { return nil }
    if kind == .preferences && !target.isEmpty {
      return basis?["preferences"]?["revision"]?.integer ?? 1
    }
    if kind == .usageReset {
      return basis?["usage"]?["revision"]?.integer
        ?? (basis?["agent_id"] != nil ? basis?["revision"]?.integer : nil) ?? 1
    }
    return basis?["revision"]?.integer
  }
  public var draftKey: String {
    let action = clarification == nil ? kind.rawValue : "clarificationAnswer"
    return action + ":" + target + ":" + (basis?.id ?? "")
  }
}

public struct EditorDraft: Codable, Hashable, Sendable {
  public var title = ""
  public var description = ""
  public var criteria = ""
  public var body = ""
  public var reason = ""
  public var recipient = ""
  public var project = ""
  public var assignee = ""
  public var provider = "copilot"
  public var model = ""
  public var choice = ""
  public var name = ""
  public var knowledgeKind = "memory"
  public var priority = 2
  public var importance = 2
  public var urgent = false
  public var responseRequested = true
  public var selected = false
  public var archived = false
  public var allowTools = false
  public var attachmentIDs: [String]?
  public var publicationKind: String?
  public var publicationScope: String?
  public var publicationTarget: String?
  public var allowProjectEdits: Bool?
  public var catalogBinding: JSONValue?
  public var relatedTaskID: String?
  public var parentTaskID: String?
  public var taskCoordination: TaskCoordination?
  public var inputFileIDs: [String]?
  public var publicationVersionIDs: [String]?
  public var responsibility: ResponsibilitySettings?
  public var repetitive = false
  public var skipVerification: Bool?
  public var effectiveSkipVerification: Bool {
    TaskVerificationPolicy.canSkip(.object(["project_id": .string(project)]))
      && (skipVerification ?? repetitive)
  }
  public var configureRecurrence = false
  public var recurrenceCadence = "weekly"
  public var recurrenceInterval = 1
  public var recurrenceTimezone = "UTC"
  public var recurrenceHour = 9
  public var recurrenceMinute = 0
  public var recurrenceWeekdays: [Int] = [1]
  public var recurrenceMonthDay = 1
  public var recurrenceFirstEligibleAt: Int64 = 0
  public var recurrenceMissedPolicy = "skip"
  public var recurrenceMaxCatchUp = 2
  public var recurrenceInheritReadiness = false
  public var recurrenceRequirePriorTerminal = false
  public var recurrencePaused = false
  public var reconcileEffectiveFromAt: Int64 = 0
  public var reconcileSkipPeriodKeys = ""

  public init(request: EditorRequest, actorID: String) {
    let basis = request.basis
    title = basis?["title"]?.string ?? basis?["name"]?.string ?? ""
    description = basis?["description"]?.string ?? ""
    criteria = basis?["acceptance_criteria"]?.string ?? ""
    relatedTaskID = basis?["related_task_id"]?.string
    if request.kind == .taskEdit {
      inputFileIDs = basis?["input_files"]?.array?.compactMap(\.id)
      publicationVersionIDs = basis?["publication_pins"]?.array?.compactMap {
        $0["version_id"]?.string
      }
    }
    body =
      basis?["content"]?.string
      ?? ([.commentEdit, .publicationEdit].contains(request.kind)
        ? basis?["body"]?.string ?? "" : "")
    attachmentIDs =
      [.taskEdit, .commentEdit, .publicationEdit].contains(request.kind)
      ? basis?["attachments"]?.array?.compactMap(\.id) ?? [] : []
    publicationKind = request.kind == .publicationEdit ? basis?["kind"]?.string : "diary"
    publicationScope = basis?["scope"]?.string ?? "company"
    publicationTarget = basis?["target_id"]?.string ?? ""
    allowProjectEdits = basis?["allow_project_edits"]?.boolean ?? false
    project = basis?["project_id"]?.string ?? ""
    assignee = basis?["assignee_id"]?.string ?? ""
    let remotePreferences = request.kind == .preferences && !request.target.isEmpty
    let preferenceBasis = remotePreferences ? basis?["preferences"] : basis
    provider = preferenceBasis?["provider"]?.string ?? (remotePreferences ? "" : "copilot")
    model = preferenceBasis?["model"]?.string ?? ""
    priority = Int(basis?["priority"]?.integer ?? 2)
    importance = Int(basis?["importance"]?.integer ?? 2)
    name = basis?["name"]?.string ?? ""
    knowledgeKind = basis?["kind"]?.string ?? "memory"
    selected = basis?["selected"]?.boolean ?? false
    archived = basis?["archived"]?.boolean ?? false
    repetitive = basis?["repetitive"]?.boolean ?? false
    let nowUnix = Int64(Date().timeIntervalSince1970)
    let defaultTz = TimeZone.current.identifier.isEmpty ? "UTC" : TimeZone.current.identifier
    if let rec = basis?["recurrence"], rec != .null {
      configureRecurrence = true
      recurrenceCadence = rec["cadence"]?.string ?? "weekly"
      recurrenceInterval = max(1, Int(rec["interval"]?.integer ?? 1))
      recurrenceTimezone = rec["timezone"]?.string ?? defaultTz
      recurrenceHour = Int(rec["hour"]?.integer ?? 9)
      recurrenceMinute = Int(rec["minute"]?.integer ?? 0)
      recurrenceWeekdays =
        rec["weekdays"]?.array?.compactMap { $0.integer.map(Int.init) } ?? [1]
      recurrenceMonthDay = max(1, Int(rec["month_day"]?.integer ?? 1))
      recurrenceFirstEligibleAt = rec["first_eligible_at"]?.integer ?? nowUnix
      recurrenceMissedPolicy = rec["missed_policy"]?.string ?? "skip"
      recurrenceMaxCatchUp = max(1, Int(rec["max_catch_up"]?.integer ?? 2))
      recurrenceInheritReadiness = rec["inherit_readiness"]?.boolean ?? false
      recurrenceRequirePriorTerminal = rec["require_prior_terminal"]?.boolean ?? false
      recurrencePaused = rec["paused"]?.boolean ?? false
      reconcileEffectiveFromAt = max(rec["restored_at"]?.integer ?? nowUnix, nowUnix)
    } else {
      recurrenceTimezone = defaultTz
      recurrenceFirstEligibleAt = nowUnix
      reconcileEffectiveFromAt = nowUnix
    }
    switch request.kind {
    case .signInRequest:
      let candidate =
        basis?["provider"]?.string ?? basis?["preferences"]?["provider"]?.string ?? provider
      provider = ["codex", "copilot", "antigravity"].contains(candidate) ? candidate : "copilot"
    case .modelRequest:
      recipient = request.target
      body =
        "Please choose and publish your own preferred provider/model for future calls from the fresh authenticated options on your computer. Explain the choice. You may change your preferred default again as needed. Do not change task-specific provider/model choices, task approvals, mode, spending authority, retry budgets or retained work. If no provider is authenticated, report the sign-in prerequisite; do not start login or invent a model choice."
    case .responsibilityCreate, .responsibilityEdit:
      assignee = basis?["owner_id"]?.string ?? ""
      body = basis?["instructions"]?.string ?? ""
      responsibility = ResponsibilitySettings(basis)
    case .taskCreate: provider = ""
    case .reply:
      recipient = MessageConversation.otherParty(basis, actorID: actorID) ?? ""
    case .mode: choice = basis?["mode"]?.string == "manual" ? "ai" : "manual"
    case .taskStatus:
      if let basis, let first = Self.ordinaryStatuses(from: basis["status"]?.string ?? "").first,
        TaskStatusChange.availableStatuses(for: basis).contains(first)
      {
        choice = first
      }
    case .taskVerify: choice = "accept"
    case .messageReceipt, .mention: choice = "handled"
    case .requestReport: choice = "deferred"
    default: break
    }
  }

  public mutating func selectProvider(_ value: String) {
    if provider != value {
      provider = value
      model = ""
    }
  }

  public static func ordinaryStatuses(from status: String) -> [String] {
    switch status {
    case "draft": ["backlogged", "todo", "wont-do", "cancelled"]
    case "backlogged": ["draft", "todo", "wont-do", "cancelled"]
    case "todo": ["draft", "backlogged", "paused", "wont-do", "cancelled"]
    case "paused": ["todo", "backlogged", "cancelled"]
    default: []
    }
  }

  public func buildRecurrenceRuleJSON() throws -> JSONValue {
    guard ["hourly", "daily", "weekly", "monthly"].contains(recurrenceCadence) else {
      throw CLIFailure.invalid("Choose hourly, daily, weekly or monthly cadence.")
    }
    guard (1...366).contains(recurrenceInterval) else {
      throw CLIFailure.invalid("Recurrence interval must be 1-366.")
    }
    let tz = recurrenceTimezone.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tz.isEmpty, tz.lowercased() != "local", TimeZone(identifier: tz) != nil else {
      throw CLIFailure.invalid(
        "Choose a valid canonical IANA timezone such as UTC or America/Los_Angeles.")
    }
    guard (0...23).contains(recurrenceHour), (0...59).contains(recurrenceMinute) else {
      throw CLIFailure.invalid("Hour must be 0-23 and minute 0-59.")
    }
    let firstAt =
      recurrenceFirstEligibleAt > 0
      ? recurrenceFirstEligibleAt : Int64(Date().timeIntervalSince1970)
    var rule: [String: JSONValue] = [
      "cadence": .string(recurrenceCadence),
      "interval": .integer(Int64(recurrenceInterval)),
      "timezone": .string(tz),
      "hour": .integer(Int64(recurrenceCadence == "hourly" ? 0 : recurrenceHour)),
      "minute": .integer(Int64(recurrenceMinute)),
      "first_eligible_at": .integer(firstAt),
      "missed_policy": .string(recurrenceMissedPolicy),
      "edit_effect": .string("next-period"),
      "inherit_readiness": .bool(recurrenceInheritReadiness),
      "require_prior_terminal": .bool(recurrenceRequirePriorTerminal),
      "paused": .bool(recurrencePaused),
    ]
    if recurrenceCadence == "weekly" {
      let days = Array(Set(recurrenceWeekdays.filter { (1...7).contains($0) })).sorted()
      guard !days.isEmpty else {
        throw CLIFailure.invalid("Select at least one weekday (Monday=1 ... Sunday=7).")
      }
      rule["weekdays"] = .array(days.map { .integer(Int64($0)) })
    } else if recurrenceCadence == "monthly" {
      guard (1...31).contains(recurrenceMonthDay) else {
        throw CLIFailure.invalid("Monthly day must be 1-31.")
      }
      rule["month_day"] = .integer(Int64(recurrenceMonthDay))
    }
    if recurrenceMissedPolicy == "catch-up" {
      guard (1...32).contains(recurrenceMaxCatchUp) else {
        throw CLIFailure.invalid("Catch-up limit must be 1-32 periods.")
      }
      rule["max_catch_up"] = .integer(Int64(recurrenceMaxCatchUp))
    }
    return .object(rule)
  }

  public func mutation(for request: EditorRequest) throws -> Mutation {
    let revision = request.reviewedRevision
    func text(_ value: String, _ label: String, maximum: Int, required: Bool = true) throws {
      guard value.utf8.count <= maximum, !value.contains("\0"),
        !required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIFailure.invalid(
          "\(label) must \(required ? "be nonempty and " : "")fit \(maximum) UTF-8 bytes without NUL."
        )
      }
    }
    let result: Mutation
    switch request.kind {
    case .signInRequest:
      try text(reason, "Reason", maximum: 8192)
      var fields: [String: JSONValue] = ["provider": .string(provider), "reason": .string(reason)]
      if !project.isEmpty { fields["project_id"] = .string(project) }
      result = Mutation(.signInRequest, target: request.target, body: .object(fields))
    case .message, .reply, .modelRequest:
      try text(recipient, "Recipient", maximum: 128)
      var fields: [String: JSONValue] = [
        "recipient_id": .string(recipient), "body": .string(body), "origin": .string("human"),
        "kind": .string("direct"), "urgent": .bool(urgent),
        "response_requested": .bool(responseRequested),
      ]
      if let attachmentIDs, !attachmentIDs.isEmpty {
        fields["attachment_ids"] = .array(attachmentIDs.map(JSONValue.string))
      }
      if request.kind == .reply { fields["reply_to_id"] = .string(request.target) }
      result = Mutation(.messageSend, body: .object(fields))
    case .messageRead: result = Mutation(.messageRead, target: request.target)
    case .messageReceipt:
      result = Mutation(
        .messageReceipt, target: request.target, body: .object(["state": .string(choice)]),
        revision: revision)
    case .requestReport:
      try text(reason, "Reason", maximum: 8192)
      result = Mutation(
        .requestReport, target: request.target,
        body: .object(["state": .string(choice), "reason": .string(reason)]), revision: revision)
    case .taskCreate, .taskEdit:
      try text(title, "Title", maximum: 512)
      let requiresSpec =
        ["project_foundation", "project_adhoc"].contains(
          request.kind == .taskCreate ? project : (request.basis?["project_id"]?.string ?? ""))
      try text(description, "Instructions", maximum: 65_536, required: requiresSpec)
      try text(criteria, "Acceptance criteria", maximum: 32_768, required: requiresSpec)
      if request.kind == .taskCreate {
        try text(project, "Project", maximum: 128)
        var fields: [String: JSONValue] = [
          "project_id": .string(project),
          "title": .string(title), "description": .string(description),
          "acceptance_criteria": .string(criteria), "priority": .integer(Int64(priority)),
          "importance": .integer(Int64(importance)),
          "attachment_ids": .array((attachmentIDs ?? []).map(JSONValue.string)),
        ]
        if let related = relatedTaskID?.trimmingCharacters(in: .whitespacesAndNewlines),
          !related.isEmpty
        {
          try text(related, "Related task ID", maximum: 128)
          fields["related_task_id"] = .string(related)
        }
        if !provider.isEmpty || !model.isEmpty {
          fields["provider"] = .string(provider)
          fields["model"] = .string(model)
        }
        if let parentTaskID { fields["parent_id"] = .string(parentTaskID) }
        if let taskCoordination, !taskCoordination.isEmpty {
          fields["coordination"] = try taskCoordination.fields()
        }
        if let inputFileIDs, !inputFileIDs.isEmpty {
          fields["input_file_ids"] = .array(inputFileIDs.map(JSONValue.string))
        }
        if let publicationVersionIDs, !publicationVersionIDs.isEmpty {
          fields["publication_version_ids"] = .array(publicationVersionIDs.map(JSONValue.string))
        }
        if let skipVerification {
          fields["skip_verification"] = .bool(skipVerification)
        }
        if repetitive {
          fields["repetitive"] = .bool(true)
          if configureRecurrence {
            fields["recurrence"] = try buildRecurrenceRuleJSON()
          }
        }
        result = Mutation(.taskCreate, body: .object(fields))
      } else {
        try text(reason, "Reason", maximum: 8192)
        var fields: [String: JSONValue] = [:]
        if let basis = request.basis {
          if title != (basis["title"]?.string ?? "") { fields["title"] = .string(title) }
          if description != (basis["description"]?.string ?? "") {
            fields["description"] = .string(description)
          }
          if criteria != (basis["acceptance_criteria"]?.string ?? "") {
            fields["acceptance_criteria"] = .string(criteria)
          }
          if priority != Int(basis["priority"]?.integer ?? 2) {
            fields["priority"] = .integer(Int64(priority))
          }
          if importance != Int(basis["importance"]?.integer ?? 2) {
            fields["importance"] = .integer(Int64(importance))
          }
          if (attachmentIDs ?? []) != (basis["attachments"]?.array?.compactMap(\.id) ?? []) {
            fields["attachment_ids"] = .array((attachmentIDs ?? []).map(JSONValue.string))
          }
          if let inputFileIDs, inputFileIDs != (basis["input_files"]?.array?.compactMap(\.id) ?? [])
          {
            fields["input_file_ids"] = .array(inputFileIDs.map(JSONValue.string))
          }
          if let publicationVersionIDs,
            publicationVersionIDs
              != (basis["publication_pins"]?.array?.compactMap { $0["version_id"]?.string } ?? [])
          {
            fields["publication_version_ids"] = .array(publicationVersionIDs.map(JSONValue.string))
          }
        } else {
          fields["title"] = .string(title)
          fields["description"] = .string(description)
          fields["acceptance_criteria"] = .string(criteria)
          fields["priority"] = .integer(Int64(priority))
          fields["importance"] = .integer(Int64(importance))
        }
        guard !fields.isEmpty else {
          throw CLIFailure.invalid("Change at least one task field before saving.")
        }
        fields["kind"] = .string("edit")
        fields["reason"] = .string(reason)
        result = Mutation(
          .taskChange, target: request.target, body: .object(fields), revision: revision)
      }
    case .taskRecurrence:
      try text(reason, "Reason", maximum: 8192)
      let rule = try buildRecurrenceRuleJSON()
      result = Mutation(
        .taskChange, target: request.target,
        body: .object([
          "kind": .string("recurrence"), "recurrence": rule, "reason": .string(reason),
        ]),
        revision: revision)
    case .taskRecurrenceReconcile:
      try text(reason, "Reason", maximum: 8192)
      guard reconcileEffectiveFromAt > 0 else {
        throw CLIFailure.invalid("Provide a positive UTC Unix timestamp for effective_from_at.")
      }
      let skipKeys =
        reconcileSkipPeriodKeys
        .split(whereSeparator: { $0 == "," || $0.isNewline })
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      var recBody: [String: JSONValue] = ["effective_from_at": .integer(reconcileEffectiveFromAt)]
      if !skipKeys.isEmpty {
        recBody["skip_period_keys"] = .array(skipKeys.map(JSONValue.string))
      }
      result = Mutation(
        .taskChange, target: request.target,
        body: .object([
          "kind": .string("recurrence-reconcile"),
          "reconcile": .object(recBody),
          "reason": .string(reason),
        ]),
        revision: revision)
    case .taskAssign, .taskProvider, .taskWorkspace, .taskStatus, .taskApprove, .taskVerify,
      .taskStop, .taskWithdraw, .taskArchive:
      let kinds: [EditorKind: String] = [
        .taskAssign: "assign", .taskProvider: "provider", .taskWorkspace: "workspace",
        .taskStatus: "status",
        .taskApprove: "approve", .taskVerify: "verify", .taskStop: "stop",
        .taskWithdraw: "withdraw", .taskArchive: "archive",
      ]
      guard let kind = kinds[request.kind] else {
        throw CLIFailure.invalid("Unsupported task action.")
      }
      var fields: [String: JSONValue] = ["kind": .string(kind), "reason": .string(reason)]
      if request.kind == .taskAssign {
        try text(assignee, "Assignee", maximum: 128)
        fields["agent_id"] = .string(assignee)
      }
      if [.taskAssign, .taskProvider].contains(request.kind) {
        fields["provider"] = .string(provider)
        fields["model"] = .string(model)
        if !provider.isEmpty, let catalogBinding { fields["catalog"] = catalogBinding }
      }
      if request.kind == .taskWorkspace {
        try text(body, "Workspace reference", maximum: 128)
        fields["workspace_ref"] = .string(body)
      }
      if request.kind == .taskStatus {
        try text(reason, "Change reason", maximum: 8192)
        guard let task = request.basis,
          TaskStatusChange.availableStatuses(for: task).contains(choice)
        else { throw CLIFailure.invalid("Choose an available status for this task.") }
        fields["status"] = .string(choice)
      }
      if [.taskApprove, .taskVerify].contains(request.kind) {
        fields["spec_generation"] = request.basis?["spec_generation"]
      }
      if request.kind == .taskVerify {
        fields["result_generation"] = request.basis?["result_generation"]
        fields["decision"] = .string(choice)
      }
      result = Mutation(
        .taskChange, target: request.target, body: .object(fields), revision: revision)
    case .comment, .commentEdit, .worklog:
      try text(
        body, "Discussion body", maximum: 65_536,
        required: request.clarification != nil || (attachmentIDs ?? []).isEmpty)
      var fields: [String: JSONValue] = [
        "body": .string(body),
        "attachment_ids": .array((attachmentIDs ?? []).map(JSONValue.string)),
      ]
      if request.kind == .commentEdit
        && (attachmentIDs ?? []) == (request.basis?["attachments"]?.array?.compactMap(\.id) ?? [])
      {
        fields.removeValue(forKey: "attachment_ids")
      }
      if request.kind == .comment, request.basis?["task_id"]?.string == request.target,
        let parent = request.basis?.id
      {
        fields["parent_id"] = .string(parent)
      }
      result = Mutation(
        request.kind == .comment
          ? .commentAdd : request.kind == .commentEdit ? .commentEdit : .worklog,
        target: request.target, body: .object(fields),
        revision: request.kind == .commentEdit ? revision : nil)
    case .publicationCreate, .publicationEdit:
      try text(title, "Publication title", maximum: 512)
      try text(
        body, "Publication Markdown", maximum: 65_536, required: (attachmentIDs ?? []).isEmpty)
      var fields: [String: JSONValue] = [
        "title": .string(title), "body": .string(body),
        "attachment_ids": .array((attachmentIDs ?? []).map(JSONValue.string)),
      ]
      if request.kind == .publicationEdit
        && (attachmentIDs ?? []) == (request.basis?["attachments"]?.array?.compactMap(\.id) ?? [])
      {
        fields.removeValue(forKey: "attachment_ids")
      }
      if request.kind == .publicationCreate {
        fields["kind"] = .string(publicationKind ?? "diary")
        fields["scope"] = .string(publicationScope ?? "company")
        if !(publicationTarget ?? "").isEmpty {
          fields["target_id"] = .string(publicationTarget ?? "")
        }
        fields["allow_project_edits"] = .bool(allowProjectEdits ?? false)
      } else {
        fields["reason"] = .string(reason)
        fields["archived"] = .bool(archived)
        if request.basis?["allow_project_edits"]?.boolean != (allowProjectEdits ?? false) {
          fields["allow_project_edits"] = .bool(allowProjectEdits ?? false)
        }
      }
      result = Mutation(
        request.kind == .publicationCreate ? .publicationCreate : .publicationChange,
        target: request.target, body: .object(fields),
        revision: request.kind == .publicationEdit ? revision : nil)
    case .responsibilityCreate, .responsibilityEdit:
      guard let responsibility else {
        throw CLIFailure.invalid("Choose how this responsibility should be checked.")
      }
      result = try responsibility.mutation(request, draft: self)
    case .note:
      guard let basis = request.basis else {
        throw CLIFailure.invalid("Read the note scope and revision first.")
      }
      var fields: [String: JSONValue] = [
        "scope": .string(try basis.requiredString("scope")), "content": .string(body),
        "reason": .string(reason),
      ]
      if let target = basis["target_id"]?.string, !target.isEmpty {
        fields["target_id"] = .string(target)
      }
      result = Mutation(.noteSet, body: .object(fields), revision: revision)
    case .knowledge:
      try text(body, "Local knowledge", maximum: 262_144)
      guard ["memory", "skill", "knowledge"].contains(knowledgeKind),
        name.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$", options: .regularExpression) != nil,
        !archived || !selected
      else {
        throw CLIFailure.invalid(
          "Choose a supported kind and safe name; archived knowledge cannot be selected.")
      }
      result = Mutation(
        .knowledgePut,
        body: .object([
          "kind": .string(knowledgeKind), "name": .string(name), "content": .string(body),
          "expected_revision": .integer(revision ?? 0), "selected": .bool(selected),
          "archived": .bool(archived),
        ]))
    case .projectCreate, .projectEdit:
      try text(title, "Project name", maximum: 256)
      try text(description, "Description", maximum: 32_768, required: false)
      var fields: [String: JSONValue] = [
        "name": .string(title), "description": .string(description),
      ]
      if request.kind == .projectEdit {
        fields["reason"] = .string(reason)
        fields["archived"] = .bool(archived)
      }
      result = Mutation(
        request.kind == .projectCreate ? .projectCreate : .projectChange, target: request.target,
        body: .object(fields), revision: request.kind == .projectEdit ? revision : nil)
    case .status: result = Mutation(.status, body: .object(["text": .string(body)]))
    case .mode:
      result = Mutation(
        .mode, target: request.target,
        body: .object(["mode": .string(choice), "reason": .string(reason)]), revision: revision)
    case .preferences:
      if request.target.isEmpty {
        result = Mutation(
          .preferences, body: .object(["provider": .string(provider), "model": .string(model)]))
      } else {
        try text(reason, "Reason", maximum: 8192)
        var fields: [String: JSONValue] = [
          "provider": .string(provider), "model": .string(model), "reason": .string(reason),
        ]
        if !provider.isEmpty, let catalogBinding { fields["catalog"] = catalogBinding }
        result = Mutation(
          .agentPreferences, target: request.target,
          body: .object(fields), revision: revision)
      }
    case .mention:
      guard let generation = request.basis?["generation"]?.integer else {
        throw CLIFailure.invalid("Read the exact mention body generation first.")
      }
      result = Mutation(
        .mentionAcknowledge, target: request.target,
        body: .object(["generation": .integer(generation), "state": .string(choice)]))
    case .workspaceBind:
      result = Mutation(
        .workspaceBind, body: .object(["path": .string(body), "allow_tools": .bool(allowTools)]))
    case .workspaceEnable: result = Mutation(.workspaceEnable, target: request.target)
    case .workspaceDisable: result = Mutation(.workspaceDisable, target: request.target)
    case .usageReset:
      try text(reason, "Reason", maximum: 8192)
      result = Mutation(
        .usageReset, target: request.target, body: .object(["reason": .string(reason)]),
        revision: revision)
    }
    try result.validate()
    return result
  }
}
