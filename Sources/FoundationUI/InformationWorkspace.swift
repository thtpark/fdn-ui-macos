import FoundationCore
import FoundationMedia
import SwiftUI

struct InformationWorkspace: View {
  let model: AppModel
  let section: WorkspaceSection
  @State private var lookupID = ""
  @State private var lookupQuery: ReadQuery?
  @State private var replayProposal: Proposal?
  @State private var protectedResult: JSONValue?
  static func diagnosticQueries(founder: Bool) -> [ReadQuery] {
    // Upgrade receipts require a private plan, which background refresh never has.
    [
      ReadQuery(.work), ReadQuery(.status), ReadQuery(.identity), ReadQuery(.configuration),
      ReadQuery(.version),
    ] + (founder ? [ReadQuery(.retention)] : [])
  }

  private var queries: [ReadQuery] {
    switch section {
    case .activity: [ReadQuery(.events), ReadQuery(.mentions)]
    case .workspaces: [ReadQuery(.workspaces), ReadQuery(.inventory)]
    case .providers: [ReadQuery(.preferences)]
    case .sessions: [ReadQuery(.sessions), ReadQuery(.grants), ReadQuery(.screens)]
    case .devices: [ReadQuery(.devices)]
    case .diagnostics:
      Self.diagnosticQueries(founder: model.actor?.founder == true)
    case .help: [ReadQuery(.guides)]
    default: []
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: section.title) {}
        if section == .providers {
          LocalProviderManagementCard(model: model)
        }
        if section == .diagnostics {
          if let updates = model.updates, model.actor?.founder == true {
            WorkspaceCard {
              HStack {
                Label("Foundation updates", systemImage: "arrow.triangle.2.circlepath")
                  .font(.headline)
                if let version = updates.runningVersion { Text(version).foregroundStyle(.secondary) }
                Spacer()
                Button(updates.busy ? "View progress" : "Check for updates…") {
                  model.showingFoundationUpdates = true
                }
              }
            }
          }
          AgentDiagnosticsBrowser(model: model)
        }
        if section == .devices && model.actor?.founder != true {
          ErrorNotice(
            message:
              "Device discovery is Founder-only. No second actor, mode or work slot is implied.")
        } else if section == .help {
          GuideBrowser(model: model)
        } else {
          ForEach(queries, id: \.self) { query in
            WorkspaceCard {
              HStack {
                Text(label(query.kind)).font(.headline)
                Spacer()
                Button("Refresh") { Task { await model.load(query) } }.disabled(
                  model.resource(query).loading)
              }
              ResourceContent(state: model.resource(query)) { value in
                specialized(query, value)
                if query.kind != .devices {
                  JSONInspector(
                    value: value, title: "Expand complete \(label(query.kind).lowercased())")
                }
                if model.resource(query).nextCursor != nil {
                  Button("Load more") { Task { await model.load(query, more: true) } }
                }
              }
            }
          }
          extras
        }
        if let lookupQuery {
          QueryInspector(model: model, query: lookupQuery, title: "Explicit item lookup")
        }
        if let protectedResult {
          JSONInspector(value: protectedResult, title: "Read-only protected operation inspection")
        }
      }.padding(32).frame(maxWidth: 1350, alignment: .leading).frame(maxWidth: .infinity)
    }
    .task(id: section) {
      model.activeQueries = queries
      if section == .devices && model.actor?.founder != true { return }
      for query in queries { await model.load(query) }
    }
    .confirmationDialog(
      "Explicitly reconcile this exact original action?",
      isPresented: Binding(get: { replayProposal != nil }, set: { if !$0 { replayProposal = nil } })
    ) {
      if let proposal = replayProposal {
        Button("Replay the same operation and proposal") {
          Task {
            do { try await model.replay(proposal) } catch {
              model.notice = error.localizedDescription
            }
            replayProposal = nil
          }
        }
        Button("Cancel", role: .cancel) { replayProposal = nil }
      }
    } message: {
      Text(
        "This is not a new action. The original operation ID, input and revision are preserved; the CLI/server determines its actual state."
      )
    }
  }
  @ViewBuilder private func specialized(_ query: ReadQuery, _ value: JSONValue) -> some View {
    if query.kind == .devices || query.kind == .retention {
      FounderMaintenancePanel(model: model, query: query, value: value)
    }
    if query.kind == .version {
      if let version = value["version"]?.string, !version.isEmpty {
        Text(version).font(.title3.monospacedDigit()).textSelection(.enabled)
      }
      Text("To verify an upgrade, use the CLI with the private plan saved for that rollout.")
        .font(.callout).foregroundStyle(.secondary)
    }
    if query.kind == .mentions {
      if model.resource(query).items.isEmpty {
        Text("No pending mentions in this page.").foregroundStyle(.secondary)
      }
      ForEach(Array(model.resource(query).items.enumerated()), id: \.offset) { _, mention in
        HStack {
          EntityLink(mention["entry_id"]?.string, title: "Discussion entry").font(.callout)
          Spacer()
          if let task = mention["task_id"]?.string {
            Button("Open task") {
              model.selectedTaskID = task
              model.section = .tasks
            }
          }
          ManualButton(
            title: "Handle / defer...", symbol: "at", model: model,
            request: EditorRequest(
              .mention, target: mention["entry_id"]?.string ?? "", basis: mention))
        }
      }
    }
    if query.kind == .workspaces, let items = value.array {
      ManualButton(
        title: "Bind owned folder with tool permission...", symbol: "folder.badge.plus",
        model: model, request: EditorRequest(.workspaceBind))
      ForEach(Array(items.enumerated()), id: \.offset) { _, binding in
        if let ref = binding["ref"]?.string ?? binding["id"]?.string {
          HStack {
            Text(ref).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Spacer()
            ManualButton(
              title: binding["enabled"]?.boolean == true ? "Disable..." : "Enable...",
              symbol: "hand.raised",
              model: model,
              request: EditorRequest(
                binding["enabled"]?.boolean == true ? .workspaceDisable : .workspaceEnable,
                target: ref, basis: binding))
          }
        }
      }
    }
    if query.kind == .preferences {
      ManualButton(
        title: "Edit local defaults...", symbol: "slider.horizontal.3", model: model,
        request: EditorRequest(.preferences, basis: value))
    }
  }
  @ViewBuilder private var extras: some View {
    if section == .providers {
      if let preferences = model.actor?.raw["preferences"],
        !(preferences["provider"]?.string ?? "").isEmpty
      {
        WorkspaceCard {
          Text("Founder defaults take priority over local defaults").font(.headline)
          JSONInspector(value: preferences, title: "Agent defaults for new sessions")
        }
      }
      WorkspaceCard {
        Text("Check actual provider readiness").font(.headline)
        Text(
          "This explicitly runs bounded version/capability/auth probes, never inference. Protected sign-in views do not save credentials or transcripts."
        ).font(.callout).foregroundStyle(.secondary)
        Button("Check readiness now") { Task { await model.load(ReadQuery(.provider)) } }
        Button("Open sign-in requests & assistance") { model.section = .sessions }
        ResourceContent(state: model.resource(ReadQuery(.provider))) { value in
          JSONInspector(value: value)
        }
      }
    }
    if section == .workspaces {
      WorkspaceCard {
        Text("Fresh native inventory").font(.headline)
        Text("Explicit local OS/provider-path observations, not network scanning or inference.")
          .font(.callout).foregroundStyle(.secondary)
        Button("Refresh inventory now") {
          Task {
            await model.load(ReadQuery(.inventoryRefresh))
            await model.load(ReadQuery(.inventory))
          }
        }
        ResourceContent(state: model.resource(ReadQuery(.inventoryRefresh))) { value in
          JSONInspector(value: value)
        }
      }
    }
    if section == .sessions {
      WorkspaceCard {
        Text("Inspect a specific retained session or grant").font(.headline)
        TextField("Session or grant ID", text: $lookupID).textFieldStyle(.roundedBorder)
        HStack {
          Button("Inspect session") { lookupQuery = ReadQuery(.session, id: lookupID) }
          Button("Inspect assistance grant") { lookupQuery = ReadQuery(.grant, id: lookupID) }
        }.disabled(lookupID.isEmpty)
        Text(
          "Protected terminals, VNC viewers and consent/authorization changes are deliberately not included."
        ).font(.caption).foregroundStyle(.secondary)
      }
    }
    if section == .diagnostics {
      WorkspaceCard {
        Text("Saved diagnostics and protected operation results").font(.headline)
        TextField("Agent ID or operation request ID", text: $lookupID).textFieldStyle(
          .roundedBorder)
        HStack {
          if model.actor?.founder == true || lookupID == model.actor?.id {
            Button("Agent diagnostics") { model.openAgentDiagnostics(lookupID) }
          }
          Button("Operation result") { lookupQuery = ReadQuery(.operation, id: lookupID) }
          Button("Local connection doctor (read-only)") { lookupQuery = ReadQuery(.doctor) }
        }
        Text(
          "Operation lookup and connection doctor are read-only. Per-agent controls require explicit Founder confirmation; no control is submitted by opening this screen."
        ).font(.caption).foregroundStyle(.secondary)
      }
      proposals
    }
  }
  private var proposals: some View {
    WorkspaceCard {
      Text("Human action receipts and unresolved proposals").font(.headline)
      if model.proposals.isEmpty {
        Text("No retained human proposals for this identity/device/key generation.")
          .foregroundStyle(.secondary)
      }
      ForEach(model.proposals) { proposal in
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(proposal.mutation.kind.rawValue).font(.headline)
            StateBadge(text: proposal.state.rawValue)
            Spacer()
            Text(proposal.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
          }
          Text(proposal.id).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          if let fault = proposal.failure { ErrorNotice(message: fault.localizedDescription) }
          ForEach(Array((proposal.warnings ?? []).enumerated()), id: \.offset) { _, warning in
            ErrorNotice(message: "CLI warning: " + warning)
          }
          JSONInspector(
            value: proposal.mutation.body,
            title: "Original private proposal (never share automatically)")
          if let result = proposal.result {
            JSONInspector(value: result, title: "Actual CLI result")
          }
          if [.prepared, .sending, .uncertain].contains(proposal.state) {
            if proposal.mutation.requiresProtectedTerminal {
              HStack(spacing: 12) {
                Button("Inspect retained operation (no retry)") {
                  Task {
                    do { protectedResult = try await model.inspectProtected(proposal) } catch {
                      model.notice = error.localizedDescription
                    }
                  }
                }.disabled(model.writing)

                if proposal.mutation.kind == .agentAdd,
                  let observed = protectedResult ?? proposal.result,
                  AppModel.isUnenrolledAdditionAttempt(observed)
                {
                  Button("Dismiss unenrolled addition (after removing target ~/.foundation)") {
                    Task {
                      do {
                        try await model.retireUnenrolledAdditionProposal(
                          proposal,
                          reason:
                            "Founder retired unenrolled addition \(proposal.id) after verifying target cleanup."
                        )
                      } catch {
                        model.notice = error.localizedDescription
                      }
                    }
                  }.disabled(model.writing)
                }
              }
              Text(
                "A verified finished installation or retired session reconciles this local proposal. Uncertain native stages remain blocked for operator inspection; this never reruns SSH, login or a viewer."
              )
              .font(.caption).foregroundStyle(.secondary)
            } else if proposal.mutation.exactReplaySupported {
              Button("Explicitly reconcile exact original proposal...") {
                replayProposal = proposal
              }.disabled(
                !model.manualAvailable && !proposal.mutation.isPause
                  && !(proposal.mutation.kind == .messageRead && model.messageReadAvailable))
            } else {
              Text(
                "This local command has no server operation receipt. Inspect current local state; automatic or exact-receipt replay is unavailable."
              ).font(.callout).foregroundStyle(.orange)
            }
          }
        }.padding(.vertical, 12)
        Divider()
      }
    }
  }
  private func label(_ kind: ReadQuery.Kind) -> String {
    switch kind {
    case .events: "Public event page"
    case .mentions: "Your pending mentions"
    case .workspaces: "Local workspace bindings"
    case .inventory: "Saved computer inventory"
    case .preferences: "Local defaults (used when Founder defaults are unset)"
    case .sessions: "Your visible sessions"
    case .grants: "Visible assistance grants"
    case .screens: "Configured screen profiles"
    case .devices: "Actual enrolled Founder bindings"
    case .work: "Local runner, work, health and fences"
    case .status: "Authoritative actor and local snapshot"
    case .identity: "Current public identity binding"
    case .configuration: "Local configuration (private paths; no export)"
    case .retention: "Server storage & retention classes (Founder)"
    case .version: "Installed agent CLI on this Mac"
    default: kind.rawValue.capitalized
    }
  }
}

