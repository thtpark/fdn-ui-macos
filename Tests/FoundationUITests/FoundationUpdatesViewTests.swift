import AppKit
import SwiftUI
import XCTest

@testable import FoundationCore
@testable import FoundationUI

private struct UIHelperCall: Decodable {
  let home: String
  let args: [String]
}

private actor StubUpdatesBackend: AgentCLI, ProcessRunning {
  private let preview = PreviewCLI()
  private let oldCommit = String(repeating: "a", count: 40)
  private let newCommit = String(repeating: "b", count: 40)
  private let bundleHash = String(repeating: "1", count: 64)
  private let planID = "upgrade_" + String(repeating: "1", count: 32)
  let helperLogURL: URL
  var identity: JSONValue
  var actorID: String
  var installed: Set<String> = []
  var scopes: [[String]] = []
  private var observers: [UUID: AsyncThrowingStream<ObservationEvent, any Error>.Continuation] = [:]
  private var watchers: [UUID: AsyncThrowingStream<JSONValue, any Error>.Continuation] = [:]

  init(helperLogURL: URL, identity: JSONValue, actorID: String) {
    self.helperLogURL = helperLogURL
    self.identity = identity
    self.actorID = actorID
  }

  func reconfigure(identity: JSONValue, actorID: String, installed: Set<String> = []) {
    self.identity = identity
    self.actorID = actorID
    self.installed = installed
    self.scopes = []
  }

  private func actorObject() -> JSONValue {
    .object([
      "id": .string(actorID), "name": .string("Founder"), "active": .bool(true),
      "mode": .string("manual"), "founder": .bool(true), "revision": .integer(4),
    ])
  }

  private func localObject() -> JSONValue {
    .object([
      "pending_invocations": .array([]),
      "work": .object(["pending_reports": .integer(0), "mode": .string("manual")]),
      "session_fence": .object(["active": .bool(false)]),
    ])
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .identity:
      return CLIResponse(data: identity, operationID: nil, warnings: [])
    case .status:
      return CLIResponse(
        data: .object(["agent": actorObject(), "local": localObject()]),
        operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      self.watchers[id] = continuation
      continuation.onTermination = { _ in Task { await self.removeWatcher(id) } }
    }
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    let id = UUID()
    return AsyncThrowingStream { continuation in
      self.observers[id] = continuation
      continuation.yield(.connection(true))
      continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
    }
  }

  private func removeWatcher(_ id: UUID) { watchers.removeValue(forKey: id) }
  private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {}

  func close() async {
    for cont in observers.values { cont.finish() }
    observers.removeAll()
    for cont in watchers.values { cont.finish() }
    watchers.removeAll()
    await preview.close()
  }

  private func helperCompletedApply() -> Bool {
    guard let raw = try? String(contentsOf: helperLogURL, encoding: .utf8) else { return false }
    return raw.split(separator: "\n").contains { line in
      guard let entry = try? JSONDecoder().decode(UIHelperCall.self, from: Data(line.utf8)),
        let idx = entry.args.firstIndex(of: "--mode"), idx + 1 < entry.args.count
      else { return false }
      return entry.args[idx + 1] == "apply"
    }
  }

  private func release(_ platform: String) -> JSONValue {
    .object([
      "version": .string("0.3.95"), "commit": .string(newCommit), "platform": .string(platform),
      "bundle_url": .string(
        "https://github.com/thtpark/fdn/releases/download/v0.3.95/fdn-0.3.95-\(platform).zip"),
      "bundle_sha256": .string(bundleHash), "bundle_bytes": .integer(100),
    ])
  }

  func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
    -> ProcessOutput
  {
    var args = invocation.arguments
    if let idx = args.firstIndex(of: "--config"), idx + 1 < args.count {
      args.removeSubrange(idx...(idx + 1))
    }
    var opID = ""
    if let opIdx = args.firstIndex(of: "--operation-id"), opIdx + 1 < args.count {
      opID = args[opIdx + 1]
      args.removeSubrange(opIdx...(opIdx + 1))
    }
    let command = Array(args.dropFirst(min(4, args.count)))
    if helperCompletedApply() { installed.insert(actorID) }

    let data: JSONValue
    switch command.first {
    case "agent" where command.dropFirst().first == "identity":
      data = identity
    case "status":
      data = .object(["agent": actorObject(), "local": localObject()])
    case "upgrade":
      data = try handleUpgrade(Array(command.dropFirst()), operation: opID)
    default:
      throw CLIFailure.invalid("Unexpected command in UI stub")
    }
    let envelope: JSONValue = .object(["ok": .bool(true), "data": data, "warnings": .array([])])
    return ProcessOutput(stdout: try envelope.encoded(), exitStatus: 0)
  }

  private func handleUpgrade(_ args: [String], operation: String) throws -> JSONValue {
    let instanceID = identity["instance_id"]?.string ?? "server"
    let serverDone = installed.contains(instanceID)
    let founderDone = installed.contains(actorID)
    switch args.first {
    case "check":
      let platform = args.count >= 3 ? args[2] : "linux-amd64"
      return .object([
        "foundation_version": .string(serverDone ? "0.3.95" : "0.3.94"),
        "foundation_commit": .string(serverDone ? newCommit : oldCommit),
        "foundation_upgrade_available": .bool(!serverDone),
        "targets": .array([]),
        "local_version": .string(founderDone ? "0.3.95" : "0.3.94"),
        "local_commit": .string(founderDone ? newCommit : oldCommit),
        "latest": release(platform),
        "autonomous_workers_supported": .bool(true),
      ])
    case "plan":
      let targetsPath = args[2]
      let outPath = args[4]
      let decoded = try JSONDecoder().decode(
        JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: targetsPath)))
      let targets = decoded["targets"]?.array ?? []
      let nonce = String(repeating: "a", count: 43)
      let items: [JSONValue] = targets.enumerated().map { idx, item in
        var route = item.object ?? [:]
        route["via_foundation"] = .bool(true)
        let targetID = route["target_id"]?.string ?? instanceID
        let platform = route["platform"]?.string ?? "linux-amd64"
        let challenge: JSONValue = .object([
          "id": .string("\(planID).\(idx)"),
          "target_id": .string(targetID),
          "role": route["role"] ?? .string("foundation"),
          "instance_id": .string(instanceID),
          "nonce": .string(nonce),
          "expires_at": .integer(1860),
          "policy_sha256": .string(bundleHash),
          "current_version": .string("0.3.94"),
          "current_commit": .string(oldCommit),
          "generation": .integer(1),
        ])
        return .object([
          "target": .object(route),
          "proposal": .object([
            "challenge": challenge,
            "release": release(platform),
            "backup_recipient": .string("recipient"),
          ]),
          "preflight_id": .string("preflight_\(idx)\(nonce)"),
        ])
      }
      let plan: [String: JSONValue] = [
        "id": .string(planID), "state": .string("planned"),
        "operation_id": .string(operation), "items": .array(items),
        "recovery_key": .string(outPath + ".agekey"),
        "instance_id": .string(instanceID), "founder_id": .string(actorID),
        "version": .integer(2), "backup_recipient": .string("recipient"),
      ]
      try JSONValue.object(plan).encoded().write(to: URL(fileURLWithPath: outPath))
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outPath)
      return .object(["plan": .object(plan), "applied": .bool(false)])
    case "apply":
      let planPath = args[2]
      var plan =
        try JSONDecoder().decode(
          JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: planPath))
        ).object ?? [:]
      let ids = (plan["items"]?.array ?? []).compactMap {
        $0["proposal"]?["challenge"]?["target_id"]?.string
      }
      scopes.append(ids)
      plan["automatic_workers"] = .bool(true)
      plan["worker_releases"] = .array(
        ["linux-amd64", "linux-arm64", "darwin-arm64"].map(release))
      plan["state"] = .string("rollout-accepted")
      plan["rollout_window_seconds"] = .integer(14400)
      try JSONValue.object(plan).encoded().write(to: URL(fileURLWithPath: planPath))
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: planPath)
      return .object(["applied": .bool(true)])
    case "status":
      let planPath = args[2]
      let plan = try JSONDecoder().decode(
        JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
      installed.insert(instanceID)
      let items = plan["items"]?.array ?? []
      let steps: [JSONValue] = items.map { item in
        let proposal = item["proposal"] ?? .null
        let cid = proposal["challenge"]?["id"]?.string ?? "\(planID).0"
        return .object([
          "proposal": proposal,
          "state": .string("completed"),
          "reason": .string("Final verification passed."),
          "challenge_id": .string(cid),
          "permit_sha256": .string(bundleHash),
          "result": .object([
            "resume_safe": .bool(true),
            "version": .string("0.3.95"),
            "commit": .string(newCommit),
            "challenge_id": .string(cid),
            "permit_sha256": .string(bundleHash),
            "backup_sha256": .string(bundleHash),
          ]),
        ])
      }
      return .object([
        "rollout": .object([
          "id": .string(planID),
          "founder_id": .string(actorID),
          "window_seconds": .integer(14400),
          "created_at": .integer(960),
          "expires_at": .integer(15360),
          "state": .string("completed"),
          "reason": .string(""),
          "steps": .array(steps),
        ])
      ])
    default:
      throw CLIFailure.invalid("Unexpected upgrade subcommand")
    }
  }
}

