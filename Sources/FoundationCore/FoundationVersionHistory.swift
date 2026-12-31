import Foundation

/// A bounded page of source history, newest first. It never authorizes an installation.
public struct FoundationVersionHistory: Codable, Equatable, Sendable {
  public enum View: String, CaseIterable, Codable, Sendable {
    case releases, overview, impact
    public var title: String {
      switch self {
      case .releases: "Releases"
      case .overview: "Overview"
      case .impact: "Upgrade impact"
      }
    }
  }

  public struct Entry: Codable, Equatable, Sendable, Identifiable {
    public let version, status, summary: String
    public let migrations: [String]?
    public var id: String { version }
  }

  public let from, to, summary, earliest, latest: String
  public let entries: [Entry]
  public let nextCursor: String?
  public let total: Int
  public let view: View
  public let partial: Bool

  enum CodingKeys: String, CodingKey {
    case from, to, summary, earliest, latest, entries, total, view, partial
    case nextCursor = "next_cursor"
  }
}

extension FoundationVersionHistory {
  static func version(_ raw: String) throws -> String {
    if raw.isEmpty { return "" }
    guard raw.utf8.count <= 64,
      let match = raw.wholeMatch(
        of: /v?((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:-dev)?/)
    else { throw CLIFailure.invalid("Enter a Foundation version such as 0.3.96.") }
    return String(match.1)
  }

  static func validCursor(_ cursor: String) -> Bool {
    cursor.utf8.count <= 512 && cursor.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil
  }

  public init(data: JSONValue) throws {
    let failure = CLIFailure.protocolError("The version history is incomplete or out of order.")
    guard let page = try? JSONDecoder().decode(Self.self, from: data.encoded()),
      page.entries.count <= 100, page.total >= page.entries.count,
      !page.summary.isEmpty, !page.to.isEmpty, !page.earliest.isEmpty, !page.latest.isEmpty,
      [page.from, page.to, page.earliest, page.latest].allSatisfy({ (try? Self.version($0)) == $0 }
      ),
      page.from.compare(page.to, options: .numeric) != .orderedDescending,
      page.earliest.compare(page.latest, options: .numeric) != .orderedDescending,
      page.to.compare(page.latest, options: .numeric) != .orderedDescending
    else { throw failure }
    if let cursor = page.nextCursor, !cursor.isEmpty {
      guard Self.validCursor(cursor), !page.entries.isEmpty, page.total > page.entries.count else {
        throw failure
      }
    }
    var previous: String?
    for entry in page.entries {
      guard !entry.version.isEmpty, (try? Self.version(entry.version)) == entry.version,
        page.from.compare(entry.version, options: .numeric) == .orderedAscending,
        page.to.compare(entry.version, options: .numeric) != .orderedAscending,
        previous == nil
          || previous?.compare(entry.version, options: .numeric) == .orderedDescending,
        !entry.status.isEmpty, !entry.summary.isEmpty
      else { throw failure }
      previous = entry.version
    }
    self = page
  }

  func validate(_ query: ReadQuery) throws {
    let first = try Self.version(query.start ?? "")
    let last = try Self.version(query.end ?? "")
    guard from == first, last.isEmpty || to == last,
      view == (query.view ?? .releases), entries.count <= query.limit,
      query.cursor.isEmpty || nextCursor != query.cursor,
      !query.cursor.isEmpty || !(nextCursor ?? "").isEmpty || total == entries.count,
      entries.allSatisfy({ $0.version.hasPrefix(query.search ?? "") })
    else { throw CLIFailure.protocolError("The history response covers a different page.") }
  }

  static func preview(_ query: ReadQuery) throws -> JSONValue {
    _ = try query.arguments()
    let first = try version(query.start ?? "")
    let last = try version(query.end ?? "")
    let end = last.isEmpty ? "0.3.95" : last
    let all = [
      Entry(
        version: "0.3.95", status: "tagged",
        summary: "Project delegates can manage queues and assign independent verification.",
        migrations: ["Review recurring schedules that still need separate verification."]),
      Entry(
        version: "0.3.94", status: "tagged",
        summary: "Each eligible worker can request an update after server verification.",
        migrations: ["SQL17 adds indexes for upgrade checks. Preserve a verified backup."]),
      Entry(
        version: "0.3.93", status: "tagged",
        summary: "Workers retain a verified rollback after installation.", migrations: nil),
    ]
    guard first.isEmpty || all.contains(where: { $0.version == first }),
      all.contains(where: { $0.version == end }), first <= end
    else {
      throw CLIFailure.invalid("Choose an ordered range in this history.")
    }
    let view = query.view ?? .releases
    var matches = all.filter {
      $0.version > first && $0.version <= end && $0.version.hasPrefix(query.search ?? "")
        && (view != .impact || $0.migrations != nil)
    }
    if view == .overview, let newest = matches.first {
      matches = [
        Entry(
          version: newest.version, status: "milestone",
          summary: matches.map(\.summary).joined(separator: " "), migrations: nil)
      ]
    }
    let offset = query.cursor.isEmpty ? 0 : Int(query.cursor.dropFirst(3)) ?? -1
    guard (0...matches.count).contains(offset) else { throw CLIFailure.invalid("Invalid page.") }
    let entries = Array(matches.dropFirst(offset).prefix(query.limit))
    let next = offset + entries.count
    let report = Self(
      from: first, to: end, summary: "\(matches.count) results", earliest: "0.3.93",
      latest: "0.3.95",
      entries: entries, nextCursor: next < matches.count ? "h1.\(next)" : nil, total: matches.count,
      view: view, partial: query.kind == .foundationHistory)
    return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report))
  }
}

/// Saved pages remain separate snapshots. Never concatenate ranges or reuse a saved cursor online.
public struct SavedHistoryPage: Codable, Sendable, Identifiable {
  public let id: UUID
  public let savedAt: Date
  public let report: FoundationVersionHistory
  let query: ReadQuery
}
