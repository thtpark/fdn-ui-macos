import Foundation
import Observation

@MainActor @Observable
public final class ResourceState {
  public var value: JSONValue?
  public var failure: String?
  public var capturedAt: Date?
  public var loading = false
  public var initialLoading: Bool { loading && value == nil }
  public var warnings: [String] = []
  public var pageOrder: [ReadQuery] = []
  public var pageValues: [ReadQuery: JSONValue] = [:]
  public var newerAvailable = false
  public var items: [JSONValue] { value?.array ?? value?["items"]?.array ?? [] }
  public var nextCursor: String? { value?["next_cursor"]?.string.flatMap { $0.isEmpty ? nil : $0 } }
  public init() {}

  public func installPage(_ query: ReadQuery, value: JSONValue, preservePosition: Bool) {
    if preservePosition, query.cursor.isEmpty, pageOrder.count > 1, let old = pageValues[query] {
      let oldIDs = old["items"]?.array?.compactMap(\.id) ?? []
      let newIDs = value["items"]?.array?.compactMap(\.id) ?? []
      if oldIDs != newIDs { newerAvailable = true }
      let incoming = Dictionary(
        (value["items"]?.array ?? []).compactMap { item in item.id.map { ($0, item) } },
        uniquingKeysWith: { _, latest in latest })
      if var object = old.object {
        object["items"] = .array((old["items"]?.array ?? []).map { incoming[$0.id ?? ""] ?? $0 })
        pageValues[query] = .object(object)
      }
    } else {
      if !pageOrder.contains(query) { pageOrder.append(query) }
      pageValues[query] = value
    }
    var merged: [JSONValue] = []
    for page in pageOrder {
      for item in pageValues[page]?["items"]?.array ?? [] {
        if let id = item.id, let index = merged.firstIndex(where: { $0.id == id }) {
          merged[index] = item
        } else {
          merged.append(item)
        }
      }
    }
    var object = value.object ?? [:]
    object["items"] = .array(merged)
    if let last = pageOrder.last { object["next_cursor"] = pageValues[last]?["next_cursor"] }
    self.value = .object(object)
  }

  public func resetPages() {
    pageOrder.removeAll()
    pageValues.removeAll()
    newerAvailable = false
  }
}