@MainActor final class FoundationUpdatesViewTests: XCTestCase {
  func testFounderViewShowsServerAndAggregateWorkersButPreviewCannotInstall() async throws {
    let model = AppModel(preview: true)
    await model.connect()
    let updates = try XCTUnwrap(model.updates)
    updates.refresh()
    XCTAssertEqual(updates.targets.map(\.name), ["Foundation", "Founder"])
    XCTAssertEqual(updates.fleetStatus?.total, 4)
    XCTAssertEqual(updates.fleetStatus?.manual, 1)
    XCTAssertNil(updates.fleetObservationID)
    XCTAssertFalse(model.mayUpdateFoundation)
    let view = FoundationUpdatesSheet(model: model, updates: updates)
    XCTAssertEqual(view.actionTitle, "Update Foundation")
    XCTAssertEqual(view.subtitle, "Foundation 0.3.95 is available")
    XCTAssertEqual(view.installationTitle, "Installation")
    XCTAssertFalse(updates.showingAgentProgress)
    try await render(view, height: 496, suffix: "")
    updates.showAgentProgress(true)
    XCTAssertTrue(updates.showingAgentProgress)
    XCTAssertNil(updates.fleetObservationID)
    try await render(view, height: 568, suffix: "-progress")
    model.disconnect()
    XCTAssertNil(model.updates)
  }

