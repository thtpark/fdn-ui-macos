import AppKit
import FoundationCore
import SwiftUI

/// The checkout may change between policy discovery and the local check. Only
/// show a passing result when the requirements and declared clients still match.
struct ReleaseAssessment {
  let report: JSONValue
  let changes: [JSONValue]
  let gaps: Int

  init(product: JSONValue, report: JSONValue) throws {
    let mismatch = CLIFailure.protocolError(
      "The report does not match the selected policy. Refresh the checkout and check again.")
    let requirements = product["requirements"]?.array
    guard let id = product.id, report["product"]?.string == id,
      report["automated_checks"]?.string == "passed",
      report["version"]?.string?.isEmpty == false,
      report["history"]?["version"] == report["version"],
      report["history"]?["status"]?.string == "prepared",
      report["history"]?["summary"]?.string?.isEmpty == false,
      let requirements, !requirements.isEmpty,
      report["requirements"]?.array == requirements,
      report["review_required"]?.boolean
        == requirements.contains(where: { $0["role"]?.string == "reviewer" })
    else { throw mismatch }
    self.report = report
    let scope = product["client_compatibility"]
    let evidence = report["client_compatibility"]
    if scope == nil && evidence == nil {
      changes = []
      gaps = 0
      return
    }
    guard let clients = scope?["clients"]?.array, !clients.isEmpty,
      let changes = evidence?["changes"]?.array, !changes.isEmpty,
      evidence?["product"]?.string == id, evidence?["version"] == report["version"]
    else { throw mismatch }
    let declared = Set(clients.compactMap(\.string))
    guard declared.count == clients.count else { throw mismatch }
    var gapCount = 0
    var seen = Set<String>()
    for change in changes {
      guard let key = change.id, seen.insert(key).inserted,
        change["summary"]?.string?.isEmpty == false,
        let rows = change["clients"]?.array, rows.count == declared.count,
        Set(rows.compactMap { $0["client"]?.string }) == declared
      else { throw mismatch }
      for row in rows {
        guard let status = row["status"]?.string,
          ["gap", "excluded", "supported"].contains(status),
          row["evidence"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else { throw mismatch }
        if status == "gap" {
          guard
            row["next_step"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              == false
          else { throw mismatch }
          gapCount += 1
        }
      }
    }
    self.changes = changes
    gaps = gapCount
  }
}

struct OperationsReleasesView: View {
  let model: AppModel
  private enum Section: String, CaseIterable {
    case local = "Local checkout"
    case sources = "Hosted sources"
    case products = "Products & builds"
  }
  @State private var section = Section.local
  @State private var folder: URL?
  @State private var products: [JSONValue] = []
  @State private var productID = ""
  @State private var assessment: ReleaseAssessment?
  @State private var path: [OperationsRead] = []
  @State private var page: JSONValue?
  @State private var error: String?
  @State private var loading = false
  @State private var reload = UUID()
  @State private var checking = false

  private var product: JSONValue? { products.first { $0.id == productID } }
  private var request: OperationsRead? {
    switch section {
    case .local:
      guard let folder else { return nil }
      return checking ? .assessment(folder, productID) : .policy(folder)
    case .sources: return path.last ?? .sources("")
    case .products: return path.last ?? .products("")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Picker("Release view", selection: $section) {
          ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 480)
        Spacer()
        if loading { ProgressView().controlSize(.small) }
        Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
          .disabled(request == nil || loading)
      }
      if section == .local {
        HStack {
          Button("Choose folder…", systemImage: "folder") { chooseFolder() }
          if let folder {
            Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
              .foregroundStyle(.secondary).textSelection(.enabled)
          }
          Spacer()
          if !products.isEmpty {
            Picker("Product", selection: $productID) {
              ForEach(products, id: \.id) { Text($0.id ?? "").tag($0.id ?? "") }
            }.frame(maxWidth: 240).disabled(loading)
            Button("Check candidate") {
              checking = true
              restart()
            }.buttonStyle(.borderedProminent).disabled(loading || product == nil)
          }
        }
      } else {
        catalogNavigation
      }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let error {
            ErrorNotice(message: error)
            Text(
              "Check your access and CLI version. Older versions may lack these commands or policy fields."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
          if section == .local {
            if folder == nil {
              ContentUnavailableView(
                "Inspect a release candidate", systemImage: "folder.badge.gearshape",
                description: Text(
                  "Select a local checkout with a release policy. Checks are read-only and do not publish a release."
                ))
            } else if let product {
              localPolicy(product)
            }
          } else if let page {
            catalog(page)
          }
        }.padding(.bottom, 12).textSelection(.enabled)
      }.id(reload)
    }
    .onChange(of: section) {
      path = []
      refresh()
    }
    .onChange(of: productID) {
      assessment = nil
      error = nil
    }
    .task(id: reload) { await load(reload) }
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    panel.prompt = "Inspect policy"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    folder = url
    refresh()
  }

  private func refresh() {
    if section == .local { products = [] }
    checking = false
    restart()
  }

  private func restart() {
    assessment = nil
    error = nil
    page = nil
    reload = UUID()
  }

  private func load(_ token: UUID) async {
    guard let request else {
      loading = false
      return
    }
    loading = true
    defer { if reload == token { loading = false } }
    do {
      let result = try await model.operationsRead(request)
      guard reload == token, !Task.isCancelled else { return }
      switch request {
      case .policy:
        products = result["products"]?.array ?? []
        if product == nil { productID = products.first?.id ?? "" }
      case .assessment:
        if let product { assessment = try ReleaseAssessment(product: product, report: result) }
      default:
        page = result
      }
    } catch {
      if reload == token && !Task.isCancelled { self.error = error.localizedDescription }
    }
  }

  @ViewBuilder private func localPolicy(_ product: JSONValue) -> some View {
    if let assessment {
      WorkspaceCard {
        HStack {
          Text("Version \(assessment.report["version"]?.string ?? "")").font(.headline)
          Label("Automated checks passed", systemImage: "checkmark.circle").foregroundStyle(.green)
          Spacer()
          if assessment.gaps > 0 {
            Label(
              assessment.gaps == 1 ? "1 client gap" : "\(assessment.gaps) client gaps",
              systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
          }
        }
        if let history = assessment.report["history"] {
          Text(history["summary"]?.string ?? "")
          if let verdict = history["compatibility"]?.string {
            Text("Protocol compatibility · \(verdict)").foregroundStyle(.secondary)
          }
          JSONInspector(value: history, title: "History and migration guidance")
        }
        Text(
          assessment.report["review_required"]?.boolean == true
            ? "Independent review is required. Verify evidence against the actual changes before approval."
            : "Automated checks do not grant approval or confirm publication."
        ).font(.callout)
      }
    }
    WorkspaceCard {
      Text("Release policy").font(.headline)
      if let scope = product["client_compatibility"] {
        Text(
          "Clients · "
            + (scope["clients"]?.array ?? []).compactMap(\.string).joined(separator: ", "))
        Text(scope["directory"]?.string ?? "").font(.caption.monospaced()).foregroundStyle(
          .secondary)
      } else {
        Text("This policy has no client coverage requirement.").foregroundStyle(.secondary)
      }
      DisclosureGroup("Author and reviewer requirements") {
        ForEach(Array((product["requirements"]?.array ?? []).enumerated()), id: \.offset) {
          _, item in
          HStack(alignment: .top) {
            Text(item["role"]?.string?.capitalized ?? "").bold().frame(
              width: 90, alignment: .leading)
            Text(item["text"]?.string ?? "")
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
        }
      }
      JSONInspector(value: product, title: "Policy details")
    }
    if let assessment {
      ForEach(assessment.changes, id: \.id) { change in
        WorkspaceCard {
          Text(change["summary"]?.string ?? "").font(.headline)
          ForEach(change["clients"]?.array ?? [], id: \.self) { impact in
            Divider()
            HStack(alignment: .top) {
              Text(impact["client"]?.string ?? "").bold().frame(width: 110, alignment: .leading)
              let status = impact["status"]?.string ?? ""
              Text(status.capitalized).foregroundStyle(status == "gap" ? Color.orange : .secondary)
                .frame(width: 90, alignment: .leading)
              VStack(alignment: .leading, spacing: 6) {
                Text(impact["evidence"]?.string ?? "")
                if let step = impact["next_step"]?.string {
                  Label("Next step · \(step)", systemImage: "arrow.forward.circle").font(.callout)
                }
              }
            }
          }
        }
      }
    }
  }

  private func navigate(_ destination: OperationsRead) {
    path.append(destination)
    restart()
  }

  private var catalogNavigation: some View {
    HStack {
      Button("Back", systemImage: "chevron.left") {
        _ = path.popLast()
        restart()
      }.disabled(path.isEmpty)
      switch request {
      case .releases(let product, _): Text("Releases · \(product)")
      case .build(let build): Text("Build · \(build)")
      case .sources: Text("Hosted repositories")
      default: Text("Products")
      }
      Spacer()
      if let cursor = page?["next_cursor"]?.string, !cursor.isEmpty {
        Button("Next page") {
          switch request {
          case .sources: navigate(.sources(cursor))
          case .products: navigate(.products(cursor))
          case .releases(let product, _): navigate(.releases(product, cursor))
          default: break
          }
        }
      }
    }
  }

  @ViewBuilder private func catalog(_ page: JSONValue) -> some View {
    if case .build = request {
      WorkspaceCard {
        HStack {
          Text(page["recipe"]?["platform"]?.string ?? "Build").font(.headline)
          StateBadge(text: page["state"]?.string ?? "Unknown")
        }
        Text("Product · " + (page["product_id"]?.string ?? "Unknown"))
        Text("Task · " + (page["task_id"]?.string ?? "Unknown"))
        Text(page["source"]?["commit"]?.string ?? "").font(.callout.monospaced())
        JSONInspector(value: page, title: "Build details")
      }
    } else {
      let items = page["items"]?.array ?? []
      if items.isEmpty {
        Text("No entries on this page.").foregroundStyle(.secondary)
      }
      ForEach(items, id: \.id) { item in
        WorkspaceCard {
          if let manifest = item["manifest"] {
            HStack {
              Text("Version " + (manifest["version"]?.string ?? "")).font(.headline)
              if let revoked = item["revoked"]?.boolean {
                StateBadge(text: revoked ? "Revoked" : "Published")
              }
            }
            Text(manifest["source"]?["commit"]?.string ?? "").font(.callout.monospaced())
            ForEach(item["build_ids"]?.array?.compactMap(\.string) ?? [], id: \.self) { id in
              Button("Inspect build \(id)") { navigate(.build(id)) }.buttonStyle(.link)
            }
          } else {
            HStack {
              Text(item["name"]?.string ?? item.id ?? "").font(.headline)
              Spacer()
              if section == .products, let id = item.id {
                Button("View releases") { navigate(.releases(id, "")) }
              }
            }
            if let branch = item["default_branch"]?.string {
              Text("Default branch · \(branch)")
            } else if let kind = item["kind"]?.string {
              Text(kind).foregroundStyle(.secondary)
            }
          }
          Text(item.id ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
          JSONInspector(value: item)
        }
      }
    }
  }
}
