import Foundation

public struct MarkdownBlock: Identifiable, Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    case paragraph
    case heading(Int)
    case code(String?)
    case rule
  }

  public struct TableCell: Equatable, Sendable {
    public let tableID: Int
    public let rowID: Int
    public let column: Int
    public let header: Bool
  }

  public let id: Int
  public let style: Style
  public var content: AttributedString
  public let listMarker: String?
  public let listDepth: Int
  public let quoteDepth: Int
  public let tableCell: TableCell?
}

extension AttachmentMarkdown {
  public static func blocks(
    _ text: String, agentNamed: ((String) -> EntityReference?)? = nil,
    referenceLabel: ((EntityReference) throws -> String)? = nil
  ) throws -> [MarkdownBlock] {
    var parsed = try attributed(text)
    if let referenceLabel {
      parsed = try EntityReference.linked(parsed, agentNamed: agentNamed, label: referenceLabel)
    }
    var blocks: [MarkdownBlock] = []
    var listedItems: Set<Int> = []
    for run in parsed.runs {
      let components = run.presentationIntent?.components ?? []
      let id = components.first?.identity ?? 0
      var content = AttributedString(parsed[run.range])
      content.presentationIntent = nil
      if run.inlinePresentationIntent?.contains(.softBreak) == true {
        content = AttributedString("\n")
      }
      if blocks.last?.id == id {
        blocks[blocks.count - 1].content.append(content)
        continue
      }
      let style: MarkdownBlock.Style
      switch components.first?.kind {
      case .header(let level): style = .heading(level)
      case .codeBlock(let language): style = .code(language)
      case .thematicBreak: style = .rule
      default: style = .paragraph
      }
      var itemID: Int?
      var ordinal: Int?
      var listDepth = 0
      var ordered = false
      var quoteDepth = 0
      var tableID: Int?
      var rowID: Int?
      var column = 0
      var header = false
      for component in components {
        switch component.kind {
        case .listItem(let value):
          if itemID == nil {
            itemID = component.identity
            ordinal = value
          }
        case .orderedList:
          if listDepth == 0 { ordered = true }
          listDepth += 1
        case .unorderedList:
          listDepth += 1
        case .blockQuote:
          quoteDepth += 1
        case .table:
          tableID = component.identity
        case .tableHeaderRow:
          rowID = component.identity
          header = true
        case .tableRow:
          rowID = component.identity
        case .tableCell(let value):
          column = value
        default: break
        }
      }
      var marker: String?
      if let itemID, listedItems.insert(itemID).inserted {
        marker = ordered ? "\(ordinal ?? 1)." : "\u{2022}"
      }
      let cell: MarkdownBlock.TableCell?
      if let tableID, let rowID {
        cell = .init(tableID: tableID, rowID: rowID, column: column, header: header)
      } else {
        cell = nil
      }
      blocks.append(
        MarkdownBlock(
          id: id, style: style, content: content, listMarker: marker, listDepth: listDepth,
          quoteDepth: quoteDepth, tableCell: cell))
    }
    return blocks
  }
}