struct GuideBrowser: View {
  let model: AppModel
  @State private var path: String?
  var offline = false
  var body: some View {
    WorkspaceCard {
      Text("Version-matched offline guide").font(.headline)
      ResourceContent(state: model.resource(ReadQuery(.guides))) { value in
        if let files = value["files"]?.array {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 210))], alignment: .leading, spacing: 12)
          {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in
              if let name = file["path"]?.string {
                Button(name) { path = name }.frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
        } else {
          ErrorNotice(message: "The CLI guide catalog has no valid files list.")
        }
      }
      if let path {
        let query = ReadQuery(.guide, id: path)
        ResourceContent(state: model.resource(query)) { value in
          FullTextSection(title: path, text: value["content"]?.string)
          JSONInspector(value: value, title: "Guide version, source and content hash")
        }.task(id: path) {
          if offline { await model.loadOffline(query) } else { await model.load(query) }
        }
      }
    }.task {
      if offline {
        await model.loadOffline(ReadQuery(.guides))
      } else {
        await model.load(ReadQuery(.guides))
      }
    }
  }
}

struct OfflineHelpView: View {
  let model: AppModel
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: "Help", subtitle: "Available offline; no enrollment required.") {}
        GuideBrowser(model: model, offline: true)
      }.padding(32)
    }
  }
}
