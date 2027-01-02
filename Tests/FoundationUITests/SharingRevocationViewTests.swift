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
    request.revision = VNRecognizeTextRequestRevision2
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

  private func saveEligibilityEvidenceBitmap(_ view: NSView, filename: String) throws -> String {
    view.layoutSubtreeIfNeeded()
    let bitmap = try captureRetinaBitmap(view)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let dir = ProcessInfo.processInfo.environment["FOUNDATION_SHARING_ELIGIBILITY_EVIDENCE_DIR"],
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
    request.revision = VNRecognizeTextRequestRevision2
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: composited, options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }

  func testSharingSessionInputAndRetiredEligibilityLifecycleWithoutAutomaticSwitchOrStaleDispatch()
    async throws
  {
    _ = NSApplication.shared
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SharingSessionEligibilityViewTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let cli = SharingEligibilityLifecycleFixtureCLI(founder: true)
    let model = AppModel(
      settings: ConnectionSettings(executable: "/synthetic-founder-eligibility"),
      privateStore: PrivateStore(root: tempRoot.appendingPathComponent("founder")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agents))
    await model.load(ReadQuery(.sessions))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas))
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas))

    var disconnectedIDs: [String] = []
    let inputActions = SharingInputActionController()
    let review = SharingReview(
      model: model,
      target: PreviewIDs.atlas,
      section: .live,
      revocation: SharingRevocationController(),
      inputActions: inputActions,
      closeSession: { session in
        if let id = session.id { disconnectedIDs.append(id) }
      },
      open: { _, _ in })

    let rootView = VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        review.padding(20)
      }
    }
    .frame(width: 760, height: 760, alignment: .topLeading)
    .background(Color.workspaceCanvas)
    .environment(\.colorScheme, .light)

    let controller = NSHostingController(rootView: rootView)
    let window = labelTestWindow(
      frame: NSRect(x: -16000, y: -16000, width: 760, height: 760), highResolution: true)
    window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = controller
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }

    func settleAndCapture(_ filename: String) async throws -> String {
      controller.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(200))
      controller.view.layoutSubtreeIfNeeded()
      return try saveEligibilityEvidenceBitmap(controller.view, filename: filename)
    }

    // 1. Initial state: execution output mirror selected + Founder tmux session + delegate session + active screen session.
    //    Execution session disables Request control with explanation; delegate session omits Request control & Disconnect;
    //    screen session remains eligible without regressing screen controls.
    let ocr1 = try await settleAndCapture("macos-eligibility-01-execution-and-delegate-gated.png")
    XCTAssertTrue(ocr1.localizedCaseInsensitiveContains("Execution output is view-only"), ocr1)
    XCTAssertTrue(ocr1.localizedCaseInsensitiveContains("Delegated viewing is view-only"), ocr1)
    XCTAssertTrue(ocr1.localizedCaseInsensitiveContains("View screen"), ocr1)

    let p1 = review.presentation
    let execRow = try XCTUnwrap(p1.sessions.first { $0.id == "session_founder_tmux" })
    let delegateRow = try XCTUnwrap(p1.sessions.first { $0.id == "session_delegate_tmux" })
    let screenRow = try XCTUnwrap(p1.sessions.first { $0.id == "session_founder_vnc" })
    XCTAssertEqual(execRow.statusLabel, "View only")
    XCTAssertTrue(execRow.showsControlButton)
    XCTAssertFalse(execRow.controlButtonEnabled)
    XCTAssertEqual(execRow.blockReason, .executionOutput)
    XCTAssertTrue(execRow.showsDisconnectButton)
    XCTAssertTrue(execRow.disconnectButtonEnabled)

    XCTAssertEqual(delegateRow.statusLabel, "View only")
    XCTAssertFalse(delegateRow.showsControlButton)
    XCTAssertFalse(delegateRow.controlButtonEnabled)
    XCTAssertFalse(delegateRow.showsDisconnectButton)
    XCTAssertEqual(delegateRow.blockReason, .delegateSession)

    XCTAssertTrue(screenRow.canRequestControl)
    XCTAssertTrue(p1.screen.showsViewButton && p1.screen.viewButtonEnabled)

    // Attempting control on execution mirror or delegate session dispatches zero mutations and never auto-switches resources.
    await review.performSessionControl(sessionID: "session_founder_tmux")
    await review.performSessionControl(sessionID: "session_delegate_tmux")
    review.performSessionDisconnect(sessionID: "session_delegate_tmux")
    var mutations = await cli.recordedMutations()
    XCTAssertTrue(mutations.isEmpty, "No mutation or auto-switch allowed: \(mutations)")
    XCTAssertTrue(disconnectedIDs.isEmpty)

    // 2. Manual switch to non-input terminal ("readonly-shell") keeps Request control disabled with clear explanation.
    _ = try await model.perform(
      Mutation(
        .sharingSelect,
        target: PreviewIDs.atlas,
        body: .object([
          "mode": .string("tmux"),
          "resource_id": .string("readonly-shell"),
          "protected": .bool(false),
          "reason": .string("Inspect read-only audit terminal"),
        ]),
        revision: model.resource(ReadQuery(.sharing, id: PreviewIDs.atlas)).value?["revision"]?
          .integer))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas), fresh: true)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)

    let ocr2 = try await settleAndCapture("macos-eligibility-02-noninput-terminal-gated.png")
    XCTAssertTrue(ocr2.localizedCaseInsensitiveContains("does not accept input"), ocr2)
    let roRow = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_tmux" })
    XCTAssertFalse(roRow.controlButtonEnabled)
    XCTAssertEqual(roRow.blockReason, .nonInputTerminal)
    await review.performSessionControl(sessionID: "session_founder_tmux")
    mutations = await cli.recordedMutations()
    XCTAssertEqual(mutations.map(\.kind), [.sharingSelect])

    // 3. Manual switch to eligible Managed shell ("shell", can_input: true):
    //    Founder session becomes eligible, while delegate session stays view-only without input authority!
    _ = try await model.perform(
      Mutation(
        .sharingSelect,
        target: PreviewIDs.atlas,
        body: .object([
          "mode": .string("tmux"),
          "resource_id": .string("shell"),
          "protected": .bool(false),
          "reason": .string("Select managed shell for interactive help"),
        ]),
        revision: model.resource(ReadQuery(.sharing, id: PreviewIDs.atlas)).value?["revision"]?
          .integer))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas), fresh: true)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)

    let ocr3 = try await settleAndCapture("macos-eligibility-03-managed-shell-eligible.png")
    XCTAssertTrue(ocr3.localizedCaseInsensitiveContains("Managed shell"), ocr3)
    XCTAssertTrue(ocr3.localizedCaseInsensitiveContains("Request control"), ocr3)
    let shellRow = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_tmux" })
    let delegateOnShell = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_delegate_tmux" })
    XCTAssertTrue(shellRow.canRequestControl)
    XCTAssertNil(shellRow.explanation)
    XCTAssertFalse(
      delegateOnShell.showsControlButton,
      "Selected input-capable resource must never grant a delegate session input authority")

    // 4. Founder requests control -> pending state ("Waiting for handoff", "Cancel request") -> native acknowledgement ("Control enabled", "Release control") -> release ("View only").
    await review.performSessionControl(sessionID: "session_founder_tmux")
    let ocr4 = try await settleAndCapture("macos-eligibility-04-pending-handoff.png")
    XCTAssertTrue(ocr4.localizedCaseInsensitiveContains("Waiting for handoff"), ocr4)
    XCTAssertTrue(ocr4.localizedCaseInsensitiveContains("Cancel request"), ocr4)
    let pendingRow = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_tmux" })
    XCTAssertEqual(pendingRow.statusLabel, "Waiting for handoff")
    XCTAssertEqual(pendingRow.controlAction, .cancelRequest)
    XCTAssertTrue(pendingRow.canCancelOrRelease)

    await cli.acknowledgeNativeInputHandoff(sessionID: "session_founder_tmux")
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    let ocr5 = try await settleAndCapture("macos-eligibility-05-native-acknowledged-control.png")
    XCTAssertTrue(ocr5.localizedCaseInsensitiveContains("Control enabled"), ocr5)
    XCTAssertTrue(ocr5.localizedCaseInsensitiveContains("Release control"), ocr5)
    let grantedRow = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_tmux" })
    XCTAssertEqual(grantedRow.statusLabel, "Control enabled")
    XCTAssertEqual(grantedRow.controlAction, .releaseControl)
    XCTAssertTrue(grantedRow.canCancelOrRelease)

    await review.performSessionControl(sessionID: "session_founder_tmux")
    let releasedRow = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_tmux" })
    XCTAssertEqual(releasedRow.statusLabel, "View only")
    XCTAssertEqual(releasedRow.controlAction, .requestControl)
    XCTAssertTrue(releasedRow.canRequestControl)

    // Eligible screen session control request & release also work without regression.
    await review.performSessionControl(sessionID: "session_founder_vnc")
    let vncPending = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_vnc" })
    XCTAssertEqual(vncPending.statusLabel, "Waiting for handoff")
    await review.performSessionControl(sessionID: "session_founder_vnc")
    let vncReleased = try XCTUnwrap(
      review.presentation.sessions.first { $0.id == "session_founder_vnc" })
    XCTAssertEqual(vncReleased.statusLabel, "View only")
    XCTAssertTrue(vncReleased.canRequestControl)

    // 5. Active-to-closed transition, retired states (closed, revoked, expired), stale selection, and reconnect!
    await cli.injectRetiredStaleAndReconnectedScenario()
    await model.load(ReadQuery(.sessions), fresh: true)
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas), fresh: true)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)

    let countBeforeRetiredAttempts = await cli.recordedMutations().count
    let ocr6 = try await settleAndCapture(
      "macos-eligibility-06-retired-states-stale-and-reconnected.png")
    XCTAssertTrue(ocr6.localizedCaseInsensitiveContains("Closed"), ocr6)
    XCTAssertTrue(ocr6.localizedCaseInsensitiveContains("Revoked"), ocr6)
    XCTAssertTrue(ocr6.localizedCaseInsensitiveContains("Expired"), ocr6)

    let p6 = review.presentation
    let closedFounder = try XCTUnwrap(p6.sessions.first { $0.id == "session_founder_tmux" })
    let revokedSession = try XCTUnwrap(p6.sessions.first { $0.id == "session_retired_revoked" })
    let expiredSession = try XCTUnwrap(p6.sessions.first { $0.id == "session_delegate_tmux" })
    let staleSession = try XCTUnwrap(p6.sessions.first { $0.id == "session_founder_stale" })
    let reconnectedSession = try XCTUnwrap(
      p6.sessions.first { $0.id == "session_founder_reconnected" })

    for (retiredRow, expectedState) in [
      (closedFounder, "Closed"),
      (revokedSession, "Revoked"),
      (expiredSession, "Expired"),
    ] {
      XCTAssertTrue(retiredRow.isRetired)
      XCTAssertEqual(retiredRow.statusLabel, expectedState)
      XCTAssertFalse(retiredRow.showsControlButton)
      XCTAssertFalse(retiredRow.controlButtonEnabled)
      XCTAssertFalse(retiredRow.showsDisconnectButton)
      XCTAssertFalse(retiredRow.disconnectButtonEnabled)
      await review.performSessionControl(sessionID: retiredRow.id)
      review.performSessionDisconnect(sessionID: retiredRow.id)
    }

    // AssistanceWorkspace retired-session disconnect gate also blocks Disconnect… on retired records.
    for retiredItem in model.resource(ReadQuery(.sessions)).items
    where SharingSessionPolicy.isRetired(retiredItem) {
      XCTAssertFalse(
        AssistanceAgentPane.showsDisconnectButton(for: retiredItem, actorID: model.actor?.id))
      XCTAssertFalse(AssistanceAgentPane.canDisconnect(retiredItem, model: model))
    }

    // Stale selection session disables Request control without dispatch.
    XCTAssertFalse(staleSession.isRetired)
    XCTAssertFalse(staleSession.controlButtonEnabled)
    XCTAssertEqual(staleSession.blockReason, .staleSelection)
    await review.performSessionControl(sessionID: "session_founder_stale")

    let countAfterBlockedAttempts = await cli.recordedMutations().count
    XCTAssertEqual(
      countAfterBlockedAttempts, countBeforeRetiredAttempts,
      "Retired and stale sessions must dispatch zero mutations")
    XCTAssertTrue(disconnectedIDs.isEmpty)

    // Reconnected live Founder session on Managed shell remains eligible without reviving closed session_founder_tmux!
    XCTAssertFalse(reconnectedSession.isRetired)
    XCTAssertTrue(reconnectedSession.canRequestControl)
    XCTAssertTrue(reconnectedSession.showsDisconnectButton)
    review.performSessionDisconnect(sessionID: "session_founder_reconnected")
    XCTAssertEqual(disconnectedIDs, ["session_founder_reconnected"])

    await model.shutdown()
  }

  func testSharingViewerRetainsRetiredSessionBlocksStaleBridgeAndIsolatesReconnect() async throws {
    _ = NSApplication.shared
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SharingViewerRetirementTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let cli = SharingEligibilityLifecycleFixtureCLI(founder: true)
    let model = AppModel(
      settings: ConnectionSettings(executable: "/synthetic-founder-viewer"),
      privateStore: PrivateStore(root: tempRoot.appendingPathComponent("founder")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agents))
    await model.load(ReadQuery(.sessions))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas))
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas))

    let terminal1 = ProtectedTerminalSession()
    terminal1.configureForTesting(running: true, vnc: true)
    terminal1.browserBridge.handleMessage([
      "type": "inputState",
      "allowed": false,
      "requested": false,
      "canRequest": true,
    ])
    let controller1 = SharingViewerController(
      terminal: terminal1, autoOpen: false, autoPoll: false)
    var closedViewer1 = false
    let viewer1 = SharingViewer(
      model: model,
      target: PreviewIDs.atlas,
      mode: "vnc",
      controller: controller1,
      onCloseWindow: { closedViewer1 = true })

    let window = labelTestWindow(
      frame: NSRect(x: -16000, y: -16000, width: 920, height: 420), highResolution: true)
    window.appearance = NSAppearance(named: .aqua)
    let host1 = NSHostingController(
      rootView: viewer1.frame(width: 920, height: 420).environment(\.colorScheme, .light))
    window.contentViewController = host1
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }

    func settleViewer(_ host: NSHostingController<some View>, capture filename: String? = nil)
      async throws -> String?
    {
      host.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(180))
      host.view.layoutSubtreeIfNeeded()
      guard let filename else { return nil }
      return try saveEligibilityEvidenceBitmap(host.view, filename: filename)
    }

    // 1. Live active VNC viewer binds session_founder_vnc and permits bridge input toggle.
    _ = try await settleViewer(host1)
    viewer1.synchronizeSession()
    XCTAssertEqual(viewer1.presentation.boundSessionID, "session_founder_vnc")
    XCTAssertFalse(viewer1.presentation.isRetired)
    XCTAssertEqual(viewer1.presentation.statusLabel, "View only")
    XCTAssertTrue(viewer1.presentation.canRequestControl)
    XCTAssertTrue(viewer1.presentation.showsDisconnectButton)

    await viewer1.performViewerInputToggle()
    XCTAssertEqual(terminal1.browserBridge.setInputHistory, [true])

    // Bridge reports active input control granted while helper stays live.
    await cli.acknowledgeNativeInputHandoff(sessionID: "session_founder_vnc")
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    terminal1.browserBridge.handleMessage([
      "type": "inputState",
      "allowed": true,
      "requested": false,
      "canRequest": true,
    ])
    _ = try await settleViewer(host1)
    XCTAssertEqual(viewer1.presentation.statusLabel, "Control enabled")
    XCTAssertTrue(viewer1.presentation.inputGranted)
    XCTAssertTrue(viewer1.presentation.canCancelOrRelease)
    XCTAssertTrue(viewer1.presentation.pasteButtonEnabled)

    // 2. Server retires session_founder_vnc (closed) while helper (terminal1.running) and bridge
    //    (canRequestInput=true, inputAllowed=true) remain live and stale!
    await cli.retireSession(
      sessionID: "session_founder_vnc", state: "closed", omitFromSharingSessions: false)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    viewer1.synchronizeSession()
    let rawRetiredOCR = try await settleViewer(
      host1, capture: "macos-eligibility-07-viewer-retired-stale-bridge-blocked.png")
    let retiredOCR = try XCTUnwrap(rawRetiredOCR)
    XCTAssertTrue(retiredOCR.localizedCaseInsensitiveContains("Closed"), retiredOCR)
    XCTAssertTrue(
      retiredOCR.localizedCaseInsensitiveContains("This session is closed"), retiredOCR)
    XCTAssertFalse(retiredOCR.localizedCaseInsensitiveContains("Control enabled"), retiredOCR)
    XCTAssertFalse(retiredOCR.localizedCaseInsensitiveContains("Release control"), retiredOCR)
    XCTAssertFalse(retiredOCR.localizedCaseInsensitiveContains("Request control"), retiredOCR)

    let retiredState = viewer1.presentation
    XCTAssertEqual(retiredState.boundSessionID, "session_founder_vnc")
    XCTAssertTrue(retiredState.isRetired)
    XCTAssertEqual(retiredState.statusLabel, "Closed")
    XCTAssertFalse(retiredState.inputGranted)
    XCTAssertFalse(retiredState.inputRequested)
    XCTAssertFalse(retiredState.showsControlButton)
    XCTAssertFalse(retiredState.controlButtonEnabled)
    XCTAssertFalse(retiredState.showsPasteButton)
    XCTAssertFalse(retiredState.pasteButtonEnabled)
    XCTAssertFalse(retiredState.showsDisconnectButton)
    XCTAssertTrue(retiredState.showsCloseButton)

    // Every toggle/request/release/paste/disconnect path is blocked with zero bridge or CLI dispatch.
    await viewer1.performViewerInputToggle()
    await viewer1.performViewerInputAction(release: false)
    await viewer1.performViewerInputAction(release: true)
    viewer1.performViewerPaste()
    viewer1.performViewerDisconnect()
    XCTAssertEqual(
      terminal1.browserBridge.setInputHistory, [true],
      "Retired viewer must never call browserBridge.setInput despite stale bridge state")
    XCTAssertEqual(terminal1.browserBridge.pasteCallCount, 0)
    XCTAssertTrue(
      terminal1.running, "Blocked disconnect on retired session must not send PTY disconnect")
    let mutationsAfterRetired = await cli.recordedMutations()
    XCTAssertTrue(mutationsAfterRetired.isEmpty)

    // Also verify live-server omit behavior: when sharingSessions omits retired rows and
    // retirement occurs on the server right before a click on an active cached viewer,
    // toggleInput refreshes ReadQuery(.session, id:) and blocks setInput!
    let terminalMid = ProtectedTerminalSession()
    terminalMid.configureForTesting(running: true, vnc: true)
    terminalMid.browserBridge.handleMessage([
      "type": "inputState",
      "allowed": false,
      "requested": false,
      "canRequest": true,
    ])
    await cli.addActiveVNCSession(id: "session_vnc_mid_retire")
    await cli.setOmitRetiredFromSharingSessions(true)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    let controllerMid = SharingViewerController(
      terminal: terminalMid, initialSessionID: "session_vnc_mid_retire",
      autoOpen: false, autoPoll: false)
    let viewerMid = SharingViewer(
      model: model, target: PreviewIDs.atlas, mode: "vnc", controller: controllerMid)
    viewerMid.synchronizeSession()
    XCTAssertTrue(viewerMid.presentation.canRequestControl)

    // Server revokes session_vnc_mid_retire and omits it from sharingSessions right before click:
    await cli.retireSession(
      sessionID: "session_vnc_mid_retire", state: "revoked", omitFromSharingSessions: true)
    await viewerMid.performViewerInputToggle()
    XCTAssertTrue(
      terminalMid.browserBridge.setInputHistory.isEmpty,
      "Pre-dispatch refresh must catch server revocation and block browserBridge.setInput")
    XCTAssertTrue(viewerMid.presentation.isRetired)
    XCTAssertEqual(viewerMid.presentation.statusLabel, "Revoked")
    await cli.setOmitRetiredFromSharingSessions(false)

    // 3. Reconnect isolation: add a new active VNC session alongside retired sessions.
    //    Old bound viewer1 stays retired on session_founder_vnc; fresh viewer2 binds the new active session.
    await cli.addActiveVNCSession(id: "session_founder_vnc_reconnected")
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    viewer1.synchronizeSession()
    XCTAssertEqual(viewer1.presentation.boundSessionID, "session_founder_vnc")
    XCTAssertTrue(viewer1.presentation.isRetired)
    XCTAssertEqual(viewer1.presentation.statusLabel, "Closed")
    await viewer1.performViewerInputToggle()
    XCTAssertEqual(terminal1.browserBridge.setInputHistory, [true])

    let terminal2 = ProtectedTerminalSession()
    terminal2.configureForTesting(running: true, vnc: true)
    terminal2.browserBridge.handleMessage([
      "type": "inputState",
      "allowed": false,
      "requested": false,
      "canRequest": true,
    ])
    let controller2 = SharingViewerController(
      terminal: terminal2, autoOpen: false, autoPoll: false)
    let viewer2 = SharingViewer(
      model: model, target: PreviewIDs.atlas, mode: "vnc", controller: controller2)
    let window2 = labelTestWindow(
      frame: NSRect(x: -16000, y: -15000, width: 920, height: 420), highResolution: true)
    window2.appearance = NSAppearance(named: .aqua)
    let host2 = NSHostingController(
      rootView: viewer2.frame(width: 920, height: 420).environment(\.colorScheme, .light))
    window2.contentViewController = host2
    window2.orderBack(nil)
    defer {
      window2.orderOut(nil)
      window2.contentViewController = nil
    }
    let rawReconnectedOCR = try await settleViewer(
      host2, capture: "macos-eligibility-08-viewer-reconnected-isolated.png")
    let reconnectedOCR = try XCTUnwrap(rawReconnectedOCR)
    viewer2.synchronizeSession()
    XCTAssertTrue(reconnectedOCR.localizedCaseInsensitiveContains("View only"), reconnectedOCR)
    XCTAssertTrue(
      reconnectedOCR.localizedCaseInsensitiveContains("Request control"), reconnectedOCR)
    XCTAssertEqual(viewer2.presentation.boundSessionID, "session_founder_vnc_reconnected")
    XCTAssertFalse(viewer2.presentation.isRetired)
    XCTAssertTrue(viewer2.presentation.canRequestControl)

    await viewer2.performViewerInputToggle()
    XCTAssertEqual(terminal2.browserBridge.setInputHistory, [true])
    XCTAssertEqual(
      terminal1.browserBridge.setInputHistory, [true],
      "Reconnect dispatch must stay isolated to the new viewer instance")

    // Closing retired viewer1 cleans up local helper/bridge without server mutations.
    viewer1.performViewerClose()
    XCTAssertTrue(closedViewer1)
    XCTAssertFalse(terminal1.running)
    XCTAssertFalse(terminal1.browserBridge.canRequestInput)

    // 4. Terminal (tmux) viewer gates execution output mirror without auto-switching and preserves retired state.
    let tmuxTerminal = ProtectedTerminalSession()
    tmuxTerminal.configureForTesting(running: true, vnc: false)
    let tmuxController = SharingViewerController(
      terminal: tmuxTerminal, autoOpen: false, autoPoll: false)
    let tmuxViewer = SharingViewer(
      model: model, target: PreviewIDs.atlas, mode: "tmux", controller: tmuxController)
    tmuxViewer.synchronizeSession()
    XCTAssertEqual(tmuxViewer.presentation.boundSessionID, "session_founder_tmux")
    XCTAssertFalse(tmuxViewer.presentation.controlButtonEnabled)
    XCTAssertEqual(tmuxViewer.presentation.blockReason, .executionOutput)
    await tmuxViewer.performViewerInputToggle()
    let tmuxBlockedMutations = await cli.recordedMutations()
    XCTAssertTrue(tmuxBlockedMutations.isEmpty)

    await cli.retireSession(
      sessionID: "session_founder_tmux", state: "expired", omitFromSharingSessions: false)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    tmuxViewer.synchronizeSession()
    XCTAssertTrue(tmuxViewer.presentation.isRetired)
    XCTAssertEqual(tmuxViewer.presentation.statusLabel, "Expired")
    await tmuxViewer.performViewerInputToggle()
    let finalMutations = await cli.recordedMutations()
    XCTAssertTrue(finalMutations.isEmpty)

    await model.shutdown()
  }

  func testSharingViewerStartupOrderBindsCurrentOpenOperationInsteadOfCachedActiveSession()
    async throws
  {
    _ = NSApplication.shared
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SharingViewerStartupOrderTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let cli = SharingEligibilityLifecycleFixtureCLI(founder: true)
    await cli.registerOperationSession(
      operationID: "op_viewer_a", sessionID: "session_founder_vnc")
    await cli.acknowledgeNativeInputHandoff(sessionID: "session_founder_vnc")

    let model = AppModel(
      settings: ConnectionSettings(executable: "/synthetic-founder-startup-order"),
      privateStore: PrivateStore(root: tempRoot.appendingPathComponent("founder")),
      client: cli)
    model.setVisible(true)
    await model.connect()
    await model.load(ReadQuery(.agents))
    await model.load(ReadQuery(.sessions))
    await model.load(ReadQuery(.sharing, id: PreviewIDs.atlas))
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas))
    await model.load(ReadQuery(.sharingStatus, id: "op_viewer_a"))

    func settleViewer(_ host: NSHostingController<some View>, capture filename: String? = nil)
      async throws -> String?
    {
      host.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(180))
      host.view.layoutSubtreeIfNeeded()
      guard let filename else { return nil }
      return try saveEligibilityEvidenceBitmap(host.view, filename: filename)
    }

    // 1. Old viewer1 is bound to active session A ("session_founder_vnc") with Control enabled.
    let terminal1 = ProtectedTerminalSession()
    terminal1.configureForTesting(running: true, vnc: true, operationID: "op_viewer_a")
    terminal1.browserBridge.handleMessage([
      "type": "inputState",
      "allowed": true,
      "requested": false,
      "canRequest": true,
    ])
    let controller1 = SharingViewerController(
      terminal: terminal1, autoOpen: false, autoPoll: false, expectsOperation: true)
    let viewer1 = SharingViewer(
      model: model, target: PreviewIDs.atlas, mode: "vnc", controller: controller1)
    let window1 = labelTestWindow(
      frame: NSRect(x: -16000, y: -16000, width: 920, height: 420), highResolution: true)
    window1.appearance = NSAppearance(named: .aqua)
    let host1 = NSHostingController(
      rootView: viewer1.frame(width: 920, height: 420).environment(\.colorScheme, .light))
    window1.contentViewController = host1
    window1.orderBack(nil)
    defer {
      window1.orderOut(nil)
      window1.contentViewController = nil
    }
    _ = try await settleViewer(host1)
    viewer1.synchronizeSession()
    XCTAssertEqual(controller1.boundSessionID, "session_founder_vnc")
    XCTAssertEqual(controller1.bindingSource, .operation("op_viewer_a"))
    XCTAssertEqual(viewer1.presentation.statusLabel, "Control enabled")

    // 2. Construct and mount fresh viewer2 (autoOpen: true, autoPoll: true) while session A
    //    is STILL cached as active in sharingSessions and before session B exists.
    @MainActor
    final class OpenStartupGate {
      var startedOperationID: String?
      var finishContinuation: CheckedContinuation<Void, Never>?
    }
    let gate = OpenStartupGate()
    let terminal2 = ProtectedTerminalSession()
    let controller2 = SharingViewerController(
      terminal: terminal2,
      autoOpen: true,
      autoPoll: true,
      openExecutor: { session, _, operation in
        session.configureForTesting(running: true, vnc: true, operationID: operation)
        session.browserBridge.handleMessage([
          "type": "inputState",
          "allowed": false,
          "requested": false,
          "canRequest": true,
        ])
        gate.startedOperationID = operation
        await withCheckedContinuation { continuation in
          gate.finishContinuation = continuation
        }
        session.configureForTesting(running: false, vnc: true, operationID: operation)
        let settled = try await cli.query(ReadQuery(.sharingStatus, id: operation)).data
        return CLIResponse(data: settled, operationID: operation, warnings: [])
      },
      overrideVNCAssetsURL: tempRoot.appendingPathComponent("noVNC"))
    let viewer2 = SharingViewer(
      model: model, target: PreviewIDs.atlas, mode: "vnc", controller: controller2)

    // Pre-open synchronize (matching onAppear before open() allocates an operationID)
    // must NOT bind cached active session A or expose A's granted input controls.
    viewer2.synchronizeSession()
    XCTAssertNil(controller2.boundSessionID)
    XCTAssertNil(controller2.bindingSource)
    XCTAssertNil(viewer2.presentation.boundSessionID)
    XCTAssertFalse(viewer2.presentation.inputGranted)
    XCTAssertFalse(viewer2.presentation.controlButtonEnabled)

    let window2 = labelTestWindow(
      frame: NSRect(x: -16000, y: -15000, width: 920, height: 420), highResolution: true)
    window2.appearance = NSAppearance(named: .aqua)
    let host2 = NSHostingController(
      rootView: viewer2.frame(width: 920, height: 420).environment(\.colorScheme, .light))
    window2.contentViewController = host2
    window2.orderBack(nil)
    host2.view.layoutSubtreeIfNeeded()
    defer {
      gate.finishContinuation?.resume()
      gate.finishContinuation = nil
      window2.orderOut(nil)
      window2.contentViewController = nil
    }

    for _ in 0..<60 where gate.startedOperationID == nil && controller2.opening {
      host2.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(25))
    }
    let opB = try XCTUnwrap(
      gate.startedOperationID,
      "Expected open() to start; controller2.failure=\(controller2.failure ?? "nil")")
    XCTAssertEqual(terminal2.operationID, opB)

    // While opB's sharingStatus has not resolved to B yet and A is still active in cache,
    // viewer2 remains unbound and blocks control dispatch.
    try await Task.sleep(for: .milliseconds(150))
    viewer2.synchronizeSession()
    XCTAssertNil(controller2.boundSessionID)
    XCTAssertNil(viewer2.presentation.boundSessionID)
    XCTAssertFalse(viewer2.presentation.controlButtonEnabled)
    await viewer2.performViewerInputToggle()
    XCTAssertTrue(terminal2.browserBridge.setInputHistory.isEmpty)

    // 3. Resolve viewer2's open operation opB to new session B ("session_founder_vnc_op_b").
    //    viewer2's live autoPoll loop loads ReadQuery(.sharingStatus, id: opB) and binds B.
    await cli.createAndBindOperationVNCSession(
      operationID: opB, sessionID: "session_founder_vnc_op_b")
    for _ in 0..<40 where controller2.boundSessionID != "session_founder_vnc_op_b" {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(controller2.boundSessionID, "session_founder_vnc_op_b")
    XCTAssertEqual(controller2.bindingSource, .operation(opB))

    // 4. Retire and omit session A ("session_founder_vnc") from sharingSessions:
    //    viewer1 stays retired on A ("Closed"); viewer2 remains active and eligible on B.
    await cli.retireSession(
      sessionID: "session_founder_vnc", state: "closed", omitFromSharingSessions: true)
    await model.load(ReadQuery(.sharingSessions, id: PreviewIDs.atlas), fresh: true)
    await model.load(ReadQuery(.session, id: "session_founder_vnc"), fresh: true)
    viewer1.synchronizeSession()
    viewer2.synchronizeSession()

    XCTAssertEqual(viewer1.presentation.boundSessionID, "session_founder_vnc")
    XCTAssertTrue(viewer1.presentation.isRetired)
    XCTAssertEqual(viewer1.presentation.statusLabel, "Closed")
    XCTAssertFalse(viewer1.presentation.showsControlButton)
    await viewer1.performViewerInputToggle()
    XCTAssertTrue(terminal1.browserBridge.setInputHistory.isEmpty)

    let rawStartupOCR = try await settleViewer(
      host2, capture: "macos-eligibility-09-viewer-startup-order-operation-bound.png")
    let startupOCR = try XCTUnwrap(rawStartupOCR)
    XCTAssertTrue(startupOCR.localizedCaseInsensitiveContains("View only"), startupOCR)
    XCTAssertTrue(startupOCR.localizedCaseInsensitiveContains("Request control"), startupOCR)
    XCTAssertFalse(startupOCR.localizedCaseInsensitiveContains("Closed"), startupOCR)
    XCTAssertFalse(startupOCR.localizedCaseInsensitiveContains("Verifying"), startupOCR)
    XCTAssertNil(controller2.failure)

    XCTAssertEqual(viewer2.presentation.boundSessionID, "session_founder_vnc_op_b")
    XCTAssertFalse(viewer2.presentation.isRetired)
    XCTAssertEqual(viewer2.presentation.statusLabel, "View only")
    XCTAssertTrue(viewer2.presentation.canRequestControl)

    await viewer2.performViewerInputToggle()
    XCTAssertEqual(terminal2.browserBridge.setInputHistory, [true])
    XCTAssertTrue(terminal1.browserBridge.setInputHistory.isEmpty)

    // Cleanly settle viewer2's open operation before shutting down AppModel.
    await cli.retireSession(
      sessionID: "session_founder_vnc_op_b", state: "closed", omitFromSharingSessions: true)
    gate.finishContinuation?.resume()
    gate.finishContinuation = nil
    for _ in 0..<40 where controller2.opening {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertFalse(controller2.opening)
    XCTAssertNil(controller2.failure)
    XCTAssertTrue(model.unresolved.isEmpty)

    await model.shutdown()
  }
}

