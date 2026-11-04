import Foundation
import XCTest

@testable import FoundationCore

final class MarkdownTests: XCTestCase {
  func testBlocksKeepHeadingsParagraphsInlineFormattingAndListBoundaries() throws {
    let blocks = try AttachmentMarkdown.blocks(
      "# Result\n\nFirst paragraph.\n\n- **Ready** now\n- Next step\n\n> Important constraint")
    XCTAssertEqual(blocks.count, 5)
    XCTAssertEqual(blocks[0].style, .heading(1))
    XCTAssertEqual(String(blocks[0].content.characters), "Result")
    XCTAssertEqual(String(blocks[1].content.characters), "First paragraph.")
    XCTAssertEqual(blocks[2].listMarker, "\u{2022}")
    XCTAssertEqual(String(blocks[2].content.characters), "Ready now")
    XCTAssertTrue(
      blocks[2].content.runs.contains {
        $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
      })
    XCTAssertEqual(blocks[3].listMarker, "\u{2022}")
    XCTAssertEqual(blocks[4].quoteDepth, 1)
  }

  func testPlainTextPreservesNewlinesWithoutDecodingLiteralEscapes() throws {
    let blocks = try AttachmentMarkdown.blocks(
      "Status: ready\nNext: inspect\n\nLiteral \\n stays literal")
    XCTAssertEqual(blocks.count, 2)
    XCTAssertEqual(String(blocks[0].content.characters), "Status: ready\nNext: inspect")
    XCTAssertEqual(String(blocks[1].content.characters), "Literal \\n stays literal")
    XCTAssertTrue(try AttachmentMarkdown.blocks("").isEmpty)
    XCTAssertTrue(try AttachmentMarkdown.blocks(" \n\n ").isEmpty)
  }

  func testOrderedNestedListsAndCodePreserveStructureAndWhitespace() throws {
    let blocks = try AttachmentMarkdown.blocks(
      "3. First\n   - Child\n4. Second\n\n```swift\nlet x = \"\\\\n\"\n  print(x)\n```")
    XCTAssertEqual(blocks[0].listMarker, "3.")
    XCTAssertEqual(blocks[1].listMarker, "\u{2022}")
    XCTAssertEqual(blocks[1].listDepth, 2)
    XCTAssertEqual(blocks[2].listMarker, "4.")
    XCTAssertEqual(blocks[3].style, .code("swift"))
    XCTAssertEqual(String(blocks[3].content.characters), "let x = \"\\\\n\"\n  print(x)\n")
  }

  func testTablesKeepSeparateRowsColumnsAndHeaders() throws {
    let blocks = try AttachmentMarkdown.blocks(
      "| Tool | State |\n| --- | --- |\n| Parser | Ready |\n\n---")
    XCTAssertEqual(blocks.count, 5)
    XCTAssertEqual(blocks[0].tableCell?.tableID, blocks[3].tableCell?.tableID)
    XCTAssertEqual(blocks[0].tableCell?.rowID, blocks[1].tableCell?.rowID)
    XCTAssertNotEqual(blocks[1].tableCell?.rowID, blocks[2].tableCell?.rowID)
    XCTAssertEqual(blocks[0].tableCell?.header, true)
    XCTAssertEqual(blocks[2].tableCell?.header, false)
    XCTAssertEqual(blocks[1].tableCell?.column, 1)
    XCTAssertEqual(blocks[4].style, .rule)
  }

  func testMarkdownKeepsSafeLinksAndDoesNotActivateUnsafeSchemes() throws {
    let blocks = try AttachmentMarkdown.blocks(
      "[Safe](https://example.org) [Unsafe](javascript:alert) [Local](file:///private/test)")
    let links = blocks.flatMap { $0.content.runs.compactMap(\.link) }
    XCTAssertEqual(links.map(\.absoluteString), ["https://example.org"])
    let remoteImage = try AttachmentMarkdown.blocks(
      "![Remote image](https://example.org/private.png)")
    XCTAssertEqual(String(remoteImage[0].content.characters), "Remote image")
    XCTAssertTrue(remoteImage[0].content.runs.allSatisfy { $0.imageURL == nil })
    let data = try JSONEncoder().encode("First line\n\n- A readable item\n- Another item")
    let decoded = try JSONDecoder().decode(String.self, from: data)
    XCTAssertEqual(decoded, "First line\n\n- A readable item\n- Another item")
  }
}
