import FoundationCore
import SwiftUI

/// Keep party-owned sessions and revocable grants reachable even after a
/// machine disappears from the active registry.
struct SessionRoster {
  let ids: [String]
  let sessions: [String: [JSONValue]]
  let permissions: [String: [JSONValue]]

  init(agents: [JSONValue], actor: String?, sessions: [JSONValue], grants: [JSONValue]) {
    let mine = grants.filter {
      $0["active"]?.boolean == true && $0["purpose"]?.string == "authentication"
        && $0["requester_id"]?.string == actor && actor != nil
    }
    self.permissions = Dictionary(grouping: mine, by: { $0["target_id"]?.string ?? "" })
    // The input lease belongs to its parent, not a second screen or terminal.
    let visible = sessions.filter { $0["purpose"]?.string != "sharing-input" }
    self.sessions = Dictionary(grouping: visible, by: { $0["target_id"]?.string ?? "" })
    let available = agents.filter { $0.id != actor && $0["active"]?.boolean == true }.compactMap(
      \.id)
    let other = Set(self.sessions.keys).union(self.permissions.keys).subtracting(available)
    self.ids = available + other.filter { !$0.isEmpty }.sorted()
  }

  func initialSelection(_ preferred: String?) -> String? {
    if let preferred, ids.contains(preferred) { return preferred }
    return ids.first { sessions[$0]?.isEmpty == false } ?? ids.first
  }

  static func matches(_ grant: JSONValue, provider: String) -> Bool {
    let bound = grant["provider"]?.string ?? ""
    return bound.isEmpty || bound == provider
  }
}

enum AssistanceTab: String, CaseIterable {
  case live = "Live"
  case signIn = "Sign-in"
  case access = "Access"
}

struct AssistanceWorkspace: View {
  @Bindable var model: AppModel
  @State private var filter = ""
  @State private var tab: AssistanceTab = .live
  @State private var choseDefault = false
  private var baseQueries: [ReadQuery] {
    [ReadQuery(.sessions), ReadQuery(.grants), ReadQuery(.agents), model.inboxQuery]
  }

