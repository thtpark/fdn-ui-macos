import FoundationCore
import SwiftUI

public struct TaskDetailContent<ScrollBackground: View>: View {
  let model: AppModel
  let id: String
  let actionsEnabled: Bool
  let showHistory: Bool
  let showTechnical: Bool
  let scrollBackground: ScrollBackground
  @Binding var activityFilter: TaskActivityFilter
  @State private var historyExpanded = false
  @State private var technicalExpanded = false
  @Environment(\.dynamicTypeSize) private var typeSize

  public init(
    model: AppModel, id: String, activityFilter: Binding<TaskActivityFilter>, actionsEnabled: Bool,
    showHistory: Bool = false, showTechnical: Bool = false,
    @ViewBuilder scrollBackground: () -> ScrollBackground = { EmptyView() }
  ) {
    self.model = model
    self.id = id
    self.actionsEnabled = actionsEnabled
    self.showHistory = showHistory
    self.showTechnical = showTechnical
    self.scrollBackground = scrollBackground()
    _activityFilter = activityFilter
    _historyExpanded = State(initialValue: showHistory)
    _technicalExpanded = State(initialValue: showTechnical)
  }

  public var body: some View {
    let state = model.resource(ReadQuery(.task, id: id))
    GeometryReader { geometry in
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            TaskReadStatus(state: state)
            if let task = state.value {
              TaskDetailHeading(model: model, task: task, id: id, actionsEnabled: actionsEnabled)
              if geometry.size.width >= 700 && !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 24) {
                  TaskMainColumn(
                    model: model, task: task, id: id, activityFilter: $activityFilter,
                    actionsEnabled: actionsEnabled)
                  Divider()
                  TaskMetadataInspector(
                    model: model, task: task, id: id, actionsEnabled: actionsEnabled
                  )
                  .frame(width: 230)
                }
              } else {
                DisclosureGroup("Details & actions") {
                  TaskMetadataInspector(
                    model: model, task: task, id: id, actionsEnabled: actionsEnabled
                  )
                  .padding(.top, 12)
                }.accessibilityIdentifier("task-inspector")
                TaskMainColumn(
                  model: model, task: task, id: id, activityFilter: $activityFilter,
                  actionsEnabled: actionsEnabled)
              }
              Divider()
              DisclosureGroup("Revision history", isExpanded: $historyExpanded) {
                if historyExpanded {
                  TaskHistoryRecords(model: model, taskID: id).padding(.top, 12)
                }
              }.accessibilityIdentifier("task-history-disclosure")
              DisclosureGroup("Technical details", isExpanded: $technicalExpanded) {
                if technicalExpanded {
                  VStack(alignment: .leading, spacing: 12) {
                    LabeledContent(
                      "Specification generation", value: task["spec_generation"]?.display ?? "?")
                    LabeledContent(
                      "Result generation", value: task["result_generation"]?.display ?? "?")
                    LabeledContent("Revision", value: task["revision"]?.display ?? "?")
                    TaskRecordDisclosure(value: task, title: "Raw JSON")
                  }.font(.callout).padding(.top, 12)
                }
              }.accessibilityIdentifier("task-technical-disclosure")
            }
          }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .background(scrollBackground)
        }.onChange(of: activityFilter) { _, _ in proxy.scrollTo("task-activity", anchor: .top) }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .safeAreaInset(edge: .top, spacing: 0) {
        if let task = state.value {
          TaskStatusBanner(
            task: task,
            assigneeWarning: model.assigneeAvailabilityWarning(for: task["assignee_id"]?.string))
        }
      }
      .onChange(of: showHistory) { _, value in if value { historyExpanded = true } }
      .onChange(of: showTechnical) { _, value in if value { technicalExpanded = true } }
  }
}

private struct TaskDetailHeading: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let actionsEnabled: Bool

  private var status: String { task["status"]?.string ?? "" }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        EntityText(task["title"]?.string ?? "Untitled task").font(.title2.bold())
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
      }.frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 8) {
        if status == "completed" {
          Button("Review result", systemImage: "checkmark.shield") {
            model.editor = .init(.taskVerify, target: id, basis: task)
          }
          .buttonStyle(.borderedProminent)
          .disabled(!actionsEnabled || !model.canDecide(task, verification: true))
          .accessibilityIdentifier("task-primary-verify")
        }
        TaskOptionsMenu(model: model, task: task, id: id, enabled: actionsEnabled)
      }
    }
  }
}

