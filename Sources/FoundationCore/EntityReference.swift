import Foundation

public struct EntityReference: Hashable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable {
    case agent, project, task, message, room, comment, worklog, entry, run, session, assistance,
      device,
      file, publication, note, responsibility
    case roomMessage = "room_message"
    case publicationVersion = "publication_version"

    public var title: String {
      switch self {
      case .publicationVersion: "Publication version"
      case .roomMessage: "Room message"
      case .assistance: "Assistance approval"
      case .entry: "Discussion entry"
      default: rawValue.capitalized
      }
    }
  }

  public let id: String
  public let kind: Kind
  public let url: URL

  private static let idPattern =
    #"(?:(?:publication_version|publication|room_message|room|agent|project|task|message|comment|worklog|entry|run|session|assistance|device|file|responsibility)_[0-9a-f]{32}|project_adhoc|project_foundation|note_(?:company|project_adhoc|project_foundation|(?:agent|project)_[0-9a-f]{32}))"#

  public init?(id: String) {
    guard id.range(of: "\\A\(Self.idPattern)\\z", options: .regularExpression) != nil,
      let kind = Kind(
        rawValue: id.hasPrefix("publication_version_")
          ? "publication_version"
          : id.hasPrefix("room_message_")
            ? "room_message" : String(id.prefix(while: { $0 != "_" }))),
      let url = URL(string: "foundation://entity/\(id)")
    else { return nil }
    self.id = id
    self.kind = kind
    self.url = url
  }

  public init?(url: URL) {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == "foundation", parts.host == "entity",
      parts.user == nil, parts.password == nil, parts.port == nil,
      parts.query == nil, parts.fragment == nil,
      parts.percentEncodedPath == parts.path, parts.path.hasPrefix("/"),
      let reference = Self(id: String(parts.path.dropFirst()))
    else { return nil }
    self = reference
  }

  public var query: ReadQuery {
    switch kind {
    case .agent: ReadQuery(.agent, id: id)
    case .project: ReadQuery(.project, id: id)
    case .task: ReadQuery(.task, id: id)
    case .message: ReadQuery(.message, id: id)
    case .room: ReadQuery(.room, id: id)
    case .roomMessage: ReadQuery(.roomMessage, id: id)
    case .comment, .worklog, .entry: ReadQuery(.entry, id: id)
    case .run: ReadQuery(.run, id: id)
    case .session: ReadQuery(.session, id: id)
    case .assistance: ReadQuery(.grant, id: id)
    case .device: ReadQuery(.devices)
    case .file: ReadQuery(.file, id: id)
    case .publication: ReadQuery(.publication, id: id)
    case .publicationVersion: ReadQuery(.publicationVersion, id: id)
    case .responsibility: ReadQuery(.responsibility, id: id)
    case .note:
      if id == "note_company" {
        ReadQuery(.note, scope: "company")
      } else {
        ReadQuery(
          .note, id: String(id.dropFirst("note_".count)),
          scope: id.hasPrefix("note_agent_") ? "agent" : "project")
      }
    }
  }

  public func record(in value: JSONValue?) -> JSONValue? {
    if kind == .device {
      return value?.array?.first {
        $0["device_id"]?.string == id || $0["binding_id"]?.string == id || $0.id == id
      }
    }
    if kind == .responsibility {
      guard let value, value.id == id,
        (try? ResponsibilitySettings.validateRecord(value, query: query)) != nil
      else { return nil }
      return value
    }
    if kind == .publicationVersion {
      guard let value, value.id == id,
        let snapshot = value["publication"], snapshot.object != nil,
        snapshot["version_id"]?.string == id,
        value["publication_id"]?.string == snapshot.id
      else { return nil }
      return value
    }
    return value?.id == id ? value : nil
  }

  public func title(for record: JSONValue) throws -> String {
    let value = kind == .publicationVersion ? record["publication"] ?? record : record
    for key in ["title", "name", "device_name"] {
      if let name = value[key]?.string,
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return name
      }
    }
    if kind == .note {
      return query.scope.capitalized + " notes"
    }
    for key in ["body", "summary", "reason"] {
      if let body = value[key]?.string,
        let line = try AttachmentMarkdown.blocks(body).first(where: {
          !String($0.content.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
      {
        let title = String(line.content.characters).split(whereSeparator: \.isWhitespace).joined(
          separator: " ")
        return String(title.prefix(120)) + (title.count > 120 ? "..." : "")
      }
    }
    if kind == .run {
      return
        "\(value["kind"]?.string?.capitalized ?? "Execution") run \(value["attempt"]?.display ?? "")"
        .trimmingCharacters(in: .whitespaces)
    }
    return kind.title
  }

  public static func references(
    in text: String, markdown: Bool = true, agentNamed: ((String) -> EntityReference?)? = nil
  ) throws -> [EntityReference] {
    var references: [EntityReference] = []
    _ = try linked(
      markdown ? try AttachmentMarkdown.attributed(text) : AttributedString(text),
      agentNamed: agentNamed
    ) { reference in
      if !references.contains(reference) { references.append(reference) }
      return reference.kind.title
    }
    return references
  }

  public static func linked(
    _ content: AttributedString, agentNamed: ((String) -> EntityReference?)? = nil,
    label: (EntityReference) throws -> String
  ) throws -> AttributedString {
    let pattern = try NSRegularExpression(
      pattern:
        #"(?<![\p{L}\p{N}_/@.:?=&%#-])(?:@\{("# + idPattern + #")\}|@?("# + idPattern
        + #"))(?![\p{L}\p{N}_-])|@\{([^{}\r\n]{1,128})\}"#)
    var result = AttributedString()
    var previousLink: URL?
    for run in content.runs {
      let priorLink = previousLink
      previousLink = run.link
      let fragment = AttributedString(content[run.range])
      if run.inlinePresentationIntent?.contains(.code) == true
        || run.presentationIntent?.components.contains(where: {
          if case .codeBlock = $0.kind { return true }
          return false
        }) == true
      {
        result.append(fragment)
        continue
      }
      if let url = run.link {
        if let reference = Self(url: url) {
          if priorLink == url { continue }
          var linked = AttributedString(try label(reference))
          linked.setAttributes(run.attributes)
          linked.link = reference.url
          result.append(linked)
        } else {
          result.append(fragment)
        }
        continue
      }
      let text = String(fragment.characters)
      let source = text as NSString
      var offset = 0
      func append(_ text: String, reference: EntityReference? = nil) {
        var value = AttributedString(text)
        value.setAttributes(run.attributes)
        if let reference { value.link = reference.url }
        result.append(value)
      }
      for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
        let reference: EntityReference?
        if match.range(at: 3).location != NSNotFound {
          let name = source.substring(with: match.range(at: 3))
          reference = Self(id: name) ?? agentNamed?(name)
        } else {
          let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
          reference = Self(id: source.substring(with: range))
        }
        guard let reference else { continue }
        append(
          source.substring(with: NSRange(location: offset, length: match.range.location - offset)))
        append(try label(reference), reference: reference)
        offset = NSMaxRange(match.range)
      }
      append(source.substring(from: offset))
    }
    return result
  }
}
