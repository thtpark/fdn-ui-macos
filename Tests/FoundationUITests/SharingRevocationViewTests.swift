import AppKit
import Foundation
import FoundationCore
import FoundationMedia
import SwiftUI
import Vision
import XCTest

@testable import FoundationUI

private struct RecordedRevokeRequest: Equatable, Sendable {
  let operationID: String
  let target: String
  let reason: String
  let revision: Int64?
}

private actor SharingRevocationFixtureCLI: AgentCLI {
  private let preview: PreviewCLI
  private var grants: [JSONValue]
  private var recordedRevokes: [RecordedRevokeRequest] = []
  private var grantsQueryCount = 0
  private var forcedRejection: CLIFailure?
  private var holdNextMutation = false
  private var heldContinuation: CheckedContinuation<Void, Never>?

  init(founder: Bool = true, initialGrant: JSONValue) {
    self.preview = PreviewCLI(founder: founder)
    self.grants = [initialGrant]
  }

  func revokes() -> [RecordedRevokeRequest] {
    recordedRevokes
  }

  func currentGrantsQueryCount() -> Int {
    grantsQueryCount
  }

  func setForcedRejection(_ error: CLIFailure?) {
    forcedRejection = error
  }

  func setHoldNextMutation(_ hold: Bool) {
    holdNextMutation = hold
  }

  func releaseHeldMutation() {
    heldContinuation?.resume()
    heldContinuation = nil
  }

  func isHoldingMutation() -> Bool {
    heldContinuation != nil
  }

  func replaceGrant(_ updated: JSONValue) {
    if let idx = grants.firstIndex(where: { $0.id == updated.id }) {
      grants[idx] = updated
    } else {
      grants.append(updated)
    }
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .sharing:
      return CLIResponse(
        data: .object([
          "agent_id": .string(query.id),
          "terminals": .array([
            .object([
              "id": .string("shell"),
              "name": .string("Managed shell"),
              "generation": .string("term_gen_1"),
              "kind": .string("shell"),
              "can_input": .bool(true),
              "protected": .bool(false),
            ])
          ]),
          "terminal_id": .string("shell"),
          "screen_id": .string(""),
          "terminal_backend": .string("pty"),
          "protected": .bool(false),
          "revision": .integer(1),
          "selection_revision": .integer(1),
          "server_observed_at": .integer(1_798_610_000),
        ]),
        operationID: nil,
        warnings: [])
    case .sharingSessions:
      return CLIResponse(data: .array([]), operationID: nil, warnings: [])
    case .grants:
      grantsQueryCount += 1
      return CLIResponse(
        data: .array(grants.filter { $0["active"]?.boolean == true }),
        operationID: nil,
        warnings: [])
    case .grant:
      guard let found = grants.first(where: { $0.id == query.id }) else {
        throw CLIFailure(code: "not-found", message: "Viewing approval not found.")
      }
      return CLIResponse(data: found, operationID: nil, warnings: [])
    case .help:
      let response = try await preview.query(query)
      var help = try XCTUnwrap(response.data.object)
      var commands = try XCTUnwrap(help["commands"]?.array)
      commands += [
        "share open", "share status", "share select", "share approve", "share revoke",
        "share show", "share sessions",
      ].map(JSONValue.string)
      help["commands"] = .array(commands)
      return CLIResponse(data: .object(help), operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    guard mutation.kind == .sharingRevoke else {
      throw CLIFailure.invalid("Unexpected mutation kind \(mutation.kind) in revocation test.")
    }
    recordedRevokes.append(
      RecordedRevokeRequest(
        operationID: operationID,
        target: mutation.target,
        reason: mutation.body["reason"]?.string ?? "",
        revision: mutation.revision))

    if holdNextMutation {
      holdNextMutation = false
      await withCheckedContinuation { continuation in
        heldContinuation = continuation
      }
    }

    if let forcedRejection {
      throw forcedRejection
    }

    guard let idx = grants.firstIndex(where: { $0.id == mutation.target }),
      var obj = grants[idx].object
    else {
      throw CLIFailure(code: "not-found", message: "Viewing approval not found.")
    }
    let currentRev = obj["revision"]?.integer ?? 1
    guard mutation.revision == currentRev else {
      throw CLIFailure(
        code: "conflict",
        message: "Expected grant revision \(mutation.revision ?? -1), found \(currentRev).")
    }
    obj["active"] = .bool(false)
    obj["reason"] = mutation.body["reason"] ?? .string("")
    obj["revision"] = .integer(currentRev + 1)
    let updated = JSONValue.object(obj)
    grants[idx] = updated
    return CLIResponse(data: updated, operationID: operationID, warnings: [])
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    AsyncThrowingStream { _ in }
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { _ in }
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async { await preview.close() }
}

@MainActor
final class SharingRevocationViewTests: XCTestCase {
  private func saveEvidenceBitmap(_ view: NSView, filename: String) throws -> String {
    view.layoutSubtreeIfNeeded()
    let bitmap = try captureRetinaBitmap(view)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let dir = ProcessInfo.processInfo.environment["FOUNDATION_REVOCATION_EVIDENCE_DIR"],
      !dir.isEmpty
    {
      let outURL = URL(fileURLWithPath: dir, isDirectory: true)
      try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
      try png.write(to: outURL.appendingPathComponent(filename), options: .atomic)
    }
    let rawCG = try XCTUnwrap(bitmap.cgImage)
    let width = rawCG.width
    let height = rawCG.height
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: width, height: height))
    let composited = try XCTUnwrap(ctx.makeImage())
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: composited, options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }

  private func waitUntil(
    timeoutMs: Int = 2500,
    condition: @MainActor () async -> Bool
  ) async -> Bool {
    let iterations = max(1, timeoutMs / 25)
    for _ in 0..<iterations {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(25))
    }
    return await condition()
  }

  func testDelegatedViewingRevocationConfirmationGuardsSingleRequestRefreshAndErrors() async throws
  {
    _ = NSApplication.shared
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SharingRevocationViewTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let expiryTimestamp: Int64 = 1_798_650_000
    let initialGrant: JSONValue = .object([
      "id": .string("grant_sharing_1"),
      "purpose": .string("sharing"),
      "requester_id": .string(PreviewIDs.ember),
      "target_id": .string(PreviewIDs.atlas),
      "project_id": .string(PreviewIDs.project),
      "mode": .string("both"),
      "desktop_fallback": .bool(true),
      "active": .bool(true),
      "expires_at": .integer(expiryTimestamp),
      "revision": .integer(3),
      "reason": .string("Bounded troubleshooting view"),
    ])

    let cli = SharingRevocationFixtureCLI(founder: true, initialGrant: initialGrant)
    let model = AppModel(
      settings: ConnectionSettings(executable: "/synthetic-founder-cli"),
      privateStore: PrivateStore(root: tempRoot.appendingPathComponent("founder")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agents))
    await model.load(ReadQuery(.projects))
    await model.load(ReadQuery(.grants))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas))

    let revocation = SharingRevocationController()
    let rootView = VStack(alignment: .leading, spacing: 0) {
      SharingReview(
        model: model, target: PreviewIDs.atlas, section: .access, revocation: revocation
      ) { _, _ in }
      .padding(20)
      Spacer(minLength: 0)
    }
    .frame(width: 640, height: 420, alignment: .topLeading)
    .background(Color.workspaceCanvas)
    .environment(\.colorScheme, .light)

    let controller = NSHostingController(rootView: rootView)
    let window = labelTestWindow(
      frame: NSRect(x: -16000, y: -16000, width: 640, height: 420), highResolution: true)
    window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      if let sheet = window.attachedSheet { window.endSheet(sheet) }
      window.orderOut(nil)
      window.contentViewController = nil
    }

    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))

    // 1. Initial list renders active viewing approval and "Revoke…" button; beginning revocation opens sheet without writing.
    let listOCR = try saveEvidenceBitmap(
      controller.view, filename: "macos-01-active-grant-list.png")
    XCTAssertTrue(listOCR.localizedCaseInsensitiveContains("Delegated viewing"), listOCR)
    XCTAssertTrue(listOCR.localizedCaseInsensitiveContains("Approval for Ember"), listOCR)
    XCTAssertTrue(listOCR.localizedCaseInsensitiveContains("Revoke"), listOCR)

    revocation.begin(
      grant: initialGrant, target: PreviewIDs.atlas, available: true, model: model)
    let sheetAppeared = await waitUntil { window.attachedSheet != nil }
    XCTAssertTrue(sheetAppeared, "Beginning revocation must present confirmation sheet")
    let revokesAfterOpen = await cli.revokes()
    XCTAssertTrue(revokesAfterOpen.isEmpty, "Opening confirmation must not send a write")

    // 2. Confirmation sheet shows delegate, target, scope, and expiry; blank/whitespace reason disables confirmation.
    var sheetWindow = try XCTUnwrap(window.attachedSheet)
    sheetWindow.appearance = NSAppearance(named: .aqua)
    var sheetContent = try XCTUnwrap(sheetWindow.contentView)
    try await Task.sleep(for: .milliseconds(180))

    var candidate = try XCTUnwrap(revocation.candidate)
    XCTAssertEqual(candidate.delegateName, "Ember")
    XCTAssertEqual(candidate.targetName, "Atlas")
    XCTAssertEqual(
      candidate.scopeDescription,
      SharingReview.grantScopeDescription(initialGrant, model: model))
    XCTAssertEqual(
      candidate.expiryDescription,
      SharingReview.grantExpiryDescription(initialGrant))
    XCTAssertEqual(candidate.revision, 3)

    let sheetOCR = try saveEvidenceBitmap(
      sheetContent, filename: "macos-02-confirmation-details-blank-reason.png")
    for expected in [
      "Revoke delegated viewing?",
      "Delegate", "Ember",
      "Target", "Atlas",
      "Scope", "Terminal and screen", "Whole-desktop fallback permitted",
      "Expiry",
      "Confirm revocation",
      "Cancel",
    ] {
      XCTAssertTrue(
        sheetOCR.localizedCaseInsensitiveContains(expected),
        "Confirmation sheet missing '\(expected)' in OCR: \(sheetOCR)")
    }

    XCTAssertEqual(revocation.reason, "")
    XCTAssertFalse(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model))
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    var revokesAfterBlank = await cli.revokes()
    XCTAssertTrue(revokesAfterBlank.isEmpty, "Blank reason must block confirmation")

    revocation.reason = "   \t\n  "
    XCTAssertFalse(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model),
      "Whitespace-only reason must keep Confirm disabled")
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    revokesAfterBlank = await cli.revokes()
    XCTAssertTrue(revokesAfterBlank.isEmpty, "Whitespace-only reason must not write")

    // 3. Cancel closes sheet without writing and clears draft reason.
    revocation.reason = "Draft reason cancelled by Founder"
    XCTAssertTrue(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model))
    revocation.cancel()
    let closedOnCancel = await waitUntil { window.attachedSheet == nil }
    XCTAssertTrue(closedOnCancel, "Cancel must dismiss the confirmation sheet")
    XCTAssertEqual(revocation.reason, "")
    XCTAssertNil(revocation.candidate)
    let revokesAfterCancel = await cli.revokes()
    XCTAssertTrue(revokesAfterCancel.isEmpty, "Cancel must not dispatch any write")

    // 4. Dismissal (AppKit sheet endSheet / handleDismiss) closes sheet without writing and resets draft.
    revocation.begin(
      grant: initialGrant, target: PreviewIDs.atlas, available: true, model: model)
    let reopened1 = await waitUntil { window.attachedSheet != nil }
    XCTAssertTrue(reopened1)
    XCTAssertEqual(revocation.reason, "", "Reopened sheet must start with blank reason")
    revocation.reason = "Draft reason dismissed via sheet dismissal"
    sheetWindow = try XCTUnwrap(window.attachedSheet)
    window.endSheet(sheetWindow, returnCode: .cancel)
    revocation.handleDismiss()
    let closedOnDismiss = await waitUntil { window.attachedSheet == nil }
    XCTAssertTrue(closedOnDismiss, "Sheet dismissal must close confirmation sheet")
    XCTAssertEqual(revocation.reason, "")
    XCTAssertNil(revocation.candidate)
    let revokesAfterDismiss = await cli.revokes()
    XCTAssertTrue(revokesAfterDismiss.isEmpty, "Dismissal must not dispatch any write")

    // 5. Changed grant while confirmation is open blocks unintended writes.
    revocation.begin(
      grant: initialGrant, target: PreviewIDs.atlas, available: true, model: model)
    let reopened2 = await waitUntil { window.attachedSheet != nil }
    XCTAssertTrue(reopened2)
    candidate = try XCTUnwrap(revocation.candidate)
    revocation.reason = "Revoke before grant changed"
    XCTAssertTrue(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model))

    var updatedGrantObj = try XCTUnwrap(initialGrant.object)
    updatedGrantObj["revision"] = .integer(4)
    updatedGrantObj["desktop_fallback"] = .bool(false)
    let updatedGrant = JSONValue.object(updatedGrantObj)
    await cli.replaceGrant(updatedGrant)
    await model.load(ReadQuery(.grants), fresh: true)

    XCTAssertTrue(
      revocation.hasGrantChanged(candidate: candidate, target: PreviewIDs.atlas, model: model))
    XCTAssertFalse(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model))

    sheetWindow = try XCTUnwrap(window.attachedSheet)
    sheetWindow.appearance = NSAppearance(named: .aqua)
    sheetContent = try XCTUnwrap(sheetWindow.contentView)
    try await Task.sleep(for: .milliseconds(180))
    let changedOCR = try saveEvidenceBitmap(
      sheetContent, filename: "macos-03-changed-grant-blocked.png")
    XCTAssertTrue(
      changedOCR.localizedCaseInsensitiveContains("changed or is no longer active"),
      "Changed grant warning must render visibly: \(changedOCR)")

    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    try await Task.sleep(for: .milliseconds(80))
    let revokesAfterChanged = await cli.revokes()
    XCTAssertTrue(revokesAfterChanged.isEmpty, "Changed grant must cause zero writes")

    revocation.cancel()
    let closedChangedSheet = await waitUntil { window.attachedSheet == nil }
    XCTAssertTrue(closedChangedSheet)

    // 6. Rejection surfaces visible error and preserves displayed revision (4) + entered reason.
    await cli.setForcedRejection(
      CLIFailure(
        code: "conflict",
        message: "Server rejected revocation due to concurrent approval update."))
    revocation.begin(
      grant: updatedGrant, target: PreviewIDs.atlas, available: true, model: model)
    let reopened3 = await waitUntil { window.attachedSheet != nil }
    XCTAssertTrue(reopened3)
    candidate = try XCTUnwrap(revocation.candidate)
    XCTAssertEqual(candidate.revision, 4)
    XCTAssertTrue(candidate.scopeDescription.contains("No whole-desktop fallback"))

    revocation.reason = "Attempted revocation on rejected grant"
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)

    let singleRejectedCall = await waitUntil {
      if revocation.isSubmitting { return false }
      return (await cli.revokes()).count == 1
    }
    XCTAssertTrue(singleRejectedCall)
    let rejectedCalls = await cli.revokes()
    XCTAssertEqual(rejectedCalls.count, 1)
    XCTAssertEqual(rejectedCalls[0].target, "grant_sharing_1")
    XCTAssertEqual(rejectedCalls[0].revision, 4)
    XCTAssertEqual(rejectedCalls[0].reason, "Attempted revocation on rejected grant")
    XCTAssertNotNil(revocation.sheetFailure)
    XCTAssertNotNil(revocation.outerFailure)

    sheetWindow = try XCTUnwrap(window.attachedSheet)
    sheetWindow.appearance = NSAppearance(named: .aqua)
    sheetContent = try XCTUnwrap(sheetWindow.contentView)
    try await Task.sleep(for: .milliseconds(180))
    let rejectOCR = try saveEvidenceBitmap(
      sheetContent, filename: "macos-04-rejection-error-visible.png")
    XCTAssertTrue(
      rejectOCR.localizedCaseInsensitiveContains("Server rejected revocation"),
      "Rejection error must render visibly in sheet: \(rejectOCR)")

    // 7. Double tap sends exactly one request with displayed grant revision and entered reason, and refreshes on success.
    await cli.setForcedRejection(nil)
    await cli.setHoldNextMutation(true)
    let grantsLoadsBeforeSuccess = await cli.currentGrantsQueryCount()

    revocation.reason = "  Pairing session finished; end delegate access  "
    // Synchronous back-to-back double tap in the exact same runloop turn:
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    XCTAssertTrue(revocation.isSubmitting)
    XCTAssertFalse(
      revocation.canConfirm(
        candidate: candidate, target: PreviewIDs.atlas, available: true, model: model))

    let held = await waitUntil { await cli.isHoldingMutation() }
    XCTAssertTrue(held, "First mutation must reach CLI and pause on hold gate")
    // Third tap while in-flight:
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    let callsWhileHeld = await cli.revokes()
    XCTAssertEqual(
      callsWhileHeld.count, 2,
      "Double tap + in-flight tap must send only 1 new request beyond the earlier rejected call")

    await cli.releaseHeldMutation()
    let sheetClosedOnSuccess = await waitUntil {
      window.attachedSheet == nil && !revocation.isSubmitting
    }
    XCTAssertTrue(
      sheetClosedOnSuccess, "Sheet must dismiss automatically after successful revocation")

    // Late duplicate confirm after completion must also be ignored.
    revocation.confirm(
      candidate: candidate, target: PreviewIDs.atlas, available: true, model: model)
    let finalCalls = await cli.revokes()
    XCTAssertEqual(finalCalls.count, 2, "Total requests must remain 2 (1 rejected + 1 succeeded)")
    XCTAssertEqual(finalCalls[1].target, "grant_sharing_1")
    XCTAssertEqual(finalCalls[1].revision, 4)
    XCTAssertEqual(finalCalls[1].reason, "Pairing session finished; end delegate access")

    let grantsLoadsAfterSuccess = await cli.currentGrantsQueryCount()
    XCTAssertGreaterThan(
      grantsLoadsAfterSuccess, grantsLoadsBeforeSuccess,
      "Successful revocation must refresh ReadQuery(.grants)")
    XCTAssertTrue(SharingReview.activeSharingGrants(in: model, for: PreviewIDs.atlas).isEmpty)

    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    let refreshedOCR = try saveEvidenceBitmap(
      controller.view, filename: "macos-05-refreshed-after-success.png")
    XCTAssertFalse(
      refreshedOCR.localizedCaseInsensitiveContains("Approval for Ember"),
      "Revoked grant must be removed after refresh: \(refreshedOCR)")

    await model.shutdown()

    // 8. Non-Founder actor sees Founder-only gate and cannot begin or confirm revocation.
    let delegateCLI = SharingRevocationFixtureCLI(founder: false, initialGrant: initialGrant)
    let delegateModel = AppModel(
      settings: ConnectionSettings(executable: "/synthetic-delegate-cli"),
      privateStore: PrivateStore(root: tempRoot.appendingPathComponent("delegate")),
      client: delegateCLI)
    delegateModel.setVisible(true)
    await delegateModel.connect()
    await delegateModel.load(ReadQuery(.agents))
    await delegateModel.load(ReadQuery(.grants))

    let delegateRevocation = SharingRevocationController()
    let delegateRoot = VStack(alignment: .leading, spacing: 0) {
      SharingReview(
        model: delegateModel, target: PreviewIDs.atlas, section: .access,
        revocation: delegateRevocation
      ) { _, _ in }
      .padding(20)
      Spacer(minLength: 0)
    }
    .frame(width: 640, height: 420, alignment: .topLeading)
    .background(Color.workspaceCanvas)
    .environment(\.colorScheme, .light)

    let delegateController = NSHostingController(rootView: delegateRoot)
    window.contentViewController = delegateController
    delegateController.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    let delegateOCR = try saveEvidenceBitmap(
      delegateController.view, filename: "macos-06-nonfounder-denied.png")
    XCTAssertTrue(
      delegateOCR.localizedCaseInsensitiveContains("Viewing requires a Founder connection"),
      delegateOCR)

    delegateRevocation.begin(
      grant: initialGrant, target: PreviewIDs.atlas, available: false, model: delegateModel)
    XCTAssertNil(delegateRevocation.candidate)
    XCTAssertNil(window.attachedSheet)
    let delegateCalls = await delegateCLI.revokes()
    XCTAssertTrue(delegateCalls.isEmpty)

    await delegateModel.shutdown()
  }
}
