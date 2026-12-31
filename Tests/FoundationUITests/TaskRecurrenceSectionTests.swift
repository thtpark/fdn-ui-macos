import AppKit
import Foundation
import FoundationCore
import FoundationMedia
import FoundationUI
import SwiftUI
import Vision
import XCTest

private actor RecurrenceSectionCLI: AgentCLI {
  let task: JSONValue
  let recurrenceStatus: JSONValue
  let preview = PreviewCLI()

  init(task: JSONValue, recurrenceStatus: JSONValue) {
    self.task = task
    self.recurrenceStatus = recurrenceStatus
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    switch query.kind {
    case .task:
      return CLIResponse(data: task, operationID: nil, warnings: [])
    case .taskRecurrence:
      return CLIResponse(data: recurrenceStatus, operationID: nil, warnings: [])
    case .taskOccurrences, .discussion:
      return CLIResponse(
        data: .object(["items": .array([]), "has_more": .bool(false)]),
        operationID: nil, warnings: [])
    case .runs:
      return CLIResponse(data: .array([]), operationID: nil, warnings: [])
    default:
      return try await preview.query(query)
    }
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    try await preview.mutate(mutation, operationID: operationID)
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    await preview.watch(since: since)
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    await preview.observations()
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {
    try await preview.setSubscriptions(queries)
  }

  func close() async { await preview.close() }
}

@MainActor
final class TaskRecurrenceSectionTests: XCTestCase {
  func testWeeklyWeekdaysFormatTwoAndFourAsTuesdayAndThursday() {
    let status: JSONValue = .object([
      "schedule_revision": .integer(1),
      "rule": .object([
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "weekdays": .array([.integer(2), .integer(4)]),
        "hour": .integer(9),
        "minute": .integer(0),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ]),
    ])
    XCTAssertEqual(
      TaskRecurrenceSummary.format(status: status),
      "Every 1 weekly on Tuesday and Thursday at 09:00 (UTC) · missed: skip · per-child approval · schedule rev 1"
    )

    let unsortedDuplicates: JSONValue = .object([
      "schedule_revision": .integer(2),
      "rule": .object([
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "weekdays": .array([.integer(4), .integer(2), .integer(4)]),
        "hour": .integer(9),
        "minute": .integer(0),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ]),
    ])
    XCTAssertEqual(
      TaskRecurrenceSummary.format(status: unsortedDuplicates),
      "Every 1 weekly on Tuesday and Thursday at 09:00 (UTC) · missed: skip · per-child approval · schedule rev 2"
    )
  }

  func testWeeklyWeekdaySevenReadsAsSundayAndPreservesScheduleFields() {
    let status: JSONValue = .object([
      "schedule_revision": .integer(3),
      "rule": .object([
        "cadence": .string("weekly"),
        "interval": .integer(2),
        "weekdays": .array([.integer(7)]),
        "hour": .integer(18),
        "minute": .integer(45),
        "timezone": .string("America/Los_Angeles"),
        "missed_policy": .string("catch-up"),
        "inherit_readiness": .bool(true),
      ]),
    ])
    XCTAssertEqual(
      TaskRecurrenceSummary.format(status: status),
      "Every 2 weekly on Sunday at 18:45 (America/Los_Angeles) · missed: catch-up · inherit readiness · schedule rev 3"
    )

    XCTAssertEqual(
      TaskRecurrenceSummary.weekdayList(.array([.integer(1), .integer(3), .integer(5)])),
      "Monday, Wednesday, and Friday"
    )
  }

  func testMissingOrEmptyWeeklyWeekdaysNeverInventsMonday() {
    let missingCases: [JSONValue?] = [
      nil,
      .null,
      .array([]),
      .array([.integer(0), .integer(8), .string("1")]),
    ]
    for weekdays in missingCases {
      var rule: [String: JSONValue] = [
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "hour": .integer(9),
        "minute": .integer(30),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ]
      if let weekdays {
        rule["weekdays"] = weekdays
      }
      let summary = TaskRecurrenceSummary.format(
        status: .object([
          "schedule_revision": .integer(1),
          "rule": .object(rule),
        ]))
      XCTAssertEqual(
        summary,
        "Every 1 weekly at 09:30 (UTC) · missed: skip · per-child approval · schedule rev 1"
      )
      XCTAssertFalse(summary?.localizedCaseInsensitiveContains("Monday") ?? true)
    }

    XCTAssertNil(TaskRecurrenceSummary.format(status: .object(["rule": .null])))
  }

  func testNonWeeklySummariesDoNotGainWeekdaysAndPreserveFields() {
    let cases:
      [(
        cadence: String, interval: Int64, hour: Int64, minute: Int64, tz: String, missed: String,
        inherit: Bool, rev: Int64, expected: String
      )] = [
        (
          "hourly", 4, 0, 30, "UTC", "skip", false, 1,
          "Every 4 hourly at 00:30 (UTC) · missed: skip · per-child approval · schedule rev 1"
        ),
        (
          "daily", 3, 8, 15, "Europe/London", "skip", true, 2,
          "Every 3 daily at 08:15 (Europe/London) · missed: skip · inherit readiness · schedule rev 2"
        ),
        (
          "monthly", 1, 10, 5, "Asia/Tokyo", "catch-up", false, 4,
          "Every 1 monthly at 10:05 (Asia/Tokyo) · missed: catch-up · per-child approval · schedule rev 4"
        ),
      ]

    for item in cases {
      let status: JSONValue = .object([
        "schedule_revision": .integer(item.rev),
        "rule": .object([
          "cadence": .string(item.cadence),
          "interval": .integer(item.interval),
          "weekdays": .array([.integer(2), .integer(4)]),
          "month_day": .integer(15),
          "hour": .integer(item.hour),
          "minute": .integer(item.minute),
          "timezone": .string(item.tz),
          "missed_policy": .string(item.missed),
          "inherit_readiness": .bool(item.inherit),
        ]),
      ])
      let summary = TaskRecurrenceSummary.format(status: status)
      XCTAssertEqual(summary, item.expected)
      for day in ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"] {
        XCTAssertFalse(
          summary?.contains(day) ?? true, "Unexpected weekday \(day) in \(summary ?? "")")
      }
    }
  }

  func testTaskDetailContentRendersRecurrenceWeekdaysInWideAndCompactLayouts() async throws {
    let tueThuWide = try await renderRecurrenceDetail(
      name: "recurrence-weekly-tue-thu-wide",
      width: 1040, height: 860,
      rule: [
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "weekdays": .array([.integer(2), .integer(4)]),
        "hour": .integer(9),
        "minute": .integer(0),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ],
      scheduleRevision: 1)
    for expected in [
      "Recurring schedule", "Every 1 weekly on Tuesday and Thursday", "09:00", "UTC",
      "per-child approval",
    ] {
      XCTAssertTrue(tueThuWide.contains(expected), tueThuWide)
    }

    let tueThuCompact = try await renderRecurrenceDetail(
      name: "recurrence-weekly-tue-thu-compact",
      width: 390, height: 920,
      rule: [
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "weekdays": .array([.integer(2), .integer(4)]),
        "hour": .integer(9),
        "minute": .integer(0),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ],
      scheduleRevision: 1)
    XCTAssertTrue(tueThuCompact.contains("Tuesday and Thursday"), tueThuCompact)
    XCTAssertTrue(tueThuCompact.contains("09:00"), tueThuCompact)
    XCTAssertTrue(tueThuCompact.contains("UTC"), tueThuCompact)
    XCTAssertTrue(tueThuCompact.contains("per-child approval"), tueThuCompact)

    let sundayWide = try await renderRecurrenceDetail(
      name: "recurrence-weekly-sunday-wide",
      width: 1040, height: 860,
      rule: [
        "cadence": .string("weekly"),
        "interval": .integer(2),
        "weekdays": .array([.integer(7)]),
        "hour": .integer(18),
        "minute": .integer(45),
        "timezone": .string("America/Los_Angeles"),
        "missed_policy": .string("catch-up"),
        "inherit_readiness": .bool(true),
      ],
      scheduleRevision: 3)
    for expected in [
      "Every 2 weekly on Sunday", "18:45", "America/Los_Angeles", "inherit readiness",
    ] {
      XCTAssertTrue(sundayWide.contains(expected), sundayWide)
    }

    let missingWeekdays = try await renderRecurrenceDetail(
      name: "recurrence-weekly-missing-days",
      width: 1040, height: 860,
      rule: [
        "cadence": .string("weekly"),
        "interval": .integer(1),
        "hour": .integer(9),
        "minute": .integer(30),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(false),
      ],
      scheduleRevision: 1)
    XCTAssertTrue(missingWeekdays.contains("Every 1 weekly at 09:30"), missingWeekdays)
    XCTAssertFalse(missingWeekdays.localizedCaseInsensitiveContains("Monday"), missingWeekdays)

    let dailyNoWeekdays = try await renderRecurrenceDetail(
      name: "recurrence-daily-no-weekdays",
      width: 1040, height: 860,
      rule: [
        "cadence": .string("daily"),
        "interval": .integer(3),
        "weekdays": .array([.integer(2), .integer(4)]),
        "hour": .integer(8),
        "minute": .integer(15),
        "timezone": .string("UTC"),
        "missed_policy": .string("skip"),
        "inherit_readiness": .bool(true),
      ],
      scheduleRevision: 2)
    XCTAssertTrue(dailyNoWeekdays.contains("Every 3 daily at 08:15"), dailyNoWeekdays)
    XCTAssertFalse(dailyNoWeekdays.localizedCaseInsensitiveContains("Tuesday"), dailyNoWeekdays)
    XCTAssertFalse(dailyNoWeekdays.localizedCaseInsensitiveContains("Thursday"), dailyNoWeekdays)
  }

  private func renderRecurrenceDetail(
    name: String, width: CGFloat, height: CGFloat,
    rule: [String: JSONValue], scheduleRevision: Int64
  ) async throws -> String {
    _ = NSApplication.shared
    let id = "task_recurrence_fixture"
    let task: JSONValue = .object([
      "id": .string(id),
      "title": .string("Weekly triage template"),
      "status": .string("todo"),
      "repetitive": .bool(true),
      "description": .string("Check open MVP items."),
      "acceptance_criteria": .string("Report status clearly."),
      "priority": .integer(2),
      "importance": .integer(2),
      "spec_generation": .integer(1),
      "result_generation": .integer(0),
      "revision": .integer(2),
      "recurrence": .object(rule),
    ])
    let status: JSONValue = .object([
      "task_id": .string(id),
      "configured": .bool(true),
      "eligible": .bool(true),
      "spec_generation": .integer(1),
      "schedule_revision": .integer(scheduleRevision),
      "project_epoch": .integer(1),
      "total_generated": .integer(2),
      "rule": .object(rule),
    ])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "TaskRecurrenceRender-\(UUID().uuidString)")
    let cli = RecurrenceSectionCLI(task: task, recurrenceStatus: status)
    let model = AppModel(preview: true, privateStore: PrivateStore(root: root), client: cli)
    await model.connect()
    await model.load(ReadQuery(.task, id: id))
    await model.load(ReadQuery(.taskRecurrence, id: id))
    await model.load(ReadQuery(.taskOccurrences, id: id, limit: 10))
    await model.load(ReadQuery(.discussion, id: id))
    await model.load(ReadQuery(.runs, id: id))

    let content = TaskDetailContent(
      model: model, id: id, activityFilter: .constant(.all), actionsEnabled: false
    )
    .frame(width: width, height: height)
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(\.colorScheme, .light)

    let host = NSHostingView(rootView: content)
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    host.frame = frame
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    host.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    host.layoutSubtreeIfNeeded()

    let scale = max(2, Int(window.backingScaleFactor.rounded()))
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(frame.width) * scale,
        pixelsHigh: Int(frame.height) * scale,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      ))
    bitmap.size = frame.size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    if let snapshotDir = ProcessInfo.processInfo.environment["FOUNDATION_UI_SNAPSHOT_DIR"] {
      let dirURL = URL(fileURLWithPath: snapshotDir, isDirectory: true)
      try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
      let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try pngData.write(to: dirURL.appendingPathComponent("\(name).png"))
    }
    window.contentView = nil
    _ = await model.shutdown()
    if FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.removeItem(at: root)
    }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }
}
