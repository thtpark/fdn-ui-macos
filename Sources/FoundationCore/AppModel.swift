import Foundation
import Observation

public enum WorkspaceSection: String, CaseIterable, Identifiable {
  case overview, chat, messages, tasks, projects, agents, usage, notes, activity, knowledge,
    workspaces,
    providers,
    sessions, devices, diagnostics, help, connection
  case files, publications
  case reference
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .overview: "Overview"
    case .chat: "Chat"
    case .messages: "Messages"
    case .tasks: "Tasks"
    case .projects: "Projects"
    case .agents: "Agents"
    case .usage: "Credit usage"
    case .notes: "Notes"
    case .files: "Files"
    case .publications: "Diaries, skills & ideas"
    case .reference: "Linked record"
    case .activity: "Activity & mentions"
    case .knowledge: "Local knowledge"
    case .workspaces: "Workspaces & inventory"
    case .providers: "Providers & preferences"
    case .sessions: "Sessions & assistance"
    case .devices: "Founder devices"
    case .diagnostics: "Diagnostics & maintenance"
    case .help: "Help"
    case .connection: "Connection"
    }
  }
  public var symbol: String {
    switch self {
    case .overview: "square.grid.2x2"
    case .chat: "sparkles"
    case .messages: "bubble.left.and.bubble.right"
    case .tasks: "checklist"
    case .projects: "folder"
    case .agents: "person.2"
    case .usage: "creditcard"
    case .notes: "note.text"
    case .files: "folder.badge.person.crop"
    case .publications: "square.and.pencil"
    case .reference: "link"
    case .activity: "at"
    case .knowledge: "books.vertical"
    case .workspaces: "desktopcomputer"
    case .providers: "slider.horizontal.3"
    case .sessions: "rectangle.connected.to.line.below"
    case .devices: "laptopcomputer.and.iphone"
    case .diagnostics: "stethoscope"
    case .help: "questionmark.circle"
    case .connection: "link"
    }
  }
}

public enum AppNotice: Equatable, Sendable {
  case success(String)
  case warning(String)
  case error(String)

  public var message: String {
    switch self {
    case .success(let message), .warning(let message), .error(let message): message
    }
  }
}

@MainActor @Observable
public final class AppModel {
  public var section: WorkspaceSection? = .overview {
    didSet {
      if oldValue != section { activeQueries = [] }
      navigationChanged()
    }
  }
  public var settings: ConnectionSettings
  public private(set) var connected = false
  #if os(macOS)
    public private(set) var updates: FoundationUpdates?
    public var showingFoundationUpdates = false
    @ObservationIgnored var updatesFactory:
      ((ConnectionSettings, IdentityBinding, Bool) -> FoundationUpdates)?
    public var mayUpdateFoundation: Bool {
      guard let updates else { return false }
      return founderAdministrationAvailable && !preview && !chatBusy && updates.canStart
        && updates.binding == binding && settings == connectedSettings
        && settings == updates.settings
    }

    public func updateFoundation() async {
      guard mayUpdateFoundation, let updates, let approved = updates.snapshot,
        let original = binding, let client
      else { return }
      writing = true
      defer { writing = false }
      do {
        await receiptTask?.value
        guard await flushDrafts() else { return }
        let fresh = try await revalidate(client: client, original: original)
        guard fresh.founder, fresh.mode == "manual", self.updates === updates,
          settings == connectedSettings, !chatBusy
        else {
          throw CLIFailure.invalid("Reconnect as the manual Founder before updating.")
        }
        await updates.install(approved)
        if updates.upToDate || (updates.isSecondaryFounderDevice && updates.remoteUpToDate) {
          await load(ReadQuery(.version), fresh: true)
          await load(ReadQuery(.status), fresh: true)
        }
      } catch {
        updates.authorizationFailed()
      }
    }
  #endif
  public private(set) var connecting = false
  public private(set) var actor: AgentSnapshot? {
    didSet { invalidateStaleSessionRecoveryConfirmations() }
  }
  public private(set) var binding: IdentityBinding?
  public private(set) var version: JSONValue?
  public private(set) var availableCommands: Set<String> = []
  public private(set) var modeObservedAt: Date?
  public private(set) var proposals: [Proposal] = [] {
    didSet { invalidateStaleSessionRecoveryConfirmations() }
  }
  public private(set) var transferJournals: [FileTransferJournal] = []
  public private(set) var writing = false {
    didSet {
      if !writing && (!pendingReadIDs.isEmpty || !pendingRoomReadIDs.isEmpty) {
        startReceiptDrain()
      }
      if oldValue != writing {
        onBackgroundWorkChanged?(hasActiveBackgroundWork)
      }
    }
  }
  public private(set) var feedback: AppNotice?
  public var notice: String? {
    get { feedback?.message }
    set { feedback = newValue.map { .error($0) } }
  }
  public func showSuccess(_ message: String) {
    feedback = .success(message)
  }
  public var pendingAssistanceProvider: String?
  public var connectionError: String?
  public var watchError: String?
  public var editor: EditorRequest?
  public var announcement: AnnouncementRequest?
  public var agentAddition: AgentAdditionRequest?
  public var humanHelp: HumanHelp?
  public var sharingHelp: SharingPresentation?
  public let preview: Bool
  public let privateStore: PrivateStore
  public var selectedChatID: String? { didSet { navigationChanged() } }
  public private(set) var chats: [ChatConversation] = []
  public private(set) var chatProviders: [ChatProviderOption] = []
  public private(set) var localProviders: [ChatProviderOption] = []
  public private(set) var loadingLocalProviders = false
  public var selectedChatProvider = "copilot"
  public var selectedChatModel = ""
  @ObservationIgnored private var userPinnedChatProvider = false
  @ObservationIgnored private var userPinnedChatModel = false
  public private(set) var chatBusy = false {
    didSet {
      if oldValue != chatBusy {
        onBackgroundWorkChanged?(hasActiveBackgroundWork)
      }
    }
  }
  public var sceneForeground = true {
    didSet {
      if !sceneForeground {
        pendingReadIDs.removeAll()
        pendingRoomReadIDs.removeAll()
      }
    }
  }
  @ObservationIgnored public var onBackgroundWorkChanged: (@MainActor (Bool) -> Void)?
  public var hasActiveBackgroundWork: Bool { chatBusy || writing || receiptTask != nil }
  public private(set) var chatLoadingProviders = false
  public var chatError: String?
  public private(set) var pendingChatConfirmation: ChatPendingConfirmation?
  public var onChatNavigate: (@MainActor (WorkspaceSection) -> Void)?
  public var selectedTaskID: String? { didSet { navigationChanged() } }
  public var selectedRoomID: String? { didSet { navigationChanged() } }
  public var selectedMessageID: String? { didSet { navigationChanged() } }
  public var selectedAgentID: String? { didSet { navigationChanged() } }
  public var selectedProjectID: String? { didSet { navigationChanged() } }
  public var selectedFileID: String? { didSet { navigationChanged() } }
  public var pendingChatDraftInsertion: String?
  public var selectedReference: EntityReference? { didSet { navigationChanged() } }
  public var selectedDiagnosticsAgentID: String? { didSet { navigationChanged() } }
  public var selectedUsageAgentID = "" { didSet { navigationChanged() } }
  public var pendingAgentControl: Mutation.Kind?
  public private(set) var openSessionRecoveryConfirmations: [String: SessionRecoveryConfirmation] =
    [:]
  public private(set) var diagnosticCache: AgentDiagnosticsCache?
  public private(set) var diagnosticProposals: [Proposal] = []
  public private(set) var diagnosticCacheFailure: String?
  public var noteScope = "company" { didSet { navigationChanged() } }
  public var noteTarget = "" { didSet { navigationChanged() } }
  public var taskFilters = TaskFilters() { didSet { navigationChanged() } }
  public var taskTab = "Overview" { didSet { navigationChanged() } }
  public var roomFilter = "all" { didSet { navigationChanged() } }
  public var activeQueries: [ReadQuery] = [] { didSet { resubscribe() } }
  public private(set) var observingReady = false

  @ObservationIgnored private var client: (any AgentCLI)?
  @ObservationIgnored private let suppliedClient: (any AgentCLI)?
  @ObservationIgnored private var resources: [ReadQuery: ResourceState] = [:]
  @ObservationIgnored private var reads: [UUID: Task<CLIResponse, any Error>] = [:]
  @ObservationIgnored private var watchTask: Task<Void, Never>?
  @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
  @ObservationIgnored private var closingClient: Task<Void, Never>?
  @ObservationIgnored private var session = UUID()
  @ObservationIgnored private var visible = false
  @ObservationIgnored private var additionalQueries: [ReadQuery: Int] = [:]
  @ObservationIgnored private var writeTask: Task<CLIResponse, any Error>?
  @ObservationIgnored private var sharingTasks: [String: Task<CLIResponse, any Error>] = [:]
  @ObservationIgnored private var writeOwner: UUID?
  @ObservationIgnored private var transferTask: Task<JSONValue, any Error>?
  @ObservationIgnored private var connectedSettings: ConnectionSettings?
  @ObservationIgnored private var draftFlusher: (@MainActor () async throws -> Void)?
  @ObservationIgnored private var editorCancellation: (@MainActor () -> Void)?
  @ObservationIgnored private var navigationTask: Task<Void, Never>?
  @ObservationIgnored private var restoringRoute = false
  @ObservationIgnored private var scrollPositions: [String: CGPoint] = [:]
  @ObservationIgnored private var pendingReadIDs = Set<String>()
  @ObservationIgnored private var attemptedReadIDs = Set<String>()
  // Receipts have their own serial queue. They still use the same durable dispatch,
  // revalidation and CLI writer permit as user actions, without disabling the UI.
  @ObservationIgnored private var receiptTask: Task<Void, Never>?
  @ObservationIgnored private var activeReceipt: Mutation?
  @ObservationIgnored private var invalidations = Set<ReadQuery>()
  @ObservationIgnored private var invalidationTask: Task<Void, Never>?
  @ObservationIgnored private var pendingRoomReadIDs = Set<String>()
  @ObservationIgnored private var attemptedRoomReadIDs = Set<String>()
  @ObservationIgnored private var diagnosticsIdentity: IdentityBinding?
  @ObservationIgnored private var operationObservedAt: [String: ContinuousClock.Instant] = [:]
  @ObservationIgnored private var inFlightRecoveryConfirmations: [String: UUID] = [:]
  @ObservationIgnored private var cancelledRecoveryTokens: Set<UUID> = []
  @ObservationIgnored private let chatModelClient: any ChatModelClient
  @ObservationIgnored private let shellExecutor: any ChatShellExecuting
  @ObservationIgnored private var chatTask: Task<Void, Never>?
  @ObservationIgnored private var chatConfirmationContinuation: CheckedContinuation<Bool, Never>?
  @ObservationIgnored private var chatCommentBasis: JSONValue?
  private var previousRoutes: [WorkspaceRoute] = []
  private var currentRoute: WorkspaceRoute?

  public init(
    preview: Bool = false, settings: ConnectionSettings? = nil, privateStore: PrivateStore? = nil,
    client: (any AgentCLI)? = nil, chatModelClient: (any ChatModelClient)? = nil,
    shellExecutor: (any ChatShellExecuting)? = nil
  ) {
    self.preview = preview
    #if os(iOS)
      let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    #else
      let home = FileManager.default.homeDirectoryForCurrentUser
    #endif
    self.settings =
      settings
      ?? ConnectionSettings(
        executable: UserDefaults.standard.string(forKey: "cliExecutable")
          ?? home.appendingPathComponent(".foundation/bin/agent-cli").path,
        configuration: UserDefaults.standard.string(forKey: "cliConfiguration")
          ?? home.appendingPathComponent(".foundation/config/agent.json").path)
    self.privateStore =
      privateStore
      ?? PrivateStore(
        root: preview
          ? FileManager.default.temporaryDirectory.appendingPathComponent(
            "FoundationDesktopPreview-\(UUID().uuidString)")
          : PrivateStore.defaultRoot)
    suppliedClient = client
    if let chatModelClient {
      self.chatModelClient = chatModelClient
    } else if preview {
      self.chatModelClient = PreviewChatModelClient()
    } else {
      #if os(macOS)
        self.chatModelClient = NativeChatModelClient()
      #else
        self.chatModelClient = UnsupportedPlatformChatModelClient()
      #endif
    }
    if let shellExecutor {
      self.shellExecutor = shellExecutor
    } else if preview {
      #if os(macOS)
        self.shellExecutor = PreviewChatShellExecutor()
      #else
        self.shellExecutor = UnsupportedChatShellExecutor()
      #endif
    } else {
      #if os(macOS)
        self.shellExecutor = LocalShellRunner()
      #else
        self.shellExecutor = UnsupportedChatShellExecutor()
      #endif
    }
    currentRoute = route()
  }

  public var manualAvailable: Bool {
    messageReadAvailable && actor?.mode == "manual"
  }
  public var messageReadAvailable: Bool {
    connected && actor?.active == true && observingReady && !writing
  }
  public var founderAdministrationAvailable: Bool {
    manualAvailable && actor?.founder == true
  }
  public var announcementAuthorityAvailable: Bool {
    connected && actor?.active == true
      && (actor?.founder == true
        || projects.contains {
          $0["archived"]?.boolean != true
            && $0["delegates"]?.array?.contains(.string(actor?.id ?? "")) == true
        })
  }
  public var unresolved: [Proposal] {
    proposals.filter { [.prepared, .sending, .uncertain].contains($0.state) }
  }
  public var agents: [JSONValue] { resource(ReadQuery(.agents)).items }
  public var messageRecipients: [JSONValue] {
    agents.filter {
      $0.id != actor?.id && $0["active"]?.boolean == true && $0["banned"]?.boolean != true
    }
  }
  public var projects: [JSONValue] { resource(ReadQuery(.projects)).items }

  public func resource(_ query: ReadQuery) -> ResourceState {
    if let value = resources[query] { return value }
    let value = ResourceState()
    resources[query] = value
    return value
  }
  public func name(for id: String?) -> String {
    guard let id, !id.isEmpty else { return "Unassigned" }
    return agents.first { $0.id == id }?["name"]?.string ?? projects.first { $0.id == id }?["name"]?
      .string ?? id
  }

  public func agentNamed(_ name: String) -> EntityReference? {
    let matches = agents.filter {
      $0["name"]?.string?.caseInsensitiveCompare(name) == .orderedSame
    }
    guard matches.count == 1, let id = matches.first?.id else { return nil }
    return EntityReference(id: id)
  }

  public func referenceRecord(_ reference: EntityReference) -> JSONValue? {
    let state = resource(reference.query)
    if reference.kind == .responsibility {
      guard state.failure == nil else {
        return authorizedResponsibility(reference.record(in: state.value))
      }
      if let record = authorizedResponsibility(reference.record(in: state.value)) {
        return record
      }
      return resources.values.sorted {
        ($0.capturedAt ?? .distantPast) > ($1.capturedAt ?? .distantPast)
      }.lazy.compactMap { cached in
        self.authorizedResponsibility(
          reference.record(in: cached.value)
            ?? cached.items.first(where: { $0.id == reference.id }).flatMap(reference.record(in:)))
      }.first
    }
    if let record = reference.record(in: state.value) { return record }
    return resources.values.sorted {
      ($0.capturedAt ?? .distantPast) > ($1.capturedAt ?? .distantPast)
    }.lazy.compactMap { state in
      reference.record(in: state.value) ?? state.items.first { $0.id == reference.id }
    }.first
  }

  private func authorizedResponsibility(_ record: JSONValue?) -> JSONValue? {
    guard let record else { return nil }
    if let actor, !actor.founder, record["owner_id"]?.string != actor.id {
      return nil
    }
    return record
  }

  public func referenceTitle(_ reference: EntityReference) throws -> String {
    if resource(reference.query).failure != nil { return reference.kind.title + " unavailable" }
    guard let record = referenceRecord(reference) else {
      if resource(reference.query).value != nil { return reference.kind.title + " unavailable" }
      if !connected { return reference.kind.title + " (connect to view)" }
      return "Loading " + reference.kind.title.lowercased() + "..."
    }
    if reference.kind == .note, let target = record["target_id"]?.string,
      let entity = EntityReference(id: target), let name = referenceRecord(entity)?["name"]?.string
    {
      return name + " notes"
    }
    return try reference.title(for: record)
  }

  public func loadReferences(_ references: [EntityReference]) async {
    var attempted = Set<ReadQuery>()
    for reference in references {
      guard !Task.isCancelled, connected else { return }
      let state = resource(reference.query)
      if referenceRecord(reference) == nil && state.value == nil && state.failure == nil,
        attempted.insert(reference.query).inserted
      {
        await load(reference.query)
      }
    }
  }

  public func openReference(_ reference: EntityReference) {
    captureRoute()
    switch reference.kind {
    case .task:
      selectedTaskID = reference.id
      taskTab = "Overview"
      section = .tasks
    case .agent:
      selectedAgentID = reference.id
      section = .agents
    case .project:
      selectedProjectID = reference.id
      section = .projects
    case .note:
      noteScope = reference.query.scope
      noteTarget = reference.query.id
      section = .notes
    case .room:
      selectedRoomID = reference.id
      section = .messages
    case .file:
      selectedFileID = reference.id
      section = .files
    case .roomMessage:
      selectedMessageID = reference.id
      if let cached = resource(ReadQuery(.roomMessage, id: reference.id)).value,
        let roomID = cached["room_id"]?.string
      {
        selectedRoomID = roomID
        section = .messages
      } else {
        selectedReference = reference
        section = .reference
      }
    default:
      selectedReference = reference
      section = .reference
    }
  }

