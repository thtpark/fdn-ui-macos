import FoundationCore
import SwiftUI

struct OperationsView: View {
  enum Tab: String, CaseIterable {
    case team = "Team"
    case blockers = "Blockers"
    case reviews = "Reviews"
    case tasks = "Tasks"
    case updates = "Updates"
    case releases = "Releases"
  }
  let model: AppModel
  @Environment(\.dismiss) private var dismiss
  @State private var tab: Tab
  @State private var applying = false
  @State private var session: UUID?
  private let nested: Bool

  init(model: AppModel, fromUpdates: Bool = false) {
    self.model = model
    _session = .init(initialValue: model.operationsSession)
    self.nested = fromUpdates
    _tab = .init(initialValue: fromUpdates ? .updates : .team)
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Text("Operations").font(.title2.bold())
        Spacer()
        Picker("View", selection: $tab) {
          ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 580).disabled(applying)
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(applying)
      }
      Divider()
      if session != nil && session == model.operationsSession {
        switch tab {
        case .updates: OperationsUpdatesView(model: model, fromUpdates: nested)
        case .releases: OperationsReleasesView(model: model)
        default: WorkQueues(model: model, tab: $tab, applying: $applying, nested: nested)
        }
      } else {
        Text("Reconnect as Founder to view current operations.")
      }
    }
    .padding(20).frame(minWidth: 820, idealWidth: 936, minHeight: 525, idealHeight: 640)
    .interactiveDismissDisabled(applying)
    .onChange(of: model.operationsSession) { _, _ in dismiss() }
  }
}

private struct WorkQueues: View {
  let model: AppModel
  @Binding var tab: OperationsView.Tab
  @Binding var applying: Bool
  let nested: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var project = ""
  @State private var status = ""
  @State private var filter = ""
  @State private var focus: String?
  @State private var agents: [JSONValue] = []
  @State private var projects: [JSONValue] = []
  @State private var tasks: [JSONValue] = []
  @State private var findings: [JSONValue] = []
  @State private var cursors: [ReadQuery: String] = [:]
  @State private var selected: Set<String> = []
  @State private var reviewBatch = false
  @State private var busy = false
  @State private var error: String?
  @State private var result: String?
  @State private var refresh = UUID()
  @State private var request = UUID()
  @State private var observed: Date?

