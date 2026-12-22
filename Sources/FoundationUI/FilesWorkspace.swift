import AppKit
import FoundationCore
import FoundationMedia
import SwiftUI
import UniformTypeIdentifiers

struct FilesWorkspace: View {
  @Bindable var model: AppModel
  @AppStorage("foundation.files.viewMode") private var viewModeRaw = SharedFileViewMode.icons
    .rawValue
  @AppStorage("foundation.files.showInspector") private var showInspector = true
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
  @State private var retryFailures: [String: String] = [:]
  @State private var reconcilingJournalID: String?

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
    InterruptedTransferPresentation.filteredFileItems(
      from: allLoadedItems,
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

  private var incompleteTransferEntries: [InterruptedTransferPresentation.RowEntry] {
    InterruptedTransferPresentation.entries(
      for: model.transferJournals,
      retryFailures: retryFailures
    )
  }

  private var canReconcileTransfers: Bool {
    model.manualAvailable && !model.writing && !model.preview && reconcilingJournalID == nil
  }

  private var reconcileDisabledNotice: String? {
    guard !canReconcileTransfers, !model.writing, reconcilingJournalID == nil else { return nil }
    return InterruptedTransferPresentation.reconcileDisabledNotice(
      preview: model.preview,
      connected: model.connected,
      actorMode: model.actor?.mode
    )
  }

  var body: some View {
    HStack(spacing: 0) {
      locationsSidebar
      Divider()
      VStack(spacing: 0) {
        finderToolbar
        Divider()
        if let failure {
          ErrorNotice(message: InterruptedTransferPresentation.sanitizeErrorText(failure))
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
        if !incompleteTransferEntries.isEmpty {
          interruptedTransfersBanner
          Divider()
        }
        browserCanvas
        Divider()
        finderStatusBar
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      if showInspector {
        Divider()
        inspectorPane
      }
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
        failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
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
      ShareFileSheet(
        model: model,
        item: InterruptedTransferPresentation.safeDisplayFileItem(for: item)
      ) {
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
      Button(
        InterruptedTransferPresentation.deleteConfirmationButtonTitle(for: item),
        role: .destructive
      ) {
        Task { await deleteFile(item) }
      }
      Button("Cancel", role: .cancel) { deletingItem = nil }
    } message: { item in
      Text(InterruptedTransferPresentation.deleteConfirmationMessage(for: item))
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
        failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
      }
      if model.selectedFileID == nil, let first = displayedItems.first {
        model.selectedFileID = first.id
      }
    }
  }

  private var locationsSidebar: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("Files").font(.title2.bold())
        Spacer()
      }
      .padding(.horizontal, 14)
      .padding(.top, 16)

      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          sidebarSection("Locations", locations: SharedFileLocation.primaryLocations)
          sidebarSection("File Types", locations: SharedFileLocation.typeLocations)
          sidebarSection("Trash", locations: [.deleted])
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
      }
    }
    .frame(minWidth: 195, idealWidth: 215, maxWidth: 245)
    .background(.background)
  }

  private func sidebarSection(_ title: String, locations: [SharedFileLocation]) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title.uppercased())
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)

      ForEach(locations) { loc in
        let selected = location == loc
        let count = countForLocation(loc)
        Button {
          location = loc
        } label: {
          HStack(spacing: 8) {
            Image(systemName: loc.symbol)
              .frame(width: 18)
              .foregroundStyle(selected ? Color.foundationAccent : .secondary)
            Text(loc.title)
              .font(.callout)
              .lineLimit(1)
            Spacer(minLength: 4)
            if let count, count > 0 {
              Text("\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 6)
          .background(
            selected ? Color.foundationAccent.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
          )
          .foregroundStyle(selected ? Color.foundationAccent : .primary)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

  private var finderToolbar: some View {
    HStack(spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: location.symbol)
          .foregroundStyle(Color.foundationAccent)
        Text(location.title)
          .font(.headline)
          .lineLimit(1)
      }

      Spacer(minLength: 8)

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
      .frame(width: 72)
      .accessibilityIdentifier("files-view-mode")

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
      .help("Sort shared files")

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
      .disabled(uploading || !model.manualAvailable || model.writing || model.preview)
      .accessibilityIdentifier("files-upload-button")

      if let item = selectedItem {
        Button {
          sharingItem = item
        } label: {
          Label("Share", systemImage: "square.and.arrow.up")
        }
        .controlSize(.small)
        .disabled(!item.isReady || !model.manualAvailable || model.writing)
        .help("Send in 1:1/room chat, grant agent access, or publish to team")

        Button {
          copyToClipboard(item.referenceToken)
          model.showSuccess("Copied \(item.referenceToken) to clipboard.")
        } label: {
          Label("Copy @file", systemImage: "doc.on.doc")
        }
        .controlSize(.small)
        .help("Copy \(item.referenceToken) to reference in Chat, Messages, Tasks, or Notes")
      }

      TextField("Search", text: $search)
        .textFieldStyle(.roundedBorder)
        .frame(minWidth: 150, idealWidth: 190, maxWidth: 230)
        .accessibilityIdentifier("files-search")

      Button {
        showInspector.toggle()
      } label: {
        Image(systemName: "sidebar.right")
      }
      .controlSize(.small)
      .help(showInspector ? "Hide Preview Inspector" : "Show Preview Inspector")
      .accessibilityIdentifier("files-toggle-inspector")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.background)
  }

  private var interruptedTransfersBanner: some View {
    ViewThatFits(in: .vertical) {
      interruptedTransfersList
      ScrollView(.vertical) {
        interruptedTransfersList
      }
      .frame(maxHeight: 240)
    }
    .background(Color.orange.opacity(0.08))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("files-interrupted-transfers-banner")
  }

  private var interruptedTransfersList: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let disabledNotice = reconcileDisabledNotice {
        Label(disabledNotice, systemImage: "lock.fill")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("files-interrupted-disabled-notice")
      }
      ForEach(Array(incompleteTransferEntries.enumerated()), id: \.element.id) { index, entry in
        let presentation = entry.presentation
        let buttonTitle = presentation.direction.reconcileButtonTitle
        let hint = InterruptedTransferPresentation.reconcileAccessibilityHint(
          for: presentation,
          canReconcile: canReconcileTransfers,
          preview: model.preview,
          writing: model.writing || reconcilingJournalID != nil
        )
        HStack(alignment: .center, spacing: 12) {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Label(
                presentation.direction.badgeTitle,
                systemImage: presentation.direction.symbolName
              )
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.orange)
              .padding(.horizontal, 8)
              .padding(.vertical, 2)
              .background(Color.orange.opacity(0.16), in: Capsule())

              Text(presentation.displayTitle)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(presentation.fullFileName)
            }
            Text(presentation.reason)
              .font(.caption)
              .foregroundStyle(presentation.hasRecordedFailure ? .orange : .secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityElement(children: .ignore)
          .accessibilityAddTraits(.isStaticText)
          .accessibilityLabel(presentation.accessibilitySummaryLabel)
          .accessibilityIdentifier("files-interrupted-summary-\(index)")

          Button(buttonTitle) {
            Task { await reconcile(entry.journal) }
          }
          .controlSize(.small)
          .fixedSize()
          .disabled(!canReconcileTransfers)
          .accessibilityLabel(presentation.reconcileAccessibilityLabel)
          .accessibilityHint(hint)
          .accessibilityInputLabels([
            buttonTitle,
            "Reconcile",
            presentation.reconcileAccessibilityLabel,
          ])
          .help(presentation.reconcileAccessibilityLabel)
          .accessibilityIdentifier("files-interrupted-reconcile-\(index)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-interrupted-row-\(index)")
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private func reconcile(_ journal: FileTransferJournal) async {
    guard reconcilingJournalID == nil else { return }
    reconcilingJournalID = journal.id
    defer { reconcilingJournalID = nil }
    failure = nil
    retryFailures.removeValue(forKey: journal.id)
    do {
      try await model.resumeTransfer(journal)
      retryFailures.removeValue(forKey: journal.id)
      failure = nil
      await model.load(query, reset: true)
    } catch {
      let safeMessage = InterruptedTransferPresentation.sanitizeErrorText(
        error.localizedDescription)
      retryFailures[journal.id] = safeMessage
      failure = safeMessage
    }
  }

  @ViewBuilder
  private var browserCanvas: some View {
    ZStack {
      if model.resource(query).initialLoading {
        ProgressView("Loading shared files...")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if displayedItems.isEmpty {
        emptyState
      } else if viewMode == .icons {
        iconsGridView
      } else {
        listTableView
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
        HStack(spacing: 10) {
          Button {
            importingQuickUpload = true
          } label: {
            Label("Upload file...", systemImage: "arrow.up.doc")
          }
          .buttonStyle(.borderedProminent)
          .disabled(uploading || !model.manualAvailable || model.writing || model.preview)

          Button {
            showingUploadSheet = true
          } label: {
            Label("Upload & Share...", systemImage: "square.and.arrow.up")
          }
          .disabled(uploading || !model.manualAvailable || model.writing || model.preview)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var iconsGridView: some View {
    ScrollView {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 138, maximum: 168), spacing: 16)],
        alignment: .leading,
        spacing: 18
      ) {
        ForEach(displayedItems) { item in
          let isSelected = model.selectedFileID == item.id
          let displayItem = InterruptedTransferPresentation.safeDisplayFileItem(for: item)
          let compactSafeName = InterruptedTransferPresentation.sanitizeFileNameString(item.name)
          VStack(spacing: 8) {
            SharedFileThumbnail(model: model, item: displayItem, size: 68)
            VStack(spacing: 3) {
              Text(compactSafeName)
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
            if !showInspector { showInspector = true }
          }
          .contextMenu { fileContextMenu(item) }
          .accessibilityIdentifier("file-tile-\(item.id)")
        }
      }
      .padding(20)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      model.selectedFileID = nil
    }
  }

  private var listTableView: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        sortableHeader("Name", field: .name)
          .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
        sortableHeader("Date Added", field: .date)
          .frame(width: 135, alignment: .leading)
        sortableHeader("Size", field: .size)
          .frame(width: 85, alignment: .trailing)
        sortableHeader("Kind", field: .kind)
          .frame(width: 130, alignment: .leading)
        Text("Access")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(width: 140, alignment: .leading)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 7)
      .background(.background)
      Divider()

      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
            let isSelected = model.selectedFileID == item.id
            let displayItem = InterruptedTransferPresentation.safeDisplayFileItem(for: item)
            let compactSafeName = InterruptedTransferPresentation.sanitizeFileNameString(item.name)
            let safeKind = InterruptedTransferPresentation.safeKindDescription(for: item)
            HStack(spacing: 12) {
              HStack(spacing: 8) {
                SharedFileThumbnail(
                  model: model, item: displayItem, size: 22, allowRemotePreview: false)
                Text(compactSafeName)
                  .font(.callout.weight(isSelected ? .medium : .regular))
                  .lineLimit(1)
              }
              .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

              Text(formattedDate(item.effectiveTimestamp))
                .font(.caption)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 135, alignment: .leading)

              Text(item.formattedSize)
                .font(.caption.monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 85, alignment: .trailing)

              Text(safeKind)
                .font(.caption)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 130, alignment: .leading)

              Text(item.sharingLabel(actorID: model.actor?.id, nameFor: model.name(for:)))
                .font(.caption)
                .foregroundStyle(item.teamReadable ? Color.foundationAccent : .secondary)
                .lineLimit(1)
                .frame(width: 140, alignment: .leading)
            }
            .padding(.horizontal, 16)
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

  private var finderStatusBar: some View {
    HStack(spacing: 12) {
      Text(
        "\(displayedItems.count) item\(displayedItems.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: totalDisplayedBytes, countStyle: .file))"
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      if let selectedItem {
        Text(
          "· \"\(InterruptedTransferPresentation.sanitizeFileNameString(selectedItem.name))\" selected"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      }

      Spacer()

      if model.resource(query).nextCursor != nil {
        Button("Load more") {
          Task { await model.load(query, more: true) }
        }
        .controlSize(.small)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 6)
    .background(.background)
  }

  @ViewBuilder
  private var inspectorPane: some View {
    ScrollView {
      if let item = selectedItem {
        let displayItem = InterruptedTransferPresentation.safeDisplayFileItem(for: item)
        let fullSafeName = InterruptedTransferPresentation.sanitizeFullFileNameString(item.name)
        let safeKind = InterruptedTransferPresentation.safeKindDescription(
          for: item, fullSafeName: fullSafeName)
        VStack(alignment: .leading, spacing: 18) {
          VStack(spacing: 10) {
            SharedFileThumbnail(model: model, item: displayItem, size: 96)
            Text(fullSafeName)
              .font(.headline)
              .multilineTextAlignment(.center)
              .textSelection(.enabled)
            Text("\(safeKind) — \(item.formattedSize)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 6)

          if let attachment = item.attachment {
            AttachmentDownload(
              model: model,
              file: attachment,
              displayName: fullSafeName,
              sanitizeError: InterruptedTransferPresentation.sanitizeErrorText
            )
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
                Label("Share in Messages / Agent / Team...", systemImage: "square.and.arrow.up")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
              .disabled(!model.manualAvailable || model.writing)
            }

            Button {
              copyToClipboard(item.referenceToken)
              model.showSuccess("Copied \(item.referenceToken) to clipboard.")
            } label: {
              Label("Copy \(item.referenceToken)", systemImage: "doc.on.doc")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .controlSize(.small)

            if model.actor?.founder == true {
              Button {
                model.referenceFileInChat(item)
              } label: {
                Label("Reference in AI Chat", systemImage: "sparkles")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .controlSize(.small)
            }
          }

          Divider()

          VStack(alignment: .leading, spacing: 8) {
            Text("Information")
              .font(.subheadline.weight(.semibold))
            LabeledContent("Kind", value: safeKind)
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
            LabeledContent("Reference") {
              Text(item.referenceToken)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            }
            if !item.sha256.isEmpty {
              LabeledContent("SHA-256") {
                Text(String(item.sha256.prefix(16)) + "…")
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
            }
            .controlSize(.small)
            .disabled(!model.manualAvailable || model.writing)
          }

          Divider()
          JSONInspector(
            value: InterruptedTransferPresentation.redactedFileRecordForDisplay(item.raw),
            title: "Raw metadata")
        }
        .padding(18)
      } else {
        ContentUnavailableView(
          "No File Selected",
          systemImage: "doc.text.magnifyingglass",
          description: Text(
            "Select a file to preview, download, share in a room, or copy its @file reference."
          )
        )
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 320)
      }
    }
    .frame(minWidth: 255, idealWidth: 285, maxWidth: 320)
    .background(.background)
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
        failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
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
      failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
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
            Label(
              InterruptedTransferPresentation.sanitizeErrorText(failure),
              systemImage: "exclamationmark.triangle"
            )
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
          failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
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
      failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
    }
  }
}
