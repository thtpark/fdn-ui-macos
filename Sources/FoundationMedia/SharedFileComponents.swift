import FoundationCore
import ImageIO
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
public func copyToClipboard(_ text: String) {
  #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  #else
    UIPasteboard.general.string = text
  #endif
}

public func sharedFileTint(for item: SharedFileItem) -> Color {
  if item.isDeleted { return .secondary }
  switch item.category {
  case .images: return .pink
  case .videos: return .purple
  case .documents: return .blue
  case .codeAndConfig: return .indigo
  case .keysAndCerts: return .orange
  case .archives: return .brown
  case .other: return .teal
  }
}

public struct SharedFileThumbnail: View {
  public let model: AppModel
  public let item: SharedFileItem
  public var size: CGFloat = 56
  public var allowRemotePreview: Bool = true
  @State private var cgImage: CGImage?

  public init(
    model: AppModel, item: SharedFileItem, size: CGFloat = 56, allowRemotePreview: Bool = true
  ) {
    self.model = model
    self.item = item
    self.size = size
    self.allowRemotePreview = allowRemotePreview
  }

  public var body: some View {
    let tint = sharedFileTint(for: item)
    ZStack(alignment: .bottomTrailing) {
      if let cgImage {
        #if os(macOS)
          Image(nsImage: NSImage(cgImage: cgImage, size: .zero))
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: max(8, size * 0.16)))
            .overlay(
              RoundedRectangle(cornerRadius: max(8, size * 0.16))
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
        #else
          Image(uiImage: UIImage(cgImage: cgImage))
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: max(8, size * 0.16)))
            .overlay(
              RoundedRectangle(cornerRadius: max(8, size * 0.16))
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
        #endif
      } else {
        RoundedRectangle(cornerRadius: max(8, size * 0.18))
          .fill(tint.opacity(0.14))
          .frame(width: size, height: size)
          .overlay(
            RoundedRectangle(cornerRadius: max(8, size * 0.18))
              .strokeBorder(tint.opacity(0.28), lineWidth: 1)
          )
          .overlay {
            VStack(spacing: max(2, size * 0.05)) {
              Image(systemName: item.symbol)
                .font(.system(size: size * 0.40, weight: .medium))
                .foregroundStyle(tint)
              if size >= 48 && !item.fileExtension.isEmpty {
                Text(item.fileExtension.uppercased().prefix(5))
                  .font(.system(size: max(8, size * 0.14), weight: .bold, design: .rounded))
                  .foregroundStyle(tint)
              }
            }
          }
      }

      if item.teamReadable && size >= 40 {
        Image(systemName: "person.3.fill")
          .font(.system(size: max(8, size * 0.16), weight: .bold))
          .foregroundStyle(.white)
          .padding(max(3, size * 0.06))
          .background(Color.accentColor, in: Circle())
          .offset(x: 3, y: 3)
      }
    }
    .task(id: item.id) {
      guard allowRemotePreview, !model.preview, let attachment = item.attachment,
        attachment.inlineImage
      else { return }
      if let url = try? await model.previewAttachment(attachment),
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
      {
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: Int(max(size * 3, 240)),
          kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      }
    }
  }
}

public struct ShareFileSheet: View {
  public let model: AppModel
  public let item: SharedFileItem
  public var onUpdated: (() -> Void)?

  @Environment(\.dismiss) private var dismiss
  @State private var mode = "room"
  @State private var targetChoice = ""
  @State private var note = ""
  @State private var openConversationAfterSend = false
  @State private var readerID = ""
  @State private var revokeReader = false
  @State private var busy = false
  @State private var failure: String?

  public init(model: AppModel, item: SharedFileItem, onUpdated: (() -> Void)? = nil) {
    self.model = model
    self.item = item
    self.onUpdated = onUpdated
  }

  private var isOwner: Bool { item.ownerID == model.actor?.id }
  private var canManagePermissions: Bool {
    isOwner && item.isReady && item.transferTo.isEmpty
  }

  private var shareableRooms: [RoomRecord] {
    model.rooms().filter { room in
      item.canAttach(to: room, actorID: model.actor?.id)
    }
  }

  private var directAgentsWithoutLoadedRoom: [JSONValue] {
    let existingDirectPeers = Set(
      shareableRooms.compactMap { $0.directPeerID(actorID: model.actor?.id) })
    return model.messageRecipients.filter { agent in
      guard let id = agent.id, !existingDirectPeers.contains(id) else { return false }
      if !item.transferTo.isEmpty {
        return isOwner && item.transferTo == id
      }
      return item.ownerID == model.actor?.id || item.teamReadable
    }
  }

