import Foundation

public enum FounderChatPrompt {
  public static func build(
    actor: AgentSnapshot,
    uiSnapshot: JSONValue,
    availableCommands: Set<String>,
    conversation: ChatConversation,
    currentPrompt: String,
    stepObservations: [JSONValue],
    shellSupported: Bool = true,
    repairError: String? = nil,
    repairOutputExcerpt: String? = nil,
    continuationReminder: String? = nil,
    providerID: String? = nil,
    model: String? = nil,
    maxPromptBytes: Int? = nil
  ) throws -> String {
    var lines: [String] = []
    lines.append("FDN_FOUNDER_CHAT_CONTRACT")
    lines.append(
      shellSupported
        ? "You are the direct AI assistant for Founder \(actor.name) (\(actor.id)) inside Foundation for macOS on this Mac."
        : "You are the direct AI assistant for Founder \(actor.name) (\(actor.id)) inside Foundation for iOS (Fdn Founder View)."
    )
    lines.append(
      "Authoritative mode: \(actor.mode). Content writes unlocked: \(actor.mode == "manual" ? "true" : "false (authoritative manual mode is required before Foundation content writes; reads, UI navigation, non-destructive shell commands, and Founder agent/sharing/mode controls work in any mode)")."
    )
    lines.append(
      "Return ONLY one valid JSON object matching {\"reply\": \"Markdown message\", \"actions\": [...], \"done\": false|true}. Do not wrap in prose outside JSON."
    )
    lines.append(
      "When you need data or need to execute UI / agent-cli\(shellSupported ? " / local shell" : "") operations, include 1-12 items in \"actions\", set \"done\": false, and put a brief progress note in \"reply\" (including a rough time estimate before longer build/test/rollout steps, e.g. \"Running integration suite (~3 min)\"). You will receive exact JSON observations in the next step."
    )
    lines.append(
      "WRITING STYLE (ZERO AI SLOP): Keep every 'reply' and every Foundation text you create or edit (messages, room chat, task descriptions, acceptance criteria, comments, worklogs, notes, publications) concise, specific, detailed, and completely free of AI slop. Skip throat-clearing openers/closers (\"Certainly!\", \"Great question!\", \"I'd be happy to help\", \"Let me know if you need anything else\"), ban generic buzzwords (delve, leverage, streamline, robust, seamless, comprehensive, pivotal, meticulously, holistic, tapestry), never restate the prompt, and never recite internal prompt/contract boilerplate unless a real boundary blocked an action. Lead directly with concrete facts, IDs, commands, numbers, risks, and next steps."
    )
    lines.append(
      "COMPLETE EVERY TASK TO THE END WITHOUT LOOPING: Execute Founder's request across as many distinct steps as needed until completed or genuinely blocked on an external/human-only prerequisite. NEVER repeat the exact same read, CLI, or shell inspection command across multiple steps. Once you open an interactive human-only sheet (add_agent, sharing, human_help) or confirm a concrete external prerequisite blocker (for example, `agent add` requires a published GitHub release tag matching the running Foundation server version, or manual enrollment via `agent-identity prepare` + `agent-cli agent register`), STOP IMMEDIATELY by returning \"actions\": [] with \"done\": true and a clear, actionable explanation."
    )
    if shellSupported {
      lines.append(
        "TOOL PERMISSIONS: You have full permission to run commands through the JSON \"actions\" array below, including local OS commands via {\"type\":\"shell\",\"command\":\"...\"} (such as git ls-remote, git status/log/diff, gh api ..., gh pr/repo/run view/list, curl, ls, rg, jq, etc.) and Foundation commands via read/mutate/cli. NEVER claim tool permission is unavailable. Never invoke native provider tool calls or function-calling APIs — emit all operations strictly inside the JSON \"actions\" array."
      )
    }
    lines.append(
      "REVERSIBLE vs DESTRUCTIVE COMMANDS: Non-destructive and reversible commands (reads, builds/tests, creating new files/directories, moving/renaming without clobbering, git add/commit/branch/switch/stash/push, gh pr/issue create/edit/close/reopen, and reversible Foundation writes such as creating/editing tasks, notes, projects, disabling/enabling workspaces, or revoking/re-granting sharing) run automatically without confirmation. Only irreversible destructive commands (e.g. rm/unlink, overwriting existing files without backup, git reset --hard / clean -f / restore / push --force / branch -D / stash drop, gh pr merge / delete, killing processes, or irreversible Foundation actions like fileDelete, runtimeReset, nativeRestart, device revoke, agent recover, cancelling/archiving tasks, or applying upgrades) pause and display a native confirmation prompt to Founder — emit the requested action directly in \"actions\" and let the app prompt Founder only when destructive."
    )
    lines.append(
      "Read current records first to obtain exact IDs, revisions, spec_generation, result_generation, or project_epoch before revision-bound writes; never invent IDs or revisions. Tasks do NOT require setting workspace_ref before approval — workspace selection and binding are handled automatically by the assigned agent."
    )
    lines.append(
      "Prefer typed UI actions (ui_navigate, ui_task_filters, ui_open_sheet, read, mutate, transfer) when available so app state and sheets update live. Self-healing, self-improvement (project_foundation), and internal tools always start with taskCreate (describing what will be done and why plus acceptance_criteria) and are approved and prioritized via taskChange without maintenance limits. Use 'cli' directly for any agent-cli capability without a dedicated UI action (such as repository, software, build, release, upgrade, project delegate/authorize, device, doctor, guide, etc.)."
    )
    lines.append(
      "Protected human-only interactive flows (agent add, assistance open, share open, provider login) NEVER run through 'cli' or 'shell' (calling {\"type\":\"cli\",\"arguments\":[\"agent\",\"add\",...]} fails with a prerequisite error, and passwords must NEVER be passed in shell commands). To add an SSH worker agent, emit {\"type\":\"ui_open_sheet\",\"sheet\":\"add_agent\",\"name\":\"...\",\"host\":\"...\",\"user\":\"...\",\"port\":\"22\"} so Founder enters the SSH password and host-key confirmation directly in the app's protected human terminal. For assistance/sharing, use ui_open_sheet ('sharing' or 'human_help') or navigate to 'sessions'."
    )
    lines.append(
      "In human-facing Markdown inside 'reply', prefix complete Foundation entity IDs with @ (e.g. @task_..., @agent_..., @project_..., @message_..., @run_..., @entry_...) outside code blocks so the UI renders named links."
    )

    let ranks = TaskPriorityLevel.allCases.map { "\($0.label)=\($0.rawValue)" }
    lines.append(
      "Describe task priorities as P1 (highest) through P4 (lowest). Use the stored rank in JSON reads and writes, \(ranks.joined(separator: ", ")). Importance is independent."
    )
    lines.append("\nACTION_SCHEMA")
    var schema = """
      1. {"type":"ui_navigate","section":"overview|chat|messages|tasks|projects|agents|usage|notes|files|publications|activity|knowledge|workspaces|providers|sessions|devices|diagnostics|help|connection","entity_id":"optional ID","task_id":"...","task_tab":"Overview|Activity|Comments|Worklogs|Runs & result|History|Technical","room_id":"...","room_filter":"all|direct|group|project","message_id":"...","agent_id":"...","project_id":"...","diagnostics_agent_id":"...","note_scope":"company|project|agent","note_target":"...","back":false,"refresh":false}
      2. {"type":"ui_task_filters","project":"...","status":"draft|backlogged|todo|in-progress|paused|completed|done|wont-do|cancelled|","assignee":"...","mine":true,"archived":false,"search":"...","view_mode":"List|Board","save_filter_as":"optional name","apply_saved_filter":"optional name","delete_saved_filter":"optional name"}
      3. {"type":"ui_open_sheet","sheet":"editor|announcement|add_agent|sharing|human_help","editor_kind":"message|reply|messageRead|messageReceipt|requestReport|taskCreate|taskEdit|taskAssign|taskProvider|taskWorkspace|taskStatus|taskApprove|taskVerify|taskStop|taskWithdraw|taskArchive|comment|commentEdit|worklog|note|knowledge|projectCreate|projectEdit|status|mode|preferences|mention|workspaceBind|workspaceEnable|workspaceDisable|signInRequest|modelRequest|usageReset|publicationCreate|publicationEdit","target":"optional entity ID","scope":"global|project","project":"optional project ID","mode":"tmux|vnc","name":"...","host":"...","user":"...","port":"22","identity_file":"...","via_foundation":false}
      4. {"type":"read","query_kind":"version|help|status|identity|work|agents|agent|projects|project|tasks|task|taskHistory|runs|run|discussion|entry|rooms|room|roomMessages|roomMessage|inbox|message|messageHistory|thread|threadPage|messageDiagnostics|mentions|note|noteHistory|noteContext|knowledge|knowledgeItem|knowledgeHistory|workspaces|inventory|inventoryRefresh|preferences|provider|sessions|session|grants|grant|screens|devices|diagnostics|operation|upgrade|configuration|guides|guide|doctor|events|additionStatus|assistanceStatus|environment|modelOptions|usage|usageQuery|announcementAudience|files|file|publications|publication|publicationVersions|publicationVersion|sharing|sharingSessions|sharingStatus","id":"...","scope":"...","project":"...","assignee":"...","status":"...","cursor":"...","archived":false,"urgent":false,"folder":"received","state":"all","peer":"...","limit":50,"publication_kind":"...","start":"YYYY-MM-DD","end":"YYYY-MM-DD"}
      5. {"type":"mutate","mutation_kind":"taskCreate|taskChange|commentAdd|commentEdit|worklog|roomCreate|roomChange|roomSend|roomRead|roomMessageRead|messageSend|messageRead|messageReceipt|projectCreate|projectChange|noteSet|knowledgePut|status|mode|preferences|agentPreferences|usageReset|mentionAcknowledge|requestReport|workspaceBind|workspaceEnable|workspaceDisable|signInRequest|assistanceGrant|assistanceRevoke|sessionClose|diagnosticRefresh|sessionRepair|runtimeReset|nativeRestart|localModelInit|announcementSend|filePublish|fileGrant|fileDelete|publicationCreate|publicationChange|sharingSelect|sharingApprove|sharingRevoke|sharingInput|sharingReleaseInput","target":"entity ID","body":{...},"revision":1,"inspection_id":"optional op ID"}
      6. {"type":"transfer","transfer_action":"upload|download|resume|replay_proposal|inspect_protected","path":"/abs/path","media_type":"application/octet-stream","recipient":"optional agent ID","delete_after_download":false,"file_id":"...","journal_id":"...","proposal_id":"..."}
      7. {"type":"cli","arguments":["subcommand","leaf",...],"input":{...optional stdin JSON...},"expected_revision":1}
      """
    if shellSupported {
      schema +=
        "\n8. {\"type\":\"shell\",\"command\":\"non-interactive shell command (e.g. git ls-remote ..., gh api ..., curl -s ..., ls, rg ...)\",\"directory\":\"optional /abs/path or ~/...\"}"
    }
    lines.append(schema)
    lines.append(
      """
      For “finish it”, use the current revision and taskChange with kind "completion-mode", completion_mode "finish-it", agent_id set to the requested owner (or current assignee), and reason. Ask if ownership is ambiguous. For taskCreate set completion_mode and coordination.owner_id. Use "collaborative" for normal handoffs or "review-only" for an assessment without tools. Preserve priority, project roles, and approvals. Mode changes require renewed readiness.
      For a capability gap, keep the owner and use taskChange kind "request-support" with reason and support_request containing capability, outcome, acceptance_criteria. Read support_requests to report progress, evidence and escalations. Project delegates schedule help. Only change project support_routes on explicit instruction. If an older runtime rejects a change, explain the upgrade requirement. Never substitute a plain reassignment.
      """
    )

    let resolvedProvider = providerID ?? conversation.provider
    let resolvedModel = model ?? conversation.model
    let contextWindow = ChatModelContextWindow.resolve(
      providerID: resolvedProvider, model: resolvedModel)
    let budgetBytes = max(maxPromptBytes ?? contextWindow.targetPromptBytes, 256 * 1024)

    let sortedCommands = availableCommands.sorted().joined(separator: ", ")
    lines.append("\nAVAILABLE_AGENT_CLI_COMMANDS")
    lines.append(sortedCommands)

    lines.append("\nCURRENT_UI_CONTEXT_JSON")
    lines.append(String(decoding: try ChatRedactor.sanitize(uiSnapshot).encoded(), as: UTF8.self))

    let completedTurns = conversation.turns.filter { $0.state != .running }
    let historyConfigs: [(turns: Int, userChars: Int, assistantChars: Int, actions: Int)] = [
      (32, 32_000, 48_000, 12),
      (16, 12_000, 18_000, 8),
      (8, 4_000, 6_000, 6),
      (4, 1_500, 2_500, 4),
      (0, 0, 0, 0),
    ]
    let observationProfiles: [(recentItems: Int, recentBytes: Int, midItems: Int, midBytes: Int)] =
      [
        (250, 65_536, 120, 24_576),
        (160, 32_768, 80, 12_288),
        (100, 16_384, 50, 6_144),
        (60, 8_192, 30, 3_072),
        (30, 4_096, 15, 1_536),
      ]

    func compactOldStep(_ item: JSONValue) -> JSONValue {
      guard let obj = item.object else {
        return ChatRedactor.sanitize(item, maxArrayItems: 10, maxStringBytes: 512)
      }
      guard let results = obj["results"]?.array else {
        var sanitized =
          ChatRedactor.sanitize(item, maxArrayItems: 10, maxStringBytes: 512).object ?? [:]
        sanitized["compacted_older_step"] = .bool(true)
        return .object(sanitized)
      }
      let digests: [JSONValue] = results.prefix(16).map { res in
        var fields: [String: JSONValue] = [:]
        if let action = res["action"] { fields["action"] = action }
        if let ok = res["ok"] { fields["ok"] = ok }
        if let err = res["error"] {
          fields["error"] = ChatRedactor.sanitize(err, maxArrayItems: 4, maxStringBytes: 384)
        }
        return .object(fields)
      }
      return .object([
        "step": obj["step"] ?? .integer(0),
        "compacted_older_step": .bool(true),
        "results": .array(digests),
      ])
    }

    func assemble(
      historyTier: (turns: Int, userChars: Int, assistantChars: Int, actions: Int),
      obsTier: (recentItems: Int, recentBytes: Int, midItems: Int, midBytes: Int)?
    ) throws -> String {
      var sections = lines
      if historyTier.turns > 0 && !completedTurns.isEmpty {
        var selectedTurns = Array(completedTurns.suffix(historyTier.turns))
        if completedTurns.count > historyTier.turns, let originTurn = completedTurns.first,
          !selectedTurns.contains(where: { $0.id == originTurn.id })
        {
          selectedTurns.insert(originTurn, at: 0)
        }
        sections.append("\nRECENT_CHAT_HISTORY_JSON")
        let totalSelected = selectedTurns.count
        let history: [JSONValue] = selectedTurns.enumerated().map { idx, turn in
          let includeActionDetails = idx >= totalSelected - 2 && historyTier.actions >= 6
          let tailActions = Array(turn.actions.suffix(historyTier.actions))
          let detailStart = max(0, tailActions.count - 8)
          return .object([
            "user": .string(String(turn.userPrompt.prefix(historyTier.userChars))),
            "assistant": .string(String(turn.assistantReply.prefix(historyTier.assistantChars))),
            "state": .string(turn.state.rawValue),
            "actions": .array(
              tailActions.enumerated().map { actOffset, act in
                var fields: [String: JSONValue] = [
                  "category": .string(act.category),
                  "summary": .string(act.summary),
                  "state": .string(act.state),
                ]
                if includeActionDetails, actOffset >= detailStart, let detail = act.detail {
                  fields["detail"] = ChatRedactor.sanitize(
                    detail, maxArrayItems: 10, maxStringBytes: 1_200)
                }
                return .object(fields)
              }),
          ])
        }
        sections.append(String(decoding: try JSONValue.array(history).encoded(), as: UTF8.self))
      }

      sections.append("\nCURRENT_FOUNDER_REQUEST")
      sections.append(currentPrompt)

      if !stepObservations.isEmpty {
        sections.append("\nEXECUTED_STEP_OBSERVATIONS_JSON")
        let count = stepObservations.count
        let adjustedObservations: [JSONValue]
        if let obsTier {
          adjustedObservations = stepObservations.enumerated().map { idx, item in
            if idx >= count - 3 {
              return ChatRedactor.sanitize(
                item, maxArrayItems: obsTier.recentItems, maxStringBytes: obsTier.recentBytes)
            } else if idx >= count - 8 {
              return ChatRedactor.sanitize(
                item, maxArrayItems: obsTier.midItems, maxStringBytes: obsTier.midBytes)
            } else {
              return compactOldStep(item)
            }
          }
        } else if count > 15 {
          adjustedObservations = stepObservations.enumerated().map { idx, item in
            if idx >= count - 4 {
              return ChatRedactor.sanitize(item, maxArrayItems: 200, maxStringBytes: 32_768)
            } else if idx >= count - 8 {
              return ChatRedactor.sanitize(item, maxArrayItems: 80, maxStringBytes: 12_288)
            } else {
              return compactOldStep(item)
            }
          }
        } else {
          adjustedObservations = stepObservations
        }
        sections.append(
          String(decoding: try JSONValue.array(adjustedObservations).encoded(), as: UTF8.self))
        sections.append("\nSTEP_EXECUTION_PROGRESS")
        sections.append(
          "Completed \(count) action step(s) so far in this turn (latest: step \(count)). Do NOT repeat read, CLI, or shell commands that already succeeded above; synthesize your findings and return \"actions\": [] with \"done\": true as soon as all needed facts or actions are complete."
        )
      }
      if let repairError {
        sections.append("\nFORMAT_CORRECTION_REQUIRED")
        var message =
          "Your previous output failed JSON parsing (\(repairError)). Emit ONLY a valid JSON object {\"reply\":\"...\",\"actions\":[...],\"done\":false|true} with properly escaped quotes and newlines inside string literals."
        if let repairOutputExcerpt, !repairOutputExcerpt.isEmpty {
          message += "\nREJECTED_OUTPUT_EXCERPT\n" + repairOutputExcerpt
        }
        sections.append(message)
      }
      if let continuationReminder {
        sections.append("\nCONTINUATION_REQUIRED")
        sections.append(continuationReminder)
      }
      return sections.joined(separator: "\n")
    }

    for historyTier in historyConfigs where historyTier.turns > 0 {
      let candidate = try assemble(historyTier: historyTier, obsTier: nil)
      if candidate.utf8.count <= budgetBytes {
        return candidate
      }
    }
    let preservedHistory = (turns: 6, userChars: 3_000, assistantChars: 4_500, actions: 6)
    for obsTier in observationProfiles {
      let candidate = try assemble(historyTier: preservedHistory, obsTier: obsTier)
      if candidate.utf8.count <= budgetBytes {
        return candidate
      }
    }
    let compactHistory = (turns: 2, userChars: 1_500, assistantChars: 2_500, actions: 4)
    if let tightestObs = observationProfiles.last {
      let candidate = try assemble(historyTier: compactHistory, obsTier: tightestObs)
      if candidate.utf8.count <= budgetBytes {
        return candidate
      }
      return try assemble(historyTier: (0, 0, 0, 0), obsTier: tightestObs)
    }
    return try assemble(historyTier: compactHistory, obsTier: nil)
  }

