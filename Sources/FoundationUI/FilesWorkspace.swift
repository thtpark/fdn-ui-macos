import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI
import UniformTypeIdentifiers

enum FilesSidePane: String, Sendable {
  case folders
  case inspector
}

struct FilesLayoutMetrics: Equatable, Sendable {
  enum ListColumnDensity: Equatable, Sendable {
    case ultraCompact
    case compact
    case medium
    case full
  }

  let totalWidth: CGFloat
  let allowsAnySidePane: Bool
  let allowsDualSidePanes: Bool
  let showingFolders: Bool
  let showingInspector: Bool
  let foldersWidth: CGFloat
  let inspectorWidth: CGFloat
  let browserWidth: CGFloat
  let isCompact: Bool
  let listDensity: ListColumnDensity

  init(
    totalWidth: CGFloat,
    showFolders: Bool,
    showInspector: Bool,
    preferredCompactPane: FilesSidePane
  ) {
    let width = max(totalWidth, 0)
    self.totalWidth = width
    self.allowsAnySidePane = width >= 460
    self.allowsDualSidePanes = width >= 760
    self.isCompact = width < 960

    if !self.allowsAnySidePane {
      self.showingFolders = false
      self.showingInspector = false
    } else if self.allowsDualSidePanes {
      self.showingFolders = showFolders
      self.showingInspector = showInspector
    } else if showFolders && showInspector {
      self.showingFolders = (preferredCompactPane == .folders)
      self.showingInspector = (preferredCompactPane == .inspector)
    } else {
      self.showingFolders = showFolders
      self.showingInspector = showInspector
    }

    let resolvedFoldersWidth: CGFloat
    if !self.showingFolders {
      resolvedFoldersWidth = 0
    } else if width >= 1020 {
      resolvedFoldersWidth = 208
    } else if width >= 900 {
      resolvedFoldersWidth = 194
    } else {
      resolvedFoldersWidth = 182
    }
    self.foldersWidth = resolvedFoldersWidth

    let resolvedInspectorWidth: CGFloat
    if !self.showingInspector {
      resolvedInspectorWidth = 0
    } else if width >= 1060 {
      resolvedInspectorWidth = 284
    } else if width >= 920 {
      resolvedInspectorWidth = 260
    } else {
      resolvedInspectorWidth = 244
    }
    self.inspectorWidth = resolvedInspectorWidth

    let dividersWidth: CGFloat =
      (self.showingFolders ? 1 : 0) + (self.showingInspector ? 1 : 0)
    let remaining = max(
      0, width - resolvedFoldersWidth - resolvedInspectorWidth - dividersWidth)
    self.browserWidth = remaining

    if remaining >= 670 {
      self.listDensity = .full
    } else if remaining >= 505 {
      self.listDensity = .medium
    } else if remaining >= 340 {
      self.listDensity = .compact
    } else {
      self.listDensity = .ultraCompact
    }
  }

  func usesTwoRowToolbar(hasSelection: Bool) -> Bool {
    browserWidth < (hasSelection ? 885 : 690)
  }

  func toggledFolders(
    showFolders: inout Bool,
    showInspector: inout Bool,
    preferredCompactPane: inout FilesSidePane
  ) {
    if !allowsDualSidePanes && allowsAnySidePane {
      if showingFolders {
        showFolders = false
        showInspector = false
      } else {
        showFolders = true
        preferredCompactPane = .folders
      }
    } else {
      showFolders.toggle()
      if showFolders {
        preferredCompactPane = .folders
      }
    }
  }

  func toggledInspector(
    showFolders: inout Bool,
    showInspector: inout Bool,
    preferredCompactPane: inout FilesSidePane
  ) {
    if !allowsDualSidePanes && allowsAnySidePane {
      if showingInspector {
        showInspector = false
        showFolders = false
      } else {
        showInspector = true
        preferredCompactPane = .inspector
      }
    } else {
      showInspector.toggle()
      if showInspector {
        preferredCompactPane = .inspector
      }
    }
  }
}

struct FilesWorkspace: View {
  @Bindable var model: AppModel
  @AppStorage("foundation.files.viewMode") private var viewModeRaw = SharedFileViewMode.icons
    .rawValue
  @AppStorage("foundation.files.showFolders") private var showFolders = true
  @AppStorage("foundation.files.showInspector") private var showInspector = true
  @State private var preferredCompactPane: FilesSidePane = .inspector
  @State private var location: SharedFileLocation = .all
  @State private var search = ""
  @State private var sortField: SharedFileSortField = .date
  @State private var sortAscending = false
  @State private var showingUploadSheet = false
  @State private var importingQuickUpload = false
  @State private var sharingItem: SharedFileItem?
  @State private var deletingItem: SharedFileItem?
  @State private var uploading = false
  @State private var dropTargeted = false
  @State private var failure: String?

  private var viewMode: SharedFileViewMode {
    SharedFileViewMode(rawValue: viewModeRaw) ?? .icons
  }

  private var includeDeleted: Bool {
    location == .deleted
  }

  private var query: ReadQuery {
    ReadQuery(.files, archived: includeDeleted)
  }

