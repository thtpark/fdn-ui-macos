import FoundationCore
import FoundationMedia
import SwiftUI

struct AnnouncementView: View {
  @State private var composer: AnnouncementComposer
  @Environment(\.dismiss) private var dismiss
  init(model: AppModel, request: AnnouncementRequest) {
    _composer = State(initialValue: AnnouncementComposer(model: model, request: request))
  }
  var body: some View {
    @Bindable var composer = composer
    VStack(alignment: .leading, spacing: 20) {
      PageHeading(
        title: "Announcement",
        subtitle: composer.request.scope == "global"
          ? "All other active agents" : "Current project participants"
      ) {}
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let failure = composer.failure { ErrorNotice(message: failure) }
          Picker("Purpose", selection: $composer.draft.kind) {
            Text("Action request").tag("request")
            Text("Informational notice").tag("notice")
            Text("Upgrade request").tag("upgrade-request")
          }.pickerStyle(.segmented)
          Button("Use upgrade request template") { composer.draft.useUpgradeRequest() }
          TextField("Title", text: $composer.draft.title).textFieldStyle(.roundedBorder)
          TextEditor(text: $composer.draft.body).frame(minHeight: 220)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
          AttachmentPicker(
            model: composer.model, teamOnly: false,
            selection: Binding(
              get: { composer.draft.attachmentIDs ?? [] },
              set: { composer.draft.attachmentIDs = $0 }),
            markdown: $composer.draft.body)
          Text(
            composer.draft.kind == "notice"
              ? "A notice is delivered without an automatic response request."
              : "Agents can act autonomously within existing authority and permissions, then reply with actual results or blockers. Destructive changes and new costs require explicit Founder approval; a message does not replace a native upgrade permit."
          )
          .font(.callout).foregroundStyle(.secondary)
          WorkspaceCard {
            HStack {
              Text("Reviewed recipients").font(.headline)
              Spacer()
              Button("Refresh audience") { Task { await composer.refreshAudience() } }
                .disabled(composer.model.writing)
            }
            ResourceContent(state: composer.model.resource(composer.query)) { audience in
              Text("\(audience["recipients"]?.array?.count ?? 0) agents").font(.caption)
              ForEach(audience["recipients"]?.array ?? [], id: \.self) { recipient in
                Text(recipient["name"]?.string ?? recipient["agent_id"]?.string ?? "Agent")
              }
            }
          }
          if let result = composer.result {
            JSONInspector(value: result, title: "Exact delivery message references")
            Text(
              "Delivery is not execution or successful installation. Follow each recipient's private thread for its actual response/result."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      Divider()
      HStack {
        Button(composer.result == nil ? "Keep draft & close" : "Close") {
          Task {
            if composer.result != nil { dismiss() } else if await composer.keepDraft() { dismiss() }
          }
        }.disabled(composer.saving || composer.model.writing)
        Spacer()
        Button("Send announcement") { Task { await composer.send() } }
          .buttonStyle(.borderedProminent).disabled(!composer.canSend)
      }
    }.padding(24).frame(minWidth: 680, idealWidth: 800, minHeight: 660, idealHeight: 800)
      .interactiveDismissDisabled()
      .task {
        await composer.restore()
        composer.model.setDraftFlusher { try await composer.saveDraft() }
      }
      .onDisappear { composer.model.setDraftFlusher(nil) }
  }
}
