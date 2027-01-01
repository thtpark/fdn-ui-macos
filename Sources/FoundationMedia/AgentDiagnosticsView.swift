import FoundationCore
import SwiftUI

public struct AgentDiagnosticsBrowser: View {
  @Bindable var model: AppModel
  let controlsEnabled: Bool
  @State private var lookup = ""

  public init(model: AppModel, controlsEnabled: Bool = true) {
    self.model = model
    self.controlsEnabled = controlsEnabled
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Text("Agent diagnostics").font(.title2.bold())
      Picker(
        "Agent",
        selection: Binding(
          get: { model.selectedDiagnosticsAgentID ?? "" },
          set: { model.selectedDiagnosticsAgentID = $0.isEmpty ? nil : $0 })
      ) {
        Text("Choose an agent").tag("")
        ForEach(model.diagnosticAgents, id: \.id) { agent in
          Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
        }
      }.accessibilityIdentifier("diagnostics-agent-picker")
      DisclosureGroup("Open an exact agent ID") {
        HStack {
          TextField("Agent ID", text: $lookup).textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("diagnostics-agent-id")
          Button("Open") {
            let id = lookup.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EntityReference(id: id)?.kind == .agent else {
              model.notice = "Choose a complete existing agent ID."
              return
            }
            model.selectedDiagnosticsAgentID = id
          }
        }
      }
      if let id = model.selectedDiagnosticsAgentID {
        AgentDiagnosticsPanel(model: model, agentID: id, controlsEnabled: controlsEnabled).id(id)
      } else {
        Text(
          "Choose any permitted agent. Saved observations remain readable when the target or connection is offline."
        )
        .foregroundStyle(.secondary)
      }
    }.padding(24).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity)
      .task(id: model.settings) { await model.loadDiagnosticCache() }
  }
}

public struct AgentDiagnosticsPanel: View {
  let model: AppModel
  let agentID: String
  let controlsEnabled: Bool
  @State private var action: Mutation.Kind?
  @State private var reason = ""
  @State private var localModelFamily = "qwen3.8:27b"
  @State private var localModelQuantized = true
  @State private var localModelQuantization = "auto"
  @State private var localModelSetPreference = true
  @State private var observed: [ReadQuery] = []
  @State private var reconciling: Proposal?
  @State private var renderedAt = ContinuousClock.now
  @Environment(\.scenePhase) private var scenePhase

  public init(model: AppModel, agentID: String, controlsEnabled: Bool = true) {
    self.model = model
    self.agentID = agentID
    self.controlsEnabled = controlsEnabled
  }