  private var allLoadedItems: [SharedFileItem] {
    var items = SharedFileItem.items(from: model.resource(query).items)
    if let selectedID = model.selectedFileID,
      !items.contains(where: { $0.id == selectedID }),
      let single = model.resource(ReadQuery(.file, id: selectedID)).value,
      let parsed = SharedFileItem(single)
    {
      items.insert(parsed, at: 0)
    }
    return items
  }

  private var displayedItems: [SharedFileItem] {
    SharedFileItem.filtered(
      from: allLoadedItems.map(\.raw),
      location: location,
      search: search,
      sort: sortField,
      ascending: sortAscending,
      actorID: model.actor?.id,
      nameFor: model.name(for:)
    )
  }

  private var selectedItem: SharedFileItem? {
    guard let id = model.selectedFileID else { return nil }
    return displayedItems.first(where: { $0.id == id })
      ?? allLoadedItems.first(where: { $0.id == id })
  }

  private var totalDisplayedBytes: Int64 {
    displayedItems.reduce(0) { $0 + $1.size }
  }

  private var incompleteTransfers: [FileTransferJournal] {
    model.transferJournals.filter { !$0.complete }
  }

  var body: some View {
    GeometryReader { proxy in
      let metrics = FilesLayoutMetrics(
        totalWidth: proxy.size.width,
        showFolders: showFolders,
        showInspector: showInspector,
        preferredCompactPane: preferredCompactPane
      )
      HStack(spacing: 0) {
        if metrics.showingFolders {
          locationsSidebar(metrics: metrics)
            .frame(width: metrics.foldersWidth, height: proxy.size.height)
            .clipped()
          Divider()
        }
        VStack(spacing: 0) {
          finderToolbar(metrics: metrics)
          Divider()
          if let failure {
            ErrorNotice(message: failure)
              .padding(.horizontal, metrics.isCompact ? 12 : 16)
              .padding(.top, 10)
          }
          if !incompleteTransfers.isEmpty {
            interruptedTransfersBanner(metrics: metrics)
            Divider()
          }
          browserCanvas(metrics: metrics)
          Divider()
          finderStatusBar(metrics: metrics)
        }
        .frame(width: metrics.browserWidth, height: proxy.size.height)
        .clipped()

        if metrics.showingInspector {
          Divider()
          inspectorPane(metrics: metrics)
            .frame(width: metrics.inspectorWidth, height: proxy.size.height)
            .clipped()
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
    }
    .background(Color.workspaceCanvas)
    .fileImporter(
      isPresented: $importingQuickUpload,
      allowedContentTypes: [.item, .data, .content],
      allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls):
        Task { await uploadFiles(urls: urls) }
      case .failure(let error):
        failure = error.localizedDescription
      }
    }
    .sheet(isPresented: $showingUploadSheet) {
      UploadAndShareSheet(model: model) { uploaded in
        if let id = uploaded.id {
          model.selectedFileID = id
        }
        Task { await model.load(query, reset: true) }
      }
    }
    .sheet(item: $sharingItem) { item in
      ShareFileSheet(model: model, item: item) {
        Task { await model.load(query, reset: true) }
      }
    }
    .confirmationDialog(
      "Delete file bytes from Foundation?",
      isPresented: Binding(
        get: { deletingItem != nil },
        set: { if !$0 { deletingItem = nil } }
      ),
      presenting: deletingItem
    ) { item in
      Button("Delete \"\(item.name)\"", role: .destructive) {
        Task { await deleteFile(item) }
      }
      Button("Cancel", role: .cancel) { deletingItem = nil }
    } message: { item in
      Text(
        "Deletes stored content for \(item.name). Immutable attachment references and receipts remain."
      )
    }
    .task(id: [includeDeleted ? "deleted" : "active", model.selectedFileID ?? ""]) {
      var active: [ReadQuery] = [query]
      if let id = model.selectedFileID {
        active.append(ReadQuery(.file, id: id))
      }
      model.activeQueries = active
      await model.load(query)
      if let id = model.selectedFileID {
        await model.load(ReadQuery(.file, id: id))
      }
      do {
        try await model.refreshTransfers()
      } catch {
        failure = error.localizedDescription
      }
      if model.selectedFileID == nil, let first = displayedItems.first {
        model.selectedFileID = first.id
      }
    }
  }

