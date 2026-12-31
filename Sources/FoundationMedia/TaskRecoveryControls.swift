#if os(macOS)
  import FoundationCore
  import SwiftUI

  extension TaskRecovery.Action {
    fileprivate var title: String {
      switch self {
      case .policy: "Edit approval policy"
      case .retryPolicy: "Edit retry policy"
      case .retryApproval: "Approve one retry"
      case .recoveryReview: "Authorize recovery review"
      case .requeue: "Requeue verification"
      case .release: "Release stopped run"
      case .revert: "Restore earlier content"
      }
    }

    fileprivate var impact: String {
      switch self {
      case .policy, .retryPolicy, .revert:
        "A new specification clears approvals, clarity and retry history counters. Completed or done tasks return to To Do. Open clarification and direction questions stay in place."
      case .retryApproval:
        "Allow the assignee to retry this execution once. The retry limit, delay and clarity checks still apply."
      case .recoveryReview:
        "Allow one more inspection of the interrupted execution. The assignee still needs separate clearance to retry."
      case .requeue:
        "Clear the verification hold for a fresh review of the same result. The task stays completed and awaits a decision."
      case .release:
        "Record this run as interrupted and clear its claim. This action cannot stop a process. If it may still be running, request a stop first."
      }
    }

    fileprivate var confirmation: String {
      switch self {
      case .release:
        "I confirmed that this exact process and its children stopped and inspected their effects."
      case .requeue:
        "I inspected the stopped review, current result, discussion and external effects."
      case .retryApproval:
        "I checked prior effects and verified the next attempt can proceed safely."
      case .recoveryReview: "I reviewed the prior inspection and its checkpoint."
      default: "I inspected the previous effects and understand this clears the retry hold."
      }
    }
  }

  private struct RecoveryContext: Identifiable {
    let id = UUID()
    let task: JSONValue
    let project: JSONValue
    let binding: IdentityBinding
    let settings: ConnectionSettings
    let action: TaskRecovery.Action
  }

  struct TaskRecoveryControls: View {
    let model: AppModel
    let task: JSONValue
    let enabled: Bool
    @State private var context: RecoveryContext?

    var body: some View {
      if let actor = model.actor, let binding = model.binding,
        let project = model.projects.first(where: { $0.id == task["project_id"]?.string })
      {
        let choices = TaskRecovery.available(task: task, project: project, actor: actor)
        VStack(alignment: .leading, spacing: 8) {
          if let named = task["policy"]?["required_actors"]?.array?.compactMap(\.string),
            !named.isEmpty
          {
            Text("Named approvers").font(.caption).foregroundStyle(.secondary)
            Text(named.map { model.name(for: $0) }.joined(separator: ", "))
              .font(.callout).textSelection(.enabled)
          }
          if let retries = task["retry_policy"]?["max_retries"]?.integer,
            let failures = task["failures"]?.integer
          {
            Text("Retry policy").font(.caption).foregroundStyle(.secondary)
            Text("Retry limit \(retries) · Failures \(failures)").font(.callout)
            if TaskRecovery.exhausted(task) {
              Label("Retry limit reached", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
              Text("Review earlier effects and scope any corrective work separately.")
                .font(.caption).foregroundStyle(.secondary)
            } else if let next = task["next_attempt_at"]?.integer, next > 0 {
              TaskTimestamp(seconds: next, label: "Retry available")
            }
          }
          if !choices.isEmpty {
            Menu {
              ForEach(choices) { action in
                Button(action.title + "…") {
                  context = RecoveryContext(
                    task: task, project: project, binding: binding, settings: model.settings,
                    action: action)
                }
                .accessibilityIdentifier("task-" + action.rawValue)
              }
            } label: {
              Label("Policies & recovery", systemImage: "arrow.counterclockwise.circle")
            }
            .disabled(!enabled || !model.manualAvailable)
            .accessibilityIdentifier("task-recovery")
          }
        }
        .sheet(item: $context) { RecoverySheet(model: model, context: $0) }
      }
    }
  }

  private struct RecoverySheet: View {
    let model: AppModel
    let context: RecoveryContext
    @Environment(\.dismiss) private var dismiss
    @State private var approval: TaskRecovery.ApprovalDraft
    @State private var retries: String
    @State private var backoff: String
    @State private var records: [JSONValue] = []
    @State private var candidates: [JSONValue] = []
    @State private var selection: JSONValue?
    @State private var reason = ""
    @State private var acknowledged = false
    @State private var loading = false
    @State private var failure: String?
    @State private var pending: Mutation?
    @State private var confirming = false
    @State private var sending = false

    init(model: AppModel, context: RecoveryContext) {
      self.model = model
      self.context = context
      _approval = State(initialValue: TaskRecovery.ApprovalDraft(context.task))
      _retries = State(initialValue: context.task["retry_policy"]?["max_retries"]?.display ?? "")
      _backoff = State(
        initialValue: context.task["retry_policy"]?["backoff_seconds"]?.display ?? "")
    }

    private var task: JSONValue { context.task }
    private var action: TaskRecovery.Action { context.action }
    private var taskID: String { task.id ?? "" }
    private var needsEvidence: Bool { action != .policy && action != .retryPolicy }
    private var available: Bool {
      model.binding == context.binding && model.settings == context.settings
        && model.manualAvailable
        && model.resource(ReadQuery(.task, id: taskID)).value == task
        && model.projects.contains(context.project)
        && !model.unresolved.contains {
          $0.mutation.target == taskID && $0.mutation.kind == .taskChange
        }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 4) {
          Text(action.title).font(.title2.bold())
          Text(task["title"]?.string ?? taskID).font(.headline).lineLimit(2)
          Text(
            "Revision \(task["revision"]?.display ?? "–") · Specification \(task["spec_generation"]?.display ?? "–") · \(model.name(for: context.binding.agentID))"
          )
          .foregroundStyle(.secondary).font(.callout)
        }.padding()
        Divider()
        Form {
          Section {
            Text(action.impact)
            if let hold = task["waiting"]?["reason"]?.string {
              Label(hold, systemImage: "pause.circle").textSelection(.enabled)
            }
            if action == .retryApproval || action == .recoveryReview,
              let attempt = TaskRecovery.nextAttempt(task, for: action)
            {
              LabeledContent(
                action == .retryApproval ? "Next execution" : "Next inspection",
                value: "Attempt \(attempt)")
            }
          }
          switch action {
          case .policy: approvalEditor
          case .retryPolicy: retryEditor
          default: evidenceEditor
          }
          Section("Record your decision") {
            TextField("Reason and supporting evidence", text: $reason, axis: .vertical).lineLimit(
              3...8)
            if !action.revisesSpecification || task["unsafe_retry"]?.boolean == true {
              Toggle(action.confirmation, isOn: $acknowledged).toggleStyle(.checkbox)
            }
            if let failure {
              Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                .textSelection(.enabled)
            } else if !available && !sending {
              Text(
                "Check your connection and any pending proposal. If the task, project or identity changed, reopen this decision."
              )
              .foregroundStyle(.secondary)
            }
          }
        }
        .formStyle(.grouped)
        .disabled(sending)
        Divider()
        HStack {
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(sending)
          Spacer()
          if sending { ProgressView().controlSize(.small) }
          Button("Review…") {
            do {
              pending = try proposal()
              failure = nil
              confirming = true
            } catch { failure = error.localizedDescription }
          }.buttonStyle(.borderedProminent)
            .disabled(!available || sending || loading || (needsEvidence && selection == nil))
        }.padding()
      }
      .frame(width: 560, height: 610)
      .interactiveDismissDisabled(sending)
      .task { if needsEvidence { await loadEvidence() } }
      .alert(action.title + "?", isPresented: $confirming) {
        Button("Cancel", role: .cancel) {}
        Button(
          action.title, role: action == .release || action.revisesSpecification ? .destructive : nil
        ) {
          guard let pending, !sending else { return }
          sending = true
          Task { await submit(pending) }
        }
      } message: {
        Text("\(task["title"]?.string ?? taskID)\n\n\(action.impact)\n\n\(reason)")
      }
    }

    @ViewBuilder private var approvalEditor: some View {
      Section("Independent decisions") {
        Toggle("Require a different agent for readiness", isOn: $approval.readiness)
          .disabled(TaskRecovery.requiresIndependence(task))
        Toggle("Require a different agent for verification", isOn: $approval.verification)
          .disabled(TaskRecovery.requiresIndependence(task))
        if TaskRecovery.requiresIndependence(task) {
          Text("This task requires independent decisions.").font(.callout).foregroundStyle(
            .secondary)
        }
      }
      Section("Named approvers") {
        Text(
          "Select who may approve within their project roles. Selecting anyone requires separate verification. Leave everyone unchecked to follow project roles alone."
        )
        .font(.callout).foregroundStyle(.secondary)
        let agents = approval.candidates(project: context.project, agents: model.agents)
        let ids = Set(agents.compactMap(\.id))
        ForEach(ids.union(approval.selected).sorted(), id: \.self) { id in
          Toggle(
            isOn: Binding(
              get: { approval.selected.contains(id) },
              set: { checked in
                if checked { approval.selected.insert(id) } else { approval.selected.remove(id) }
              })
          ) {
            VStack(alignment: .leading) {
              Text(model.name(for: id))
              Text(role(id, eligible: ids.contains(id))).font(.caption).foregroundStyle(.secondary)
            }
          }.toggleStyle(.checkbox)
        }
      }
    }

    private func role(_ id: String, eligible: Bool) -> String {
      if !eligible { return "Unavailable · remove or refresh the agent list" }
      let verifierOnly =
        ProjectDelegation.Role.verifier.members(context.project).contains(id)
        && !ProjectDelegation.Role.delegate.members(context.project).contains(id)
        && model.agents.first(where: { $0.id == id })?["founder"]?.boolean != true
      let role = verifierOnly ? "Verification only" : "Readiness and verification"
      return id == task["assignee_id"]?.string ? role + " · assignee" : role
    }

    private var retryEditor: some View {
      Section("Retry limits") {
        TextField("Maximum retries (0–10)", text: $retries)
        TextField("Backoff in seconds (1–86,400)", text: $backoff)
        Text(
          "Zero retries allows only the initial attempt. Uncertain work still needs an explicit safety review."
        )
        .font(.callout).foregroundStyle(.secondary)
      }
    }

    @ViewBuilder private var evidenceEditor: some View {
      Section(action == .revert ? "Retained history" : "Run evidence") {
        if loading {
          ProgressView("Checking records…").controlSize(.small)
        } else if candidates.isEmpty {
          Text(
            action == .revert
              ? "No retained snapshot has different task content."
              : "No matching run is available for this decision. Check task activity and refresh the task."
          )
          .foregroundStyle(.secondary)
          Button("Reload records") { Task { await loadEvidence() } }
        } else {
          if candidates.count > 1 {
            Picker("Choose a record", selection: $selection) {
              Text("Select…").tag(nil as JSONValue?)
              ForEach(candidates, id: \.self) { record in
                Text(recordLabel(record)).tag(Optional(record))
              }
            }.onChange(of: selection) { _, _ in acknowledged = false }
          }
          if let selection {
            if let snapshot = selection["snapshot"] {
              Text(recordLabel(selection)).font(.headline)
              TaskTimestamp(seconds: selection["created_at"]?.integer)
              restoredContent(snapshot)
            } else {
              runDetails(selection)
              if action == .requeue, let result = task["result"] {
                TaskRecordDisclosure(value: result, title: "Retained result")
              }
              if action == .retryApproval, let recovery = task["recovery_run_id"]?.string,
                let record = records.first(where: {
                  $0.id == recovery && $0["task_id"]?.string == taskID
                })
              {
                TaskRecordDisclosure(value: record, title: "Previous recovery review")
              }
            }
          }
        }
      }
    }

    private func recordLabel(_ record: JSONValue) -> String {
      if let seq = record["sequence"]?.integer {
        return
          "#\(seq) · \(record["action"]?.string ?? "Change") · \(model.name(for: record["actor_id"]?.string))"
      }
      return record.id ?? "Unknown run"
    }

    private func runDetails(_ run: JSONValue) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(recordLabel(run)).font(.callout.monospaced()).textSelection(.enabled)
        Text("\(model.name(for: run["agent_id"]?.string)) · \(run["state"]?.display ?? "–")")
        TaskTimestamp(seconds: run["started_at"]?.integer, label: "Started")
        if run["finished_at"]?.integer != nil {
          TaskTimestamp(seconds: run["finished_at"]?.integer, label: "Finished")
        }
        if let summary = run["summary"]?.string { Text(summary).textSelection(.enabled) }
        if let checkpoint = run["checkpoint"]?.string { Text(checkpoint).textSelection(.enabled) }
        TaskRecordDisclosure(value: run, title: "Full run record")
      }
    }

    private func restoredContent(_ snapshot: JSONValue) -> some View {
      ForEach(
        ["title", "description", "acceptance_criteria", "priority", "importance"], id: \.self
      ) { field in
        if snapshot[field] != task[field] {
          VStack(alignment: .leading, spacing: 4) {
            Text(field.replacingOccurrences(of: "_", with: " ").capitalized).bold()
            Text(task[field]?.display ?? "").foregroundStyle(.secondary).textSelection(.enabled)
            Label(snapshot[field]?.display ?? "", systemImage: "arrow.right").textSelection(
              .enabled)
          }
        }
      }
    }

    private func loadEvidence() async {
      guard !loading else { return }
      loading = true
      defer { loading = false }
      selection = nil
      acknowledged = false
      records = []
      candidates = []
      let query = ReadQuery(action == .revert ? .taskHistory : .runs, id: taskID)
      await model.load(query, fresh: true)
      guard !Task.isCancelled, model.binding == context.binding else { return }
      let state = model.resource(query)
      failure = state.failure
      guard state.failure == nil, !state.loading else { return }
      records = state.value?.array ?? []
      candidates = TaskRecovery.evidence(
        for: action, task: task, project: context.project, records: records)
      if candidates.count == 1 { selection = candidates.first }
    }

    private func proposal() throws -> Mutation {
      guard available, let actor = model.actor else {
        throw CLIFailure.invalid("Reopen this task and check current authority.")
      }
      let policy: JSONValue?
      switch action {
      case .policy:
        policy = try approval.policy(task: task, project: context.project, agents: model.agents)
      case .retryPolicy:
        guard let count = Int64(retries), TaskRecovery.retries.contains(count),
          let seconds = Int64(backoff), TaskRecovery.backoff.contains(seconds)
        else { throw CLIFailure.invalid("Enter whole numbers within the retry and delay limits.") }
        policy = .object(["max_retries": .integer(count), "backoff_seconds": .integer(seconds)])
      default: policy = nil
      }
      return try TaskRecovery.mutation(
        action, task: task, project: context.project, actor: actor,
        reason: reason, records: records, selected: selection, acknowledged: acknowledged,
        policy: policy)
    }

    private func submit(_ reviewed: Mutation) async {
      defer { sending = false }
      do {
        guard try proposal() == reviewed else {
          throw CLIFailure.invalid("Review the updated decision again.")
        }
        _ = try await model.perform(reviewed)
        dismiss()
      } catch { failure = error.localizedDescription }
    }
  }
#endif
