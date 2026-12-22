import AVKit
import FoundationCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public struct MessageContent: View {
  public let model: AppModel
  public let message: JSONValue
  @Environment(\.scenePhase) private var scenePhase
  @State private var displayed = false

  public init(model: AppModel, message: JSONValue) {
    self.model = model
    self.message = message
  }

  public var body: some View {
    content.task(
      id: displayed && scenePhase == .active && model.connected && model.observingReady
        ? message.id : nil
    ) {
      if displayed && scenePhase == .active {
        await model.acknowledgeDisplayedMessage(message)
      }
    }
  }

  @ViewBuilder private var content: some View {
    if #available(macOS 15, iOS 18, *) {
      AttachmentContent(model: model, record: message)
        .onScrollVisibilityChange(threshold: 0.1) { displayed = $0 }
    } else {
      AttachmentContent(model: model, record: message)
        .onAppear { displayed = true }
        .onDisappear { displayed = false }
    }
  }
}

public struct RoomMessageContent: View {
  public let model: AppModel
  public let message: RoomMessageRecord
  @Environment(\.scenePhase) private var scenePhase
  @State private var displayed = false

  public init(model: AppModel, message: RoomMessageRecord) {
    self.model = model
    self.message = message
  }

  private var nonInlineFiles: [FileAttachment] {
    guard
      let segments = try? AttachmentMarkdown.segments(
        message.body, attachments: message.attachments)
    else { return message.attachments }
    let inlined = Set(
      segments.compactMap { segment -> String? in
        if case .media(let file, _) = segment { return file.id }
        return nil
      })
    return message.attachments.filter { !inlined.contains($0.id) }
  }

  public var body: some View {
    content.task(
      id: displayed && scenePhase == .active && model.connected && model.observingReady
        ? message.id : nil
    ) {
      if displayed && scenePhase == .active {
        await model.acknowledgeDisplayedRoomMessage(message)
      }
    }
  }

  @ViewBuilder private var content: some View {
    let bodyView = VStack(alignment: .leading, spacing: 10) {
      AttachmentContent(model: model, record: message.raw, showFiles: false)
      ForEach(message.attachments) { file in
        AttachmentDownload(model: model, file: file)
      }
    }
    if #available(macOS 15, iOS 18, *) {
      bodyView.onScrollVisibilityChange(threshold: 0.1) { displayed = $0 }
    } else {
      bodyView
        .onAppear { displayed = true }
        .onDisappear { displayed = false }
    }
  }
}

public struct AttachmentContent: View {
  public let model: AppModel
  public let record: JSONValue
  public let field: String
  public var showFiles: Bool

  public init(model: AppModel, record: JSONValue, field: String = "body", showFiles: Bool = true) {
    self.model = model
    self.record = record
    self.field = field
    self.showFiles = showFiles
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      switch Result(catching: {
        let files = try FileAttachment.references(in: record)
        return (
          files, try AttachmentMarkdown.segments(record[field]?.string ?? "", attachments: files)
        )
      }) {
      case .success(let (files, segments)):
        ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
          switch segment {
          case .text(let text):
            MarkdownContent(text)
          case .media(let file, let label):
            InlineAttachment(model: model, file: file, label: label)
          }
        }
        if showFiles {
          ForEach(files) { file in
            AttachmentDownload(model: model, file: file)
          }
        }
      case .failure(let error):
        problem(error.localizedDescription)
        Text(record[field]?.string ?? "").textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private func problem(_ text: String) -> some View {
  Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
    .textSelection(.enabled)
}

private struct InlineAttachment: View {
  let model: AppModel
  let file: FileAttachment
  let label: String
  @State private var url: URL?
  @State private var failure: String?
  @State private var player: AVPlayer?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let failure {
        problem(failure)
      } else if let url {
        if file.inlineVideo {
          VideoPlayer(player: player).frame(minHeight: 220, maxHeight: 420)
            .accessibilityLabel(label.isEmpty ? file.name : label)
        } else {
          #if os(macOS)
            if let thumbnail = thumbnail(url) {
              let image = NSImage(cgImage: thumbnail, size: .zero)
              Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 420)
                .accessibilityLabel(label.isEmpty ? file.name : label)
            } else {
              problem("Verified image could not be decoded.")
            }
          #else
            if let thumbnail = thumbnail(url) {
              let image = UIImage(cgImage: thumbnail)
              Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 420)
                .accessibilityLabel(label.isEmpty ? file.name : label)
            } else {
              problem("Verified image could not be decoded.")
            }
          #endif
        }
        Text("Preview only; no download receipt.")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        ProgressView("Loading authorized media")
      }
    }
    .task(id: file.id) {
      do {
        let local = try await model.previewAttachment(file)
        try Task.checkCancellation()
        url = local
        if file.inlineVideo { player = AVPlayer(url: local) }
      } catch {
        failure = error.localizedDescription
      }
    }
    .onDisappear { player?.pause() }
  }
  private func thumbnail(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}