private struct TaskOptionsMenu: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let enabled: Bool

  var body: some View {
    Menu {
      action("Edit details…", .taskEdit)
      Divider()
      action("Assign…", .taskAssign)
      action("Provider / model…", .taskProvider)
      #if os(macOS)
        if task["assignee_id"]?.string == model.actor?.id {
          action("Override local workspace…", .taskWorkspace)
        }
      #endif
      Divider()
      action(
        "Change status…", .taskStatus,
        allowed: !EditorDraft.ordinaryStatuses(from: task["status"]?.string ?? "").isEmpty)
      action(
        "Approve specification…", .taskApprove, allowed: model.canDecide(task, verification: false))
      if task["status"]?.string == "completed" {
        action(
          "Verify result…", .taskVerify, allowed: model.canDecide(task, verification: true))
      }
      if task["repetitive"]?.boolean == true {
        Divider()
        action("Configure recurrence…", .taskRecurrence)
        if task["recurrence"]?["reconcile_required"]?.boolean == true {
          action("Reconcile restored schedule…", .taskRecurrenceReconcile)
        }
      }
      Divider()
      action("Request stop…", .taskStop)
      action("Withdraw decisions…", .taskWithdraw)
      action(
        "Archive task…", .taskArchive,
        allowed: ["done", "wont-do", "cancelled"].contains(task["status"]?.string ?? "")
          && (task["active_run"] == nil || task["active_run"] == .null))
    } label: {
      Label("Task options", systemImage: "ellipsis.circle")
    }
    .disabled(!enabled)
    .accessibilityIdentifier("task-actions")
  }

  private func action(_ title: String, _ kind: EditorKind, allowed: Bool = true) -> some View {
    Button(title) { model.editor = .init(kind, target: id, basis: task) }.disabled(!allowed)
  }
}

private struct TaskMainColumn: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  @Binding var activityFilter: TaskActivityFilter
  let actionsEnabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Description").font(.headline)
        AttachmentContent(model: model, record: task, field: "description")
      }
      VStack(alignment: .leading, spacing: 12) {
        Text("Acceptance criteria").font(.headline)
        AttachmentContent(
          model: model, record: task, field: "acceptance_criteria", showFiles: false)
      }
      if let pins = task["publication_pins"]?.array, !pins.isEmpty {
        TaskPinnedPublicationsSection(model: model, pins: pins)
      }
      if task["repetitive"]?.boolean == true {
        TaskRecurrenceSection(
          model: model, task: task, taskID: id, actionsEnabled: actionsEnabled)
      }
      if let result = task["result"], result != .null {
        TaskResultSection(result: result)
      }
      Divider()
      TaskActivityTimeline(
        model: model, taskID: id, task: task, filter: $activityFilter,
        actionsEnabled: actionsEnabled
      )
      .id("task-activity")
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct TaskResultSection: View {
  let result: JSONValue
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Result").font(.headline)
      MarkdownContent(result["summary"]?.string ?? "No summary recorded.")
      if let evidence = result["evidence"]?.array, !evidence.isEmpty {
        DisclosureGroup("Result evidence") {
          MarkdownContent(evidence.compactMap(\.string).joined(separator: "\n\n"))
        }.font(.callout)
      }
    }
  }
}

private struct TaskMetadataInspector: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let actionsEnabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Details").font(.headline)
      TaskStateLabel(status: task["status"]?.string ?? "")
      TaskMetadataField(
        title: "Assignee", value: model.name(for: task["assignee_id"]?.string),
        referenceID: task["assignee_id"]?.string)
      TaskMetadataField(
        title: "Project", value: model.name(for: task["project_id"]?.string),
        referenceID: task["project_id"]?.string)
      HStack(alignment: .top, spacing: 24) {
        TaskMetadataField(
          title: "Priority", value: TaskPriorityLevel(task: task)?.title ?? "Unknown")
        TaskMetadataField(title: "Importance", value: task["importance"]?.display ?? "?")
      }
      if model.supportsVerificationFeatures {
        TaskVerificationField(model: model, task: task, actionsEnabled: actionsEnabled)
      }
      TaskMetadataField(title: "Provider", value: task["provider"]?.string ?? "Not selected")
      TaskMetadataField(title: "Model", value: task["model"]?.string ?? "Provider default")
      let workspaceRef = (task["workspace_ref"]?.string ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      TaskMetadataField(
        title: "Workspace",
        value: workspaceRef.isEmpty ? "Managed by assignee" : workspaceRef)
      if let waiting = task["waiting"], waiting != .null {
        TaskMetadataField(title: "Waiting", value: waiting["kind"]?.string ?? "Blocked")
      }
      if let parent = task["parent_id"]?.string, !parent.isEmpty {
        TaskMetadataField(title: "Parent", value: parent, referenceID: parent)
      }
      if let related = task["related_task_id"]?.string, !related.isEmpty {
        TaskMetadataField(
          title: "Related task", value: model.name(for: related), referenceID: related)
      }
      if let incident = task["incident_id"]?.string, !incident.isEmpty {
        TaskMetadataField(title: "Health incident", value: incident)
      }
      if task["repetitive"]?.boolean == true {
        Label("Repetitive parent", systemImage: "repeat").font(.caption).foregroundStyle(.secondary)
      }
      TaskTimestamp(
        seconds: task["updated_at"]?.integer,
        label: task["repetitive"]?.boolean == true ? "Template updated" : "Updated")
      TaskTimestamp(seconds: task["created_at"]?.integer, label: "Created")
      Divider()
      TaskInspectorActions(model: model, task: task, id: id, enabled: actionsEnabled)
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("task-metadata")
  }
}

