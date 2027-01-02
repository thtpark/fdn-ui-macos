import FoundationCore
import SwiftUI

public struct ProjectSupportRoutes: View {
  let model: AppModel
  let project: JSONValue
  @State private var editor: OwnershipEdit?

  public init(model: AppModel, project: JSONValue) {
    self.model = model
    self.project = project
  }

  private var routes: [JSONValue] { project["support_routes"]?.array ?? [] }

  private var leader: Bool {
    model.actor?.founder == true
      || project["delegates"]?.array?.contains(.string(model.actor?.id ?? "")) == true
  }

  public var body: some View {
    if project.id != "project_adhoc", project["archived"]?.boolean == false,
      leader || !routes.isEmpty
    {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label("Support routes", systemImage: "point.3.connected.trianglepath.dotted")
            .font(.headline)
          Spacer()
          if leader {
            Button("Add route…") { editor = .init(project, .route(nil)) }
              .disabled(!model.manualAvailable || model.writing || routes.count >= 64)
              .accessibilityIdentifier("add-support-route")
          }
        }
        if routes.isEmpty {
          Text("Delegates choose helpers for capabilities without a route.")
            .font(.callout).foregroundStyle(.secondary)
        }
        ForEach(Array(routes.enumerated()), id: \.offset) { index, route in
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
              Text(route["capability"]?.string ?? "Capability").font(.subheadline.bold())
              let names = route["agent_ids"]?.array?.compactMap(\.string).map {
                model.name(for: $0)
              }
              Text(names?.joined(separator: ", ") ?? "").font(.callout)
              Text(route["automatic"]?.boolean == true ? "Automatic" : "Delegate schedules")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if leader {
              Button("Edit…") { editor = .init(project, .route(index)) }
                .disabled(!model.manualAvailable || model.writing)
                .accessibilityLabel("Edit \(route["capability"]?.string ?? "support route")")
            }
          }
        }
      }
      .buttonStyle(.borderless)
      .sheet(item: $editor) { OwnershipSheet(model: model, edit: $0) }
    }
  }
}
