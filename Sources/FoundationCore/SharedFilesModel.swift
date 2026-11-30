import Foundation

public enum SharedFileCategory: String, CaseIterable, Sendable {
  case images
  case videos
  case documents
  case codeAndConfig
  case keysAndCerts
  case archives
  case other

  public var title: String {
    switch self {
    case .images: "Images"
    case .videos: "Videos"
    case .documents: "Documents"
    case .codeAndConfig: "Code & Config"
    case .keysAndCerts: "Keys & Certs"
    case .archives: "Archives"
    case .other: "Other"
    }
  }

  public var symbol: String {
    switch self {
    case .images: "photo"
    case .videos: "film"
    case .documents: "doc.richtext"
    case .codeAndConfig: "chevron.left.forwardslash.chevron.right"
    case .keysAndCerts: "key.fill"
    case .archives: "doc.zipper"
    case .other: "doc"
    }
  }
}

public enum SharedFileLocation: String, CaseIterable, Identifiable, Sendable {
  case all
  case team
  case sharedByMe
  case sharedWithMe
  case transfers
  case media
  case documents
  case codeAndKeys
  case deleted

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .all: "All Shared Files"
    case .team: "Shared with Team"
    case .sharedByMe: "Shared by Me"
    case .sharedWithMe: "Shared with Me"
    case .transfers: "Direct Transfers"
    case .media: "Images & Videos"
    case .documents: "Documents"
    case .codeAndKeys: "Code & Keys"
    case .deleted: "Recently Deleted"
    }
  }

  public var shortTitle: String {
    switch self {
    case .all: "All"
    case .team: "Team"
    case .sharedByMe: "By Me"
    case .sharedWithMe: "With Me"
    case .transfers: "1:1 Transfers"
    case .media: "Media"
    case .documents: "Docs"
    case .codeAndKeys: "Code & Keys"
    case .deleted: "Deleted"
    }
  }

  public var symbol: String {
    switch self {
    case .all: "folder.badge.person.crop"
    case .team: "person.3.fill"
    case .sharedByMe: "arrow.up.doc"
    case .sharedWithMe: "arrow.down.doc"
    case .transfers: "paperplane"
    case .media: "photo.on.rectangle.angled"
    case .documents: "doc.text"
    case .codeAndKeys: "key.horizontal"
    case .deleted: "trash"
    }
  }

  public static let primaryLocations: [SharedFileLocation] = [
    .all, .team, .sharedWithMe, .sharedByMe, .transfers,
  ]

  public static let typeLocations: [SharedFileLocation] = [
    .media, .documents, .codeAndKeys,
  ]
}

public enum SharedFileSortField: String, CaseIterable, Identifiable, Sendable {
  case date
  case name
  case size
  case kind

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .date: "Date Added"
    case .name: "Name"
    case .size: "Size"
    case .kind: "Kind"
    }
  }
}

public enum SharedFileViewMode: String, CaseIterable, Identifiable, Sendable {
  case icons
  case list

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .icons: "Icons"
    case .list: "List"
    }
  }

  public var symbol: String {
    switch self {
    case .icons: "square.grid.2x2"
    case .list: "list.bullet"
    }
  }
}

public struct SharedFileItem: Identifiable, Hashable, Sendable {
  public let raw: JSONValue
  public let id: String
  public let name: String
  public let fileExtension: String
  public let mediaType: String
  public let size: Int64
  public let sha256: String
  public let ownerID: String
  public let state: String
  public let teamReadable: Bool
  public let transferTo: String
  public let deleteAfterDownload: Bool
  public let revision: Int64
  public let createdAt: Int64
  public let finalizedAt: Int64
  public let publishedAt: Int64
  public let deletedAt: Int64
  public let registryID: String

  public static func isUserSharedFile(_ value: JSONValue) -> Bool {
    guard let id = value.id, !id.isEmpty else { return false }
    if !(value["registry_id"]?.string ?? "").isEmpty {
      return false
    }
    if (value["state"]?.string ?? "") == "uploading" {
      return false
    }
    return true
  }