private struct TaskMetadataField: View {
  let title: String
  let value: String
  var referenceID: String? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Group {
        if let referenceID {
          EntityLink(referenceID, title: value)
        } else {
          EntityText(value)
        }
      }.font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }.accessibilityElement(children: referenceID == nil ? .combine : .contain)
  }
}

private struct TaskInspectorActions: View {
  let model: AppModel
  let task: JSONValue
  let id: String
  let enabled: Bool

  var body: some View {
    EmptyView()
  }
}

private struct TaskHistoryRecords: View {
  let model: AppModel
  let taskID: String
  private var query: ReadQuery { ReadQuery(.taskHistory, id: taskID) }

  var body: some View {
    let state = model.resource(query)
    let snapshots = (state.value?.array ?? []).compactMap { record -> TaskHistorySnapshot? in
      guard let sequence = record["sequence"]?.integer else { return nil }
      return TaskHistorySnapshot(id: sequence, record: record)
    }
    VStack(alignment: .leading, spacing: 14) {
      TaskReadStatus(state: state)
      ForEach(snapshots) { snapshot in
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(snapshot.record["action"]?.string ?? "Change").font(.subheadline.bold())
            Spacer()
            TaskTimestamp(seconds: snapshot.record["created_at"]?.integer)
          }
          Text(model.name(for: snapshot.record["actor_id"]?.string)).font(.caption).foregroundStyle(
            .secondary)
          if let reason = snapshot.record["reason"]?.string { MarkdownContent(reason) }
          TaskRecordDisclosure(value: snapshot.record, title: "Snapshot JSON")
        }
        Divider()
      }
      if state.value != nil && snapshots.isEmpty {
        Text("No revisions.").foregroundStyle(.secondary)
      }
    }.task(id: taskID) { await model.load(query) }
      .onAppear { model.retainObservation(query) }
      .onDisappear { model.releaseObservation(query) }
  }
}

private struct TaskHistorySnapshot: Identifiable {
  let id: Int64
  let record: JSONValue
}

