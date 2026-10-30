import AppKit
import Foundation
import FoundationCore
import FoundationUI
import SwiftUI

@main
struct FoundationLiveAcceptance {
  @MainActor static func main() async {
    do { try await verify() } catch {
      FileHandle.standardError.write(
        Data(
          "Live acceptance failed: \(error.localizedDescription). Retain original proposals; do not resend uncertain actions.\n"
            .utf8))
      exit(1)
    }
  }

  @MainActor private static func verify() async throws {
    let args = CommandLine.arguments
    guard args.count == 6 else {
      throw CLIFailure.invalid(
        "Usage: FoundationLiveAcceptance CLI CONFIG QA_BASELINE PRIVATE_STATE OUTPUT")
    }
    let baseline = try JSONDecoder().decode(
      JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
    func baselineID(_ key: String) throws -> String {
      guard let record = baseline[key] else {
        throw CLIFailure.invalid("Missing retained QA baseline: \(key).")
      }
      return try record.requiredString("id")
    }
    let taskID = try baselineID("qa-task")
    let projectID = try baselineID("qa-project")
    let commentID = try baselineID("qa-comment")
    let messageID = try baselineID("qa-message")
    let store = PrivateStore(root: URL(fileURLWithPath: args[4], isDirectory: true))
    let model = AppModel(
      settings: .init(executable: args[1], configuration: args[2]), privateStore: store)
    model.setVisible(true)
    await model.connect()
    guard model.connected, let actor = model.actor, actor.founder, actor.mode == "manual" else {
      throw CLIFailure(
        code: "prerequisite",
        message: model.connectionError ?? "An active manual Founder is required.")
    }
    guard model.proposals.isEmpty else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Retained acceptance proposals exist. Inspect their original report or exact uncertain action; do not generate replacements."
      )
    }
    let taskQuery = ReadQuery(.task, id: taskID)
    let discussion = ReadQuery(.discussion, id: taskID)
    let message = ReadQuery(.message, id: messageID)
    let thread = ReadQuery(.threadPage, id: messageID)
    let history = ReadQuery(.messageHistory, folder: "received")
    let note = ReadQuery(.note, id: projectID, scope: "project")
    model.section = .tasks
    model.selectedTaskID = taskID
    model.taskTab = "Comments"
    model.activeQueries = [taskQuery, discussion, message, thread, note]
    for query in [
      taskQuery, discussion, ReadQuery(.entry, id: commentID), message, thread, history, note,
    ] {
      await model.load(query)
      guard model.resource(query).failure == nil, model.resource(query).value != nil else {
        throw CLIFailure(
          code: "unavailable",
          message: model.resource(query).failure ?? "A required live record was not returned.")
      }
    }
    guard model.resource(taskQuery).value?["status"]?.string == "draft",
      model.resource(taskQuery).value?["title"]?.string
        == "macOS UI release acceptance - no execution",
      model.resource(taskQuery).value?["project_id"]?.string == projectID,
      model.resource(message).value?["sender_id"]?.string == actor.id,
      model.resource(message).value?["recipient_id"]?.string == actor.id,
      model.resource(message).value?["kind"]?.string == "direct",
      (model.resource(message).value?["read_at"]?.integer ?? 0) == 0,
      model.resource(thread).items.count >= 2,
      model.discussion(taskID).threads.contains(where: { $0.id == commentID }),
      model.discussion(taskID).worklogs.count >= 1
    else {
      throw CLIFailure.protocolError(
        "Migrated QA records, rooted discussion, worklogs or explicit-read semantics differ.")
    }
    let receipt = try await model.perform(
      Mutation(.messageRead, target: messageID), draftKey: "live-explicit-read")
    await model.load(message)
    guard (model.resource(message).value?["read_at"]?.integer ?? 0) > 0 else {
      throw CLIFailure.protocolError("Explicit read acknowledgement was not visible.")
    }
    let comment = try await model.perform(
      Mutation(
        .commentAdd, target: taskID,
        body: .object([
          "body": .string(
            "Live native macOS UI acceptance: preserved root comment and source-bound observer verified; no task execution requested."
          ),
          "parent_id": .string(commentID),
        ])), draftKey: "live-threaded-comment")
    let worklog = try await model.perform(
      Mutation(
        .worklog, target: taskID,
        body: .object([
          "body": .string(
            "Authorized release acceptance: actual UI model manual write and subsequent reads verified on the existing Mac. No provider inference or task claim performed."
          )
        ])), draftKey: "live-worklog")
    await model.load(discussion)
    let group = model.discussion(taskID)
    guard
      group.threads.first(where: { $0.id == commentID })?.comments.contains(where: {
        $0.id == comment.result?.id
      }) == true,
      group.worklogs.contains(where: { $0.id == worklog.result?.id })
    else {
      throw CLIFailure.protocolError(
        "Comment/worklog writes were not projected into their separate live collections.")
    }
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: WorkspaceView(model: model).environment(\.scenePhase, .active))
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 960)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw CLIFailure(code: "render", message: "The actual live task view could not render.")
    }
    host.cacheDisplay(in: host.bounds, to: image)
    guard let bytes = image.representation(using: .png, properties: [:]), bytes.count > 10_000
    else {
      throw CLIFailure(
        code: "render", message: "The live task view did not produce meaningful native content.")
    }
    window.contentView = nil
    let report = JSONValue.object([
      "version": model.version ?? .null, "actor_id": .string(actor.id),
      "project_id": .string(projectID), "task_id": .string(taskID),
      "explicit_read_operation": .string(receipt.id), "comment_operation": .string(comment.id),
      "worklog_operation": .string(worklog.id), "native_render_bytes": .integer(Int64(bytes.count)),
      "provider_inference_started": .bool(false), "task_executed": .bool(false),
      "state": .string("verified"),
    ])
    try report.encoded(pretty: true).write(to: URL(fileURLWithPath: args[5]), options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: args[5])
    guard await model.shutdown() else {
      throw CLIFailure(code: "storage", message: model.notice ?? "Live model shutdown failed.")
    }
    print(
      "Live native macOS acceptance verified: original records, paging, threads/worklogs, deliberate read, manual writes and native rendering; no inference or task execution."
    )
  }
}