  public init?(_ value: JSONValue) {
    guard Self.isUserSharedFile(value), let id = value.id else { return nil }
    self.raw = value
    self.id = id
    let rawName = value["name"]?.string ?? id
    self.name = rawName
    let ext = (rawName as NSString).pathExtension.lowercased()
    self.fileExtension = ext
    self.mediaType = value["media_type"]?.string ?? "application/octet-stream"
    self.size = value["size"]?.integer ?? 0
    self.sha256 = value["sha256"]?.string ?? ""
    self.ownerID = value["owner_id"]?.string ?? ""
    self.state = value["state"]?.string ?? "ready"
    self.teamReadable = value["team_readable"]?.boolean ?? false
    self.transferTo = value["transfer_to"]?.string ?? ""
    self.deleteAfterDownload = value["delete_after_download"]?.boolean ?? false
    self.revision = value["revision"]?.integer ?? 1
    self.createdAt = value["created_at"]?.integer ?? 0
    self.finalizedAt = value["finalized_at"]?.integer ?? 0
    self.publishedAt = value["published_at"]?.integer ?? 0
    self.deletedAt = value["deleted_at"]?.integer ?? 0
    self.registryID = value["registry_id"]?.string ?? ""
  }

  public var attachment: FileAttachment? {
    guard state == "ready" else { return nil }
    return try? FileAttachment(raw)
  }

  public var isReady: Bool { state == "ready" }
  public var isDeleted: Bool { state == "deleted" }
  public var effectiveTimestamp: Int64 {
    max(publishedAt, max(finalizedAt, createdAt))
  }

  public var referenceToken: String { "@\(id)" }

  public var markdownReference: String {
    if let attachment, attachment.inlineImage || attachment.inlineVideo {
      return attachment.markdown
    }
    return referenceToken
  }

