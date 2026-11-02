import AppKit
import FoundationCore
import SwiftUI
import UniformTypeIdentifiers

public struct WorkspaceView: View {
  @Bindable private var model: AppModel
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme

  public init(model: AppModel) { self.model = model }

  public var body: some View {
    NavigationSplitView {
      sidebar
    } detail: {
      VStack(spacing: 0) {
        if model.preview { previewBanner }
        if let notice = model.notice {
          HStack(alignment: .top) {
            Text(notice).font(.callout).textSelection(.enabled)
            Spacer()
            Button {
              model.notice = nil
            } label: {
              Image(systemName: "xmark")
            }.buttonStyle(.plain).accessibilityLabel("Dismiss notification")
          }.padding(14).background(Color.foundationAccent.opacity(0.08))
        }
        if model.section == .help && !model.connected {
          OfflineHelpView(model: model)
        } else if model.connected && model.section != .connection {
          sectionContent
        } else {
          ConnectionView(model: model)
        }
      }.background(Color.workspaceCanvas)
        .navigationTitle(model.section?.title ?? "Foundation")
        .toolbar {
          ToolbarItem(placement: .navigation) {
            Button {
              model.goBack()
            } label: {
              Label("Back", systemImage: "chevron.left")
            }
            .disabled(!model.canGoBack).help("Back (Command-[)")
          }
          if model.connected {
            ToolbarItemGroup {
              if let mode = model.actor?.mode { StateBadge(text: mode) }
              Button {
                Task { await model.refreshCurrent() }
              } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
              }
              .keyboardShortcut("r").disabled(model.writing)
            }
          }
        }
    }
    .navigationSplitViewStyle(.balanced)
    .frame(minWidth: 1000, minHeight: 700)
    .tint(.foundationAccent)
    .sheet(item: $model.editor) { request in EditorView(model: model, request: request) }
    .sheet(item: $model.humanHelp) { help in MessageHelpSheet(model: model, help: help) }
    .sheet(item: $model.announcement) { request in AnnouncementView(model: model, request: request)
    }
    .task { if model.preview && !model.connected { await model.connect() } }
    .onChange(of: scenePhase, initial: true) { _, phase in model.setVisible(phase == .active) }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) {
      _ in model.setVisible(false)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) {
      _ in model.setVisible(true)
    }
  }

  private var sidebar: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        FoundationMark().frame(width: 38, height: 38)
        VStack(alignment: .leading, spacing: 4) {
          Text(model.actor?.name ?? "Foundation").font(.headline).foregroundStyle(sidebarForeground)
          Text(
            model.actor.map { $0.founder ? "Founder / this Mac" : "Agent / this Mac" }
              ?? "Local CLI workspace"
          )
          .font(.caption).foregroundStyle(sidebarSecondary)
        }
        Spacer()
      }.padding(20)
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          sidebarGroup(
            "Workspace",
            sections: [
              .overview, .inbox, .tasks, .projects, .agents, .notes, .files, .publications,
              .activity,
            ])
          sidebarGroup("This computer", sections: [.knowledge, .workspaces, .providers])
          sidebarGroup(
            "Inspect",
            sections: [.sessions]
              + (model.actor?.founder == true || !model.connected ? [.devices] : []) + [
                .diagnostics
              ])
          VStack(spacing: 4) {
            navigation(.help)
            navigation(.connection)
          }
        }.padding(.horizontal, 12).padding(.vertical, 8)
      }
      VStack(alignment: .leading, spacing: 8) {
        Label(
          model.connecting
            ? "Connecting..."
            : model.connected
              ? (model.preview ? "Preview only (no CLI)" : "Local CLI connected") : "Not connected",
          systemImage: model.connected ? "link.circle.fill" : "link.badge.plus"
        )
        .foregroundStyle(model.connected ? Color.foundationAccent : sidebarSecondary)
        if model.connected {
          Text(model.actor?.mode == "manual" ? "Manual mode" : "AI mode - viewing only")
        }
      }.font(.caption).foregroundStyle(sidebarSecondary).frame(
        maxWidth: .infinity, alignment: .leading
      ).padding(18)
    }.background(Color.workspaceCanvas)
      .navigationSplitViewColumnWidth(min: 200, ideal: 235, max: 285)
  }
  private func sidebarGroup(_ title: String, sections: [WorkspaceSection]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(sidebarSecondary)
        .padding(.horizontal, 10).padding(.bottom, 4)
      ForEach(sections) { navigation($0) }
    }
  }
  private func navigation(_ section: WorkspaceSection) -> some View {
    Button {
      model.section = section
    } label: {
      Label(section.title, systemImage: section.symbol)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(model.section == section ? Color.foundationAccent : sidebarForeground)
        .background(
          model.section == section ? Color.foundationAccent.opacity(0.10) : Color.clear,
          in: RoundedRectangle(cornerRadius: 8))
    }
    .buttonStyle(.plain)
    .accessibilityValue(model.section == section ? "Selected" : "")
  }
  private var sidebarForeground: Color { colorScheme == .dark ? .white : Color(white: 0.12) }
  private var sidebarSecondary: Color {
    colorScheme == .dark ? Color(white: 0.70) : Color(white: 0.42)
  }
  private var previewBanner: some View {
    Label(
      "PREVIEW - Fictional data. No CLI, identity, provider or Foundation service is contacted. Changes are simulated, never published.",
      systemImage: "paintpalette"
    )
    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
    .padding(14).background(.yellow.opacity(0.15))
  }
  @ViewBuilder private var sectionContent: some View {
    switch model.section ?? .overview {
    case .overview: OverviewView(model: model)
    case .tasks: TaskWorkspace(model: model)
    case .inbox: InboxWorkspace(model: model)
    case .notes: NotesWorkspace(model: model)
    case .files: SharedLibraryWorkspace(model: model, files: true)
    case .publications: SharedLibraryWorkspace(model: model, files: false)
    case .projects: RegistryWorkspace(model: model, kind: .projects)
    case .agents: RegistryWorkspace(model: model, kind: .agents)
    case .knowledge: KnowledgeWorkspace(model: model)
    case .sessions: AssistanceWorkspace(model: model)
    case .activity, .workspaces, .providers, .devices, .diagnostics, .help:
      InformationWorkspace(model: model, section: model.section ?? .help)
    case .connection: ConnectionView(model: model)
    }
  }
}