public struct AttachmentDownload: View {
  public let model: AppModel
  public let file: FileAttachment
  public let displayName: String?
  public let sanitizeError: (@Sendable (String) -> String)?
  @State private var local: URL?
  @State private var failure: String?
  @State private var downloading = false

  public init(
    model: AppModel,
    file: FileAttachment,
    displayName: String? = nil,
    sanitizeError: (@Sendable (String) -> String)? = nil
  ) {
    self.model = model
    self.file = file
    self.displayName = displayName
    self.sanitizeError = sanitizeError
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(
          displayName ?? file.name,
          systemImage: file.inlineVideo ? "film" : file.inlineImage ? "photo" : "paperclip")
        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        if let local {
          ShareLink(item: local) { Label("Export copy", systemImage: "square.and.arrow.up") }
        } else {
          Button {
            downloading = true
            failure = nil
            Task {
              defer { downloading = false }
              do { local = try await model.downloadFile(file) } catch {
                let raw = error.localizedDescription
                failure = sanitizeError?(raw) ?? raw
              }
            }
          } label: {
            Label(downloading ? "Downloading..." : "Download", systemImage: "arrow.down.circle")
          }.disabled(downloading || !model.manualAvailable || model.writing || model.preview)
        }
      }
      if let failure { problem(sanitizeError?(failure) ?? failure) }
    }
  }
}

public struct FileUploadPanel: View {
  public let model: AppModel
  public let allowsTransfers: Bool
  public let sanitizeError: (@Sendable (String) -> String)?
  public var uploaded: (JSONValue) -> Void
  @State private var importing = false
  @State private var transfer = false
  @State private var recipient = ""
  @State private var remove = false
  @State private var failure: String?
  @State private var uploading = false

  public init(
    model: AppModel,
    allowsTransfers: Bool = true,
    sanitizeError: (@Sendable (String) -> String)? = nil,
    uploaded: @escaping (JSONValue) -> Void
  ) {
    self.model = model
    self.allowsTransfers = allowsTransfers
    self.sanitizeError = sanitizeError
    self.uploaded = uploaded
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if allowsTransfers {
        Toggle("Send to an agent", isOn: $transfer)
        if transfer {
          Picker("Receiver", selection: $recipient) {
            Text("Choose receiver").tag("")
            ForEach(model.agents.filter { $0.id != model.actor?.id }, id: \.id) {
              Text($0["name"]?.string ?? "Agent").tag($0.id ?? "")
            }
          }
          Toggle("Delete Foundation content after verified receipt", isOn: $remove)
        }
      }
      Text(
        allowsTransfers
          ? "Up to 1 GiB. Uploads stay in Files and remain private until shared."
          : "Up to 1 GiB. Uploading does not send the attachment. Manage shared files anytime in Files."
      )
      .font(.caption).foregroundStyle(.secondary)
      Button(
        uploading ? "Uploading..." : allowsTransfers ? "Upload file..." : "Upload and attach..."
      ) { importing = true }
      .disabled(
        uploading || !model.manualAvailable || model.writing || model.preview
          || (allowsTransfers && transfer && recipient.isEmpty))
      if let failure { problem(sanitizeError?(failure) ?? failure) }
    }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [.data, .content],
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .failure(let error):
        let raw = error.localizedDescription
        failure = sanitizeError?(raw) ?? raw
      case .success(let urls):
        guard let source = urls.first else {
          failure = "No file was selected."
          return
        }
        let mediaType =
          UTType(filenameExtension: source.pathExtension)?.preferredMIMEType
          ?? "application/octet-stream"
        Task {
          uploading = true
          failure = nil
          defer { uploading = false }
          do {
            let file = try await model.uploadFile(
              source: source, mediaType: mediaType,
              recipient: allowsTransfers && transfer ? recipient : "",
              deleteAfterDownload: allowsTransfers && transfer && remove)
            uploaded(file)
          } catch {
            let raw = error.localizedDescription
            failure = sanitizeError?(raw) ?? raw
          }
        }
      }
    }
  }
}