  public var category: SharedFileCategory {
    let lowerMime = mediaType.lowercased()
    if lowerMime.hasPrefix("image/")
      || ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "ico"].contains(fileExtension)
    {
      return .images
    }
    if lowerMime.hasPrefix("video/")
      || ["mp4", "mov", "webm", "m4v", "avi"].contains(fileExtension)
    {
      return .videos
    }
    if ["pub", "pem", "crt", "cer", "asc", "gpg", "sig", "age"].contains(fileExtension) {
      return .keysAndCerts
    }
    if [
      "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "dmg", "pkg", "deb", "bundle",
    ].contains(fileExtension)
      || lowerMime.contains("zip") || lowerMime.contains("compressed") || lowerMime.contains("tar")
    {
      return .archives
    }
    if [
      "json", "yaml", "yml", "toml", "xml", "plist", "html", "css", "js", "ts", "tsx", "jsx",
      "swift", "go", "py", "sh", "bash", "zsh", "sql", "rs", "c", "cpp", "h", "java", "kt",
      "rules", "conf", "ini", "lock",
    ].contains(fileExtension)
      || lowerMime.contains("json") || lowerMime.contains("xml") || lowerMime.contains("javascript")
    {
      return .codeAndConfig
    }
    if [
      "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "csv", "tsv", "txt", "md", "rtf", "pages",
      "numbers", "key",
    ].contains(fileExtension)
      || lowerMime.hasPrefix("text/") || lowerMime.contains("pdf")
      || lowerMime.contains("word") || lowerMime.contains("presentation")
      || lowerMime.contains("spreadsheet")
    {
      return .documents
    }
    return .other
  }

  public var symbol: String {
    if isDeleted { return "trash" }
    switch fileExtension {
    case "pdf": return "doc.richtext.fill"
    case "md", "txt", "rtf": return "doc.text.fill"
    case "csv", "tsv", "xls", "xlsx", "numbers": return "tablecells.fill"
    case "ppt", "pptx", "key": return "rectangle.on.rectangle.angled"
    case "pub", "pem", "crt", "cer", "asc": return "key.fill"
    case "json", "yaml", "yml", "toml", "plist", "xml": return "curlybraces"
    default: break
    }
    switch category {
    case .images: return "photo.fill"
    case .videos: return "film.fill"
    case .documents: return "doc.text.fill"
    case .codeAndConfig: return "chevron.left.forwardslash.chevron.right"
    case .keysAndCerts: return "key.fill"
    case .archives: return "doc.zipper"
    case .other: return "doc.fill"
    }
  }

  public var kindDescription: String {
    switch fileExtension {
    case "pub": return "SSH Public Key"
    case "pem", "crt", "cer": return "Certificate"
    case "pdf": return "PDF Document"
    case "md": return "Markdown Document"
    case "txt": return "Plain Text"
    case "csv": return "CSV Spreadsheet"
    case "docx", "doc": return "Word Document"
    case "pptx", "ppt": return "Presentation"
    case "xlsx", "xls": return "Spreadsheet"
    case "json": return "JSON File"
    case "yaml", "yml": return "YAML Configuration"
    case "swift": return "Swift Source"
    case "go": return "Go Source"
    case "py": return "Python Script"
    case "sh": return "Shell Script"
    case "png": return "PNG Image"
    case "jpg", "jpeg": return "JPEG Image"
    case "gif": return "GIF Image"
    case "webp": return "WebP Image"
    case "mp4": return "MP4 Video"
    case "mov": return "QuickTime Movie"
    case "webm": return "WebM Video"
    case "zip": return "ZIP Archive"
    case "tar", "gz", "tgz": return "Compressed Archive"
    default:
      if !fileExtension.isEmpty {
        return "\(fileExtension.uppercased()) File"
      }
      switch category {
      case .images: return "Image"
      case .videos: return "Video"
      case .documents: return "Document"
      case .codeAndConfig: return "Source / Config"
      case .keysAndCerts: return "Key / Certificate"
      case .archives: return "Archive"
      case .other: return mediaType
      }
    }
  }

  public var formattedSize: String {
    ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
  }

  public func sharingLabel(actorID: String?, nameFor: (String?) -> String) -> String {
    if isDeleted {
      return "Deleted"
    }
    if teamReadable {
      return "Team"
    }
    if !transferTo.isEmpty {
      if ownerID == actorID {
        return "1:1 → \(nameFor(transferTo))"
      }
      if transferTo == actorID {
        return "1:1 from \(nameFor(ownerID))"
      }
      return "1:1 Transfer"
    }
    if ownerID == actorID {
      return "Owned by you"
    }
    return "Shared by \(nameFor(ownerID))"
  }

  public func canAttach(to room: RoomRecord?, actorID: String?) -> Bool {
    guard isReady, registryID.isEmpty else { return false }
    if transferTo.isEmpty {
      return ownerID == actorID || teamReadable
    }
    guard let room, room.kind == "direct", ownerID == actorID else { return false }
    return room.directPeerID(actorID: actorID) == transferTo
  }

  public func matches(location: SharedFileLocation, actorID: String?) -> Bool {
    if location == .deleted {
      return isDeleted
    }
    if isDeleted {
      return false
    }
    switch location {
    case .all:
      return true
    case .team:
      return teamReadable
    case .sharedByMe:
      return ownerID == actorID
    case .sharedWithMe:
      return ownerID != actorID
    case .transfers:
      return !transferTo.isEmpty
    case .media:
      return category == .images || category == .videos
    case .documents:
      return category == .documents
    case .codeAndKeys:
      return category == .codeAndConfig || category == .keysAndCerts
    case .deleted:
      return isDeleted
    }
  }

  public static func items(from rawItems: [JSONValue]) -> [SharedFileItem] {
    rawItems.compactMap(Self.init)
  }

  public static func filtered(
    from rawItems: [JSONValue],
    location: SharedFileLocation = .all,
    search: String = "",
    sort: SharedFileSortField = .date,
    ascending: Bool = false,
    actorID: String? = nil,
    nameFor: (String?) -> String = { $0 ?? "" }
  ) -> [SharedFileItem] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let matched = items(from: rawItems).filter { item in
      guard item.matches(location: location, actorID: actorID) else { return false }
      guard !query.isEmpty else { return true }
      return item.name.localizedCaseInsensitiveContains(query)
        || item.id.localizedCaseInsensitiveContains(query)
        || item.kindDescription.localizedCaseInsensitiveContains(query)
        || nameFor(item.ownerID).localizedCaseInsensitiveContains(query)
        || (!item.transferTo.isEmpty
          && nameFor(item.transferTo).localizedCaseInsensitiveContains(query))
    }
    return matched.sorted { lhs, rhs in
      let ordered: Bool
      switch sort {
      case .date:
        if lhs.effectiveTimestamp != rhs.effectiveTimestamp {
          ordered = lhs.effectiveTimestamp < rhs.effectiveTimestamp
        } else {
          ordered = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
      case .name:
        let cmp = lhs.name.localizedStandardCompare(rhs.name)
        ordered = cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
      case .size:
        ordered = lhs.size == rhs.size ? lhs.name < rhs.name : lhs.size < rhs.size
      case .kind:
        let cmp = lhs.kindDescription.localizedStandardCompare(rhs.kindDescription)
        ordered = cmp == .orderedSame ? lhs.name < rhs.name : cmp == .orderedAscending
      }
      return ascending ? ordered : !ordered
    }
  }
}
