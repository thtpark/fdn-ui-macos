import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI
import UniformTypeIdentifiers

public struct WorkspaceView: View {
  @Bindable private var model: AppModel
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme
  @State private var pendingReference: EntityReference?
  @State private var showingAccountMenu = false
  @State private var messageWorkspaceState = MessageWorkspaceState()

  public init(model: AppModel) { self.model = model }

  public var body: some View {
    NavigationSplitView {
      sidebar
    } detail: {
      VStack(spacing: 0) {
        if model.preview { previewBanner }
        if let notice = model.notice {
          HStack(alignment: .top) {
            EntityText(notice).font(.callout).textSelection(.enabled)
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
        } else if model.section == .diagnostics && !model.connected {
          ScrollView { AgentDiagnosticsBrowser(model: model) }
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
    .sheet(isPresented: $model.showingFoundationUpdates) {
      if let updates = model.updates, model.actor?.founder == true {
        FoundationUpdatesSheet(model: model, updates: updates)
      }
    }
    .sheet(item: $model.editor) { request in EditorView(model: model, request: request) }
    .sheet(item: $model.humanHelp) { help in MessageHelpSheet(model: model, help: help) }
    .onChange(of: model.sharingHelp, initial: true) { _, request in
      guard let request else { return }
      model.sharingHelp = nil
      SharingWindowPresenter.shared.present(
        model: model, target: request.target, mode: request.mode)
    }
    .sheet(item: $model.announcement) { request in AnnouncementView(model: model, request: request)
    }
    .sheet(item: $model.agentAddition) { request in
      AgentAdditionView(model: model, initialDraft: request.draft)
    }
    .task { if model.preview && !model.connected { await model.connect() } }
    .onAppear { model.setVisible(true) }
    .onChange(of: model.binding) { _, _ in
      messageWorkspaceState = MessageWorkspaceState()
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      model.sceneForeground = (phase == .active)
      if phase == .background {
        model.setVisible(false)
      } else {
        model.setVisible(true)
      }
    }
    .onOpenURL { url in
      guard let reference = EntityReference(url: url) else {
        model.notice = "This Foundation link is not a supported entity reference."
        return
      }
      if model.connected {
        model.openReference(reference)
      } else {
        pendingReference = reference
        model.section = .connection
        model.notice = "Connect to Foundation to open the linked record."
      }
    }
    .onChange(of: model.connected) { _, connected in
      if connected, let reference = pendingReference {
        pendingReference = nil
        model.openReference(reference)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) {
      _ in
      model.sceneForeground = false
      model.setVisible(false)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) {
      _ in
      model.setVisible(true)
      model.sceneForeground = (scenePhase == .active)
    }
    .entityLinks(model: model) { model.openReference($0) }
  }

  private var activeDestination: PrimaryDestination? {
    (model.section ?? .tasks).primaryDestination
  }

  private var sidebar: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        FoundationMark().frame(width: 28, height: 28)
        Text("Foundation").font(.headline).foregroundStyle(sidebarForeground)
        Spacer()
      }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)

      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(PrimaryDestination.allCases) { destination in
            primaryNavButton(destination)
          }
          if !model.unresolved.isEmpty {
            Divider().padding(.vertical, 8)
            Button {
              model.section = .diagnostics
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                Text("\(model.unresolved.count) unconfirmed")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.orange)
                Spacer()
              }
              .padding(.vertical, 8).padding(.horizontal, 10)
              .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar-unresolved-banner")
          }
        }.padding(.horizontal, 12).padding(.vertical, 4)
      }

      if let updates = model.updates, model.connected, model.actor?.founder == true {
        FoundationUpdatesShortcut(model: model, updates: updates)
          .padding(.horizontal, 12).padding(.bottom, 8)
      }
      Divider()

      Button {
        showingAccountMenu.toggle()
      } label: {
        HStack(spacing: 10) {
          Circle()
            .fill(Color.foundationAccent.opacity(0.16))
            .frame(width: 32, height: 32)
            .overlay {
              Text(actorInitials)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.foundationAccent)
            }
          VStack(alignment: .leading, spacing: 2) {
            Text(model.actor?.name ?? "Foundation")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(sidebarForeground)
              .lineLimit(1)
            ViewThatFits(in: .horizontal) {
              Text(accountStatusSubtitle).fixedSize()
              Text(model.connected ? (model.actor?.mode == "ai" ? "AI" : "Manual") : accountStatusSubtitle)
            }
            .font(.caption)
            .foregroundStyle(sidebarSecondary)
            .lineLimit(1)
            .help(accountStatusSubtitle)
          }
          Spacer(minLength: 4)
          Image(systemName: "chevron.up.chevron.down")
            .font(.caption2)
            .foregroundStyle(sidebarSecondary)
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(
          (model.section?.isAccountSection == true)
            ? Color.foundationAccent.opacity(0.10) : Color.clear,
          in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(10)
      .accessibilityLabel("Account and settings")
      .accessibilityIdentifier("sidebar-account-button")
      .popover(isPresented: $showingAccountMenu, arrowEdge: .trailing) {
        accountPopover
      }
    }.background(Color.workspaceCanvas)
      .navigationSplitViewColumnWidth(min: 165, ideal: 185, max: 255)
  }

  private var actorInitials: String {
    let name = model.actor?.name ?? "F"
    let parts = name.split(separator: " ")
    if parts.count >= 2, let first = parts.first?.first, let last = parts.last?.first {
      return "\(first)\(last)".uppercased()
    }
    return String(name.prefix(2)).uppercased()
  }

  private var accountStatusSubtitle: String {
    if model.connecting { return "Connecting…" }
    if !model.connected { return "Offline" }
    let role = model.actor?.founder == true ? "Founder" : "Agent"
    let mode = model.actor?.mode == "ai" ? "AI" : "Manual"
    return "\(role) · \(mode)"
  }