  public func connect() async {
    guard !connecting, !writing else { return }
    disconnect()
    connecting = true
    connectionError = nil
    let attempt = session
    await waitForDisconnect()
    guard session == attempt else { return }
    do {
      let transport = try makeClient()
      client = transport
      if !preview { try settings.validate() }
      let versionResponse = try await request(ReadQuery(.version), transport: transport)
      guard versionResponse.data["api_version"]?.integer == 2,
        versionResponse.data["schema_version"]?.integer == 2
      else {
        throw CLIFailure.protocolError("This app requires agent-cli application/API schema 2.")
      }
      let help = try await request(ReadQuery(.help), transport: transport)
      let commands = help.data["commands"]?.array?.compactMap(\.string) ?? []
      guard
        [
          "status", "agent identity", "task list", "room list", "room messages", "room send",
          "note show", "observe",
          "discussion show",
          "file list", "file begin", "file downloaded", "publication list",
        ].allSatisfy(
          commands.contains)
      else {
        throw CLIFailure.protocolError(
          "The selected program does not advertise the required agent-cli commands.")
      }
      let identity = try await request(ReadQuery(.identity), transport: transport)
      let status = try await request(ReadQuery(.status), transport: transport)
      let newBinding = try IdentityBinding(identity.data)
      guard let rawAgent = status.data["agent"] else {
        throw CLIFailure.protocolError("Status has no authoritative agent.")
      }
      let newActor = try AgentSnapshot(rawAgent)
      guard newActor.id == newBinding.agentID, newActor.active else {
        throw CLIFailure(
          code: "permission-denied",
          message: "The active CLI identity/agent binding does not match.")
      }
      let saved = try await privateStore.proposals(binding: newBinding)
      guard session == attempt else { return }
      try? await privateStore.bindHistory(settings: settings, binding: newBinding)
      guard session == attempt else { return }
      binding = newBinding
      diagnosticsIdentity = newBinding
      actor = newActor
      if diagnosticCache?.binding != newBinding { diagnosticCache = nil }
      diagnosticProposals = []
      version = versionResponse.data
      connectedSettings = settings
      modeObservedAt = Date()
      proposals = saved
      transferJournals = try await privateStore.transfers(binding: newBinding)
      if newActor.founder {
        chats = (try? await privateStore.chats(binding: newBinding, settings: settings)) ?? []
        if selectedChatID == nil { selectedChatID = chats.first?.id }
        if let activeChat = chats.first(where: { $0.id == selectedChatID }),
          [
            "copilot", "codex", "antigravity", "local", "openai", "anthropic", "gemini",
            "openai-compatible",
          ].contains(activeChat.provider)
        {
          selectedChatProvider = activeChat.provider
          selectedChatModel = activeChat.model
          userPinnedChatProvider = true
          userPinnedChatModel = activeChat.userPinnedModel
        } else if let preferred = newActor.raw["preferences"]?["provider"]?.string,
          ["copilot", "codex", "antigravity", "local"].contains(preferred)
        {
          selectedChatProvider = preferred
          let rawPreferredModel = newActor.raw["preferences"]?["model"]?.string ?? ""
          selectedChatModel = ChatConversation.preferredInteractiveModel(from: rawPreferredModel)
          userPinnedChatModel = false
        }
      } else {
        chats = []
        selectedChatID = nil
      }
      connected = true
      availableCommands = Set(commands)
      #if os(macOS)
        if newActor.founder && (suppliedClient == nil || preview || updatesFactory != nil) {
          updates =
            updatesFactory?(settings, newBinding, preview)
            ?? FoundationUpdates(settings: settings, binding: newBinding, preview: preview)
          updates?.resumeObservation()
        }
      #endif
      observingReady = true
      currentRoute = route()
      connecting = false
      if newActor.founder && !preview && chatProviders.isEmpty {
        Task { [weak self] in
          await self?.refreshChatProviders()
        }
      }
      setResource(ReadQuery(.identity), response: identity)
      setResource(ReadQuery(.status), response: status)
      await loadDiagnosticCache()
      if let local = status.data["local"] {
        setResource(
          ReadQuery(.work), response: CLIResponse(data: local, operationID: nil, warnings: []))
      }
      if !preview {
        #if os(macOS)
          UserDefaults.standard.set(settings.executable, forKey: "cliExecutable")
          UserDefaults.standard.set(settings.configuration, forKey: "cliConfiguration")
        #endif
      }
      await load(ReadQuery(.agents))
      await load(ReadQuery(.projects))
      await refreshOverview()
      restartActivity()
    } catch {
      guard session == attempt else { return }
      connecting = false
      connected = false
      availableCommands = []
      modeObservedAt = nil
      connectionError = error.localizedDescription
    }
  }

  public func disconnect() {
    guard !writing else { return }
    #if os(macOS)
      updates?.detach()
      updates = nil
      showingFoundationUpdates = false
    #endif
    restoringRoute = true
    session = UUID()
    let draining = receiptTask
    draining?.cancel()
    receiptTask = nil
    activeReceipt = nil
    invalidationTask?.cancel()
    invalidationTask = nil
    invalidations.removeAll()
    pendingReadIDs.removeAll()
    attemptedReadIDs.removeAll()
    for task in reads.values { task.cancel() }
    reads.removeAll()
    watchTask?.cancel()
    subscriptionTask?.cancel()
    resolveChatConfirmation(approved: false)
    chatTask?.cancel()
    watchTask = nil
    subscriptionTask = nil
    chatTask = nil
    chatBusy = false
    let pendingSharing = Array(sharingTasks.values)
    for task in pendingSharing { task.cancel() }
    if let previous = client {
      let preceding = closingClient
      closingClient = Task {
        await preceding?.value
        await draining?.value
        for task in pendingSharing { _ = await task.result }
        await previous.close()
      }
    }
    openSessionRecoveryConfirmations.removeAll()
    connected = false
    connecting = false
    actor = nil
    binding = nil
    client = nil
    connectedSettings = nil
    availableCommands = []
    sharingHelp = nil
    agentAddition = nil
    chats = []
    chatProviders = []
    userPinnedChatProvider = false
    chatError = nil
    selectedChatID = nil
    resources.removeAll()
    operationObservedAt.removeAll()
    proposals.removeAll()
    modeObservedAt = nil
    observingReady = false
    additionalQueries.removeAll()
    selectedTaskID = nil
    selectedRoomID = nil
    selectedMessageID = nil
    pendingRoomReadIDs.removeAll()
    attemptedRoomReadIDs.removeAll()
    selectedAgentID = nil
    selectedProjectID = nil
    selectedFileID = nil
    pendingChatDraftInsertion = nil
    selectedReference = nil
    selectedUsageAgentID = ""
    watchError = nil
    previousRoutes.removeAll()
    currentRoute = nil
    navigationTask?.cancel()
    currentRoute = route()
    restoringRoute = false
  }

  private func request(_ query: ReadQuery, transport: any AgentCLI) async throws -> CLIResponse {
    if [.responsibilities, .responsibility].contains(query.kind),
      !availableCommands.contains("responsibility list")
        || !availableCommands.contains("responsibility show")
    {
      throw CLIFailure(
        code: "prerequisite",
        message: "Update the local agent-cli and reconnect to view responsibilities.")
    }
    let id = UUID()
    let task = Task { try await transport.query(query) }
    reads[id] = task
    defer { reads.removeValue(forKey: id) }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Visible views share an in-flight read. A refresh requested *after* a
  /// mutation must observe a later snapshot, so it queues one follow-up read.
  public func load(
    _ query: ReadQuery, more: Bool = false, reset: Bool = false, fresh: Bool = false
  ) async {
    guard connected, let client, !Task.isCancelled else { return }
    let state = resource(query)
    let attempt = session
    let task: Task<Void, Never>
    if let running = state.readTask {
      if !more && (fresh || reset || state.readingMore) {
        state.pendingReload = true
        state.pendingReset = state.pendingReset || reset
      }
      task = running
    } else {
      guard !more || state.nextCursor != nil else { return }
      state.loading = true
      state.readingMore = more
      state.readWaiters.removeAll(keepingCapacity: true)
      state.pendingReload = false
      state.pendingReset = false
      task = Task {
        guard session == attempt, !Task.isCancelled else { return }
        await loadPage(query, more: more, reset: reset, client: client, attempt: attempt)
        while session == attempt && !Task.isCancelled && state.pendingReload {
          let resetNext = state.pendingReset
          state.pendingReload = false
          state.pendingReset = false
          state.readingMore = false
          state.loading = true
          await loadPage(query, more: false, reset: resetNext, client: client, attempt: attempt)
        }
        guard !Task.isCancelled else { return }
        state.readTask = nil
        state.readingMore = false
        state.loading = false
      }
      state.readTask = task
    }

    let waiter = UUID()
    state.readWaiters.insert(waiter)
    defer { state.readWaiters.remove(waiter) }
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      // Leaving one view must not cancel a read needed by another view.
      Task { @MainActor in
        state.readWaiters.remove(waiter)
        guard state.readWaiters.isEmpty, state.readTask == task else { return }
        task.cancel()
        state.readTask = nil
        state.loading = false
      }
    }
  }

  private func loadPage(
    _ query: ReadQuery, more: Bool, reset: Bool, client: any AgentCLI, attempt: UUID
  ) async {
    let state = resource(query)
    var actual = query
    if more {
      guard let cursor = state.nextCursor else {
        state.loading = false
        return
      }
      actual.cursor = cursor
    }
    do {
      let response = try await request(actual, transport: client)
      guard session == attempt, !Task.isCancelled else { return }
      let value = response.data
      if [
        .diagnostics, .operation, .responsibility, .responsibilities, .modelOptions, .environment,
        .taskRecurrence,
      ].contains(query.kind) {
        try actual.validate(value)
      }
      if query.isPaged {
        if reset { state.resetPages() }
        state.installPage(
          actual, value: value,
          preservePosition: [.messageHistory, .threadPage, .roomMessages].contains(query.kind))
        state.failure = nil
        state.loading = false
        state.capturedAt = Date()
        state.warnings = response.warnings
        propagateCollectionItems(kind: query.kind, items: state.items)
        resubscribe()
      } else {
        setResource(query, response: response)
      }
      if query.kind == .diagnostics {
        try await persistDiagnostics(AgentDiagnosticsRecord(value, agentID: query.id))
      } else if query.kind == .operation {
        try await persistDiagnostics(operation: value)
      }
      if query.kind == .status, let raw = value["agent"] {
        let updated = try AgentSnapshot(raw)
        guard updated.id == binding?.agentID, updated.active else {
          throw CLIFailure(
            code: "permission-denied", message: "The connected actor is no longer active.")
        }
        actor = updated
        modeObservedAt = Date()
        connectionError = nil
      }
    } catch {
      guard session == attempt, !Task.isCancelled else { return }
      if query.kind == .modelOptions
        || (query.kind == .responsibility
          && ["permission-denied", "not-found"].contains((error as? CLIFailure)?.code ?? ""))
      {
        state.value = nil
      }
      state.failure = error.localizedDescription
      state.loading = false
      if query.kind == .status {
        modeObservedAt = nil
        connectionError = error.localizedDescription
      }
    }
  }

  private func setResource(_ query: ReadQuery, response: CLIResponse) {
    if query.kind == .version { version = response.data }
    if query.kind == .operation {
      let previousServerClock = resources[query]?.value?["server_observed_at"]?.integer
      let incomingServerClock = response.data["server_observed_at"]?.integer
      if operationObservedAt[query.id] == nil || incomingServerClock != previousServerClock {
        operationObservedAt[query.id] = .now
      }
    }
    let state = resource(query)
    state.value = response.data
    state.failure = nil
    state.capturedAt = Date()
    state.loading = false
    state.warnings = response.warnings
    if [.agents, .projects, .rooms].contains(query.kind) {
      propagateCollectionItems(kind: query.kind, items: state.items)
    } else {
      propagateEntityToCollections(kind: query.kind, record: response.data)
    }
    if [.operation, .diagnostics, .status, .agent].contains(query.kind) {
      invalidateStaleSessionRecoveryConfirmations()
    }
  }

  private func propagateEntityToCollections(kind: ReadQuery.Kind, record: JSONValue) {
    guard record.id != nil else { return }
    let matchingCollectionKinds: Set<ReadQuery.Kind>
    switch kind {
    case .task: matchingCollectionKinds = [.tasks]
    case .message: matchingCollectionKinds = [.inbox, .messageHistory, .threadPage]
    case .room: matchingCollectionKinds = [.rooms]
    case .roomMessage: matchingCollectionKinds = [.roomMessages]
    case .agent: matchingCollectionKinds = [.agents]
    case .project: matchingCollectionKinds = [.projects]
    case .file: matchingCollectionKinds = [.files]
    case .publication: matchingCollectionKinds = [.publications]
    default: return
    }
    for (loadedQuery, loadedState) in resources
    where matchingCollectionKinds.contains(loadedQuery.kind) {
      loadedState.updateMatchingItem(record)
    }
  }

  private func propagateCollectionItems(kind: ReadQuery.Kind, items: [JSONValue]) {
    let singleKind: ReadQuery.Kind
    switch kind {
    case .tasks: singleKind = .task
    case .inbox, .messageHistory, .threadPage: singleKind = .message
    case .rooms: singleKind = .room
    case .roomMessages: singleKind = .roomMessage
    case .agents: singleKind = .agent
    case .projects: singleKind = .project
    case .files: singleKind = .file
    case .publications: singleKind = .publication
    default: return
    }
    for item in items {
      guard let id = item.id, let cached = resources[ReadQuery(singleKind, id: id)],
        cached.value != nil
      else { continue }
      let incomingRev = item["revision"]?.integer ?? 0
      let cachedRev = cached.value?["revision"]?.integer ?? 0
      if incomingRev >= cachedRev {
        cached.value = item
        cached.capturedAt = Date()
        cached.failure = nil
      }
    }
  }

  public func conversations(_ query: ReadQuery) -> [MessageConversation] {
    MessageConversation.group(resource(query).items) { id in
      resource(ReadQuery(.message, id: id)).value
    }
  }

  public func loadConversationOrigins(_ query: ReadQuery) async {
    for conversation in conversations(query) where conversation.original == nil {
      guard !Task.isCancelled, connected else { return }
      await load(ReadQuery(.message, id: conversation.id))
    }
  }

  public func discussion(_ taskID: String) -> TaskDiscussion {
    TaskDiscussion(
      taskID: taskID, entries: resource(ReadQuery(.discussion, id: taskID)).items
    ) { id in resource(ReadQuery(.entry, id: id)).value }
  }

  public func loadCommentAncestors(_ taskID: String, refresh: Bool = false) async {
    var attempted = Set<String>()
    var budget = 128
    if refresh {
      for id in discussion(taskID).contextIDs
      where resource(ReadQuery(.entry, id: id)).value != nil {
        guard !Task.isCancelled, connected, budget > 0 else { return }
        attempted.insert(id)
        budget -= 1
        await load(ReadQuery(.entry, id: id))
      }
    }
    for _ in 0..<budget {
      guard !Task.isCancelled, connected,
        let id = discussion(taskID).missingAncestorIDs.first(where: { !attempted.contains($0) })
      else { return }
      attempted.insert(id)
      await load(ReadQuery(.entry, id: id))
    }
  }

  public func rooms(_ query: ReadQuery = ReadQuery(.rooms)) -> [RoomRecord] {
    var seen = Set<String>()
    var unique: [RoomRecord] = []
    for item in resource(query).items {
      guard let room = try? RoomRecord(item), seen.insert(room.id).inserted else { continue }
      unique.append(room)
    }
    return unique
  }

  public func roomMessages(_ roomID: String) -> [RoomMessageRecord] {
    let raw = resource(ReadQuery(.roomMessages, id: roomID)).items
    var seen = Set<String>()
    var unique: [RoomMessageRecord] = []
    for item in chronological(raw) {
      guard let record = try? RoomMessageRecord(item), seen.insert(record.id).inserted else {
        continue
      }
      unique.append(record)
    }
    return unique
  }