  public static func buildIncremental(
    uiSnapshot: JSONValue,
    latestStepObservation: JSONValue?,
    completedSteps: Int,
    maxSteps: Int,
    repairError: String? = nil,
    continuationReminder: String? = nil
  ) throws -> String {
    var sections: [String] = []
    if let repairError {
      sections.append("FORMAT_CORRECTION_REQUIRED")
      sections.append(
        "Your previous output failed JSON parsing (\(repairError)). Fix the JSON error from your immediately preceding reply and emit ONLY one valid JSON object {\"reply\":\"...\",\"actions\":[...],\"done\":false|true} with properly escaped quotes and control characters."
      )
      return sections.joined(separator: "\n")
    }
    sections.append("CURRENT_UI_CONTEXT_JSON")
    sections.append(
      String(
        decoding: try ChatRedactor.sanitize(
          uiSnapshot, maxArrayItems: 60, maxStringBytes: 8_192
        ).encoded(), as: UTF8.self))
    if let latestStepObservation {
      sections.append("\nLATEST_EXECUTED_STEP_OBSERVATION_JSON")
      let sanitized = ChatRedactor.sanitize(
        latestStepObservation, maxArrayItems: 200, maxStringBytes: 48_000)
      sections.append(String(decoding: try sanitized.encoded(), as: UTF8.self))
      sections.append("\nSTEP_EXECUTION_PROGRESS")
      sections.append(
        "Completed \(completedSteps) action step(s) so far in this turn (step \(completedSteps) of \(maxSteps)). Do NOT repeat read, CLI, or shell commands that already succeeded in this session; synthesize your findings and return \"actions\": [] with \"done\": true as soon as all needed facts or actions are complete."
      )
    }
    if let continuationReminder {
      sections.append("\nCONTINUATION_REQUIRED")
      sections.append(continuationReminder)
    }
    return sections.joined(separator: "\n")
  }
}

