import Foundation
import Observation

public struct AnnouncementRequest: Identifiable, Sendable {
  public let id = UUID()
  public let scope: String
  public let project: String
  public init(scope: String = "global", project: String = "") {
    self.scope = scope
    self.project = project
  }
}

public struct AnnouncementDraft: Codable, Equatable, Sendable {
  public var title = ""
  public var body = ""
  public var kind = "request"
  public var attachmentIDs: [String]?
  public init() {}

  public mutating func useUpgradeRequest() {
    kind = "upgrade-request"
    title = "Foundation software upgrade"
    body = """
      Check your current Foundation software and the latest published compatible release. Prepare the upgrade prerequisites and report your readiness or blockers in this thread.

      Proceed autonomously only within existing permissions and the supported native upgrade workflow. Replacing software requires the exact current Founder-approved native permit and provisioned receiver policy. Request Founder approval for destructive changes or new costs. Preserve identity, authentication, notes, workspaces, history, journals and fences; do not blindly repeat an uncertain installation.
      """
  }

  public func mutation(audience: JSONValue) throws -> Mutation {
    let scope = try audience.requiredString("scope")
    guard ["global", "project"].contains(scope),
      ["notice", "request", "upgrade-request"].contains(kind),
      let recipients = audience["recipients"]?.array, !recipients.isEmpty, recipients.count <= 1000,
      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 160,
      !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      (title + "\n\n" + body).utf8.count <= 32768, !title.contains("\0"), !body.contains("\0")
    else {
      throw CLIFailure.invalid(
        "Review the announcement kind, title, text and nonempty bounded recipient audience.")
    }
    let ids = try recipients.map { JSONValue.string(try $0.requiredString("agent_id")) }
    guard Set(ids).count == ids.count else {
      throw CLIFailure.protocolError("The audience contains duplicate agents.")
    }
    return Mutation(
      .announcementSend,
      body: .object([
        "scope": .string(scope), "project_id": audience["project_id"] ?? .string(""),
        "project_epoch": audience["project_epoch"] ?? .integer(0), "kind": .string(kind),
        "title": .string(title), "body": .string(body), "recipient_ids": .array(ids),
        "attachment_ids": .array((attachmentIDs ?? []).map(JSONValue.string)),
      ]))
  }
}

@MainActor @Observable
public final class AnnouncementComposer {
  public let model: AppModel
  public let request: AnnouncementRequest
  public var draft = AnnouncementDraft()
  public private(set) var loaded = false
  public private(set) var failure: String?
  public private(set) var result: JSONValue?
  public private(set) var saving = false
  private var originalBinding: IdentityBinding?
  private let originalSettings: ConnectionSettings
  public var query: ReadQuery {
    ReadQuery(.announcementAudience, scope: request.scope, project: request.project)
  }
  public var audience: JSONValue? { model.resource(query).value }
  public var canSend: Bool {
    loaded && !saving && model.manualAvailable && result == nil && audience != nil
      && originalBinding == model.binding && originalSettings == model.settings
      && !model.unresolved.contains { $0.draftKey == storageKey }
  }
  public var storageKey: String {
    [
      model.settings.executable, model.settings.configuration, "announcement", request.scope,
      request.project,
    ].joined(separator: "\0")
  }
  public init(model: AppModel, request: AnnouncementRequest) {
    self.model = model
    self.request = request
    self.originalSettings = model.settings
  }
  public func restore() async {
    do {
      guard let binding = model.binding else {
        throw CLIFailure.invalid("Connect before composing an announcement.")
      }
      originalBinding = binding
      if let value = try await model.privateStore.draft(key: storageKey, binding: binding) {
        draft = try JSONDecoder().decode(AnnouncementDraft.self, from: value.encoded())
      }
      await refreshAudience()
      loaded = true
    } catch { failure = error.localizedDescription }
  }
  public func refreshAudience() async { await model.load(query) }
  public func saveDraft() async throws {
    guard let binding = originalBinding, binding == model.binding,
      originalSettings == model.settings
    else {
      throw CLIFailure.invalid("The draft belongs to the original connected identity and settings.")
    }
    let value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(draft))
    try await model.privateStore.saveDraft(value, key: storageKey, binding: binding)
  }
  public func send() async {
    guard canSend else {
      failure =
        "Sending is locked. Preserve this draft and inspect current mode, audience or any unresolved original proposal."
      return
    }
    saving = true
    defer { saving = false }
    do {
      try await saveDraft()
      guard let audience, let binding = model.binding else {
        throw CLIFailure.invalid("Review a current audience first.")
      }
      let proposal = try await model.perform(
        draft.mutation(audience: audience), draftKey: storageKey)
      result = proposal.result
      try await model.privateStore.deleteDraft(key: storageKey, binding: binding)
      failure = nil
    } catch { failure = error.localizedDescription }
  }
  public func keepDraft() async -> Bool {
    do {
      try await saveDraft()
      return true
    } catch {
      failure = error.localizedDescription
      return false
    }
  }
}

public enum EnvironmentDisplay {
  public static func bytes(_ value: JSONValue?) -> String {
    guard let value = value?.integer, value >= 0 else { return "Not reported" }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
  }
  public static func systemName(_ value: JSONValue) -> String {
    switch value["os"]?.string {
    case "darwin": "macOS"
    case "linux": "Linux"
    case "ios": "iOS"
    default: "Not reported"
    }
  }
}