  private var actions: [Proposal] { model.diagnosticActions(agentID) }
  private var queries: [ReadQuery] {
    [ReadQuery(.diagnostics, id: agentID)]
      + actions.prefix(8).compactMap {
        $0.result?["id"]?.string.map { ReadQuery(.operation, id: $0) }
      }
  }
  private var controlsAvailable: Bool {
    controlsEnabled && scenePhase == .active && model.founderAgentControlsAvailable
  }
  private var freshRecoveryFence: RecoverableSessionFence? {
    model.freshRecoverableFence(agentID, at: renderedAt)
  }
  private var activeRecoveryConfirmation: SessionRecoveryConfirmation? {
    model.openSessionRecoveryConfirmation(for: agentID, at: renderedAt)
  }
  private var targetDisplayName: String {
    if let value = model.resource(ReadQuery(.diagnostics, id: agentID)).value,
      let name = value["name"]?.string, !name.isEmpty
    {
      return name
    }
    return model.cachedDiagnostics(agentID)?.name ?? model.name(for: agentID)
  }
  private var isConfirmationPresented: Binding<Bool> {
    Binding(
      get: {
        guard let current = action else { return false }
        if current == .sessionRepair {
          return activeRecoveryConfirmation != nil
        }
        return true
      },
      set: { presented in
        if !presented && action != nil {
          cancelConfirmation()
        }
      }
    )
  }
  private var unresolved: Bool {
    actions.contains { [.prepared, .sending, .uncertain].contains($0.state) }
  }
  private var pendingRestart: Bool {
    actions.contains {
      guard $0.mutation.kind != .diagnosticRefresh, let value = model.diagnosticOperation($0),
        let operation = try? AgentControlOperation(value)
      else { return false }
      return !operation.terminal && model.diagnosticRemainingSeconds(value, at: renderedAt) > 0
    }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      if let failure = model.diagnosticCacheFailure { problem(failure) }
      if !model.connected {
        Label(
          "Offline - showing only saved observations for the original identity.",
          systemImage: "wifi.slash"
        )
        .foregroundStyle(.orange).accessibilityIdentifier("diagnostics-offline")
      }
      if model.canReadDiagnostics(agentID) {
        savedDiagnostics
        if model.actor?.founder == true { controls }
        operationHistory
      } else {
        Text(
          "Diagnostics are private to Founder or the agent itself. Connect with the authorized identity to retrieve this agent."
        )
        .foregroundStyle(.secondary)
      }
    }.textSelection(.enabled)
      .task(id: model.connected) {
        await model.loadDiagnosticCache()
        if model.connected && model.canReadDiagnostics(agentID) {
          await model.load(ReadQuery(.diagnostics, id: agentID))
        }
      }
      .task(id: queries) {
        syncObservation()
        if model.connected {
          for query in queries.dropFirst() { await model.load(query) }
        }
      }
      .task(id: model.pendingAgentControl) {
        if let requested = model.pendingAgentControl {
          model.pendingAgentControl = nil
          if model.actor?.founder == true {
            begin(requested)
          }
        }
      }
      .task(id: model.connected && scenePhase == .active) {
        guard model.connected && scenePhase == .active else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch is CancellationError {
            return
          } catch {
            model.notice = error.localizedDescription
            return
          }
          renderedAt = .now
          if model.invalidateStaleSessionRecoveryConfirmations(at: renderedAt).contains(agentID),
            action == .sessionRepair
          {
            action = nil
            reason = ""
          }
        }
      }
      .onChange(of: model.connected) { _, _ in syncObservation() }
      .onChange(of: model.openSessionRecoveryConfirmations[agentID]) { _, current in
        if action == .sessionRepair && current == nil {
          action = nil
          reason = ""
        }
      }
      .onDisappear {
        for query in observed { model.releaseObservation(query) }
        observed = []
      }
      .sheet(isPresented: isConfirmationPresented) {
        confirmation
      }
      .confirmationDialog(
        "Reconcile the original submission?",
        isPresented: Binding(get: { reconciling != nil }, set: { if !$0 { reconciling = nil } })
      ) {
        if let proposal = reconciling {
          Button("Replay the exact original operation") {
            Task {
              do { try await model.replay(proposal) } catch {
                model.notice = error.localizedDescription
              }
              reconciling = nil
            }
          }
        }
        Button("Cancel", role: .cancel) { reconciling = nil }
      } message: {
        Text(
          "This reuses the original operation, target and input. It does not grant another reset or restart after uncertain effects."
        )
      }
  }

  @ViewBuilder private var savedDiagnostics: some View {
    let state = model.resource(ReadQuery(.diagnostics, id: agentID))
    if let failure = state.failure {
      problem(failure)
      if state.value != nil {
        Text("Showing the last saved diagnostic.").font(.caption).foregroundStyle(.secondary)
      }
    }
    if state.initialLoading { ProgressView("Loading saved diagnostics...") }
    let value = state.value ?? model.cachedDiagnostics(agentID)?.value
    if let value {
      switch Result(catching: { try AgentDiagnosticsRecord(value, agentID: agentID) }) {
      case .success(let record): diagnostic(record)
      case .failure(let error): problem(error.localizedDescription)
      }
    } else {
      Text("No saved diagnostic is available for this agent. Missing data is not a healthy state.")
        .foregroundStyle(.secondary).accessibilityIdentifier("diagnostics-missing")
    }
  }

  private func diagnostic(_ record: AgentDiagnosticsRecord) -> some View {
    let value = record.value
    return VStack(alignment: .leading, spacing: 16) {
      Text(record.name).font(.title3.bold())
      HStack {
        Label(value["state"]?.string ?? "Unknown", systemImage: "stethoscope")
          .font(.headline)
        if value["stale"]?.boolean == true {
          Label("Stale observations", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange).accessibilityIdentifier("diagnostics-stale")
        }
      }
      LabeledContent("Authoritative mode", value: value["mode"]?.string ?? "Unknown")
      if let reason = value["reason"]?.string, !reason.isEmpty {
        let state = value["state"]?.string ?? ""
        let formattedReason =
          (state == "healthy" && reason == "idle-observed")
          ? "Healthy — idle, ready for work"
          : reason
        LabeledContent("Status detail") { EntityText(formattedReason) }
      }
      if let next = value["next_action"]?.string, !next.isEmpty,
        !(value["state"]?.string == "healthy" && value["reason"]?.string == "idle-observed")
      {
        Text("Next action").font(.headline)
        EntityText(next)
      }
      diagnosticTime(value["observed_at"]?.integer, "Server diagnosis at")
      diagnosticTime(value["last_seen"]?.integer, "Last heartbeat received by server")
      diagnosticTime(value["received_at"]?.integer, "Health report received by server")
      LabeledContent("Pending replies", value: value["pending_replies"]?.display ?? "Unknown")
      diagnosticTime(value["oldest_reply_at"]?.integer, "Oldest pending reply")
      if let health = value["health"], health != .null {
        Divider()
        Text("Last reported worker health").font(.headline)
        healthContent(health)
      } else {
        Text(
          "No worker health report has been received. The server cannot infer a healthy runtime."
        )
        .foregroundStyle(.secondary)
      }
      if let incident = value["incident"], incident != .null {
        Divider()
        if incident["state"]?.string == "resolved" {
          DisclosureGroup("Last resolved incident") {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(["kind", "state", "reason", "next_action"], id: \.self) { key in
                if let text = incident[key]?.string {
                  LabeledContent(
                    key.replacingOccurrences(of: "_", with: " ").capitalized, value: text)
                }
              }
              diagnosticTime(incident["since"]?.integer, "Incident started")
              diagnosticTime(incident["resolved_at"]?.integer, "Incident resolved")
            }.padding(.top, 6)
          }
        } else {
          Text("Active health incident").font(.headline).foregroundStyle(.orange)
          ForEach(["kind", "state", "reason", "next_action"], id: \.self) { key in
            if let text = incident[key]?.string {
              LabeledContent(
                key.replacingOccurrences(of: "_", with: " ").capitalized, value: text)
            }
          }
          diagnosticTime(incident["since"]?.integer, "Incident started")
          diagnosticTime(incident["resolved_at"]?.integer, "Incident resolved")
        }
      }
      TaskRecordDisclosure(value: value, title: "Complete safe diagnostic record")
    }.padding(16).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func healthContent(_ health: JSONValue) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(
        [
          "phase", "activity", "mode", "provider", "preferred_provider", "model",
          "provider_version", "authentication", "blocker",
        ], id: \.self
      ) { key in
        let text = health[key]?.string ?? ""
        LabeledContent(key.replacingOccurrences(of: "_", with: " ").capitalized) {
          EntityText(text.isEmpty ? "Not observed" : text)
        }
      }
      LabeledContent("Pending reports", value: health["pending_reports"]?.display ?? "Unknown")
      if let task = health["task_id"]?.string {
        LabeledContent("Current task") { EntityLink(task) }
      }
      ForEach(
        [
          ("observed_at", "Worker observation (target clock)"),
          ("authentication_observed_at", "Authentication observation (target clock)"),
          ("phase_started_at", "Phase started (target clock)"),
          ("deadline_at", "Phase deadline (target clock)"),
          ("step_started_at", "Controller step started (target clock)"),
          ("step_finished_at", "Controller step finished (target clock)"),
          ("last_progress_at", "Last actual progress (target clock)"),
          ("last_action_at", "Last action (target clock)"),
          ("blocked_since_at", "Blocked since (target clock)"),
        ], id: \.0
      ) { key, label in diagnosticTime(health[key]?.integer, label) }
      Text(
        "Heartbeats and idle polling show liveness, not work progress. Provider sign-in is separate from task, retry and session fences."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let problems = health["problems"]?.array, !problems.isEmpty {
        let activeProblems = problems.filter { ($0["resolved_at"]?.integer ?? 0) <= 0 }
        let resolvedProblems = problems.filter { ($0["resolved_at"]?.integer ?? 0) > 0 }
        if !activeProblems.isEmpty {
          Text("Active component problems").font(.headline)
          ForEach(Array(activeProblems.enumerated()), id: \.offset) { _, problem in
            VStack(alignment: .leading, spacing: 4) {
              Text(
                "\(problem["component"]?.string ?? "Unknown component"): \(problem["code"]?.string ?? "Unknown code")"
              )
              diagnosticTime(problem["first_seen_at"]?.integer, "First seen")
              diagnosticTime(problem["last_seen_at"]?.integer, "Last seen")
            }
          }
        }
        if !resolvedProblems.isEmpty {
          DisclosureGroup("Resolved component checks (\(resolvedProblems.count))") {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(Array(resolvedProblems.enumerated()), id: \.offset) { _, problem in
                VStack(alignment: .leading, spacing: 4) {
                  Text(
                    "\(problem["component"]?.string ?? "Unknown component"): \(problem["code"]?.string ?? "Unknown code")"
                  )
                  diagnosticTime(problem["first_seen_at"]?.integer, "First seen")
                  diagnosticTime(problem["last_seen_at"]?.integer, "Last seen")
                  diagnosticTime(problem["resolved_at"]?.integer, "Resolved")
                }
              }
            }.padding(.top, 6)
          }
        }
      }
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Founder controls").font(.headline)
      Button("Reload saved diagnosis", systemImage: "arrow.clockwise") {
        Task { await model.load(ReadQuery(.diagnostics, id: agentID)) }
      }.disabled(!model.connected)
      Button("Request fresh diagnostics", systemImage: "stethoscope") {
        Task {
          do {
            _ = try await model.perform(
              Mutation(
                .diagnosticRefresh, target: agentID,
                body: .object(["reason": .string("Founder requested fresh diagnostics")])),
              notifyOnSuccess: false)
          } catch { model.notice = error.localizedDescription }
        }
      }.disabled(
        !controlsAvailable || unresolved
          || actions.contains {
            $0.mutation.kind == .diagnosticRefresh
              && model.diagnosticOperation($0).map {
                model.diagnosticRemainingSeconds($0, at: renderedAt) > 0
                  && ["queued", "checking"].contains($0["state"]?.string ?? "")
              } == true
          }
      )
      .accessibilityIdentifier("agent-diagnostics-refresh")
      Button("Recover closed session...", systemImage: "arrow.triangle.2.circlepath") {
        begin(.sessionRepair)
      }.disabled(!controlsAvailable || unresolved || pendingRestart || freshRecoveryFence == nil)
        .accessibilityIdentifier("agent-recover")
      if let fence = freshRecoveryFence {
        VStack(alignment: .leading, spacing: 4) {
          Text("Target: \(targetDisplayName) (\(fence.targetID))")
          Text("Session: \(fence.sessionID)")
            .font(.caption.monospaced())
          Text("Fence SHA-256: \(fence.fenceDigest)")
            .font(.caption.monospaced())
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("agent-recover-fence-summary")
      } else {
        Text(
          "Recovery requires an unexpired fresh diagnostic with exact terminal-session cleanup proof and a free slot."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Button("Reset runtime...", systemImage: "arrow.counterclockwise") { begin(.runtimeReset) }
        .disabled(!controlsAvailable || unresolved || pendingRestart)
        .accessibilityIdentifier("agent-reset")
      Button("Restart native services...", systemImage: "power") { begin(.nativeRestart) }
        .disabled(!controlsAvailable || unresolved || pendingRestart)
        .accessibilityIdentifier("agent-native-restart")
      Button("Initialize local model...", systemImage: "cpu") { begin(.localModelInit) }
        .disabled(!controlsAvailable || unresolved || pendingRestart)
        .accessibilityIdentifier("agent-local-model-init")
      Text(
        "Reset requires a responsive worker. Native restart uses an independently provisioned Foundation maintenance route and can reach a dead identity service. Local model initialization installs or verifies the managed Ollama runtime and Qwen 3.8 27B weights within a 60-minute window without erasing identity, authentication, journals, retry budgets or fences. A queued control is not success."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
  }

  private var operationHistory: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Exact control operations").font(.headline)
      if actions.isEmpty {
        Text("No retained control proposals for this agent.").foregroundStyle(.secondary)
      }
      ForEach(actions) { proposal in
        VStack(alignment: .leading, spacing: 10) {
          if let value = model.diagnosticOperation(proposal) {
            switch Result(catching: { try AgentControlOperation(value) }) {
            case .success(let operation):
              Text("\(operation.kind) - \(operation.state)").font(.headline)
              Text(operation.explanation)
              if model.connected && !operation.terminal
                && model.diagnosticRemainingSeconds(value, at: renderedAt) <= 0
              {
                problem(
                  "The control lifetime has elapsed since this observation. Reload its exact result; no completed action is implied."
                )
              }
              if let code = value["result"]?["code"]?.string {
                LabeledContent("Result code", value: code)
              }
              if let result = value["result"] {
                LabeledContent("Mode at check", value: result["mode_at_check"]?.string ?? "Unknown")
                LabeledContent(
                  "Automation eligible",
                  value: result["automation_may_resume"]?.display ?? "Unknown")
              }
              diagnosticTime(value["created_at"]?.integer, "Created (server clock)")
              diagnosticTime(value["expires_at"]?.integer, "Expires (server clock)")
              diagnosticTime(
                value["result"]?["captured_at"]?.integer, "Result captured (server clock)")
              if let inspection = value["result"]?["observation"] {
                LabeledContent("Work slot", value: inspection["work_slot"]?.string ?? "Unknown")
                if let fence = inspection["session_fence"] {
                  LabeledContent("Session") { EntityLink(fence["session_id"]?.string) }
                  if let digest = fence["fingerprint"]?.string, !digest.isEmpty {
                    LabeledContent("Fence SHA-256") {
                      Text(digest).font(.caption.monospaced())
                    }
                  }
                  LabeledContent(
                    "Session state", value: fence["session_state"]?.string ?? "Unknown")
                  LabeledContent(
                    "Native cleanup proven", value: fence["cleanup_proven"]?.display ?? "Unknown")
                  LabeledContent(
                    "Recovery state", value: fence["recovery_state"]?.string ?? "Unknown")
                }
                if let provider = inspection["provider"] {
                  LabeledContent(
                    "Separate provider observation",
                    value: provider["authentication"]?.string ?? "Unknown")
                  diagnosticTime(
                    provider["observed_at"]?.integer, "Provider observed (target clock)")
                }
              }
              if let native = value["result"]?["native_runtime"] {
                LabeledContent(
                  "Native services running", value: native["services_running"]?.display ?? "Unknown"
                )
                LabeledContent(
                  "Installed native version", value: native["version"]?.string ?? "Unknown")
                LabeledContent(
                  "Pending invocations", value: native["pending_invocations"]?.display ?? "Unknown")
                LabeledContent(
                  "Retained session fence", value: native["session_fenced"]?.display ?? "Unknown")
              }
              if let requestedModel = value["local_model"], value["result"]?["local_model"] == nil {
                LabeledContent(
                  "Requested family", value: requestedModel["family"]?.string ?? "qwen3.8:27b")
                LabeledContent(
                  "Requested quantization",
                  value: requestedModel["quantization"]?.string ?? "auto")
                LabeledContent(
                  "Set as preferred model",
                  value: requestedModel["set_preference"]?.display ?? "false")
              }
              if let localModel = value["result"]?["local_model"] {
                LabeledContent(
                  "Initialized model",
                  value: localModel["model"]?.string ?? localModel["family"]?.string ?? "Unknown")
                LabeledContent(
                  "Quantization", value: localModel["quantization"]?.string ?? "Unknown")
                if let version = localModel["runtime_version"]?.string, !version.isEmpty {
                  LabeledContent("Runtime version", value: version)
                }
                if let memorySource = localModel["memory_source"]?.string, !memorySource.isEmpty {
                  let availableBytes = localModel["available_memory_bytes"]?.integer ?? 0
                  let gib =
                    availableBytes > 0
                    ? String(format: " (%.1f GiB free)", Double(availableBytes) / 1_073_741_824.0)
                    : ""
                  LabeledContent("Memory fit source", value: memorySource + gib)
                }
                if let gpus = localModel["gpus"]?.array, !gpus.isEmpty {
                  let names = gpus.compactMap { $0["name"]?.string }.joined(separator: ", ")
                  LabeledContent(
                    "Detected GPUs",
                    value: names.isEmpty ? "\(gpus.count)" : "\(gpus.count) (\(names))"
                  )
                }
                LabeledContent(
                  "Catalog published", value: localModel["catalog_published"]?.display ?? "Unknown")
                if value["local_model"]?["set_preference"]?.boolean == true
                  || localModel["preference_applied"]?.boolean == true
                {
                  LabeledContent(
                    "Preference applied",
                    value: localModel["preference_applied"]?.display ?? "Unknown")
                }
              }
              if model.connected {
                Button("Refresh this operation result") {
                  Task { await model.load(ReadQuery(.operation, id: operation.id)) }
                }
              }
              if let failure = model.resource(ReadQuery(.operation, id: operation.id)).failure {
                problem(failure)
              }
              TaskRecordDisclosure(value: value, title: "Exact operation and safe observation")
            case .failure(let error): problem(error.localizedDescription)
            }
          }
          if let failure = proposal.failure { problem(failure.localizedDescription) }
          if [.prepared, .sending, .uncertain].contains(proposal.state) {
            Text(
              "Submission outcome is unresolved. The original target, input and operation are retained."
            )
            .foregroundStyle(.orange)
            Button("Reconcile original submission") { reconciling = proposal }
              .disabled(!controlsAvailable)
          }
        }.padding(16).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
      }
    }
  }

  @ViewBuilder private var confirmation: some View {
    if action == .sessionRepair {
      SessionRecoveryConfirmationView(
        confirmation: activeRecoveryConfirmation,
        reason: Binding(
          get: { reason },
          set: { newValue in
            reason = newValue
            model.updateSessionRecoveryReason(newValue, for: agentID)
          }
        ),
        controlsAvailable: controlsAvailable,
        onCancel: { cancelConfirmation() },
        onConfirm: { submit() }
      )
    } else {
      NavigationStack {
        Form {
          Section("Exact target") {
            Text(targetDisplayName)
          }
          if action == .localModelInit {
            Section("Local model & memory budget") {
              Picker("Model family", selection: $localModelFamily) {
                Text("Qwen 3.8 27B").tag("qwen3.8:27b")
              }.accessibilityIdentifier("local-model-family-picker")
              Toggle("Quantized weights to fit memory", isOn: $localModelQuantized)
                .onChange(of: localModelQuantized) { _, quantized in
                  if quantized && localModelQuantization == "bf16" {
                    localModelQuantization = "auto"
                  } else if !quantized && localModelQuantization != "bf16" {
                    localModelQuantization = "bf16"
                  }
                }
                .accessibilityIdentifier("local-model-quantized-toggle")
              Picker("Quantization", selection: $localModelQuantization) {
                if localModelQuantized {
                  Text("Automatic fit (q8_0 >= 34 GiB, q4_K_M >= 20 GiB)").tag("auto")
                  Text("8-bit quantized (q8_0, >= 34 GiB)").tag("q8_0")
                  Text("4-bit quantized (q4_K_M, >= 20 GiB)").tag("q4_K_M")
                } else {
                  Text("Unquantized BF16 (bf16, >= 60 GiB)").tag("bf16")
                }
              }.accessibilityIdentifier("local-model-quantization-picker")
              Toggle("Set as preferred model after verification", isOn: $localModelSetPreference)
                .accessibilityIdentifier("local-model-preference-toggle")
            }
          }
          Section("Non-secret reason") {
            TextEditor(text: $reason).frame(minHeight: 100).accessibilityIdentifier(
              "agent-control-reason")
          }
          Section("Effect and preservation") {
            Text(
              action == .nativeRestart
                ? "Stop and join only the fixed native identity/worker services through administrator-pinned Foundation routes. Preserve keys, sign-in, state and all fences. Only the exact unchanged temporary pause can restore prior mode after verified startup."
                : action == .localModelInit
                  ? "Ask the target agent to verify hardware memory/VRAM, install or start its managed Ollama runtime if needed, download the selected Qwen 3.8 27B weights, publish the computer-bound local catalog, and optionally apply the default preference within a 60-minute window."
                  : "Cancel and join owned runtime work/sessions and reinitialize scheduling. Do not erase identity, notes, sign-in, journals or retry budgets, and do not restart native services."
            )
          }
        }.font(.body).navigationTitle(
          action == .nativeRestart
            ? "Restart native services"
            : action == .localModelInit ? "Initialize local model" : "Reset agent runtime"
        )
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { cancelConfirmation() }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Confirm") { submit() }
              .disabled(
                !controlsAvailable || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              )
              .accessibilityIdentifier("agent-control-confirm")
          }
        }
      }.frame(minWidth: 360, minHeight: action == .localModelInit ? 520 : 400)
    }
  }

  private func begin(_ kind: Mutation.Kind) {
    if kind == .sessionRepair {
      do {
        let confirmation = try model.beginSessionRecoveryConfirmation(agentID, at: renderedAt)
        reason = confirmation.reason
        action = .sessionRepair
      } catch {
        action = nil
        reason = ""
        model.notice = error.localizedDescription
      }
      return
    }
    reason =
      kind == .localModelInit
      ? "Initialize Qwen 3.8 27B local model runtime and weights"
      : ""
    if kind == .localModelInit {
      localModelFamily = "qwen3.8:27b"
      localModelQuantized = true
      localModelQuantization = "auto"
      localModelSetPreference = true
    }
    action = kind
  }

  private func cancelConfirmation() {
    let previous = action
    action = nil
    reason = ""
    if previous == .sessionRepair {
      model.cancelSessionRecoveryConfirmation(agentID)
    }
  }

  private func submit() {
    guard let kind = action else { return }
    if kind == .sessionRepair {
      let submittedReason = reason
      guard activeRecoveryConfirmation != nil else {
        action = nil
        reason = ""
        model.cancelSessionRecoveryConfirmation(agentID)
        model.notice = "The exact diagnostic is no longer eligible for recovery."
        return
      }
      action = nil
      reason = ""
      Task {
        do {
          _ = try await model.confirmSessionRecovery(
            agentID, reason: submittedReason, at: .now, notifyOnSuccess: false)
        } catch {
          model.notice = error.localizedDescription
        }
      }
      return
    }
    var body: [String: JSONValue] = ["reason": .string(reason)]
    if kind == .localModelInit {
      body["model"] = .string(localModelFamily)
      body["quantized"] = .bool(localModelQuantized)
      body["quantization"] = .string(localModelQuantized ? localModelQuantization : "bf16")
      body["set_preference"] = .bool(localModelSetPreference)
    }
    let mutation = Mutation(kind, target: agentID, body: .object(body))
    action = nil
    Task {
      do { _ = try await model.perform(mutation, notifyOnSuccess: false) } catch {
        model.notice = error.localizedDescription
      }
    }
  }

  private func syncObservation() {
    let wanted = model.connected && model.canReadDiagnostics(agentID) ? queries : []
    for query in observed where !wanted.contains(query) { model.releaseObservation(query) }
    for query in wanted where !observed.contains(query) { model.retainObservation(query) }
    observed = wanted
  }

  private func diagnosticTime(_ seconds: Int64?, _ label: String) -> some View {
    LabeledContent(
      label,
      value: seconds.flatMap {
        $0 > 0
          ? Date(timeIntervalSince1970: TimeInterval($0)).formatted(
            date: .abbreviated, time: .standard) : nil
      } ?? "Not recorded"
    )
    .font(.caption).foregroundStyle(.secondary)
  }

  private func problem(_ message: String) -> some View {
    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
  }
}