@MainActor
enum FounderChatEngine {
  static let maxSteps = 24

  private static func looksLikeIncompleteProgressReply(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") || trimmed.hasSuffix(":") {
      return true
    }
    let lower = trimmed.lowercased()
    let lastLine =
      (lower.split(whereSeparator: \.isNewline).last.map(String.init) ?? lower)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let incompleteLeads = [
      "next, i'll ", "next i'll ", "next, i will ", "next i will ",
      "now i'll ", "now i will ", "now let me ", "let me now ",
      "let me check ", "let me inspect ", "let me run ", "i'll now ",
      "i will now ", "proceeding to ", "moving on to ",
    ]
    return incompleteLeads.contains { lastLine.hasPrefix($0) || lower.hasPrefix($0) }
  }

  static func runTurn(
    prompt: String,
    provider: ChatProviderOption,
    selectedModel: String,
    conversationID: String,
    model: AppModel,
    modelClient: any ChatModelClient,
    onUpdate: @MainActor (ChatTurn) -> Void
  ) async -> ChatTurn {
    let turnSession = await modelClient.openTurnSession(provider: provider, model: selectedModel)
    let finished = await runTurnBody(
      prompt: prompt,
      provider: provider,
      selectedModel: selectedModel,
      conversationID: conversationID,
      model: model,
      modelClient: modelClient,
      turnSession: turnSession,
      onUpdate: onUpdate)
    if let turnSession {
      await turnSession.close()
    }
    return finished
  }

  private static func excerptForRepair(_ rawOutput: String, maxChars: Int = 2_400) -> String {
    let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > maxChars else { return trimmed }
    let head = String(trimmed.prefix(maxChars / 2))
    let tail = String(trimmed.suffix(maxChars / 2))
    return head + "\n...[truncated middle]...\n" + tail
  }

  private static func invokeModel(
    fullPrompt: String,
    incrementalPrompt: String?,
    provider: ChatProviderOption,
    selectedModel: String,
    timeout: Int,
    modelClient: any ChatModelClient,
    turnSession: (any ChatTurnSession)?
  ) async throws -> ChatCompletionResult {
    if let turnSession {
      return try await turnSession.send(
        fullPrompt: fullPrompt, incrementalPrompt: incrementalPrompt, timeout: timeout)
    }
    let output = try await modelClient.complete(
      prompt: fullPrompt, provider: provider, model: selectedModel, timeout: timeout)
    return ChatCompletionResult(output: output, promptBytesSent: fullPrompt.utf8.count)
  }

  private static func runTurnBody(
    prompt: String,
    provider: ChatProviderOption,
    selectedModel: String,
    conversationID: String,
    model: AppModel,
    modelClient: any ChatModelClient,
    turnSession: (any ChatTurnSession)?,
    onUpdate: @MainActor (ChatTurn) -> Void
  ) async -> ChatTurn {
    var turn = ChatTurn(
      userPrompt: prompt, provider: provider.id, model: selectedModel, state: .running)
    onUpdate(turn)

    do {
      guard model.connected, let actor = model.actor, actor.active else {
        throw CLIFailure(
          code: "prerequisite", message: "Connect to your local CLI before chatting.")
      }
      guard actor.founder else {
        throw CLIFailure(
          code: "permission-denied", message: "Direct AI chat is available to Founder only.")
      }

      var stepObservations: [JSONValue] = []
      var lastSentObservationIndex = 0
      var hasSentInitialSessionPrompt = false
      var repairError: String?
      var repairOutputExcerpt: String?
      var consecutiveRepairs = 0
      var continuationReminder: String?
      var continuationNudges = 0
      var previousStepSignature: String?
      var consecutiveDuplicateSteps = 0
      var seenReadOnlyCommands: [String: Int] = [:]
      var step = 1

      while step <= maxSteps {
        try Task.checkCancellation()
        guard let currentActor = model.actor, currentActor.active, currentActor.founder,
          model.connected
        else {
          throw CLIFailure(
            code: "permission-denied",
            message: "Connection or Founder identity changed during chat execution.")
        }
        let conversation =
          try model.chats.first(where: { $0.id == conversationID })
          ?? ChatConversation(
            id: conversationID,
            binding: try model.requireChatBinding(),
            settings: model.settings,
            provider: provider.id,
            model: selectedModel)
        let uiSnapshot = model.chatUISnapshot()
        let fullPrompt = try FounderChatPrompt.build(
          actor: currentActor,
          uiSnapshot: uiSnapshot,
          availableCommands: model.availableCommands,
          conversation: conversation,
          currentPrompt: prompt,
          stepObservations: stepObservations,
          shellSupported: model.chatShellSupported,
          repairError: repairError,
          repairOutputExcerpt: repairOutputExcerpt,
          continuationReminder: continuationReminder,
          providerID: provider.id,
          model: selectedModel)

        let incrementalPrompt: String?
        if turnSession?.isStateful == true && hasSentInitialSessionPrompt {
          let newObs: JSONValue? =
            stepObservations.count > lastSentObservationIndex ? stepObservations.last : nil
          incrementalPrompt = try FounderChatPrompt.buildIncremental(
            uiSnapshot: uiSnapshot,
            latestStepObservation: newObs,
            completedSteps: stepObservations.count,
            maxSteps: maxSteps,
            repairError: repairError,
            continuationReminder: continuationReminder)
        } else {
          incrementalPrompt = nil
        }

        let completion = try await Self.invokeModel(
          fullPrompt: fullPrompt,
          incrementalPrompt: incrementalPrompt,
          provider: provider,
          selectedModel: selectedModel,
          timeout: 300,
          modelClient: modelClient,
          turnSession: turnSession)
        hasSentInitialSessionPrompt = true
        lastSentObservationIndex = stepObservations.count
        let rawOutput = completion.output
        try Task.checkCancellation()

        var usageInvocationID = "\(turn.id)-step-\(step)"
        if consecutiveRepairs > 0 {
          usageInvocationID += "-repair-\(consecutiveRepairs)"
        } else if continuationNudges > 0 && stepObservations.isEmpty {
          usageInvocationID += "-cont-\(continuationNudges)"
        }
        await model.recordFounderChatUsage(
          invocationID: usageInvocationID,
          providerID: provider.id,
          modelName: selectedModel,
          promptBytes: completion.promptBytesSent,
          outputBytes: rawOutput.utf8.count)

        let envelope: ChatStepEnvelope
        do {
          envelope = try ChatStepEnvelope.parse(rawOutput)
          repairError = nil
          repairOutputExcerpt = nil
          consecutiveRepairs = 0
        } catch {
          if consecutiveRepairs < 2 {
            consecutiveRepairs += 1
            repairError = error.localizedDescription
            repairOutputExcerpt = Self.excerptForRepair(rawOutput)
            continue
          }
          throw error
        }

        if envelope.actions.isEmpty {
          let needsContinuation =
            envelope.done == false
            || (envelope.done == nil && looksLikeIncompleteProgressReply(envelope.reply))
          if needsContinuation && continuationNudges < 3 && step < maxSteps {
            continuationNudges += 1
            if !envelope.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              turn.assistantReply = envelope.reply
              onUpdate(turn)
            }
            continuationReminder =
              "Your previous response stopped with actions=[] before completing Founder's task (\(envelope.done == false ? "done was false" : "reply described an unexecuted next step")). Emit the concrete actions needed to finish the task now with \"done\": false, or if all requested work and checks are genuinely complete, return \"actions\": [] with \"done\": true and the complete final summary."
            continue
          }
          turn.assistantReply = envelope.reply
          turn.state = .completed
          turn.completedAt = Int64(Date().timeIntervalSince1970)
          onUpdate(turn)
          return turn
        }

        continuationReminder = nil
        if !envelope.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          turn.assistantReply = envelope.reply
          onUpdate(turn)
        }

        let currentStepSig = Self.stepSignature(envelope.actions)
        let hasShellOrCLI = envelope.actions.contains {
          ["shell", "command", "bash", "cli"].contains(normalize($0.type))
        }
        let hasMutatingOrUIAction = envelope.actions.contains { action in
          Self.mayMutateState(action)
            || ["uinavigate", "uitaskfilters", "uiopensheet"].contains(normalize(action.type))
        }
        let repeatedActionCount = envelope.actions.filter { action in
          guard let sig = Self.idempotentReadOnlySignature(action) else { return false }
          return seenReadOnlyCommands[sig] != nil
        }.count
        let allRepeatedWithShellOrCLI =
          hasShellOrCLI
          && !envelope.actions.isEmpty
          && repeatedActionCount == envelope.actions.count
        let majorityRepeatedWithShellOrCLI =
          hasShellOrCLI
          && !hasMutatingOrUIAction
          && envelope.actions.count >= 3
          && repeatedActionCount * 4 >= envelope.actions.count * 3

        if currentStepSig == previousStepSignature && hasShellOrCLI {
          consecutiveDuplicateSteps += 1
        } else if allRepeatedWithShellOrCLI || majorityRepeatedWithShellOrCLI {
          consecutiveDuplicateSteps += 1
        } else {
          consecutiveDuplicateSteps = 0
        }
        previousStepSignature = currentStepSig

        if consecutiveDuplicateSteps >= 2 {
          if consecutiveDuplicateSteps == 2 && step < maxSteps {
            continuationReminder =
              "LOOP DETECTED: Your proposed step repeats read/CLI/shell inspection queries that were already executed in earlier steps with no state changes. Do NOT repeat queries you already ran. Return \"actions\": [] with \"done\": true and present your complete diagnosis, result, and actionable next steps now (or emit only a genuinely new action if required)."
            stepObservations.append(
              .object([
                "step": .integer(Int64(step)),
                "loop_prevented": .bool(true),
                "message": .string(
                  "Skipped re-running duplicate read/CLI/shell inspection queries that already ran earlier in this turn."
                ),
              ]))
            step += 1
            continue
          } else {
            // Break out cleanly with a final synthesis request instead of looping.
            let finalReminder =
              "FINAL RESPONSE REQUIRED: Stop all inspection loops now. Return \"actions\": [] and \"done\": true with a clear, complete summary of what you found, why any prerequisite blocked progress, and the exact next step for Founder."
            let finalUI = model.chatUISnapshot()
            let finalPrompt = try FounderChatPrompt.build(
              actor: currentActor,
              uiSnapshot: finalUI,
              availableCommands: model.availableCommands,
              conversation: conversation,
              currentPrompt: prompt,
              stepObservations: stepObservations,
              shellSupported: model.chatShellSupported,
              continuationReminder: finalReminder,
              providerID: provider.id,
              model: selectedModel)
            let finalIncremental: String? =
              (turnSession?.isStateful == true && hasSentInitialSessionPrompt)
              ? (try? FounderChatPrompt.buildIncremental(
                uiSnapshot: finalUI,
                latestStepObservation: stepObservations.count > lastSentObservationIndex
                  ? stepObservations.last : nil,
                completedSteps: stepObservations.count,
                maxSteps: maxSteps,
                continuationReminder: finalReminder))
              : nil
            if let finalComp = try? await Self.invokeModel(
              fullPrompt: finalPrompt,
              incrementalPrompt: finalIncremental,
              provider: provider,
              selectedModel: selectedModel,
              timeout: 180,
              modelClient: modelClient,
              turnSession: turnSession)
            {
              await model.recordFounderChatUsage(
                invocationID: "\(turn.id)-final-loop-synthesis",
                providerID: provider.id,
                modelName: selectedModel,
                promptBytes: finalComp.promptBytesSent,
                outputBytes: finalComp.output.utf8.count)
              if let finalEnv = try? ChatStepEnvelope.parse(finalComp.output),
                !finalEnv.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              {
                turn.assistantReply = finalEnv.reply
              }
            }
            turn.state = .completed
            turn.completedAt = Int64(Date().timeIntervalSince1970)
            onUpdate(turn)
            return turn
          }
        }

        var stepResults: [JSONValue] = []
        var actionIndex = 0
        while actionIndex < envelope.actions.count {
          try Task.checkCancellation()
          let action = envelope.actions[actionIndex]
          if Self.canExecuteConcurrently(action, shellSupported: model.chatShellSupported) {
            var batchEnd = actionIndex + 1
            while batchEnd < envelope.actions.count,
              batchEnd - actionIndex < 6,
              Self.canExecuteConcurrently(
                envelope.actions[batchEnd], shellSupported: model.chatShellSupported)
            {
              batchEnd += 1
            }
            if batchEnd - actionIndex > 1 {
              let batchSlice = Array(envelope.actions[actionIndex..<batchEnd])
              let baseRecordIndex = turn.actions.count
              var initials: [ChatActionRecord] = []
              for item in batchSlice {
                let initial = ChatActionRecord(
                  step: step, category: Self.category(for: item.type),
                  summary: Self.describe(item))
                initials.append(initial)
                turn.actions.append(initial)
              }
              onUpdate(turn)

              var batchExecuted = [ExecutedStep?](repeating: nil, count: batchSlice.count)
              var intraStepSeen: [String: Int] = [:]
              var indicesToRun: [(Int, ChatAction, ChatActionRecord)] = []
              for (offset, item) in batchSlice.enumerated() {
                let isShellOrCLI = ["shell", "command", "bash", "cli"].contains(
                  normalize(item.type))
                if let sig = Self.idempotentReadOnlySignature(item),
                  let priorStep = intraStepSeen[sig]
                    ?? ((isShellOrCLI || hasShellOrCLI) ? seenReadOnlyCommands[sig] : nil)
                {
                  batchExecuted[offset] = Self.deduplicatedStep(
                    record: initials[offset], priorStep: priorStep)
                  turn.actions[baseRecordIndex + offset] = batchExecuted[offset]!.record
                } else {
                  if let sig = Self.idempotentReadOnlySignature(item) {
                    intraStepSeen[sig] = step
                  }
                  indicesToRun.append((offset, item, initials[offset]))
                }
              }

              if !indicesToRun.isEmpty {
                var runningTasks: [(Int, Task<ExecutedStep, Never>)] = []
                runningTasks.reserveCapacity(indicesToRun.count)
                for (offset, item, initialRec) in indicesToRun {
                  let childTask = Task { @MainActor in
                    await Self.execute(item, record: initialRec, model: model) { _ in }
                  }
                  runningTasks.append((offset, childTask))
                }
                let tasksToRun = runningTasks
                do {
                  try await withTaskCancellationHandler {
                    for (offset, childTask) in tasksToRun {
                      try Task.checkCancellation()
                      let finishedStep = await childTask.value
                      batchExecuted[offset] = finishedStep
                      turn.actions[baseRecordIndex + offset] = finishedStep.record
                    }
                  } onCancel: {
                    for (_, childTask) in tasksToRun {
                      childTask.cancel()
                    }
                  }
                } catch {
                  for (_, childTask) in tasksToRun {
                    childTask.cancel()
                  }
                  throw error
                }
              }
              onUpdate(turn)

              for (offset, item) in batchSlice.enumerated() {
                guard let executed = batchExecuted[offset] else { continue }
                stepResults.append(executed.observation)
                if let sig = Self.idempotentReadOnlySignature(item),
                  executed.record.state == "succeeded",
                  seenReadOnlyCommands[sig] == nil
                {
                  seenReadOnlyCommands[sig] = step
                }
              }
              actionIndex = batchEnd
              continue
            }
          }

          let recordIndex = turn.actions.count
          let initial = ChatActionRecord(
            step: step, category: Self.category(for: action.type),
            summary: Self.describe(action))
          turn.actions.append(initial)

          let executed: ExecutedStep
          let isShellOrCLI = ["shell", "command", "bash", "cli"].contains(normalize(action.type))
          if isShellOrCLI || hasShellOrCLI,
            let sig = Self.idempotentReadOnlySignature(action),
            let priorStep = seenReadOnlyCommands[sig]
          {
            executed = Self.deduplicatedStep(record: initial, priorStep: priorStep)
          } else {
            onUpdate(turn)
            executed = await execute(action, record: initial, model: model) { liveRecord in
              turn.actions[recordIndex] = liveRecord
              onUpdate(turn)
            }
          }
          turn.actions[recordIndex] = executed.record
          onUpdate(turn)
          stepResults.append(executed.observation)

          if let sig = Self.idempotentReadOnlySignature(action) {
            if executed.record.state == "succeeded", seenReadOnlyCommands[sig] == nil {
              seenReadOnlyCommands[sig] = step
            }
          } else if Self.mayMutateState(action) {
            seenReadOnlyCommands.removeAll()
          }
          actionIndex += 1
        }
        stepObservations.append(
          .object([
            "step": .integer(Int64(step)),
            "results": .array(stepResults),
          ]))
        step += 1
      }

      if let currentActor = model.actor, currentActor.active, currentActor.founder, model.connected,
        let binding = try? model.requireChatBinding()
      {
        let conversation =
          model.chats.first(where: { $0.id == conversationID })
          ?? ChatConversation(
            id: conversationID,
            binding: binding,
            settings: model.settings,
            provider: provider.id,
            model: selectedModel)
        let budgetReminder =
          "FINAL RESPONSE REQUIRED: Reached the \(maxSteps)-step turn budget. Do NOT emit any actions. Return \"actions\": [] and \"done\": true with a concise, complete summary of all confirmed facts, root cause or work completed so far, and any remaining next step."
        let finalUI = model.chatUISnapshot()
        if let finalPrompt = try? FounderChatPrompt.build(
          actor: currentActor,
          uiSnapshot: finalUI,
          availableCommands: model.availableCommands,
          conversation: conversation,
          currentPrompt: prompt,
          stepObservations: stepObservations,
          shellSupported: model.chatShellSupported,
          continuationReminder: budgetReminder,
          providerID: provider.id,
          model: selectedModel)
        {
          let finalIncremental: String? =
            (turnSession?.isStateful == true && hasSentInitialSessionPrompt)
            ? (try? FounderChatPrompt.buildIncremental(
              uiSnapshot: finalUI,
              latestStepObservation: stepObservations.count > lastSentObservationIndex
                ? stepObservations.last : nil,
              completedSteps: stepObservations.count,
              maxSteps: maxSteps,
              continuationReminder: budgetReminder))
            : nil
          if let finalComp = try? await Self.invokeModel(
            fullPrompt: finalPrompt,
            incrementalPrompt: finalIncremental,
            provider: provider,
            selectedModel: selectedModel,
            timeout: 180,
            modelClient: modelClient,
            turnSession: turnSession)
          {
            await model.recordFounderChatUsage(
              invocationID: "\(turn.id)-final-budget-synthesis",
              providerID: provider.id,
              modelName: selectedModel,
              promptBytes: finalComp.promptBytesSent,
              outputBytes: finalComp.output.utf8.count)
            if let finalEnv = try? ChatStepEnvelope.parse(finalComp.output),
              !finalEnv.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
              turn.assistantReply = finalEnv.reply
              turn.state = .completed
              turn.completedAt = Int64(Date().timeIntervalSince1970)
              onUpdate(turn)
              return turn
            }
          }
        }
      }

      turn.state = .cancelled
      turn.completedAt = Int64(Date().timeIntervalSince1970)
      turn.error =
        "Paused after \(maxSteps) action steps before reaching a final completion step. Send 'Continue' to finish the remaining work."
      onUpdate(turn)
      return turn
    } catch is CancellationError {
      turn.state = .cancelled
      turn.completedAt = Int64(Date().timeIntervalSince1970)
      turn.error = "Chat turn stopped."
      onUpdate(turn)
      return turn
    } catch let failure as CLIFailure where failure.code == "cancelled" {
      turn.state = .cancelled
      turn.completedAt = Int64(Date().timeIntervalSince1970)
      turn.error = "Chat turn stopped."
      onUpdate(turn)
      return turn
    } catch {
      turn.state = .failed
      turn.completedAt = Int64(Date().timeIntervalSince1970)
      turn.error = error.localizedDescription
      onUpdate(turn)
      return turn
    }
  }

  private struct ExecutedStep: Sendable {
    let record: ChatActionRecord
    let observation: JSONValue
  }

  private static func category(for rawType: String) -> String {
    switch normalize(rawType) {
    case "uinavigate", "uitaskfilters", "uiopensheet": "ui"
    case "read": "read"
    case "mutate": "mutate"
    case "transfer": "transfer"
    case "cli": "cli"
    case "shell", "command", "bash": "shell"
    default: "action"
    }
  }

  private static func describe(_ action: ChatAction) -> String {
    switch normalize(action.type) {
    case "uinavigate":
      if action.back == true { return "Navigate back" }
      if let entity = action.entityID, !entity.isEmpty { return "Open \(entity)" }
      if let section = action.section, !section.isEmpty { return "Navigate to \(section)" }
      if let task = action.taskID, !task.isEmpty { return "Select task \(task)" }
      if action.refresh == true { return "Refresh current view" }
      return "Update UI navigation"
    case "uitaskfilters":
      if let saved = action.applySavedFilter, !saved.isEmpty {
        return "Apply saved task filter '\(saved)'"
      }
      if let saveAs = action.saveFilterAs, !saveAs.isEmpty {
        return "Save task filter '\(saveAs)'"
      }
      return "Update task filters"
    case "uiopensheet":
      let sheet = action.sheet ?? "editor"
      if sheet == "editor", let kind = action.editorKind {
        return "Open \(kind) editor"
      }
      return "Open \(sheet) sheet"
    case "read":
      let kind = action.queryKind ?? "resource"
      let suffix =
        (action.id ?? action.project ?? "").isEmpty ? "" : " (\(action.id ?? action.project ?? ""))"
      return "Read \(kind)\(suffix)"
    case "mutate":
      let kind = action.mutationKind ?? "mutation"
      let suffix = (action.target ?? "").isEmpty ? "" : " (\(action.target ?? ""))"
      return "Mutate \(kind)\(suffix)"
    case "transfer":
      return "Transfer (\(action.transferAction ?? "file"))"
    case "cli":
      let args = (action.arguments ?? []).joined(separator: " ")
      return "Run agent-cli \(args)"
    case "shell", "command", "bash":
      let cmd = (action.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let preview = cmd.count <= 80 ? cmd : String(cmd.prefix(77)) + "..."
      return "Run shell: \(preview)"
    default:
      return "Action \(action.type)"
    }
  }

  private static func stepSignature(_ actions: [ChatAction]) -> String {
    actions.map { action in
      if let ro = idempotentReadOnlySignature(action) {
        return ro
      }
      let kind = normalize(action.type)
      let cmd = (action.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let dir = (action.directory ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let args = (action.arguments ?? []).joined(separator: "\u{1f}")
      let qk = action.queryKind ?? ""
      let qid = action.id ?? action.target ?? ""
      return "\(kind)|\(qk)|\(qid)|\(args)|\(dir)|\(cmd)"
    }.joined(separator: "\n")
  }

  private static func idempotentReadOnlySignature(_ action: ChatAction) -> String? {
    let kind = normalize(action.type)
    switch kind {
    case "read":
      guard let rawKind = action.queryKind, let resolved = resolveQueryKind(rawKind) else {
        return nil
      }
      let id = cleanEntityID(action.id ?? action.target ?? "")
      let scope = action.scope ?? ""
      let project = cleanEntityID(action.project ?? action.projectID ?? "")
      let assignee = cleanEntityID(action.assignee ?? "")
      let status = action.status ?? ""
      let cursor = action.cursor ?? ""
      let archived = action.archived ?? false
      let urgent = action.urgent ?? false
      let folder = action.folder ?? "received"
      let state = action.state ?? "all"
      let peer = cleanEntityID(action.peer ?? "")
      let limit = action.limit ?? 50
      let offset = action.offset.map(String.init) ?? ""
      let pubKind = action.publicationKind ?? ""
      return
        "read|\(resolved.rawValue)|\(id)|\(scope)|\(project)|\(assignee)|\(status)|\(cursor)|\(archived)|\(urgent)|\(folder)|\(state)|\(peer)|\(limit)|\(offset)|\(pubKind)"
    case "cli":
      guard let args = action.arguments,
        action.input == nil,
        (try? DirectCLICommand.classify(arguments: args)) == .read
      else { return nil }
      return "cli|" + args.joined(separator: "\u{1f}")
    case "shell", "command", "bash":
      let cmd = (action.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cmd.isEmpty, isLikelyReadOnlyShell(cmd, directory: action.directory) else {
        return nil
      }
      let dir = (action.directory ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return "shell|\(dir)|\(cmd)"
    default:
      return nil
    }
  }

  private static func canExecuteConcurrently(_ action: ChatAction, shellSupported: Bool) -> Bool {
    switch normalize(action.type) {
    case "read":
      return action.queryKind != nil
    case "cli":
      guard let args = action.arguments, action.input == nil else { return false }
      return (try? DirectCLICommand.classify(arguments: args)) == .read
    case "shell", "command", "bash":
      guard shellSupported,
        let raw = action.command?.trimmingCharacters(in: .whitespacesAndNewlines),
        !raw.isEmpty,
        isLikelyReadOnlyShell(raw, directory: action.directory),
        let risk = try? ChatCommandPolicy.classifyShell(command: raw, directory: action.directory),
        case .nonDestructive = risk
      else { return false }
      return true
    default:
      return false
    }
  }

  private static func deduplicatedStep(record: ChatActionRecord, priorStep: Int) -> ExecutedStep {
    var updated = record
    updated.state = "succeeded"
    let note =
      "Identical read-only query already succeeded in step \(priorStep) with no intervening state changes; reuse the result from step \(priorStep)."
    updated.detail = .object([
      "deduplicated_from_step": .integer(Int64(priorStep)),
      "note": .string(note),
    ])
    return ExecutedStep(
      record: updated,
      observation: .object([
        "action": .string(record.summary),
        "ok": .bool(true),
        "deduplicated_from_step": .integer(Int64(priorStep)),
        "note": .string(note),
      ]))
  }

  private static func isLikelyReadOnlyShell(_ command: String, directory: String? = nil) -> Bool {
    ChatCommandPolicy.isReadOnlyInspectionShell(command, directory: directory)
  }

  private static func mayMutateState(_ action: ChatAction) -> Bool {
    switch normalize(action.type) {
    case "mutate", "transfer":
      return true
    case "cli":
      guard let args = action.arguments else { return false }
      return (try? DirectCLICommand.classify(arguments: args)) != .read
    case "shell", "command", "bash":
      let cmd = (action.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return !isLikelyReadOnlyShell(cmd, directory: action.directory)
    default:
      return false
    }
  }

  private static func execute(
    _ action: ChatAction,
    record: ChatActionRecord,
    model: AppModel,
    onProgress: @MainActor (ChatActionRecord) -> Void
  ) async -> ExecutedStep {
    var updated = record
    do {
      let result: JSONValue
      switch normalize(action.type) {
      case "uinavigate":
        result = try await executeNavigate(action, model: model)
      case "uitaskfilters":
        result = try await executeTaskFilters(action, model: model)
      case "uiopensheet":
        result = try await executeOpenSheet(action, model: model)
      case "read":
        result = try await executeRead(action, model: model)
      case "mutate":
        let outcome = try await executeMutate(
          action, record: &updated, model: model, onProgress: onProgress)
        switch outcome {
        case .declined(let step): return step
        case .executed(let output, let opID):
          updated.operationID = opID
          result = output
        }
      case "transfer":
        result = try await executeTransfer(action, model: model)
      case "cli":
        let outcome = try await executeCLI(
          action, record: &updated, model: model, onProgress: onProgress)
        switch outcome {
        case .declined(let step): return step
        case .executed(let output, let category, let opID):
          updated.category = category
          updated.operationID = opID
          result = output
        }
      case "shell", "command", "bash":
        let outcome = try await executeShell(
          action, record: &updated, model: model, onProgress: onProgress)
        switch outcome {
        case .declined(let step): return step
        case .executed(let output, let exitCode):
          let obsSanitized = ChatRedactor.sanitize(
            output, maxArrayItems: 200, maxStringBytes: 32_768)
          updated.state = exitCode == 0 ? "succeeded" : "failed"
          updated.detail = ChatRedactor.sanitize(
            output, maxArrayItems: 40, maxStringBytes: 4_096)
          return ExecutedStep(
            record: updated,
            observation: .object([
              "action": .string(updated.summary),
              "ok": .bool(exitCode == 0),
              "data": obsSanitized,
            ]))
        }
      default:
        throw CLIFailure.invalid("Unsupported chat action type '\(action.type)'.")
      }
      let obsSanitized = ChatRedactor.sanitize(
        result, maxArrayItems: 200, maxStringBytes: 32_768)
      updated.state = "succeeded"
      updated.detail = ChatRedactor.sanitize(
        result, maxArrayItems: 40, maxStringBytes: 4_096)
      return ExecutedStep(
        record: updated,
        observation: .object([
          "action": .string(updated.summary),
          "ok": .bool(true),
          "operation_id": updated.operationID.map(JSONValue.string) ?? .null,
          "data": obsSanitized,
        ]))
    } catch {
      let fault =
        (error as? CLIFailure) ?? CLIFailure(code: "internal", message: error.localizedDescription)
      updated.state =
        fault.code == "prerequisite" || fault.code == "permission-denied"
        ? "blocked" : "failed"
      let errorDetail: JSONValue = .object([
        "code": .string(fault.code),
        "message": .string(fault.message),
      ])
      updated.detail = errorDetail
      return ExecutedStep(
        record: updated,
        observation: .object([
          "action": .string(updated.summary),
          "ok": .bool(false),
          "error": errorDetail,
        ]))
    }
  }

  private static func executeNavigate(_ action: ChatAction, model: AppModel) async throws
    -> JSONValue
  {
    if action.back == true {
      model.goBack()
    }
    if let rawEntity = action.entityID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawEntity.isEmpty
    {
      let cleaned = cleanEntityID(rawEntity)
      guard let reference = EntityReference(id: cleaned) else {
        throw CLIFailure.invalid("'\(rawEntity)' is not a valid Foundation entity ID.")
      }
      model.openReference(reference)
    }
    if let rawSection = action.section?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawSection.isEmpty
    {
      guard let section = resolveSection(rawSection) else {
        throw CLIFailure.invalid("Unknown UI section '\(rawSection)'.")
      }
      model.section = section
    }
    if let taskID = action.taskID, !taskID.isEmpty {
      model.selectedTaskID = cleanEntityID(taskID)
      if action.section == nil { model.section = .tasks }
    }
    if let taskTab = action.taskTab, !taskTab.isEmpty {
      model.taskTab = taskTab
    }
    if let roomFilter = action.roomFilter,
      ["all", "direct", "group", "project"].contains(roomFilter)
    {
      model.roomFilter = roomFilter
      if action.section == nil { model.section = .messages }
    }
    if let roomID = action.roomID, !roomID.isEmpty {
      model.selectedRoomID = cleanEntityID(roomID)
      if action.section == nil { model.section = .messages }
    }
    if let messageID = action.messageID, !messageID.isEmpty {
      let cleaned = cleanEntityID(messageID)
      model.selectedMessageID = cleaned
      if action.section == nil { model.section = .messages }
    }
    if let agentID = action.agentID, !agentID.isEmpty {
      model.selectedAgentID = cleanEntityID(agentID)
      if action.section == nil { model.section = .agents }
    }
    if let projectID = action.projectID, !projectID.isEmpty {
      model.selectedProjectID = cleanEntityID(projectID)
      if action.section == nil { model.section = .projects }
    }
    if let diagID = action.diagnosticsAgentID, !diagID.isEmpty {
      model.openAgentDiagnostics(cleanEntityID(diagID))
    }
    if let noteScope = action.noteScope, ["company", "project", "agent"].contains(noteScope) {
      model.noteScope = noteScope
      if let noteTarget = action.noteTarget {
        model.noteTarget = noteScope == "company" ? "" : cleanEntityID(noteTarget)
      }
      if action.section == nil { model.section = .notes }
    }
    if action.refresh == true {
      await model.refreshCurrent()
    }
    if let currentSection = model.section {
      model.onChatNavigate?(currentSection)
    }
    return .object([
      "section": .string(model.section?.rawValue ?? ""),
      "selected_task_id": model.selectedTaskID.map(JSONValue.string) ?? .null,
      "selected_message_id": model.selectedMessageID.map(JSONValue.string) ?? .null,
      "selected_agent_id": model.selectedAgentID.map(JSONValue.string) ?? .null,
      "selected_project_id": model.selectedProjectID.map(JSONValue.string) ?? .null,
    ])
  }

  private static func executeTaskFilters(_ action: ChatAction, model: AppModel) async throws
    -> JSONValue
  {
    let store = model.preview ? UserDefaults(suiteName: "FoundationTaskPreview") : .standard
    let key = "foundation.tasks.filters.\(model.actor?.id ?? "offline")"
    var saved: [SavedTaskFilter] =
      store?.data(forKey: key).flatMap {
        try? JSONDecoder().decode([SavedTaskFilter].self, from: $0)
      }
      ?? []

    if let applyName = action.applySavedFilter?.trimmingCharacters(in: .whitespacesAndNewlines),
      !applyName.isEmpty
    {
      guard
        let match = saved.first(where: {
          $0.name.caseInsensitiveCompare(applyName) == .orderedSame
        })
      else {
        throw CLIFailure(code: "not-found", message: "No saved task filter named '\(applyName)'.")
      }
      model.taskFilters = match.filters
    }
    if let project = action.project { model.taskFilters.project = project }
    if let status = action.status { model.taskFilters.status = status }
    if let mine = action.mine { model.taskFilters.mine = mine }
    if let assignee = action.assignee {
      model.taskFilters.assignee = assignee
      if !assignee.isEmpty && action.mine == nil { model.taskFilters.mine = false }
    }
    if let archived = action.archived { model.taskFilters.archived = archived }
    if let search = action.search { model.taskFilters.search = search }
    if let viewMode = action.viewMode {
      let resolved: String
      if viewMode.caseInsensitiveCompare("board") == .orderedSame {
        resolved = TaskViewMode.board.rawValue
      } else if viewMode.caseInsensitiveCompare("focus") == .orderedSame {
        resolved = TaskViewMode.focus.rawValue
      } else {
        resolved = TaskViewMode.list.rawValue
      }
      UserDefaults.standard.set(resolved, forKey: "foundation.tasks.viewMode")
    }
    if let saveAs = action.saveFilterAs?.trimmingCharacters(in: .whitespacesAndNewlines),
      !saveAs.isEmpty
    {
      if let idx = saved.firstIndex(where: { $0.name == saveAs }) {
        saved[idx].filters = model.taskFilters
      } else {
        saved.append(SavedTaskFilter(name: saveAs, filters: model.taskFilters))
      }
      if let encoded = try? JSONEncoder().encode(saved) { store?.set(encoded, forKey: key) }
    }
    if let deleteName = action.deleteSavedFilter?.trimmingCharacters(in: .whitespacesAndNewlines),
      !deleteName.isEmpty
    {
      saved.removeAll { $0.name.caseInsensitiveCompare(deleteName) == .orderedSame }
      if let encoded = try? JSONEncoder().encode(saved) { store?.set(encoded, forKey: key) }
    }

    let query = model.taskFilters.query(actorID: model.actor?.id)
    await model.load(query)
    let matched = model.taskFilters.matching(model.resource(query).items)
    return .object([
      "project": .string(model.taskFilters.project),
      "status": .string(model.taskFilters.status),
      "assignee": .string(model.taskFilters.assignee),
      "mine": .bool(model.taskFilters.mine),
      "archived": .bool(model.taskFilters.archived),
      "search": .string(model.taskFilters.search),
      "matching_loaded_count": .integer(Int64(matched.count)),
    ])
  }

  private static func executeOpenSheet(_ action: ChatAction, model: AppModel) async throws
    -> JSONValue
  {
    let kind = normalize(action.sheet ?? "editor")
    switch kind {
    case "editor":
      guard let rawEditor = action.editorKind, let editorKind = resolveEditorKind(rawEditor) else {
        throw CLIFailure.invalid("Specify a valid editor_kind to open an editor sheet.")
      }
      let target = cleanEntityID(action.target ?? action.id ?? "")
      var basis = action.basis
      if basis == nil {
        basis = try? await resolveSheetBasis(
          editorKind: editorKind, target: target, scope: action.scope, model: model)
      }
      model.editor = EditorRequest(editorKind, target: target, basis: basis)
      return .object([
        "opened_sheet": .string("editor"),
        "editor_kind": .string(editorKind.rawValue),
        "target": .string(target),
      ])

    case "announcement":
      let scope = action.scope ?? "global"
      let project = cleanEntityID(action.project ?? action.projectID ?? "")
      model.announcement = AnnouncementRequest(scope: scope, project: project)
      return .object([
        "opened_sheet": .string("announcement"),
        "scope": .string(scope),
        "project": .string(project),
      ])

    case "addagent":
      var draft = AgentAdditionDraft()
      if let name = action.name { draft.name = name }
      if let host = action.host { draft.host = host }
      if let user = action.user { draft.user = user }
      if let port = action.port { draft.port = port }
      if let identityFile = action.identityFile { draft.identityFile = identityFile }
      if let viaFoundation = action.viaFoundation { draft.viaFoundation = viaFoundation }
      model.agentAddition = AgentAdditionRequest(draft: draft)
      return .object([
        "opened_sheet": .string("add_agent"),
        "awaiting_human_input": .bool(true),
        "note": .string(
          "The Add Agent sheet is now open with the prefilled fields. Finish this chat turn (actions=[], done=true) so Founder can authorize and enter SSH credentials in the protected terminal."
        ),
      ])

    case "sharing":
      let target = cleanEntityID(action.target ?? action.agentID ?? "")
      let mode = action.mode ?? "tmux"
      guard !target.isEmpty, ["tmux", "vnc"].contains(mode) else {
        throw CLIFailure.invalid(
          "Sharing viewer requires a target agent ID and mode 'tmux' or 'vnc'.")
      }
      model.sharingHelp = SharingPresentation(target: target, mode: mode)
      return .object([
        "opened_sheet": .string("sharing"),
        "target": .string(target),
        "mode": .string(mode),
      ])

    case "humanhelp":
      let messageID = cleanEntityID(action.messageID ?? action.target ?? action.id ?? "")
      guard !messageID.isEmpty else {
        throw CLIFailure.invalid("Provide message_id to open a structured human-help session.")
      }
      let message = try await model.readInChat(ReadQuery(.message, id: messageID))
      await model.beginHumanHelp(message)
      return .object([
        "opened_sheet": .string("human_help"),
        "message_id": .string(messageID),
      ])

    default:
      throw CLIFailure.invalid("Unknown UI sheet '\(action.sheet ?? "")'.")
    }
  }

  private static func resolveSheetBasis(
    editorKind: EditorKind, target: String, scope: String?, model: AppModel
  ) async throws -> JSONValue? {
    switch editorKind {
    case .taskEdit, .taskAssign, .taskProvider, .taskWorkspace, .taskStatus, .taskApprove,
      .taskVerify, .taskStop, .taskWithdraw, .taskArchive:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.task, id: target))
    case .reply, .messageReceipt, .requestReport:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.message, id: target))
    case .commentEdit, .mention:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.entry, id: target))
    case .projectEdit:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.project, id: target))
    case .mode, .status:
      let id = target.isEmpty ? (model.actor?.id ?? "") : target
      guard !id.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.agent, id: id))
    case .preferences:
      if target.isEmpty { return try await model.readInChat(ReadQuery(.preferences)) }
      return try await model.readInChat(ReadQuery(.agent, id: target))
    case .usageReset:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.usage, id: target))
    case .note:
      let noteScope = scope ?? model.noteScope
      let noteTarget = noteScope == "company" ? "" : (target.isEmpty ? model.noteTarget : target)
      return try await model.readInChat(ReadQuery(.note, id: noteTarget, scope: noteScope))
    case .knowledge:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.knowledgeItem, id: target))
    case .publicationEdit:
      guard !target.isEmpty else { return nil }
      return try await model.readInChat(ReadQuery(.publication, id: target))
    default:
      return nil
    }
  }

  private static func executeRead(_ action: ChatAction, model: AppModel) async throws -> JSONValue {
    guard let rawKind = action.queryKind, let kind = resolveQueryKind(rawKind) else {
      throw CLIFailure.invalid("Specify a valid query_kind for read.")
    }
    let query = ReadQuery(
      kind,
      id: cleanEntityID(action.id ?? action.target ?? ""),
      scope: action.scope ?? "",
      project: cleanEntityID(action.project ?? action.projectID ?? ""),
      assignee: cleanEntityID(action.assignee ?? ""),
      status: action.status ?? "",
      cursor: action.cursor ?? "",
      archived: action.archived ?? false,
      urgent: action.urgent ?? false,
      folder: action.folder ?? "received",
      state: action.state ?? "all",
      peer: cleanEntityID(action.peer ?? ""),
      limit: action.limit ?? 50,
      offset: action.offset,
      publicationKind: action.publicationKind,
      start: action.start,
      end: action.end)
    if kind == .provider && !query.id.isEmpty {
      return try await model.runCLIReadInChat(
        arguments: ["provider", "status", "--provider", query.id])
    }
    return try await model.readInChat(query)
  }

  private enum ConfirmableMutateOutcome {
    case executed(JSONValue, String)
    case declined(ExecutedStep)
  }

  private enum ConfirmableCLIOutcome {
    case executed(JSONValue, String, String?)
    case declined(ExecutedStep)
  }

  private enum ConfirmableShellOutcome {
    case executed(JSONValue, Int64)
    case declined(ExecutedStep)
  }

  private static func declinedStep(record: ChatActionRecord, reason: String) -> ExecutedStep {
    var updated = record
    updated.state = "declined"
    let detail: JSONValue = .object([
      "code": .string("declined"),
      "message": .string(reason),
    ])
    updated.detail = detail
    return ExecutedStep(
      record: updated,
      observation: .object([
        "action": .string(updated.summary),
        "ok": .bool(false),
        "declined": .bool(true),
        "error": detail,
      ]))
  }

  private static func executeMutate(
    _ action: ChatAction,
    record: inout ChatActionRecord,
    model: AppModel,
    onProgress: @MainActor (ChatActionRecord) -> Void
  ) async throws -> ConfirmableMutateOutcome {
    guard let rawKind = action.mutationKind, let kind = resolveMutationKind(rawKind) else {
      throw CLIFailure.invalid("Specify a valid mutation_kind for mutate.")
    }
    let target = cleanEntityID(action.target ?? action.id ?? "")
    let mutation = Mutation(
      kind, target: target, body: action.body ?? .object([:]), revision: action.revision,
      inspectionID: action.inspectionID)
    if mutation.requiresProtectedTerminal {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "'\(kind.rawValue)' requires a protected human viewer; use ui_open_sheet ('add_agent', 'sharing', or 'human_help') instead."
      )
    }
    _ = try await model.requireChatWriteAuthority(for: mutation)
    if case .requiresConfirmation(let reason) = ChatCommandPolicy.classifyMutation(mutation) {
      record.state = "awaiting-confirmation"
      onProgress(record)
      let previewArgs = (try? mutation.arguments().joined(separator: " ")) ?? kind.rawValue
      let approved = await model.requestChatConfirmation(
        ChatPendingConfirmation(
          title: "Confirm destructive Foundation action",
          summary: record.summary,
          commandPreview: "agent-cli " + previewArgs,
          directory: target.isEmpty ? nil : "Target: \(model.name(for: target)) (\(target))",
          reason: reason))
      try Task.checkCancellation()
      guard approved else {
        return .declined(
          declinedStep(
            record: record,
            reason:
              "Founder declined confirmation for '\(record.summary)'. Do not retry unless explicitly requested."
          ))
      }
      record.state = "running"
      onProgress(record)
    }
    let proposal = try await model.performFromChat(mutation)
    return .executed(
      .object([
        "operation_id": .string(proposal.id),
        "state": .string(proposal.state.rawValue),
        "result": proposal.result ?? .null,
        "warnings": .array((proposal.warnings ?? []).map(JSONValue.string)),
      ]),
      proposal.id
    )
  }

  private static func executeTransfer(_ action: ChatAction, model: AppModel) async throws
    -> JSONValue
  {
    switch normalize(action.transferAction ?? "") {
    case "upload":
      _ = try await model.requireChatWriteAuthority()
      guard let path = action.path, path.hasPrefix("/"), !path.contains("\0") else {
        throw CLIFailure.invalid("Provide an absolute local file path for upload.")
      }
      let mediaType = action.mediaType ?? "application/octet-stream"
      return try await model.uploadFile(
        source: URL(fileURLWithPath: path),
        mediaType: mediaType,
        recipient: cleanEntityID(action.recipient ?? ""),
        deleteAfterDownload: action.deleteAfterDownload ?? false)

    case "download":
      _ = try await model.requireChatWriteAuthority()
      let fileID = cleanEntityID(action.fileID ?? action.id ?? action.target ?? "")
      guard !fileID.isEmpty else {
        throw CLIFailure.invalid("Provide file_id to download a Foundation file.")
      }
      let rawFile = try await model.readInChat(ReadQuery(.file, id: fileID))
      let attachment = try FileAttachment(rawFile)
      let url = try await model.downloadFile(attachment)
      return .object([
        "file_id": .string(attachment.id),
        "saved_filename": .string(url.lastPathComponent),
      ])

    case "resume":
      _ = try await model.requireChatWriteAuthority()
      let journalID = action.journalID ?? action.id ?? ""
      guard let journal = model.transferJournals.first(where: { $0.id == journalID }) else {
        throw CLIFailure(code: "not-found", message: "No retained transfer journal '\(journalID)'.")
      }
      try await model.resumeTransfer(journal)
      return .object(["resumed_journal_id": .string(journalID)])

    case "replayproposal":
      _ = try await model.requireChatWriteAuthority()
      let proposalID = action.proposalID ?? action.id ?? ""
      guard let proposal = model.unresolved.first(where: { $0.id == proposalID }) else {
        throw CLIFailure(
          code: "not-found", message: "No unresolved proposal '\(proposalID)' to replay.")
      }
      try await model.replay(proposal)
      let refreshed = model.proposals.first(where: { $0.id == proposalID })
      return .object([
        "operation_id": .string(proposalID),
        "state": .string(refreshed?.state.rawValue ?? "replayed"),
        "result": refreshed?.result ?? .null,
      ])

    case "inspectprotected":
      let proposalID = action.proposalID ?? action.id ?? ""
      guard let proposal = model.proposals.first(where: { $0.id == proposalID }) else {
        throw CLIFailure(code: "not-found", message: "No retained proposal '\(proposalID)'.")
      }
      return try await model.inspectProtected(proposal)

    default:
      throw CLIFailure.invalid(
        "Choose transfer_action: upload, download, resume, replay_proposal, or inspect_protected.")
    }
  }

  private static func executeCLI(
    _ action: ChatAction,
    record: inout ChatActionRecord,
    model: AppModel,
    onProgress: @MainActor (ChatActionRecord) -> Void
  ) async throws -> ConfirmableCLIOutcome {
    guard let arguments = action.arguments, !arguments.isEmpty else {
      throw CLIFailure.invalid("Provide a nonempty 'arguments' array for agent-cli execution.")
    }
    let classification = try DirectCLICommand.classify(
      arguments: arguments, hasInput: action.input != nil)
    switch classification {
    case .read:
      let data = try await model.runCLIReadInChat(arguments: arguments)
      return .executed(data, "cli", nil)
    case .write:
      let mutation = Mutation.cliCommand(
        arguments: arguments, input: action.input, revision: action.expectedRevision)
      _ = try await model.requireChatWriteAuthority(for: mutation)
      if case .requiresConfirmation(let reason) = ChatCommandPolicy.classifyMutation(mutation) {
        record.state = "awaiting-confirmation"
        onProgress(record)
        let approved = await model.requestChatConfirmation(
          ChatPendingConfirmation(
            title: "Confirm destructive CLI command",
            summary: record.summary,
            commandPreview: "agent-cli " + arguments.joined(separator: " "),
            reason: reason))
        try Task.checkCancellation()
        guard approved else {
          return .declined(
            declinedStep(
              record: record,
              reason:
                "Founder declined confirmation for 'agent-cli \(arguments.joined(separator: " "))'. Do not retry unless explicitly requested."
            ))
        }
        record.state = "running"
        onProgress(record)
      }
      let proposal = try await model.performFromChat(mutation)
      return .executed(
        .object([
          "operation_id": .string(proposal.id),
          "state": .string(proposal.state.rawValue),
          "result": proposal.result ?? .null,
          "warnings": .array((proposal.warnings ?? []).map(JSONValue.string)),
        ]),
        "cli",
        proposal.id
      )
    case .protectedUI(let guidance):
      throw CLIFailure(code: "prerequisite", message: guidance)
    case .unsupported(let reason):
      throw CLIFailure.invalid(reason)
    }
  }

  private static func executeShell(
    _ action: ChatAction,
    record: inout ChatActionRecord,
    model: AppModel,
    onProgress: @MainActor (ChatActionRecord) -> Void
  ) async throws -> ConfirmableShellOutcome {
    guard model.chatShellSupported else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Local OS shell commands are available on macOS only. Use 'read', 'mutate', or 'cli' actions on iOS."
      )
    }
    guard let rawCommand = action.command?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawCommand.isEmpty
    else {
      throw CLIFailure.invalid("Provide a nonempty 'command' string for shell execution.")
    }
    let risk = try ChatCommandPolicy.classifyShell(command: rawCommand, directory: action.directory)
    switch risk {
    case .forbidden(let reason):
      throw CLIFailure(code: "permission-denied", message: reason)
    case .requiresConfirmation(let reason):
      record.state = "awaiting-confirmation"
      onProgress(record)
      let approved = await model.requestChatConfirmation(
        ChatPendingConfirmation(
          title: "Confirm destructive command",
          summary: record.summary,
          commandPreview: rawCommand,
          directory: action.directory.flatMap { $0.isEmpty ? nil : "Directory: \($0)" },
          reason: reason))
      try Task.checkCancellation()
      guard approved else {
        return .declined(
          declinedStep(
            record: record,
            reason:
              "Founder declined confirmation for shell command '\(rawCommand)'. Do not retry unless explicitly requested."
          ))
      }
      record.state = "running"
      onProgress(record)
    case .nonDestructive:
      break
    }
    let output = try await model.runShellInChat(command: rawCommand, directory: action.directory)
    let exitCode = output["exit_status"]?.integer ?? 0
    return .executed(output, exitCode)
  }

  private static func normalize(_ value: String) -> String {
    value.lowercased().filter { $0.isLetter || $0.isNumber }
  }

  private static func cleanEntityID(_ value: String) -> String {
    var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("@{"), trimmed.hasSuffix("}") {
      trimmed = String(trimmed.dropFirst(2).dropLast())
    } else if trimmed.hasPrefix("@"), trimmed != "@me" {
      trimmed = String(trimmed.dropFirst())
    }
    return trimmed
  }

  private static func resolveSection(_ raw: String) -> WorkspaceSection? {
    if let exact = WorkspaceSection(rawValue: raw) { return exact }
    let key = normalize(raw)
    if let match = WorkspaceSection.allCases.first(where: {
      normalize($0.rawValue) == key || normalize($0.title) == key
    }) {
      return match
    }
    switch key {
    case "filestransfers", "transfers", "sharedfiles": return .files
    case "diaries", "skills", "ideas", "diariesskillsideas": return .publications
    case "activitymentions", "mentions": return .activity
    case "localknowledge": return .knowledge
    case "workspacesinventory", "inventory": return .workspaces
    case "providerspreferences", "preferences": return .providers
    case "sessionsassistance", "assistance": return .sessions
    case "founderdevices": return .devices
    case "diagnosticsmaintenance", "agentdiagnostics": return .diagnostics
    case "creditusage", "credits", "usage": return .usage
    case "connectionsettings": return .connection
    default: return nil
    }
  }

  private static func resolveEditorKind(_ raw: String) -> EditorKind? {
    if let exact = EditorKind(rawValue: raw) { return exact }
    let key = normalize(raw)
    let all: [EditorKind] = [
      .message, .reply, .messageRead, .messageReceipt, .requestReport,
      .taskCreate, .taskEdit, .taskAssign, .taskProvider, .taskWorkspace, .taskStatus,
      .taskApprove, .taskVerify, .taskStop, .taskWithdraw, .taskArchive,
      .comment, .commentEdit, .worklog, .note, .knowledge, .projectCreate, .projectEdit,
      .status, .mode, .preferences, .mention, .workspaceBind, .workspaceEnable, .workspaceDisable,
      .signInRequest, .modelRequest, .usageReset, .publicationCreate, .publicationEdit,
    ]
    return all.first { normalize($0.rawValue) == key }
  }

  private static func resolveQueryKind(_ raw: String) -> ReadQuery.Kind? {
    if let exact = ReadQuery.Kind(rawValue: raw) { return exact }
    let key = normalize(raw)
    return ReadQuery.Kind.allCases.first { normalize($0.rawValue) == key }
  }

  private static func resolveMutationKind(_ raw: String) -> Mutation.Kind? {
    if let exact = Mutation.Kind(rawValue: raw) { return exact }
    let key = normalize(raw)
    return Mutation.Kind.allCases.first { normalize($0.rawValue) == key }
  }
}