private struct TaskPinnedPublicationsSection: View {
  let model: AppModel
  let pins: [JSONValue]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Pinned shared publications (read-only versions)", systemImage: "pin")
        .font(.headline)
      ForEach(Array(pins.enumerated()), id: \.offset) { _, pin in
        let rawVersionID = (pin["version_id"]?.string ?? "").trimmingCharacters(
          in: .whitespacesAndNewlines)
        let rawTitle = (pin["title"]?.string ?? "").trimmingCharacters(
          in: .whitespacesAndNewlines)
        let fallbackTitle =
          !rawTitle.isEmpty
          ? rawTitle : (!rawVersionID.isEmpty ? rawVersionID : "Publication version")
        VStack(alignment: .leading, spacing: 4) {
          if let reference = EntityReference(id: rawVersionID),
            reference.kind == .publicationVersion
          {
            EntityLink(reference.id, title: fallbackTitle)
              .font(.subheadline.weight(.medium))
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("task-pinned-publication-\(reference.id)")
            if let failure = model.resource(reference.query).failure {
              Label(failure, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
          } else {
            Text(fallbackTitle)
              .font(.subheadline.weight(.medium))
              .fixedSize(horizontal: false, vertical: true)
            Label(
              "Pinned publication version ID is missing or invalid.",
              systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
          }
          Text(
            "\((pin["kind"]?.string ?? "publication").capitalized) · rev \(pin["revision"]?.display ?? "?") · \(rawVersionID.isEmpty ? "missing version ID" : rawVersionID)"
          )
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

private struct LatestOccurrenceResult: View {
  let model: AppModel
  let occurrence: LatestTaskOccurrence
  let lastStatus: String?

  var body: some View {
    let query = occurrence.child.query
    let state = model.resource(query)
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text("Latest occurrence").font(.subheadline.weight(.semibold))
        if let status = state.value?["status"]?.string ?? lastStatus {
          TaskStateLabel(status: status).font(.caption)
        }
        Spacer()
        Button("Open task") { model.openReference(occurrence.child) }
          .occurrenceLinkButtonStyle()
      }
      HStack {
        Text(occurrence.period).font(.caption).foregroundStyle(.secondary)
        if let generated = occurrence.generatedAt {
          TaskTimestamp(seconds: generated, label: "Created")
        }
      }
      TaskReadStatus(state: state)
      if let result = occurrence.result(from: state.value) {
        // EntityLink and MarkdownContent resolve references while rendering.
        // Keep the shared result literal and read a private message only on click.
        Text(verbatim: result.summary).font(.callout).lineLimit(4).textSelection(.enabled)
        ForEach(Array(result.messages.enumerated()), id: \.element.id) { index, message in
          Button {
            model.openReference(message)
          } label: {
            Label(
              result.messages.count == 1 ? "Open message" : "Open message \(index + 1)",
              systemImage: "envelope")
          }
          .occurrenceLinkButtonStyle()
          .help("Only the sender and recipient can open this message.")
        }
      }
    }
    .task(id: query) { await model.load(query) }
    .onAppear { model.retainObservation(query) }
    .onDisappear { model.releaseObservation(query) }
  }
}

extension View {
  @ViewBuilder
  fileprivate func occurrenceLinkButtonStyle() -> some View {
    #if os(macOS)
      buttonStyle(.link)
    #else
      buttonStyle(.borderless)
    #endif
  }
}

public enum TaskRecurrenceSummary {
  private static let isoWeekdayNames: [Int: String] = [
    1: "Monday",
    2: "Tuesday",
    3: "Wednesday",
    4: "Thursday",
    5: "Friday",
    6: "Saturday",
    7: "Sunday",
  ]

  public static func weekdayList(_ value: JSONValue?) -> String? {
    guard let items = value?.array else { return nil }
    let validDays = Set(
      items.compactMap { item -> Int? in
        switch item {
        case .integer(let v): return Int(exactly: v)
        case .unsigned(let v): return Int(exactly: v)
        default: return nil
        }
      }.filter { (1...7).contains($0) }
    ).sorted()
    let names = validDays.compactMap { isoWeekdayNames[$0] }
    switch names.count {
    case 0:
      return nil
    case 1:
      return names[0]
    case 2:
      return "\(names[0]) and \(names[1])"
    default:
      return names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
    }
  }

  public static func format(status: JSONValue) -> String? {
    guard let rule = status["rule"], rule != .null else { return nil }
    let cadence = rule["cadence"]?.string ?? "weekly"
    let interval = rule["interval"]?.integer ?? 1
    let tz = rule["timezone"]?.string ?? "UTC"
    let hh = String(format: "%02lld", rule["hour"]?.integer ?? 0)
    let mm = String(format: "%02lld", rule["minute"]?.integer ?? 0)
    let missed = rule["missed_policy"]?.string ?? "skip"
    let inherit =
      rule["inherit_readiness"]?.boolean == true ? "inherit readiness" : "per-child approval"
    let revisionValue = status["schedule_revision"]
    let scheduleRevision =
      (revisionValue == nil || revisionValue == .null) ? "1" : revisionValue!.display
    let weekdayClause: String
    if cadence == "weekly", let weekdays = weekdayList(rule["weekdays"]) {
      weekdayClause = " on \(weekdays)"
    } else {
      weekdayClause = ""
    }
    return
      "Every \(interval) \(cadence)\(weekdayClause) at \(hh):\(mm) (\(tz)) · missed: \(missed) · \(inherit) · schedule rev \(scheduleRevision)"
  }
}

private struct TaskRecurrenceSection: View {
  let model: AppModel
  let task: JSONValue
  let taskID: String
  let actionsEnabled: Bool
  private var statusQuery: ReadQuery { ReadQuery(.taskRecurrence, id: taskID) }
  private var occurrencesQuery: ReadQuery { ReadQuery(.taskOccurrences, id: taskID, limit: 10) }

  var body: some View {
    let recState = model.resource(statusQuery)
    let occState = model.resource(occurrencesQuery)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Recurring schedule & occurrences", systemImage: "repeat")
          .font(.headline)
        Spacer()
        TaskEditorButton(
          model: model, title: "Configure schedule", symbol: "calendar.badge.clock",
          request: .init(.taskRecurrence, target: taskID, basis: task),
          enabled: actionsEnabled)
        if task["recurrence"]?["reconcile_required"]?.boolean == true
          || recState.value?["reconcile_required"]?.boolean == true
        {
          TaskEditorButton(
            model: model, title: "Reconcile",
            symbol: "checkmark.arrow.trianglehead.counterclockwise",
            request: .init(.taskRecurrenceReconcile, target: taskID, basis: task),
            enabled: actionsEnabled)
        }
      }
      TaskReadStatus(state: recState)
      if let status = recState.value {
        if let summary = TaskRecurrenceSummary.format(status: status) {
          Text(summary)
            .font(.callout)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("task-recurrence-summary")
        }
        if status["eligible"]?.boolean == true {
          if let due = status["due_period"], due != .null {
            Label(
              "Due now: \(due["period_key"]?.string ?? "") (awaiting idle worker evaluation)",
              systemImage: "clock.badge.exclamationmark"
            ).font(.callout).foregroundStyle(.orange)
          } else if let nextAt = status["next_due_at"]?.integer, nextAt > 0 {
            TaskTimestamp(seconds: nextAt, label: "Next eligible boundary")
          }
        } else if let reason = status["blocked_reason"]?.string, !reason.isEmpty {
          Label(
            "Blocked (\(status["blocked_code"]?.string ?? "blocked")): \(reason)",
            systemImage: "exclamationmark.triangle"
          )
          .font(.callout).foregroundStyle(.orange)
        }
        Text("Generated children: \(status["total_generated"]?.display ?? "0")")
          .font(.caption).foregroundStyle(.secondary)
        if let occurrence = LatestTaskOccurrence(parentID: taskID, status: status) {
          LatestOccurrenceResult(
            model: model, occurrence: occurrence, lastStatus: status["last_child_status"]?.string
          ).id(occurrence.child.id)
        }
      }
      let items = occState.items
      if !items.isEmpty {
        DisclosureGroup("Recent occurrences (\(items.count))") {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, occ in
              HStack {
                if let childID = occ["child_task_id"]?.string, !childID.isEmpty {
                  EntityLink(childID, title: occ["period_key"]?.string ?? childID)
                    .font(.caption.weight(.medium))
                } else {
                  Text("\(occ["period_key"]?.string ?? "period") (reconciled skip)")
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(
                  "lag \(occ["scheduling_lag_seconds"]?.display ?? "0")s (busy \(occ["busy_deferred_seconds"]?.display ?? "0")s)"
                )
                .font(.caption2).foregroundStyle(.secondary)
              }
            }
          }.padding(.top, 6)
        }.font(.callout)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    .task(id: taskID) {
      await model.load(statusQuery)
      await model.load(occurrencesQuery)
    }
    .onAppear {
      model.retainObservation(statusQuery)
      model.retainObservation(occurrencesQuery)
    }
    .onDisappear {
      model.releaseObservation(statusQuery)
      model.releaseObservation(occurrencesQuery)
    }
  }
}

private struct TaskVerificationField: View {
  let model: AppModel
  let task: JSONValue
  let actionsEnabled: Bool
  @State private var pending: Mutation?

  var body: some View {
    let skips = TaskVerificationPolicy.skips(task)
    if TaskVerificationPolicy.editable(task),
      model.managesProject(task["project_id"]?.string ?? "")
    {
      Toggle(
        "Skip verification",
        isOn: Binding(
          get: { skips },
          set: { value in
            do { pending = try TaskVerificationPolicy.mutation(task: task, skip: value) } catch {
              model.notice = error.localizedDescription
            }
          }
        )
      )
      .disabled(!actionsEnabled || !model.manualAvailable)
      .accessibilityIdentifier("task-skip-verification")
      .alert(
        "Change verification?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { mutation in
        Button("Cancel", role: .cancel) {}
        Button(mutation.body["skip_verification"]?.boolean == true ? "Skip" : "Require") {
          Task {
            do { _ = try await model.perform(mutation) } catch {
              model.notice = error.localizedDescription
            }
          }
        }
      } message: { _ in
        if task["repetitive"]?.boolean == true {
          Text("This affects future runs only. The schedule will need fresh approval.")
        } else {
          Text("The task will need fresh approval before work starts.")
        }
      }
    } else {
      TaskMetadataField(title: "Verification", value: skips ? "Skipped" : "Required")
    }
  }
}