struct ConnectionView: View {
  @Bindable var model: AppModel
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        PageHeading(
          title: "Your local agent, made clear.",
          subtitle:
            "Select the installed agent-cli under this account. The app never creates or borrows an identity."
        ) {}
        WorkspaceCard {
          Label("Local executable and configuration", systemImage: "terminal").font(.headline)
          pathField("agent-cli", value: $model.settings.executable, json: false)
          pathField(
            "Configuration (empty uses the CLI default)", value: $model.settings.configuration,
            json: true)
          Text(
            "No login shell, remote CLI endpoint, installation, service registration or provider inference is started by connecting."
          )
          .font(.callout).foregroundStyle(.secondary)
          HStack {
            if model.connected {
              Button("Disconnect") { model.disconnect() }.disabled(model.writing)
              Text("Disconnect before changing this connection.").font(.caption).foregroundStyle(
                .secondary)
            } else {
              Button(model.connecting ? "Connecting..." : "Connect to local CLI") {
                Task { await model.connect() }
              }
              .buttonStyle(.borderedProminent).disabled(model.connecting)
            }
            if model.connecting { ProgressView().controlSize(.small) }
          }
        }
        if let error = model.connectionError { ErrorNotice(message: error) }
        if let version = model.version {
          WorkspaceCard { JSONInspector(value: version, title: "Actual CLI version and source") }
        }
        if model.connected {
          QueryInspector(
            model: model, query: ReadQuery(.identity), title: "Current public identity binding")
        }
        WorkspaceCard {
          Text("Viewing and manual input").font(.headline)
          Text(
            "AI mode is read-only in this app. Only Founder can pause/resume authoritative agent mode. In manual mode, current project authority, creator/recipient ownership, revisions and verification rules still apply."
          )
          Text(
            "Pause is not proof that native work stopped. This UI cannot add an atomic mode precondition to the existing server write contract."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
      }.padding(32).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
    }
  }
  private func pathField(_ label: String, value: Binding<String>, json: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      HStack {
        TextField(label, text: value).textFieldStyle(.roundedBorder)
        Button("Choose...") {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = false
          panel.canChooseFiles = true
          panel.allowsMultipleSelection = false
          if json { panel.allowedContentTypes = [.json] }
          if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = url.path }
        }
      }.disabled(model.connected || model.connecting || model.writing)
    }
  }
}
