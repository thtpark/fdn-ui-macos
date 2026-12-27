import FoundationCore
import FoundationMedia
import SwiftUI

struct RegistryWorkspace: View {
  @Bindable var model: AppModel
  let kind: ReadQuery.Kind
  @State private var search = ""
  private var query: ReadQuery { ReadQuery(kind) }
  private var agentRegistry: Bool { kind == .agents }
  private var selected: Binding<String?> {
    agentRegistry ? $model.selectedAgentID : $model.selectedProjectID
  }
  private var detailQuery: ReadQuery? {
    selected.wrappedValue.map { ReadQuery(agentRegistry ? .agent : .project, id: $0) }
  }

  private var responsibilityQuery: ReadQuery? {
    guard model.actor?.founder == true else { return nil }
    let id = selected.wrappedValue ?? ""
    if (agentRegistry && id == model.actor?.id) || (!agentRegistry && id == "project_adhoc") {
      return nil
    }
    return ReadQuery(
      .responsibilities, project: agentRegistry ? "" : id, assignee: agentRegistry ? id : "",
      limit: 25)
  }
  var body: some View {
    let list = query
    let detailQuery = self.detailQuery
    let responsibilityQuery = self.responsibilityQuery
    let observed = [detailQuery, responsibilityQuery, list].compactMap { $0 }
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text(agentRegistry ? "Agents" : "Projects").font(.title2.bold())
          Spacer()
          if agentRegistry && model.announcementAuthorityAvailable {
            Button("Announce...") { model.announcement = AnnouncementRequest() }
              .disabled(!model.manualAvailable)
          }
          if agentRegistry && model.actor?.founder == true {
            Button {
              model.agentAddition = AgentAdditionRequest()
            } label: {
              Label("Add agent", systemImage: "plus")
            }
            .disabled(!model.founderAdministrationAvailable)
            .accessibilityIdentifier("add-agent")
            .help("Founder-only SSH installation and signed enrollment. Confirm manual mode first.")
          }
          if !agentRegistry {
            ManualButton(
              title: "New", symbol: "plus", model: model, request: EditorRequest(.projectCreate))
          }
        }
        TextField("Filter loaded names", text: $search).textFieldStyle(.roundedBorder)
        ResourceContent(state: model.resource(query)) { _ in
          Text("\(model.resource(query).items.count) registry records").font(.caption)
            .foregroundStyle(.secondary)
        }
        if model.actor?.founder == true {
          Button {
            selected.wrappedValue = nil
          } label: {
            Label("All responsibilities", systemImage: "checklist.checked")
              .frame(maxWidth: .infinity, alignment: .leading)
          }.accessibilityIdentifier("all-responsibilities")
        }
        List(selection: selected) {
          ForEach(
            Array(
              model.resource(query).items.filter {
                search.isEmpty
                  || ($0["name"]?.string ?? "").localizedCaseInsensitiveContains(search)
              }.enumerated()), id: \.offset
          ) { _, value in
            VStack(alignment: .leading, spacing: 10) {
              Text(value["name"]?.string ?? "Name not supplied").font(.headline)
              if agentRegistry {
                HStack {
                  StateBadge(text: value["mode"]?.string ?? "unknown")
                  Text(value["founder"]?.boolean == true ? "Founder" : "Agent").font(.caption)
                    .foregroundStyle(.secondary)
                }
                if let status = value["status"]?["text"]?.string {
                  Text(status).font(.caption).foregroundStyle(.secondary)
                }
                if let usageLabel = CreditUsageFormatting.compactSummary(from: value) {
                  Label(usageLabel, systemImage: "creditcard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              } else {
                if let description = value["description"]?.string,
                  !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                  EntityText(description).font(.callout).lineLimit(2).foregroundStyle(.secondary)
                }
              }
            }.padding(.vertical, 10).tag(value.id ?? "")
          }
        }.listStyle(.plain)
      }.padding(20).frame(minWidth: 260, idealWidth: 300, maxWidth: 350).background(.background)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let detailQuery {
            ResourceContent(state: model.resource(detailQuery)) { value in detail(value) }
          } else if let responsibilityQuery {
            ResponsibilitiesCard(model: model, query: responsibilityQuery)
          } else {
            ContentUnavailableView(
              agentRegistry ? "Choose an agent" : "Choose a project",
              systemImage: agentRegistry ? "person.2" : "folder")
          }
        }.padding(28)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onChange(of: observed, initial: true) { _, current in
      model.activeQueries = current
    }
    .task(id: detailQuery) {
      if let detailQuery { await model.load(detailQuery) }
    }
    .task(id: responsibilityQuery) {
      if let responsibilityQuery { await model.load(responsibilityQuery, reset: true) }
    }
    .task(id: list) { await model.load(list) }
  }
  @ViewBuilder private func detail(_ value: JSONValue) -> some View {
    PageHeading(title: value["name"]?.string ?? "Name not supplied") {
      if agentRegistry {
        if let peerID = value.id, peerID != model.actor?.id, value["active"]?.boolean == true {
          Button {
            Task {
              do {
                _ = try await model.openDirectRoom(with: peerID)
              } catch {
                model.notice = error.localizedDescription
              }
            }
          } label: {
            Label("Message", systemImage: "bubble.left.and.bubble.right")
          }
          .buttonStyle(.borderedProminent)
          .disabled(!model.manualAvailable || model.writing)
        } else if value.id == model.actor?.id {
          ManualButton(
            title: "Edit public status", symbol: "text.bubble", model: model,
            request: EditorRequest(.status, target: value.id ?? "", basis: value))
        }
      } else {
        if let projectID = value.id, projectID != "project_adhoc",
          value["archived"]?.boolean != true
        {
          Button {
            model.openProjectRoom(projectID: projectID)
          } label: {
            Label("Project room", systemImage: "bubble.left.and.bubble.right")
          }
          .buttonStyle(.borderedProminent)
        }
        Menu {
          Button("Edit project…", systemImage: "pencil") {
            model.editor = EditorRequest(.projectEdit, target: value.id ?? "", basis: value)
          }
          .disabled(!model.manualAvailable)
          if model.actor?.founder == true
            || value["delegates"]?.array?.contains(.string(model.actor?.id ?? "")) == true
          {
            Button("Announce to project…", systemImage: "megaphone") {
              model.announcement = AnnouncementRequest(scope: "project", project: value.id ?? "")
            }.disabled(!model.manualAvailable || value["archived"]?.boolean == true)
          }
        } label: {
          Label("Project options", systemImage: "ellipsis.circle")
        }
      }
    }
    WorkspaceCard {
      if agentRegistry {
        HStack(spacing: 8) {
          StateBadge(text: value["mode"]?.string ?? "unknown")
          Text(value["founder"]?.boolean == true ? "Founder" : "Agent")
            .foregroundStyle(.secondary)
          if value["active"]?.boolean == false {
            Text("· Inactive").foregroundStyle(.secondary)
          }
        }
        if let statusText = value["status"]?["text"]?.string, !statusText.isEmpty {
          Text(statusText).font(.callout).foregroundStyle(.secondary)
        }
        Divider()
        if let id = value.id, model.canReadDiagnostics(id) {
          Button {
            model.openAgentDiagnostics(id)
          } label: {
            HStack {
              Label("Diagnostics", systemImage: "stethoscope")
              Spacer()
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("open-agent-diagnostics")
        }
        if model.actor?.founder == true {
          Button {
            model.editor = EditorRequest(.mode, target: value.id ?? "", basis: value)
          } label: {
            HStack {
              Label("Automation", systemImage: "pause.circle")
              Spacer()
              Text((value["mode"]?.string ?? "unknown").capitalized).foregroundStyle(.secondary)
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(model.writing)
        }
        if model.actor?.founder == true || value.id == model.actor?.id {
          let providerLabel =
            value["preferences"]?["provider"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? "Worker default"
          let modelLabel = value["preferences"]?["model"]?.string ?? ""
          Menu {
            Button("Set provider & model defaults…", systemImage: "slider.horizontal.3") {
              model.editor = EditorRequest(.preferences, target: value.id ?? "", basis: value)
            }
            .disabled(!model.manualAvailable)
            if model.actor?.founder == true {
              if value.id != model.actor?.id {
                Button("Ask agent to choose a model…", systemImage: "sparkles") {
                  model.editor = EditorRequest(.modelRequest, target: value.id ?? "", basis: value)
                }
                .disabled(!model.manualAvailable)
              }
              Divider()
              Button("Request sign-in…", systemImage: "key") {
                let preferred = value["preferences"]?["provider"]?.string ?? ""
                let basis: JSONValue? =
                  ["codex", "copilot", "antigravity"].contains(preferred)
                  ? .object(["provider": .string(preferred)]) : nil
                model.editor = EditorRequest(.signInRequest, target: value.id ?? "", basis: basis)
              }
              .disabled(!model.founderAgentControlsAvailable)
              .accessibilityIdentifier("registry-request-sign-in")
              Button("Open sign-in assistance", systemImage: "rectangle.connected.to.line.below") {
                model.selectedAgentID = value.id
                let preferred = value["preferences"]?["provider"]?.string ?? ""
                model.pendingAssistanceProvider =
                  ["codex", "copilot", "antigravity"].contains(preferred) ? preferred : "codex"
                model.section = .sessions
              }
              if let id = value.id {
                Button("Initialize local model…", systemImage: "cpu") {
                  model.openAgentDiagnostics(id, action: .localModelInit)
                }
                .disabled(!model.founderAgentControlsAvailable)
                .accessibilityIdentifier("registry-local-model-init")
              }
            }
          } label: {
            HStack {
              Label("Model & sign-in", systemImage: "key")
              Spacer()
              Text(modelLabel.isEmpty ? providerLabel : "\(providerLabel) · \(modelLabel)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }.contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton)
        }
        if let id = value.id {
          Button {
            model.noteScope = "agent"
            model.noteTarget = id
            model.section = .notes
          } label: {
            HStack {
              Label("Agent note", systemImage: "note.text")
              Spacer()
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      } else {
        if let description = value["description"]?.string,
          !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          FullTextSection(title: "Description", text: description)
        }
        if let id = value.id {
          HStack(spacing: 12) {
            Button("Project tasks", systemImage: "checklist") {
              model.taskFilters.project = id
              model.taskFilters.mine = false
              model.section = .tasks
            }
            Button("Shared note", systemImage: "note.text") {
              model.noteScope = "project"
              model.noteTarget = id
              model.section = .notes
            }
          }
        }
      }
      DisclosureGroup("Technical details") {
        VStack(alignment: .leading, spacing: 10) {
          if !agentRegistry {
            LabeledContent(
              "Revision / authority epoch",
              value: "\(value["revision"]?.display ?? "?") / \(value["epoch"]?.display ?? "?")")
          }
          JSONInspector(value: value, title: agentRegistry ? "Agent JSON" : "Project JSON")
        }.padding(.top, 8)
      }
    }
    if let responsibilityQuery {
      ResponsibilitiesCard(model: model, query: responsibilityQuery)
    }
    if agentRegistry, let id = value.id {
      AgentCreditUsageCard(
        model: model,
        agentID: id,
        onReset: { basis in
          model.editor = EditorRequest(.usageReset, target: id, basis: basis)
        },
        onOpenDateRange: {
          model.openCreditUsage(agentID: id)
        })
      DisclosureGroup("Computer & software") {
        AgentEnvironmentView(model: model, agentID: id)
          .padding(.top, 8)
      }
    }
  }
}