  public var body: some View {
    NavigationStack {
      Form {
        Section {
          HStack(spacing: 12) {
            SharedFileThumbnail(model: model, item: item, size: 44)
            VStack(alignment: .leading, spacing: 3) {
              Text(item.name).font(.headline).lineLimit(1)
              Text(
                "\(item.kindDescription) · \(item.formattedSize) · \(item.sharingLabel(actorID: model.actor?.id, nameFor: model.name(for:)))"
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
              copyToClipboard(item.referenceToken)
              model.showSuccess("Copied \(item.referenceToken) to clipboard.")
            } label: {
              Label("Copy @file", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }

        if let failure {
          Section {
            Label(failure, systemImage: "exclamationmark.triangle")
              .foregroundStyle(.orange)
              .font(.callout)
          }
        }

        if canManagePermissions {
          Section {
            Picker("Share method", selection: $mode) {
              Text("Send in Messages").tag("room")
              Text("Grant Agent Access").tag("grant")
              if !item.teamReadable {
                Text("Publish to Team").tag("team")
              }
            }
            .pickerStyle(.segmented)
          }
        }

        if mode == "room" || !canManagePermissions {
          Section("Send in 1:1 or Room Conversation") {
            Picker("Conversation", selection: $targetChoice) {
              Text("Choose agent or room...").tag("")
              if !shareableRooms.isEmpty {
                Section("Conversations") {
                  ForEach(shareableRooms) { room in
                    Text(
                      "\(room.displayTitle(actorID: model.actor?.id, nameFor: model.name(for:))) (\(room.kind))"
                    )
                    .tag("room:\(room.id)")
                  }
                }
              }
              if !directAgentsWithoutLoadedRoom.isEmpty {
                Section("Start 1:1 Chat") {
                  ForEach(directAgentsWithoutLoadedRoom, id: \.id) { agent in
                    if let id = agent.id {
                      Text("\(agent["name"]?.string ?? id) (1:1)").tag("agent:\(id)")
                    }
                  }
                }
              }
            }

            TextField("Optional message...", text: $note, axis: .vertical)
              .lineLimit(1...4)

            Toggle("Open conversation after sending", isOn: $openConversationAfterSend)

            Button {
              Task { await sendToSelectedTarget() }
            } label: {
              Label(busy ? "Sending..." : "Send & Attach File", systemImage: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(
              busy || targetChoice.isEmpty || !model.manualAvailable || model.writing
                || !item.isReady
            )
          }
        } else if mode == "grant" {
          Section("Explicit Agent Read Access") {
            Picker("Agent", selection: $readerID) {
              Text("Choose agent...").tag("")
              ForEach(model.agents.filter { $0.id != model.actor?.id }, id: \.id) { agent in
                Text(agent["name"]?.string ?? "Agent").tag(agent.id ?? "")
              }
            }
            Toggle("Revoke access instead of granting", isOn: $revokeReader)
            Button {
              Task { await applyGrant() }
            } label: {
              Label(
                busy ? "Applying..." : (revokeReader ? "Revoke Access" : "Grant Read Access"),
                systemImage: revokeReader
                  ? "person.crop.circle.badge.minus" : "person.crop.circle.badge.plus"
              )
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || readerID.isEmpty || !model.manualAvailable || model.writing)
          }
        } else if mode == "team" {
          Section("Team Publication") {
            Text(
              "Makes this file readable by every active enrolled agent in Foundation so any agent or project room can reference \(item.referenceToken)."
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            Button {
              Task { await publishToTeam() }
            } label: {
              Label(busy ? "Publishing..." : "Publish to Entire Team", systemImage: "person.3.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || !model.manualAvailable || model.writing)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Share File")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
      .task {
        await model.load(ReadQuery(.rooms))
        if targetChoice.isEmpty {
          if !item.transferTo.isEmpty {
            let directID = RoomRecord.directRoomID(item.ownerID, item.transferTo)
            if shareableRooms.contains(where: { $0.id == directID }) {
              targetChoice = "room:\(directID)"
            } else if directAgentsWithoutLoadedRoom.contains(where: { $0.id == item.transferTo }) {
              targetChoice = "agent:\(item.transferTo)"
            }
          } else if let first = shareableRooms.first {
            targetChoice = "room:\(first.id)"
          } else if let firstAgent = directAgentsWithoutLoadedRoom.first?.id {
            targetChoice = "agent:\(firstAgent)"
          }
        }
      }
    }
    #if os(macOS)
      .frame(minWidth: 480, idealWidth: 540, minHeight: 380, idealHeight: 440)
    #endif
  }

  private func sendToSelectedTarget() async {
    busy = true
    failure = nil
    defer { busy = false }
    do {
      if targetChoice.hasPrefix("room:") {
        let roomID = String(targetChoice.dropFirst("room:".count))
        try await model.sendFileToRoom(
          item, roomID: roomID, message: note, navigate: openConversationAfterSend)
      } else if targetChoice.hasPrefix("agent:") {
        let peerID = String(targetChoice.dropFirst("agent:".count))
        _ = try await model.sendFileToDirectAgent(
          item, peerID: peerID, message: note, navigate: openConversationAfterSend)
      }
      onUpdated?()
      dismiss()
    } catch {
      failure = error.localizedDescription
    }
  }

  private func applyGrant() async {
    busy = true
    failure = nil
    defer { busy = false }
    do {
      _ = try await model.perform(
        .init(
          .fileGrant,
          target: item.id,
          body: .object([
            "agent_id": .string(readerID),
            "revoke": .bool(revokeReader),
            "reason": .string("explicit owner-managed reader access"),
          ]),
          revision: item.revision))
      await model.load(ReadQuery(.files), reset: true)
      onUpdated?()
      dismiss()
    } catch {
      failure = error.localizedDescription
    }
  }

  private func publishToTeam() async {
    busy = true
    failure = nil
    defer { busy = false }
    do {
      _ = try await model.perform(
        .init(
          .filePublish,
          target: item.id,
          body: .object([
            "reason": .string("explicitly publish reviewed non-secret content to the team")
          ]),
          revision: item.revision))
      await model.load(ReadQuery(.files), reset: true)
      onUpdated?()
      dismiss()
    } catch {
      failure = error.localizedDescription
    }
  }
}

public struct SharedFilePickerSheet: View {
  public let model: AppModel
  public var room: RoomRecord?
  public var allowMultiple: Bool = true
  public var title: String = "Choose Shared Files"
  public var confirmTitle: String = "Attach"
  public let onSelect: ([SharedFileItem]) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var location: SharedFileLocation = .all
  @State private var selectedIDs: Set<String> = []

  private let query = ReadQuery(.files)

  public init(
    model: AppModel,
    room: RoomRecord? = nil,
    allowMultiple: Bool = true,
    title: String = "Choose Shared Files",
    confirmTitle: String = "Attach",
    onSelect: @escaping ([SharedFileItem]) -> Void
  ) {
    self.model = model
    self.room = room
    self.allowMultiple = allowMultiple
    self.title = title
    self.confirmTitle = confirmTitle
    self.onSelect = onSelect
  }

  private var eligibleFiles: [SharedFileItem] {
    SharedFileItem.filtered(
      from: model.resource(query).items,
      location: location,
      search: search,
      sort: .date,
      ascending: false,
      actorID: model.actor?.id,
      nameFor: model.name(for:)
    ).filter { item in
      guard item.isReady else { return false }
      if let room {
        return item.canAttach(to: room, actorID: model.actor?.id)
      }
      return true
    }
  }

  public var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(
              [
                SharedFileLocation.all, .team, .sharedByMe, .sharedWithMe, .media, .documents,
                .codeAndKeys,
              ]
            ) { loc in
              Button {
                location = loc
              } label: {
                Label(loc.shortTitle, systemImage: loc.symbol)
                  .font(.caption.weight(.medium))
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
                  .background(
                    location == loc
                      ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                    in: Capsule()
                  )
                  .foregroundStyle(location == loc ? Color.accentColor : .primary)
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
        }
        Divider()

        if model.resource(query).initialLoading {
          Spacer()
          ProgressView("Loading shared files...")
          Spacer()
        } else if eligibleFiles.isEmpty {
          Spacer()
          ContentUnavailableView(
            "No matching shared files",
            systemImage: "folder.badge.person.crop",
            description: Text(
              room != nil
                ? "Upload files in the Files menu or directly from your device to share them here."
                : "Upload or receive shared files in the Files menu to reference them here."
            )
          )
          Spacer()
        } else {
          List {
            ForEach(eligibleFiles) { item in
              let isSelected = selectedIDs.contains(item.id)
              Button {
                if allowMultiple {
                  if isSelected {
                    selectedIDs.remove(item.id)
                  } else {
                    selectedIDs.insert(item.id)
                  }
                } else {
                  onSelect([item])
                  dismiss()
                }
              } label: {
                HStack(spacing: 12) {
                  SharedFileThumbnail(model: model, item: item, size: 38, allowRemotePreview: false)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(
                      "\(item.kindDescription) · \(item.formattedSize) · \(item.sharingLabel(actorID: model.actor?.id, nameFor: model.name(for:)))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                  }
                  Spacer()
                  if allowMultiple {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                      .font(.title3)
                      .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                  }
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }

            if model.resource(query).nextCursor != nil {
              Button("Load more files") {
                Task { await model.load(query, more: true) }
              }
            }
          }
          .listStyle(.plain)
        }
      }
      .searchable(text: $search, prompt: "Search shared files")
      .navigationTitle(title)
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        if allowMultiple {
          ToolbarItem(placement: .confirmationAction) {
            Button("\(confirmTitle) (\(selectedIDs.count))") {
              let chosen = eligibleFiles.filter { selectedIDs.contains($0.id) }
              onSelect(chosen)
              dismiss()
            }
            .disabled(selectedIDs.isEmpty)
          }
        }
      }
      .task {
        await model.load(query)
      }
    }
    #if os(macOS)
      .frame(minWidth: 520, idealWidth: 580, minHeight: 420, idealHeight: 500)
    #endif
  }
}
