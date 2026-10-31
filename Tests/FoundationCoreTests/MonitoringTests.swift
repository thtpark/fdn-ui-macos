import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class MonitoringTests: XCTestCase {
  private var root: URL!
  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationMonitoring-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

  func testEnvironmentIsComputerBoundAndMissingCountsAreNotZero() async throws {
    let cli = PreviewCLI()
    let query = ReadQuery(.environment, id: PreviewIDs.atlas)
    XCTAssertEqual(try query.arguments(), ["agent", "environment", PreviewIDs.atlas])
    let response = try await cli.query(query)
    try query.validate(response.data)
    let computer = try XCTUnwrap(response.data["computers"]?.array?.first)
    XCTAssertEqual(computer["binding_id"]?.string, PreviewIDs.atlas)
    XCTAssertEqual(computer["observation"]?["cpu"]?["logical_cores"]?.integer, 8)
    XCTAssertEqual(EnvironmentDisplay.bytes(nil), "Not reported")
    XCTAssertNotEqual(
      EnvironmentDisplay.bytes(computer["observation"]?["memory"]?["total_bytes"]), "Not reported")
    XCTAssertThrowsError(try query.validate(.object(["agent_id": .string(PreviewIDs.atlas)])))
  }

  func testAnnouncementRequestDefaultsAndUpgradePresetPreserveApprovalBoundary() async throws {
    let cli = PreviewCLI()
    let audience = try await cli.query(ReadQuery(.announcementAudience, scope: "global")).data
    var draft = AnnouncementDraft()
    XCTAssertEqual(draft.kind, "request")
    draft.title = "Inspect environment"
    draft.body = "Read the allowed system observations and report actual results."
    let request = try draft.mutation(audience: audience)
    XCTAssertEqual(try request.arguments(), ["announcement", "send", "--input", "-"])
    XCTAssertEqual(request.body["recipient_ids"]?.array?.count, 2)
    XCTAssertNil(request.body["upgrade"])
    draft.useUpgradeRequest()
    let upgrade = try draft.mutation(audience: audience)
    XCTAssertEqual(upgrade.body["kind"]?.string, "upgrade-request")
    XCTAssertTrue(draft.body.contains("Founder-approved native permit"))
    XCTAssertNil(upgrade.body["upgrade"])
    XCTAssertThrowsError(
      try draft.mutation(audience: .object(["scope": .string("global"), "recipients": .array([])])))
  }

  func testAnnouncementDraftIsPrivateAndSenderCanFollowEachDelivery() async throws {
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: root.appendingPathComponent("private")))
    model.setVisible(true)
    await model.connect()
    let composer = AnnouncementComposer(model: model, request: AnnouncementRequest())
    await composer.restore()
    XCTAssertTrue(model.announcementAuthorityAvailable)
    composer.draft.title = "A fixture action request"
    composer.draft.body = "Inspect only permitted resources and report results."
    let kept = await composer.keepDraft()
    XCTAssertTrue(kept)
    let restored = AnnouncementComposer(model: model, request: AnnouncementRequest())
    await restored.restore()
    XCTAssertEqual(restored.draft, composer.draft)
    await restored.send()
    XCTAssertNil(restored.failure)
    let deliveries = try XCTUnwrap(restored.result?["deliveries"]?.array)
    XCTAssertEqual(deliveries.count, 2)
    for delivery in deliveries {
      let id = try delivery.requiredString("message_id")
      await model.load(ReadQuery(.message, id: id))
      let message = try XCTUnwrap(model.resource(ReadQuery(.message, id: id)).value)
      XCTAssertEqual(message["announcement"]?["kind"]?.string, "request")
      XCTAssertEqual(message["response_requested"]?.boolean, true)
      XCTAssertNil(message["read_at"])
    }
    await model.shutdown()
  }

  func testOrdinaryWorkerCannotPreviewOrSendGlobalAnnouncement() async throws {
    let cli = PreviewCLI(founder: false)
    do {
      _ = try await cli.query(ReadQuery(.announcementAudience, scope: "global"))
      XCTFail("ordinary worker acquired broadcast authority")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied") }
  }
}