  public func knownRoomMessageIDs() -> Set<String> {
    var ids = Set<String>()
    for (loadedQuery, state) in resources {
      switch loadedQuery.kind {
      case .rooms:
        for item in state.items {
          if let lastID = item["last_message_id"]?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !lastID.isEmpty
          {
            ids.insert(lastID)
          }
        }
      case .room:
        if let lastID = state.value?["last_message_id"]?.string?
          .trimmingCharacters(in: .whitespacesAndNewlines),
          !lastID.isEmpty
        {
          ids.insert(lastID)
        }
      case .roomMessages:
        for item in state.items {
          if let id = item.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            ids.insert(id)
          }
        }
      case .roomMessage:
        if let id = state.value?.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
          ids.insert(id)
        }
      default:
        break
      }
    }
    return ids
  }

  // The worker inbox is an ID-ordered queue. Use the newest-first private
  // history for the human inbox, including its live subscription and badge.
  public var inboxQuery: ReadQuery {
    availableCommands.contains("message list")
      ? ReadQuery(.messageHistory, folder: "received", state: "pending", limit: 100)
      : ReadQuery(.inbox)
  }

  public func inboxPartition(_ query: ReadQuery? = nil) -> InboxPartition {
    resource(query ?? inboxQuery).inboxPartition(actorID: actor?.id, roomIDs: knownRoomMessageIDs())
  }

  public func totalUnreadRoomMessages(_ query: ReadQuery = ReadQuery(.rooms)) -> Int {
    rooms(query).reduce(0) { $0 + max(0, $1.unreadCount) }
  }

  public func totalUnreadInboxMessages(_ query: ReadQuery? = nil) -> Int {
    inboxPartition(query).totalUnreadCount
  }

  public func totalUnreadMessages(
    roomsQuery: ReadQuery = ReadQuery(.rooms),
    inboxQuery: ReadQuery? = nil
  ) -> Int {
    totalUnreadRoomMessages(roomsQuery) + totalUnreadInboxMessages(inboxQuery)
  }

  public func openDirectRoom(with peerID: String) async throws -> RoomRecord {
    if let room = rooms().first(where: { $0.directPeerID(actorID: actor?.id) == peerID }) {
      selectedMessageID = nil
      selectedRoomID = room.id
      section = .messages
      return room
    }
    let proposal = try await perform(
      Mutation(
        .roomCreate,
        body: .object([
          "kind": .string("direct"),
          "member_ids": .array([.string(peerID)]),
        ])),
      notifyOnSuccess: false)
    guard let raw = proposal.result else {
      throw CLIFailure.protocolError("Room creation omitted its room record.")
    }
    let room = try RoomRecord(raw)
    if selectedMessageID?.hasPrefix("message_") == true {
      selectedMessageID = nil
    }
    selectedRoomID = room.id
    section = .messages
    return room
  }

  public func openProjectRoom(projectID: String) {
    if selectedMessageID?.hasPrefix("message_") == true {
      selectedMessageID = nil
    }
    selectedRoomID = RoomRecord.projectRoomID(projectID)
    section = .messages
  }

  public func sendFileToRoom(
    _ file: SharedFileItem, roomID: String, message: String = "", navigate: Bool = false
  ) async throws {
    var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if let attachment = file.attachment, attachment.inlineImage || attachment.inlineVideo {
      if !text.contains("foundation-file://\(file.id)") {
        text = text.isEmpty ? attachment.markdown : text + "\n\n" + attachment.markdown
      }
    }
    let payload: [String: JSONValue] = [
      "body": .string(text),
      "origin": .string("human"),
      "response_requested": .bool(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
      "attachment_ids": .array([.string(file.id)]),
    ]
    _ = try await perform(
      Mutation(.roomSend, target: roomID, body: .object(payload)),
      notifyOnSuccess: !navigate)
    if navigate {
      if selectedMessageID?.hasPrefix("message_") == true {
        selectedMessageID = nil
      }
      selectedRoomID = roomID
      section = .messages
    } else {
      showSuccess("Shared \(file.name) in room.")
    }
  }

  public func sendFileToDirectAgent(
    _ file: SharedFileItem, peerID: String, message: String = "", navigate: Bool = false
  ) async throws -> RoomRecord {
    let proposal = try await perform(
      Mutation(
        .roomCreate,
        body: .object([
          "kind": .string("direct"),
          "member_ids": .array([.string(peerID)]),
        ])),
      notifyOnSuccess: false)
    guard let raw = proposal.result else {
      throw CLIFailure.protocolError("Room creation omitted its room record.")
    }
    let room = try RoomRecord(raw)
    try await sendFileToRoom(file, roomID: room.id, message: message, navigate: navigate)
    return room
  }

  public func referenceFileInChat(_ file: SharedFileItem) {
    pendingChatDraftInsertion = file.referenceToken
    section = .chat
  }

  public func refreshOverview() async {
    guard let id = actor?.id else { return }
    await refreshQueries([
      ReadQuery(.status), ReadQuery(.work), ReadQuery(.rooms), inboxQuery,
      ReadQuery(.taskSummary), ReadQuery(.tasks, status: "completed"),
      ReadQuery(.tasks, assignee: id),
      ReadQuery(.mentions), ReadQuery(.note, scope: "company"),
      ReadQuery(.note, id: id, scope: "agent"),
    ])
  }

  // Keep the observer's two snapshot workers busy without filling its bounded queue.
  private func refreshQueries(_ queries: [ReadQuery]) async {
    let token = session
    var seen = Set<ReadQuery>()
    var iterator = queries.filter { seen.insert($0).inserted }.makeIterator()
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<2 {
        guard let query = iterator.next() else { break }
        group.addTask { await self.refresh(query, session: token) }
      }
      while await group.next() != nil, !Task.isCancelled, let next = iterator.next() {
        group.addTask { await self.refresh(next, session: token) }
      }
    }
  }

  private func refresh(_ query: ReadQuery, session token: UUID) async {
    guard session == token else { return }
    await load(query, fresh: true)
  }

  // Coalesce invalidations as writes arrive without holding the interactive writer.
  private func invalidate(_ queries: [ReadQuery]) {
    invalidations.formUnion(queries)
    guard invalidationTask == nil, !invalidations.isEmpty else { return }
    let token = session
    invalidationTask = Task { [weak self] in
      guard let self else { return }
      defer { if self.session == token { self.invalidationTask = nil } }
      while self.session == token, !Task.isCancelled, !self.invalidations.isEmpty {
        let batch = Array(self.invalidations)
        self.invalidations.removeAll()
        await self.refreshQueries(batch)
      }
    }
  }

  public func refreshCurrent() async {
    if !activeQueries.isEmpty {
      await refreshQueries(activeQueries + [ReadQuery(.status)])
      return
    }
    if section != .overview { await load(ReadQuery(.status), fresh: true) }
    switch section {
    case .overview: await refreshOverview()
    case .tasks:
      let listQuery = taskFilters.query(actorID: actor?.id)
      await load(listQuery)
      if let selectedTaskID {
        await load(ReadQuery(.task, id: selectedTaskID))
        await load(ReadQuery(.discussion, id: selectedTaskID))
        await load(ReadQuery(.runs, id: selectedTaskID))
      }
    case .messages:
      let scope = roomFilter == "all" ? "" : roomFilter
      await load(ReadQuery(.rooms, scope: scope))
      await load(inboxQuery)
      if let selectedRoomID {
        await load(ReadQuery(.room, id: selectedRoomID))
        await load(ReadQuery(.roomMessages, id: selectedRoomID))
      } else if let selectedMessageID, selectedMessageID.hasPrefix("message_") {
        await load(ReadQuery(.message, id: selectedMessageID))
      }
    case .agents:
      await load(ReadQuery(.agents))
      if let selectedAgentID { await load(ReadQuery(.agent, id: selectedAgentID)) }
    case .projects:
      await load(ReadQuery(.projects))
      if let selectedProjectID { await load(ReadQuery(.project, id: selectedProjectID)) }
    case .notes:
      if noteScope == "company" || !noteTarget.isEmpty {
        await load(
          ReadQuery(.note, id: noteScope == "company" ? "" : noteTarget, scope: noteScope))
      }
    case .files:
      await load(ReadQuery(.files))
      if let selectedFileID { await load(ReadQuery(.file, id: selectedFileID)) }
    case .publications: await load(ReadQuery(.publications))
    default: break
    }
  }

  /// Keep prefix searches and individual pages out of the general resource dictionary.
  public func historyPage(_ query: ReadQuery) async throws -> FoundationVersionHistory {
    let token = session
    let original = settings
    let transport: any AgentCLI
    switch query.kind {
    case .serverHistory:
      guard connected, settings == connectedSettings, let client, binding != nil else {
        throw CLIFailure.invalid("Reconnect to read server history.")
      }
      transport = client
    case .foundationHistory:
      transport = try makeClient()
    default:
      throw CLIFailure.invalid("Choose a history source.")
    }
    _ = try query.arguments()
    let response = try await request(query, transport: transport)
    try Task.checkCancellation()
    guard token == session, settings == original else { throw CancellationError() }
    let page = try FoundationVersionHistory(data: response.data)
    try page.validate(query)
    if query.kind == .serverHistory, query.search == nil, let binding {
      try? await privateStore.saveHistory(page, query: query, settings: original, binding: binding)
      guard token == session, settings == original else { throw CancellationError() }
    }
    return page
  }

  public func savedHistory() async -> [SavedHistoryPage] {
    let token = session
    let original = settings
    let pages = await privateStore.savedHistory(
      settings: original, binding: binding ?? diagnosticsIdentity)
    guard token == session, settings == original, !Task.isCancelled else { return [] }
    return pages
  }

  public func loadOffline(_ query: ReadQuery) async {
    let state = resource(query)
    guard [.version, .help, .guides, .guide, .foundationHistory].contains(query.kind) else {
      state.failure =
        "Only local version, history, help and guide queries are available without a connection."
      return
    }
    guard !state.loading else { return }
    state.loading = true
    do {
      let transport = try makeClient()
      let response = try await request(query, transport: transport)
      setResource(query, response: response)
    } catch {
      state.failure = error.localizedDescription
      state.loading = false
    }
  }

  public func inspectBasis(_ mutation: Mutation) async throws -> JSONValue? {
    guard connected, let client else {
      throw CLIFailure.invalid("Connect before inspecting the current record.")
    }
    let token = session
    let record = try await currentBasis(for: mutation, client: client)
    guard session == token, settings == connectedSettings else { throw CancellationError() }
    return record
  }

  /// The activity feed can be filtered to runs, or have only one discussion page loaded.
  /// Read the linked conversation independently, retaining just the questions and replies.
  public func readClarification(for task: JSONValue) async throws -> TaskClarification {
    guard connected, settings == connectedSettings, let client, let actorID = actor?.id,
      let taskID = task.id, let wait = TaskClarification(task: task, entries: [], actorID: actorID)
    else { throw CLIFailure.invalid("Reopen the paused task to check its questions.") }
    let token = session
    let ids = Set(wait.questions.map(\.id))
    var entries: [JSONValue] = []
    var cursors: Set<String> = []
    var cursor = ""
    repeat {
      try Task.checkCancellation()
      guard cursors.insert(cursor).inserted else {
        throw CLIFailure.protocolError("Could not read the full discussion. Refresh the task.")
      }
      let query = ReadQuery(.discussion, id: taskID, cursor: cursor, limit: 100)
      let page = try await request(query, transport: client).data
      guard token == session, settings == connectedSettings, actorID == actor?.id else {
        throw CancellationError()
      }
      try query.validate(page)
      for entry in page["items"]?.array ?? [] {
        if ids.contains(entry.id ?? "") || ids.contains(entry["parent_id"]?.string ?? "") {
          entries.append(entry)
        }
      }
      cursor = page["next_cursor"]?.string ?? ""
    } while !cursor.isEmpty
    try Task.checkCancellation()
    return TaskClarification(task: task, entries: entries, actorID: actorID) ?? wait
  }

  private func makeClient() throws -> any AgentCLI {
    if let suppliedClient { return suppliedClient }
    if preview { return PreviewCLI() }
    #if os(macOS)
      return LocalCLI(settings: settings)
    #else
      throw CLIFailure(
        code: "prerequisite",
        message: "This platform requires its app-linked, foreground identity adapter.")
    #endif
  }

  public func waitForDisconnect() async {
    await closingClient?.value
    closingClient = nil
  }

  public func setDraftFlusher(_ action: (@MainActor () async throws -> Void)?) {
    draftFlusher = action
  }

  public func setEditorCancellation(_ action: (@MainActor () -> Void)?) {
    editorCancellation = action
  }
  public var canGoBack: Bool { editor != nil || !previousRoutes.isEmpty }
  public func rememberScroll(_ point: CGPoint, for key: String) { scrollPositions[key] = point }
  public func scrollPosition(for key: String) -> CGPoint? { scrollPositions[key] }
  private func route() -> WorkspaceRoute {
    WorkspaceRoute(
      section: section, chat: selectedChatID, task: selectedTaskID, room: selectedRoomID,
      message: selectedMessageID,
      agent: selectedAgentID,
      project: selectedProjectID, file: selectedFileID, reference: selectedReference,
      diagnostics: selectedDiagnosticsAgentID, usageAgent: selectedUsageAgentID,
      noteScope: noteScope,
      noteTarget: noteTarget,
      taskFilters: taskFilters,
      taskTab: taskTab, roomFilter: roomFilter)
  }
  private func navigationChanged() {
    guard !restoringRoute else { return }
    navigationTask?.cancel()
    navigationTask = Task { [weak self] in
      await Task.yield()
      guard !Task.isCancelled, let self else { return }
      self.captureRoute()
      self.resubscribe()
    }
  }
  private func captureRoute() {
    let next = route()
    if let currentRoute, currentRoute != next {
      let changedScreen =
        currentRoute.section != next.section || currentRoute.chat != next.chat
        || currentRoute.task != next.task || currentRoute.room != next.room
        || currentRoute.message != next.message || currentRoute.agent != next.agent
        || currentRoute.project != next.project || currentRoute.file != next.file
        || currentRoute.noteScope != next.noteScope
        || currentRoute.reference != next.reference
        || currentRoute.diagnostics != next.diagnostics
        || currentRoute.usageAgent != next.usageAgent
        || currentRoute.noteTarget != next.noteTarget || currentRoute.taskTab != next.taskTab
        || currentRoute.roomFilter != next.roomFilter
      if changedScreen { previousRoutes.append(currentRoute) }
      if previousRoutes.count > 256 { previousRoutes.removeFirst() }
    }
    currentRoute = next
  }
  public func goBack() {
    if editor != nil {
      editorCancellation?()
      return
    }
    captureRoute()
    guard let previous = previousRoutes.popLast() else { return }
    navigationTask?.cancel()
    restoringRoute = true
    section = previous.section
    selectedChatID = previous.chat
    selectedTaskID = previous.task
    selectedRoomID = previous.room
    selectedMessageID = previous.message
    selectedAgentID = previous.agent
    selectedProjectID = previous.project
    selectedFileID = previous.file
    selectedReference = previous.reference
    selectedDiagnosticsAgentID = previous.diagnostics
    selectedUsageAgentID = previous.usageAgent
    noteScope = previous.noteScope
    noteTarget = previous.noteTarget
    taskFilters = previous.taskFilters
    taskTab = previous.taskTab
    roomFilter = previous.roomFilter
    currentRoute = previous
    restoringRoute = false
    resubscribe()
  }

  @discardableResult public func shutdown() async -> Bool {
    #if os(macOS)
      if let updates, updates.updating && !updates.remoteOnly {
        showingFoundationUpdates = true
        notice = "Keep Foundation open until the active update finishes."
        return false
      }
    #endif
    do { try await draftFlusher?() } catch {
      notice =
        "Quit was stopped because the current draft could not be saved: \(error.localizedDescription)"
      return false
    }
    pendingReadIDs.removeAll()
    pendingRoomReadIDs.removeAll()
    receiptTask?.cancel()
    invalidationTask?.cancel()
    watchTask?.cancel()
    subscriptionTask?.cancel()
    resolveChatConfirmation(approved: false)
    chatTask?.cancel()
    writeTask?.cancel()
    let pendingSharing = Array(sharingTasks.values)
    for task in pendingSharing { task.cancel() }
    transferTask?.cancel()
    let pendingReads = Array(reads.values)
    for task in pendingReads { task.cancel() }
    for task in pendingReads { _ = await task.result }
    if let chatTask { await chatTask.value }
    if let writeTask { _ = await writeTask.result }
    await receiptTask?.value
    for task in pendingSharing { _ = await task.result }
    if let transferTask { _ = await transferTask.result }
    let deadline = Date().addingTimeInterval(3)
    while writing && Date() < deadline {
      do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    if let client { await client.close() }
    self.client = nil
    disconnect()
    await waitForDisconnect()
    return true
  }

  @discardableResult public func flushDrafts() async -> Bool {
    do {
      try await draftFlusher?()
      return true
    } catch {
      notice = "The current draft could not be saved: \(error.localizedDescription)"
      return false
    }
  }

  public func setVisible(_ value: Bool) {
    guard visible != value else { return }
    visible = value
    if !value {
      pendingReadIDs.removeAll()
      pendingRoomReadIDs.removeAll()
    }
    restartActivity()
  }

  public func acknowledgeDisplayedRoomMessage(_ message: RoomMessageRecord) async {
    guard sceneForeground, visible, connected, observingReady, let actor,
      message.senderID != actor.id, !message.isReadBy(actor.id),
      !attemptedRoomReadIDs.contains(message.id)
    else { return }
    pendingRoomReadIDs.insert(message.id)
    startReceiptDrain()
    await receiptTask?.value
  }

  public func acknowledgeDisplayedMessage(_ message: JSONValue) async {
    guard sceneForeground, visible, connected, observingReady, let actor, let id = message.id,
      message["recipient_id"]?.string == actor.id,
      !InboxPartition.isRuntimeControl(message), InboxPartition.isUnread(message),
      !attemptedReadIDs.contains(id)
    else { return }
    pendingReadIDs.insert(id)
    startReceiptDrain()
    await receiptTask?.value
  }

  /// Explicit action on a loaded alert group. New arrivals and other kinds stay untouched.
  public func markHealthAlertsRead(_ group: InboxEntry) {
    guard sceneForeground, visible, messageReadAvailable, let actor,
      group.health != nil
    else { return }
    let selected = Set(group.records.compactMap(\.id))
    for item in inboxPartition().protectedAlerts {
      guard let id = item.id, selected.contains(id), !attemptedReadIDs.contains(id),
        item["recipient_id"]?.string == actor.id, item["kind"]?.string == "health",
        item["origin"]?.string == "service", InboxPartition.isUnread(item)
      else { continue }
      pendingReadIDs.insert(id)
    }
    startReceiptDrain()
  }

  private func startReceiptDrain() {
    guard receiptTask == nil, !writing, connected, observingReady, visible, sceneForeground,
      !pendingReadIDs.isEmpty || !pendingRoomReadIDs.isEmpty
    else { return }
    let token = session
    receiptTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.session == token {
          self.activeReceipt = nil
          self.receiptTask = nil
          self.onBackgroundWorkChanged?(self.hasActiveBackgroundWork)
        }
      }
      while self.sceneForeground, self.visible, self.connected, self.observingReady,
        self.session == token, !self.writing, !Task.isCancelled
      {
        let read: Mutation
        if let id = self.pendingReadIDs.popFirst() {
          guard self.attemptedReadIDs.insert(id).inserted else { continue }
          read = Mutation(.messageRead, target: id)
        } else if let id = self.pendingRoomReadIDs.popFirst() {
          guard self.attemptedRoomReadIDs.insert(id).inserted else { continue }
          read = Mutation(.roomMessageRead, target: id)
        } else {
          break
        }
        guard
          !self.proposals.contains(where: {
            $0.settings == self.settings && $0.mutation.kind == read.kind
              && $0.mutation.target == read.target
              && !($0.state == .rejected && $0.failure?.code == "cancelled-before-dispatch")
          })
        else { continue }
        self.activeReceipt = read
        do {
          _ = try await self.submit(
            read, draftKey: nil, notifyOnSuccess: false, protectedExecute: nil,
            backgroundReceipt: true)
        } catch {
          if self.session == token && !Task.isCancelled {
            self.notice =
              "Read acknowledgement failed: \(error.localizedDescription). Any original proposal is retained in Diagnostics; it was not automatically retried."
          }
        }
        if self.session == token { self.activeReceipt = nil }
      }
    }
    onBackgroundWorkChanged?(hasActiveBackgroundWork)
  }

  public func ensureObserving() {
    guard visible, connected else { return }
    if watchTask == nil || !observingReady {
      restartActivity()
    } else {
      resubscribe()
    }
  }

  private func restartActivity() {
    watchTask?.cancel()
    subscriptionTask?.cancel()
    guard let client, connected else { return }
    guard visible else {
      observingReady = false
      let preceding = closingClient
      closingClient = Task {
        await preceding?.value
        await client.close()
      }
      return
    }
    let token = session
    let pendingClose = closingClient
    watchTask = Task { [weak self] in
      await pendingClose?.value
      var backoffSeconds = 1
      while !Task.isCancelled {
        guard let self, self.session == token, self.connected, self.visible else { return }
        let events = await client.observations()
        guard !Task.isCancelled, self.session == token, self.connected, self.visible else {
          return
        }
        self.resubscribe(force: true)
        do {
          for try await event in events {
            try Task.checkCancellation()
            guard self.session == token, self.connected, self.visible else { return }
            switch event {
            case .connection(let live):
              self.observingReady = live
              if live {
                self.startReceiptDrain()
                self.watchError = nil
                backoffSeconds = 1
              }
            case .failure(let query, let failure):
              if let query {
                let base = self.baseQuery(query)
                let state = self.resource(base)
                if base.kind == .modelOptions { state.value = nil }
                state.failure = failure.localizedDescription
                if state.readTask == nil { state.loading = false }
              } else {
                self.observingReady = false
                self.watchError = failure.localizedDescription
              }
            case .snapshot(let query, let response):
              self.receiveObservation(query, response: response)
            }
          }
          guard !Task.isCancelled, self.session == token, self.connected, self.visible else {
            return
          }
          self.observingReady = false
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled, self.session == token, self.connected, self.visible else {
            return
          }
          self.observingReady = false
          for (cachedQuery, cachedState) in self.resources where cachedQuery.kind == .modelOptions {
            cachedState.value = nil
            if (error as? CLIFailure)?.code == "incompatible" || cachedState.failure == nil {
              cachedState.failure = error.localizedDescription
            }
            if cachedState.readTask == nil { cachedState.loading = false }
          }
          if (error as? CLIFailure)?.code == "permission-denied" {
            let stillAuthorized = await self.verifyIdentityStillActive(client: client, token: token)
            guard !Task.isCancelled, self.session == token, self.connected, self.visible else {
              return
            }
            if !stillAuthorized {
              self.watchError =
                "Observation disconnected: \(error.localizedDescription). Reconnect to revalidate cached data."
              return
            }
          }
          self.watchError = error.localizedDescription
        }
        do {
          try await Task.sleep(for: .seconds(backoffSeconds))
        } catch {
          return
        }
        backoffSeconds = min(backoffSeconds * 2, 5)
      }
    }
  }

  private func verifyIdentityStillActive(client: any AgentCLI, token: UUID) async -> Bool {
    guard let expectedBinding = binding else { return false }
    do {
      let idResponse = try await client.runRead(arguments: ["agent", "identity"])
      guard session == token, connected else { return false }
      let currentBinding = try IdentityBinding(idResponse.data)
      guard currentBinding == expectedBinding else { return false }
      let statusResponse = try await client.runRead(arguments: ["status"])
      if let rawAgent = statusResponse.data["agent"],
        let currentActor = try? AgentSnapshot(rawAgent)
      {
        return currentActor.id == expectedBinding.agentID && currentActor.active
      }
      return true
    } catch let failure as CLIFailure where failure.code == "permission-denied" {
      return false
    } catch {
      // If runRead isn't implemented (e.g., PreviewCLI/EmbeddedCLI) or transport is transiently reconnecting,
      // only treat as terminal when runRead explicitly returned permission-denied or a mismatched binding.
      if (error as? CLIFailure)?.code == "prerequisite" {
        return false
      }
      return true
    }
  }

  public func retainObservation(_ query: ReadQuery) {
    additionalQueries[query, default: 0] += 1
    resubscribe()
  }

  public var operationsSession: UUID? {
    guard connected, settings == connectedSettings, binding != nil,
      actor?.active == true, actor?.founder == true
    else { return nil }
    return session
  }

  public func operationsRead(_ request: OperationsRead) async throws -> JSONValue {
    guard let token = operationsSession, let client else {
      throw CLIFailure.invalid("Connect as Founder to inspect operations.")
    }
    let response = try await client.readOperations(request)
    try Task.checkCancellation()
    guard token == operationsSession else { throw CancellationError() }
    try request.validate(response.data)
    return response.data
  }

  public func operationsPage(_ query: ReadQuery) async throws -> JSONValue {
    guard let token = operationsSession, let client,
      [.tasks, .responsibilities, .environment, .agents, .projects].contains(query.kind)
    else { throw CLIFailure.invalid("Connect as Founder to inspect work.") }
    let response = try await client.query(query)
    try Task.checkCancellation()
    guard token == operationsSession else { throw CancellationError() }
    try query.validate(response.data)
    return response.data
  }

  public func readForHuman(_ query: ReadQuery) async throws -> JSONValue {
    guard manualAvailable || (connected && actor?.founder == true), let client,
      [.message, .grants, .grant, .agent].contains(query.kind), settings == connectedSettings
    else {
      throw CLIFailure.invalid("Reconnect in authoritative manual mode before opening human help.")
    }

    let response = try await client.query(query)
    try query.validate(response.data)
    return response.data
  }

  public func readModelOptions(_ agentID: String) async throws -> AuthenticatedModelOptions {
    guard connected, let client, settings == connectedSettings else {
      throw CLIFailure.invalid("Reconnect to read current authenticated model options.")
    }
    let query = ReadQuery(.modelOptions, id: agentID)
    _ = try query.arguments()
    let start = ProcessInfo.processInfo.systemUptime
    do {
      let response = try await client.query(query)
      try query.validate(response.data)
      return try AuthenticatedModelOptions(
        response.data, agentID: agentID, requestStartedUptime: start)
    } catch {
      if !(error is CancellationError), let state = resources[query] {
        state.value = nil
        state.failure = error.localizedDescription
        if state.readTask == nil { state.loading = false }
      }
      throw error
    }
  }

  public func openCreditUsage(agentID: String = "") {
    selectedUsageAgentID = agentID
    section = .usage
  }

  public func queryUsage(
    start: String, end: String, agentID: String = "", cursor: String = "", limit: Int = 50
  ) async throws -> UsageQueryResultRecord {
    guard connected, let client, settings == connectedSettings else {
      throw CLIFailure.invalid("Connect before querying credit usages.")
    }
    guard actor?.founder == true else {
      throw CLIFailure(
        code: "permission-denied",
        message: "Only Founder may query credit usages by date range.")
    }
    let query = ReadQuery(
      .usageQuery, id: agentID, cursor: cursor, limit: limit, start: start, end: end)
    let response = try await client.query(query)
    try query.validate(response.data)
    return try UsageQueryResultRecord(response.data)
  }

  public func recordFounderChatUsage(
    invocationID: String, providerID: String, modelName: String, promptBytes: Int, outputBytes: Int
  ) async {
    guard connected, !preview, let client, settings == connectedSettings,
      availableCommands.contains("agent usage-report")
    else { return }
    let inTokens = Int64(max(1, (promptBytes + 3) / 4))
    let outTokens = Int64(max(1, (outputBytes + 3) / 4))
    let totalTokens = inTokens + outTokens
    let isLocal = providerID == "local"
    let microCredits: Int64 = isLocal ? 0 : (inTokens * 50 + outTokens * 250)
    var fields: [String: JSONValue] = [
      "invocation_id": .string(invocationID),
      "phase": .string("chat"),
      "provider": .string(providerID),
      "outcome": .string("responded"),
      "credit_source": .string(isLocal ? "local" : "estimated"),
      "token_source": .string("estimated"),
      "invocations": .integer(1),
      "input_tokens": .integer(inTokens),
      "cached_input_tokens": .integer(0),
      "cache_write_tokens": .integer(0),
      "output_tokens": .integer(outTokens),
      "reasoning_tokens": .integer(0),
      "total_tokens": .integer(totalTokens),
      "micro_credits": .integer(microCredits),
      "observed_at": .integer(Int64(Date().timeIntervalSince1970)),
    ]
    if !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      fields["model"] = .string(modelName.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let mutation = Mutation(.usageReport, body: .object(fields))
    _ = try? await client.mutate(mutation, operationID: invocationID + ".usage")
  }

  public func messageCapturedAt(_ id: String) -> Date? {
    var latest = resources[ReadQuery(.message, id: id)]?.capturedAt
    for (query, state) in resources {
      switch query.kind {
      case .inbox, .messageHistory, .threadPage, .thread:
        guard let date = state.capturedAt, latest.map({ $0 < date }) ?? true,
          state.items.contains(where: { $0.id == id })
        else { continue }
        latest = date
      default: continue
      }
    }
    return latest
  }

  public func messageHelpTarget(_ message: JSONValue) -> String? {
    guard connected, settings == connectedSettings, let actor, actor.active, actor.founder,
      message["recipient_id"]?.string == actor.id,
      let sender = message["sender_id"]?.string, sender != actor.id,
      agents.contains(where: {
        $0.id == sender && $0["active"]?.boolean == true
          && $0["banned"]?.boolean != true && $0["founder"]?.boolean != true
      })
    else { return nil }
    return sender
  }

  public func beginMessageSharing(_ message: JSONValue, mode: String) {
    guard messageReadAvailable, !preview, let target = messageHelpTarget(message),
      ["tmux", "vnc"].contains(mode), availableCommands.contains("share open")
    else {
      notice = "Reconnect as Founder and choose a current agent's terminal or screen."
      return
    }
    sharingHelp = SharingPresentation(target: target, mode: mode)
  }

  public func beginHumanHelp(_ message: JSONValue) async {
    do {
      guard let id = message.id else { throw CLIFailure.invalid("Help message has no identity.") }
      let fresh = try await readForHuman(ReadQuery(.message, id: id))
      let help = try HumanHelp(message: fresh)
      guard fresh["recipient_id"]?.string == actor?.id, help.live() else {
        throw CLIFailure.invalid(
          "This help request expired, resolved or belongs to another recipient.")
      }
      humanHelp = help
    } catch { notice = error.localizedDescription }
  }
  public func releaseObservation(_ query: ReadQuery) {
    if let count = additionalQueries[query] {
      if count <= 1 {
        additionalQueries.removeValue(forKey: query)
      } else {
        additionalQueries[query] = count - 1
      }
    }
    resubscribe()
  }
  func requestedSubscriptions() -> [ReadQuery] {
    guard visible, connected, let actor else { return [] }
    var queries = [
      ReadQuery(.agent, id: actor.id), ReadQuery(.identity), ReadQuery(.agents),
      ReadQuery(.projects), ReadQuery(.rooms), inboxQuery, ReadQuery(.sessions),
    ]
    if section == .overview {
      queries += [
        ReadQuery(.work),
        ReadQuery(.tasks, assignee: actor.id),
        ReadQuery(.mentions), ReadQuery(.note, scope: "company"),
        ReadQuery(.note, id: actor.id, scope: "agent"),
      ]
    }
    // The initial Overview route presents the same task list and inspector
    // as Tasks, so its selected detail must be observed as well.
    queries += activeQueries
    queries += Array(additionalQueries.keys)
    for query in queries {
      if let page = resources[query]?.pageOrder.last, !page.cursor.isEmpty { queries.append(page) }
    }
    return Array(Set(queries.filter(\.subscribable)))
  }
  @ObservationIgnored private var subscriptionQueries: Set<ReadQuery> = []
  private func resubscribe(force: Bool = false) {
    guard visible, connected, let client else { return }
    let queries = requestedSubscriptions()
    let requested = Set(queries)
    if !force, subscriptionTask?.isCancelled == false, subscriptionQueries == requested {
      return
    }
    subscriptionTask?.cancel()
    subscriptionQueries = requested
    let token = session
    let pendingClose = closingClient
    subscriptionTask = Task { [weak self] in
      await pendingClose?.value
      guard !Task.isCancelled, let self, self.session == token, self.connected, self.visible else {
        return
      }
      do {
        try await client.setSubscriptions(queries)
        guard !Task.isCancelled, self.session == token else { return }
        self.observingReady = true
        self.startReceiptDrain()
        self.watchError = nil
      } catch {
        guard !Task.isCancelled, self.session == token else { return }
        self.subscriptionQueries.removeAll()
        self.observingReady = false
        self.watchError = error.localizedDescription
      }
    }
  }
  private func baseQuery(_ query: ReadQuery) -> ReadQuery {
    var value = query
    value.cursor = ""
    return value
  }
  private func receiveObservation(_ query: ReadQuery, response: CLIResponse) {
    if [
      .diagnostics, .operation, .responsibility, .responsibilities, .modelOptions, .environment,
      .taskRecurrence,
    ].contains(query.kind) {
      do {
        try query.validate(response.data)
      } catch {
        let state = resource(baseQuery(query))
        if query.kind == .modelOptions { state.value = nil }
        state.failure = error.localizedDescription
        state.loading = false
        return
      }
    }
    if query.isPaged {
      let state = resource(baseQuery(query))
      state.installPage(
        query, value: response.data,
        preservePosition: [.messageHistory, .threadPage, .roomMessages].contains(query.kind))
      state.failure = nil
      state.loading = false
      state.capturedAt = Date()
      propagateCollectionItems(kind: query.kind, items: state.items)
    } else {
      setResource(query, response: response)
    }
    if [.diagnostics, .operation].contains(query.kind) {
      let token = session
      let originalBinding = binding
      Task {
        guard session == token, binding == originalBinding, connected else { return }
        do {
          if query.kind == .diagnostics {
            try await persistDiagnostics(AgentDiagnosticsRecord(response.data, agentID: query.id))
          } else {
            try await persistDiagnostics(operation: response.data)
          }
        } catch { diagnosticCacheFailure = error.localizedDescription }
      }
    }
    if query.kind == .agent, query.id == actor?.id {
      do {
        actor = try AgentSnapshot(response.data)
        modeObservedAt = Date()
      } catch {
        observingReady = false
        connectionError = error.localizedDescription
      }
    }
    if query.kind == .identity, let binding {
      do {
        if try IdentityBinding(response.data) != binding {
          observingReady = false
          connectionError = "Identity binding changed; reconnect explicitly."
          Task { await client?.close() }
        }
      } catch {
        observingReady = false
        connectionError = error.localizedDescription
      }
    }
  }

  public func perform(
    _ mutation: Mutation, draftKey: String? = nil, notifyOnSuccess: Bool = true,
    protectedExecute: (@MainActor @Sendable (String) async throws -> CLIResponse)? = nil
  ) async throws -> Proposal {
    guard activeReceipt != mutation else {
      throw CLIFailure.invalid("This read receipt is already being recorded.")
    }
    return try await submit(
      mutation, draftKey: draftKey, notifyOnSuccess: notifyOnSuccess,
      protectedExecute: protectedExecute, backgroundReceipt: false)
  }

  /// Only the status editor supplies a reviewed task for a pre-dispatch revision check.
  public func performTaskStatus(
    _ mutation: Mutation, reviewedTask: JSONValue, draftKey: String? = nil
  ) async throws -> Proposal {
    guard mutation.kind == .taskChange, mutation.body["kind"]?.string == "status" else {
      throw CLIFailure.invalid("Choose a task status change.")
    }
    return try await submit(
      mutation, draftKey: draftKey, notifyOnSuccess: true, protectedExecute: nil,
      backgroundReceipt: false, reviewedTask: reviewedTask)
  }

  public func performClarificationAnswer(
    _ mutation: Mutation, request: EditorRequest, draftKey: String? = nil
  ) async throws -> Proposal {
    guard request.kind == .comment, request.clarification != nil,
      mutation.kind == .commentAdd, request.target == mutation.target,
      let question = request.basis, question["task_id"]?.string == request.target,
      let id = question.id, mutation.body["parent_id"]?.string == id,
      mutation.body["body"]?.string?.contains(where: { !$0.isWhitespace }) == true
    else { throw CLIFailure.invalid("Enter a reply to the blocking question.") }
    return try await submit(
      mutation, draftKey: draftKey, notifyOnSuccess: true, protectedExecute: nil,
      backgroundReceipt: false, clarification: request)
  }

  private func submit(
    _ mutation: Mutation, draftKey: String?, notifyOnSuccess: Bool,
    protectedExecute: (@MainActor @Sendable (String) async throws -> CLIResponse)?,
    backgroundReceipt: Bool, reviewedTask: JSONValue? = nil, clarification: EditorRequest? = nil
  ) async throws -> Proposal {
    let token = session
    guard !Task.isCancelled else {
      throw CLIFailure(
        code: "cancelled", message: "The request was cancelled before dispatch; no write was sent.")
    }
    guard !writing, let client, let originalBinding = binding, connected else {
      throw CLIFailure.invalid("Connect first; only one write can be dispatched at a time.")
    }
    guard settings == connectedSettings else {
      throw CLIFailure.invalid(
        "Connection settings changed. Reconnect deliberately before sending.")
    }
    guard mutation.requiresProtectedTerminal == (protectedExecute != nil) else {
      throw CLIFailure.invalid("Protected actions must use the explicit in-app human terminal.")
    }
    if protectedExecute != nil && preview {
      throw CLIFailure(
        code: "prerequisite", message: "Preview never starts SSH, login or a remote viewer.")
    }
    if mutation.isSharing || mutation.isAgentControl
      || [
        .projectDelegate, .responsibilitySet, .agentAdd, .signInRequest, .usageReset, .usageReport,
        .deviceRegister, .deviceRevoke, .retentionPrune,
        .assistanceGrant,
        .assistanceRevoke,
        .assistanceOpen,
      ].contains(
        mutation.kind)
    {
      let command = try mutation.arguments().prefix(2).joined(separator: " ")
      guard availableCommands.contains(command) else {
        throw CLIFailure(
          code: "prerequisite",
          message:
            "The selected agent-cli does not support \(command). A compatible CLI must be installed separately."
        )
      }
      if mutation.isAgentControl && !availableCommands.contains("agent operation") {
        throw CLIFailure(
          code: "prerequisite",
          message: "A compatible CLI/runtime with agent operation result lookup is required.")
      }
      if mutation.kind == .announcementSend && !availableCommands.contains("announcement send") {
        throw CLIFailure(
          code: "prerequisite",
          message: "A compatible CLI/runtime with announcement send support is required.")
      }
      if mutation.requiresProtectedTerminal {
        let inspection =
          mutation.kind == .agentAdd
          ? "agent add-status"
          : (mutation.kind == .sharingOpen ? "share status" : "assistance status")
        guard availableCommands.contains(inspection) else {
          throw CLIFailure(
            code: "prerequisite",
            message:
              "The selected agent-cli must also support \(inspection) for read-only outcome reconciliation."
          )
        }
      }
    }
    if mutation.kind == .agentAdd {
      for existing in unresolved where existing.mutation == mutation {
        await reconcilePreInstallAdditionIfProvenUnmodified(
          existing, client: client, binding: originalBinding)
      }
    }
    if mutation.kind == .sharingOpen {
      for existing in unresolved where existing.mutation == mutation {
        await reconcileSharingOpenIfSettled(
          existing, client: client, binding: originalBinding)
      }
    }
    guard
      !unresolved.contains(where: {
        $0.mutation == mutation || (draftKey != nil && $0.draftKey == draftKey)
          || (mutation.kind == .deviceRegister && $0.mutation.kind == .deviceRegister)
          || (mutation.kind == .retentionPrune && $0.mutation.kind == .retentionPrune)
          || (mutation.kind == .deviceRevoke && $0.mutation.kind == .deviceRevoke
            && mutation.target == $0.mutation.target)
          || (mutation.kind == .commentAdd && $0.mutation.kind == .commentAdd
            && mutation.body["parent_id"]?.string != nil
            && mutation.body["parent_id"] == $0.mutation.body["parent_id"]
            && mutation.target == $0.mutation.target)
          || (reviewedTask != nil && $0.mutation.kind == .taskChange
            && $0.mutation.target == mutation.target)
          || (mutation.isAgentControl && $0.mutation.isAgentControl
            && mutation.target == $0.mutation.target)
      })
    else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "This action has an unresolved original proposal. Reconcile that exact operation in Diagnostics; do not send a replacement."
      )
    }
    if mutation.kind == .sessionRepair {
      try ensureSessionRepairEligible(mutation, basis: nil, actor: actor, at: .now)
    }
    let owner = UUID()
    if !backgroundReceipt {
      writeOwner = owner
      writing = true
    }
    defer {
      if writeOwner == owner {
        writing = false
        writeOwner = nil
      }
    }
    let fresh = try await revalidate(client: client, original: originalBinding)
    guard !Task.isCancelled else {
      throw CLIFailure(
        code: "cancelled", message: "The request was cancelled before dispatch; no write was sent.")
    }
    let basis = try await currentBasis(for: mutation, client: client)
    if let clarification {
      let query = ReadQuery(.task, id: mutation.target)
      let current = try await request(query, transport: client).data
      try query.validate(current)
      guard token == session, current.id == mutation.target,
        TaskClarification.Context(task: current) == clarification.clarification,
        current["status"]?.string == "paused",
        let question = try await readClarification(for: current).questions.first(where: {
          $0.id == clarification.basis?.id
        }),
        question.canAnswer, question.entry == clarification.basis,
        // An edit or answer on an earlier page could arrive while reading later pages.
        try await request(query, transport: client).data == current
      else {
        throw CLIFailure.invalid(
          "The task changed or the question already has an answer. Your draft is saved. Reopen the task to review it."
        )
      }
    }
    if mutation.kind == .projectDelegate {
      let agentID = mutation.body["agent_id"]?.string ?? ""
      let agent = try await client.query(ReadQuery(.agent, id: agentID)).data
      let role = ProjectDelegation.Role(input: mutation.body)
      guard agent.id == agentID,
        ProjectDelegation.eligible(
          agent, role: role, revoke: mutation.body["revoke"]?.boolean == true)
      else {
        throw CLIFailure.invalid("Choose an active, enrolled agent.")
      }
    }
    try VerificationFeatures.validate(mutation, supported: supportsVerificationFeatures)
    try TaskCoordination.validate(mutation, supported: supportsTaskCoordination)
    guard !Task.isCancelled else {
      throw CLIFailure(
        code: "cancelled", message: "The request was cancelled before dispatch; no write was sent.")
    }
    var project: JSONValue?
    if let projectID = basis?["project_id"]?.string
      ?? ([.taskCreate, .responsibilitySet].contains(mutation.kind)
        ? mutation.body["project_id"]?.string : nil)
        ?? (mutation.kind == .projectChange ? mutation.target : nil)
          ?? (mutation.kind == .noteSet && mutation.body["scope"]?.string == "project"
            ? mutation.body["target_id"]?.string : nil)
            ?? (mutation.kind == .publicationChange && basis?["scope"]?.string == "project"
              ? basis?["target_id"]?.string : nil),
      !projectID.isEmpty
    {
      project = try await client.query(ReadQuery(.project, id: projectID)).data
    }
    guard token == session, binding == originalBinding, settings == connectedSettings else {
      throw CancellationError()
    }
    try Task.checkCancellation()
    let proposed: Mutation
    if let reviewedTask {
      proposed = try TaskStatusChange.prepare(mutation, reviewed: reviewedTask, current: basis)
    } else {
      proposed = mutation
    }
    try HumanWritePolicy.check(
      proposed, actor: fresh, binding: originalBinding, basis: basis, project: project)
    if proposed.kind == .retentionPrune {
      try FounderMaintenance.checkPreview(
        proposed, proposals: proposals, binding: originalBinding, settings: settings)
    }
    if mutation.kind == .sessionRepair {
      if let token = inFlightRecoveryConfirmations[mutation.target],
        cancelledRecoveryTokens.contains(token)
      {
        throw CLIFailure(
          code: "cancelled",
          message: "The recovery request was cancelled before dispatch; no write was sent.")
      }
      try ensureSessionRepairEligible(mutation, basis: basis, actor: fresh, at: .now)
      openSessionRecoveryConfirmations.removeValue(forKey: mutation.target)
    }
    guard !Task.isCancelled else {
      throw CLIFailure(
        code: "cancelled", message: "The request was cancelled before dispatch; no write was sent.")
    }
    var proposal = Proposal(
      binding: originalBinding, settings: settings, mutation: proposed, draftKey: draftKey)
    try await privateStore.save(proposal)
    let prepared = proposal
    proposal.state = .sending
    do {
      try await privateStore.save(proposal)
    } catch {
      recordSavedProposal(prepared)
      throw error
    }
    guard token == session, binding == originalBinding, !Task.isCancelled else {
      // There was no transport call. Preserve that distinction from an
      // interrupted in-flight write when this identity reconnects.
      let sending = proposal
      proposal.state = .rejected
      proposal.failure = CLIFailure(
        code: "cancelled-before-dispatch", message: "Cancelled before sending.")
      do {
        try await privateStore.save(proposal)
        recordSavedProposal(proposal)
      } catch {
        recordSavedProposal(sending)
        throw error
      }
      throw CancellationError()
    }
    if mutation.kind == .sharingOpen {
      writing = false
      writeOwner = nil
    }
    return try await dispatch(
      &proposal, client: client, notifyOnSuccess: notifyOnSuccess,
      protectedExecute: protectedExecute, backgroundReceipt: backgroundReceipt)
  }

  public func replay(_ original: Proposal) async throws {
    guard !writing, connected, let client, let binding, original.binding == binding,
      original.settings == settings,
      original.mutation.exactReplaySupported,
      [.prepared, .sending, .uncertain].contains(original.state)
    else {
      throw CLIFailure.invalid(
        "Only an unresolved exact server proposal for this connection can be explicitly replayed.")
    }

    writing = true
    defer { writing = false }
    let fresh = try await revalidate(client: client, original: binding)
    guard
      fresh.mode == "manual" || original.mutation.kind == .messageRead
        || (original.mutation.isAgentControl && fresh.founder)
        || (original.mutation.kind == .usageReset && fresh.founder)
        || (original.mutation.isSharing && fresh.founder)
        || (original.mutation.isPause && fresh.founder)
    else {
      throw CLIFailure(
        code: "prerequisite", message: "Confirm manual mode before reconciling this human action.")
    }
    try VerificationFeatures.validate(original.mutation, supported: supportsVerificationFeatures)
    try TaskCoordination.validate(original.mutation, supported: supportsTaskCoordination)
    var proposal = original
    proposal.state = .sending
    try await privateStore.save(proposal)
    _ = try await dispatch(&proposal, client: client)
  }

  @discardableResult
  public func inspectProtected(_ original: Proposal) async throws -> JSONValue {
    guard !writing, connected, let client, let binding, original.binding == binding,
      original.settings == settings, original.mutation.requiresProtectedTerminal
    else {
      throw CLIFailure.invalid(
        "Connect with the original identity to inspect this protected operation.")
    }
    _ = try await revalidate(client: client, original: binding)
    let query = ReadQuery(
      original.mutation.kind == .agentAdd
        ? .additionStatus
        : (original.mutation.kind == .sharingOpen ? .sharingStatus : .assistanceStatus),
      id: original.id)
    let response = try await client.query(query)
    try query.validate(response.data)
    if original.mutation.kind == .assistanceOpen {
      guard response.data["grant_id"]?.string == original.mutation.target,
        response.data["requester_id"]?.string == binding.agentID
      else {
        throw CLIFailure.protocolError(
          "Assistance result belongs to a different grant or requester.")
      }
      if original.mutation.kind == .sharingOpen {
        guard response.data["target_id"]?.string == original.mutation.target,
          response.data["requester_id"]?.string == binding.agentID,
          response.data["purpose"]?.string == "sharing"
        else {
          throw CLIFailure.protocolError("Sharing result belongs to another target or requester.")
        }
      }
    }
    var resolvedData = response.data
    var finished =
      original.mutation.kind == .agentAdd
      ? resolvedData["connected"]?.boolean == true && resolvedData["installed"]?.boolean == true
        && resolvedData["enrolled"]?.boolean == true
      : ["closed", "expired", "denied", "revoked", "failed"].contains(
        resolvedData["state"]?.string ?? "")
    if !finished, original.mutation.kind == .agentAdd,
      resolvedData["installed"]?.boolean == true,
      resolvedData["enrolled"]?.boolean == true,
      let agentID = resolvedData["identity"]?["agent_id"]?.string, !agentID.isEmpty,
      let agentResponse = try? await client.query(ReadQuery(.agent, id: agentID)),
      agentResponse.data["active"]?.boolean == true,
      (agentResponse.data["last_seen"]?.integer ?? 0) > 0,
      var obj = resolvedData.object
    {
      obj["connected"] = .bool(true)
      obj["stage"] = .string("connected")
      if let mode = agentResponse.data["mode"] {
        obj["mode"] = mode
      }
      obj.removeValue(forKey: "uncertain_native_stage")
      resolvedData = .object(obj)
      finished = true
    }
    if finished {
      var proposal = original
      proposal.state = .accepted
      proposal.result = resolvedData
      proposal.failure = nil
      try await privateStore.save(proposal)
      recordSavedProposal(proposal)
    } else if original.mutation.kind == .agentAdd,
      Self.isVerifiedPreInstallAdditionStop(resolvedData)
    {
      var proposal = original
      proposal.state = .rejected
      proposal.result = resolvedData
      if proposal.failure == nil || proposal.failure?.outcomeMayBeUnknown == true {
        proposal.failure = CLIFailure(
          code: "prerequisite",
          message:
            "Verified pre-installation stop at stage 'created'; no changes were made on the target computer."
        )
      }
      try await privateStore.save(proposal)
      recordSavedProposal(proposal)
    }
    return resolvedData
  }

  public static func isVerifiedPreInstallAdditionStop(_ data: JSONValue) -> Bool {
    ["created", "inspected"].contains(data["stage"]?.string ?? "")
      && data["installed"]?.boolean == false
      && data["enrolled"]?.boolean == false
      && data["connected"]?.boolean == false
      && (data["uncertain_native_stage"]?.string ?? "").isEmpty
  }

  public static func isUnenrolledAdditionAttempt(_ data: JSONValue) -> Bool {
    data["enrolled"]?.boolean == false
      && data["connected"]?.boolean == false
      && !["registered", "activated", "connected"].contains(data["stage"]?.string ?? "")
      && data["uncertain_native_stage"]?.string != "activated"
  }

  public func retireUnenrolledAdditionProposal(_ original: Proposal, reason: String) async throws {
    guard !writing, connected, let client, let binding, original.binding == binding,
      original.settings == settings, original.mutation.kind == .agentAdd
    else {
      throw CLIFailure.invalid(
        "Connect with the original Founder identity to retire this unenrolled addition proposal.")
    }
    writing = true
    defer { writing = false }
    let fresh = try await revalidate(client: client, original: binding)
    guard fresh.founder else {
      throw CLIFailure(
        code: "permission-denied", message: "Only Founder may reconcile an agent addition proposal."
      )
    }
    let query = ReadQuery(.additionStatus, id: original.id)
    let response = try await client.query(query)
    try query.validate(response.data)
    guard Self.isUnenrolledAdditionAttempt(response.data) else {
      throw CLIFailure(
        code: "conflict",
        message:
          "This addition operation already registered an identity; inspect the enrolled agent rather than dismissing it."
      )
    }
    var settled = original
    settled.state = .rejected
    settled.result = response.data
    settled.failure = CLIFailure(code: "prerequisite", message: reason)
    try await privateStore.save(settled)
    recordSavedProposal(settled)
  }

  private func reconcilePreInstallAdditionIfProvenUnmodified(
    _ existing: Proposal, client: any AgentCLI, binding: IdentityBinding
  ) async {
    guard existing.binding == binding, existing.settings == settings,
      existing.mutation.kind == .agentAdd
    else { return }
    do {
      let query = ReadQuery(.additionStatus, id: existing.id)
      let response = try await client.query(query)
      try query.validate(response.data)
      guard Self.isVerifiedPreInstallAdditionStop(response.data) else { return }
      var settled = existing
      settled.state = .rejected
      settled.result = response.data
      settled.failure = CLIFailure(
        code: "prerequisite",
        message:
          "Verified pre-installation stop at stage 'created'; no changes were made on the target computer."
      )
      try await privateStore.save(settled)
      recordSavedProposal(settled)
    } catch let fault as CLIFailure where fault.code == "not-found" {
      var settled = existing
      settled.state = .rejected
      settled.failure = CLIFailure(
        code: "prerequisite",
        message: "Original addition operation never created a target record.")
      if (try? await privateStore.save(settled)) != nil { recordSavedProposal(settled) }
    } catch {
      // Preserve unresolved state on transport/unknown inspection errors.
    }
  }

  private func reconcileSharingOpenIfSettled(
    _ existing: Proposal, client: any AgentCLI, binding: IdentityBinding
  ) async {
    guard existing.binding == binding, existing.settings == settings,
      existing.mutation.kind == .sharingOpen
    else { return }
    do {
      let query = ReadQuery(.sharingStatus, id: existing.id)
      let response = try await client.query(query)
      try query.validate(response.data)
      guard response.data["target_id"]?.string == existing.mutation.target,
        ["closed", "expired", "denied", "revoked", "failed"].contains(
          response.data["state"]?.string ?? "")
      else { return }
      var settled = existing
      settled.state = .accepted
      settled.result = response.data
      settled.failure = nil
      try await privateStore.save(settled)
      recordSavedProposal(settled)
    } catch let fault as CLIFailure where fault.code == "not-found" {
      var settled = existing
      settled.state = .rejected
      settled.failure = CLIFailure(
        code: "prerequisite",
        message: "Original sharing viewer operation never created a session.")
      if (try? await privateStore.save(settled)) != nil { recordSavedProposal(settled) }
    } catch {
      // Preserve unresolved state when session closure is not yet verified.
    }
  }

  private func revalidate(client: any AgentCLI, original: IdentityBinding) async throws
    -> AgentSnapshot
  {
    let token = session
    do {
      let currentBinding = try IdentityBinding(try await client.query(ReadQuery(.identity)).data)
      guard currentBinding == original else {
        throw CLIFailure(
          code: "permission-denied",
          message:
            "Identity/device/key generation changed. Reconnect deliberately; this draft was not sent."
        )
      }
      let status = try await client.query(ReadQuery(.status))
      guard token == session, binding == original else { throw CancellationError() }
      guard let raw = status.data["agent"] else {
        throw CLIFailure.protocolError("Status has no agent.")
      }
      let fresh = try AgentSnapshot(raw)
      guard fresh.id == original.agentID, fresh.active else {
        throw CLIFailure(code: "permission-denied", message: "The actor is no longer active.")
      }
      actor = fresh
      modeObservedAt = Date()
      setResource(ReadQuery(.status), response: status)
      return fresh
    } catch {
      if token == session { modeObservedAt = nil }
      throw error
    }
  }

  private func currentBasis(for mutation: Mutation, client: any AgentCLI) async throws -> JSONValue?
  {
    if mutation.kind == .sessionRepair {
      guard let inspectionID = mutation.inspectionID else {
        throw CLIFailure.invalid("Recover only from an exact fresh diagnostic operation.")
      }
      let inspectionQuery = ReadQuery(.operation, id: inspectionID)
      let previousServerClock = resources[inspectionQuery]?.value?["server_observed_at"]?.integer
      let previousInstant = operationObservedAt[inspectionID]
      let started = ContinuousClock.now
      let response = try await client.query(inspectionQuery)
      let operation = try AgentControlOperation(response.data)
      setResource(inspectionQuery, response: response)
      let anchor: ContinuousClock.Instant =
        (previousServerClock != nil
          && response.data["server_observed_at"]?.integer == previousServerClock
          && previousInstant != nil)
        ? previousInstant! : started
      let elapsed = anchor.duration(to: .now).components
      let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
      guard operation.remainingSeconds(elapsed: seconds) > 0 else {
        throw CLIFailure(
          code: "prerequisite",
          message:
            "The exact diagnostic expired during inspection. Request a new diagnostic, not a guessed recovery."
        )
      }
      return response.data
    }
    let query: ReadQuery?
    switch mutation.kind {
    case .deviceRegister, .deviceRevoke: query = ReadQuery(.devices)
    case .retentionPrune: query = ReadQuery(.retention)
    case .diagnosticRefresh, .runtimeReset, .nativeRestart, .localModelInit:
      query = ReadQuery(.agent, id: mutation.target)
    case .sharingOpen, .sharingSelect: query = ReadQuery(.sharing, id: mutation.target)
    case .sharingRevoke: query = ReadQuery(.grant, id: mutation.target)
    case .sharingInput, .sharingReleaseInput: query = ReadQuery(.session, id: mutation.target)
    case .fileFinalize, .filePublish, .fileGrant, .fileDelete:
      query = ReadQuery(.file, id: mutation.target)
    case .publicationChange:
      query = ReadQuery(.publication, id: mutation.target)
    case .messageSend where mutation.body["kind"]?.string == "request":
      query = ReadQuery(.task, id: mutation.target)
    case .taskChange: query = ReadQuery(.task, id: mutation.target)
    case .projectChange, .projectDelegate: query = ReadQuery(.project, id: mutation.target)
    case .mode, .agentPreferences: query = ReadQuery(.agent, id: mutation.target)
    case .usageReset: query = ReadQuery(.usage, id: mutation.target)
    case .announcementSend:
      query = ReadQuery(
        .announcementAudience, scope: mutation.body["scope"]?.string ?? "",
        project: mutation.body["project_id"]?.string ?? "")
    case .assistanceOpen, .assistanceRevoke: query = ReadQuery(.grant, id: mutation.target)
    case .sessionClose: query = ReadQuery(.session, id: mutation.target)
    case .messageRead, .messageReceipt, .requestReport:
      query = ReadQuery(.message, id: mutation.target)
    case .responsibilitySet:
      query = mutation.target.isEmpty ? nil : ReadQuery(.responsibility, id: mutation.target)
    case .noteSet:
      query = ReadQuery(
        .note, id: mutation.body["target_id"]?.string ?? "",
        scope: mutation.body["scope"]?.string ?? "")
    case .commentEdit:
      guard let basis = editor?.basis ?? chatCommentBasis, basis.id == mutation.target else {
        throw CLIFailure.invalid("Open the current creator-owned comment before editing.")
      }
      query = ReadQuery(.entry, id: mutation.target)
    default: query = nil
    }
    if let query { return try await client.query(query).data }
    return nil
  }

  public func refreshTransfers() async throws {
    guard let binding else {
      throw CLIFailure.invalid("Connect before reading this identity's transfers.")
    }
    transferJournals = try await privateStore.transfers(binding: binding)
  }

  private func transferDriver(client: any AgentCLI, binding: IdentityBinding, writing: Bool)
    -> FileTransferDriver
  {
    FileTransferDriver(store: privateStore, client: client, binding: binding, settings: settings) {
      guard self.connected, self.binding == binding, self.settings == self.connectedSettings else {
        throw CLIFailure.invalid(
          "Transfer connection or identity changed; retain the original journal.")
      }
      if writing {
        let fresh = try await self.revalidate(client: client, original: binding)
        guard fresh.mode == "manual" else {
          throw CLIFailure.invalid("Human file transfers require freshly confirmed manual mode.")
        }
      }
    }
  }

  private func runTransfer(
    resume: Bool = false,
    _ operation: @escaping @MainActor (FileTransferDriver) async throws -> JSONValue
  ) async throws -> JSONValue {
    guard !writing, connected, let client, let binding, !preview else {
      throw CLIFailure.invalid("Connect in manual mode; preview never reads or sends local files.")
    }
    guard availableCommands.contains("file begin"), availableCommands.contains("file downloaded")
    else {
      throw CLIFailure.invalid(
        "Install a compatible Foundation CLI/runtime with secure file transfer support.")
    }
    try await refreshTransfers()
    if !resume && transferJournals.contains(where: { !$0.complete && $0.pending != nil }) {
      throw CLIFailure.invalid("Reconcile the retained uncertain transfer before starting another.")
    }
    writing = true
    defer {
      writing = false
      transferTask = nil
    }
    let driver = transferDriver(client: client, binding: binding, writing: true)
    let task = Task { try await operation(driver) }
    transferTask = task
    do {
      let value = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      try await refreshTransfers()
      await refreshCurrent()
      return value
    } catch {
      try await refreshTransfers()
      throw error
    }
  }

  public func uploadFile(
    source: URL, mediaType: String, recipient: String = "",
    deleteAfterDownload: Bool = false
  ) async throws -> JSONValue {
    let file = try await runTransfer {
      try await $0.upload(
        source: source, mediaType: mediaType, recipient: recipient,
        deleteAfterDownload: deleteAfterDownload)
    }
    guard let id = file.id else {
      throw CLIFailure.protocolError("Finalized upload omitted its file identity.")
    }
    setResource(
      ReadQuery(.file, id: id), response: CLIResponse(data: file, operationID: nil, warnings: []))
    feedback = .success(
      recipient.isEmpty
        ? "File uploaded privately. It is shared only when you send or publish an attachment."
        : "Private transfer finalized. The recipient can receive it immediately; inspect its receipt for delivery and deletion status."
    )
    return file
  }

  public func downloadFile(_ attachment: FileAttachment) async throws -> URL {
    let result = try await runTransfer {
      .string(try await $0.download(attachment).path)
    }
    guard let path = result.string else {
      throw CLIFailure.protocolError("Download has no verified local file.")
    }
    let receipt = transferJournals.first {
      $0.complete && $0.receipt?["file_id"]?.string == attachment.id
    }?.receipt
    var message = "Download verified and persisted privately; receipt recorded."
    if !(receipt?["notification_id"]?.string ?? "").isEmpty {
      message += " The owner was notified."
    }
    message +=
      receipt?["content_deleted"]?.boolean == true
      ? " Private transfer content was deleted." : " Foundation content remains retained."
    feedback = .success(message)
    return URL(fileURLWithPath: path)
  }

  public func resumeTransfer(_ journal: FileTransferJournal) async throws {
    _ = try await runTransfer(resume: true) { try await $0.resume(journal) }
    feedback = .success(
      "Exact retained transfer reconciled. No replacement operation was inferred.")
  }

  public func previewAttachment(_ attachment: FileAttachment) async throws -> URL {
    guard connected, let client, let binding, !preview else {
      throw CLIFailure.invalid("Inline media requires an active authenticated connection.")
    }
    let driver = transferDriver(client: client, binding: binding, writing: false)
    try await driver.validate()
    return try await driver.cache(attachment)
  }

  // Reload the journal on connect. After a durable save, update only that operation.
  // Concurrent viewers and receipts may finish out of creation order.
  private func recordSavedProposal(_ proposal: Proposal) {
    guard binding == proposal.binding else { return }
    if let index = proposals.firstIndex(where: { $0.id == proposal.id }) {
      proposals[index] = proposal
    } else {
      let index =
        proposals.firstIndex(where: { $0.createdAt <= proposal.createdAt }) ?? proposals.endIndex
      proposals.insert(proposal, at: index)
    }
  }

  private func dispatch(
    _ proposal: inout Proposal, client: any AgentCLI, notifyOnSuccess: Bool = true,
    protectedExecute: (@MainActor @Sendable (String) async throws -> CLIResponse)? = nil,
    backgroundReceipt: Bool = false
  ) async throws -> Proposal {
    let dispatchSession = session
    let lastDurable = proposal
    do {
      let mutation = proposal.mutation
      let operationID = proposal.id
      let pending = Task {
        if let protectedExecute { return try await protectedExecute(operationID) }
        return try await client.mutate(mutation, operationID: operationID)
      }
      if mutation.kind == .sharingOpen {
        sharingTasks[operationID] = pending
      } else if !backgroundReceipt {
        writeTask = pending
      }
      defer {
        if mutation.kind == .sharingOpen {
          sharingTasks[operationID] = nil
        } else if !backgroundReceipt {
          writeTask = nil
        }
      }
      let result = try await withTaskCancellationHandler {
        try await pending.value
      } onCancel: {
        pending.cancel()
      }
      if mutation.isAgentControl {
        let operation = try AgentControlOperation(result.data)
        let expectedKind: String
        switch mutation.kind {
        case .diagnosticRefresh: expectedKind = "diagnostics"
        case .sessionRepair: expectedKind = "session-recovery"
        case .runtimeReset: expectedKind = "runtime-reset"
        case .localModelInit: expectedKind = "local-model-init"
        default: expectedKind = "native-restart"
        }
        guard operation.targetID == mutation.target, operation.kind == expectedKind,
          operation.value["requester_id"]?.string == proposal.binding.agentID
        else {
          throw CLIFailure.protocolError(
            "Agent control receipt belongs to another target, requester or action.")
        }
        setResource(ReadQuery(.operation, id: operation.id), response: result)
      }
      proposal.state = .accepted
      proposal.result = try FounderMaintenance.receipt(
        result.data, mutation: mutation, binding: proposal.binding)
      proposal.failure = nil
      proposal.warnings = result.warnings
      try await privateStore.save(proposal)
      guard session == dispatchSession else { return proposal }
      recordSavedProposal(proposal)
      if mutation.isAgentControl { try await persistDiagnostics(operation: result.data) }
      if notifyOnSuccess {
        feedback = .success(
          preview
            ? "Preview action simulated. Nothing was published or executed."
            : "CLI accepted the action (\(proposal.id)). This is not proof of external completion.")
      }
      if !result.warnings.isEmpty {
        let warnings = "CLI warnings: " + result.warnings.joined(separator: "\n")
        feedback = .warning(notifyOnSuccess ? (notice ?? "") + "\n" + warnings : warnings)
      }
      await applyMutationResultAndRefresh(mutation: mutation, response: result)
      return proposal
    } catch {
      let fault =
        (error as? CLIFailure) ?? CLIFailure(code: "internal", message: error.localizedDescription)
      // Registration can commit before the CLI exports its profile.
      proposal.state =
        fault.outcomeMayBeUnknown || proposal.mutation.kind == .deviceRegister
        ? .uncertain : .rejected
      proposal.failure = fault
      do {
        try await privateStore.save(proposal)
        if session == dispatchSession { recordSavedProposal(proposal) }
      } catch {
        if session == dispatchSession {
          recordSavedProposal(lastDurable)
          notice =
            "The original proposal remains durable, but its result could not be saved: \(error.localizedDescription). Do not submit a replacement."
        }
        throw error
      }
      if session == dispatchSession && proposal.state == .uncertain {
        notice =
          "Outcome unknown. Original action \(proposal.id) was retained; do not send a replacement."
      }
      throw fault
    }
  }

  private func applyMutationResultAndRefresh(mutation: Mutation, response: CLIResponse) async {
    let data = response.data
    switch mutation.kind {
    case .taskCreate, .taskChange:
      if let id = data.id {
        setResource(ReadQuery(.task, id: id), response: response)
      }
    case .projectCreate, .projectChange, .projectDelegate:
      if let id = data.id {
        setResource(ReadQuery(.project, id: id), response: response)
      }
    case .responsibilitySet:
      if let id = data.id {
        setResource(ReadQuery(.responsibility, id: id), response: response)
      }
      for (query, state) in resources where query.kind == .responsibilities {
        state.resetPages()
      }
    case .noteSet:
      let scope = mutation.body["scope"]?.string ?? ""
      let target = scope == "company" ? "" : (mutation.body["target_id"]?.string ?? "")
      if !scope.isEmpty {
        setResource(ReadQuery(.note, id: target, scope: scope), response: response)
      }
    case .messageSend, .messageRead, .messageReceipt, .requestReport:
      if let id = data.id {
        setResource(ReadQuery(.message, id: id), response: response)
      }
    case .roomCreate, .roomChange:
      if let id = data.id {
        setResource(ReadQuery(.room, id: id), response: response)
      }
    case .roomSend, .roomMessageRead:
      if let id = data.id {
        setResource(ReadQuery(.roomMessage, id: id), response: response)
      }
    case .commentEdit:
      if let id = data.id {
        setResource(ReadQuery(.entry, id: id), response: response)
      }
    case .mode, .status:
      if let id = data.id {
        setResource(ReadQuery(.agent, id: id), response: response)
        if id == actor?.id, let updated = try? AgentSnapshot(data) {
          actor = updated
          modeObservedAt = Date()
        }
      }
    case .publicationCreate, .publicationChange:
      if let id = data.id {
        setResource(ReadQuery(.publication, id: id), response: response)
      }
    case .usageReset:
      if !mutation.target.isEmpty {
        setResource(ReadQuery(.usage, id: mutation.target), response: response)
      }
    case .fileFinalize, .filePublish, .fileGrant:
      if let id = data.id {
        setResource(ReadQuery(.file, id: id), response: response)
      }
    default:
      break
    }

    // Receipts already carry the authoritative item. Room summaries arrive on
    // the persistent subscription; rereading every visited message here made
    // opening a conversation progressively slower.
    switch mutation.kind {
    case .roomMessageRead, .messageRead:
      return
    case .roomSend:
      let query = ReadQuery(.roomMessages, id: mutation.target)
      if let id = data.id, data["room_id"]?.string == mutation.target {
        let state = resource(query)
        if !state.items.contains(where: { $0.id == id }) {
          var page = state.pageValues[query]?.object ?? [:]
          page["items"] = .array([data] + (page["items"]?.array ?? []))
          state.installPage(query, value: .object(page), preservePosition: true)
        }
      }
      invalidate([query, ReadQuery(.rooms), ReadQuery(.room, id: mutation.target)])
      return
    case .roomRead:
      await refreshQueries(
        [ReadQuery(.rooms), ReadQuery(.room, id: mutation.target)]
          + activeQueries.filter {
            $0.kind == .rooms || ($0.kind == .roomMessages && $0.id == mutation.target)
          })
      return
    case .roomCreate, .roomChange:
      invalidate([ReadQuery(.rooms)] + activeQueries.filter { $0.kind == .rooms })
      return
    case .messageSend, .messageReceipt, .requestReport, .announcementSend:
      invalidate(
        [inboxQuery]
          + activeQueries.filter { [.inbox, .messageHistory, .threadPage].contains($0.kind) })
      return
    case .sharingOpen, .sharingSelect, .sharingApprove, .sharingRevoke, .sharingInput,
      .sharingReleaseInput, .assistanceOpen, .assistanceGrant, .assistanceRevoke, .sessionClose,
      .signInRequest:
      let visible = Set(activeQueries + Array(additionalQueries.keys))
      invalidate(
        visible.filter { [.sharing, .sharingSessions, .sessions, .grants].contains($0.kind) })
      return
    default: break
    }

    let relatedKinds: Set<ReadQuery.Kind>
    switch mutation.kind {
    case .deviceRegister, .deviceRevoke: relatedKinds = [.devices]
    case .retentionPrune: relatedKinds = [.retention, .events]
    case .taskCreate, .taskChange:
      relatedKinds = [
        .tasks, .taskSummary, .task, .taskRecurrence, .taskOccurrences, .taskHistory, .runs,
      ]
    case .commentAdd, .commentEdit, .worklog:
      relatedKinds = [.discussion, .task, .taskHistory, .mentions]
    case .projectCreate, .projectChange:
      relatedKinds = [.projects, .project, .taskRecurrence]
    case .projectDelegate:
      relatedKinds = [.projects, .project, .task, .tasks, .taskRecurrence, .rooms, .room]
    case .responsibilitySet:
      relatedKinds = [.responsibilities, .responsibility]
    case .noteSet:
      relatedKinds = [.note, .noteHistory, .noteContext]
    case .mode, .status, .agentPreferences, .preferences:
      relatedKinds = [.agents, .agent, .diagnostics]
    case .usageReset, .usageReport:
      relatedKinds = [.agents, .agent, .usage, .status]
    case .publicationCreate, .publicationChange:
      relatedKinds = [.publications, .publication, .publicationVersions]
    case .fileBegin, .fileFinalize, .filePublish, .fileGrant, .fileDelete, .fileDownloaded:
      relatedKinds = [.files, .file]
    case .mentionAcknowledge:
      relatedKinds = [.mentions]
    case .knowledgePut:
      relatedKinds = [.knowledge, .knowledgeHistory]
    case .workspaceBind, .workspaceEnable, .workspaceDisable:
      relatedKinds = [.workspaces]
    case .cliCommand:
      relatedKinds = [
        .tasks, .taskSummary, .task, .taskRecurrence, .taskOccurrences, .projects, .agents, .rooms,
        .room, .roomMessages, .note, .files, .publications,
      ]
    default:
      relatedKinds = []
    }
    let visible = Set(activeQueries + Array(additionalQueries.keys))
    let candidates = resources.keys.filter { query in
      guard query.cursor.isEmpty && relatedKinds.contains(query.kind) else { return false }
      // Responsibilities have no subscription and may be filtered by different owners.
      return query.kind == .responsibilities || visible.contains(query)
        || (query.kind == .taskRecurrence
          && (resources[query]?.value != nil || resources[query]?.failure != nil))
        || (resources[query]?.value != nil && (query.id == mutation.target || query.id == data.id))
    }
    if mutation.kind == .responsibilitySet {
      await refreshQueries(candidates)
    } else if relatedKinds.isEmpty {
      invalidate(activeQueries)
    } else {
      invalidate(candidates)
    }
  }
}

