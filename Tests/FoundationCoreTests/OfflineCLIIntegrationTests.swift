import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class OfflineCLIIntegrationTests: XCTestCase {
  func testActualFoundationCLIVersionHelpGuideAndInvalidFlag() async throws {
    guard let executable = ProcessInfo.processInfo.environment["FOUNDATION_CLI_UNDER_TEST"] else {
      if ProcessInfo.processInfo.environment["FOUNDATION_REQUIRE_CONTRACT_FIXTURES"] == "1" {
        XCTFail("Release checks require FOUNDATION_CLI_UNDER_TEST; this test must not be skipped.")
        return
      }
      throw XCTSkip(
        "Set FOUNDATION_CLI_UNDER_TEST to an explicitly built CLI to run offline-only source compatibility checks."
      )
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationOfflineContract-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
      do { try FileManager.default.removeItem(at: directory) } catch {
        XCTFail("Could not remove the exact offline fixture: \(error)")
      }
    }
    let configuration = directory.appendingPathComponent("never-created-agent.json")
    let settings = ConnectionSettings(executable: executable, configuration: configuration.path)
    let client = LocalCLI(settings: settings)
    let version = try await client.query(ReadQuery(.version))
    XCTAssertEqual(version.data["api_version"]?.integer, 2)
    XCTAssertEqual(version.data["schema_version"]?.integer, 2)
    let help = try await client.query(ReadQuery(.help))
    XCTAssertTrue(help.data["commands"]?.array?.contains(.string("message read")) == true)
    let catalog = try await client.query(ReadQuery(.guides))
    XCTAssertTrue(
      catalog.data["files"]?.array?.contains(where: { $0["path"]?.string == "COMMANDS.md" }) == true
    )
    let guide = try await client.query(ReadQuery(.guide, id: "COMMANDS.md"))
    XCTAssertTrue(guide.data["content"]?.string?.contains("message read") == true)
    let output = try await NativeProcessRunner().run(
      Invocation(settings: settings, command: ["--ui-invalid-global-flag"]))
    XCTAssertEqual(output.exitStatus, 2)
    XCTAssertThrowsError(try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)) {
      error in
      XCTAssertEqual((error as? CLIFailure)?.code, "invalid")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: configuration.path))
    let contents = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    XCTAssertTrue(contents.isEmpty, "Offline help must not initialize a configuration or state.")
  }
}