  private func primaryNavButton(_ destination: PrimaryDestination) -> some View {
    let selected = activeDestination == destination
    let unread = destination == .messages && model.connected ? model.totalUnreadMessages() : 0
    let live = destination == .sessions && model.connected && model.observingReady
      && model.resource(.init(.sessions)).items.contains {
        $0["state"]?.string == "active" && $0["purpose"]?.string != "sharing-input"
      }
    return Button {
      switch destination {
      case .tasks: model.section = .tasks
      case .messages: model.section = .messages
      case .agents: model.section = .agents
      case .sessions: model.section = .sessions
      case .library:
        if let sec = model.section, LibrarySection(workspaceSection: sec) != nil {
          break
        }
        model.section = .files
      }
    } label: {
      HStack(spacing: 10) {
        Label(destination.rawValue, systemImage: destination.symbol)
        Spacer(minLength: 4)
        if live {
          Circle().fill(.green).frame(width: 8, height: 8).help("Active session")
        }
        if unread > 0 {
          Text("\(unread)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(.white)
            .background(Color.foundationAccent, in: Capsule())
        }
      }
      .padding(.vertical, 8).padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(selected ? Color.foundationAccent : sidebarForeground)
      .background(
        selected ? Color.foundationAccent.opacity(0.12) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(
      [selected ? "Selected" : nil, live ? "Active session" : nil].compactMap { $0 }
        .joined(separator: ", "))
    .accessibilityIdentifier("sidebar-\(destination.rawValue.lowercased())")
  }

  private var accountPopover: some View {
    VStack(alignment: .leading, spacing: 6) {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.actor?.name ?? "Foundation").font(.headline)
        Text(accountStatusSubtitle).font(.caption).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
      Divider()
      accountRow("Connection & mode", symbol: "link", section: .connection)
      if model.actor?.founder == true && model.connected {
        accountRow("Credit usage", symbol: "creditcard", section: .usage)
      }
      Divider()
      Text("DEVICES & ACCESS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.top, 2)
      if model.actor?.founder == true || !model.connected {
        accountRow("Founder devices", symbol: "laptopcomputer.and.iphone", section: .devices)
      }
      Divider()
      Text("THIS MAC").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.top, 2)
      accountRow("Providers & preferences", symbol: "slider.horizontal.3", section: .providers)
      accountRow("Workspaces & inventory", symbol: "desktopcomputer", section: .workspaces)
      accountRow(
        "Diagnostics & maintenance", symbol: "stethoscope", section: .diagnostics,
        badge: model.unresolved.isEmpty ? nil : "\(model.unresolved.count)")
      Divider()
      accountRow("Help & offline guide", symbol: "questionmark.circle", section: .help)
    }
    .padding(10)
    .frame(width: 265)
  }

  private func accountRow(
    _ title: String, symbol: String, section: WorkspaceSection, badge: String? = nil
  ) -> some View {
    let selected = model.section == section
    return Button {
      showingAccountMenu = false
      model.section = section
    } label: {
      HStack(spacing: 8) {
        Image(systemName: symbol)
          .frame(width: 18)
          .foregroundStyle(selected ? Color.foundationAccent : .secondary)
        Text(title)
          .font(.subheadline)
          .foregroundStyle(selected ? Color.foundationAccent : .primary)
        Spacer()
        if let badge {
          Text(badge)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(.orange)
            .background(.orange.opacity(0.14), in: Capsule())
        }
      }
      .padding(.vertical, 6).padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        selected ? Color.foundationAccent.opacity(0.10) : Color.clear,
        in: RoundedRectangle(cornerRadius: 6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("account-\(section.rawValue)")
  }
  private var sidebarForeground: Color { colorScheme == .dark ? .white : Color(white: 0.12) }
  private var sidebarSecondary: Color {
    colorScheme == .dark ? Color(white: 0.70) : Color(white: 0.42)
  }
  private var previewBanner: some View {
    Label(
      "Preview - Fictional data. Changes are not published.",
      systemImage: "eye"
    )
    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    .padding(10).background(.yellow.opacity(0.15)).accessibilityIdentifier("preview-banner")
  }
  @ViewBuilder private var sectionContent: some View {
    switch model.section ?? .tasks {
    case .overview, .tasks: TaskWorkspace(model: model)
    case .chat, .messages:
      MessagesWorkspace(
        model: model, showingAssistantInitially: model.section == .chat, state: messageWorkspaceState)
    case .notes, .files, .publications, .activity, .knowledge: LibraryWorkspace(model: model)
    case .reference:
      if let reference = model.selectedReference {
        EntityRecordContent(model: model, reference: reference)
          .id(reference)
          .task(id: reference) {
            model.activeQueries = [reference.query]
            await model.load(reference.query)
          }
      }
    case .projects: RegistryWorkspace(model: model, kind: .projects)
    case .agents: RegistryWorkspace(model: model, kind: .agents)
    case .usage: CreditUsageWorkspace(model: model)
    case .sessions: AssistanceWorkspace(model: model)
    case .workspaces, .providers, .devices, .diagnostics, .help:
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
        PageHeading(title: "Connection") {}
        WorkspaceCard {
          Text("Local CLI").font(.headline)
          pathField("agent-cli", value: $model.settings.executable, json: false)
          pathField(
            "Configuration (empty uses the CLI default)", value: $model.settings.configuration,
            json: true)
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
        DisclosureGroup("About automation mode") {
          Text(
            "Publishing requires manual mode. Only Founder can pause or resume automation; pausing does not confirm that running work has stopped."
          ).font(.callout).foregroundStyle(.secondary).padding(.top, 8)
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