extension AppModel {
  public var founderAgentControlsAvailable: Bool {
    connected && actor?.active == true && actor?.founder == true && observingReady && !writing
      && settings == connectedSettings
  }

  public func canReadDiagnostics(_ agentID: String) -> Bool {
    if let actor { return actor.active && (actor.founder || actor.id == agentID) }
    guard let cache = diagnosticCache, cache.settings == settings else { return false }
    return cache.actor["founder"]?.boolean == true || cache.binding.agentID == agentID
  }

  public var diagnosticAgents: [JSONValue] {
    let cached = diagnosticCache?.settings == settings ? diagnosticCache?.records ?? [] : []
    let records = cached.map { JSONValue.object(["id": .string($0.id), "name": .string($0.name)]) }
    var seen = Set<String>()
    return (agents + records).filter {
      guard let id = $0.id else { return false }
      return canReadDiagnostics(id) && seen.insert(id).inserted
    }
  }

  public func cachedDiagnostics(_ agentID: String) -> AgentDiagnosticsRecord? {
    guard canReadDiagnostics(agentID), diagnosticCache?.settings == settings else { return nil }
    return diagnosticCache?.records.first { $0.id == agentID }
  }

  public func diagnosticActions(_ agentID: String) -> [Proposal] {
    let values = connected ? proposals : diagnosticProposals
    return values.filter {
      $0.settings == settings && $0.mutation.isAgentControl && $0.mutation.target == agentID
        && canReadDiagnostics(agentID)
    }
  }

