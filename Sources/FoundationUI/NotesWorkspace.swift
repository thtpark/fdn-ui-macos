import FoundationCore
import SwiftUI

struct NotesWorkspace: View {
  @Bindable var model: AppModel
  @State private var history = false
  @State private var context = false
  private var query: ReadQuery {
    ReadQuery(
      .note, id: model.noteScope == "company" ? "" : model.noteTarget, scope: model.noteScope)
  }
  private var ready: Bool { model.noteScope == "company" || !model.noteTarget.isEmpty }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(
          title: "Give your team shared context.",
          subtitle: "One revisioned Markdown document per company, project or agent scope."
        ) {}
        WorkspaceCard {
          HStack {
            Picker("Scope", selection: $model.noteScope) {
              Text("Company").tag("company")
              Text("Project").tag("project")
              Text("Agent").tag("agent")
            }.pickerStyle(.segmented).frame(maxWidth: 350)
            if model.noteScope != "company" {
              Picker("Target", selection: $model.noteTarget) {
                Text("Choose target").tag("")
                ForEach(
                  Array(
                    (model.noteScope == "project" ? model.projects : model.agents).enumerated()),
                  id: \.offset
                ) { _, value in
                  Text(value["name"]?.string ?? "Name not supplied").tag(value.id ?? "")
                }
              }.frame(maxWidth: 350)
            }
            Spacer()
            Button("Local private writing") { model.section = .knowledge }
          }
          Label(
            "Shared with the team. Scope controls applicability and editing, not read privacy.",
            systemImage: "person.2"
          )
          .font(.callout).foregroundStyle(Color.foundationAccent)
        }
        if ready {
          ResourceContent(state: model.resource(query)) { note in
            WorkspaceCard {
              HStack {
                VStack(alignment: .leading, spacing: 6) {
                  Text(model.noteScope.capitalized + " notes").font(.title2.weight(.semibold))
                  Text(
                    "Revision \(note["revision"]?.display ?? "?") / \(model.name(for: note["updated_by"]?.string))"
                  ).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ManualButton(
                  title: "Write / publish...", symbol: "square.and.pencil", model: model,
                  request: EditorRequest(.note, target: note.id ?? "", basis: note)
                )
                .disabled(model.noteScope == "company" && model.actor?.founder != true)
                .buttonStyle(.borderedProminent)
              }
              FullTextSection(title: "Complete document", text: note["content"]?.string)
              Divider()
              Text(
                "Changes apply to the next new invocation. They do not cancel the current pinned call, approve a task, change mode or reset retries. References are not automatically fetched."
              )
              .font(.callout).foregroundStyle(.secondary)
              JSONInspector(
                value: note, title: "Scope, revision, authorship, timestamps and all metadata")
            }
          }
          HStack {
            Toggle("History (latest three)", isOn: $history)
            Toggle("Atomic applicable context", isOn: $context)
          }
          if history {
            QueryInspector(
              model: model, query: ReadQuery(.noteHistory, id: query.id, scope: query.scope),
              title: "Latest three retained snapshots")
          }
          if context {
            QueryInspector(
              model: model,
              query: ReadQuery(
                .noteContext, project: model.noteScope == "project" ? model.noteTarget : ""),
              title: "Company, optional project, then your own agent context")
          }
        } else {
          ContentUnavailableView(
            "Choose a scope target", systemImage: "note.text",
            description: Text("Project and agent notes require an explicit stable target ID."))
        }
      }.padding(32).background(
        NativeScrollMemory(model: model, key: "notes:\(model.noteScope):\(model.noteTarget)")
      )
      .frame(maxWidth: 1300, alignment: .leading).frame(maxWidth: .infinity)
    }.onChange(of: model.noteScope) { _, scope in
      if scope == "company" {
        model.noteTarget = ""
      } else {
        let available = scope == "agent" ? model.agents : model.projects
        if !available.contains(where: { $0.id == model.noteTarget }) {
          model.noteTarget = scope == "agent" ? model.actor?.id ?? "" : ""
        }
      }
    }.task(id: query) {
      if ready {
        model.activeQueries = [query]
        await model.load(query)
      }
    }
  }
}

struct KnowledgeWorkspace: View {
  @Bindable var model: AppModel
  @State private var selectedID: String?
  @State private var archived = false
  @State private var history = false
  private var query: ReadQuery { ReadQuery(.knowledge, archived: archived) }
  private var selected: JSONValue? { model.resource(query).items.first { $0.id == selectedID } }
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text("Local knowledge").font(.title2.bold())
          Spacer()
          ManualButton(
            title: "New", symbol: "plus", model: model, request: EditorRequest(.knowledge))
        }
        Text("Private to this computer. Never automatically promoted into shared notes.").font(
          .callout
        ).foregroundStyle(.secondary)
        Toggle("Include archived", isOn: $archived)
        ResourceContent(state: model.resource(query)) { _ in
          Text("\(model.resource(query).items.count) local items").font(.caption).foregroundStyle(
            .secondary)
        }
        List(selection: $selectedID) {
          ForEach(Array(model.resource(query).items.enumerated()), id: \.offset) { _, item in
            VStack(alignment: .leading, spacing: 8) {
              Text(item["name"]?.string ?? "Name not supplied").font(.headline)
              Text(item["kind"]?.string ?? "Kind not supplied").font(.caption).foregroundStyle(
                .secondary)
              if item["selected"]?.boolean == true { StateBadge(text: "Selected context") }
            }.padding(.vertical, 10).tag(item.id ?? "")
          }
        }.listStyle(.plain)
      }.padding(20).frame(minWidth: 260, idealWidth: 300, maxWidth: 350).background(.background)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let selected {
            PageHeading(
              title: selected["name"]?.string ?? "Local item",
              subtitle:
                "Private to this computer / Revision \(selected["revision"]?.display ?? "?")"
            ) {
              ManualButton(
                title: "Edit", symbol: "pencil", model: model,
                request: EditorRequest(.knowledge, target: selected.id ?? "", basis: selected))
            }
            WorkspaceCard {
              FullTextSection(title: "Complete content", text: selected["content"]?.string)
              Text(
                "Selected local context has a combined 64 KiB prompt budget. Archiving and selecting are distinct; archived items cannot be selected."
              )
              .font(.callout).foregroundStyle(.secondary)
              JSONInspector(value: selected)
            }
            Toggle("History (latest three)", isOn: $history)
            if history, let id = selected.id {
              QueryInspector(
                model: model, query: ReadQuery(.knowledgeHistory, id: id),
                title: "Private retained snapshots")
            }
          } else {
            ContentUnavailableView(
              "Choose local knowledge", systemImage: "books.vertical",
              description: Text(
                "Memory, skills and knowledge remain local and separate from shared company/project/agent notes."
              ))
          }
        }.padding(28)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.task(id: query) {
      model.activeQueries = [query]
      await model.load(query)
    }
  }
}