  var body: some View {
    let roster = SessionRoster(
      agents: model.agents, actor: model.actor?.id,
      sessions: model.resource(.init(.sessions)).items,
      grants: model.resource(.init(.grants)).items)
    let selection = model.selectedAgentID.flatMap { roster.ids.contains($0) ? $0 : nil }
    HStack(spacing: 0) {
      sidebar(roster)
      Divider()
      if let id = selection {
        AssistanceAgentPane(
          model: model, targetID: id, tab: $tab, sessions: roster.sessions[id] ?? [],
          permissions: roster.permissions[id] ?? []
        ).id(id)
      } else {
        ContentUnavailableView("Select an agent", systemImage: "display")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onChange(of: roster.ids, initial: true) { _, ids in
      // Only choose a default at entry. Never let a late response change
      // the target of an in-progress action or redirect a sign-in request.
      guard !choseDefault, !ids.isEmpty else { return }
      choseDefault = true
      guard selection == nil, model.pendingAssistanceProvider == nil else { return }
      model.selectedAgentID = roster.initialSelection(model.selectedAgentID)
    }
    .onChange(of: model.pendingAssistanceProvider, initial: true) { _, requested in
      if requested != nil { tab = .signIn }
    }
    .task {
      async let sessions: Void = model.load(ReadQuery(.sessions))
      async let grants: Void = model.load(ReadQuery(.grants))
      async let agents: Void = model.load(ReadQuery(.agents))
      async let inbox: Void = model.load(model.inboxQuery)
      _ = await (sessions, grants, agents, inbox)
    }
    .task(id: liveTarget(selection)) {
      guard !Task.isCancelled else { return }
      guard let id = liveTarget(selection) else {
        model.activeQueries = baseQueries
        return
      }
      let sharing = ReadQuery(.sharing, id: id)
      let active = ReadQuery(.sharingSessions, id: id)
      model.activeQueries = baseQueries + [sharing, active]
      async let resources: Void = model.load(sharing)
      await model.load(active)
      await resources
    }
  }

  private func liveTarget(_ selection: String?) -> String? {
    guard let selection, model.actor?.founder == true, selection != model.actor?.id,
      model.agents.contains(where: { $0.id == selection && $0["active"]?.boolean == true })
    else { return nil }
    return selection
  }

  private func sidebar(_ roster: SessionRoster) -> some View {
    let matching = roster.ids.filter {
      filter.isEmpty || model.name(for: $0).localizedCaseInsensitiveContains(filter)
    }
    return VStack(alignment: .leading, spacing: 12) {
      Text("Agents").font(.title2.bold())
      TextField("Find an agent", text: $filter).textFieldStyle(.roundedBorder)
      if let error = model.resource(.init(.agents)).failure { ErrorNotice(message: error) }
      List(
        selection: Binding(
          get: { model.selectedAgentID },
          set: { id in
            guard let id, roster.ids.contains(id) else { return }
            if id != model.selectedAgentID { model.pendingAssistanceProvider = nil }
            model.selectedAgentID = id
          })
      ) {
        ForEach(matching, id: \.self) { id in
          HStack(spacing: 10) {
            Image(systemName: "desktopcomputer").frame(width: 32, height: 32)
              .background(.secondary.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
              Text(model.name(for: id)).fontWeight(.semibold).lineLimit(1)
              if let active = roster.sessions[id], !active.isEmpty {
                Label(
                  "\(active.count) session\(active.count == 1 ? "" : "s")",
                  systemImage: "dot.radiowaves.left.and.right"
                )
                .font(.caption)
              } else if let agent = model.agents.first(where: { $0.id == id }) {
                Text(agent["status"]?["text"]?.string ?? agent["mode"]?.string ?? "Available")
                  .lineLimit(1).font(.caption).foregroundStyle(.secondary)
              }
            }
          }.padding(.vertical, 7).tag(id)
        }
      }.listStyle(.plain).accessibilityIdentifier("session-agent-list")
      if matching.isEmpty && !filter.isEmpty {
        Text("No matching agents").foregroundStyle(.secondary)
      }
    }
    .padding(16).frame(minWidth: 220, idealWidth: 254, maxWidth: 300).background(.background)
  }
}

/// A closed viewer or a sent request says nothing about account state. Only
/// the validated per-computer observation can mark a provider as verified.
struct SessionCatalog: View {
  let model: AppModel
  let target: String
  let provider: String
  @State private var catalog: AuthenticatedModelOptions?
  @State private var failure: String?
  @State private var revision = 0
  @State private var loading = true

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Account & models", systemImage: "key")
        Spacer()
        if loading { ProgressView().controlSize(.small) }
        Button("Refresh models") { revision += 1 }.disabled(loading)
      }
      if let failure { ErrorNotice(message: failure) }
      if let catalog, catalog.agentID == target {
        if catalog.computers.isEmpty {
          Text("Waiting for this agent to report its model catalog.").foregroundStyle(.secondary)
        } else {
          TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 10) {
              ForEach(catalog.computers) { computer in
                let current = catalog.providers(on: computer.id).first { $0.id == provider }
                let saved =
                  provider == "codex"
                  && catalog.savedCodex(
                    on: computer.id, target: target, founder: model.actor?.founder == true,
                    editor: .preferences) != nil
                if catalog.computers.count > 1 { Text(computer.name).fontWeight(.medium) }
                LabeledContent("Account") {
                  if current != nil {
                    Label("Verified", systemImage: "checkmark.circle").foregroundStyle(.green)
                  } else {
                    Text(saved ? "Login saved · unverified" : "No current verification")
                      .foregroundStyle(.secondary)
                  }
                }
                if let current, !current.models.isEmpty {
                  DisclosureGroup("\(current.models.count) available models") {
                    Text(current.models.joined(separator: ", ")).font(.callout).textSelection(
                      .enabled)
                  }
                } else {
                  LabeledContent("Model catalog", value: "No verified models")
                }
              }
            }
          }
        }
      }
    }
    .task(id: revision) {
      failure = nil
      loading = true
      catalog = nil
      do {
        let updated = try await model.readModelOptions(target)
        guard !Task.isCancelled else { return }
        catalog = updated
      } catch {
        guard !Task.isCancelled else { return }
        failure = error.localizedDescription
      }
      loading = false
    }
  }
}