  public func diagnosticOperation(_ proposal: Proposal) -> JSONValue? {
    guard let id = proposal.result?["id"]?.string else { return proposal.result }
    if connected, let value = resource(ReadQuery(.operation, id: id)).value { return value }
    return diagnosticCache?.operations.first { $0.id == id } ?? proposal.result
  }

  public func diagnosticRemainingSeconds(_ value: JSONValue, at now: ContinuousClock.Instant = .now)
    -> TimeInterval
  {
    guard connected, let id = value["id"]?.string, let captured = operationObservedAt[id],
      let operation = try? AgentControlOperation(value)
    else { return 0 }
    let elapsed = captured.duration(to: now).components
    return operation.remainingSeconds(
      elapsed: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
  }

  public func freshRecoverableDiagnostic(
    _ agentID: String, at now: ContinuousClock.Instant = .now
  ) -> JSONValue? {
    guard connected, actor?.active == true, actor?.founder == true, settings == connectedSettings
    else {
      return nil
    }
    let actions = diagnosticActions(agentID)
    guard
      let latest = actions.first(where: {
        $0.mutation.kind == .diagnosticRefresh && $0.state != .rejected
      }),
      latest.state == .accepted,
      let value = diagnosticOperation(latest),
      let operation = try? AgentControlOperation(value),
      sessionRepairIneligibilityReason(
        for: operation, proposal: latest, agentID: agentID, at: now, requireLocalClock: true) == nil
    else {
      return nil
    }
    return value
  }

  public func freshRecoverableFence(
    _ agentID: String, at now: ContinuousClock.Instant = .now
  ) -> RecoverableSessionFence? {
    guard let value = freshRecoverableDiagnostic(agentID, at: now),
      let operation = try? AgentControlOperation(value)
    else { return nil }
    return operation.recoverableSessionFence
  }

  public func openSessionRecoveryConfirmation(
    for agentID: String, at now: ContinuousClock.Instant = .now
  ) -> SessionRecoveryConfirmation? {
    guard let confirmation = openSessionRecoveryConfirmations[agentID],
      let current = freshRecoverableFence(agentID, at: now),
      confirmation.targetID == agentID,
      current.targetID == agentID,
      confirmation.inspectionID == current.inspectionID,
      confirmation.sessionID == current.sessionID,
      confirmation.fenceDigest == current.fenceDigest
    else { return nil }
    return confirmation
  }

  @discardableResult
  public func beginSessionRecoveryConfirmation(
    _ agentID: String, at now: ContinuousClock.Instant = .now
  ) throws -> SessionRecoveryConfirmation {
    guard connected, let actor, actor.active, actor.founder, settings == connectedSettings else {
      throw CLIFailure(
        code: "permission-denied",
        message: "Only an active connected Founder may recover a closed session.")
    }
    guard let fence = freshRecoverableFence(agentID, at: now) else {
      openSessionRecoveryConfirmations.removeValue(forKey: agentID)
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Recovery requires an unexpired fresh diagnostic with exact terminal-session cleanup proof and a free slot."
      )
    }
    let targetName = cachedDiagnostics(agentID)?.name ?? name(for: agentID)
    let confirmation = SessionRecoveryConfirmation(
      targetID: agentID, targetName: targetName, inspectionID: fence.inspectionID,
      sessionID: fence.sessionID, fenceDigest: fence.fenceDigest)
    openSessionRecoveryConfirmations[agentID] = confirmation
    return confirmation
  }

