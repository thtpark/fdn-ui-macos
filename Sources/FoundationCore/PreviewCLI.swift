import Foundation

public enum PreviewIDs {
  public static let mira = "agent_11111111111111111111111111111111"
  public static let atlas = "agent_22222222222222222222222222222222"
  public static let ember = "agent_33333333333333333333333333333333"
  public static let project = "project_44444444444444444444444444444444"
  public static let task = "task_55555555555555555555555555555555"
  public static let reviewChecklist = "task_66666666666666666666666666666666"
  public static let projectBrief = "task_77777777777777777777777777777777"
  public static let run = "run_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  public static let entry = String(format: "entry_%032llx", Int64(1000))
  public static let atlasRoom = RoomRecord.directRoomID(mira, atlas)
  public static let groupRoom = "room_cccccccccccccccccccccccccccccccc"
  public static let projectRoom = RoomRecord.projectRoomID(project)
}

public actor PreviewCLI: AgentCLI {
  private var agents: [JSONValue]
  private var projects: [JSONValue]
  private var responsibilities: [JSONValue]
  private var tasks: [JSONValue]
  private var messages: [JSONValue]
  private var rooms: [JSONValue]
  private var roomMessages: [JSONValue]
  private var entries: [JSONValue]
  private var notes: [String: JSONValue] = [:]
  private var knowledge: [JSONValue]
  private var grants: [JSONValue] = []
  private var usageEvents: [JSONValue] = []
  private var usageResets:
    [String: (revision: Int64, resetIndex: Int, resetAt: Int64, reason: String)] = [:]
  private var receipts: [String: (Mutation, JSONValue)] = [:]
  private var agentOperations: [String: JSONValue] = [:]
  private var sequence: Int64 = 1
  private var watchers: [UUID: AsyncThrowingStream<JSONValue, any Error>.Continuation] = [:]
  private var observers: [UUID: AsyncThrowingStream<ObservationEvent, any Error>.Continuation] = [:]
  private var subscriptions: [ReadQuery] = []
  private let timestamp: Int64
  private let currentTaskID: String?

  public init(founder: Bool = true, currentTaskID: String? = PreviewIDs.task) {
    self.currentTaskID = currentTaskID
    let now = Int64(Date().timeIntervalSince1970)
    timestamp = now
    func agent(_ id: String, _ name: String, _ founder: Bool) -> JSONValue {
      .object([
        "id": .string(id), "name": .string(name), "founder": .bool(founder), "active": .bool(true),
        "mode": .string("manual"), "revision": .integer(1),
        "last_seen": .integer(now),
        "status": .object([
          "text": .string(founder ? "Manual mode" : "Waiting for approved work"),
          "stale": .bool(false),
        ]),
      ])
    }
    agents = [
      agent(PreviewIDs.mira, "Mira", founder), agent(PreviewIDs.atlas, "Atlas", false),
      agent(PreviewIDs.ember, "Ember", false),
    ]
    let check: JSONValue = .object([
      "checked_at": .integer(now - 300), "owner_id": .string(PreviewIDs.atlas),
      "outcome": .string("attention"),
      "summary": .string("One field test needs a second reviewer."),
      "task_id": .string(PreviewIDs.task),
    ])
    responsibilities = [
      .object([
        "id": .string("responsibility_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
        "project_id": .string(PreviewIDs.project), "owner_id": .string(PreviewIDs.atlas),
        "title": .string("Review field tests"),
        "instructions": .string("Flag field tests that need independent review before release."),
        "trigger": .string("project"), "interval_minutes": .integer(30),
        "paused": .bool(false), "revision": .integer(1),
        "last_checked_at": .integer(now - 300), "next_check_at": .integer(now + 1500),
        "last_outcome": .string("attention"), "last_summary": check["summary"] ?? .null,
        "last_task_id": .string(PreviewIDs.task), "history": .array([check]),
      ])
    ]
    projects = [
      .object([
        "id": .string(PreviewIDs.project), "name": .string("Fieldwork"),
        "description": .string("A fictional project for safely exploring the interface."),
        "owner_id": .string(PreviewIDs.mira), "delegates": .array([.string(PreviewIDs.atlas)]),
        "revision": .integer(3), "epoch": .integer(2), "archived": .bool(false),
      ]),
      .object([
        "id": .string("project_foundation"), "name": .string("Foundation"),
        "description": .string(
          "Foundation platform features, self-healing, self-improvement and internal delivery."),
        "owner_id": .string(PreviewIDs.mira), "delegates": .array([.string(PreviewIDs.atlas)]),
        "revision": .integer(1), "epoch": .integer(1), "archived": .bool(false),
      ]),
    ]
    tasks = [
      Self.sampleTask(PreviewIDs.task, "Polish the onboarding flow", "completed", at: now),
      Self.sampleTask(
        PreviewIDs.reviewChecklist, "Clarify the review checklist", "paused", at: now),
      Self.sampleTask(PreviewIDs.projectBrief, "Review the project brief", "todo", at: now),
    ]
    messages = Self.sampleMessages(at: now)
    let seededRooms = Self.sampleRoomsAndMessages(at: now)
    rooms = seededRooms.rooms
    roomMessages = seededRooms.messages
    entries = Self.sampleEntries(at: now)
    knowledge = [
      .object([
        "id": .string("memory:review-checklist"), "kind": .string("memory"),
        "name": .string("review-checklist"),
        "content": .string("Private preview memory. This content is not shared with the team."),
        "revision": .integer(1), "selected": .bool(false), "archived": .bool(false),
      ])
    ]
    let seededUsageEvents: [JSONValue] = [
      .object([
        "id": .string("usage_preview_01"),
        "agent_id": .string(PreviewIDs.atlas),
        "invocation_id": .string("invocation_preview_01"),
        "task_id": .string(PreviewIDs.task),
        "run_id": .string(PreviewIDs.run),
        "phase": .string("execution"),
        "provider": .string("copilot"),
        "model": .string("preview-model"),
        "outcome": .string("completed"),
        "credit_source": .string("provider"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(4200),
        "cached_input_tokens": .integer(2100),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(650),
        "reasoning_tokens": .integer(0),
        "total_tokens": .integer(4850),
        "micro_credits": .integer(1_500_000),
        "credits": .string("1.5"),
        "recorded_at": .integer(now - 3600),
      ]),
      .object([
        "id": .string("usage_preview_02"),
        "agent_id": .string(PreviewIDs.ember),
        "invocation_id": .string("invocation_preview_02"),
        "task_id": .string(PreviewIDs.reviewChecklist),
        "phase": .string("message"),
        "provider": .string("codex"),
        "model": .string("preview-codex"),
        "outcome": .string("responded"),
        "credit_source": .string("estimated"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(2000),
        "cached_input_tokens": .integer(0),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(400),
        "reasoning_tokens": .integer(100),
        "total_tokens": .integer(2400),
        "micro_credits": .integer(200_000),
        "credits": .string("0.2"),
        "recorded_at": .integer(now - 1800),
      ]),
    ]
    usageEvents = seededUsageEvents
    agents = Self.applyingPreviewAgentUsages(
      agents, events: seededUsageEvents, resets: [:])
  }

  private func syncPreviewAgentUsages() {
    agents = Self.applyingPreviewAgentUsages(
      agents, events: usageEvents, resets: usageResets)
  }

  private static func applyingPreviewAgentUsages(
    _ list: [JSONValue],
    events: [JSONValue],
    resets: [String: (revision: Int64, resetIndex: Int, resetAt: Int64, reason: String)]
  ) -> [JSONValue] {
    var updated = list
    for idx in updated.indices {
      guard var obj = updated[idx].object, let id = updated[idx].id else { continue }
      let resetInfo = resets[id]
      let startIdx = resetInfo?.resetIndex ?? 0
      let slice =
        startIdx < events.count
        ? events[startIdx...].filter { $0["agent_id"]?.string == id } : []
      if slice.isEmpty && resetInfo == nil {
        obj.removeValue(forKey: "usage")
      } else {
        obj["usage"] = buildPreviewAgentUsage(for: id, events: events, resets: resets)
      }
      updated[idx] = .object(obj)
    }
    return updated
  }

  private func buildPreviewAgentUsage(for agentID: String) -> JSONValue {
    Self.buildPreviewAgentUsage(for: agentID, events: usageEvents, resets: usageResets)
  }

  private static func buildPreviewAgentUsage(
    for agentID: String,
    events: [JSONValue],
    resets: [String: (revision: Int64, resetIndex: Int, resetAt: Int64, reason: String)]
  ) -> JSONValue {
    let resetInfo = resets[agentID]
    let startIdx = resetInfo?.resetIndex ?? 0
    let activeEvents =
      startIdx < events.count
      ? events[startIdx...].filter { $0["agent_id"]?.string == agentID } : []
    var micro: Int64 = 0
    var invs: Int64 = 0
    var inTok: Int64 = 0
    var cachedTok: Int64 = 0
    var outTok: Int64 = 0
    var reasonTok: Int64 = 0
    var totalTok: Int64 = 0
    var lastUsed: Int64 = 0
    var byProv: [String: (Int64, Int64, Int64)] = [:]
    for ev in activeEvents {
      let m = ev["micro_credits"]?.integer ?? 0
      let c = ev["invocations"]?.integer ?? 1
      let it = ev["input_tokens"]?.integer ?? 0
      let ct = ev["cached_input_tokens"]?.integer ?? 0
      let ot = ev["output_tokens"]?.integer ?? 0
      let rt = ev["reasoning_tokens"]?.integer ?? 0
      let tt = ev["total_tokens"]?.integer ?? (it + ot)
      let rec = ev["recorded_at"]?.integer ?? 0
      let p = ev["provider"]?.string ?? "copilot"
      micro += m
      invs += c
      inTok += it
      cachedTok += ct
      outTok += ot
      reasonTok += rt
      totalTok += tt
      if rec > lastUsed { lastUsed = rec }
      let prev = byProv[p] ?? (0, 0, 0)
      byProv[p] = (prev.0 + m, prev.1 + c, prev.2 + tt)
    }
    let providers: [JSONValue] = byProv.keys.sorted().map { p in
      let vals = byProv[p]!
      return .object([
        "provider": .string(p),
        "totals": .object([
          "micro_credits": .integer(vals.0),
          "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(vals.0)),
          "invocations": .integer(vals.1),
          "input_tokens": .integer(0),
          "cached_input_tokens": .integer(0),
          "cache_write_tokens": .integer(0),
          "output_tokens": .integer(0),
          "reasoning_tokens": .integer(0),
          "total_tokens": .integer(vals.2),
        ]),
      ])
    }
    var fields: [String: JSONValue] = [
      "agent_id": .string(agentID),
      "revision": .integer(resetInfo?.revision ?? 1),
      "totals": .object([
        "micro_credits": .integer(micro),
        "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(micro)),
        "invocations": .integer(invs),
        "input_tokens": .integer(inTok),
        "cached_input_tokens": .integer(cachedTok),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(outTok),
        "reasoning_tokens": .integer(reasonTok),
        "total_tokens": .integer(totalTok),
      ]),
      "by_provider": .array(providers),
    ]
    if lastUsed > 0 { fields["last_used_at"] = .integer(lastUsed) }
    if let resetInfo {
      fields["reset_at"] = .integer(resetInfo.resetAt)
      fields["reset_by"] = .string(PreviewIDs.mira)
      fields["reset_reason"] = .string(resetInfo.reason)
      fields["updated_at"] = .integer(resetInfo.resetAt)
    }
    return .object(fields)
  }

  private static func parsePreviewDateBound(_ raw: String, endOfDay: Bool) throws -> Int64 {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let sec = Int64(trimmed), sec > 0 { return sec }
    let df = DateFormatter()
    df.calendar = Calendar(identifier: .gregorian)
    df.timeZone = TimeZone(secondsFromGMT: 0)
    df.dateFormat = "yyyy-MM-dd"
    if let day = df.date(from: trimmed) {
      return Int64(day.timeIntervalSince1970) + (endOfDay ? 86_399 : 0)
    }
    let iso = ISO8601DateFormatter()
    if let d = iso.date(from: trimmed) { return Int64(d.timeIntervalSince1970) }
    throw CLIFailure.invalid("Provide YYYY-MM-DD, RFC3339, or positive Unix seconds.")
  }

  private static func sampleRoomsAndMessages(at now: Int64) -> (
    rooms: [JSONValue], messages: [JSONValue]
  ) {
    let directFirst = "room_message_11111111111111111111111111111111"
    let directSecond = "room_message_22222222222222222222222222222222"
    let groupFirst = "room_message_33333333333333333333333333333333"
    let projectFirst = "room_message_44444444444444444444444444444444"
    let sampleMessages: [JSONValue] = [
      .object([
        "id": .string(directFirst),
        "room_id": .string(PreviewIDs.atlasRoom),
        "room_kind": .string("direct"),
        "sender_id": .string(PreviewIDs.mira),
        "body": .string("Hi Atlas — can we check the onboarding flow status?"),
        "origin": .string("human"),
        "kind": .string("chat"),
        "response_requested": .bool(true),
        "read_by": .array([
          .object(["agent_id": .string(PreviewIDs.atlas), "read_at": .integer(now - 290)])
        ]),
        "created_at": .integer(now - 300),
        "revision": .integer(2),
      ]),
      .object([
        "id": .string(directSecond),
        "room_id": .string(PreviewIDs.atlasRoom),
        "room_kind": .string("direct"),
        "sender_id": .string(PreviewIDs.atlas),
        "body": .string(
          "Ready for review! See @\(PreviewIDs.task), @\(PreviewIDs.run), and @\(PreviewIDs.entry) for the latest check."
        ),
        "origin": .string("ai"),
        "kind": .string("chat"),
        "response_requested": .bool(false),
        "reply_to_id": .string(directFirst),
        "reply_preview": .object([
          "id": .string(directFirst),
          "sender_id": .string(PreviewIDs.mira),
          "body": .string("Hi Atlas — can we check the onboarding flow status?"),
          "attachment_count": .integer(0),
        ]),
        "read_by": .array([]),
        "created_at": .integer(now - 120),
        "revision": .integer(1),
      ]),
      .object([
        "id": .string(groupFirst),
        "room_id": .string(PreviewIDs.groupRoom),
        "room_kind": .string("group"),
        "sender_id": .string(PreviewIDs.ember),
        "body": .string("@Mira @Atlas syncing our review notes in the group channel."),
        "origin": .string("ai"),
        "kind": .string("chat"),
        "response_requested": .bool(false),
        "mentions": .array([.string(PreviewIDs.mira), .string(PreviewIDs.atlas)]),
        "read_by": .array([
          .object(["agent_id": .string(PreviewIDs.atlas), "read_at": .integer(now - 180)])
        ]),
        "created_at": .integer(now - 200),
        "revision": .integer(2),
      ]),
      .object([
        "id": .string(projectFirst),
        "room_id": .string(PreviewIDs.projectRoom),
        "room_kind": .string("project"),
        "project_id": .string(PreviewIDs.project),
        "sender_id": .string(PreviewIDs.atlas),
        "body": .string("Fieldwork project room is active for the project team."),
        "origin": .string("ai"),
        "kind": .string("chat"),
        "response_requested": .bool(false),
        "read_by": .array([
          .object(["agent_id": .string(PreviewIDs.mira), "read_at": .integer(now - 380)])
        ]),
        "created_at": .integer(now - 400),
        "revision": .integer(2),
      ]),
    ]
    let sampleRooms: [JSONValue] = [
      .object([
        "id": .string(PreviewIDs.atlasRoom),
        "kind": .string("direct"),
        "member_ids": .array([.string(PreviewIDs.mira), .string(PreviewIDs.atlas)]),
        "created_by": .string(PreviewIDs.mira),
        "created_at": .integer(now - 600),
        "updated_at": .integer(now - 120),
        "last_message_at": .integer(now - 120),
        "last_message_id": .string(directSecond),
        "last_message_preview": .string("Ready for review! See @\(PreviewIDs.task)..."),
        "last_sender_id": .string(PreviewIDs.atlas),
        "revision": .integer(2),
        "unread_count": .integer(1),
        "mention_count": .integer(0),
      ]),
      .object([
        "id": .string(PreviewIDs.groupRoom),
        "kind": .string("group"),
        "name": .string("Core Agents"),
        "member_ids": .array([
          .string(PreviewIDs.mira), .string(PreviewIDs.atlas), .string(PreviewIDs.ember),
        ]),
        "created_by": .string(PreviewIDs.mira),
        "created_at": .integer(now - 800),
        "updated_at": .integer(now - 200),
        "last_message_at": .integer(now - 200),
        "last_message_id": .string(groupFirst),
        "last_message_preview": .string(
          "@Mira @Atlas syncing our review notes in the group channel."),
        "last_sender_id": .string(PreviewIDs.ember),
        "revision": .integer(1),
        "unread_count": .integer(1),
        "mention_count": .integer(1),
      ]),
      .object([
        "id": .string(PreviewIDs.projectRoom),
        "kind": .string("project"),
        "name": .string("Fieldwork"),
        "project_id": .string(PreviewIDs.project),
        "member_ids": .array([
          .string(PreviewIDs.mira), .string(PreviewIDs.atlas), .string(PreviewIDs.ember),
        ]),
        "created_by": .string(PreviewIDs.mira),
        "created_at": .integer(now - 1000),
        "updated_at": .integer(now - 400),
        "last_message_at": .integer(now - 400),
        "last_message_id": .string(projectFirst),
        "last_message_preview": .string("Fieldwork project room is active for the project team."),
        "last_sender_id": .string(PreviewIDs.atlas),
        "revision": .integer(1),
        "unread_count": .integer(0),
        "mention_count": .integer(0),
      ]),
    ]
    return (sampleRooms, sampleMessages)
  }

  private static func sampleMessages(at now: Int64) -> [JSONValue] {
    let conversations = [
      (
        peer: PreviewIDs.atlas, root: "message_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        latest: "message_88888888888888888888888888888888", incomingFirst: true,
        received: [
          "Should the onboarding checklist appear before project selection?",
          "The fictional first-run flow distinguishes loading, empty and blocked states. Which should we review first?",
          "I added draft copy to the preview task. Please review the prerequisites section.",
          "The compact layout keeps task context reachable. I still need a decision on empty-state wording.",
          "The preview changes are ready for independent review. Completion is not acceptance.",
          "Please inspect the exact onboarding result before recording a review decision.",
        ],
        sent: [
          "Keep prerequisites visible before publishing. Record open questions in the task discussion.",
          "Start with the blocked-state copy, then check loading and empty states separately.",
          "Include the acceptance check and the exact task revision in the handoff.",
          "I will review the fictional layout. This message is not task approval.",
          "Leave the result in completed until an independent verifier has checked it.",
          "Thanks. I will record review feedback against the current specification.",
        ]
      ),
      (
        peer: PreviewIDs.ember, root: "message_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        latest: "message_99999999999999999999999999999999", incomingFirst: false,
        received: [
          "The review checklist draft now separates readiness from result verification.",
          "Should a blocked review explain the missing evidence in the task discussion?",
          "I linked the fictional project brief to the review questions. No reference was fetched.",
          "The checklist preserves the current specification and result generations.",
          "Could you review the proposed handoff wording before we update the task?",
          "Could you clarify the acceptance criteria for the empty state?",
        ],
        sent: [
          "Please keep the review checklist explicit about scope, evidence and independent actors.",
          "Yes. Record the missing prerequisite without treating a comment as approval.",
          "Keep the brief available as context, not a new source of authority.",
          "Preserve the exact generations when recording a readiness or verification decision.",
          "Use the task discussion for review feedback so the handoff remains visible.",
          "Describe the expected empty state and how the reviewer can check it.",
        ]
      ),
    ]
    var result: [JSONValue] = []
    for (peerIndex, conversation) in conversations.enumerated() {
      var previousID: String?
      var rootID = conversation.root
      for index in 0..<72 {
        let incoming = index.isMultiple(of: 2) == conversation.incomingFirst
        let exchange = index / 2
        let id =
          index == 0
          ? conversation.root
          : incoming && exchange == 35
            ? conversation.latest
            : String(format: "message_%032llx", Int64((peerIndex + 1) * 100 + index))
        let pending = exchange >= 8 && (incoming || exchange >= 32)
        let created = now - Int64(72 - index) * 3600 - Int64(peerIndex) * 180
        let bodies = incoming ? conversation.received : conversation.sent
        let heading =
          index == 0
          ? (peerIndex == 0 ? "Onboarding review" : "Review checklist")
          : index == 60
            ? (peerIndex == 0 ? "Onboarding handoff" : "Brief clarification")
            : "Check-in \(exchange + 1)"
        if index == 60 {
          rootID = id
          previousID = nil
        }
        var message: [String: JSONValue] = [
          "id": .string(id), "thread_id": .string(rootID),
          "sender_id": .string(incoming ? conversation.peer : PreviewIDs.mira),
          "recipient_id": .string(incoming ? PreviewIDs.mira : conversation.peer),
          "body": .string(
            heading + "\n\n" + bodies[exchange % bodies.count]
              + (peerIndex == 0 && index == 60
                ? "\n\nRelated: @\(PreviewIDs.task), @\(PreviewIDs.run), @\(PreviewIDs.entry)."
                : "")),
          "origin": .string(incoming ? "ai" : "human"), "kind": .string("direct"),
          "state": .string(pending ? "pending" : "handled"),
          "revision": .integer(pending ? 1 : 2), "created_at": .integer(created),
          "urgent": .bool(incoming && exchange.isMultiple(of: 9)),
          "response_requested": .bool(false),
        ]
        if let previousID { message["reply_to_id"] = .string(previousID) }
        if !pending || (incoming && exchange.isMultiple(of: 7)) {
          message["read_at"] = .integer(created + 120)
        }
        result.append(.object(message))
        previousID = id
      }
    }
    return result
  }

  // Reuse an unanswered comment on the first page of the checklist discussion.
  private static let checklistQuestionID = String(format: "entry_%032llx", Int64(2046))

  private static func sampleEntries(at now: Int64) -> [JSONValue] {
    let discussions = [
      (
        task: PreviewIDs.task,
        topics: [
          (
            "Keep first-run prerequisites visible before the primary action.",
            "Mapped the fictional first-run screens and their prerequisites."
          ),
          (
            "Loading copy must be distinct from an empty project.",
            "Prepared separate preview copy for loading, empty and blocked states."
          ),
          (
            "Explain why an action is blocked instead of hiding the action.",
            "Recorded the remaining blocked-state questions for the next review."
          ),
          (
            "Check keyboard focus after returning from the project picker.",
            "Added keyboard navigation checkpoints to the fictional handoff."
          ),
          (
            "Keep instructions and timestamps reachable in a narrow window.",
            "Compared compact and spacious preview layouts; no device qualification is claimed."
          ),
          (
            "Review the exact result independently before accepting the task.",
            "Prepared a fictional result summary for independent review, not verification evidence."
          ),
        ]
      ),
      (
        task: PreviewIDs.reviewChecklist,
        topics: [
          (
            "Separate readiness to execute from verification of the result.",
            "Split the fictional checklist into readiness and verification sections."
          ),
          (
            "Name the evidence required for each acceptance criterion.",
            "Added example evidence descriptions without claiming that checks ran."
          ),
          (
            "A comment or acknowledgement must not count as approval.",
            "Clarified the distinction between discussion and recorded approval."
          ),
          (
            "Preserve the exact specification and result generations.",
            "Included generation references in the preview handoff template."
          ),
          (
            "Explain which missing prerequisites keep this review paused.",
            "Recorded the fictional pause reason and the next clarification needed."
          ),
          (
            "An independent verifier must be a different registered actor.",
            "Added an independent-actor checkpoint to the draft review procedure."
          ),
        ]
      ),
      (
        task: PreviewIDs.projectBrief,
        topics: [
          (
            "State the project goal before listing implementation ideas.",
            "Prepared a concise fictional goal statement for the project brief."
          ),
          (
            "Keep in-scope work separate from optional follow-up ideas.",
            "Separated the preview brief into current scope and deferred ideas."
          ),
          (
            "References provide context, not authority to expand the task.",
            "Listed fictional references without fetching or publishing external content."
          ),
          (
            "Identify dependencies and unresolved questions explicitly.",
            "Recorded example dependencies and open questions for discussion."
          ),
          (
            "Make success criteria measurable without implying work is done.",
            "Drafted acceptance checks; no execution or successful outcome is claimed."
          ),
          (
            "Preserve the original brief when proposing a revised version.",
            "Prepared a fictional revision summary and retained the prior context."
          ),
        ]
      ),
    ]
    let authors = [PreviewIDs.mira, PreviewIDs.atlas, PreviewIDs.ember]
    return discussions.enumerated().flatMap { taskIndex, discussion in
      (0..<60).map { index in
        let comment = index.isMultiple(of: 2)
        let topic = discussion.topics[(index / 2) % discussion.topics.count]
        let round = index / (discussion.topics.count * 2) + 1
        let edited = comment && index.isMultiple(of: 10)
        let created = now - Int64(60 - index) * 1800 - Int64(taskIndex) * 300
        var entry: [String: JSONValue] = [
          "id": .string(String(format: "entry_%032llx", Int64((taskIndex + 1) * 1000 + index))),
          "task_id": .string(discussion.task),
          "author_id": .string(authors[(taskIndex + index) % authors.count]),
          "kind": .string(comment ? "comment" : "worklog"),
          "body": .string(
            "\(comment ? "Review" : "Checkpoint") round \(round)\n\n\(comment ? topic.0 : topic.1)"
              + (edited ? "\n\nEdited to clarify the review question." : "")),
          "generation": .integer(edited ? 2 : 1), "revision": .integer(edited ? 2 : 1),
          "mentions": .array([]), "created_at": .integer(created),
          "updated_at": .integer(created + (edited ? 300 : 0)),
        ]
        if entry["id"]?.string == checklistQuestionID {
          entry["body"] = .string("@{Mira} Which evidence should the second reviewer check?")
          entry["mentions"] = .array([.string(PreviewIDs.mira)])
        }
        if comment && !index.isMultiple(of: discussion.topics.count * 2) {
          let rootIndex = index / (discussion.topics.count * 2) * (discussion.topics.count * 2)
          let parentIndex = index == 58 ? 57 : index.isMultiple(of: 4) ? index - 2 : rootIndex
          entry["parent_id"] = .string(
            String(format: "entry_%032llx", Int64((taskIndex + 1) * 1000 + parentIndex)))
        }
        return .object(entry)
      }
    }
  }

  private static func sampleTask(_ id: String, _ title: String, _ status: String, at now: Int64)
    -> JSONValue
  {
    var task: [String: JSONValue] = [
      "id": .string(id), "project_id": .string(PreviewIDs.project), "title": .string(title),
      "updated_at": .integer(now - 300),
      "description": .string(
        "Make the first project experience clear and welcoming.\n\nExplain the prerequisites, keep manual input easy to find, and preserve the full task context."
      ),
      "acceptance_criteria": .string(
        "- Show empty, loading and blocked states explicitly.\n- Keep every detail reachable.\n- Verify the exact result through an independent reviewer."
      ),
      "status": .string(status), "assignee_id": .string(PreviewIDs.mira),
      "provider": .string("copilot"),
      "model": .string("preview-model"), "workspace_ref": .string("workspace_preview"),
      "repetitive": .bool(false),
      "priority": .integer(2), "importance": .integer(2), "revision": .integer(12),
      "spec_generation": .integer(7),
      "result_generation": .integer(2), "discussion_generation": .integer(1),
      "attempts": .integer(1),
      "failures": .integer(0), "unsafe_retry": .bool(false),
      "policy": .object([
        "required_actors": .array([]), "independent_readiness": .bool(true),
        "independent_verification": .bool(true),
      ]),
      "retry_policy": .object(["max_retries": .integer(1), "backoff_seconds": .integer(60)]),
      "result": .object([
        "summary": .string("Fictional result for UI preview, not executed work."),
        "evidence": .array([
          .string("Preview only: no tests or provider calls ran for this fictional task.")
        ]),
      ]),
    ]
    if id == PreviewIDs.projectBrief {
      task["attempts"] = .integer(0)
      task["result"] = nil
      task["coordination"] = .object([
        "owner_id": .string(PreviewIDs.mira),
        "depends_on": .array([.string(PreviewIDs.reviewChecklist)]),
      ])
      task["pending_dependencies"] = .array([.string(PreviewIDs.reviewChecklist)])
    }
    if id == PreviewIDs.reviewChecklist {
      task["assignee_id"] = .string(PreviewIDs.ember)
      task["waiting"] = .object([
        "kind": .string("clarification"),
        "reason": .string("The checklist needs an evidence requirement for the second reviewer."),
        "requested_ids": .array([.string(PreviewIDs.mira)]),
        "question_ids": .array([.string(checklistQuestionID)]),
        "since": .integer(now - 300),
      ])
    }
    return .object(task)
  }

  private static func sampleRun(_ taskID: String, at timestamp: Int64) -> JSONValue {
    .object([
      "id": .string(
        taskID == PreviewIDs.task ? PreviewIDs.run : "run_" + taskID.dropFirst("task_".count)),
      "task_id": .string(taskID), "kind": .string("execution"),
      "state": .string("completed"), "agent_id": .string(PreviewIDs.mira),
      "provider": .string("copilot"),
      "attempt": .integer(1), "summary": .string("Fictional preview; no execution occurred."),
      "evidence": .array([.string("This is not verification evidence.")]),
      "started_at": .integer(timestamp - 900), "finished_at": .integer(timestamp - 300),
    ])
  }

  public func query(_ query: ReadQuery) async throws -> CLIResponse {
    let data: JSONValue
    switch query.kind {
    case .foundationHistory, .serverHistory:
      data = try FoundationVersionHistory.preview(query)
    case .sharingSessions: data = .array([])
    case .sharing, .sharingStatus:
      throw CLIFailure.invalid("Live sharing is not emulated by Preview.")
    case .files, .publications, .publicationVersions: data = page([])
    case .file, .fileChunk, .publication, .publicationVersion:
      throw CLIFailure.invalid("No fictional file/publication selected in this preview.")
    case .version:
      data = .object([
        "version": .string("0.3.12-preview"), "commit": .string("fictional-preview"),
        "api_version": .integer(2), "schema_version": .integer(2),
      ])
    case .help:
      data = .object([
        "commands": .array(
          [
            "status", "agent identity", "agent list", "project delegate", "task list",
            "message inbox", "message list",
            "message thread-page", "room list", "room show", "room create", "room change",
            "room messages", "room message", "room send", "room read", "room message-read",
            "note show", "responsibility list", "responsibility show", "responsibility set",
            "discussion list", "discussion show", "task run",
            "agent diagnose", "agent reset", "agent repair", "agent restart", "agent operation",
            "local-model init", "local-model status",
            "watch", "observe",
            "agent add", "agent add-status", "agent add-relay", "agent request-sign-in",
            "assistance grant",
            "assistance list", "assistance show", "assistance open", "assistance status",
            "assistance revoke",
            "announcement audience", "announcement send", "agent environment",
            "agent usage", "agent usage-report", "agent usage-query", "agent usage-reset",
            "file list", "file show", "file begin", "file downloaded", "publication list",
            "publication create", "publication change",
          ].map(JSONValue.string))
      ])
    case .identity:
      data = .object([
        "agent_id": .string(PreviewIDs.mira), "device_id": .string("device_preview_mac"),
        "device_name": .string("Preview Mac"), "instance_id": .string("foundation_preview"),
        "generation": .integer(1), "owner_generation": .integer(1), "state": .string("active"),
        "assurance": .string("Fictional preview, not enrolled"),
      ])
    case .status: data = .object(["agent": agents[0], "local": localStatus()])
    case .work: data = localStatus()
    case .agents: data = .array(agents)
    case .agent: data = try find(agents, query.id)
    case .usage:
      _ = try find(agents, query.id)
      data = buildPreviewAgentUsage(for: query.id)
    case .usageQuery:
      guard agents[0]["founder"]?.boolean == true else {
        throw CLIFailure(
          code: "permission-denied",
          message: "Only Founder may query credit usages by date range.")
      }
      let startAt = try Self.parsePreviewDateBound(query.start ?? "", endOfDay: false)
      let endAt = try Self.parsePreviewDateBound(query.end ?? "", endOfDay: true)
      guard startAt <= endAt else {
        throw CLIFailure.invalid("usage-query start must be on or before end.")
      }
      if !query.id.isEmpty { _ = try find(agents, query.id) }
      let matching = usageEvents.reversed().filter { ev in
        let rec = ev["recorded_at"]?.integer ?? 0
        let matchesAgent = query.id.isEmpty || ev["agent_id"]?.string == query.id
        return matchesAgent && rec >= startAt && rec <= endAt
      }
      var totalMicro: Int64 = 0
      var totalInv: Int64 = 0
      var totalIn: Int64 = 0
      var totalCached: Int64 = 0
      var totalOut: Int64 = 0
      var totalReason: Int64 = 0
      var totalTok: Int64 = 0
      var perAgent: [String: (Int64, Int64, Int64, Int64)] = [:]
      var perProv: [String: (Int64, Int64, Int64)] = [:]
      for ev in matching {
        let aid = ev["agent_id"]?.string ?? ""
        let prov = ev["provider"]?.string ?? "copilot"
        let m = ev["micro_credits"]?.integer ?? 0
        let inv = ev["invocations"]?.integer ?? 1
        let it = ev["input_tokens"]?.integer ?? 0
        let ct = ev["cached_input_tokens"]?.integer ?? 0
        let ot = ev["output_tokens"]?.integer ?? 0
        let rt = ev["reasoning_tokens"]?.integer ?? 0
        let tt = ev["total_tokens"]?.integer ?? (it + ot)
        let rec = ev["recorded_at"]?.integer ?? 0
        totalMicro += m
        totalInv += inv
        totalIn += it
        totalCached += ct
        totalOut += ot
        totalReason += rt
        totalTok += tt
        let pa = perAgent[aid] ?? (0, 0, 0, 0)
        perAgent[aid] = (pa.0 + m, pa.1 + inv, pa.2 + tt, max(pa.3, rec))
        let pp = perProv[prov] ?? (0, 0, 0)
        perProv[prov] = (pp.0 + m, pp.1 + inv, pp.2 + tt)
      }
      let byAgentItems: [JSONValue] = perAgent.keys.sorted().map { aid in
        let vals = perAgent[aid]!
        let name = agents.first(where: { $0.id == aid })?["name"]?.string ?? aid
        return .object([
          "agent_id": .string(aid),
          "agent_name": .string(name),
          "totals": .object([
            "micro_credits": .integer(vals.0),
            "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(vals.0)),
            "invocations": .integer(vals.1),
            "input_tokens": .integer(0),
            "cached_input_tokens": .integer(0),
            "cache_write_tokens": .integer(0),
            "output_tokens": .integer(0),
            "reasoning_tokens": .integer(0),
            "total_tokens": .integer(vals.2),
          ]),
          "by_provider": .array([]),
          "last_used_at": .integer(vals.3),
        ])
      }
      let byProvItems: [JSONValue] = perProv.keys.sorted().map { prov in
        let vals = perProv[prov]!
        return .object([
          "provider": .string(prov),
          "totals": .object([
            "micro_credits": .integer(vals.0),
            "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(vals.0)),
            "invocations": .integer(vals.1),
            "input_tokens": .integer(0),
            "cached_input_tokens": .integer(0),
            "cache_write_tokens": .integer(0),
            "output_tokens": .integer(0),
            "reasoning_tokens": .integer(0),
            "total_tokens": .integer(vals.2),
          ]),
        ])
      }
      data = .object([
        "start_at": .integer(startAt),
        "end_at": .integer(endAt),
        "agent_id": .string(query.id),
        "server_observed_at": .integer(timestamp),
        "totals": .object([
          "micro_credits": .integer(totalMicro),
          "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(totalMicro)),
          "invocations": .integer(totalInv),
          "input_tokens": .integer(totalIn),
          "cached_input_tokens": .integer(totalCached),
          "cache_write_tokens": .integer(0),
          "output_tokens": .integer(totalOut),
          "reasoning_tokens": .integer(totalReason),
          "total_tokens": .integer(totalTok),
        ]),
        "by_agent": .array(byAgentItems),
        "by_provider": .array(byProvItems),
        "events": .array(Array(matching.prefix(query.limit))),
      ])
    case .modelOptions:
      _ = try find(agents, query.id)
      data = .object([
        "agent_id": .string(query.id), "server_observed_at": .integer(timestamp),
        "computers": .array([
          .object([
            "binding_id": .string(query.id), "device_name": .string("Fictional preview computer"),
            "generation": .integer(1), "received_at": .integer(timestamp), "stale": .bool(false),
            "observation": .object([
              "version": .integer(1), "observed_at": .integer(timestamp),
              "providers": .array([
                .object([
                  "provider": .string("copilot"), "authentication": .string("authenticated"),
                  "version": .string("1.0.1"), "observed_at": .integer(timestamp),
                  "models": .array([.string("preview-model")]),
                ]),
                .object([
                  "provider": .string("codex"),
                  "authentication": .string("credentials-present-unverified"),
                  "observed_at": .integer(timestamp), "models": .array([]),
                ]),
                .object([
                  "provider": .string("local"), "authentication": .string("authenticated"),
                  "version": .string("0.40.16"), "observed_at": .integer(timestamp),
                  "models": .array([.string("qwen3.8:27b-q8_0")]),
                ]),
              ]),
            ]),
          ])
        ]),
      ])
    case .environment:
      _ = try find(agents, query.id)
      data = .object([
        "agent_id": .string(query.id), "server_observed_at": .integer(timestamp),
        "computers": .array([
          .object([
            "binding_id": .string(query.id), "device_name": .string("Fictional preview computer"),
            "generation": .integer(1), "received_at": .integer(timestamp), "stale": .bool(false),
            "observation": .object([
              "version": .integer(1), "observed_at": .integer(timestamp),
              "system": .object([
                "os": .string("darwin"), "os_version": .string("Preview macOS"),
                "kernel": .string("fictional"), "architecture": .string("arm64"),
                "go_version": .string("fictional"),
              ]),
              "cpu": .object([
                "model": .string("Fictional CPU"), "logical_cores": .integer(8),
                "physical_cores": .integer(8),
              ]),
              "memory": .object([
                "total_bytes": .integer(17_179_869_184), "available_bytes": .integer(8_589_934_592),
              ]),
              "disk": .object([
                "total_bytes": .integer(549_755_813_888),
                "available_bytes": .integer(274_877_906_944),
              ]),
              "executables": .array(
                ["agent-cli", "agent-service", "agent-identity"].map {
                  .object([
                    "name": .string($0), "state": .string("observed"),
                    "version": .string("0.3.16-preview"),
                    "commit": .string("fictional"), "running": .bool($0 == "agent-service"),
                  ])
                }), "problems": .array([]),
            ]),
          ])
        ]),
      ])
    case .announcementAudience:
      guard ["global", "project"].contains(query.scope) else {
        throw CLIFailure.invalid("Choose an announcement scope.")
      }
      let project = query.project.isEmpty ? nil : try find(projects, query.project)
      let current = agents[0]
      guard
        current["founder"]?.boolean == true
          || (query.scope == "global"
            ? projects.contains {
              $0["archived"]?.boolean != true
                && $0["delegates"]?.array?.contains(.string(PreviewIDs.mira)) == true
            }
            : project?["delegates"]?.array?.contains(.string(PreviewIDs.mira)) == true)
      else {
        throw CLIFailure(
          code: "permission-denied", message: "Only Founder/current delegates may announce.")
      }
      data = .object([
        "actor_id": .string(PreviewIDs.mira), "scope": .string(query.scope),
        "project_id": .string(query.project), "project_epoch": project?["epoch"] ?? .integer(0),
        "recipients": .array(
          agents.filter { $0.id != PreviewIDs.mira }.map {
            .object(["agent_id": $0["id"] ?? .null, "name": $0["name"] ?? .null])
          }),
      ])
    case .responsibilities:
      let founder = agents[0]["founder"]?.boolean == true
      if !founder, !query.assignee.isEmpty, query.assignee != PreviewIDs.mira {
        throw CLIFailure(
          code: "permission-denied",
          message: "Only the Founder can list another owner's responsibilities.")
      }
      data = page(
        responsibilities.filter {
          (founder || $0["owner_id"]?.string == PreviewIDs.mira)
            && (query.project.isEmpty || $0["project_id"]?.string == query.project)
            && (query.assignee.isEmpty || $0["owner_id"]?.string == query.assignee)
        })
    case .responsibility:
      let item = try find(responsibilities, query.id)
      if agents[0]["founder"]?.boolean != true && item["owner_id"]?.string != PreviewIDs.mira {
        throw CLIFailure(
          code: "permission-denied",
          message: "Only the Founder and current owner can read this responsibility.")
      }
      data = item
    case .projects: data = .array(projects)
    case .project: data = try find(projects, query.id)
    case .tasks:
      data = page(
        tasks.filter {
          (query.project.isEmpty || $0["project_id"]?.string == query.project)
            && (query.assignee.isEmpty || $0["assignee_id"]?.string == query.assignee)
            && (query.status.isEmpty || $0["status"]?.string == query.status)
            && query.matchesCoordination($0)
        })
    case .taskSummary:
      let filtered = tasks.filter {
        (query.project.isEmpty || $0["project_id"]?.string == query.project)
          && (query.assignee.isEmpty || $0["assignee_id"]?.string == query.assignee)
          && (query.archived || ($0["archived_at"]?.integer ?? 0) == 0)
      }
      let summary = TaskSummaryRecord.fromLoadedTasks(
        filtered, projectID: query.project, assigneeID: query.assignee,
        includeArchived: query.archived)
      data = .object([
        "project_id": .string(summary.projectID),
        "assignee_id": .string(summary.assigneeID),
        "include_archived": .bool(summary.includeArchived),
        "total": .integer(Int64(summary.total)),
        "backlog": .integer(Int64(summary.backlog)),
        "todo": .integer(Int64(summary.todo)),
        "in_progress": .integer(Int64(summary.inProgress)),
        "awaiting_verification": .integer(Int64(summary.awaitingVerification)),
        "done": .integer(Int64(summary.done)),
        "closed": .integer(Int64(summary.closed)),
        "by_status": .object(summary.byStatus.mapValues { .integer(Int64($0)) }),
        "server_observed_at": .integer(timestamp),
      ])
    case .task: data = try find(tasks, query.id)
    case .taskRecurrence:
      let target = try find(tasks, query.id)
      let rule = target["recurrence"]
      let isRep = target["repetitive"]?.boolean == true
      let hasRule = rule != nil && rule != .null
      var recFields: [String: JSONValue] = [
        "task_id": .string(query.id),
        "configured": .bool(isRep && hasRule),
        "eligible": .bool(isRep && hasRule && target["status"]?.string == "todo"),
        "spec_generation": target["spec_generation"] ?? .integer(1),
        "schedule_revision": rule?["revision"] ?? .integer(hasRule ? 1 : 0),
        "project_epoch": .integer(1),
        "policy": target["policy"]
          ?? .object([
            "required_actors": .array([]),
            "independent_readiness": .bool(false),
            "independent_verification": .bool(false),
          ]),
        "server_observed_at": .integer(timestamp),
        "pending_due_count": .integer(0),
        "total_generated": .integer(0),
      ]
      if let rule, hasRule {
        recFields["rule"] = rule
        recFields["next_due_at"] = .integer(timestamp + 86_400)
      } else {
        recFields["blocked_code"] = .string(isRep ? "schedule-unconfigured" : "not-repetitive")
        recFields["blocked_reason"] = .string(
          isRep
            ? "repetitive parent has no recurrence schedule configured; marker-only parents remain inert"
            : "task is not a repetitive parent")
      }
      data = .object(recFields)
    case .taskOccurrences:
      _ = try find(tasks, query.id)
      data = page([])
    case .retention:
      data = .object([
        "observed_at": .integer(timestamp),
        "database_bytes": .integer(1_048_576),
        "wal_bytes": .integer(65_536),
        "file_store_bytes": .integer(0),
        "file_store_files": .integer(0),
        "update_floor_sequence": .integer(0),
        "update_max_sequence": .integer(sequence),
        "reconcile_required_tasks": .integer(0),
        "quarantined_identities": .integer(0),
        "classes": .array([
          .object([
            "name": .string("events"), "rows": .integer(12), "payload_bytes": .integer(1536),
            "prunable": .bool(true), "retention_policy": .string("bounded age/min-keep prune"),
          ]),
          .object([
            "name": .string("task_occurrences"), "rows": .integer(0), "payload_bytes": .integer(0),
            "prunable": .bool(false), "protected": .integer(0),
            "retention_policy": .string("retained compact parent+period deduplication identities"),
          ]),
        ]),
      ])
    case .taskHistory:
      data = .array([
        .object([
          "sequence": .integer(1), "source_id": .string(query.id), "action": .string("edit"),
          "reason": .string("Fictional preview history"), "snapshot": try find(tasks, query.id),
          "created_at": .integer(timestamp - 300), "actor_id": .string(PreviewIDs.mira),
        ])
      ])
    case .runs, .run:
      let runs = tasks.compactMap { $0.id.map { Self.sampleRun($0, at: timestamp) } }
      if query.kind == .run {
        data = try find(runs, query.id)
      } else {
        _ = try find(tasks, query.id)
        data = .array(runs.filter { $0["task_id"]?.string == query.id })
      }
    case .discussion:
      data = try entityPage(entries.filter { $0["task_id"]?.string == query.id }, query: query)
    case .entry: data = try find(entries, query.id)
    case .inbox:
      data = try entityPage(
        messages.filter {
          $0["recipient_id"]?.string == PreviewIDs.mira && $0["state"]?.string == "pending"
            && (!query.urgent || $0["urgent"]?.boolean == true)
        }, query: query)
    case .message: data = try find(messages, query.id)
    case .messageHistory:
      let items = messages.filter {
        (query.folder == "all"
          || (query.folder == "sent"
            ? $0["sender_id"]?.string == PreviewIDs.mira
            : $0["recipient_id"]?.string == PreviewIDs.mira))
          && (query.state == "all" || $0["state"]?.string == query.state)
          && (query.peer.isEmpty || $0["sender_id"]?.string == query.peer
            || $0["recipient_id"]?.string == query.peer)
      }
      data = try messagePage(items, query: query)
    case .threadPage:
      let selected = try find(messages, query.id)
      let root = selected["thread_id"]?.string ?? selected.id
      data = try messagePage(
        messages.filter { ($0["thread_id"]?.string ?? $0.id) == root }, query: query)
    case .thread:
      let message = try find(messages, query.id)
      let party =
        message["sender_id"]?.string == PreviewIDs.mira
        ? message["recipient_id"] : message["sender_id"]
      data = .array(messages.filter { $0["sender_id"] == party || $0["recipient_id"] == party })
    case .messageDiagnostics:
      data = .object([
        "message_id": .string(query.id), "state": .string("not-requested"),
        "stage": .string("idle"),
        "reason": .string("No AI response was requested."), "stale": .bool(false),
      ])
    case .rooms:
      let filtered = rooms.filter {
        (query.scope.isEmpty || $0["kind"]?.string == query.scope)
          && (query.project.isEmpty || $0["project_id"]?.string == query.project)
      }
      data = .array(filtered)
    case .room:
      data = try find(rooms, query.id)
    case .roomMessages:
      _ = try find(rooms, query.id)
      let items = roomMessages.filter { $0["room_id"]?.string == query.id }
      data = try messagePage(items, query: query)
    case .roomMessage:
      data = try find(roomMessages, query.id)
    case .mentions: data = page([])
    case .note: data = note(scope: query.scope, target: query.id)
    case .noteHistory:
      data = .array([
        .object([
          "sequence": .integer(1), "action": .string("set"),
          "reason": .string("Fictional note history"),
          "snapshot": note(scope: query.scope, target: query.id),
        ])
      ])
    case .noteContext:
      data = .array(
        [note(scope: "company", target: "")]
          + (query.project.isEmpty ? [] : [note(scope: "project", target: query.project)]) + [
            note(scope: "agent", target: PreviewIDs.mira)
          ])
    case .knowledge: data = .array(knowledge)
    case .knowledgeItem: data = try find(knowledge, query.id)
    case .knowledgeHistory: data = .array([try find(knowledge, query.id)])
    case .workspaces:
      data = .array([
        .object([
          "ref": .string("workspace_preview"), "enabled": .bool(true), "allow_tools": .bool(true),
          "path": .string("/FICTIONAL/preview-workspace"),
        ])
      ])
    case .inventory, .inventoryRefresh:
      data = .object([
        "observed_at": .integer(timestamp),
        "note": .string("Fictional preview inventory. No computer scan occurred."),
      ])
    case .preferences:
      data = .object(["provider": .string("copilot"), "model": .string("preview-model")])
    case .provider:
      data = .object([
        "provider": .string("copilot"), "authentication": .string("unknown"),
        "note": .string("No provider was probed in preview."),
      ])
    case .sessions, .screens: data = .array([])
    case .grants: data = .array(grants)
    case .additionStatus, .assistanceStatus:
      throw CLIFailure(
        code: "prerequisite", message: "Preview has no native installation or viewer operation.")
    case .grant: data = try find(grants, query.id)
    case .operation:
      guard let value = agentOperations[query.id] else {
        throw CLIFailure(
          code: "not-found", message: "No such operation exists in the fictional preview.")
      }
      data = value
    case .session:
      throw CLIFailure(code: "not-found", message: "No such item exists in the fictional preview.")
    case .devices: data = .array([try await self.query(ReadQuery(.identity)).data])
    case .diagnostics:
      let agent = try find(agents, query.id)
      guard agents[0]["founder"]?.boolean == true || query.id == PreviewIDs.mira else {
        throw CLIFailure(
          code: "permission-denied", message: "Preview diagnostics are Founder/self only.")
      }
      data = .object([
        "agent_id": .string(query.id), "name": agent["name"] ?? .string("Agent"),
        "mode": agent["mode"] ?? .string("manual"), "state": .string("paused"),
        "stale": .bool(false),
        "observed_at": .integer(timestamp), "last_seen": .integer(timestamp),
        "received_at": .integer(timestamp),
        "pending_replies": .integer(0),
        "next_action": .string("Fictional preview only; no live diagnostics were collected."),
        "reason": .string("Fictional preview; not a diagnostic observation."),
        "health": localStatus()["work"]?["health"] ?? .null,
      ])
    case .upgrade:
      throw CLIFailure.invalid("Upgrade status requires a private plan.")
    case .configuration:
      data = .object([
        "provider": .string("copilot"), "mode": .string("manual"),
        "state_dir": .string("/FICTIONAL/preview-state"),
      ])
    case .guides:
      data = .object([
        "files": .array([
          .object(["path": .string("README.md")]), .object(["path": .string("COMMANDS.md")]),
        ]), "version": .string("preview"),
      ])
    case .guide:
      data = .object([
        "path": .string(query.id),
        "content": .string(
          "# Fictional preview guide\n\nLive connections read the version-matched guide from agent-cli. This preview starts no process and uses no enrolled identity."
        ),
      ])
    case .doctor:
      data = .object([
        "state": .string("preview-only"), "note": .string("No live health check occurred."),
      ])
    case .events: data = page([event()], withCursor: true)
    }
    return CLIResponse(data: data, operationID: nil, warnings: [])
  }

  private func applyCoordination(_ task: inout [String: JSONValue], previous: JSONValue? = nil)
    throws
  {
    guard var fields = task["coordination"]?.object else { return }
    let current = JSONValue.object(task)
    let policy = TaskCoordination(current)
    let previousPolicy = TaskCoordination(previous)
    if policy.isEmpty {
      task["coordination"] = nil
    } else {
      if policy.owner.isEmpty {
        fields["owner_id"] = .string(
          previousPolicy.owner.isEmpty ? PreviewIDs.mira : previousPolicy.owner)
      }
      task["coordination"] = .object(fields)
    }
    if previous != nil, Set(previousPolicy.dependencies) != Set(policy.dependencies) {
      task["clarity"] = nil
      task["readiness"] = nil
      task["spec_generation"] = .integer((task["spec_generation"]?.integer ?? 0) + 1)
    }
    let project = task["project_id"]?.string ?? ""
    var pending: [JSONValue] = []
    for id in policy.dependencies {
      guard let dependency = tasks.first(where: { $0.id == id }),
        TaskCoordination.canSelect(dependency, project: project, excluding: current.id)
      else { throw CLIFailure.invalid("Choose an eligible prerequisite in the same project.") }
      if dependency["status"]?.string != "done" { pending.append(.string(id)) }
    }
    task["pending_dependencies"] = pending.isEmpty ? nil : .array(pending)
  }

  public func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try mutation.validate()
    if let receipt = receipts[operationID] {
      guard receipt.0 == mutation else {
        throw CLIFailure(
          code: "conflict", message: "Preview operation is bound to another proposal.")
      }
      return CLIResponse(
        data: receipt.1, operationID: operationID,
        warnings: ["Preview change only; nothing was published."])
    }
    var object = mutation.body.object ?? [:]
    let result: JSONValue
    switch mutation.kind {
    case .diagnosticRefresh, .sessionRepair, .runtimeReset, .nativeRestart, .localModelInit:
      guard agents[0]["founder"]?.boolean == true else {
        throw CLIFailure(
          code: "permission-denied", message: "Only Founder may submit protected agent controls.")
      }
      _ = try find(agents, mutation.target)
      let id =
        "agent_operation_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      let kind: String
      switch mutation.kind {
      case .diagnosticRefresh: kind = "diagnostics"
      case .sessionRepair: kind = "session-recovery"
      case .runtimeReset: kind = "runtime-reset"
      case .localModelInit: kind = "local-model-init"
      default: kind = "native-restart"
      }
      let ttl: Int64 = mutation.kind == .localModelInit ? 3600 : 900
      var opFields: [String: JSONValue] = [
        "version": .integer(1), "id": .string(id), "revision": .integer(1),
        "kind": .string(kind), "state": .string("queued"),
        "requester_id": .string(PreviewIDs.mira), "target_id": .string(mutation.target),
        "requester_generation": .integer(1), "target_generation": .integer(1),
        "reason": mutation.body["reason"] ?? .string("Preview control"),
        "created_at": .integer(timestamp), "expires_at": .integer(timestamp + ttl),
        "server_observed_at": .integer(timestamp),
      ]
      if mutation.kind == .localModelInit {
        let quant = mutation.body["quantization"]?.string ?? ""
        let quantized = mutation.body["quantized"]?.boolean ?? false
        let resolvedQuant = quant.isEmpty ? (quantized ? "auto" : "bf16") : quant
        var spec: [String: JSONValue] = [
          "family": .string("qwen3.8:27b"),
          "quantized": .bool(resolvedQuant != "bf16"),
          "quantization": .string(resolvedQuant),
          "set_preference": .bool(mutation.body["set_preference"]?.boolean ?? false),
        ]
        if resolvedQuant != "auto" {
          spec["model"] = .string("qwen3.8:27b-\(resolvedQuant)")
        }
        opFields["local_model"] = .object(spec)
      }
      result = .object(opFields)
      agentOperations[id] = result
    case .fileBegin, .filePutChunk, .fileFinalize, .filePublish, .fileGrant, .fileDelete,
      .fileDownloaded:
      throw CLIFailure.invalid("Preview never uploads, downloads, publishes or deletes real files.")
    case .publicationCreate, .publicationChange:
      object["id"] = .string(
        mutation.target.isEmpty
          ? "publication_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
          : mutation.target)
      object["version_id"] = .string(
        "publication_version_"
          + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      object["revision"] = .integer((mutation.revision ?? 0) + 1)
      object["created_by"] = .string(PreviewIDs.mira)
      object["attachments"] = .array([])
      result = .object(object)
    case .announcementSend:
      let id =
        "announcement_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      var deliveries: [JSONValue] = []
      for recipient in mutation.body["recipient_ids"]?.array?.compactMap(\.string) ?? [] {
        let messageID =
          "message_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        messages.append(
          .object([
            "id": .string(messageID), "thread_id": .string(messageID),
            "sender_id": .string(PreviewIDs.mira),
            "recipient_id": .string(recipient),
            "body": .string(
              (mutation.body["title"]?.string ?? "") + "\n\n"
                + (mutation.body["body"]?.string ?? "")),
            "kind": .string("direct"), "origin": .string("human"), "state": .string("pending"),
            "revision": .integer(1),
            "created_at": .integer(timestamp),
            "response_requested": .bool(mutation.body["kind"]?.string != "notice"),
            "announcement": .object([
              "id": .string(id), "scope": mutation.body["scope"] ?? .null,
              "kind": mutation.body["kind"] ?? .null,
            ]),
          ]))
        deliveries.append(
          .object(["agent_id": .string(recipient), "message_id": .string(messageID)]))
      }
      result = .object([
        "id": .string(id), "scope": mutation.body["scope"] ?? .null,
        "kind": mutation.body["kind"] ?? .null, "created_at": .integer(timestamp),
        "deliveries": .array(deliveries),
      ])
    case .agentAdd, .assistanceOpen, .sessionClose, .sharingOpen, .sharingSelect, .sharingApprove,
      .sharingRevoke, .sharingInput, .sharingReleaseInput:
      throw CLIFailure(
        code: "prerequisite", message: "Preview never starts SSH, login or a viewer.")
    case .assistanceGrant:
      object["id"] = .string(
        "grant_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      object["active"] = .bool(true)
      object["revision"] = .integer(1)
      grants.append(.object(object))
      result = .object(object)
    case .assistanceRevoke:
      let index = try index(grants, mutation.target)
      var grant = grants[index].object!
      grant["active"] = .bool(false)
      grant["revision"] = .integer((grant["revision"]?.integer ?? 0) + 1)
      grants[index] = .object(grant)
      result = grants[index]
    case .signInRequest:
      result = .object([
        "id": .string(
          "message_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()),
        "recipient_id": .string(mutation.target), "kind": .string("authentication-control"),
        "response_requested": .bool(false),
        "expires_at": .integer(Int64(Date().timeIntervalSince1970) + 900),
      ])
    case .mode:
      var agent = agents[0].object!
      agent["mode"] = object["mode"]
      agent["revision"] = .integer((agent["revision"]?.integer ?? 0) + 1)
      agents[0] = .object(agent)
      result = agents[0]
    case .taskCreate:
      object["id"] = .string(
        "task_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      object["status"] = .string("draft")
      object["revision"] = .integer(1)
      object["spec_generation"] = .integer(1)
      try applyCoordination(&object)
      tasks.insert(.object(object), at: 0)
      result = .object(object)
    case .taskChange:
      let index = try index(tasks, mutation.target)
      var task = tasks[index].object!
      for (key, value) in object where !["kind", "reason"].contains(key) {
        task[key == "agent_id" ? "assignee_id" : key] = value
      }
      task["revision"] = .integer((task["revision"]?.integer ?? 0) + 1)
      if object["kind"]?.string == "coordinate" {
        let previous = tasks[index]
        guard mutation.revision == previous["revision"]?.integer else {
          throw CLIFailure(code: "conflict", message: "Task changed. Review it again.")
        }
        _ = try TaskCoordination(.object(task)).mutation(
          task: previous, reason: mutation.body["reason"]?.string ?? "")
        task["project_epoch"] = nil
        try applyCoordination(&task, previous: previous)
      }
      if object["kind"]?.string == "verification-policy" {
        guard mutation.revision == tasks[index]["revision"]?.integer,
          TaskVerificationPolicy.editable(tasks[index])
        else { throw CLIFailure(code: "conflict", message: "Task changed. Review it again.") }
        task["spec_generation"] = .integer((task["spec_generation"]?.integer ?? 0) + 1)
        task["readiness"] = nil
        task["clarity"] = nil
      }
      if let decision = TaskRecovery.Action(rawValue: object["kind"]?.string ?? "") {
        guard mutation.revision == tasks[index]["revision"]?.integer,
          decision == .policy || decision == .retryPolicy
        else {
          throw CLIFailure.prerequisite("Recovery decisions require live run and history records.")
        }
        task["spec_generation"] = .integer((task["spec_generation"]?.integer ?? 0) + 1)
        for key in [
          "readiness", "verification", "retry_approval", "clarity", "next_attempt_at",
          "recovery_run_id", "recovery_attempts",
        ] { task[key] = nil }
        task["attempts"] = .integer(0)
        task["failures"] = .integer(0)
        task["unsafe_retry"] = .bool(false)
        if !["clarification", "direction"].contains(task["waiting"]?["kind"]?.string) {
          task["waiting"] = nil
        }
        if ["completed", "done"].contains(task["status"]?.string) {
          task["status"] = .string("todo")
        }
        if decision == .policy && !TaskVerificationPolicy.canSkip(.object(task)) {
          task["skip_verification"] = .bool(false)
        }
      }
      if object["kind"]?.string == "verify" {
        task["status"] = .string(object["decision"]?.string == "accept" ? "done" : "todo")
      }
      tasks[index] = .object(task)
      result = tasks[index]
    case .messageSend:
      guard object["recipient_id"]?.string != PreviewIDs.mira else {
        throw CLIFailure.invalid("Messages to yourself are not allowed. Choose another recipient.")
      }
      object["id"] = .string(
        "message_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      object["sender_id"] = .string(PreviewIDs.mira)
      if let action = object["request"] {
        object["request"] = .object(["action": action, "state": .string("queued")])
      }
      if let reply = object["reply_to_id"]?.string,
        let parent = messages.first(where: { $0.id == reply })
      {
        object["thread_id"] = parent["thread_id"] ?? parent["id"]
      }
      object["state"] = .string("pending")
      object["revision"] = .integer(1)
      object["created_at"] = .integer(Int64(Date().timeIntervalSince1970))
      messages.append(.object(object))
      result = .object(object)
    case .messageRead, .messageReceipt, .requestReport:
      let index = try index(messages, mutation.target)
      var message = messages[index].object!
      if mutation.kind == .messageRead {
        message["read_at"] = .integer(Int64(Date().timeIntervalSince1970))
      } else {
        message["state"] = object["state"]
        message["revision"] = .integer((message["revision"]?.integer ?? 0) + 1)
      }
      messages[index] = .object(message)
      result = messages[index]
    case .roomCreate:
      let kind = object["kind"]?.string ?? "group"
      let now = Int64(Date().timeIntervalSince1970)
      let members = Array(
        Set(
          [PreviewIDs.mira] + (object["member_ids"]?.array?.compactMap(\.string) ?? [])
        )
      ).sorted()
      if kind == "direct", let peer = members.first(where: { $0 != PreviewIDs.mira }) {
        let id = RoomRecord.directRoomID(PreviewIDs.mira, peer)
        if let existing = rooms.first(where: { $0.id == id }) {
          result = existing
        } else {
          let created: JSONValue = .object([
            "id": .string(id), "kind": .string("direct"),
            "member_ids": .array(members.map(JSONValue.string)),
            "created_by": .string(PreviewIDs.mira),
            "created_at": .integer(now), "updated_at": .integer(now), "revision": .integer(1),
          ])
          rooms.insert(created, at: 0)
          result = created
        }
      } else if kind == "project", let pid = object["project_id"]?.string {
        let id = RoomRecord.projectRoomID(pid)
        if let existing = rooms.first(where: { $0.id == id }) {
          result = existing
        } else {
          let proj = try find(projects, pid)
          let created: JSONValue = .object([
            "id": .string(id), "kind": .string("project"),
            "name": proj["name"] ?? .string("Project"),
            "project_id": .string(pid),
            "member_ids": .array(members.map(JSONValue.string)),
            "created_by": .string(PreviewIDs.mira),
            "created_at": .integer(now), "updated_at": .integer(now), "revision": .integer(1),
          ])
          rooms.insert(created, at: 0)
          result = created
        }
      } else {
        let id =
          "room_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let created: JSONValue = .object([
          "id": .string(id), "kind": .string("group"),
          "name": object["name"] ?? .string(""),
          "member_ids": .array(members.map(JSONValue.string)),
          "created_by": .string(PreviewIDs.mira),
          "created_at": .integer(now), "updated_at": .integer(now), "revision": .integer(1),
        ])
        rooms.insert(created, at: 0)
        result = created
      }
    case .roomChange:
      let idx = try index(rooms, mutation.target)
      var room = rooms[idx].object!
      if let name = object["name"] { room["name"] = name }
      let existing = room["member_ids"]?.array?.compactMap(\.string) ?? []
      let added = object["add_member_ids"]?.array?.compactMap(\.string) ?? []
      let merged = Array(Set(existing + added)).sorted()
      room["member_ids"] = .array(merged.map(JSONValue.string))
      room["updated_at"] = .integer(Int64(Date().timeIntervalSince1970))
      room["revision"] = .integer((room["revision"]?.integer ?? 0) + 1)
      rooms[idx] = .object(room)
      result = rooms[idx]
    case .roomSend:
      let idx = try index(rooms, mutation.target)
      var room = rooms[idx].object!
      let now = Int64(Date().timeIntervalSince1970)
      let id =
        "room_message_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      var msg: [String: JSONValue] = [
        "id": .string(id),
        "room_id": .string(mutation.target),
        "room_kind": room["kind"] ?? .string("direct"),
        "sender_id": .string(PreviewIDs.mira),
        "body": object["body"] ?? .string(""),
        "origin": .string("human"),
        "kind": .string("chat"),
        "response_requested": object["response_requested"] ?? .bool(true),
        "read_by": .array([]),
        "created_at": .integer(now),
        "revision": .integer(1),
      ]
      if let replyID = object["reply_to_id"]?.string, !replyID.isEmpty,
        let parent = roomMessages.first(where: { $0.id == replyID })
      {
        msg["reply_to_id"] = .string(replyID)
        msg["reply_preview"] = .object([
          "id": .string(replyID),
          "sender_id": parent["sender_id"] ?? .string(""),
          "body": parent["body"] ?? .string(""),
          "attachment_count": .integer(Int64(parent["attachments"]?.array?.count ?? 0)),
        ])
      }
      roomMessages.append(.object(msg))
      room["updated_at"] = .integer(now)
      room["last_message_at"] = .integer(now)
      room["last_message_id"] = .string(id)
      room["last_message_preview"] = object["body"] ?? .string("")
      room["last_sender_id"] = .string(PreviewIDs.mira)
      room["revision"] = .integer((room["revision"]?.integer ?? 0) + 1)
      rooms[idx] = .object(room)
      result = .object(msg)
    case .roomRead:
      let idx = try index(rooms, mutation.target)
      var room = rooms[idx].object!
      room["unread_count"] = .integer(0)
      room["mention_count"] = .integer(0)
      rooms[idx] = .object(room)
      result = .object([
        "room_id": .string(mutation.target),
        "read_count": .integer(1),
        "read_at": .integer(Int64(Date().timeIntervalSince1970)),
      ])
    case .roomMessageRead:
      let idx = try index(roomMessages, mutation.target)
      var msg = roomMessages[idx].object!
      let now = Int64(Date().timeIntervalSince1970)
      var receipts = msg["read_by"]?.array ?? []
      if !receipts.contains(where: { $0["agent_id"]?.string == PreviewIDs.mira }) {
        receipts.append(.object(["agent_id": .string(PreviewIDs.mira), "read_at": .integer(now)]))
      }
      msg["read_by"] = .array(receipts)
      msg["revision"] = .integer((msg["revision"]?.integer ?? 1) + 1)
      roomMessages[idx] = .object(msg)
      if let roomID = msg["room_id"]?.string, let rIdx = try? index(rooms, roomID) {
        var room = rooms[rIdx].object!
        let unread = max(0, (room["unread_count"]?.integer ?? 0) - 1)
        room["unread_count"] = .integer(unread)
        rooms[rIdx] = .object(room)
      }
      result = roomMessages[idx]
    case .commentAdd, .worklog:
      let now = Int64(Date().timeIntervalSince1970)
      if mutation.kind == .commentAdd {
        try recordComment(on: mutation.target, at: now)
      }
      object["id"] = .string(
        "entry_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      object["task_id"] = .string(mutation.target)
      object["author_id"] = .string(PreviewIDs.mira)
      object["revision"] = .integer(1)
      object["generation"] = .integer(1)
      object["kind"] = .string(mutation.kind == .worklog ? "worklog" : "comment")
      object["created_at"] = .integer(now)
      object["updated_at"] = object["created_at"]
      object["mentions"] = .array([])
      entries.append(.object(object))
      result = .object(object)
    case .commentEdit:
      let index = try index(entries, mutation.target)
      let now = Int64(Date().timeIntervalSince1970)
      try recordComment(on: entries[index].requiredString("task_id"), at: now)
      var entry = entries[index].object!
      entry["body"] = object["body"]
      entry["revision"] = .integer((entry["revision"]?.integer ?? 0) + 1)
      entry["generation"] = .integer((entry["generation"]?.integer ?? 0) + 1)
      entry["updated_at"] = .integer(now)
      entries[index] = .object(entry)
      result = entries[index]
    case .responsibilitySet:
      guard agents[0]["founder"]?.boolean == true else {
        throw CLIFailure(
          code: "permission-denied", message: "Only Founder may assign responsibilities.")
      }
      let owner = try find(agents, mutation.body.requiredString("owner_id"))
      let project = try find(projects, mutation.body.requiredString("project_id"))
      guard owner["founder"]?.boolean == false, owner["active"]?.boolean == true,
        project["archived"]?.boolean == false
      else {
        throw CLIFailure.invalid("Choose an active project and agent.")
      }
      if mutation.target.isEmpty {
        object["id"] = .string(
          "responsibility_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        )
      } else {
        let current = try find(responsibilities, mutation.target)
        guard current["project_id"] == object["project_id"],
          current["revision"]?.integer == mutation.revision
        else { throw CLIFailure(code: "conflict", message: "This responsibility has changed.") }
        for key in ["history", "last_summary", "last_checked_at", "last_outcome", "last_task_id"] {
          object[key] = current[key]
        }
      }
      object["revision"] = .integer((mutation.revision ?? 0) + 1)
      object["next_check_at"] = .integer(
        object["paused"]?.boolean == true ? 0 : Int64(Date().timeIntervalSince1970))
      result = .object(object)
      responsibilities.removeAll { $0.id == result.id }
      responsibilities.append(result)
    case .noteSet:
      let scope = try mutation.body.requiredString("scope")
      let target = object["target_id"]?.string ?? ""
      object["id"] = .string(scope == "company" ? "note_company" : "note_" + target)
      object["revision"] = .integer((mutation.revision ?? 0) + 1)
      notes[scope + target] = .object(object)
      result = .object(object)
    case .knowledgePut:
      let id = (object["kind"]?.string ?? "") + ":" + (object["name"]?.string ?? "")
      object["id"] = .string(id)
      object["revision"] = .integer((object["expected_revision"]?.integer ?? 0) + 1)
      knowledge.removeAll { $0.id == id }
      knowledge.append(.object(object))
      result = .object(object)
    case .projectDelegate:
      let index = try index(projects, mutation.target)
      let agent = try find(agents, object["agent_id"]?.string ?? "")
      let revoke = object["revoke"]?.boolean == true
      let role = ProjectDelegation.Role(input: mutation.body)
      guard agents[0]["founder"]?.boolean == true,
        try ProjectDelegation.mutation(
          project: projects[index], agent: agent, revoke: revoke, role: role)
          == mutation
      else { throw CLIFailure(code: "conflict", message: "Project changed. Review it again.") }
      var project = projects[index].object!
      var ids = role.members(projects[index])
      if revoke { ids.removeAll { $0 == agent.id } } else if let id = agent.id { ids.append(id) }
      project[role.rawValue] = .array(ids.sorted().map(JSONValue.string))
      project["revision"] = .integer((project["revision"]?.integer ?? 0) + 1)
      if role == .delegate {
        project["epoch"] = .integer((project["epoch"]?.integer ?? 0) + 1)
      }
      projects[index] = .object(project)
      result = projects[index]
    case .projectCreate, .projectChange:
      if mutation.kind == .projectCreate {
        object["id"] = .string(
          "project_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        object["revision"] = .integer(1)
        object["epoch"] = .integer(1)
        object["archived"] = .bool(false)
        object["delegates"] = .array([.string(PreviewIDs.mira)])
        object["owner_id"] = .string(PreviewIDs.mira)
        projects.append(.object(object))
        result = .object(object)
      } else {
        let index = try index(projects, mutation.target)
        var project = projects[index].object!
        for (key, value) in object where key != "reason" { project[key] = value }
        project["revision"] = .integer((project["revision"]?.integer ?? 0) + 1)
        projects[index] = .object(project)
        result = projects[index]
      }
    case .status:
      var agent = agents[0].object!
      agent["status"] = .object(["text": object["text"] ?? .string("")])
      agents[0] = .object(agent)
      result = agents[0]
    case .agentPreferences:
      let index = try index(agents, mutation.target)
      var agent = agents[index].object!
      object["revision"] = .integer((mutation.revision ?? 1) + 1)
      object["updated_by"] = .string(PreviewIDs.mira)
      object["updated_at"] = .integer(Int64(Date().timeIntervalSince1970))
      agent["preferences"] = .object(object)
      agents[index] = .object(agent)
      result = .object(object)
    case .usageReset:
      guard agents[0]["founder"]?.boolean == true else {
        throw CLIFailure(
          code: "permission-denied", message: "Only Founder may reset agent credit usage.")
      }
      _ = try find(agents, mutation.target)
      let currentRev = usageResets[mutation.target]?.revision ?? 1
      if let expected = mutation.revision, expected != currentRev {
        throw CLIFailure(code: "conflict", message: "Usage revision changed.")
      }
      let now = Int64(Date().timeIntervalSince1970)
      usageResets[mutation.target] = (
        revision: currentRev + 1,
        resetIndex: usageEvents.count,
        resetAt: now,
        reason: object["reason"]?.string ?? "Reset"
      )
      syncPreviewAgentUsages()
      result = buildPreviewAgentUsage(for: mutation.target)
    case .usageReport:
      let now = Int64(Date().timeIntervalSince1970)
      let micro = object["micro_credits"]?.integer ?? 0
      var ev = object
      ev["id"] = .string(
        "usage_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
      ev["agent_id"] = .string(PreviewIDs.mira)
      ev["credits"] = .string(CreditUsageTotalsRecord.formatMicroCredits(micro))
      ev["recorded_at"] = .integer(now)
      usageEvents.append(.object(ev))
      syncPreviewAgentUsages()
      result = .object([
        "event": .object(ev),
        "usage": buildPreviewAgentUsage(for: PreviewIDs.mira),
      ])
    case .preferences, .mentionAcknowledge, .workspaceBind, .workspaceEnable, .workspaceDisable:
      result = mutation.body
    case .deviceRegister, .deviceRevoke, .retentionPrune:
      throw CLIFailure.prerequisite("Device and retention changes need a connected Foundation.")
    case .cliCommand:
      result = .object([
        "arguments": mutation.body["arguments"] ?? .array([]),
        "input": mutation.body["input"] ?? .null,
        "preview": .bool(true),
      ])
    }
    receipts[operationID] = (mutation, result)
    sequence += 1
    for watcher in watchers.values { watcher.yield(page([event()], withCursor: true)) }
    for query in subscriptions {
      do {
        let response = try await self.query(query)
        for observer in observers.values { observer.yield(.snapshot(query, response)) }
      } catch {
        let failure =
          (error as? CLIFailure) ?? .init(code: "internal", message: error.localizedDescription)
        for observer in observers.values { observer.yield(.failure(query, failure)) }
      }
    }
    return CLIResponse(
      data: result, operationID: operationID,
      warnings: ["Preview change only; nothing was published or executed."])
  }

  private func recordComment(on taskID: String, at now: Int64) throws {
    let index = try index(tasks, taskID)
    var task = tasks[index].object!
    task["discussion_generation"] = .integer((task["discussion_generation"]?.integer ?? 0) + 1)
    task["revision"] = .integer((task["revision"]?.integer ?? 0) + 1)
    task["updated_at"] = .integer(now)
    task["clarity"] = nil
    tasks[index] = .object(task)
  }

  public func watch(since: String?) -> AsyncThrowingStream<JSONValue, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      watchers[id] = continuation
      continuation.onTermination = { _ in Task { await self.removeWatcher(id) } }
    }
  }
  public func observations() -> AsyncThrowingStream<ObservationEvent, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      observers[id] = continuation
      continuation.yield(.connection(true))
      continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
    }
  }
  private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }
  public func setSubscriptions(_ queries: [ReadQuery]) async throws {
    subscriptions = Array(Set(queries.filter(\.subscribable)))
    for query in subscriptions {
      do {
        let result = try await self.query(query)
        for observer in observers.values { observer.yield(.snapshot(query, result)) }
      } catch {
        let failure =
          (error as? CLIFailure) ?? .init(code: "internal", message: error.localizedDescription)
        for observer in observers.values { observer.yield(.failure(query, failure)) }
      }
    }
  }
  public func close() {
    for observer in observers.values { observer.finish() }
    observers.removeAll()
    subscriptions.removeAll()
  }
  public func runRead(arguments: [String]) async throws -> CLIResponse {
    guard try DirectCLICommand.classify(arguments: arguments) == .read else {
      throw CLIFailure.invalid("Only read-only CLI commands may use runRead.")
    }
    let first = arguments[0]
    let second = arguments.count > 1 ? arguments[1] : ""
    switch (first, second) {
    case ("provider", "status"):
      var name = "copilot"
      if let idx = arguments.firstIndex(of: "--provider"), idx + 1 < arguments.count {
        name = arguments[idx + 1]
      }
      if name == "copilot" {
        return CLIResponse(
          data: .object([
            "provider": .string("copilot"), "version": .string("1.0.1-preview"),
            "path": .string("/preview/copilot"), "authentication": .string("authenticated"),
            "models": .array([.string("preview-model")]),
          ]), operationID: nil, warnings: [])
      }
      return CLIResponse(
        data: .object([
          "provider": .string(name), "version": .string("1.0.0-preview"),
          "path": .string(""), "authentication": .string("login-required"),
          "models": .array([]),
        ]), operationID: nil, warnings: [])
    case ("local-model", "status"):
      return CLIResponse(
        data: .object([
          "provider": .string("local"), "installed": .bool(true),
          "runtime_version": .string("0.40.16"), "server_running": .bool(true),
          "default_model": .string("qwen3.8:27b-q8_0"),
          "models": .array([
            .object([
              "family": .string("qwen3.8:27b"), "model": .string("qwen3.8:27b-q8_0"),
              "quantization": .string("q8_0"),
            ])
          ]),
        ]), operationID: nil, warnings: [])
    case ("status", _): return try await query(ReadQuery(.status))
    case ("doctor", _): return try await query(ReadQuery(.doctor))
    case ("agent", "list"): return try await query(ReadQuery(.agents))
    case ("agent", "environment") where arguments.count > 2:
      return try await query(ReadQuery(.environment, id: arguments[2]))
    case ("agent", "model-options") where arguments.count > 2:
      return try await query(ReadQuery(.modelOptions, id: arguments[2]))
    case ("project", "list"): return try await query(ReadQuery(.projects))
    case ("guide", "list"): return try await query(ReadQuery(.guides))
    case ("guide", "show") where arguments.count > 2:
      return try await query(ReadQuery(.guide, id: arguments[2]))
    case ("repository", "list"), ("software", "list"):
      return CLIResponse(data: page([]), operationID: nil, warnings: [])
    default:
      return CLIResponse(
        data: .object([
          "arguments": .array(arguments.map(JSONValue.string)),
          "preview": .bool(true),
        ]), operationID: nil, warnings: [])
    }
  }
  private func entityPage(_ values: [JSONValue], query: ReadQuery) throws -> JSONValue {
    guard (1...200).contains(query.limit) else {
      throw CLIFailure.invalid("Page size must be 1-200.")
    }
    var after = ""
    if !query.cursor.isEmpty {
      guard let bytes = Data(base64Encoded: query.cursor) else {
        throw CLIFailure.invalid("Invalid preview page cursor.")
      }
      let cursor = try JSONDecoder().decode(JSONValue.self, from: bytes)
      guard cursor["kind"]?.string == query.kind.rawValue,
        cursor["target"]?.string == query.id, cursor["urgent"]?.boolean == query.urgent
      else { throw CLIFailure.invalid("Preview cursor belongs to a different query.") }
      after = try cursor.requiredString("id")
    }
    let remaining = values.filter { ($0.id ?? "") > after }.sorted {
      ($0.id ?? "") < ($1.id ?? "")
    }
    let items = Array(remaining.prefix(query.limit))
    var result: [String: JSONValue] = ["items": .array(items)]
    if remaining.count > items.count, let id = items.last?.id {
      let cursor = JSONValue.object([
        "kind": .string(query.kind.rawValue), "target": .string(query.id),
        "urgent": .bool(query.urgent), "id": .string(id),
      ])
      result["next_cursor"] = .string(try cursor.encoded().base64EncodedString())
    }
    return .object(result)
  }
  private func messagePage(_ values: [JSONValue], query: ReadQuery) throws -> JSONValue {
    let ordered = values.sorted {
      let left = $0["created_at"]?.integer ?? 0
      let right = $1["created_at"]?.integer ?? 0
      return left == right ? ($0.id ?? "") > ($1.id ?? "") : left > right
    }
    var eligible = ordered
    var ceiling = messages.count
    if !query.cursor.isEmpty {
      guard let bytes = Data(base64Encoded: query.cursor) else {
        throw CLIFailure.invalid("Invalid preview page cursor.")
      }
      let cursor = try JSONDecoder().decode(JSONValue.self, from: bytes)
      ceiling = Int(try cursor.requiredInteger("ceiling"))
      let lastTime = try cursor.requiredInteger("time")
      let lastID = try cursor.requiredString("id")
      let existing = Set(messages.prefix(ceiling).compactMap(\.id))
      eligible = ordered.filter {
        let time = $0["created_at"]?.integer ?? 0
        return existing.contains($0.id ?? "")
          && (time < lastTime || (time == lastTime && ($0.id ?? "") < lastID))
      }
    }
    let items = Array(eligible.prefix(query.limit))
    var result: [String: JSONValue] = ["items": .array(items)]
    if eligible.count > items.count, let last = items.last {
      let cursor = JSONValue.object([
        "ceiling": .integer(Int64(ceiling)), "time": last["created_at"] ?? .integer(0),
        "id": .string(last.id ?? ""),
      ])
      result["next_cursor"] = .string(try cursor.encoded().base64EncodedString())
    }
    return .object(result)
  }
  private func removeWatcher(_ id: UUID) { watchers.removeValue(forKey: id) }
  private func page(_ items: [JSONValue], withCursor: Bool = false) -> JSONValue {
    var object: [String: JSONValue] = ["items": .array(items)]
    if withCursor { object["next_cursor"] = .string("preview_\(sequence)") }
    return .object(object)
  }
  private func event() -> JSONValue {
    .object([
      "sequence": .integer(sequence), "topic": .string("preview"),
      "source_id": .string(PreviewIDs.task), "created_at": .integer(timestamp),
    ])
  }
  private func find(_ values: [JSONValue], _ id: String) throws -> JSONValue {
    values[try index(values, id)]
  }
  private func index(_ values: [JSONValue], _ id: String) throws -> Int {
    guard let index = values.firstIndex(where: { $0.id == id }) else {
      throw CLIFailure(code: "not-found", message: "The fictional preview item was not found.")
    }
    return index
  }
  private func note(scope: String, target: String) -> JSONValue {
    notes[scope + target]
      ?? .object([
        "id": .string(scope == "company" ? "note_company" : "note_" + target),
        "scope": .string(scope), "target_id": .string(target), "revision": .integer(8),
        "content": .string(
          "# Our mission\n\nBuild dependable tools that make complex work feel clear.\n\n## Working principles\n\n- Keep full context available.\n- Ask useful questions.\n- Verify the exact result; preserve uncertainty."
        ),
        "updated_by": .string(PreviewIDs.mira), "updated_at": .integer(timestamp),
      ])
  }
  private func localStatus() -> JSONValue {
    .object([
      "daemon_running": .bool(false), "pending_invocations": .array([]),
      "session_fence": .object(["active": .bool(false)]),
      "work": .object([
        "state": .string("preview"), "mode": agents[0]["mode"] ?? .string("manual"),
        "task_id": currentTaskID.map(JSONValue.string) ?? .null,
        "blockers": .array([]), "pending_reports": .integer(0),
        "authentication_requests": .array([]), "activity_text": .string("Fictional preview only"),
        "health": .object([
          "version": .integer(1), "pending_reports": .integer(0), "problems": .array([]),
          "phase": .string("idle"), "provider": .string("copilot"),
          "authentication": .string("unknown"), "observed_at": .integer(timestamp),
          "last_progress_at": .integer(timestamp - 120),
        ]),
      ]),
    ])
  }
}
