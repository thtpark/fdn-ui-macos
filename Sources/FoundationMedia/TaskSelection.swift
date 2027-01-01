import FoundationCore
import SwiftUI

/// Page through visible choices. An exact typed ID can also resolve an older item directly.
struct TaskSelection: View {
  enum Kind {
    case prerequisite(String?)
    case parent, file, version, filter

    var title: String {
      switch self {
      case .prerequisite: "Add prerequisite"
      case .parent: "Select parent"
      case .file: "Add input file"
      case .version: "Pin publication version"
      case .filter: "Depends on"
      }
    }

    var maximum: Int {
      switch self {
      case .parent, .filter: 1
      default: 32
      }
    }

    func query(project: String, search: String) -> ReadQuery {
      let id = search.trimmingCharacters(in: .whitespacesAndNewlines)
      let type = EntityReference(id: id)?.kind
      switch self {
      case .file:
        return type == .file ? ReadQuery(.file, id: id) : ReadQuery(.files)
      case .version:
        return type == .publicationVersion
          ? ReadQuery(.publicationVersion, id: id) : ReadQuery(.publications)
      default:
        return type == .task ? ReadQuery(.task, id: id) : ReadQuery(.tasks, project: project)
      }
    }

    func eligible(_ item: JSONValue, project: String) -> Bool {
      switch self {
      case .file:
        return EntityReference(id: item.id ?? "")?.kind == .file && item["state"]?.string == "ready"
          && (item["transfer_to"]?.string ?? "").isEmpty
      case .version:
        return EntityReference(id: item["version_id"]?.string ?? "")?.kind == .publicationVersion
      case .prerequisite(let id):
        return TaskCoordination.canSelect(item, project: project, excluding: id)
      case .parent, .filter:
        return EntityReference(id: item.id ?? "")?.kind == .task
          && (project.isEmpty || item["project_id"]?.string == project)
      }
    }
  }

  let model: AppModel
  let kind: Kind
  let project: String
  @Binding var selection: [String]
  @State private var choosing = false

  var body: some View {
    ForEach(selection, id: \.self) { id in
      HStack(spacing: 6) {
        EntityLink(id).lineLimit(2)
        Button {
          selection.removeAll { $0 == id }
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.borderless).accessibilityLabel("Remove selection").help("Remove \(id)")
      }
    }
    if selection.count < kind.maximum {
      Button(kind.title, systemImage: "plus.circle") { choosing = true }
        .sheet(isPresented: $choosing) {
          TaskChoiceList(model: model, kind: kind, project: project, selection: $selection)
        }
    }
  }
}

private struct TaskChoiceList: View {
  let model: AppModel
  let kind: TaskSelection.Kind
  let project: String
  @Binding var selection: [String]
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""

  private struct Choice: Identifiable {
    let id: String
    let title: String
    let detail: String
  }

  private func choices(_ resource: ResourceState) -> [Choice] {
    let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let values: [JSONValue]
    if let value = resource.value, value.id != nil {
      values = [value["publication"] ?? value]
    } else {
      values = resource.items
    }
    var pinned = Set<String>()
    if case .version = kind {
      for versionID in selection {
        if let publicationID = model.resource(ReadQuery(.publicationVersion, id: versionID))
          .value?["publication_id"]?.string
        {
          pinned.insert(publicationID)
        }
      }
      for publication in model.resource(ReadQuery(.publications)).items {
        if let id = publication.id, selection.contains(publication["version_id"]?.string ?? "") {
          pinned.insert(id)
        }
      }
    }
    return values.compactMap { item in
      guard !pinned.contains(item.id ?? ""), kind.eligible(item, project: project),
        let id = item["version_id"]?.string ?? item.id, !selection.contains(id)
      else { return nil }
      let title = item["title"]?.string ?? item["name"]?.string ?? id
      let detail: String
      switch kind {
      case .version:
        detail = "Revision \(item["revision"]?.display ?? "?") · \(id)"
      case .file:
        detail = item["team_readable"]?.boolean == true ? "Team · \(id)" : "Restricted · \(id)"
      default:
        detail =
          "\(item["status"]?.string ?? "") · \(model.name(for: item["project_id"]?.string)) · \(id)"
      }
      guard
        text.isEmpty || title.localizedCaseInsensitiveContains(text)
          || detail.localizedCaseInsensitiveContains(text)
      else { return nil }
      return Choice(id: id, title: title, detail: detail)
    }
  }

  var body: some View {
    let query = kind.query(project: project, search: search)
    let resource = model.resource(query)
    let options = choices(resource)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(kind.title).font(.title2.bold())
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      TextField("Search loaded choices or enter an exact ID", text: $search)
        .textFieldStyle(.roundedBorder)
      if case .version = kind {
        Text(
          "Choose a current revision or paste a version ID. Remove an existing pin before selecting another version of the same publication."
        )
        .foregroundStyle(.secondary).font(.caption)
      }
      List(options) { item in
        Button {
          guard selection.count < kind.maximum, !selection.contains(item.id) else { return }
          selection.append(item.id)
          dismiss()
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.body.weight(.medium)).lineLimit(2)
            Text(item.detail).font(.caption).foregroundStyle(.secondary)
          }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      .overlay {
        if options.isEmpty && !resource.loading && resource.failure == nil {
          Text("No eligible matches loaded").foregroundStyle(.secondary)
        }
      }
      TaskLookupPaging(model: model, query: query)
    }.padding(20)
      .task(id: query) { await model.load(query, fresh: true) }
      #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 400, idealHeight: 500)
      #endif
  }
}

struct TaskLookupPaging: View {
  let model: AppModel
  let query: ReadQuery

  var body: some View {
    let resource = model.resource(query)
    if let failure = resource.failure {
      Text(failure).foregroundStyle(.red).font(.callout)
    }
    HStack {
      if resource.loading {
        ProgressView().controlSize(.small)
      } else {
        if resource.nextCursor != nil {
          Button("Load more") { Task { await model.load(query, more: true) } }
        }
        Button("Refresh", systemImage: "arrow.clockwise") {
          Task { await model.load(query, reset: true, fresh: true) }
        }
      }
    }.controlSize(.small)
  }
}