  func testEmptyConfigPrecheckSecondaryDeviceLabelsAndReconnectRenderTruthfully() async throws {
    let defaults = UserDefaults.standard
    let savedExec = defaults.object(forKey: "cliExecutable")
    let savedConfig = defaults.object(forKey: "cliConfiguration")
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("UpdatesUIPrecheck-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    addTeardownBlock {
      if let savedExec {
        defaults.set(savedExec, forKey: "cliExecutable")
      } else {
        defaults.removeObject(forKey: "cliExecutable")
      }
      if let savedConfig {
        defaults.set(savedConfig, forKey: "cliConfiguration")
      } else {
        defaults.removeObject(forKey: "cliConfiguration")
      }
      try? FileManager.default.removeItem(at: root)
    }

    let homeDir = root.appendingPathComponent("home", isDirectory: true)
    try FileManager.default.createDirectory(
      at: homeDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let helperLog = root.appendingPathComponent("ui-helper.jsonl")
    let helperURL = root.appendingPathComponent("FoundationFounderUpdate")
    let helperScript = """
      #!/bin/sh
      set -eu
      umask 077
      log_path='\(helperLog.path)'
      mode=''
      version=''
      commit=''
      args_json=''
      sep=''
      while [ "$#" -gt 0 ]; do
        arg="$1"
        args_json="${args_json}${sep}\\"${arg}\\""
        sep=','
        case "$arg" in
          --mode) mode="$2" ;;
          --version) version="$2" ;;
          --commit) commit="$2" ;;
        esac
        shift
      done
      printf '{"home":"%s","args":[%s]}\\n' "${HOME:-}" "$args_json" >> "$log_path"
      if [ "$mode" = "precheck" ]; then
        printf '{"phase":"ready","message":"Ready"}\\n'
      else
        printf '{"phase":"verified","message":"Verified","version":"%s","commit":"%s","official_rollbacks":1,"protected_archives":0,"current_rollback":true}\\n' "$version" "$commit"
      fi
      """
    try Data(helperScript.utf8).write(to: helperURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)

    let actorID = PreviewIDs.mira
    let originalIdentity: JSONValue = .object([
      "state": .string("active"),
      "instance_id": .string("foundation_primary"),
      "agent_id": .string(actorID),
      "generation": .integer(2),
    ])
    let backend = StubUpdatesBackend(
      helperLogURL: helperLog, identity: originalIdentity, actorID: actorID)

    let storeRoot = root.appendingPathComponent("private-store", isDirectory: true)
    let model = AppModel(
      preview: false,
      settings: ConnectionSettings(executable: "/fixture/agent-cli", configuration: ""),
      privateStore: PrivateStore(root: storeRoot),
      client: backend)
    model.setVisible(true)
    var useMissingHelper = false
    model.updatesFactory = { settings, binding, preview in
      let rolloutRoot = root.appendingPathComponent(
        "rollout-\(UUID().uuidString)", isDirectory: true)
      try? FileManager.default.createDirectory(
        at: rolloutRoot, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      let remote = FoundationRollout(
        settings: settings, binding: binding, root: rolloutRoot, runner: backend)
      let founder: (any FounderUpdating)? =
        preview || binding.isSecondaryDevice || useMissingHelper
        ? nil
        : FounderInstallation(
          binding: binding, settings: settings, executable: helperURL, runner: backend,
          environment: ["HOME": homeDir.path])
      return FoundationUpdates(
        settings: settings, binding: binding, preview: preview, source: remote,
        founder: founder, delay: .milliseconds(1))
    }

    // 1. Original Founder with empty configuration and missing default config file surfaces prerequisite warning.
    await model.connect()
    let firstUpdates = try XCTUnwrap(model.updates)
    let missingView = FoundationUpdatesSheet(model: model, updates: firstUpdates)
    try await withHostedSheet(missingView, updates: firstUpdates) { capture in
      XCTAssertFalse(firstUpdates.isSecondaryFounderDevice)
      XCTAssertTrue(model.mayUpdateFoundation)
      await model.updateFoundation()
      let missingFailure = try XCTUnwrap(firstUpdates.failure)
      XCTAssertFalse(missingFailure.contains("/"))
      XCTAssertEqual(missingView.subtitle, "Update needs attention")
      let missingText = try await capture("macos_updates_missing_config_precheck_warning.png")
      XCTAssertTrue(missingText.contains("Founder on this Mac"), missingText)
      XCTAssertTrue(missingText.contains("missing"), missingText)
    }

    // 2. Unavailable helper on original Founder disables Update Foundation with clear notice.
    useMissingHelper = true
    model.disconnect()
    XCTAssertNil(model.updates)
    await model.connect()
    let noHelperUpdates = try XCTUnwrap(model.updates)
    let noHelperView = FoundationUpdatesSheet(model: model, updates: noHelperUpdates)
    try await withHostedSheet(noHelperView, updates: noHelperUpdates) { capture in
      XCTAssertTrue(noHelperUpdates.needsLocalHelper)
      XCTAssertFalse(model.mayUpdateFoundation)
      XCTAssertEqual(noHelperView.note, "This Mac build is missing the signed Founder updater.")
      let noHelperText = try await capture(nil)
      XCTAssertTrue(noHelperText.contains("missing the signed Founder updater"), noHelperText)
    }

    // 3. Reconnect with valid default <HOME>/.foundation/config/agent.json and empty Connection configuration.
    useMissingHelper = false
    let defaultConfigDir = homeDir.appendingPathComponent(".foundation/config", isDirectory: true)
    try FileManager.default.createDirectory(
      at: defaultConfigDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700],
      ofItemAtPath: homeDir.appendingPathComponent(".foundation").path)
    let defaultConfigFile = defaultConfigDir.appendingPathComponent("agent.json")
    try Data(#"{"mode":"manual","provider":"codex"}"#.utf8).write(to: defaultConfigFile)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: defaultConfigFile.path)

    // Editing settings while connected disables mayUpdateFoundation until deliberate reconnect.
    model.settings.configuration = defaultConfigFile.path
    XCTAssertFalse(model.mayUpdateFoundation)
    model.settings.configuration = ""
    model.disconnect()
    await model.connect()

    let primaryUpdates = try XCTUnwrap(model.updates)
    let primaryView = FoundationUpdatesSheet(model: model, updates: primaryUpdates)
    try await withHostedSheet(primaryView, updates: primaryUpdates) { capture in
      XCTAssertTrue(model.mayUpdateFoundation)
      XCTAssertEqual(
        primaryView.installationName(primaryUpdates.targets[1], index: 1),
        "Founder on this Mac")
      XCTAssertEqual(primaryView.actionTitle, "Update Foundation")
      let primaryReadyText = try await capture("macos_updates_original_empty_config_ready.png")
      XCTAssertTrue(primaryReadyText.contains("Founder on this Mac"), primaryReadyText)
      XCTAssertTrue(primaryReadyText.contains("After server"), primaryReadyText)

      await model.updateFoundation()
      XCTAssertNil(primaryUpdates.failure)
      XCTAssertTrue(primaryUpdates.upToDate)
      XCTAssertFalse(primaryView.showsPrimaryAction)
      XCTAssertEqual(primaryView.subtitle, "Foundation and Founder are up to date")
      let primaryDoneText = try await capture("macos_updates_original_empty_config_completed.png")
      XCTAssertTrue(
        primaryDoneText.contains("Foundation and Founder are up to date"), primaryDoneText)
    }

    // 4. Reconnect as a secondary Founder device: truthful device label, server-only update preserved,
    // and no local Founder installation offered afterward.
    model.disconnect()
    XCTAssertNil(model.updates)
    let secondaryIdentity: JSONValue = .object([
      "state": .string("active"),
      "instance_id": .string("foundation_primary"),
      "agent_id": .string(actorID),
      "device_id": .string("device_secondary_mac"),
      "generation": .integer(2),
    ])
    await backend.reconfigure(identity: secondaryIdentity, actorID: actorID, installed: [])
    if FileManager.default.fileExists(atPath: helperLog.path) {
      try FileManager.default.removeItem(at: helperLog)
    }

    await model.connect()
    let secondaryUpdates = try XCTUnwrap(model.updates)
    let secondaryView = FoundationUpdatesSheet(model: model, updates: secondaryUpdates)
    try await withHostedSheet(secondaryView, updates: secondaryUpdates) { capture in
      XCTAssertTrue(secondaryUpdates.isSecondaryFounderDevice)
      XCTAssertFalse(secondaryUpdates.needsLocalHelper)
      XCTAssertTrue(model.mayUpdateFoundation)
      XCTAssertEqual(
        secondaryView.installationName(secondaryUpdates.targets[1], index: 1),
        "Secondary Founder device")
      XCTAssertEqual(
        secondaryView.presentation(secondaryUpdates.targets[1]).label, "Manual update")
      XCTAssertTrue(secondaryView.showsPrimaryAction)
      XCTAssertEqual(secondaryView.actionTitle, "Update Foundation")
      let secondaryReadyText = try await capture("macos_updates_secondary_device_server_ready.png")
      XCTAssertTrue(secondaryReadyText.contains("Secondary Founder device"), secondaryReadyText)
      XCTAssertTrue(secondaryReadyText.contains("Manual update"), secondaryReadyText)
      XCTAssertFalse(secondaryReadyText.contains("Founder on this Mac"), secondaryReadyText)

      await model.updateFoundation()
      XCTAssertNil(secondaryUpdates.failure)
      XCTAssertTrue(secondaryUpdates.remoteUpToDate)
      XCTAssertFalse(secondaryUpdates.upToDate)
      XCTAssertFalse(model.mayUpdateFoundation)
      XCTAssertFalse(FileManager.default.fileExists(atPath: helperLog.path))

      XCTAssertFalse(secondaryView.showsPrimaryAction)
      XCTAssertNotEqual(secondaryView.actionTitle, "Finish on This Mac")
      XCTAssertEqual(secondaryView.subtitle, "Foundation server is up to date")
      XCTAssertEqual(
        secondaryView.note,
        "Local Founder updates run only on the original enrolled Mac. Finish there, and update this device’s CLI separately."
      )
      let secondaryCurrentText = try await capture(
        "macos_updates_secondary_device_server_current.png")
      XCTAssertTrue(
        secondaryCurrentText.contains("Foundation server is up to date"), secondaryCurrentText)
      XCTAssertTrue(
        secondaryCurrentText.contains("Secondary Founder device"), secondaryCurrentText)
      XCTAssertTrue(
        secondaryCurrentText.contains("original enrolled Mac"), secondaryCurrentText)
      XCTAssertFalse(secondaryCurrentText.contains("Finish on This Mac"), secondaryCurrentText)
      XCTAssertFalse(secondaryCurrentText.contains("Founder on this Mac"), secondaryCurrentText)
    }

    model.disconnect()
  }

  private func withHostedSheet(
    _ view: FoundationUpdatesSheet,
    updates: FoundationUpdates,
    body:
      @MainActor (@MainActor (_ evidenceName: String?) async throws -> String) async throws
      -> Void
  ) async throws {
    _ = NSApplication.shared
    let controller = NSHostingController(rootView: view)
    let window = labelTestWindow(
      frame: NSRect(x: -18000, y: -18000, width: 586, height: 496),
      highResolution: true)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }
    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    for _ in 0..<500 where updates.checking { try await Task.sleep(for: .milliseconds(2)) }
    if updates.snapshot == nil {
      updates.refresh()
      for _ in 0..<500 where updates.checking { try await Task.sleep(for: .milliseconds(2)) }
    }
    try await body { evidenceName in
      let height = view.sheetHeight
      window.setContentSize(NSSize(width: 586, height: height))
      controller.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(200))
      let retina = try captureRetinaBitmap(controller.view)
      XCTAssertEqual(retina.pixelsWide, 1172)
      XCTAssertEqual(retina.pixelsHigh, Int(height * 2))
      if let evidenceName,
        let dir = ProcessInfo.processInfo.environment["FOUNDATION_UPDATE_EVIDENCE_DIR"]
      {
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let png = try XCTUnwrap(retina.representation(using: .png, properties: [:]))
        try png.write(to: outDir.appendingPathComponent(evidenceName))
      }
      return try nativeLabelText(in: controller.view)
    }
  }

  private func render(_ view: FoundationUpdatesSheet, height: CGFloat, suffix: String) async throws
  {
    XCTAssertEqual(view.sheetHeight, height)
    _ = NSApplication.shared
    let controller = NSHostingController(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: -18000, y: -18000, width: 586, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }
    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    let image = try captureRetinaBitmap(controller.view)
    XCTAssertEqual(image.pixelsWide, 1172)
    XCTAssertEqual(image.pixelsHigh, Int(height * 2))
    if let path = ProcessInfo.processInfo.environment["FOUNDATION_UPDATE_PREVIEW"] {
      let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      let url = URL(fileURLWithPath: path)
      let name = url.deletingPathExtension().lastPathComponent + suffix + ".png"
      try data.write(to: url.deletingLastPathComponent().appendingPathComponent(name))
    }
  }
}
