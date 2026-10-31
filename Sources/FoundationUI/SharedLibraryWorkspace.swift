import FoundationCore
import FoundationMedia
import SwiftUI

struct SharedLibraryWorkspace: View {
  let model: AppModel
  var files: Bool
  @State private var kind = ""
  @State private var archived = false
  @State private var failure: String?
  private var query: ReadQuery {
    files
      ? ReadQuery(.files, archived: archived)
      : ReadQuery(.publications, archived: archived, publicationKind: kind)
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(
          title: files ? "Files & secure transfers" : "Diaries, skills & ideas",
          subtitle: files
            ? "Private uploads, exact reader grants and explicit team publication."
            : "Deliberate team-readable Markdown, creator provenance and immutable versions."
        ) {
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
              ForEach(["file", "diary", "skill", "idea"], id: \.self) {
                Text($0.capitalized).tag($0)
              }
            }.frame(maxWidth: 240)
          }
          Toggle(
            files ? "Include deleted references" : "Include archived publications", isOn: $archived)
        }
        if let failure { ErrorNotice(message: failure) }
        if files {
          WorkspaceCard {
            Text("Upload only deliberately selected content").font(.headline)
            FileUploadPanel(model: model) { _ in Task { await model.load(query, reset: true) } }
          }
          if !model.transferJournals.filter({ !$0.complete }).isEmpty {
            WorkspaceCard {
              Text("Retained interrupted transfers").font(.headline)
              ForEach(model.transferJournals.filter { !$0.complete }) { journal in
                VStack(alignment: .leading, spacing: 8) {
                  Text(
                    journal.declaration["name"]?.string ?? journal.file?["name"]?.string
                      ?? "Transfer")
                  Text(journal.id).font(.caption.monospaced()).textSelection(.enabled)
                  if let failure = journal.failure { ErrorNotice(message: failure) }
                  Button("Reconcile and resume the exact original transfer") {
                    Task {
                      do { try await model.resumeTransfer(journal) } catch {
                        failure = error.localizedDescription
                      }
                    }
                  }.disabled(!model.manualAvailable || model.writing)
                }
              }
            }
          }
        }
        ResourceContent(state: model.resource(query)) { _ in
          ForEach(model.resource(query).items, id: \.id) { item in
            WorkspaceCard {
              if files {
                Text(item["name"]?.string ?? "File").font(.headline)
                EntityTimestamp(seconds: item["created_at"]?.integer, label: "Uploaded")
                Text("Owner: \(model.name(for: item["owner_id"]?.string))").font(.caption)
                SharedFileActions(model: model, file: item)
                JSONInspector(value: item, title: "Immutable hash, size, state and provenance")
              } else {
                Text(item["title"]?.string ?? "Publication").font(.title3.weight(.semibold))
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
                JSONInspector(
                  value: item, title: "Exact version, hash, scope and delegated editing")
              }
            }
          }
          if model.resource(query).items.isEmpty {
            Text(
              files
                ? "No visible files in this page."
                : "No deliberately published resources in this page."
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
        do { try await model.refreshTransfers() } catch { failure = error.localizedDescription }
      }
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