  public func updateSessionRecoveryReason(_ reason: String, for agentID: String) {
    guard var confirmation = openSessionRecoveryConfirmations[agentID] else { return }
    confirmation.reason = reason
    openSessionRecoveryConfirmations[agentID] = confirmation
  }

  public func cancelSessionRecoveryConfirmation(_ agentID: String) {
    openSessionRecoveryConfirmations.removeValue(forKey: agentID)
    if let token = inFlightRecoveryConfirmations[agentID] {
      cancelledRecoveryTokens.insert(token)
    }
  }

  @discardableResult
  public func invalidateStaleSessionRecoveryConfirmations(
    at now: ContinuousClock.Instant = .now
  ) -> Set<String> {
    guard !openSessionRecoveryConfirmations.isEmpty else { return [] }
    var invalidated = Set<String>()
    for agentID in Array(openSessionRecoveryConfirmations.keys) {
      if openSessionRecoveryConfirmation(for: agentID, at: now) == nil {
        openSessionRecoveryConfirmations.removeValue(forKey: agentID)
        invalidated.insert(agentID)
      }
    }
    if !invalidated.isEmpty {
      notice = "The exact diagnostic is no longer eligible for recovery."
    }
    return invalidated
  }

  public func confirmSessionRecovery(
    _ agentID: String, reason overrideReason: String? = nil,
    at now: ContinuousClock.Instant = .now, notifyOnSuccess: Bool = false
  ) async throws -> Proposal {
    guard !Task.isCancelled else {
      openSessionRecoveryConfirmations.removeValue(forKey: agentID)
      throw CLIFailure(
        code: "cancelled", message: "The recovery request was cancelled before dispatch.")
    }
    guard let existing = openSessionRecoveryConfirmations[agentID] else {
      throw CLIFailure.invalid(
        "Review and confirm the current closed-session fence before submitting recovery.")
    }
    guard openSessionRecoveryConfirmation(for: agentID, at: now) != nil else {
      openSessionRecoveryConfirmations.removeValue(forKey: agentID)
      notice = "The exact diagnostic is no longer eligible for recovery."
      throw CLIFailure(
        code: "prerequisite",
        message: "The exact diagnostic is no longer eligible for recovery.")
    }
    let resolvedReason = (overrideReason ?? existing.reason).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !resolvedReason.isEmpty else {
      throw CLIFailure.invalid("Provide a non-secret reason before confirming session recovery.")
    }
    openSessionRecoveryConfirmations.removeValue(forKey: agentID)
    let token = UUID()
    inFlightRecoveryConfirmations[agentID] = token
    defer {
      if inFlightRecoveryConfirmations[agentID] == token {
        inFlightRecoveryConfirmations.removeValue(forKey: agentID)
      }
      cancelledRecoveryTokens.remove(token)
    }
    let mutation = Mutation(
      .sessionRepair, target: existing.targetID,
      body: .object([
        "reason": .string(resolvedReason),
        "session_id": .string(existing.sessionID),
        "expected_fence": .string(existing.fenceDigest),
      ]),
      inspectionID: existing.inspectionID)
    return try await perform(mutation, notifyOnSuccess: notifyOnSuccess)
  }

