import Foundation

/// A read-only source history. Version status never indicates installation eligibility.
public struct FoundationVersionHistory: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable, Identifiable {
    public let version, status, summary: String
    public let migrations: [String]?
    public var id: String { version }
  }

  public let from, to, summary: String
  public let entries: [Entry]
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

  public init(data: JSONValue) throws {
    let failure = CLIFailure.protocolError("The version history is incomplete or out of order.")
    guard let report = try? JSONDecoder().decode(Self.self, from: data.encoded()),
      !report.summary.isEmpty, !report.to.isEmpty,
      (try? Self.version(report.from)) == report.from,
      (report.entries.last?.version ?? report.from) == report.to
    else { throw failure }
    var previous = report.from
    for entry in report.entries {
      guard !entry.version.isEmpty, (try? Self.version(entry.version)) == entry.version,
        previous.compare(entry.version, options: .numeric) == .orderedAscending,
        !entry.status.isEmpty, !entry.summary.isEmpty
      else { throw failure }
      previous = entry.version
    }
    self = report
  }

  /// Use the same (from, to] convention as the CLI. Missing milestones are
  /// never synthesized. Empty bounds keep the corresponding catalog boundary.
  public func entries(after start: String, through end: String) throws -> [Entry] {
    func position(_ raw: String) throws -> Int {
      let bound = try Self.version(raw)
      if bound == from { return 0 }
      guard let index = entries.firstIndex(where: { $0.version == bound }) else {
        throw CLIFailure.invalid("That version is absent from this history.")
      }
      return index + 1
    }
    let lower = try start.isEmpty ? 0 : position(start)
    let upper = try end.isEmpty ? entries.count : position(end)
    guard lower <= upper else {
      throw CLIFailure.invalid("The ending version precedes the starting version.")
    }
    return Array(entries[lower..<upper])
  }

  static func preview(start: String?, end: String?) throws -> JSONValue {
    let all = Self(
      from: "", to: "0.3.95", summary: "Preview",
      entries: [
        Entry(
          version: "0.3.93", status: "tagged",
          summary: "Workers retain a verified rollback after installation.", migrations: nil),
        Entry(
          version: "0.3.94", status: "tagged",
          summary: "Each eligible worker can request an update after server verification.",
          migrations: ["SQL17 adds indexes for upgrade checks. Preserve a verified backup."]),
        Entry(
          version: "0.3.95", status: "tagged",
          summary: "Project delegates can manage queues and assign independent verification.",
          migrations: ["Review recurring schedules that still need separate verification."]),
      ])
    let first = try version(start ?? "")
    let last = try version(end ?? "")
    let selected = try all.entries(after: first, through: last)
    let report = Self(
      from: first, to: last.isEmpty ? all.to : last,
      summary: selected.isEmpty ? "No changes." : selected.map(\.summary).joined(separator: "\n"),
      entries: selected)
    return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report))
  }
}