private struct RecordedSharingMutation: Equatable, Sendable {
  let kind: Mutation.Kind
  let target: String
  let revision: Int64?
}

private actor SharingEligibilityLifecycleFixtureCLI: AgentCLI {
  private let preview: PreviewCLI
  private let now: Int64 = 1_798_700_000
  private var sharingRecord: JSONValue
  private var sessions: [JSONValue]
  private var mutations: [RecordedSharingMutation] = []
  private var omitRetiredFromSharingSessions = false
  private var operationSessionIDs: [String: String] = [:]

  init(founder: Bool) {
    self.preview = PreviewCLI(founder: founder)
    let terminals: [JSONValue] = [
      .object([
        "id": .string("execution"),
        "name": .string("Execution mirror"),
        "generation": .string("term_exec_1"),
        "kind": .string("execution"),
        "can_input": .bool(false),
        "protected": .bool(false),
      ]),
      .object([
        "id": .string("readonly-shell"),
        "name": .string("Audit log shell"),
        "generation": .string("term_ro_1"),
        "kind": .string("shell"),
        "can_input": .bool(false),
        "protected": .bool(false),
      ]),
      .object([
        "id": .string("shell"),
        "name": .string("Managed shell"),
        "generation": .string("term_shell_1"),
        "kind": .string("shell"),
        "can_input": .bool(true),
        "protected": .bool(false),
      ]),
    ]
    self.sharingRecord = .object([
      "agent_id": .string(PreviewIDs.atlas),
      "terminals": .array(terminals),
      "terminal_id": .string("execution"),
      "screen_id": .string("atlas-display-1"),
      "terminal_backend": .string("pty"),
      "protected": .bool(false),
      "follow_execution": .bool(true),
      "revision": .integer(1),
      "selection_revision": .integer(1),
      "server_observed_at": .integer(1_798_700_000),
    ])
    self.sessions = [
      .object([
        "id": .string("session_founder_tmux"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("tmux"),
        "terminal_id": .string("execution"),
        "selection_revision": .integer(1),
        "state": .string("active"),
        "open_requested": .bool(true),
        "input_granted": .bool(false),
        "expires_at": .integer(0),
        "server_observed_at": .integer(1_798_700_000),
        "revision": .integer(1),
      ]),
      .object([
        "id": .string("session_delegate_tmux"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.ember),
        "target_id": .string(PreviewIDs.atlas),
        "grant_id": .string("grant_ember_view"),
        "mode": .string("tmux"),
        "terminal_id": .string("execution"),
        "selection_revision": .integer(1),
        "state": .string("active"),
        "open_requested": .bool(true),
        "input_granted": .bool(false),
        "expires_at": .integer(1_798_703_600),
        "server_observed_at": .integer(1_798_700_000),
        "revision": .integer(1),
      ]),
      .object([
        "id": .string("session_founder_vnc"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("vnc"),
        "screen_id": .string("atlas-display-1"),
        "selection_revision": .integer(1),
        "state": .string("active"),
        "open_requested": .bool(true),
        "input_granted": .bool(false),
        "expires_at": .integer(0),
        "server_observed_at": .integer(1_798_700_000),
        "revision": .integer(1),
      ]),
    ]
  }

  func recordedMutations() -> [RecordedSharingMutation] {
    mutations
  }

  func acknowledgeNativeInputHandoff(sessionID: String) {
    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }),
      var obj = sessions[idx].object
    else { return }
    obj["input_granted"] = .bool(true)
    obj["revision"] = .integer((obj["revision"]?.integer ?? 1) + 1)
    sessions[idx] = .object(obj)
  }

  func setOmitRetiredFromSharingSessions(_ omit: Bool) {
    omitRetiredFromSharingSessions = omit
  }

  func retireSession(sessionID: String, state: String, omitFromSharingSessions: Bool) {
    omitRetiredFromSharingSessions = omitFromSharingSessions
    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }),
      var obj = sessions[idx].object
    else { return }
    obj["state"] = .string(state)
    obj["server_observed_at"] = .integer(now + 180)
    obj["revision"] = .integer((obj["revision"]?.integer ?? 1) + 1)
    sessions[idx] = .object(obj)
  }

  func registerOperationSession(operationID: String, sessionID: String) {
    operationSessionIDs[operationID] = sessionID
  }

  func createAndBindOperationVNCSession(operationID: String, sessionID: String) {
    addActiveVNCSession(id: sessionID)
    operationSessionIDs[operationID] = sessionID
  }

  func addActiveVNCSession(id: String) {
    let selRev = sharingRecord["selection_revision"]?.integer ?? 1
    sessions.append(
      .object([
        "id": .string(id),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("vnc"),
        "screen_id": .string("atlas-display-1"),
        "selection_revision": .integer(selRev),
        "state": .string("active"),
        "open_requested": .bool(true),
        "input_granted": .bool(false),
        "expires_at": .integer(0),
        "created_at": .integer(now + 240),
        "server_observed_at": .integer(now + 240),
        "revision": .integer(1),
      ]))
  }

  func injectRetiredStaleAndReconnectedScenario() {
    let selRev = sharingRecord["selection_revision"]?.integer ?? 3
    sessions = [
      .object([
        "id": .string("session_founder_tmux"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("tmux"),
        "terminal_id": .string("shell"),
        "selection_revision": .integer(selRev),
        "state": .string("closed"),
        "input_requested_by": .string(PreviewIDs.mira),
        "input_granted": .bool(true),
        "expires_at": .integer(0),
        "server_observed_at": .integer(now + 120),
        "revision": .integer(9),
      ]),
      .object([
        "id": .string("session_retired_revoked"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("tmux"),
        "terminal_id": .string("shell"),
        "selection_revision": .integer(selRev),
        "state": .string("revoked"),
        "expires_at": .integer(0),
        "server_observed_at": .integer(now + 120),
        "revision": .integer(4),
      ]),
      .object([
        "id": .string("session_delegate_tmux"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.ember),
        "target_id": .string(PreviewIDs.atlas),
        "grant_id": .string("grant_ember_view"),
        "mode": .string("tmux"),
        "terminal_id": .string("shell"),
        "selection_revision": .integer(selRev),
        "state": .string("expired"),
        "expires_at": .integer(now + 60),
        "server_observed_at": .integer(now + 120),
        "revision": .integer(3),
      ]),
      .object([
        "id": .string("session_founder_stale"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("tmux"),
        "terminal_id": .string("execution"),
        "selection_revision": .integer(1),
        "state": .string("active"),
        "open_requested": .bool(true),
        "expires_at": .integer(0),
        "server_observed_at": .integer(now + 120),
        "revision": .integer(2),
      ]),
      .object([
        "id": .string("session_founder_reconnected"),
        "purpose": .string("sharing"),
        "requester_id": .string(PreviewIDs.mira),
        "target_id": .string(PreviewIDs.atlas),
        "mode": .string("tmux"),
        "terminal_id": .string("shell"),
        "selection_revision": .integer(selRev),
        "state": .string("active"),
        "open_requested": .bool(true),
        "input_granted": .bool(false),
        "expires_at": .integer(0),
        "server_observed_at": .integer(now + 120),
        "revision": .integer(1),
      ]),
    ]
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .agents:
      let base = try await preview.query(query)
      var list = base.data.array ?? []
      list = list.map { item in
        guard item.id == PreviewIDs.atlas, var obj = item.object else { return item }
        obj["screens"] = .array([
          .object([
            "id": .string("atlas-display-1"),
            "name": .string("Atlas Studio Display"),
            "scope": .string("screen"),
            "width": .integer(1470),
            "height": .integer(956),
            "primary": .bool(true),
          ])
        ])
        return .object(obj)
      }
      return CLIResponse(data: .array(list), operationID: nil, warnings: [])
    case .sharing:
      return CLIResponse(data: sharingRecord, operationID: nil, warnings: [])
    case .sharingSessions:
      let list =
        omitRetiredFromSharingSessions
        ? sessions.filter { !SharingSessionPolicy.isRetired($0, treatEmptyStateAsRetired: true) }
        : sessions
      return CLIResponse(data: .array(list), operationID: nil, warnings: [])
    case .sessions:
      return CLIResponse(data: .array(sessions), operationID: nil, warnings: [])
    case .session:
      guard let found = sessions.first(where: { $0.id == query.id }) else {
        throw CLIFailure(code: "not-found", message: "Session not found.")
      }
      return CLIResponse(data: found, operationID: nil, warnings: [])
    case .sharingStatus:
      guard let sid = operationSessionIDs[query.id],
        let found = sessions.first(where: { $0.id == sid })
      else {
        throw CLIFailure(
          code: "not-found", message: "No retained sharing launch exists for this operation.")
      }
      return CLIResponse(data: found, operationID: nil, warnings: [])
    case .help:
      let response = try await preview.query(query)
      var help = try XCTUnwrap(response.data.object)
      var commands = try XCTUnwrap(help["commands"]?.array)
      commands += [
        "share open", "share status", "share select", "share approve", "share revoke",
        "share input", "share release-input", "share show", "share sessions",
      ].map(JSONValue.string)
      help["commands"] = .array(commands)
      return CLIResponse(data: .object(help), operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    mutations.append(
      RecordedSharingMutation(
        kind: mutation.kind, target: mutation.target, revision: mutation.revision))
    switch mutation.kind {
    case .sharingSelect:
      guard var obj = sharingRecord.object else {
        throw CLIFailure.invalid("Missing sharing record.")
      }
      let mode = mutation.body["mode"]?.string ?? ""
      let resourceID = mutation.body["resource_id"]?.string ?? ""
      let nextRev = (obj["revision"]?.integer ?? 1) + 1
      let nextSelRev = (obj["selection_revision"]?.integer ?? 1) + 1
      if mode == "tmux" {
        obj["terminal_id"] = .string(resourceID)
        obj["follow_execution"] = .bool(resourceID == "execution")
      } else if mode == "vnc" {
        obj["screen_id"] = .string(resourceID)
      }
      if let prot = mutation.body["protected"]?.boolean {
        obj["protected"] = .bool(prot)
      }
      obj["revision"] = .integer(nextRev)
      obj["selection_revision"] = .integer(nextSelRev)
      sharingRecord = .object(obj)

      sessions = sessions.map { session in
        guard !SharingSessionPolicy.isRetired(session), var sObj = session.object else {
          return session
        }
        sObj["selection_revision"] = .integer(nextSelRev)
        sObj["input_requested_by"] = .string("")
        if sObj["mode"]?.string == "tmux" && mode == "tmux" {
          sObj["terminal_id"] = .string(resourceID)
        } else if sObj["mode"]?.string == "vnc" && mode == "vnc" {
          sObj["screen_id"] = .string(resourceID)
        }
        sObj["revision"] = .integer((sObj["revision"]?.integer ?? 1) + 1)
        return .object(sObj)
      }
      return CLIResponse(data: sharingRecord, operationID: operationID, warnings: [])

    case .sharingInput:
      guard let idx = sessions.firstIndex(where: { $0.id == mutation.target }),
        var obj = sessions[idx].object
      else {
        throw CLIFailure(code: "not-found", message: "Session not found.")
      }
      let currentRev = obj["revision"]?.integer ?? 1
      guard mutation.revision == currentRev else {
        throw CLIFailure(code: "conflict", message: "Stale session revision.")
      }
      obj["input_requested_by"] = .string(PreviewIDs.mira)
      obj["revision"] = .integer(currentRev + 1)
      let updated = JSONValue.object(obj)
      sessions[idx] = updated
      return CLIResponse(data: updated, operationID: operationID, warnings: [])

    case .sharingReleaseInput:
      guard let idx = sessions.firstIndex(where: { $0.id == mutation.target }),
        var obj = sessions[idx].object
      else {
        throw CLIFailure(code: "not-found", message: "Session not found.")
      }
      let currentRev = obj["revision"]?.integer ?? 1
      guard mutation.revision == currentRev else {
        throw CLIFailure(code: "conflict", message: "Stale session revision.")
      }
      obj["input_requested_by"] = .string("")
      obj["input_granted"] = .bool(false)
      obj["revision"] = .integer(currentRev + 1)
      let updated = JSONValue.object(obj)
      sessions[idx] = updated
      return CLIResponse(data: updated, operationID: operationID, warnings: [])

    default:
      throw CLIFailure.invalid("Unexpected mutation \(mutation.kind)")
    }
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