  private func locationsSidebar(metrics: FilesLayoutMetrics) -> some View {
    VStack(alignment: .leading, spacing: metrics.isCompact ? 14 : 18) {
      HStack {
        Text("Files").font(.title3.bold())
        Spacer()
      }
      .padding(.horizontal, 12)
      .padding(.top, 14)

      ScrollView {
        VStack(alignment: .leading, spacing: metrics.isCompact ? 14 : 18) {
          sidebarSection(
            "Locations", locations: SharedFileLocation.primaryLocations, metrics: metrics)
          sidebarSection(
            "File Types", locations: SharedFileLocation.typeLocations, metrics: metrics)
          sidebarSection("Trash", locations: [.deleted], metrics: metrics)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .background(.background)
  }

  private func sidebarSection(
    _ title: String, locations: [SharedFileLocation], metrics: FilesLayoutMetrics
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title.uppercased())
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.bottom, 2)

      ForEach(locations) { loc in
        let selected = location == loc
        let count = countForLocation(loc)
        Button {
          location = loc
        } label: {
          HStack(spacing: 6) {
            Image(systemName: loc.symbol)
              .frame(width: 16)
              .foregroundStyle(selected ? Color.foundationAccent : .secondary)
            Text(loc.title)
              .font(metrics.isCompact ? .subheadline : .callout)
              .lineLimit(1)
            Spacer(minLength: 4)
            if let count, count > 0 {
              Text("\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
            }
          }
          .padding(.horizontal, 7)
          .padding(.vertical, 5)
          .background(
            selected ? Color.foundationAccent.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
          )
          .foregroundStyle(selected ? Color.foundationAccent : .primary)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(loc.title)
        .accessibilityIdentifier("files-location-\(loc.rawValue)")
      }
    }
  }

  private func countForLocation(_ loc: SharedFileLocation) -> Int? {
    if loc == .deleted && !includeDeleted {
      return nil
    }
    if loc != .deleted && includeDeleted {
      return allLoadedItems.filter { $0.matches(location: loc, actorID: model.actor?.id) }.count
    }
    return allLoadedItems.filter { $0.matches(location: loc, actorID: model.actor?.id) }.count
  }

  @ViewBuilder
  private func finderToolbar(metrics: FilesLayoutMetrics) -> some View {
    if metrics.usesTwoRowToolbar(hasSelection: selectedItem != nil) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          if metrics.allowsAnySidePane {
            toggleFoldersButton(metrics: metrics)
          }
          currentLocationControl(metrics: metrics)
          Spacer(minLength: 6)
          viewModePicker
          sortMenu
          if metrics.allowsAnySidePane {
            toggleInspectorButton(metrics: metrics)
          }
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            uploadMenu
            if let item = selectedItem {
              toolbarShareButton(for: item, iconOnly: false)
              toolbarCopyButton(for: item, iconOnly: false)
            }
            Spacer(minLength: 8)
            searchField(minWidth: 145, idealWidth: 190, maxWidth: 250)
          }
          HStack(spacing: 6) {
            uploadMenu
            if let item = selectedItem {
              toolbarShareButton(for: item, iconOnly: true)
              toolbarCopyButton(for: item, iconOnly: true)
            }
            searchField(minWidth: 120, idealWidth: 180, maxWidth: .infinity)
          }
          HStack(spacing: 6) {
            uploadMenu
            searchField(minWidth: 90, idealWidth: 140, maxWidth: .infinity)
          }
        }
      }
      .padding(.horizontal, metrics.isCompact ? 12 : 16)
      .padding(.vertical, 8)
      .background(.background)
    } else {
      HStack(spacing: 10) {
        if metrics.allowsAnySidePane {
          toggleFoldersButton(metrics: metrics)
        }
        currentLocationControl(metrics: metrics)

        Spacer(minLength: 8)

        viewModePicker
        sortMenu
        uploadMenu

        if let item = selectedItem {
          toolbarShareButton(for: item, iconOnly: false)
          toolbarCopyButton(for: item, iconOnly: false)
        }

        searchField(minWidth: 150, idealWidth: 190, maxWidth: 230)

        if metrics.allowsAnySidePane {
          toggleInspectorButton(metrics: metrics)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(.background)
    }
  }

  private func toggleFoldersButton(metrics: FilesLayoutMetrics) -> some View {
    Button {
      metrics.toggledFolders(
        showFolders: &showFolders,
        showInspector: &showInspector,
        preferredCompactPane: &preferredCompactPane
      )
    } label: {
      Image(systemName: "sidebar.left")
    }
    .controlSize(.small)
    .fixedSize()
    .help(metrics.showingFolders ? "Hide Smart Folders" : "Show Smart Folders")
    .accessibilityLabel(metrics.showingFolders ? "Hide Smart Folders" : "Show Smart Folders")
    .accessibilityIdentifier("files-toggle-folders")
  }

  private func toggleInspectorButton(metrics: FilesLayoutMetrics) -> some View {
    Button {
      metrics.toggledInspector(
        showFolders: &showFolders,
        showInspector: &showInspector,
        preferredCompactPane: &preferredCompactPane
      )
    } label: {
      Image(systemName: "sidebar.right")
    }
    .controlSize(.small)
    .fixedSize()
    .help(metrics.showingInspector ? "Hide Preview Inspector" : "Show Preview Inspector")
    .accessibilityLabel(
      metrics.showingInspector ? "Hide Preview Inspector" : "Show Preview Inspector"
    )
    .accessibilityIdentifier("files-toggle-inspector")
  }

  @ViewBuilder
  private func currentLocationControl(metrics: FilesLayoutMetrics) -> some View {
    if metrics.showingFolders {
      HStack(spacing: 6) {
        Image(systemName: location.symbol)
          .foregroundStyle(Color.foundationAccent)
        Text(location.title)
          .font(.headline)
          .lineLimit(1)
      }
      .accessibilityIdentifier("files-current-location")
    } else {
      Menu {
        Section("Locations") {
          ForEach(SharedFileLocation.primaryLocations) { loc in
            Button {
              location = loc
            } label: {
              Label(loc.title, systemImage: loc.symbol)
            }
          }
        }
        Section("File Types") {
          ForEach(SharedFileLocation.typeLocations) { loc in
            Button {
              location = loc
            } label: {
              Label(loc.title, systemImage: loc.symbol)
            }
          }
        }
        Divider()
        Button {
          location = .deleted
        } label: {
          Label(SharedFileLocation.deleted.title, systemImage: SharedFileLocation.deleted.symbol)
        }
      } label: {
        Label(location.title, systemImage: location.symbol)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
      }
      .controlSize(.small)
      .help("Switch smart folder (\(location.title))")
      .accessibilityIdentifier("files-location-menu")
    }
  }

  private var viewModePicker: some View {
    Picker(
      "View",
      selection: Binding(
        get: { viewMode },
        set: { viewModeRaw = $0.rawValue }
      )
    ) {
      ForEach(SharedFileViewMode.allCases) { mode in
        Image(systemName: mode.symbol)
          .help(mode.title)
          .tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .frame(width: 68)
    .fixedSize()
    .accessibilityIdentifier("files-view-mode")
  }

  private var sortMenu: some View {
    Menu {
      Picker("Sort By", selection: $sortField) {
        ForEach(SharedFileSortField.allCases) { field in
          Text(field.title).tag(field)
        }
      }
      Divider()
      Button {
        sortAscending = true
      } label: {
        Label(
          "Ascending",
          systemImage: sortAscending ? "checkmark" : ""
        )
      }
      Button {
        sortAscending = false
      } label: {
        Label(
          "Descending",
          systemImage: !sortAscending ? "checkmark" : ""
        )
      }
    } label: {
      Label("Sort", systemImage: "arrow.up.arrow.down")
    }
    .controlSize(.small)
    .fixedSize()
    .help("Sort shared files")
    .accessibilityIdentifier("files-sort-menu")
  }

  private var uploadMenu: some View {
    Menu {
      Button {
        importingQuickUpload = true
      } label: {
        Label("Upload Files...", systemImage: "arrow.up.doc")
      }
      Button {
        showingUploadSheet = true
      } label: {
        Label("Upload & Share with Agent or Team...", systemImage: "square.and.arrow.up")
      }
    } label: {
      Label(uploading ? "Uploading..." : "Upload", systemImage: "plus")
    } primaryAction: {
      importingQuickUpload = true
    }
    .controlSize(.small)
    .fixedSize()
    .disabled(uploading || !model.manualAvailable || model.writing || model.preview)
    .accessibilityIdentifier("files-upload-button")
  }

  @ViewBuilder
  private func toolbarShareButton(for item: SharedFileItem, iconOnly: Bool) -> some View {
    if iconOnly {
      Button {
        sharingItem = item
      } label: {
        Label("Share", systemImage: "square.and.arrow.up")
          .labelStyle(.iconOnly)
      }
      .controlSize(.small)
      .fixedSize()
      .disabled(!item.isReady || !model.manualAvailable || model.writing)
      .help("Send in 1:1/room chat, grant agent access, or publish to team")
      .accessibilityLabel("Share")
      .accessibilityIdentifier("files-toolbar-share")
    } else {
      Button {
        sharingItem = item
      } label: {
        Label("Share", systemImage: "square.and.arrow.up")
      }
      .controlSize(.small)
      .fixedSize()
      .disabled(!item.isReady || !model.manualAvailable || model.writing)
      .help("Send in 1:1/room chat, grant agent access, or publish to team")
      .accessibilityIdentifier("files-toolbar-share")
    }
  }

  @ViewBuilder
  private func toolbarCopyButton(for item: SharedFileItem, iconOnly: Bool) -> some View {
    if iconOnly {
      Button {
        copyToClipboard(item.referenceToken)
        model.showSuccess("Copied \(item.referenceToken) to clipboard.")
      } label: {
        Label("Copy @file", systemImage: "doc.on.doc")
          .labelStyle(.iconOnly)
      }
      .controlSize(.small)
      .fixedSize()
      .help("Copy \(item.referenceToken) to reference in Chat, Messages, Tasks, or Notes")
      .accessibilityLabel("Copy @file")
      .accessibilityIdentifier("files-toolbar-copy-ref")
    } else {
      Button {
        copyToClipboard(item.referenceToken)
        model.showSuccess("Copied \(item.referenceToken) to clipboard.")
      } label: {
        Label("Copy @file", systemImage: "doc.on.doc")
      }
      .controlSize(.small)
      .fixedSize()
      .help("Copy \(item.referenceToken) to reference in Chat, Messages, Tasks, or Notes")
      .accessibilityIdentifier("files-toolbar-copy-ref")
    }
  }

  private func searchField(minWidth: CGFloat, idealWidth: CGFloat, maxWidth: CGFloat) -> some View {
    TextField("Search", text: $search)
      .textFieldStyle(.roundedBorder)
      .frame(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth)
      .accessibilityIdentifier("files-search")
  }

  private func interruptedTransfersBanner(metrics: FilesLayoutMetrics) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(incompleteTransfers) { journal in
        let transferName =
          journal.declaration["name"]?.string ?? journal.file?["name"]?.string ?? journal.id
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
              .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
              Text("Interrupted transfer: \(transferName)")
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
              if let err = journal.failure {
                Text(err)
                  .font(.caption)
                  .foregroundStyle(.orange)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            Spacer(minLength: 8)
            reconcileTransferButton(journal)
          }
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
              VStack(alignment: .leading, spacing: 2) {
                Text("Interrupted transfer: \(transferName)")
                  .font(.callout.weight(.medium))
                  .fixedSize(horizontal: false, vertical: true)
                if let err = journal.failure {
                  Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
              }
            }
            reconcileTransferButton(journal)
          }
        }
      }
    }
    .padding(.horizontal, metrics.isCompact ? 12 : 16)
    .padding(.vertical, 10)
    .background(Color.orange.opacity(0.08))
    .accessibilityIdentifier("files-interrupted-transfers")
  }

  private func reconcileTransferButton(_ journal: FileTransferJournal) -> some View {
    Button("Reconcile") {
      Task {
        do {
          try await model.resumeTransfer(journal)
          await model.load(query, reset: true)
        } catch {
          failure = error.localizedDescription
        }
      }
    }
    .controlSize(.small)
    .fixedSize()
    .disabled(!model.manualAvailable || model.writing)
    .accessibilityIdentifier("files-reconcile-\(journal.id)")
  }

  @ViewBuilder
  private func browserCanvas(metrics: FilesLayoutMetrics) -> some View {
    ZStack {
      if model.resource(query).initialLoading {
        ProgressView("Loading shared files...")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if displayedItems.isEmpty {
        emptyState
      } else if viewMode == .icons {
        iconsGridView(metrics: metrics)
      } else {
        listTableView(metrics: metrics)
      }

      if dropTargeted {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(Color.foundationAccent, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
          .background(Color.foundationAccent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
          .overlay {
            Label("Drop files to upload to Foundation", systemImage: "arrow.up.doc.fill")
              .font(.title3.weight(.semibold))
              .foregroundStyle(Color.foundationAccent)
              .padding(18)
              .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
          }
          .padding(12)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
      handleDroppedFiles(providers)
    }
  }

  private var emptyState: some View {
    VStack(spacing: 12) {
      ContentUnavailableView(
        search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? (location == .deleted
            ? "No deleted file references" : "No shared files in \(location.title)")
          : "No files matching \"\(search)\"",
        systemImage: location.symbol,
        description: Text(
          location == .deleted
            ? "Deleted Foundation files retain their immutable IDs and receipts here."
            : "Drop files here or click Upload to store and share files across Messages, Tasks, Notes, and AI Chat."
        )
      )
      if location != .deleted && search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) {
            emptyUploadButtons
          }
          VStack(spacing: 8) {
            emptyUploadButtons
          }
        }
      }
    }
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var emptyUploadButtons: some View {
    Button {
      importingQuickUpload = true
    } label: {
      Label("Upload file...", systemImage: "arrow.up.doc")
    }
    .buttonStyle(.borderedProminent)
    .fixedSize()
    .disabled(uploading || !model.manualAvailable || model.writing || model.preview)

    Button {
      showingUploadSheet = true
    } label: {
      Label("Upload & Share...", systemImage: "square.and.arrow.up")
    }
    .fixedSize()
    .disabled(uploading || !model.manualAvailable || model.writing || model.preview)
  }

  private func iconsGridView(metrics: FilesLayoutMetrics) -> some View {
    ScrollView {
      LazyVGrid(
        columns: [
          GridItem(
            .adaptive(minimum: metrics.isCompact ? 132 : 138, maximum: 168),
            spacing: metrics.isCompact ? 12 : 16
          )
        ],
        alignment: .leading,
        spacing: metrics.isCompact ? 14 : 18
      ) {
        ForEach(displayedItems) { item in
          let isSelected = model.selectedFileID == item.id
          VStack(spacing: 8) {
            SharedFileThumbnail(model: model, item: item, size: 68)
            VStack(spacing: 3) {
              Text(item.name)
                .font(.callout.weight(isSelected ? .semibold : .regular))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(isSelected ? Color.white : .primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                  isSelected ? Color.foundationAccent : Color.clear,
                  in: RoundedRectangle(cornerRadius: 5)
                )
              Text(
                "\(item.formattedSize) · \(item.sharingLabel(actorID: model.actor?.id, nameFor: model.name(for:)))"
              )
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            }
          }
          .padding(10)
          .frame(maxWidth: .infinity)
          .background(
            isSelected ? Color.foundationAccent.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10)
          )
          .contentShape(RoundedRectangle(cornerRadius: 10))
          .onTapGesture {
            model.selectedFileID = item.id
          }
          .contextMenu { fileContextMenu(item) }
          .accessibilityIdentifier("file-tile-\(item.id)")
        }
      }
      .padding(metrics.isCompact ? 14 : 20)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      model.selectedFileID = nil
    }
  }

  private func listTableView(metrics: FilesLayoutMetrics) -> some View {
    let density = metrics.listDensity
    let showDate = density == .full || density == .medium
    let showKind = density == .full
    let showAccess = density != .ultraCompact
    let horizontalPad: CGFloat = metrics.isCompact ? 12 : 16
    let columnSpacing: CGFloat = metrics.isCompact ? 10 : 12
    let dateWidth: CGFloat = density == .full ? 128 : 122
    let sizeWidth: CGFloat = density == .full ? 76 : 70
    let kindWidth: CGFloat = 118
    let accessWidth: CGFloat = density == .full ? 114 : (density == .medium ? 98 : 82)

    return VStack(spacing: 0) {
      HStack(spacing: columnSpacing) {
        sortableHeader("Name", field: .name)
          .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
        if showDate {
          sortableHeader("Date Added", field: .date)
            .frame(width: dateWidth, alignment: .leading)
        }
        sortableHeader("Size", field: .size)
          .frame(width: sizeWidth, alignment: .trailing)
        if showKind {
          sortableHeader("Kind", field: .kind)
            .frame(width: kindWidth, alignment: .leading)
        }
        if showAccess {
          Text("Access")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: accessWidth, alignment: .leading)
        }
      }
      .padding(.horizontal, horizontalPad)
      .padding(.vertical, 7)
      .background(.background)
      Divider()

      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
            let isSelected = model.selectedFileID == item.id
            let accessLabel = item.sharingLabel(
              actorID: model.actor?.id, nameFor: model.name(for:))
            HStack(spacing: columnSpacing) {
              HStack(spacing: 8) {
                SharedFileThumbnail(
                  model: model, item: item, size: 22, allowRemotePreview: false)
                VStack(alignment: .leading, spacing: 1) {
                  Text(item.name)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                  if !showDate {
                    Text(
                      showAccess
                        ? "\(formattedDate(item.effectiveTimestamp)) · \(item.kindDescription)"
                        : "\(item.kindDescription) · \(accessLabel)"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                  }
                }
              }
              .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)

              if showDate {
                Text(formattedDate(item.effectiveTimestamp))
                  .font(.caption)
                  .foregroundStyle(isSelected ? .primary : .secondary)
                  .lineLimit(1)
                  .frame(width: dateWidth, alignment: .leading)
              }

              Text(item.formattedSize)
                .font(.caption.monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: sizeWidth, alignment: .trailing)

              if showKind {
                Text(item.kindDescription)
                  .font(.caption)
                  .foregroundStyle(isSelected ? .primary : .secondary)
                  .lineLimit(1)
                  .frame(width: kindWidth, alignment: .leading)
              }

              if showAccess {
                Text(accessLabel)
                  .font(.caption)
                  .foregroundStyle(item.teamReadable ? Color.foundationAccent : .secondary)
                  .lineLimit(1)
                  .frame(width: accessWidth, alignment: .leading)
              }
            }
            .padding(.horizontal, horizontalPad)
            .padding(.vertical, 7)
            .background(
              isSelected
                ? Color.foundationAccent.opacity(0.16)
                : (index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.025))
            )
            .contentShape(Rectangle())
            .onTapGesture {
              model.selectedFileID = item.id
            }
            .contextMenu { fileContextMenu(item) }
            .accessibilityIdentifier("file-row-\(item.id)")
          }
        }
      }
    }
  }

  private func sortableHeader(_ title: String, field: SharedFileSortField) -> some View {
    Button {
      if sortField == field {
        sortAscending.toggle()
      } else {
        sortField = field
        sortAscending = (field == .name || field == .kind)
      }
    } label: {
      HStack(spacing: 4) {
        Text(title)
          .lineLimit(1)
        if sortField == field {
          Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
            .font(.caption2)
        }
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(sortField == field ? .primary : .secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func finderStatusBar(metrics: FilesLayoutMetrics) -> some View {
    HStack(spacing: 8) {
      Text(
        "\(displayedItems.count) item\(displayedItems.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: totalDisplayedBytes, countStyle: .file))"
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: true, vertical: false)

      if let selectedItem {
        Text("· \"\(selectedItem.name)\" selected")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }

      Spacer(minLength: 4)

      if model.resource(query).nextCursor != nil {
        Button("Load more") {
          Task { await model.load(query, more: true) }
        }
        .controlSize(.small)
        .fixedSize()
      }
    }
    .padding(.horizontal, metrics.isCompact ? 12 : 16)
    .padding(.vertical, 6)
    .background(.background)
  }

  @ViewBuilder
  private func inspectorPane(metrics: FilesLayoutMetrics) -> some View {
    let inset: CGFloat = metrics.isCompact ? 14 : 18
    ScrollView {
      if let item = selectedItem {
        VStack(alignment: .leading, spacing: metrics.isCompact ? 14 : 18) {
          VStack(spacing: 8) {
            SharedFileThumbnail(model: model, item: item, size: metrics.isCompact ? 76 : 96)
            Text(item.name)
              .font(.headline)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
            Text("\(item.kindDescription) — \(item.formattedSize)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 4)

          if let attachment = item.attachment {
            AttachmentDownload(model: model, file: attachment)
          } else {
            Label("Content deleted; immutable reference retained", systemImage: "trash")
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          VStack(alignment: .leading, spacing: 8) {
            if item.isReady {
              Button {
                sharingItem = item
              } label: {
                Label("Share in Messages...", systemImage: "square.and.arrow.up")
                  .lineLimit(1)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
              .disabled(!model.manualAvailable || model.writing)
              .help("Share in Messages, grant agent access, or publish to team")
              .accessibilityIdentifier("files-inspector-share")
            }

            Button {
              copyToClipboard(item.referenceToken)
              model.showSuccess("Copied \(item.referenceToken) to clipboard.")
            } label: {
              Label("Copy @file Reference", systemImage: "doc.on.doc")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .controlSize(.small)
            .help("Copy \(item.referenceToken)")
            .accessibilityIdentifier("files-inspector-copy-ref")

            if model.actor?.founder == true {
              Button {
                model.referenceFileInChat(item)
              } label: {
                Label("Reference in AI Chat", systemImage: "sparkles")
                  .lineLimit(1)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .controlSize(.small)
              .accessibilityIdentifier("files-inspector-reference-chat")
            }
          }

          Divider()

          VStack(alignment: .leading, spacing: 8) {
            Text("Information")
              .font(.subheadline.weight(.semibold))
            LabeledContent("Kind", value: item.kindDescription)
            LabeledContent("Size", value: item.formattedSize)
            LabeledContent(
              "Access",
              value: item.sharingLabel(actorID: model.actor?.id, nameFor: model.name(for:)))
            LabeledContent("Owner") {
              EntityLink(item.ownerID)
            }
            if !item.transferTo.isEmpty {
              LabeledContent("Recipient") {
                EntityLink(item.transferTo)
              }
            }
            if item.createdAt > 0 {
              EntityTimestamp(seconds: item.createdAt, label: "Added")
            }
            if item.publishedAt > 0 {
              EntityTimestamp(seconds: item.publishedAt, label: "Published")
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("Reference")
                .foregroundStyle(.secondary)
              Text(item.referenceToken)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !item.sha256.isEmpty {
              LabeledContent("SHA-256") {
                Text(String(item.sha256.prefix(12)) + "…")
                  .font(.caption.monospaced())
                  .help(item.sha256)
                  .textSelection(.enabled)
              }
            }
          }
          .font(.caption)

          if item.ownerID == model.actor?.id && !item.isDeleted {
            Divider()
            Button(role: .destructive) {
              deletingItem = item
            } label: {
              Label("Delete Stored Bytes...", systemImage: "trash")
                .lineLimit(1)
            }
            .controlSize(.small)
            .disabled(!model.manualAvailable || model.writing)
            .accessibilityIdentifier("files-inspector-delete")
          }

          Divider()
          JSONInspector(value: item.raw, title: "Raw metadata")
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ContentUnavailableView(
          "No File Selected",
          systemImage: "doc.text.magnifyingglass",
          description: Text(
            "Select a file to preview, download, share in a room, or copy its @file reference."
          )
        )
        .padding(inset)
        .frame(maxWidth: .infinity, minHeight: 320)
      }
    }
    .background(.background)
    .accessibilityIdentifier("files-inspector-pane")
  }

  @ViewBuilder
  private func fileContextMenu(_ item: SharedFileItem) -> some View {
    if item.isReady {
      Button {
        sharingItem = item
      } label: {
        Label("Share...", systemImage: "square.and.arrow.up")
      }
      .disabled(!model.manualAvailable || model.writing)
    }

    Button {
      copyToClipboard(item.referenceToken)
      model.showSuccess("Copied \(item.referenceToken) to clipboard.")
    } label: {
      Label("Copy @file Reference", systemImage: "doc.on.doc")
    }

    Button {
      copyToClipboard(item.markdownReference)
      model.showSuccess("Copied Markdown reference to clipboard.")
    } label: {
      Label("Copy Markdown Embed", systemImage: "curlybraces")
    }

    if model.actor?.founder == true {
      Button {
        model.referenceFileInChat(item)
      } label: {
        Label("Reference in AI Chat", systemImage: "sparkles")
      }
    }

    if item.ownerID == model.actor?.id && !item.isDeleted {
      Divider()
      Button(role: .destructive) {
        deletingItem = item
      } label: {
        Label("Delete Content...", systemImage: "trash")
      }
      .disabled(!model.manualAvailable || model.writing)
    }
  }

  private func formattedDate(_ seconds: Int64) -> String {
    guard seconds > 0 else { return "—" }
    return Date(timeIntervalSince1970: TimeInterval(seconds))
      .formatted(date: .abbreviated, time: .shortened)
  }

  private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
    guard model.manualAvailable, !model.writing, !model.preview else { return false }
    var accepted = false
    for provider in providers
    where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      accepted = true
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let resolved: URL?
        if let data = item as? Data {
          resolved = URL(dataRepresentation: data, relativeTo: nil)
        } else if let url = item as? URL {
          resolved = url
        } else {
          resolved = nil
        }
        guard let url = resolved else { return }
        Task { @MainActor in
          await uploadFiles(urls: [url])
        }
      }
    }
    return accepted
  }

  private func uploadFiles(urls: [URL]) async {
    guard !urls.isEmpty else { return }
    uploading = true
    failure = nil
    defer { uploading = false }
    var lastUploadedID: String?
    for url in urls {
      let mediaType =
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
        ?? "application/octet-stream"
      do {
        let uploaded = try await model.uploadFile(source: url, mediaType: mediaType)
        lastUploadedID = uploaded.id
      } catch {
        failure = error.localizedDescription
        break
      }
    }
    await model.load(query, reset: true)
    if let lastUploadedID {
      model.selectedFileID = lastUploadedID
      model.showSuccess("Uploaded to Files.")
    }
  }

  private func deleteFile(_ item: SharedFileItem) async {
    deletingItem = nil
    failure = nil
    do {
      _ = try await model.perform(
        .init(
          .fileDelete,
          target: item.id,
          body: .object(["reason": .string("explicit owner-requested content deletion")]),
          revision: item.revision))
      await model.load(query, reset: true)
    } catch {
      failure = error.localizedDescription
    }
  }
}

private struct UploadAndShareSheet: View {
  let model: AppModel
  let onUploaded: (JSONValue) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var shareTarget = "private"
  @State private var agentID = ""
  @State private var roomChoice = ""
  @State private var note = ""
  @State private var deleteAfterDownload = false
  @State private var importing = false
  @State private var uploading = false
  @State private var failure: String?

  var body: some View {
    NavigationStack {
      Form {
        Section("Destination & Sharing") {
          Picker("Visibility", selection: $shareTarget) {
            Text("Keep Private (share later)").tag("private")
            Text("Publish to Entire Team").tag("team")
            Text("Send in Conversation Room").tag("room")
            Text("Direct Private Transfer to Agent").tag("transfer")
          }

          if shareTarget == "room" {
            Picker("Conversation", selection: $roomChoice) {
              Text("Choose room...").tag("")
              ForEach(model.rooms()) { room in
                Text(
                  "\(room.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))) (\(room.kind))"
                )
                .tag(room.id)
              }
            }
            TextField("Optional message...", text: $note, axis: .vertical)
              .lineLimit(1...3)
          } else if shareTarget == "transfer" {
            Picker("Recipient Agent", selection: $agentID) {
              Text("Choose agent...").tag("")
              ForEach(model.messageRecipients, id: \.id) { agent in
                Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
              }
            }
            Toggle("Auto-delete after recipient downloads", isOn: $deleteAfterDownload)
          }
        }

        if let failure {
          Section {
            Label(failure, systemImage: "exclamationmark.triangle")
              .foregroundStyle(.orange)
          }
        }

        Section {
          Button {
            importing = true
          } label: {
            Label(
              uploading ? "Uploading..." : "Choose File & Upload...",
              systemImage: "arrow.up.doc.fill"
            )
          }
          .buttonStyle(.borderedProminent)
          .disabled(
            uploading || !model.manualAvailable || model.writing || model.preview
              || (shareTarget == "room" && roomChoice.isEmpty)
              || (shareTarget == "transfer" && agentID.isEmpty)
          )
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Upload & Share File")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
      .fileImporter(
        isPresented: $importing,
        allowedContentTypes: [.item, .data, .content],
        allowsMultipleSelection: false
      ) { result in
        switch result {
        case .failure(let error):
          failure = error.localizedDescription
        case .success(let urls):
          guard let source = urls.first else { return }
          Task { await performUpload(source: source) }
        }
      }
      .task {
        await model.load(ReadQuery(.rooms))
        if roomChoice.isEmpty, let first = model.rooms().first {
          roomChoice = first.id
        }
      }
    }
    .frame(minWidth: 460, idealWidth: 520, minHeight: 320, idealHeight: 380)
  }

  private func performUpload(source: URL) async {
    uploading = true
    failure = nil
    defer { uploading = false }
    let mediaType =
      UTType(filenameExtension: source.pathExtension)?.preferredMIMEType
      ?? "application/octet-stream"
    do {
      let recipient = shareTarget == "transfer" ? agentID : ""
      let remove = shareTarget == "transfer" && deleteAfterDownload
      var uploaded = try await model.uploadFile(
        source: source, mediaType: mediaType, recipient: recipient, deleteAfterDownload: remove)
      if shareTarget == "team", let id = uploaded.id {
        let proposal = try await model.perform(
          .init(
            .filePublish,
            target: id,
            body: .object([
              "reason": .string("explicitly publish reviewed non-secret content to the team")
            ]),
            revision: uploaded["revision"]?.integer))
        if let updated = proposal.result {
          uploaded = updated
        }
      } else if shareTarget == "room", let item = SharedFileItem(uploaded) {
        try await model.sendFileToRoom(item, roomID: roomChoice, message: note)
      }
      onUploaded(uploaded)
      dismiss()
    } catch {
      failure = error.localizedDescription
    }
  }
}
