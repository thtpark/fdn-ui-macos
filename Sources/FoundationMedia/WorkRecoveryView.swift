import FoundationCore
import SwiftUI

struct WorkRecoveryView: View {
  let model: AppModel
  let agentID: String
  let enabled: Bool
  @Environment(\.scenePhase) private var scene
  @State private var selection: WorkRecovery.Item?

  private var query: ReadQuery { ReadQuery(.workRecovery, id: agentID) }

  var body: some View {
    let state = model.resource(query)
    VStack(alignment: .leading, spacing: 12) {
      if let failure = state.failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      if let value = state.value, let report = try? WorkRecovery(value, agentID: agentID) {
        if report.stale {
          Label("Waiting for a current recovery report", systemImage: "clock")
            .foregroundStyle(.orange)
        }
        if let first = report.items.first {
          HStack {
            Text("Work recovery").font(.headline)
            Spacer()
            Button("Refresh", systemImage: "arrow.clockwise") {
              Task { await model.load(query, fresh: true) }
            }
            .labelStyle(.iconOnly).disabled(state.loading)
          }
          let observation = Date(timeIntervalSince1970: TimeInterval(report.observedAt))
          Text("Isolated operations \(first.waitingCount) · Reported \(observation.formatted())")
            .font(.caption).foregroundStyle(.secondary)
          ForEach(report.items) { item in
            operation(item, report: report, state: state)
          }
        }
      }
    }
    .onChange(of: agentID) { selection = nil }
    .task(id: scene == .active ? agentID : nil) {
      guard scene == .active else { return }
      // This optional endpoint is separate from the legacy diagnostics subscription.
      while !Task.isCancelled {
        await model.load(query, fresh: true)
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
      }
    }
    .confirmationDialog(
      "Recheck this operation?",
      isPresented: Binding(
        get: { selection != nil }, set: { if !$0 { selection = nil } }),
      titleVisibility: .visible, presenting: selection
    ) { item in
      Button("Request recheck") { recheck(item, state: state) }
        .disabled(!enabled || state.loading || state.failure != nil)
      Button("Cancel", role: .cancel) {}
    } message: { item in
      Text(
        "\(model.name(for: agentID)) will check \(item.phase) (\(item.id.prefix(12))) again. Existing holds, approval requirements and retry limits stay in place."
      )
    }
  }

  private func operation(
    _ item: WorkRecovery.Item, report: WorkRecovery, state: ResourceState
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(item.phase.replacingOccurrences(of: "-", with: " ").capitalized).bold()
        Text(item.state.replacingOccurrences(of: "-", with: " ").capitalized)
          .foregroundStyle(.secondary)
        Spacer()
        Text(item.id.prefix(12)).font(.caption.monospaced()).foregroundStyle(.secondary)
      }
      Text(item.reason)
      if let task = item.taskID {
        if EntityReference(id: task)?.kind == .task { EntityLink(task) } else { Text(task) }
      }
      HStack {
        let age = Duration.seconds(report.observedAt - item.blockedSince)
        let elapsed = age.formatted(
          .units(
            allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        )
        Text("Blocked for \(elapsed)")
        Text("Attempts \(item.attempts)")
      }
      .font(.callout).monospacedDigit().foregroundStyle(.secondary)
      if item.nextRetry > 0 {
        let retry = Date(timeIntervalSince1970: TimeInterval(item.nextRetry))
        Text("Next retry \(retry.formatted(date: .abbreviated, time: .standard))")
          .font(.callout)
      }
      Label(item.nextAction, systemImage: "arrow.right.circle")
      if item.canRecheck, model.actor?.founder == true {
        if model.availableCommands.contains("agent recheck") {
          Button("Recheck…", systemImage: "arrow.triangle.2.circlepath") { selection = item }
            .disabled(!enabled || state.loading || state.failure != nil || report.stale)
            .accessibilityIdentifier("recheck-work-\(item.id)")
        } else {
          Text("Update the local CLI to recheck this operation.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func recheck(_ item: WorkRecovery.Item, state: ResourceState) {
    guard enabled, state.failure == nil, !state.loading, let value = state.value,
      let report = try? WorkRecovery(value, agentID: agentID), report.permitsRecheck(of: item.id)
    else {
      model.notice = "Refresh the report and choose a current operation."
      return
    }
    let mutation = Mutation(
      .workRecheck, target: agentID,
      body: .object([
        "recovery_id": .string(item.id),
        "reason": .string("Founder requested an eligibility check for this operation."),
      ]))
    Task {
      do { _ = try await model.perform(mutation, notifyOnSuccess: false) } catch {
        model.notice = error.localizedDescription
      }
    }
  }
}