  private func knownControlOperation(id: String) -> AgentControlOperation? {
    if connected, let value = resources[ReadQuery(.operation, id: id)]?.value,
      let op = try? AgentControlOperation(value)
    {
      return op
    }
    if diagnosticCache?.settings == settings,
      let value = diagnosticCache?.operations.first(where: { $0.id == id }),
      let op = try? AgentControlOperation(value)
    {
      return op
    }
    for proposal in (connected ? proposals : diagnosticProposals)
    where proposal.settings == settings && proposal.mutation.isAgentControl {
      if let value = proposal.result, value.id == id, let op = try? AgentControlOperation(value) {
        return op
      }
    }
    return nil
  }

  private func allKnownControlOperations(for agentID: String) -> [AgentControlOperation] {
    var byID: [String: AgentControlOperation] = [:]
    for proposal in diagnosticActions(agentID) {
      if let value = diagnosticOperation(proposal),
        let op = try? AgentControlOperation(value), op.targetID == agentID
      {
        byID[op.id] = op
      }
    }
    if diagnosticCache?.settings == settings {
      for value in diagnosticCache?.operations ?? [] {
        if let op = try? AgentControlOperation(value), op.targetID == agentID, byID[op.id] == nil {
          byID[op.id] = op
        }
      }
    }
    if connected {
      for (query, state) in resources where query.kind == .operation {
        if let value = state.value, let op = try? AgentControlOperation(value),
          op.targetID == agentID
        {
          byID[op.id] = op
        }
      }
    }
    return Array(byID.values)
  }

  private func sessionRepairIneligibilityReason(
    for operation: AgentControlOperation, proposal: Proposal?, agentID: String,
    at now: ContinuousClock.Instant, requireLocalClock: Bool
  ) -> String? {
    guard operation.targetID == agentID, let fence = operation.recoverableSessionFence else {
      return "The exact diagnostic is no longer eligible for recovery."
    }
    if requireLocalClock {
      guard diagnosticRemainingSeconds(operation.value, at: now) > 0 else {
        return "The exact diagnostic expired. Request a new diagnostic, not a guessed recovery."
      }
    } else if operationObservedAt[operation.id] != nil,
      diagnosticRemainingSeconds(operation.value, at: now) <= 0
    {
      return "The exact diagnostic expired. Request a new diagnostic, not a guessed recovery."
    }

    let actions = diagnosticActions(agentID)
    if actions.contains(where: { [.prepared, .sending, .uncertain].contains($0.state) }) {
      return "Reconcile the unresolved control operation before recovering a session."
    }

    let nonRejected = actions.filter { $0.state != .rejected }
    if let latestDiagnostic = nonRejected.first(where: { $0.mutation.kind == .diagnosticRefresh }) {
      if let proposal {
        if latestDiagnostic.id != proposal.id {
          return
            "A newer diagnostic request superseded this observation. Use only the latest fresh diagnostic."
        }
      } else if latestDiagnostic.result?["id"]?.string != operation.id {
        let latestOp = diagnosticOperation(latestDiagnostic).flatMap {
          try? AgentControlOperation($0)
        }
        let latestCreated = latestOp?.value["created_at"]?.integer ?? .max
        let opCreated = operation.value["created_at"]?.integer ?? 0
        if latestCreated >= opCreated {
          return
            "A newer diagnostic request superseded this observation. Use only the latest fresh diagnostic."
        }
      }
    }

    let proposalIndex = proposal.flatMap { target in
      nonRejected.firstIndex(where: { $0.id == target.id })
    }
    var olderOperationIDs = Set<String>()
    if let proposalIndex {
      for older in nonRejected.dropFirst(proposalIndex + 1) {
        if let id = older.result?["id"]?.string { olderOperationIDs.insert(id) }
      }
    }

    for (idx, item) in nonRejected.enumerated() {
      if item.mutation.kind == .sessionRepair && item.mutation.inspectionID == operation.id {
        return "This diagnostic observation was already used for a session recovery request."
      }
      if [.sessionRepair, .runtimeReset, .nativeRestart].contains(item.mutation.kind) {
        if let proposalIndex, idx < proposalIndex {
          return "A newer recovery, reset or restart superseded this diagnostic observation."
        }
        if proposalIndex == nil {
          let itemOp = diagnosticOperation(item).flatMap { try? AgentControlOperation($0) }
          let itemCreated = itemOp?.value["created_at"]?.integer ?? .max
          let opCreated = operation.value["created_at"]?.integer ?? 0
          if itemCreated >= opCreated {
            return "A newer recovery, reset or restart superseded this diagnostic observation."
          }
        }
      }
      if item.mutation.kind == .sessionRepair,
        item.mutation.body["session_id"]?.string == fence.sessionID,
        item.mutation.body["expected_fence"]?.string == fence.fenceDigest,
        let repairOp = diagnosticOperation(item).flatMap({ try? AgentControlOperation($0) }),
        repairOp.state == "recovered" || repairOp.state == "operator-required" || !repairOp.terminal
      {
        return "This closed-session fence has already been retired or requires operator inspection."
      }
    }

    let diagCreated = operation.value["created_at"]?.integer ?? 0
    let diagCaptured = operation.value["result"]?["captured_at"]?.integer ?? diagCreated
    for other in allKnownControlOperations(for: agentID) where other.id != operation.id {
      if other.kind != "diagnostics" && !other.terminal
        && diagnosticRemainingSeconds(other.value, at: now) > 0
      {
        return "Wait for the active control operation to finish before recovering a session."
      }
      let isKnownOlderProposal = olderOperationIDs.contains(other.id)
      let otherCreated = other.value["created_at"]?.integer ?? 0
      let otherCaptured = other.value["result"]?["captured_at"]?.integer ?? otherCreated
      if ["diagnostics", "session-recovery", "runtime-reset", "native-restart"].contains(other.kind)
      {
        if otherCreated > diagCreated || otherCaptured > diagCaptured {
          return "A newer agent control operation superseded this diagnostic observation."
        }
        if !isKnownOlderProposal {
          if other.kind == "diagnostics" && !other.terminal && otherCreated >= diagCreated
            && diagnosticRemainingSeconds(other.value, at: now) > 0
          {
            return "Wait for the active diagnostic refresh to finish."
          }
          if other.kind == "session-recovery"
            && (other.state == "recovered" || other.state == "operator-required" || !other.terminal)
            && otherCreated >= diagCreated
          {
            return "A session recovery already retired the observed fence."
          }
          if other.kind == "diagnostics" && other.state == "refreshed"
            && otherCreated >= diagCreated && otherCaptured >= diagCaptured,
            let tOther = operationObservedAt[other.id],
            let tDiag = operationObservedAt[operation.id],
            tOther > tDiag
          {
            return "A newer diagnostic observation superseded this fence."
          }
        }
      }
    }
    return nil
  }

  private func ensureSessionRepairEligible(
    _ mutation: Mutation, basis: JSONValue?, actor currentActor: AgentSnapshot?,
    at now: ContinuousClock.Instant = .now
  ) throws {
    guard mutation.kind == .sessionRepair else { return }
    try mutation.validate()
    if let currentActor, !currentActor.founder {
      throw CLIFailure(
        code: "permission-denied",
        message:
          "Only Founder may inspect, recover, reset, restart or initialize a local model on an agent through protected controls."
      )
    }
    guard let inspectionID = mutation.inspectionID, !inspectionID.isEmpty else {
      throw CLIFailure.invalid("Recover only from an exact fresh diagnostic operation.")
    }
    let matchingProposal = diagnosticActions(mutation.target).first {
      $0.mutation.kind == .diagnosticRefresh && $0.state != .rejected
        && $0.result?["id"]?.string == inspectionID
    }
    let resolvedOp: AgentControlOperation?
    if let basis {
      resolvedOp = try AgentControlOperation(basis)
    } else {
      resolvedOp =
        matchingProposal.flatMap { diagnosticOperation($0) }.flatMap {
          try? AgentControlOperation($0)
        }
        ?? knownControlOperation(id: inspectionID)
    }
    if let operation = resolvedOp {
      guard operation.id == inspectionID, operation.targetID == mutation.target else {
        throw CLIFailure(
          code: "permission-denied",
          message:
            "Session recovery requires this Founder's unexpired exact target/fence observation."
        )
      }
      if let actorID = currentActor?.id, operation.value["requester_id"]?.string != actorID {
        throw CLIFailure(
          code: "permission-denied",
          message:
            "Session recovery requires this Founder's unexpired exact target/fence observation."
        )
      }
      guard let fence = operation.recoverableSessionFence else {
        throw CLIFailure(
          code: "permission-denied",
          message:
            "Session recovery requires this Founder's unexpired exact target/fence observation."
        )
      }
      guard mutation.body["session_id"]?.string == fence.sessionID,
        mutation.body["expected_fence"]?.string == fence.fenceDigest
      else {
        throw CLIFailure(
          code: "permission-denied",
          message:
            "Session recovery requires this Founder's unexpired exact target/fence observation."
        )
      }
      if let reason = sessionRepairIneligibilityReason(
        for: operation, proposal: matchingProposal, agentID: mutation.target, at: now,
        requireLocalClock: false)
      {
        throw CLIFailure(code: "prerequisite", message: reason)
      }
    } else {
      let allActions = diagnosticActions(mutation.target)
      if allActions.contains(where: { [.prepared, .sending, .uncertain].contains($0.state) }) {
        throw CLIFailure(
          code: "prerequisite",
          message: "Reconcile the unresolved control operation before recovering a session.")
      }
      let actions = allActions.filter { $0.state != .rejected }
      if let latestDiagnostic = actions.first(where: { $0.mutation.kind == .diagnosticRefresh }),
        let latestID = latestDiagnostic.result?["id"]?.string, latestID != inspectionID
      {
        throw CLIFailure(
          code: "prerequisite",
          message:
            "A newer diagnostic request superseded this observation. Use only the latest fresh diagnostic."
        )
      }
      if actions.contains(where: {
        $0.mutation.kind == .sessionRepair && $0.mutation.inspectionID == inspectionID
      }) {
        throw CLIFailure(
          code: "prerequisite",
          message: "This diagnostic observation was already used for a session recovery request.")
      }
    }
  }

  public func openAgentDiagnostics(_ agentID: String, action: Mutation.Kind? = nil) {
    captureRoute()
    pendingAgentControl = action
    selectedDiagnosticsAgentID = agentID
    section = .diagnostics
  }

  public func loadDiagnosticCache() async {
    let originalSettings = settings
    let token = session
    do {
      let saved = try await privateStore.diagnostics(settings: originalSettings)
      let retained: [Proposal]
      if let saved {
        retained = try await privateStore.proposals(binding: saved.binding)
      } else {
        retained = []
      }
      guard session == token, settings == originalSettings else { return }
      let expectedIdentity = binding ?? diagnosticsIdentity
      guard expectedIdentity == nil || expectedIdentity == saved?.binding,
        actor?.founder != false || saved?.records.allSatisfy({ $0.id == actor?.id }) != false
      else {
        diagnosticCache = nil
        diagnosticProposals = []
        diagnosticCacheFailure = nil
        return
      }
      diagnosticCache = saved
      diagnosticProposals = retained
      diagnosticCacheFailure = nil
    } catch {
      guard session == token, settings == originalSettings else { return }
      diagnosticCacheFailure =
        "Saved diagnostics could not be loaded: " + error.localizedDescription
    }
  }

  private func persistDiagnostics(
    _ record: AgentDiagnosticsRecord? = nil, operation: JSONValue? = nil
  ) async throws {
    guard let binding, let actor, connected, settings == connectedSettings else {
      throw CLIFailure.invalid(
        "An authenticated connection is required to retain a diagnostic observation.")
    }
    var cache = diagnosticCache
    if cache?.binding != binding || cache?.settings != settings {
      cache = AgentDiagnosticsCache(
        settings: settings, binding: binding, actor: actor.raw, records: [])
    }
    guard let scoped = cache else {
      throw CLIFailure.protocolError("Diagnostic cache scope is missing.")
    }
    var saved = AgentDiagnosticsCache(
      settings: settings, binding: binding, actor: actor.raw,
      records: scoped.records.filter { actor.founder || $0.id == actor.id })
    saved.operations = scoped.operations.filter {
      $0["requester_id"]?.string == actor.id || $0["target_id"]?.string == actor.id
    }
    if let record {
      guard actor.founder || record.id == actor.id else {
        throw CLIFailure(
          code: "permission-denied", message: "Diagnostics are Founder or self only.")
      }
      saved.records.removeAll { $0.id == record.id }
      saved.records.append(record)
    }
    if let operation {
      let observed = try AgentControlOperation(operation)
      guard observed.value["requester_id"]?.string == actor.id || observed.targetID == actor.id
      else {
        throw CLIFailure(
          code: "permission-denied",
          message: "Operation observations are private to the requester and target.")
      }
      saved.operations.removeAll { $0.id == observed.id }
      saved.operations.append(operation)
    }
    diagnosticCache = saved
    diagnosticProposals = proposals
    try await privateStore.saveDiagnostics(saved)
    diagnosticCacheFailure = nil
  }
}

extension AppModel {
  public var founderChatAvailable: Bool {
    connected && actor?.active == true && actor?.founder == true && settings == connectedSettings
  }

  public var selectedChat: ChatConversation? {
    guard let selectedChatID else { return nil }
    return chats.first { $0.id == selectedChatID }
  }

  public var activeChatProviderOption: ChatProviderOption? {
    chatProviders.first { $0.id == selectedChatProvider }
  }

  public func selectChatProvider(_ id: String) {
    userPinnedChatProvider = true
    guard selectedChatProvider != id else { return }
    selectedChatProvider = id
    userPinnedChatModel = false
    let available = chatProviders.first(where: { $0.id == id })?.models ?? []
    if !available.contains(selectedChatModel) {
      let fallback = available.first ?? ""
      selectedChatModel = ChatConversation.preferredInteractiveModel(
        from: fallback, availableModels: available)
    }
    if let chatID = selectedChatID, let idx = chats.firstIndex(where: { $0.id == chatID }) {
      chats[idx].provider = id
      chats[idx].model = selectedChatModel
      chats[idx].userPinnedModel = false
      let updated = chats[idx]
      Task { try? await privateStore.saveChat(updated) }
    }
  }

