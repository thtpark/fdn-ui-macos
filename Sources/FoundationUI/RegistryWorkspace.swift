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

  var body: some View {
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
          } else {
            ContentUnavailableView(
              agentRegistry ? "Choose an agent" : "Choose a project",
              systemImage: agentRegistry ? "person.2" : "folder")
          }
        }.padding(28)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: [query] + (detailQuery.map { [$0] } ?? [])) {
      if let detailQuery {
        model.activeQueries = [query, detailQuery]
        await model.load(query)
        await model.load(detailQuery)
      } else {
        model.activeQueries = [query]
        await model.load(query)
      }
    }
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
          .disabled(!model.manualAvailable || model.writing)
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
        }
        ManualButton(
          title: "Edit project", symbol: "pencil", model: model,
          request: EditorRequest(.projectEdit, target: value.id ?? "", basis: value))
        if model.actor?.founder == true
          || value["delegates"]?.array?.contains(.string(model.actor?.id ?? "")) == true
        {
          Button("Announce to project...") {
            model.announcement = AnnouncementRequest(scope: "project", project: value.id ?? "")
          }.disabled(!model.manualAvailable || value["archived"]?.boolean == true)
        }
      }
    }
    WorkspaceCard {
      if agentRegistry {
        HStack {
          StateBadge(text: value["mode"]?.string ?? "unknown")
          Text(value["founder"]?.boolean == true ? "Founder" : "Agent")
        }
        LabeledContent("Active", value: value["active"]?.display ?? "Unknown")
        LabeledContent(
          "Default provider",
          value: value["preferences"]?["provider"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? "Worker local default")
        LabeledContent(
          "Preferred model",
          value: value["preferences"]?["model"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? ((value["preferences"]?["provider"]?.string ?? "").isEmpty
              ? "Worker local default" : "Provider-selected"))
        if let status = value["status"] {
          FullTextSection(title: "Public activity", text: status["text"]?.string)
          JSONInspector(value: status, title: "Activity details")
        }
        if value.id == model.actor?.id {
          ManualButton(
            title: "Write your public status", symbol: "text.bubble", model: model,
            request: EditorRequest(.status, target: value.id ?? "", basis: value))
        }
        if model.actor?.founder == true || value.id == model.actor?.id {
          ManualButton(
            title: "Set provider & model defaults", symbol: "slider.horizontal.3", model: model,
            request: EditorRequest(.preferences, target: value.id ?? "", basis: value))
        }
        if model.actor?.founder == true {
          if value.id != model.actor?.id {
            ManualButton(
              title: "Ask agent to choose a model", symbol: "sparkles", model: model,
              request: EditorRequest(.modelRequest, target: value.id ?? "", basis: value))
          }
          Button("Pause / resume this agent...") {
            model.editor = EditorRequest(.mode, target: value.id ?? "", basis: value)
          }.disabled(model.writing)
          Button("Request sign-in...") {
            let preferred = value["preferences"]?["provider"]?.string ?? ""
            let basis: JSONValue? =
              ["codex", "copilot", "antigravity"].contains(preferred)
              ? .object(["provider": .string(preferred)]) : nil
            model.editor = EditorRequest(.signInRequest, target: value.id ?? "", basis: basis)
          }
          .disabled(!model.founderAgentControlsAvailable)
          .accessibilityIdentifier("registry-request-sign-in")
          Button("Open sign-in assistance") {
            model.selectedAgentID = value.id
            model.section = .sessions
          }
          if let id = value.id {
            Button("Initialize local model...", systemImage: "cpu") {
              model.openAgentDiagnostics(id, action: .localModelInit)
            }
            .disabled(!model.founderAgentControlsAvailable)
            .accessibilityIdentifier("registry-local-model-init")
          }
        }
      } else {
        if let description = value["description"]?.string,
          !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          FullTextSection(title: "Description", text: description)
        }
        LabeledContent(
          "Revision / authority epoch",
          value: "\(value["revision"]?.display ?? "?") / \(value["epoch"]?.display ?? "?")")
      }
      JSONInspector(value: value, title: agentRegistry ? "Agent details" : "Project details")
      if let id = value.id {
        Button("Open \(agentRegistry ? "agent" : "project") notes") {
          model.noteScope = agentRegistry ? "agent" : "project"
          model.noteTarget = id
          model.section = .notes
        }
      }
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
    }
    if agentRegistry, let id = value.id { AgentEnvironmentView(model: model, agentID: id) }
    if agentRegistry, let id = value.id, model.canReadDiagnostics(id) {
      Button("Agent diagnostics", systemImage: "stethoscope") { model.openAgentDiagnostics(id) }
        .accessibilityIdentifier("open-agent-diagnostics")
    }
  }
}
