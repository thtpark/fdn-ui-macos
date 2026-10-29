import AppKit
import FoundationCore
import SwiftUI

public struct TaskFilters: Hashable, Sendable {
  public var project = ""
  public var status = ""
  public var mine = true
  public var archived = false
  public var search = ""
}

struct WorkspaceRoute: Equatable {
  var section: WorkspaceSection?
  var task: String?
  var message: String?
  var agent: String?
  var project: String?
  var noteScope: String
  var noteTarget: String
  var taskFilters: TaskFilters
  var taskTab: String
  var inboxFolder: String
  var inboxUrgent: Bool
}

struct NativeScrollMemory: NSViewRepresentable {
  let model: AppModel
  let key: String
  func makeCoordinator() -> Coordinator { Coordinator(model: model) }
  func makeNSView(context: Context) -> NSView {
    let view = Tracker()
    view.attached = { [weak coordinator = context.coordinator] view in
      coordinator?.install(view, key: key)
    }
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {
    context.coordinator.install(view, key: key)
  }
  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.stop() }

  @MainActor final class Tracker: NSView {
    var attached: ((NSView) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in if let self { attached?(self) } }
    }
  }
  @MainActor final class Coordinator {
    let model: AppModel
    var token: (any NSObjectProtocol)?
    weak var clip: NSClipView?
    var key = ""
    init(model: AppModel) { self.model = model }
    func install(_ view: NSView, key: String) {
      guard let scroll = view.enclosingScrollView else { return }
      if clip === scroll.contentView && self.key == key { return }
      stop()
      self.key = key
      clip = scroll.contentView
      if let saved = model.scrollPosition(for: key) {
        scroll.contentView.scroll(to: saved)
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      scroll.contentView.postsBoundsChangedNotifications = true
      token = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          if let self, let clip = self.clip {
            self.model.rememberScroll(clip.bounds.origin, for: self.key)
          }
        }
      }
    }
    func stop() {
      if let token { NotificationCenter.default.removeObserver(token) }
      token = nil
      clip = nil
    }
  }
}