public struct AttachmentPicker: View {
  public let model: AppModel
  public let teamOnly: Bool
  @Binding public var selection: [String]
  @Binding public var markdown: String
  @State private var expanded: Bool
  private let query = ReadQuery(.files)
  private var knownFiles: [JSONValue] {
    var files = model.resource(query).items
    for id in selection {
      if let file = model.resource(ReadQuery(.file, id: id)).value {
        if let index = files.firstIndex(where: { $0.id == id }) {
          files[index] = file
        } else {
          files.append(file)
        }
      }
    }
    return files
  }
  private var available: [JSONValue] {
    knownFiles.filter {
      SharedFileItem.isUserSharedFile($0) && $0["state"]?.string == "ready"
        && (!teamOnly || $0["team_readable"]?.boolean == true)
    }.sorted {
      ($0["created_at"]?.integer ?? 0) > ($1["created_at"]?.integer ?? 0)
    }
  }

  public init(
    model: AppModel, teamOnly: Bool, selection: Binding<[String]>, markdown: Binding<String>
  ) {
    self.model = model
    self.teamOnly = teamOnly
    _selection = selection
    _markdown = markdown
    _expanded = State(initialValue: !selection.wrappedValue.isEmpty)
  }

  public var body: some View {
    DisclosureGroup("Attach files (\(selection.count)/32)", isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 12) {
        Text(
          teamOnly
            ? "Only team-published files can be attached."
            : "Private attachments grant the recipient read access."
        )
        .font(.caption).foregroundStyle(.secondary)
        if let failure = model.resource(query).failure { problem(failure) }
        if model.resource(query).initialLoading { ProgressView("Loading files...") }
        if model.resource(query).value != nil, model.resource(query).failure == nil,
          available.isEmpty
        {
          Text(teamOnly ? "No team-published files loaded." : "No files loaded.")
            .foregroundStyle(.secondary)
        }
        ForEach(available, id: \.id) { value in
          if let id = value.id {
            HStack {
              Toggle(
                value["name"]?.string ?? id,
                isOn: Binding(
                  get: { selection.contains(id) },
                  set: { enabled in
                    if enabled && selection.count < 32 && !selection.contains(id) {
                      selection.append(id)
                    }
                    if !enabled { selection.removeAll { $0 == id } }
                  }))
              if selection.contains(id) {
                Button("Insert inline") {
                  do {
                    let file = try FileAttachment(value)
                    markdown += (markdown.isEmpty ? "" : "\n\n") + file.markdown
                  } catch { model.notice = error.localizedDescription }
                }
              }
            }
          }
        }
        ForEach(
          selection.filter { id in !available.contains { $0.id == id } },
          id: \.self
        ) { id in
          HStack {
            if let file = knownFiles.first(where: { $0.id == id }) {
              Text(
                "\(file["name"]?.string ?? id): content \(file["state"]?.string ?? "unavailable")"
              )
              .font(.caption)
            } else if let failure = model.resource(ReadQuery(.file, id: id)).failure {
              problem(failure)
            } else {
              Text("Loading attachment: \(id)").font(.caption)
            }
            Button("Remove reference") { selection.removeAll { $0 == id } }
          }
        }
        if model.resource(query).nextCursor != nil {
          Button("Load more files") { Task { await model.load(query, more: true) } }
        }
        if !teamOnly {
          FileUploadPanel(model: model, allowsTransfers: false) { file in
            if let id = file.id, selection.count < 32 { selection.append(id) }
            Task { await model.load(query, reset: true) }
          }
        }
      }.padding(.vertical, 8)
    }.task { await model.load(query) }
      .task(id: selection) {
        for id in selection {
          await model.load(ReadQuery(.file, id: id))
        }
      }
  }
}

