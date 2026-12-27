import Foundation
import Observation

@MainActor @Observable
public final class ResourceState {
  public var value: JSONValue? {
    didSet { cachedInbox = nil }
  }
  @ObservationIgnored private var cachedInbox: (
    actorID: String?, roomIDs: Set<String>, partition: InboxPartition
  )?

  func inboxPartition(actorID: String?, roomIDs: Set<String>) -> InboxPartition {
    // Keep Observation tracking the resource even when the parsed snapshot is reusable.
    let records = items
    if let cachedInbox, cachedInbox.actorID == actorID, cachedInbox.roomIDs == roomIDs {
      return cachedInbox.partition
    }
    let partition = InboxPartition.partition(records, actorID: actorID, roomMessageIDs: roomIDs)
    cachedInbox = (actorID, roomIDs, partition)
    return partition
  }

  public var failure: String?
  public var capturedAt: Date?
  public var loading = false
  public var initialLoading: Bool { loading && value == nil }
  public var warnings: [String] = []
  public var pageOrder: [ReadQuery] = []
  public var pageValues: [ReadQuery: JSONValue] = [:]
  public var newerAvailable = false
  // A subscription snapshot can clear the visual spinner while a GET is still
  // outstanding. Keep ownership of the shared read separate from UI state.
  @ObservationIgnored var readTask: Task<Void, Never>?
  @ObservationIgnored var readWaiters: Set<UUID> = []
  @ObservationIgnored var readingMore = false
  @ObservationIgnored var pendingReload = false
  @ObservationIgnored var pendingReset = false
  public var items: [JSONValue] { value?.array ?? value?["items"]?.array ?? [] }
  public var nextCursor: String? { value?["next_cursor"]?.string.flatMap { $0.isEmpty ? nil : $0 } }
  public init() {}

  public func installPage(_ query: ReadQuery, value: JSONValue, preservePosition: Bool) {
    if preservePosition, query.cursor.isEmpty, pageOrder.count > 1, let old = pageValues[query] {
      let incomingItems = value["items"]?.array ?? []
      let oldItems = old["items"]?.array ?? []
      let oldIDSet = Set(oldItems.compactMap(\.id))
      let incomingMap = Dictionary(
        incomingItems.compactMap { item in item.id.map { ($0, item) } },
        uniquingKeysWith: { _, latest in latest })
      let added = incomingItems.filter { item in
        guard let id = item.id else { return false }
        return !oldIDSet.contains(id)
      }
      if var object = old.object {
        let updatedOld = oldItems.map { incomingMap[$0.id ?? ""] ?? $0 }
        object["items"] = .array(added + updatedOld)
        pageValues[query] = .object(object)
      }
      newerAvailable = false
    } else {
      if !pageOrder.contains(query) { pageOrder.append(query) }
      pageValues[query] = value
    }
    rebuildMergedPages(fallback: value)
  }

  func updateMatchingItem(_ item: JSONValue) {
    guard let id = item.id else { return }
    if !pageOrder.isEmpty {
      var changed = false
      for page in pageOrder {
        guard var object = pageValues[page]?.object,
          var pageItems = object["items"]?.array,
          let idx = pageItems.firstIndex(where: { $0.id == id })
        else { continue }
        guard pageItems[idx] != item else { continue }
        pageItems[idx] = item
        object["items"] = .array(pageItems)
        pageValues[page] = .object(object)
        changed = true
      }
      if changed, let current = value {
        rebuildMergedPages(fallback: current)
      }
      return
    }
    if var array = value?.array, let idx = array.firstIndex(where: { $0.id == id }) {
      guard array[idx] != item else { return }
      array[idx] = item
      value = .array(array)
      capturedAt = Date()
    } else if var object = value?.object,
      var array = object["items"]?.array,
      let idx = array.firstIndex(where: { $0.id == id })
    {
      guard array[idx] != item else { return }
      array[idx] = item
      object["items"] = .array(array)
      value = .object(object)
      capturedAt = Date()
    }
  }

  private func rebuildMergedPages(fallback: JSONValue) {
    var merged: [JSONValue] = []
    // The first occurrence fixes the position. Later pages can update the
    // record at that position. Records without an ID remain independent.
    var positions: [String: Int] = [:]
    for page in pageOrder {
      for item in pageValues[page]?["items"]?.array ?? [] {
        if let id = item.id {
          if let index = positions[id] {
            merged[index] = item
            continue
          }
          positions[id] = merged.count
        }
        merged.append(item)
      }
    }
    var object = fallback.object ?? [:]
    object["items"] = .array(merged)
    if let last = pageOrder.last { object["next_cursor"] = pageValues[last]?["next_cursor"] }
    let result = JSONValue.object(object)
    if value != result { value = result }
  }

  public func resetPages() {
    pageOrder.removeAll()
    pageValues.removeAll()
    newerAvailable = false
  }
}
