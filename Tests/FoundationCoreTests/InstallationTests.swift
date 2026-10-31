#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import XCTest

  @testable import FoundationCore

  @MainActor
  final class InstallationTests: XCTestCase {
    func testAppInstallAndReplacementPreserveSettingsDraftsAndOriginalProposals() async throws {
      guard let path = ProcessInfo.processInfo.environment["FOUNDATION_APP_UNDER_TEST"] else {
        if ProcessInfo.processInfo.environment["FOUNDATION_REQUIRE_CONTRACT_FIXTURES"] == "1" {
          XCTFail("Release checks require FOUNDATION_APP_UNDER_TEST.")
          return
        }
        throw XCTSkip("Set FOUNDATION_APP_UNDER_TEST to verify real app installation/update.")
      }
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "FoundationInstall-\(UUID().uuidString)")
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      let preferencesName = "FoundationInstall-\(UUID().uuidString)"
      let preferences = try XCTUnwrap(UserDefaults(suiteName: preferencesName))
      defer {
        preferences.removePersistentDomain(forName: preferencesName)
        do { try FileManager.default.removeItem(at: root) } catch {
          XCTFail("Installation fixture cleanup failed: \(error)")
        }
      }
      let preview = PreviewCLI()
      let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
      let store = PrivateStore(
        root: root.appendingPathComponent("Application Support/FoundationDesktop"))
      let settings = ConnectionSettings(
        executable: "/fixture/installed/agent-cli", configuration: "/fixture/private/agent.json")
      let mutation = Mutation(
        .messageSend,
        body: .object([
          "recipient_id": .string(PreviewIDs.atlas),
          "body": .string("An unresolved fictional installation-test action."),
          "origin": .string("human"), "kind": .string("direct"), "response_requested": .bool(false),
        ]))
      var proposal = Proposal(
        binding: binding, settings: settings, mutation: mutation, draftKey: "retained-draft")
      proposal.state = .uncertain
      try await store.save(proposal)
      let draft = JSONValue.object(["body": .string("Keep this unpublished text across updates.")])
      try await store.saveDraft(draft, key: "retained-draft", binding: binding)
      preferences.set(settings.executable, forKey: "cliExecutable")
      preferences.set(settings.configuration, forKey: "cliConfiguration")
      let identity = root.appendingPathComponent("unrelated-identity.json")
      let identityBytes = Data("Synthetic independent identity state, never imported.".utf8)
      try identityBytes.write(to: identity)

      let app = root.appendingPathComponent("Applications/Foundation.app")
      try FileManager.default.createDirectory(
        at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
      try run("/usr/bin/ditto", [path, app.path])
      try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
      try await launchPreview(app)
      let backup = root.appendingPathComponent("Applications/Foundation.previous.app")
      try FileManager.default.moveItem(at: app, to: backup)
      do {
        try run("/usr/bin/ditto", [path, app.path])
        try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
      } catch {
        if FileManager.default.fileExists(atPath: app.path) {
          try FileManager.default.removeItem(at: app)
        }
        try FileManager.default.moveItem(at: backup, to: app)
        throw error
      }
      try await launchPreview(app)
      let retained = try await store.proposals(binding: binding)
      XCTAssertEqual(retained, [proposal])
      let restoredDraft = try await store.draft(key: "retained-draft", binding: binding)
      XCTAssertEqual(restoredDraft, draft)
      XCTAssertEqual(preferences.string(forKey: "cliExecutable"), settings.executable)
      XCTAssertEqual(preferences.string(forKey: "cliConfiguration"), settings.configuration)
      XCTAssertEqual(try Data(contentsOf: identity), identityBytes)
      XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
      let metadataURL = app.appendingPathComponent("Contents/Resources/FoundationBuild.json")
      let metadata = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: metadataURL))
      XCTAssertEqual(metadata["architecture"]?.string, "arm64")
      for relative in [
        "noVNC/core/rfb.js", "noVNC/LICENSE.txt", "SwiftTerm-LICENSE",
      ] {
        XCTAssertTrue(
          FileManager.default.fileExists(
            atPath: app.appendingPathComponent("Contents/Resources").appendingPathComponent(
              relative
            ).path),
          "The installed app must contain its built-in viewer and notices.")
      }
    }

    private func launchPreview(_ app: URL) async throws {
      let child = Process()
      child.executableURL = app.appendingPathComponent("Contents/MacOS/FoundationDesktop")
      child.arguments = ["--preview"]
      child.standardOutput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      try child.run()
      defer {
        if child.isRunning { child.terminate() }
        child.waitUntilExit()
      }
      let deadline = Date().addingTimeInterval(15)
      while child.isRunning && Date() < deadline {
        let windows =
          CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let visible = windows.contains {
          ($0[kCGWindowOwnerPID as String] as? Int32) == child.processIdentifier
            && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        if visible { return }
        try await Task.sleep(for: .milliseconds(100))
      }
      XCTFail("The installed preview did not open a visible native window.")
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
      let child = Process()
      child.executableURL = URL(fileURLWithPath: executable)
      child.arguments = arguments
      child.standardOutput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      try child.run()
      child.waitUntilExit()
      guard child.terminationStatus == 0 else {
        throw CLIFailure(
          code: "installation",
          message:
            "\(URL(fileURLWithPath: executable).lastPathComponent) failed with exit \(child.terminationStatus)."
        )
      }
    }
  }
#endif
