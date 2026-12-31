import FoundationCore
import SwiftUI

struct OperationsUpdatesView: View {
  let model: AppModel
  let fromUpdates: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var rows: [JSONValue] = []
  @State private var manifest: JSONValue?
  @State private var fleetError: String?
  @State private var discoveryError: String?
  @State private var busy = false
  @State private var refresh = UUID()
  @State private var filter = ""
  @State private var selected: String?
  @State private var observed: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Agent updates").font(.headline)
        if let version = manifest?["release"]?.string ?? model.updates?.runningVersion {
          Text("Foundation \(version)").foregroundStyle(.secondary)
        }
        if let observed { Text(observed, style: .time).foregroundStyle(.secondary) }
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button("Refresh") { refresh = UUID() }.disabled(busy)
        if !fromUpdates, model.updates != nil {
          Button("Foundation Updates") {
            dismiss()
            model.showingFoundationUpdates = true
          }
        }
      }
      if let fleetError {
        Text("Individual states unavailable. \(fleetError)").foregroundStyle(.secondary)
          .textSelection(.enabled)
      }
      HStack(alignment: .top, spacing: 16) {
        roster.frame(width: 275)
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            if let id = selected {
              HStack {
                Text(model.name(for: id)).font(.title3.bold())
                Spacer()
                Button("Open diagnostics") {
                  dismiss()
                  if fromUpdates { model.showingFoundationUpdates = false }
                  model.openAgentDiagnostics(id)
                }
              }
              if let row = rows.first(where: { $0["context_key"]?.string == id }) {
                Text(row["state"]?.display.capitalized ?? "Unknown").font(.headline)
                if let reason = row["text"]?.string, !reason.isEmpty {
                  Text(reason).foregroundStyle(.orange).textSelection(.enabled)
                }
              }
              AgentEnvironmentView(model: model, agentID: id)
                .task(id: id + refresh.uuidString) {
                  await model.load(ReadQuery(.environment, id: id))
                }
            } else {
              Text("Select an agent to inspect its reported versions and available disk space.")
                .foregroundStyle(.secondary)
            }
            Divider()
            protocolReport
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
        }
      }
    }.task(id: refresh) { await load() }
  }

  private var roster: some View {
    let names = Dictionary(
      model.agents.map { ($0.id ?? "", $0["name"]?.string ?? $0.id ?? "") },
      uniquingKeysWith: { first, _ in first })
    let members = rows.filter { row in
      let id = row["context_key"]?.string ?? ""
      return filter.isEmpty || (names[id] ?? id).localizedCaseInsensitiveContains(filter)
        || row["state"]?.string?.localizedCaseInsensitiveContains(filter) == true
    }
    return VStack(alignment: .leading) {
      TextField("Find an agent or state", text: $filter).textFieldStyle(.roundedBorder)
      List(members, id: \.self, selection: $selected) { row in
        if let id = row["context_key"]?.string {
          VStack(alignment: .leading) {
            Text(names[id] ?? id).fontWeight(.medium)
            Text(row["state"]?.display.capitalized ?? "Unknown").font(.callout)
              .foregroundStyle(row["state"]?.string == "blocked" ? Color.orange : Color.secondary)
          }.tag(id).padding(.vertical, 4)
        }
      }.overlay {
        if !busy && members.isEmpty { Text("No matching agents").foregroundStyle(.secondary) }
      }
    }
  }

  @ViewBuilder private var protocolReport: some View {
    Text("Protocol compatibility · connected server profile").font(.headline)
    if let discoveryError { Text(discoveryError).foregroundStyle(.secondary) }
    if let manifest {
      Text(manifest["profile"]?.display ?? "").font(.callout)
      let notices = manifest["notices"]?.array ?? []
      let unsupported = manifest["unsupported"]?.array ?? []
      if unsupported.isEmpty && notices.isEmpty {
        Text("No warnings reported for this profile.").foregroundStyle(.secondary)
      }
      ForEach(unsupported, id: \.self) { op in
        Text("Unsupported · \(op.display)").foregroundStyle(.orange)
      }
      ForEach(notices, id: \.self) { notice in
        VStack(alignment: .leading, spacing: 6) {
          Text(notice["operation"]?.display ?? "Operation").fontWeight(.semibold)
          Text(
            "Deprecated \(notice["deprecated_in"]?.display ?? "—") · Removal \(notice["removed_in"]?.display ?? "—")"
          )
          Text("Replacement · \(notice["replacement"]?.display ?? "—")")
          Text(notice["migration"]?.string ?? "").textSelection(.enabled)
        }
      }
    }
  }

  private func load() async {
    busy = true
    manifest = nil
    fleetError = nil
    discoveryError = nil
    observed = nil
    rows = []
    do {
      let report = try await model.operationsRead(.fleet)
      rows = report.array ?? []
      observed = .now
    } catch {
      guard !Task.isCancelled else { return }
      fleetError = error.localizedDescription
      rows = model.agents.compactMap { agent in
        guard let id = agent.id, id != model.actor?.id, agent["active"]?.boolean == true else {
          return nil
        }
        return .object(["context_key": .string(id)])
      }
    }
    if !rows.contains(where: { $0["context_key"]?.string == selected }) { selected = nil }
    do { manifest = try await model.operationsRead(.capabilities) } catch {
      guard !Task.isCancelled else { return }
      discoveryError = error.localizedDescription
    }
    busy = false
  }
}