public struct SessionRecoveryConfirmationView: View {
  let confirmation: SessionRecoveryConfirmation?
  @Binding var reason: String
  let controlsAvailable: Bool
  let onCancel: () -> Void
  let onConfirm: () -> Void

  public init(
    confirmation: SessionRecoveryConfirmation?,
    reason: Binding<String>,
    controlsAvailable: Bool = true,
    onCancel: @escaping () -> Void = {},
    onConfirm: @escaping () -> Void = {}
  ) {
    self.confirmation = confirmation
    self._reason = reason
    self.controlsAvailable = controlsAvailable
    self.onCancel = onCancel
    self.onConfirm = onConfirm
  }

  public var body: some View {
    NavigationStack {
      Form {
        #if os(macOS)
          Text("Recover closed session").font(.title3.bold())
        #endif
        if let confirmation {
          Section("Exact target") {
            Text(confirmation.targetName)
              .accessibilityIdentifier("agent-recover-target-name")
            Text(confirmation.targetID)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .accessibilityIdentifier("agent-recover-target-id")
          }
          Section("Closed-session fence") {
            VStack(alignment: .leading, spacing: 2) {
              Text("Session").font(.caption).foregroundStyle(.secondary)
              Text(confirmation.sessionID)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agent-recover-session-id")
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("Fence SHA-256").font(.caption).foregroundStyle(.secondary)
              Text(confirmation.fenceDigest)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agent-recover-fence-digest")
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("Diagnostic").font(.caption).foregroundStyle(.secondary)
              Text(confirmation.inspectionID)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agent-recover-inspection-id")
            }
          }
          Section("Non-secret reason") {
            TextEditor(text: $reason)
              .frame(minHeight: 88)
              .accessibilityIdentifier("agent-control-reason")
          }
          Section("Effect and preservation") {
            Text(
              "Recover only the exact session/fence from the selected fresh inspection. The target must prove cleanup independently."
            )
          }
        } else {
          Section("Recovery unavailable") {
            Text("The exact diagnostic is no longer eligible for recovery.")
              .foregroundStyle(.orange)
              .accessibilityIdentifier("agent-recover-invalidated")
          }
        }
      }
      .font(.body)
      .navigationTitle("Recover closed session")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Confirm", action: onConfirm)
            .disabled(
              !controlsAvailable || confirmation == nil
                || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            .accessibilityIdentifier("agent-control-confirm")
        }
      }
    }
    #if os(macOS)
      .frame(minWidth: 460, minHeight: 480)
    #endif
  }
}
