import CryptoKit
import Foundation

public struct FileAttachment: Identifiable, Hashable, Sendable {
  public static let maximumSize: Int64 = 1_073_741_824
  public static let chunkSize = 262_144
  public let id: String
  public let name: String
  public let mediaType: String
  public let size: Int64
  public let sha256: String

  public init(_ value: JSONValue) throws {
    id = try value.requiredString("id")
    name = try value.requiredString("name")
    mediaType = try value.requiredString("media_type")
    size = try value.requiredInteger("size")
    sha256 = try value.requiredString("sha256")
    guard id.range(of: "^file_[0-9a-f]{32}$", options: .regularExpression) != nil,
      !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
      name != ".", name != "..", name.utf8.count <= 255,
      size >= 0, size <= Self.maximumSize,
      sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    else { throw CLIFailure.protocolError("Attachment metadata is not a bounded immutable file.") }
  }

  public var inlineImage: Bool {
    ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mediaType)
  }
  public var inlineVideo: Bool {
    ["video/mp4", "video/webm", "video/quicktime"].contains(mediaType)
  }
  public var markdown: String {
    "![\(name.replacingOccurrences(of: "]", with: ""))](foundation-file://\(id))"
  }
  public static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  public static func references(in value: JSONValue) throws -> [FileAttachment] {
    let values = value["attachments"]?.array ?? []
    guard values.count <= 32 else { throw CLIFailure.protocolError("Too many attachments.") }
    let result = try values.map(Self.init)
    guard Set(result.map(\.id)).count == result.count else {
      throw CLIFailure.protocolError("Duplicate attachment identities.")
    }
    return result
  }
}

public enum AttachmentMarkdown {
  public enum Segment: Hashable, Sendable {
    case text(String)
    case media(FileAttachment, label: String)
  }

  public static func segments(_ body: String, attachments: [FileAttachment]) throws -> [Segment] {
    let pattern = try NSRegularExpression(
      pattern: #"!\[([^\]\r\n]*)\]\(foundation-file://(file_[0-9a-f]{32})\)"#)
    let text = body as NSString
    var result: [Segment] = []
    var offset = 0
    for match in pattern.matches(in: body, range: NSRange(location: 0, length: text.length)) {
      let id = text.substring(with: match.range(at: 2))
      guard let file = attachments.first(where: { $0.id == id }) else {
        throw CLIFailure.protocolError(
          "Inline media is not in this record's authorized attachments.")
      }
      if match.range.location > offset {
        result.append(
          .text(
            text.substring(with: NSRange(location: offset, length: match.range.location - offset))))
      }
      if file.inlineImage || file.inlineVideo {
        result.append(.media(file, label: text.substring(with: match.range(at: 1))))
      } else {
        result.append(.text(text.substring(with: match.range)))
      }
      offset = match.range.location + match.range.length
    }
    if offset < text.length {
      result.append(.text(text.substring(from: offset)))
    }
    return result
  }

  public static func attributed(_ text: String) throws -> AttributedString {
    var result = try AttributedString(markdown: text, options: .init(interpretedSyntax: .full))
    for run in result.runs {
      result[run.range].imageURL = nil
      if let url = run.link,
        !["https", "http", "foundation-file"].contains(url.scheme?.lowercased() ?? ""),
        EntityReference(url: url) == nil
      {
        result[run.range].link = nil
      }
    }
    return result
  }
}