public struct SharedFileActions: View {
  public let model: AppModel
  public let file: JSONValue
  public let displayName: String?
  public let sanitizeError: (@Sendable (String) -> String)?
  @State private var publishing = false
  @State private var deleting = false
  @State private var reader = ""
  @State private var revoke = false
  @State private var failure: String?

  public init(
    model: AppModel,
    file: JSONValue,
    displayName: String? = nil,
    sanitizeError: (@Sendable (String) -> String)? = nil
  ) {
    self.model = model
    self.file = file
    self.displayName = displayName
    self.sanitizeError = sanitizeError
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        file["team_readable"]?.boolean == true
          ? "Shared with the team" : "Private: owner and granted readers"
      )
      .font(.caption).foregroundStyle(.secondary)
      if file["state"]?.string == "ready" {
        switch Result(catching: { try FileAttachment(file) }) {
        case .success(let attachment):
          AttachmentDownload(
            model: model,
            file: attachment,
            displayName: displayName,
            sanitizeError: sanitizeError
          )
        case .failure(let error):
          let raw = error.localizedDescription
          problem(sanitizeError?(raw) ?? raw)
        }
      } else {
        Text("Content \(file["state"]?.string ?? "unavailable"); immutable reference retained.")
          .font(.caption)
      }
      if file["owner_id"]?.string == model.actor?.id, file["state"]?.string != "deleted" {
        HStack {
          if file["team_readable"]?.boolean == false, (file["transfer_to"]?.string ?? "").isEmpty,
            file["state"]?.string == "ready"
          {
            Button("Publish to team") { publishing = true }
          }
          Button("Delete content", role: .destructive) { deleting = true }
        }.disabled(!model.manualAvailable || model.writing)
        if file["team_readable"]?.boolean == false, (file["transfer_to"]?.string ?? "").isEmpty,
          file["state"]?.string == "ready"
        {
          DisclosureGroup("Manage an exact reader grant") {
            Picker("Reader", selection: $reader) {
              Text("Choose agent").tag("")
              ForEach(model.agents.filter { $0.id != model.actor?.id }, id: \.id) {
                Text($0["name"]?.string ?? "Agent").tag($0.id ?? "")
              }
            }
            Toggle("Revoke this reader", isOn: $revoke)
            Button("Apply explicit reader access") {
              apply(
                .fileGrant,
                body: .object([
                  "agent_id": .string(reader), "revoke": .bool(revoke),
                  "reason": .string("explicit owner-managed reader access"),
                ]))
            }.disabled(reader.isEmpty || !model.manualAvailable || model.writing)
          }
        }
      }
      if let failure { problem(sanitizeError?(failure) ?? failure) }
    }
    .confirmationDialog(
      "Publish this file to every active enrolled agent? This is not private project readership.",
      isPresented: $publishing
    ) {
      Button("Publish reviewed non-secret content to team") {
        apply(
          .filePublish,
          body: .object([
            "reason": .string("explicitly publish reviewed non-secret content to the team")
          ]))
      }
    }
    .confirmationDialog(
      "Delete these bytes from Foundation? Existing attachment identities and receipts remain, but content becomes unavailable.",
      isPresented: $deleting
    ) {
      Button("Delete Foundation content", role: .destructive) {
        apply(
          .fileDelete,
          body: .object(["reason": .string("explicit owner-requested content deletion")]))
      }
    }
  }
  private func apply(_ kind: Mutation.Kind, body: JSONValue) {
    guard let id = file.id else {
      failure = "File identity is missing."
      return
    }
    Task {
      do {
        _ = try await model.perform(
          .init(kind, target: id, body: body, revision: file["revision"]?.integer))
        await model.load(.init(.files), reset: true)
      } catch {
        let raw = error.localizedDescription
        failure = sanitizeError?(raw) ?? raw
      }
    }
  }
}
