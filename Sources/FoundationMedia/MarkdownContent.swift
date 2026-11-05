import FoundationCore
import SwiftUI

public struct MarkdownPreview: View {
  public let text: String
  @Environment(\.entityLinks) private var links

  public init(_ text: String) {
    self.text = text
  }

  public var body: some View {
    Group {
      switch Result(catching: {
        try AttachmentMarkdown.blocks(
          text, agentNamed: links?.model.agentNamed,
          referenceLabel: links.map { context in { try context.model.referenceTitle($0) } })
      }) {
      case .success(let blocks):
        Text(
          blocks.reduce(into: AttributedString()) { result, block in
            if !result.characters.isEmpty { result.append(AttributedString(" ")) }
            if let marker = block.listMarker { result.append(AttributedString(marker + " ")) }
            var content = block.content
            for run in content.runs where run.link.flatMap(EntityReference.init(url:)) == nil {
              content[run.range].link = nil
            }
            result.append(content)
          })
      case .failure(let error):
        VStack(alignment: .leading, spacing: 4) {
          Label(
            "Markdown rendering failed: " + error.localizedDescription,
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption).foregroundStyle(.orange)
          Text(text)
        }
      }
    }.entityReferenceContent(text)
  }
}

public struct MarkdownContent: View {
  public let text: String
  @Environment(\.entityLinks) private var links

  public init(_ text: String) {
    self.text = text
  }

  public var body: some View {
    Group {
      switch Result(catching: {
        try AttachmentMarkdown.blocks(
          text, agentNamed: links?.model.agentNamed,
          referenceLabel: links.map { context in { try context.model.referenceTitle($0) } })
      }) {
      case .success(let blocks):
        VStack(alignment: .leading, spacing: 10) {
          ForEach(sections(blocks)) { section in
            if section.blocks.first?.tableCell != nil {
              table(section.blocks)
            } else if let block = section.blocks.first {
              blockView(block)
            }
          }
        }
      case .failure(let error):
        VStack(alignment: .leading, spacing: 6) {
          Label(
            "Markdown rendering failed: " + error.localizedDescription,
            systemImage: "exclamationmark.triangle"
          )
          .font(.callout).foregroundStyle(.orange)
          Text(text)
        }
      }
    }
    .textSelection(.enabled)
    .entityReferenceContent(text)
  }

  private struct Section: Identifiable {
    let id: Int
    var blocks: [MarkdownBlock]
  }

  private func sections(_ blocks: [MarkdownBlock]) -> [Section] {
    var result: [Section] = []
    for block in blocks {
      let id = block.tableCell?.tableID ?? block.id
      if result.last?.id == id {
        result[result.count - 1].blocks.append(block)
      } else {
        result.append(Section(id: id, blocks: [block]))
      }
    }
    return result
  }

  private func blockView(_ block: MarkdownBlock) -> some View {
    HStack(alignment: .top, spacing: 8) {
      if let marker = block.listMarker {
        Text(marker).monospacedDigit().frame(minWidth: 18, alignment: .trailing)
      } else if block.listDepth > 0 {
        Color.clear.frame(width: 18, height: 1).accessibilityHidden(true)
      }
      blockContent(block)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.leading, block.quoteDepth > 0 ? 10 : 0)
    .overlay(alignment: .leading) {
      if block.quoteDepth > 0 {
        Rectangle().fill(.secondary.opacity(0.35)).frame(width: 3)
          .accessibilityHidden(true)
      }
    }
    .padding(
      .leading, CGFloat(max(0, block.listDepth - 1) * 20 + max(0, block.quoteDepth - 1) * 10))
  }

  @ViewBuilder private func blockContent(_ block: MarkdownBlock) -> some View {
    switch block.style {
    case .heading(let level):
      Text(block.content)
        .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
        .accessibilityAddTraits(.isHeader)
    case .code:
      ScrollView(.horizontal) {
        Text(block.content).font(.system(.body, design: .monospaced))
          .fixedSize(horizontal: true, vertical: false).padding(10)
      }
      .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    case .rule:
      Divider()
    case .paragraph:
      Text(block.content).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func table(_ blocks: [MarkdownBlock]) -> some View {
    let rows = blocks.reduce(into: [[MarkdownBlock]]()) { rows, block in
      if rows.last?.first?.tableCell?.rowID == block.tableCell?.rowID {
        rows[rows.count - 1].append(block)
      } else {
        rows.append([block])
      }
    }
    return ScrollView(.horizontal) {
      Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 8) {
        ForEach(rows, id: \.first?.id) { cells in
          GridRow {
            ForEach(cells) { cell in
              Text(cell.content)
                .fontWeight(cell.tableCell?.header == true ? .semibold : .regular)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          if cells.first?.tableCell?.header == true {
            Divider().gridCellColumns(cells.count)
          }
        }
      }.padding(.vertical, 4)
    }
  }
}
