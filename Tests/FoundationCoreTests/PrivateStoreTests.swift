import Darwin
import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class PrivateStoreTests: XCTestCase {
  private var temporary: URL!
  override func setUp() async throws { try createFixture() }
  override func tearDown() async throws { try removeFixture() }
  private func createFixture() throws {
    temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationStoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  private func removeFixture() throws { try FileManager.default.removeItem(at: temporary) }
  private func binding(_ generation: Int64 = 1) throws -> IdentityBinding {
    try IdentityBinding(
      .object([
        "agent_id": .string("agent_fixture"), "instance_id": .string("instance_fixture"),
        "generation": .integer(generation),
      ]))
  }

  func testStablePrivateDraftNamesReopenAndGenerationIsolation() async throws {
    let root = temporary.appendingPathComponent("private")
    let store = PrivateStore(root: root)
    let owner = try binding()
    let draft = JSONValue.object(["body": .string("Private unsent text"), "basis": .integer(7)])
    try await store.saveDraft(draft, key: "note:company", binding: owner)
    for _ in 0..<10 {
      let restored = try await PrivateStore(root: root).draft(key: "note:company", binding: owner)
      XCTAssertEqual(restored, draft)
    }
    let otherGeneration = try await store.draft(key: "note:company", binding: binding(2))
    XCTAssertNil(otherGeneration)
    let files = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil)
    XCTAssertEqual(files.count, 1)
    var info = stat()
    XCTAssertEqual(lstat(root.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o700)
    XCTAssertEqual(lstat(files[0].path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    try await store.deleteDraft(key: "note:company", binding: owner)
    let missing = try await store.draft(key: "note:company", binding: owner)
    XCTAssertNil(missing)
  }

  func testProposalReopenPreservesExactInputRevisionOperationAndUnknownState() async throws {
    let root = temporary.appendingPathComponent("private")
    let owner = try binding()
    let store = PrivateStore(root: root)
    var proposal = Proposal(
      binding: owner, settings: .init(executable: "/fixture", configuration: "/private/config"),
      mutation: Mutation(
        .noteSet,
        body: .object([
          "scope": .string("company"), "content": .string("exact\nbody"),
          "reason": .string("Reviewed"),
        ]), revision: 7))
    proposal.state = .uncertain
    try await store.save(proposal)
    let reopened = try await PrivateStore(root: root).proposals(binding: owner)
    XCTAssertEqual(reopened, [proposal])
    XCTAssertEqual(try reopened[0].mutation.body.encoded(), try proposal.mutation.body.encoded())
    let other = try await store.proposals(binding: binding(2))
    XCTAssertTrue(other.isEmpty)
  }

  func testUnsafeDirectoryAndSymlinkAreRejectedWithoutAdoption() async throws {
    let unsafe = temporary.appendingPathComponent("unsafe")
    try FileManager.default.createDirectory(
      at: unsafe, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
    do {
      try await PrivateStore(root: unsafe).saveDraft(
        .string("secret"), key: "draft", binding: binding())
      XCTFail("Expected unsafe-directory refusal")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied") }
    var info = stat()
    XCTAssertEqual(lstat(unsafe.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o755)
    let link = temporary.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unsafe)
    do {
      _ = try await PrivateStore(root: link).proposals(binding: binding())
      XCTFail("Expected symlink refusal")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied") }
  }
}
