import FoundationCore
import FoundationMedia
import SwiftUI

struct LibraryLayoutMetrics: Equatable, Sendable {
  let totalWidth: CGFloat
  let sidebarWidth: CGFloat
  let detailWidth: CGFloat
  let isCompact: Bool

  init(totalWidth: CGFloat) {
    let width = max(totalWidth, 0)
    self.totalWidth = width
    self.isCompact = width < 1150

    let resolvedSidebar: CGFloat
    if width >= 1150 {
      resolvedSidebar = 220
    } else if width >= 960 {
      resolvedSidebar = 188
    } else {
      resolvedSidebar = min(174, max(0, width * 0.3))
    }
    self.sidebarWidth = resolvedSidebar
    self.detailWidth = max(0, width - resolvedSidebar - (resolvedSidebar > 0 ? 1 : 0))
  }
}

struct LibraryWorkspace: View {
  @Bindable var model: AppModel

  private var selected: LibrarySection {
    if let sec = model.section, let lib = LibrarySection(workspaceSection: sec) {
      return lib
    }
    return .files
  }

  var body: some View {
    GeometryReader { proxy in
      let metrics = LibraryLayoutMetrics(totalWidth: proxy.size.width)
      HStack(spacing: 0) {
        if metrics.sidebarWidth > 0 {
          VStack(alignment: .leading, spacing: 14) {
            Text("Library")
              .font(.title2.bold())
              .padding(.horizontal, 8)
            ScrollView {
              VStack(alignment: .leading, spacing: 16) {
                categoryGroup(
                  "Workspace",
                  items: [.files, .notes, .publications, .activity])
                categoryGroup(
                  "On this Mac",
                  items: [.knowledge])
              }
            }
          }
          .padding(metrics.isCompact ? 10 : 14)
          .frame(width: metrics.sidebarWidth, height: proxy.size.height)
          .background(.background)
          .clipped()

          Divider()
        }

        detailContent
          .frame(width: metrics.detailWidth, height: proxy.size.height)
          .clipped()
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
    }
  }

  private func categoryGroup(_ title: String, items: [LibrarySection]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title.uppercased())
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
      ForEach(items) { item in
        let isSelected = selected == item
        Button {
          model.section = item.workspaceSection
        } label: {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.symbol)
              .frame(width: 18)
              .padding(.top, 2)
              .foregroundStyle(isSelected ? Color.foundationAccent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(item.rawValue)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.foundationAccent : .primary)
                .lineLimit(1)
              Text(item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
          }
          .padding(.vertical, 7)
          .padding(.horizontal, 8)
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