  private var queries: [ReadQuery] {
    let statuses: [String]
    switch tab {
    case .reviews: statuses = ["completed", "paused", "todo"]
    case .tasks: statuses = [status]
    default: statuses = ["in-progress", "todo", "paused", "completed", "backlogged", "draft"]
    }
    var list = statuses.map { ReadQuery(.tasks, project: project, status: $0) }
    if tab == .reviews || tab == .blockers {
      list.append(ReadQuery(.responsibilities, project: project))
    }
    return list
  }
  private var roster: [String: String] {
    Dictionary(
      (agents + projects).compactMap { record in
        guard let id = record.id else { return nil }
        return (id, record["name"]?.string ?? id)
      }, uniquingKeysWith: { first, _ in first })
  }

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Picker("Project", selection: $project) {
          Text("All projects").tag("")
          ForEach(projects, id: \.id) { Text($0["name"]?.display ?? "").tag($0.id ?? "") }
        }.labelsHidden().frame(maxWidth: 210)
        if tab == .tasks {
          Picker("Status", selection: $status) {
            Text("All statuses").tag("")
            ForEach(
              [
                "draft", "backlogged", "todo", "in-progress", "paused", "completed", "done",
                "cancelled", "wont-do",
              ], id: \.self
            ) {
              Text($0.capitalized).tag($0)
            }
          }.labelsHidden().frame(maxWidth: 160)
        }
        TextField(tab == .team ? "Find an agent" : "Filter loaded work", text: $filter)
          .textFieldStyle(.roundedBorder)
        if let focus, tab != .team {
          Button {
            self.focus = nil
          } label: {
            Label(
              roster[focus] ?? (focus.isEmpty ? "Unassigned" : focus), systemImage: "xmark.circle")
          }
        }
        if busy { ProgressView().controlSize(.small) }
        Button {
          refresh = UUID()
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
        }
      }.disabled(applying || busy)
      if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      if let result { Text(result).textSelection(.enabled) }
      if observed != nil {
        contents
      } else if busy {
        ProgressView("Reading work…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView("Work unavailable", systemImage: "exclamationmark.triangle")
      }
      HStack {
        if let observed {
          Text(
            "\(tasks.count) tasks · \(findings.count) checks\(cursors.isEmpty ? "" : " · partial counts")"
          )
          Text(observed, style: .time)
        }
        if !cursors.isEmpty {
          Button("Load more") { Task { await load(more: true) } }.disabled(busy || applying)
        }
        Spacer()
        if tab == .tasks || tab == .reviews {
          if model.founderAdministrationAvailable || applying {
            Button("Review selected (\(selected.count))") { reviewBatch = true }
              .disabled(selected.isEmpty || busy || applying).buttonStyle(.borderedProminent)
          } else {
            Text("Switch to manual mode for bulk changes.")
          }
        }
      }.foregroundStyle(.secondary)
    }
    .task(id: LoadKey(tab: tab, project: project, status: status, refresh: refresh)) {
      await load(more: false)
    }
    .onChange(of: tab) { _, new in
      selected.removeAll()
      filter = ""
      if new != .tasks { focus = nil }
    }
    .onChange(of: filter) { _, _ in selected.removeAll() }
    .onChange(of: focus) { _, _ in selected.removeAll() }
    .sheet(isPresented: $reviewBatch) {
      TaskBatchReview(
        model: model, tasks: tasks.filter { selected.contains($0.id ?? "") },
        agents: agents, applying: $applying
      ) { receipt in
        result = receipt
        selected.removeAll()
        refresh = UUID()
      }
    }
  }

  private struct LoadKey: Hashable {
    let tab: OperationsView.Tab
    let project, status: String
    let refresh: UUID
  }

  @ViewBuilder private var contents: some View {
    let names = roster
    let byID = Dictionary(
      projects.map { ($0.id ?? "", $0) }, uniquingKeysWith: { first, _ in first })
    let now = Int64((observed ?? .now).timeIntervalSince1970)
    let items = tasks.compactMap {
      WorkloadItem($0, project: byID[$0["project_id"]?.string ?? ""], now: now)
    }
    if tab == .team {
      team(
        WorkloadCounts.byWorker(items), hasUnassigned: items.contains { $0.worker.isEmpty },
        names: names)
    } else {
      let queue = items.filter { item in
        if tab == .blockers && !(item.blocked || item.overdue) { return false }
        if tab == .reviews
          && !(item.review || item.needsRetryReview
            || item.task["waiting"]?["kind"]?.string == "verification")
        {
          return false
        }
        if let focus, focus != item.worker { return false }
        return matches(
          [
            item.task["title"]?.string, item.reason, names[item.worker], names[item.owner],
            names[item.task["project_id"]?.string ?? ""], item.id,
          ] + item.responders.map { names[$0] })
      }
      let alerts = findings.filter { row in
        let state = row["last_outcome"]?.string
        return (state == "blocked" || (state == "attention" && tab == .reviews))
          && matches([
            row["title"]?.string, row["last_summary"]?.string, names[row["owner_id"]?.string ?? ""],
          ])
      }
      List {
        if !alerts.isEmpty {
          Section("Responsibility findings") {
            ForEach(alerts, id: \.id) { record in finding(record, names: names) }
          }
        }
        Section("Tasks") {
          ForEach(queue) { item in taskRow(item, names: names) }
        }
      }.overlay {
        if queue.isEmpty && alerts.isEmpty && !busy {
          ContentUnavailableView("No matches in loaded work", systemImage: "checklist")
        }
      }
    }
  }

  private func matches(_ fields: [String?]) -> Bool {
    filter.isEmpty || fields.contains { $0?.localizedCaseInsensitiveContains(filter) == true }
  }

  private func team(
    _ counts: [String: WorkloadCounts], hasUnassigned: Bool, names: [String: String]
  ) -> some View {
    let members = agents.filter {
      $0["active"]?.boolean != false
        && matches([$0["name"]?.string, $0["status"]?["text"]?.string, $0.id])
    }
    return VStack(alignment: .leading) {
      HStack {
        Text("Agent").frame(maxWidth: .infinity, alignment: .leading)
        ForEach(["Running", "Ready", "Blocked", "To verify", "Overdue"], id: \.self) {
          Text($0).frame(width: 74)
        }
        Color.clear.frame(width: 88, height: 1)
      }.padding(.horizontal, 14).font(.callout.weight(.medium))
      List {
        ForEach(members, id: \.id) { agent in
          member(
            agent, name: names[agent.id ?? ""] ?? "Unknown",
            counts: counts[agent.id ?? ""] ?? .init())
        }
        if hasUnassigned && filter.isEmpty {
          member(nil, name: "Unassigned", counts: counts[""] ?? .init())
        }
      }
      Text(
        "Ready counts approved TODOs in the loaded pages. Local agent checks still apply. Overdue uses each task’s escalation time."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func member(_ agent: JSONValue?, name: String, counts: WorkloadCounts) -> some View {
    let id = agent?.id ?? ""
    return HStack {
      VStack(alignment: .leading) {
        Button(name) {
          status = ""
          focus = id
          tab = .tasks
        }.buttonStyle(.link)
        if let agent {
          let state = agent["status"]
          let mode = agent["mode"]?.string ?? ""
          Text(
            [
              mode,
              state?["stale"]?.boolean == true ? "Stale report" : state?["text"]?.string ?? "",
            ]
            .filter { !$0.isEmpty }.joined(separator: " · ")
          ).lineLimit(1).foregroundStyle(.secondary).font(.caption)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      ForEach(
        Array(
          [counts.running, counts.ready, counts.blocked, counts.reviews, counts.overdue]
            .enumerated()), id: \.offset
      ) { _, value in
        Text("\(value)").monospacedDigit().frame(width: 74)
      }
      Group {
        if id.isEmpty {
          Color.clear.frame(height: 1)
        } else {
          Button("Diagnostics") {
            close()
            model.openAgentDiagnostics(id)
          }.buttonStyle(.link)
        }
      }.frame(width: 88)
    }.padding(.vertical, 5)
  }

  private func finding(_ row: JSONValue, names: [String: String]) -> some View {
    let owner = row["owner_id"]?.string ?? ""
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Button(row["title"]?.string ?? "Responsibility") { open(row.id) }.buttonStyle(.link)
        Text(row["last_outcome"]?.display ?? "").foregroundStyle(.orange)
        if row["paused"]?.boolean == true { Text("Paused") }
        Spacer()
        Text(names[owner] ?? owner)
        if let id = row["last_task_id"]?.string { Button("Linked task") { open(id) } }
      }
      Text(row["last_summary"]?.string ?? "").textSelection(.enabled)
      if let at = row["last_checked_at"]?.integer {
        Text(Date(timeIntervalSince1970: Double(at)), style: .relative).font(.caption)
          .foregroundStyle(.secondary)
      }
    }.padding(.vertical, 5)
  }

  private func taskRow(_ item: WorkloadItem, names: [String: String]) -> some View {
    let task = item.task
    let worker = item.worker.isEmpty ? "Unassigned" : names[item.worker] ?? item.worker
    let projectID = task["project_id"]?.string ?? ""
    return HStack(alignment: .top) {
      if tab != .blockers && model.founderAdministrationAvailable {
        Toggle(
          "Select \(task["title"]?.display ?? "")",
          isOn: Binding(
            get: { selected.contains(item.id) },
            set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } })
        )
        .toggleStyle(.checkbox).labelsHidden()
        .disabled(
          item.running || (!selected.contains(item.id) && selected.count >= TaskBatchAction.limit))
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Button(task["title"]?.string ?? item.id) { open(item.id) }.buttonStyle(.link)
          Spacer()
          if item.overdue { Text("Overdue").foregroundStyle(.orange) }
          Text(item.status).font(.callout)
          if let updated = task["updated_at"]?.integer {
            Text(Date(timeIntervalSince1970: Double(updated)), style: .relative).foregroundStyle(
              .secondary)
          }
        }
        Text(
          [names[projectID] ?? projectID, worker, "P\(task["priority"]?.display ?? "?")"].joined(
            separator: " · ")
        )
        .foregroundStyle(.secondary).font(.caption)
        if !item.reason.isEmpty { Text(item.reason).textSelection(.enabled) }
        if !item.responders.isEmpty {
          Text("Requested from " + item.responders.map { names[$0] ?? $0 }.joined(separator: ", "))
        }
        if !item.owner.isEmpty && item.worker != item.owner {
          Text("Owner · \(names[item.owner] ?? item.owner)")
        }
        if let pending = task["pending_dependencies"]?.array, !pending.isEmpty {
          DisclosureGroup("Prerequisites (\(pending.count))") {
            ForEach(pending, id: \.self) { dep in
              Button(dep.display) { open(dep.string) }.buttonStyle(.link)
            }
          }
        }
      }
    }.padding(.vertical, 5)
  }

  private func close() {
    dismiss()
    if nested { model.showingFoundationUpdates = false }
  }

  private func open(_ id: String?) {
    guard let id, let ref = EntityReference(id: id) else { return }
    close()
    model.openReference(ref)
  }

  private func load(more: Bool) async {
    guard let session = model.operationsSession else { return }
    let token = UUID()
    request = token
    busy = true
    error = nil
    selected.removeAll()
    if !more {
      cursors = [:]
      tasks = []
      agents = []
      findings = []
      observed = nil
    }
    defer { if request == token { busy = false } }
    do {
      if !more {
        async let team = model.operationsPage(ReadQuery(.agents))
        async let catalog = model.operationsPage(ReadQuery(.projects))
        let records = try await (team, catalog)
        guard request == token else { return }
        agents = records.0.array ?? []
        projects = records.1.array ?? []
      }
      var newTasks = tasks
      var newFindings = findings
      var next = cursors
      for base in queries {
        guard request == token, model.operationsSession == session, !Task.isCancelled else {
          return
        }
        if more && cursors[base] == nil { continue }
        var query = base
        query.cursor = cursors[base] ?? ""
        do {
          let page = try await model.operationsPage(query)
          guard request == token else { return }
          let rows = page["items"]?.array ?? []
          if query.kind == .tasks { newTasks += rows } else { newFindings += rows }
          let cursor = page["next_cursor"]?.string ?? ""
          guard cursor.isEmpty || cursor != query.cursor else {
            throw CLIFailure.protocolError(
              "The same page was returned twice. Refresh before continuing.")
          }
          next[base] = cursor.isEmpty ? nil : cursor
        } catch is CancellationError { return } catch
          where query.kind == .responsibilities && !Task.isCancelled
        {
          guard request == token else { return }
          self.error = "Responsibility checks unavailable. \(error.localizedDescription)"
        }
      }
      guard request == token, !Task.isCancelled else { return }
      tasks = unique(newTasks)
      findings = unique(newFindings)
      cursors = next
      if !more { observed = .now }
    } catch is CancellationError { return } catch {
      guard request == token, !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }

  private func unique(_ records: [JSONValue]) -> [JSONValue] {
    var seen: [String: Int] = [:]
    var rows: [JSONValue] = []
    for record in records {
      guard let id = record.id else { continue }
      if let index = seen[id] {
        if (rows[index]["revision"]?.integer ?? 0) < (record["revision"]?.integer ?? 0) {
          rows[index] = record
        }
      } else {
        seen[id] = rows.count
        rows.append(record)
      }
    }
    return rows
  }
}
