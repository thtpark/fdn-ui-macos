import FoundationCore
import FoundationMedia
import SwiftUI

struct LibraryWorkspace: View {
  @Bindable var model: AppModel

  private var selected: LibrarySection {
    if let sec = model.section, let lib = LibrarySection(workspaceSection: sec) {
      return lib
    }
    return .files
  }

  var body: some View {
    HSplitView {
      VStack(alignment: .leading, spacing: 14) {
        Text("Library").font(.title2.bold()).padding(.horizontal, 8)
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            categoryGroup(
              "Workspace",
              items: [.files, .notes, .publications, .activity])
            categoryGroup(
              "On this Mac",
              items: [.knowledge])
          }
        }
      }
      .padding(16)
      .frame(minWidth: 220, idealWidth: 250, maxWidth: 290)
      .background(.background)

      detailContent
        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func categoryGroup(_ title: String, items: [LibrarySection]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title.uppercased())
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
      ForEach(items) { item in
        let isSelected = selected == item
        Button {
          model.section = item.workspaceSection
        } label: {
          HStack(spacing: 10) {
            Image(systemName: item.symbol)
              .frame(width: 20)
              .foregroundStyle(isSelected ? Color.foundationAccent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(item.rawValue)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.foundationAccent : .primary)
              Text(item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
          }
          .padding(.vertical, 8).padding(.horizontal, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            isSelected ? Color.foundationAccent.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-\(item.workspaceSection.rawValue)")
      }
    }
  }

  @ViewBuilder private var detailContent: some View {
    switch selected {
    case .files: FilesWorkspace(model: model)
    case .notes: NotesWorkspace(model: model)
    case .publications: SharedLibraryWorkspace(model: model, files: false)
    case .activity: InformationWorkspace(model: model, section: .activity)
    case .knowledge: KnowledgeWorkspace(model: model)
    }
  }
}