  public func selectChatModel(_ modelID: String) {
    let isPinned = !modelID.isEmpty
    userPinnedChatModel = isPinned
    if let chatID = selectedChatID, let idx = chats.firstIndex(where: { $0.id == chatID }) {
      if selectedChatModel == modelID && chats[idx].userPinnedModel == isPinned { return }
      selectedChatModel = modelID
      chats[idx].model = modelID
      chats[idx].userPinnedModel = isPinned
      let updated = chats[idx]
      Task { try? await privateStore.saveChat(updated) }
    } else {
      guard selectedChatModel != modelID else { return }
      selectedChatModel = modelID
    }
  }

  public func refreshChatProviders() async {
    guard founderChatAvailable, let client, !chatLoadingProviders else { return }
    let attempt = session
    chatLoadingProviders = true
    defer { if session == attempt { chatLoadingProviders = false } }
    let discovered = await chatModelClient.discoverProviders(cli: client, settings: settings)
    guard session == attempt, founderChatAvailable else { return }
    chatProviders = discovered
    localProviders = discovered
    let isModelPinned =
      userPinnedChatModel
      || (selectedChatID.flatMap { id in chats.first(where: { $0.id == id })?.userPinnedModel }
        ?? false)
    if let current = discovered.first(where: { $0.id == selectedChatProvider }) {
      if current.ready {
        if !selectedChatModel.isEmpty && !current.models.isEmpty
          && !current.models.contains(selectedChatModel)
        {
          selectedChatModel = ""
        } else if !isModelPinned && !selectedChatModel.isEmpty && !current.models.isEmpty {
          selectedChatModel = ChatConversation.preferredInteractiveModel(
            from: selectedChatModel, availableModels: current.models)
        }
        return
      }
      if userPinnedChatProvider {
        selectedChatModel = ""
        return
      }
    }
    if let ready = discovered.first(where: \.ready) {
      selectedChatProvider = ready.id
      if !ready.models.contains(selectedChatModel) {
        selectedChatModel = ChatConversation.preferredInteractiveModel(
          from: ready.models.first ?? "", availableModels: ready.models)
      } else if !isModelPinned && !ready.models.isEmpty {
        selectedChatModel = ChatConversation.preferredInteractiveModel(
          from: selectedChatModel, availableModels: ready.models)
      }
    }
  }

  #if os(macOS)
    public func refreshLocalProviders() async {
      guard !loadingLocalProviders else { return }
      loadingLocalProviders = true
      defer { loadingLocalProviders = false }
      let probeCLI: any AgentCLI
      if let client {
        probeCLI = client
      } else if preview {
        probeCLI = PreviewCLI(founder: true)
      } else {
        probeCLI = LocalCLI(settings: settings)
      }
      let discovered = await chatModelClient.discoverProviders(cli: probeCLI, settings: settings)
      localProviders = discovered
      if founderChatAvailable {
        chatProviders = discovered
        let isModelPinned =
          userPinnedChatModel
          || (selectedChatID.flatMap { id in chats.first(where: { $0.id == id })?.userPinnedModel }
            ?? false)
        if let current = discovered.first(where: { $0.id == selectedChatProvider }), current.ready {
          if !selectedChatModel.isEmpty && !current.models.isEmpty
            && !current.models.contains(selectedChatModel)
          {
            selectedChatModel = ""
          } else if !isModelPinned && !selectedChatModel.isEmpty && !current.models.isEmpty {
            selectedChatModel = ChatConversation.preferredInteractiveModel(
              from: selectedChatModel, availableModels: current.models)
          }
        } else if !userPinnedChatProvider, let ready = discovered.first(where: \.ready) {
          selectedChatProvider = ready.id
          if !ready.models.contains(selectedChatModel) {
            selectedChatModel = ChatConversation.preferredInteractiveModel(
              from: ready.models.first ?? "", availableModels: ready.models)
          } else if !isModelPinned && !ready.models.isEmpty {
            selectedChatModel = ChatConversation.preferredInteractiveModel(
              from: selectedChatModel, availableModels: ready.models)
          }
        }
      }
    }

    public func publishLocalModelOptionsBestEffort() async {
      guard connected, !preview, availableCommands.contains("agent model-options-report") else {
        return
      }
      let opID =
        "ui_catalog_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      do {
        let inv = try Invocation(
          settings: settings, command: ["agent", "model-options-report"], timeout: 30,
          operationID: opID)
        let output = try await NativeProcessRunner().run(inv, onLine: nil)
        _ = try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)
        await load(ReadQuery(.preferences))
        if let actorID = actor?.id {
          await load(ReadQuery(.agent, id: actorID))
        }
      } catch {
        // Best-effort catalog sync; local provider status remains authoritative.
      }
    }
  #endif

  @discardableResult
  public func createChat() async -> ChatConversation? {
    guard founderChatAvailable, let binding else {
      chatError = "Connect as Founder to start a chat."
      return nil
    }
    let conversation = ChatConversation(
      binding: binding, settings: settings, provider: selectedChatProvider,
      model: selectedChatModel, userPinnedModel: userPinnedChatModel)
    do {
      try await privateStore.saveChat(conversation)
      chats.insert(conversation, at: 0)
      selectedChatID = conversation.id
      chatError = nil
      return conversation
    } catch {
      chatError = error.localizedDescription
      return nil
    }
  }

  public func deleteChat(_ id: String) async {
    guard let binding else { return }
    do {
      try await privateStore.deleteChat(id: id, binding: binding, settings: settings)
      chats.removeAll { $0.id == id }
      if selectedChatID == id { selectedChatID = chats.first?.id }
    } catch {
      chatError = error.localizedDescription
    }
  }

  public var chatShellSupported: Bool {
    shellExecutor.isSupported
  }

  public func assigneeAvailabilityWarning(for rawAgentID: String?) -> String? {
    guard let agentID = rawAgentID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !agentID.isEmpty,
      let agent = agents.first(where: { $0.id == agentID }),
      agent["founder"]?.boolean != true
    else {
      return nil
    }
    let displayName = agent["name"]?.string ?? agentID
    let isManual = agent["mode"]?.string == "manual"
    let statusStale = agent["status"]?["stale"]?.boolean == true
    let diagState = resource(ReadQuery(.diagnostics, id: agentID)).value?["state"]?.string
    let isOffline = statusStale || diagState == "offline"

    switch (isOffline, isManual) {
    case (true, true):
      return
        "\(displayName) appears offline (stale heartbeats) and is paused in manual mode. Assigned tasks will stay queued until \(displayName) reconnects and is resumed."
    case (true, false):
      return
        "\(displayName) appears offline (stale heartbeats). Assigned tasks will stay queued until \(displayName) reconnects—check Agent Diagnostics."
    case (false, true):
      return
        "\(displayName) is paused in manual mode and will not run tasks automatically until resumed."
    case (false, false):
      return nil
    }
  }

  public func stopChat() {
    resolveChatConfirmation(approved: false)
    chatTask?.cancel()
  }

  public func resolveChatConfirmation(approved: Bool) {
    pendingChatConfirmation = nil
    if let continuation = chatConfirmationContinuation {
      chatConfirmationContinuation = nil
      continuation.resume(returning: approved)
    }
  }

  func requestChatConfirmation(_ request: ChatPendingConfirmation) async -> Bool {
    resolveChatConfirmation(approved: false)
    pendingChatConfirmation = request
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          pendingChatConfirmation = nil
          continuation.resume(returning: false)
        } else {
          chatConfirmationContinuation = continuation
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.resolveChatConfirmation(approved: false)
      }
    }
  }

  public func sendChatPrompt(_ rawPrompt: String) async {
    let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    guard !chatBusy else {
      chatError = "Wait for the current chat turn to finish or stop it first."
      return
    }
    guard founderChatAvailable, let binding else {
      chatError = "Direct AI chat requires an active Founder connection."
      return
    }
    if chatProviders.isEmpty { await refreshChatProviders() }
    if userPinnedChatProvider,
      let explicit = chatProviders.first(where: { $0.id == selectedChatProvider }),
      !explicit.ready
    {
      #if os(iOS)
        chatError =
          "\(explicit.displayName) is not ready (\(explicit.statusLabel)). Tap Provider settings to configure its API key, or switch to an authenticated provider."
      #else
        chatError =
          "\(explicit.displayName) is not ready (\(explicit.statusLabel)). Sign in or install it from Manage providers or Providers & preferences, or switch to an authenticated provider."
      #endif
      return
    }
    guard
      let provider = chatProviders.first(where: { $0.id == selectedChatProvider && $0.ready })
        ?? chatProviders.first(where: \.ready)
    else {
      #if os(iOS)
        chatError =
          "No AI provider is configured on this device yet. Tap Provider settings to add an API key."
      #else
        chatError =
          "No authenticated AI provider is ready on this Mac. Check provider readiness or sign in from Providers & preferences."
      #endif
      return
    }
    if selectedChatProvider != provider.id {
      selectedChatProvider = provider.id
      if !provider.models.contains(selectedChatModel) { selectedChatModel = "" }
    }
    let chosenModel =
      provider.models.isEmpty || provider.models.contains(selectedChatModel)
      ? selectedChatModel : ""

    var conversation: ChatConversation
    if let existingID = selectedChatID, let existing = chats.first(where: { $0.id == existingID }) {
      conversation = existing
    } else {
      conversation = ChatConversation(
        binding: binding, settings: settings,
        title: ChatConversation.derivedTitle(from: trimmed),
        provider: provider.id, model: chosenModel,
        userPinnedModel: userPinnedChatModel)
      chats.insert(conversation, at: 0)
      selectedChatID = conversation.id
    }
    if conversation.turns.isEmpty && conversation.title == "New chat" {
      conversation.title = ChatConversation.derivedTitle(from: trimmed)
    }
    conversation.provider = provider.id
    conversation.model = chosenModel
    if userPinnedChatModel {
      conversation.userPinnedModel = true
    }
    conversation.updatedAt = Int64(Date().timeIntervalSince1970)
    upsertChatInMemory(conversation)
    try? await privateStore.saveChat(conversation)

    let conversationID = conversation.id
    let token = session
    chatError = nil
    chatBusy = true
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      let finishedTurn = await FounderChatEngine.runTurn(
        prompt: trimmed,
        provider: provider,
        selectedModel: chosenModel,
        conversationID: conversationID,
        model: self,
        modelClient: self.chatModelClient
      ) { liveTurn in
        guard self.session == token else { return }
        self.applyTurnUpdate(liveTurn, to: conversationID)
        if !self.sceneForeground,
          let snapshot = self.chats.first(where: { $0.id == conversationID })
        {
          Task { try? await self.privateStore.saveChat(snapshot) }
        }
      }
      guard self.session == token else { return }
      self.applyTurnUpdate(finishedTurn, to: conversationID)
      if let saved = self.chats.first(where: { $0.id == conversationID }) {
        do { try await self.privateStore.saveChat(saved) } catch {
          self.chatError = "Chat history could not be saved: \(error.localizedDescription)"
        }
      }
      self.chatBusy = false
      self.chatTask = nil
    }
    chatTask = task
    await task.value
  }

  private func upsertChatInMemory(_ conversation: ChatConversation) {
    if let idx = chats.firstIndex(where: { $0.id == conversation.id }) {
      chats[idx] = conversation
      if idx == 0, chats.count <= 1 || conversation.updatedAt > chats[1].updatedAt {
        return
      }
    } else {
      chats.insert(conversation, at: 0)
    }
    chats.sort { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
  }

  private func applyTurnUpdate(_ turn: ChatTurn, to conversationID: String) {
    guard let idx = chats.firstIndex(where: { $0.id == conversationID }) else { return }
    var updated = chats[idx]
    if let turnIdx = updated.turns.firstIndex(where: { $0.id == turn.id }) {
      updated.turns[turnIdx] = turn
    } else {
      updated.turns.append(turn)
    }
    if updated.turns.count > 200 {
      updated.turns.removeFirst(updated.turns.count - 200)
    }
    updated.updatedAt = max(updated.updatedAt, turn.completedAt ?? turn.createdAt)
    upsertChatInMemory(updated)
  }

  func requireChatBinding() throws -> IdentityBinding {
    guard let binding, connected, settings == connectedSettings else {
      throw CLIFailure.invalid("Connect as Founder before running chat actions.")
    }
    return binding
  }

  func chatUISnapshot() -> JSONValue {
    let agentSummaries: [JSONValue] = agents.prefix(40).map { agent in
      .object([
        "id": agent["id"] ?? .null,
        "name": agent["name"] ?? .null,
        "founder": agent["founder"] ?? .null,
        "mode": agent["mode"] ?? .null,
        "active": agent["active"] ?? .null,
      ])
    }
    let projectSummaries: [JSONValue] = projects.prefix(40).map { project in
      .object([
        "id": project["id"] ?? .null,
        "name": project["name"] ?? .null,
        "revision": project["revision"] ?? .null,
        "epoch": project["epoch"] ?? .null,
        "archived": project["archived"] ?? .null,
        "delegates": project["delegates"] ?? .array([]),
      ])
    }
    return .object([
      "section": .string(section?.rawValue ?? ""),
      "actor_id": .string(actor?.id ?? ""),
      "actor_name": .string(actor?.name ?? ""),
      "actor_mode": .string(actor?.mode ?? ""),
      "manual_writes_available": .bool(manualAvailable),
      "selected_task_id": selectedTaskID.map(JSONValue.string) ?? .null,
      "task_tab": .string(taskTab),
      "selected_room_id": selectedRoomID.map(JSONValue.string) ?? .null,
      "room_filter": .string(roomFilter),
      "selected_message_id": selectedMessageID.map(JSONValue.string) ?? .null,
      "selected_agent_id": selectedAgentID.map(JSONValue.string) ?? .null,
      "selected_project_id": selectedProjectID.map(JSONValue.string) ?? .null,
      "selected_diagnostics_agent_id": selectedDiagnosticsAgentID.map(JSONValue.string) ?? .null,
      "note_scope": .string(noteScope),
      "note_target": .string(noteTarget),
      "unresolved_proposals_count": .integer(Int64(unresolved.count)),
      "agents": .array(agentSummaries),
      "projects": .array(projectSummaries),
    ])
  }

  func readInChat(_ query: ReadQuery) async throws -> JSONValue {
    guard founderChatAvailable, let client else {
      throw CLIFailure(
        code: "permission-denied", message: "Chat reads require an active Founder connection.")
    }
    let attempt = session
    let response = try await request(query, transport: client)
    guard session == attempt else { throw CancellationError() }
    try query.validate(response.data)
    if query.isPaged {
      let state = resource(baseQuery(query))
      state.installPage(
        query, value: response.data,
        preservePosition: [.messageHistory, .threadPage, .roomMessages].contains(query.kind))
      state.failure = nil
      state.loading = false
      state.capturedAt = Date()
      state.warnings = response.warnings
    } else {
      setResource(query, response: response)
    }
    if query.kind == .diagnostics {
      try? await persistDiagnostics(AgentDiagnosticsRecord(response.data, agentID: query.id))
    } else if query.kind == .operation {
      try? await persistDiagnostics(operation: response.data)
    }
    if query.kind == .status, let raw = response.data["agent"] {
      let updated = try AgentSnapshot(raw)
      if updated.id == binding?.agentID && updated.active {
        actor = updated
        modeObservedAt = Date()
      }
    }
    return response.data
  }

  func runCLIReadInChat(arguments: [String]) async throws -> JSONValue {
    guard founderChatAvailable, let client else {
      throw CLIFailure(
        code: "permission-denied", message: "Chat CLI reads require an active Founder connection.")
    }
    let response = try await client.runRead(arguments: arguments)
    if let mapped = DirectCLICommand.equivalentReadQuery(arguments: arguments),
      [.modelOptions, .environment].contains(mapped.kind)
    {
      try mapped.validate(response.data)
    }
    return response.data
  }

  func runShellInChat(command: String, directory: String?) async throws -> JSONValue {
    guard founderChatAvailable else {
      throw CLIFailure(
        code: "permission-denied",
        message: "Chat shell commands require an active Founder connection.")
    }
    return try await shellExecutor.execute(command: command, directory: directory, timeout: 60)
  }

  func requireChatWriteAuthority(for mutation: Mutation? = nil) async throws -> AgentSnapshot {
    if let mutation,
      mutation.kind == .deviceRegister || mutation.kind == .deviceRevoke
        || mutation.kind == .retentionPrune
        || (mutation.kind == .taskChange
          && TaskRecovery.Action(rawValue: mutation.body["kind"]?.string ?? "") != nil)
    {
      throw CLIFailure.prerequisite(
        "Use the dedicated controls to inspect and confirm this action.")
    }
    guard connected, let client, let binding, settings == connectedSettings else {
      throw CLIFailure.invalid("Connect first before executing chat writes.")
    }
    let fresh: AgentSnapshot
    if let observed = modeObservedAt,
      Date().timeIntervalSince(observed) < 3.0,
      let current = actor,
      current.id == binding.agentID,
      current.active
    {
      fresh = current
    } else {
      fresh = try await revalidate(client: client, original: binding)
    }
    guard fresh.founder, fresh.active else {
      throw CLIFailure(
        code: "permission-denied", message: "Direct AI chat writes are Founder-only.")
    }
    let allowsAIMode =
      mutation.map {
        $0.kind == .messageRead || $0.isAgentControl || $0.kind == .signInRequest || $0.isSharing
          || $0.isPause
          || ($0.kind == .cliCommand
            && ChatCommandPolicy.cliAllowsAIMode(
              arguments: $0.body["arguments"]?.array?.compactMap(\.string) ?? []))
      } ?? false
    guard fresh.mode == "manual" || allowsAIMode else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Chat writes require confirmed authoritative manual mode (current mode: \(fresh.mode)). Pause automation to manual mode first."
      )
    }
    return fresh
  }

  func performFromChat(_ mutation: Mutation) async throws -> Proposal {
    if modeObservedAt == nil {
      _ = try await requireChatWriteAuthority(for: mutation)
    } else {
      _ = try await requireChatWriteAuthority(for: mutation)
    }
    if mutation.kind == .commentEdit {
      let entry = try await readInChat(ReadQuery(.entry, id: mutation.target))
      chatCommentBasis = entry
    }
    defer { chatCommentBasis = nil }
    return try await perform(mutation, notifyOnSuccess: false)
  }
}
