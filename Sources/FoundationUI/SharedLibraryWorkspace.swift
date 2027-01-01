import FoundationCore
import FoundationMedia
import SwiftUI

struct SharedLibraryWorkspace: View {
  let model: AppModel
  var files: Bool
  @State private var kind = ""
  @State private var archived = false
  @State private var failure: String?
  @State private var retryFailures: [String: String] = [:]
  @State private var reconcilingJournalID: String?
  private var query: ReadQuery {
    files
      ? ReadQuery(.files, archived: archived)
      : ReadQuery(.publications, archived: archived, publicationKind: kind)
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
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: files ? "Files" : "Diaries, skills & ideas") {
          if !files {
            ManualButton(
              title: "New publication", symbol: "plus", model: model,
              request: .init(.publicationCreate))
          }
        }
        HStack {
          if !files {
            Picker("Kind", selection: $kind) {
              Text("All kinds").tag("")
              ForEach(["diary", "skill", "idea"], id: \.self) {
                Text($0.capitalized).tag($0)
              }
            }.frame(maxWidth: 240)
          }
          Toggle(
            files ? "Include deleted references" : "Include archived publications", isOn: $archived)
        }
        if let failure {
          ErrorNotice(
            message: files ? InterruptedTransferPresentation.sanitizeErrorText(failure) : failure)
        }
        if files {
          WorkspaceCard {
            Text("Upload").font(.headline)
            FileUploadPanel(
              model: model,
              sanitizeError: InterruptedTransferPresentation.sanitizeErrorText
            ) { _ in Task { await model.load(query, reset: true) } }
          }
          if !incompleteTransferEntries.isEmpty {
            WorkspaceCard {
              HStack {
                Text("Interrupted transfers").font(.headline)
                Spacer()
                Text("\(incompleteTransferEntries.count)")
                  .font(.caption.weight(.semibold).monospacedDigit())
                  .foregroundStyle(.orange)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 2)
                  .background(Color.orange.opacity(0.14), in: Capsule())
              }
              if let disabledNotice = reconcileDisabledNotice {
                Label(disabledNotice, systemImage: "lock.fill")
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.secondary)
                  .accessibilityIdentifier("shared-library-interrupted-disabled-notice")
              }
              ForEach(Array(incompleteTransferEntries.enumerated()), id: \.element.id) {
                index, entry in
                let presentation = entry.presentation
                let buttonTitle = presentation.direction.sharedLibraryReconcileButtonTitle
                let hint = InterruptedTransferPresentation.reconcileAccessibilityHint(
                  for: presentation,
                  canReconcile: canReconcileTransfers,
                  preview: model.preview,
                  writing: model.writing || reconcilingJournalID != nil
                )
                VStack(alignment: .leading, spacing: 8) {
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
                  .accessibilityIdentifier("shared-library-interrupted-summary-\(index)")

                  Button(buttonTitle) {
                    Task { await reconcile(entry.journal) }
                  }
                  .controlSize(.small)
                  .disabled(!canReconcileTransfers)
                  .accessibilityLabel(presentation.reconcileAccessibilityLabel)
                  .accessibilityHint(hint)
                  .accessibilityInputLabels([
                    buttonTitle,
                    "Reconcile",
                    presentation.reconcileAccessibilityLabel,
                  ])
                  .help(presentation.reconcileAccessibilityLabel)
                  .accessibilityIdentifier("shared-library-interrupted-reconcile-\(index)")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("shared-library-interrupted-row-\(index)")
              }
            }
          }
        }
        ResourceContent(state: model.resource(query)) { _ in
          let visibleItems = model.resource(query).items.filter { item in
            files ? SharedFileItem.isUserSharedFile(item) : (item["kind"]?.string != "file")
          }
          ForEach(visibleItems, id: \.id) { item in
            WorkspaceCard {
              if files {
                let fullSafeName = InterruptedTransferPresentation.sanitizeFullFileNameString(
                  item["name"]?.string ?? "")
                Text(fullSafeName).font(.headline)
                EntityTimestamp(seconds: item["created_at"]?.integer, label: "Uploaded")
                LabeledContent("Owner") { EntityLink(item["owner_id"]?.string) }.font(.caption)
                SharedFileActions(
                  model: model,
                  file: item,
                  displayName: fullSafeName,
                  sanitizeError: InterruptedTransferPresentation.sanitizeErrorText
                )
                JSONInspector(
                  value: InterruptedTransferPresentation.redactedFileRecordForDisplay(item),
                  title: "File details")
              } else {
                EntityText(item["title"]?.string ?? "Publication").font(.title3.weight(.semibold))
                HStack {
                  StateBadge(text: item["kind"]?.string ?? "publication")
                  if item["archived"]?.boolean == true { StateBadge(text: "archived") }
                  Text("Team-readable / \(item["scope"]?.string ?? "")").font(.caption)
                }
                AttachmentContent(model: model, record: item)
                Text(
                  "Created by \(model.name(for: item["created_by"]?.string)); updated by \(model.name(for: item["updated_by"]?.string))"
                )
                .font(.caption).foregroundStyle(.secondary)
                EntityTimestamp(seconds: item["updated_at"]?.integer, label: "Updated")
                if let id = item.id {
                  if mayEdit(item) {
                    ManualButton(
                      title: "Edit / archive", symbol: "pencil", model: model,
                      request: .init(.publicationEdit, target: id, basis: item))
                  }
                  QueryInspector(
                    model: model, query: .init(.publicationVersions, id: id),
                    title: "Immutable publication versions (paged)")
                }
                JSONInspector(value: item, title: "Publication details")
              }
            }
          }
          if (files
            ? model.resource(query).items.filter(SharedFileItem.isUserSharedFile)
            : model.resource(query).items.filter { $0["kind"]?.string != "file" }).isEmpty
          {
            Text(
              files
                ? "No visible files in this page."
                : "No publications in this page."
            )
            .foregroundStyle(.secondary)
          }
          if model.resource(query).nextCursor != nil {
            Button("Load more") { Task { await model.load(query, more: true) } }
          }
        }
      }.padding(28)
    }
    .task(id: query) {
      model.activeQueries = [query]
      await model.load(query)
      if files {
        do { try await model.refreshTransfers() } catch {
          failure = InterruptedTransferPresentation.sanitizeErrorText(error.localizedDescription)
        }
      }
    }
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
  private func mayEdit(_ item: JSONValue) -> Bool {
    if item["created_by"]?.string == model.actor?.id { return true }
    return item["allow_project_edits"]?.boolean == true
      && item["scope"]?.string == "project"
      && model.projects.contains {
        $0.id == item["target_id"]?.string && $0["archived"]?.boolean == false
          && $0["delegates"]?.array?.contains(.string(model.actor?.id ?? "")) == true
      }
  }
}
