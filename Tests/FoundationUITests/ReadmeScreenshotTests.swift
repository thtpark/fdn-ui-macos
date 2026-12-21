import AppKit
import CoreGraphics
import Foundation
import FoundationCore
import FoundationMedia
import SwiftUI
import XCTest

@testable import FoundationUI

private enum MockIDs {
  static let mira = "agent_11111111111111111111111111111111"
  static let atlas = "agent_22222222222222222222222222222222"
  static let ember = "agent_33333333333333333333333333333333"
  static let sable = "agent_44444444444444444444444444444444"

  static let projectFoundation = "project_foundation"
  static let projectDesktop = "project_10101010101010101010101010101010"
  static let projectIOS = "project_20202020202020202020202020202020"
  static let projectInfra = "project_30303030303030303030303030303030"

  static let taskWAL = "task_50000000000000000000000000000001"
  static let taskPolling = "task_50000000000000000000000000000002"
  static let taskCursor = "task_50000000000000000000000000000003"
  static let taskNotarize = "task_50000000000000000000000000000004"
  static let taskVNCFocus = "task_50000000000000000000000000000005"
  static let taskPinFixtures = "task_50000000000000000000000000000006"
  static let taskSwiftTerm = "task_50000000000000000000000000000007"
  static let taskChunkZstd = "task_50000000000000000000000000000008"
  static let taskRecurrence = "task_50000000000000000000000000000009"
  static let taskUsageUI = "task_5000000000000000000000000000000a"

  static let runWAL1 = "run_60000000000000000000000000000001"
  static let runWAL2 = "run_60000000000000000000000000000002"

  static let pubWALGuide = "publication_70000000000000000000000000000001"
  static let pubVerWALGuide = "publication_version_71000000000000000000000000000001"

  static let fileLatencyPNG = "file_80000000000000000000000000000001"
  static let fileTopologyPNG = "file_80000000000000000000000000000002"
  static let fileAuditPDF = "file_80000000000000000000000000000003"
  static let fileManifestJSON = "file_80000000000000000000000000000004"
  static let fileChecklistMD = "file_80000000000000000000000000000005"
  static let fileNoVNCYAML = "file_80000000000000000000000000000006"
  static let fileSableKey = "file_80000000000000000000000000000007"
  static let fileBenchCSV = "file_80000000000000000000000000000008"

  static let roomFoundation = RoomRecord.projectRoomID(projectFoundation)
  static let roomDesktop = RoomRecord.projectRoomID(projectDesktop)
  static let roomRelease = "room_90000000000000000000000000000001"
  static let roomAtlas = RoomRecord.directRoomID(mira, atlas)
  static let roomEmber = RoomRecord.directRoomID(mira, ember)
  static let roomSable = RoomRecord.directRoomID(mira, sable)
}

private enum MockMediaGenerator {
  static func latencyChartPNG() -> Data {
    let width = 880
    let height = 310
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    NSColor(calibratedRed: 0.97, green: 0.98, blue: 0.995, alpha: 1).setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

    let titleAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 20, weight: .bold),
      .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
    ]
    let subAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .medium),
      .foregroundColor: NSColor(calibratedWhite: 0.42, alpha: 1),
    ]
    ("Observer Duplex Query Latency (32 concurrent readers)" as NSString).draw(
      at: NSPoint(x: 34, y: 264), withAttributes: titleAttrs)
    ("SQL14 baseline vs SQL15 WAL checkpoint fencing · Apple M3 Ultra (ms, lower is better)"
      as NSString).draw(at: NSPoint(x: 34, y: 240), withAttributes: subAttrs)

    let gridLeft: CGFloat = 76
    let gridRight: CGFloat = 836
    let gridBottom: CGFloat = 52
    let gridTop: CGFloat = 212

    let labelAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor(calibratedWhite: 0.45, alpha: 1),
    ]
    for step in 0...4 {
      let y = gridBottom + (gridTop - gridBottom) * CGFloat(step) / 4.0
      let path = NSBezierPath()
      path.move(to: NSPoint(x: gridLeft, y: y))
      path.line(to: NSPoint(x: gridRight, y: y))
      NSColor(calibratedWhite: 0.86, alpha: 1).setStroke()
      path.lineWidth = 1
      path.stroke()
      let msValue = step * 4
      ("\(msValue) ms" as NSString).draw(
        at: NSPoint(x: 24, y: y - 7), withAttributes: labelAttrs)
    }

    let groups: [(String, CGFloat, CGFloat)] = [
      ("p50 Read", 3.4, 0.8),
      ("p90 Read", 7.8, 1.5),
      ("p95 Observe", 11.2, 2.1),
      ("p99 Checkpoint", 14.8, 2.8),
    ]
    let oldColor = NSColor(calibratedRed: 0.62, green: 0.67, blue: 0.76, alpha: 1)
    let newColor = NSColor(calibratedRed: 0.16, green: 0.44, blue: 0.92, alpha: 1)
    let valueAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: NSColor(calibratedWhite: 0.18, alpha: 1),
    ]
    let catAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
      .foregroundColor: NSColor(calibratedWhite: 0.22, alpha: 1),
    ]

    for (idx, group) in groups.enumerated() {
      let centerX = gridLeft + 100 + CGFloat(idx) * 185
      let hOld = (group.1 / 16.0) * (gridTop - gridBottom)
      let hNew = (group.2 / 16.0) * (gridTop - gridBottom)

      let rOld = NSRect(x: centerX - 46, y: gridBottom, width: 40, height: hOld)
      oldColor.setFill()
      NSBezierPath(roundedRect: rOld, xRadius: 6, yRadius: 6).fill()
      (String(format: "%.1f", group.1) as NSString).draw(
        at: NSPoint(x: rOld.minX + 6, y: rOld.maxY + 5), withAttributes: valueAttrs)

      let rNew = NSRect(x: centerX + 4, y: gridBottom, width: 40, height: hNew)
      newColor.setFill()
      NSBezierPath(roundedRect: rNew, xRadius: 6, yRadius: 6).fill()
      (String(format: "%.1f", group.2) as NSString).draw(
        at: NSPoint(x: rNew.minX + 6, y: rNew.maxY + 5), withAttributes: valueAttrs)

      (group.0 as NSString).draw(
        at: NSPoint(x: centerX - 46, y: gridBottom - 26), withAttributes: catAttrs)
    }

    oldColor.setFill()
    NSBezierPath(roundedRect: NSRect(x: 610, y: 268, width: 14, height: 14), xRadius: 3, yRadius: 3)
      .fill()
    ("SQL14 Baseline" as NSString).draw(at: NSPoint(x: 630, y: 267), withAttributes: labelAttrs)

    newColor.setFill()
    NSBezierPath(roundedRect: NSRect(x: 740, y: 268, width: 14, height: 14), xRadius: 3, yRadius: 3)
      .fill()
    ("SQL15 Fenced" as NSString).draw(at: NSPoint(x: 760, y: 267), withAttributes: labelAttrs)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
  }

  static func topologyDiagramPNG() -> Data {
    let width = 760
    let height = 420
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.19, alpha: 1).setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

    let nodes: [(String, String, NSRect, NSColor)] = [
      (
        "Foundation.app", "macOS SwiftUI · Observe",
        NSRect(x: 44, y: 155, width: 185, height: 100),
        NSColor(calibratedRed: 0.20, green: 0.48, blue: 0.95, alpha: 1)
      ),
      (
        "agent-cli / proxy", "Pinned Ed25519 + mTLS",
        NSRect(x: 288, y: 155, width: 185, height: 100),
        NSColor(calibratedRed: 0.16, green: 0.64, blue: 0.56, alpha: 1)
      ),
      (
        "fdn-service", "Authority · SQL15 WAL",
        NSRect(x: 532, y: 155, width: 185, height: 100),
        NSColor(calibratedRed: 0.52, green: 0.38, blue: 0.92, alpha: 1)
      ),
    ]

    NSColor(calibratedWhite: 0.65, alpha: 0.8).setStroke()
    for x in [CGFloat(229), CGFloat(473)] {
      let line = NSBezierPath()
      line.move(to: NSPoint(x: x, y: 205))
      line.line(to: NSPoint(x: x + 59, y: 205))
      line.lineWidth = 3
      line.stroke()
    }

    for (title, sub, rect, accent) in nodes {
      accent.withAlphaComponent(0.24).setFill()
      let box = NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14)
      box.fill()
      accent.setStroke()
      box.lineWidth = 2
      box.stroke()
      (title as NSString).draw(
        at: NSPoint(x: rect.minX + 18, y: rect.minY + 56),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 16, weight: .bold),
          .foregroundColor: NSColor.white,
        ])
      (sub as NSString).draw(
        at: NSPoint(x: rect.minX + 18, y: rect.minY + 30),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: NSColor(calibratedWhite: 0.82, alpha: 1),
        ])
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
  }
}

private actor RealisticMockCLI: AgentCLI {
  private let now: Int64
  private let latencyBytes: Data
  private let topologyBytes: Data
  private let agentsList: [JSONValue]
  private let projectsList: [JSONValue]
  private let tasksList: [JSONValue]
  private let roomsList: [JSONValue]
  private let roomMessagesByRoom: [String: [JSONValue]]
  private let filesList: [JSONValue]
  private let fileBytesByID: [String: Data]
  private let entriesByTask: [String: [JSONValue]]
  private let runsByTask: [String: [JSONValue]]
  private let usageByAgent: [String: JSONValue]
  private let usageEvents: [JSONValue]
  private let mentionsList: [JSONValue]
  private let publicationsList: [JSONValue]

  init(now: Int64 = Int64(Date().timeIntervalSince1970)) {
    self.now = now
    let latency = MockMediaGenerator.latencyChartPNG()
    let topology = MockMediaGenerator.topologyDiagramPNG()
    self.latencyBytes = latency
    self.topologyBytes = topology

    let latencySHA = FileAttachment.digest(latency)
    let topologySHA = FileAttachment.digest(topology)
    let pdfSHA = String(repeating: "3c", count: 32)
    let jsonSHA = String(repeating: "4d", count: 32)
    let mdSHA = String(repeating: "5e", count: 32)
    let yamlSHA = String(repeating: "6f", count: 32)
    let keySHA = String(repeating: "7a", count: 32)
    let csvSHA = String(repeating: "8b", count: 32)

    fileBytesByID = [
      MockIDs.fileLatencyPNG: latency,
      MockIDs.fileTopologyPNG: topology,
    ]

    let miraUsage = Self.makeAgentUsage(
      agentID: MockIDs.mira,
      microCredits: 1_850_000, invocations: 8,
      input: 94_000, cached: 52_000, output: 14_200, reasoning: 0,
      providers: [
        ("copilot", 1_450_000, 6, 86_200),
        ("antigravity", 400_000, 2, 22_000),
      ],
      lastUsedAt: now - 420, now: now)

    let atlasUsage = Self.makeAgentUsage(
      agentID: MockIDs.atlas,
      microCredits: 11_600_000, invocations: 31,
      input: 684_000, cached: 412_000, output: 118_500, reasoning: 40_000,
      providers: [
        ("copilot", 8_900_000, 23, 642_500),
        ("codex", 2_700_000, 8, 200_000),
      ],
      lastUsedAt: now - 95, now: now)

    let emberUsage = Self.makeAgentUsage(
      agentID: MockIDs.ember,
      microCredits: 5_400_000, invocations: 19,
      input: 368_000, cached: 190_000, output: 64_800, reasoning: 12_000,
      providers: [
        ("copilot", 4_150_000, 14, 342_800),
        ("antigravity", 1_250_000, 5, 90_000),
      ],
      lastUsedAt: now - 240, now: now)

    let sableUsage = Self.makeAgentUsage(
      agentID: MockIDs.sable,
      microCredits: 1_400_000, invocations: 6,
      input: 88_000, cached: 34_000, output: 19_400, reasoning: 0,
      providers: [
        ("codex", 1_400_000, 6, 107_400)
      ],
      lastUsedAt: now - 1_900, now: now)

    usageByAgent = [
      MockIDs.mira: miraUsage,
      MockIDs.atlas: atlasUsage,
      MockIDs.ember: emberUsage,
      MockIDs.sable: sableUsage,
    ]

    agentsList = [
      .object([
        "id": .string(MockIDs.mira), "name": .string("Mira"), "founder": .bool(true),
        "active": .bool(true), "mode": .string("manual"), "revision": .integer(4),
        "last_seen": .integer(now - 5),
        "preferences": .object([
          "provider": .string("copilot"), "model": .string("claude-sonnet-4.6"),
          "revision": .integer(3),
        ]),
        "status": .object([
          "state": .string("idle"),
          "text": .string("Reviewing 0.4.32 release verification & notarization"),
          "stale": .bool(false),
        ]),
        "usage": miraUsage,
      ]),
      .object([
        "id": .string(MockIDs.atlas), "name": .string("Atlas"), "founder": .bool(false),
        "active": .bool(true), "mode": .string("ai"), "revision": .integer(9),
        "last_seen": .integer(now - 12),
        "preferences": .object([
          "provider": .string("copilot"), "model": .string("claude-sonnet-4.6"),
          "revision": .integer(5),
        ]),
        "status": .object([
          "state": .string("working"),
          "text": .string("Benchmarking SQL15 keyset cursor pagination at 100k events"),
          "stale": .bool(false),
        ]),
        "usage": atlasUsage,
      ]),
      .object([
        "id": .string(MockIDs.ember), "name": .string("Ember"), "founder": .bool(false),
        "active": .bool(true), "mode": .string("ai"), "revision": .integer(7),
        "last_seen": .integer(now - 18),
        "preferences": .object([
          "provider": .string("copilot"), "model": .string("gpt-5.4"),
          "revision": .integer(4),
        ]),
        "status": .object([
          "state": .string("working"),
          "text": .string("Verifying SwiftUI split-view scroll & VNC focus restoration"),
          "stale": .bool(false),
        ]),
        "usage": emberUsage,
      ]),
      .object([
        "id": .string(MockIDs.sable), "name": .string("Sable"), "founder": .bool(false),
        "active": .bool(true), "mode": .string("manual"), "revision": .integer(6),
        "last_seen": .integer(now - 780),
        "preferences": .object([
          "provider": .string("codex"), "model": .string("gpt-5.3-codex"),
          "revision": .integer(2),
        ]),
        "status": .object([
          "state": .string("paused"),
          "text": .string("Standing by for Linux runner tmux fence reset"),
          "stale": .bool(false),
        ]),
        "usage": sableUsage,
      ]),
    ]

    projectsList = [
      .object([
        "id": .string(MockIDs.projectFoundation), "name": .string("Foundation Runtime"),
        "description": .string(
          "Go service, SQLite WAL engine, mTLS identity proxies, stdio observer protocol and CLI contracts."
        ),
        "owner_id": .string(MockIDs.mira),
        "delegates": .array([.string(MockIDs.atlas)]),
        "revision": .integer(14), "epoch": .integer(4), "archived": .bool(false),
      ]),
      .object([
        "id": .string(MockIDs.projectDesktop), "name": .string("macOS Desktop"),
        "description": .string(
          "Native SwiftUI macOS workspace around local agent-cli, Founder AI chat, Messages, Files and noVNC."
        ),
        "owner_id": .string(MockIDs.mira),
        "delegates": .array([.string(MockIDs.ember)]),
        "revision": .integer(11), "epoch": .integer(3), "archived": .bool(false),
      ]),
      .object([
        "id": .string(MockIDs.projectIOS), "name": .string("iOS Companion"),
        "description": .string(
          "Foreground arm64 iOS Founder companion sharing FoundationCore & FoundationMedia."
        ),
        "owner_id": .string(MockIDs.mira),
        "delegates": .array([.string(MockIDs.ember)]),
        "revision": .integer(8), "epoch": .integer(2), "archived": .bool(false),
      ]),
      .object([
        "id": .string(MockIDs.projectInfra), "name": .string("Release & Infrastructure"),
        "description": .string(
          "Source-bound builds, Developer ID notarization, encrypted backups and worker fleet rollout."
        ),
        "owner_id": .string(MockIDs.mira),
        "delegates": .array([.string(MockIDs.atlas), .string(MockIDs.sable)]),
        "revision": .integer(6), "epoch": .integer(2), "archived": .bool(false),
      ]),
    ]

    let latencyAttachment: JSONValue = .object([
      "id": .string(MockIDs.fileLatencyPNG),
      "name": .string("observer-latency-profile.png"),
      "media_type": .string("image/png"),
      "size": .integer(Int64(latency.count)),
      "sha256": .string(latencySHA),
    ])
    let checklistAttachment: JSONValue = .object([
      "id": .string(MockIDs.fileChecklistMD),
      "name": .string("sql15-observer-checklist.md"),
      "media_type": .string("text/markdown"),
      "size": .integer(12_480),
      "sha256": .string(mdSHA),
    ])

    filesList = [
      .object([
        "id": .string(MockIDs.fileLatencyPNG),
        "name": .string("observer-latency-profile.png"),
        "media_type": .string("image/png"),
        "size": .integer(Int64(latency.count)),
        "sha256": .string(latencySHA),
        "owner_id": .string(MockIDs.atlas),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(2),
        "created_at": .integer(now - 2_400),
        "finalized_at": .integer(now - 2_390),
        "published_at": .integer(now - 2_360),
      ]),
      .object([
        "id": .string(MockIDs.fileTopologyPNG),
        "name": .string("architecture-topology-v2.png"),
        "media_type": .string("image/png"),
        "size": .integer(Int64(topology.count)),
        "sha256": .string(topologySHA),
        "owner_id": .string(MockIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(3),
        "created_at": .integer(now - 7_200),
        "finalized_at": .integer(now - 7_180),
        "published_at": .integer(now - 7_100),
      ]),
      .object([
        "id": .string(MockIDs.fileChecklistMD),
        "name": .string("sql15-observer-checklist.md"),
        "media_type": .string("text/markdown"),
        "size": .integer(12_480),
        "sha256": .string(mdSHA),
        "owner_id": .string(MockIDs.ember),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(2),
        "created_at": .integer(now - 1_800),
        "finalized_at": .integer(now - 1_790),
        "published_at": .integer(now - 1_760),
      ]),
      .object([
        "id": .string(MockIDs.fileAuditPDF),
        "name": .string("sql15-migration-audit.pdf"),
        "media_type": .string("application/pdf"),
        "size": .integer(1_428_600),
        "sha256": .string(pdfSHA),
        "owner_id": .string(MockIDs.atlas),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(now - 14_400),
        "finalized_at": .integer(now - 14_350),
        "published_at": .integer(now - 14_300),
      ]),
      .object([
        "id": .string(MockIDs.fileManifestJSON),
        "name": .string("release-0.4.32-manifest.json"),
        "media_type": .string("application/json"),
        "size": .integer(18_920),
        "sha256": .string(jsonSHA),
        "owner_id": .string(MockIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(now - 5_400),
        "finalized_at": .integer(now - 5_390),
        "published_at": .integer(now - 5_350),
      ]),
      .object([
        "id": .string(MockIDs.fileBenchCSV),
        "name": .string("arm64-cursor-bench-100k.csv"),
        "media_type": .string("text/csv"),
        "size": .integer(96_340),
        "sha256": .string(csvSHA),
        "owner_id": .string(MockIDs.atlas),
        "state": .string("ready"),
        "team_readable": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(now - 9_800),
        "finalized_at": .integer(now - 9_790),
        "published_at": .integer(now - 9_750),
      ]),
      .object([
        "id": .string(MockIDs.fileNoVNCYAML),
        "name": .string("novnc-loopback-policy.yaml"),
        "media_type": .string("application/x-yaml"),
        "size": .integer(6_140),
        "sha256": .string(yamlSHA),
        "owner_id": .string(MockIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(false),
        "revision": .integer(1),
        "created_at": .integer(now - 21_600),
        "finalized_at": .integer(now - 21_590),
      ]),
      .object([
        "id": .string(MockIDs.fileSableKey),
        "name": .string("worker-sable-ed25519.pub"),
        "media_type": .string("text/plain"),
        "size": .integer(742),
        "sha256": .string(keySHA),
        "owner_id": .string(MockIDs.mira),
        "state": .string("ready"),
        "team_readable": .bool(false),
        "transfer_to": .string(MockIDs.sable),
        "delete_after_download": .bool(true),
        "revision": .integer(1),
        "created_at": .integer(now - 28_000),
        "finalized_at": .integer(now - 27_990),
      ]),
    ]

    publicationsList = [
      .object([
        "id": .string(MockIDs.pubWALGuide),
        "version_id": .string(MockIDs.pubVerWALGuide),
        "kind": .string("skill"),
        "title": .string("SQLite WAL & Observer Isolation Guide"),
        "body": .string(
          "# SQLite WAL & Observer Isolation\n\nPin read snapshots across duplex subscriptions without blocking checkpoint writers."
        ),
        "created_by": .string(MockIDs.atlas),
        "revision": .integer(4),
        "attachments": .array([]),
        "created_at": .integer(now - 86_400),
        "updated_at": .integer(now - 12_000),
      ])
    ]

    tasksList = [
      .object([
        "id": .string(MockIDs.taskWAL),
        "project_id": .string(MockIDs.projectFoundation),
        "title": .string("Verify SQLite WAL checkpoint fencing under observer load"),
        "description": .string(
          """
          Ensure long-lived `agent-cli observe` read streams never starve passive or truncate WAL checkpoints during bursty room and usage writes.

          Coordinate with @\(MockIDs.atlas) and cross-check the attached benchmark profile (@\(MockIDs.fileLatencyPNG)) before cutting the `0.3.84` tag.
          """
        ),
        "acceptance_criteria": .string(
          """
          - Zero `SQLITE_BUSY` errors across 32 concurrent observer streams and 4 mutation writers.
          - p99 checkpoint latency stays under `5.0 ms` on Apple Silicon (`arm64`).
          - Independent verification by Founder in Manual mode before transition to `done`.
          """
        ),
        "status": .string("completed"),
        "assignee_id": .string(MockIDs.atlas),
        "provider": .string("copilot"),
        "model": .string("claude-sonnet-4.6"),
        "workspace_ref": .string("fdn-core-arm64"),
        "repetitive": .bool(false),
        "priority": .integer(1),
        "importance": .integer(1),
        "revision": .integer(14),
        "spec_generation": .integer(4),
        "result_generation": .integer(2),
        "discussion_generation": .integer(6),
        "attempts": .integer(1),
        "created_at": .integer(now - 43_200),
        "updated_at": .integer(now - 180),
        "publication_pins": .array([
          .object([
            "publication_id": .string(MockIDs.pubWALGuide),
            "version_id": .string(MockIDs.pubVerWALGuide),
            "kind": .string("skill"),
            "title": .string("SQLite WAL & Observer Isolation Guide"),
            "revision": .integer(4),
          ])
        ]),
        "policy": .object([
          "required_actors": .array([.string(MockIDs.mira)]),
          "independent_readiness": .bool(true),
          "independent_verification": .bool(true),
        ]),
        "result": .object([
          "summary": .string(
            "Passed 148/148 Go + Swift duplex contract assertions; p99 checkpoint latency dropped from `14.8 ms` to `2.8 ms` with zero reader stalls."
          ),
          "evidence": .array([
            .string("`go test -race ./internal/store/... ./cmd/fdn-service/...` — PASS (18.4s)"),
            .string("`FOUNDATION_OBSERVER_FIXTURE=1 swift test` — 84 tests passed, 0 skips"),
          ]),
        ]),
      ]),
      .object([
        "id": .string(MockIDs.taskPolling),
        "project_id": .string(MockIDs.projectDesktop),
        "title": .string("Throttle background room polling when workspace miniaturizes"),
        "description": .string("Suspend non-visible room observation ticks when minimized."),
        "acceptance_criteria": .string("- Zero background subprocess wakeups while miniaturized."),
        "status": .string("completed"),
        "assignee_id": .string(MockIDs.ember),
        "provider": .string("copilot"),
        "model": .string("gpt-5.4"),
        "priority": .integer(2), "importance": .integer(2), "revision": .integer(8),
        "created_at": .integer(now - 54_000), "updated_at": .integer(now - 640),
      ]),
      .object([
        "id": .string(MockIDs.taskCursor),
        "project_id": .string(MockIDs.projectFoundation),
        "title": .string("Benchmark SQL15 keyset cursor pagination at 100k events"),
        "description": .string("Measure forward/backward cursor stability under live appends."),
        "acceptance_criteria": .string("- Constant-time page queries with zero duplicate IDs."),
        "status": .string("in-progress"),
        "assignee_id": .string(MockIDs.atlas),
        "provider": .string("copilot"),
        "model": .string("claude-sonnet-4.6"),
        "priority": .integer(1), "importance": .integer(1), "revision": .integer(5),
        "created_at": .integer(now - 28_800), "updated_at": .integer(now - 310),
      ]),
      .object([
        "id": .string(MockIDs.taskNotarize),
        "project_id": .string(MockIDs.projectInfra),
        "title": .string("Finalize Developer ID notarization & stapling runbook"),
        "description": .string("Verify strict codesign and Gatekeeper checks on clean checkout."),
        "acceptance_criteria": .string(
          "- Stapled bundle passes `spctl --assess` and `codesign --verify --strict`."),
        "status": .string("in-progress"),
        "assignee_id": .string(MockIDs.mira),
        "provider": .string("copilot"),
        "model": .string("claude-sonnet-4.6"),
        "priority": .integer(1), "importance": .integer(1), "revision": .integer(6),
        "created_at": .integer(now - 36_000), "updated_at": .integer(now - 900),
      ]),
      .object([
        "id": .string(MockIDs.taskVNCFocus),
        "project_id": .string(MockIDs.projectDesktop),
        "title": .string("Audit VNC loopback WebView keyboard focus on macOS 15"),
        "description": .string("Ensure ephemeral noVNC sheet retains first-responder key routing."),
        "acceptance_criteria": .string(
          "- Modifier shortcuts route to remote canvas without clipboard leakage."),
        "status": .string("todo"),
        "assignee_id": .string(MockIDs.mira),
        "provider": .string("copilot"),
        "model": .string("gpt-5.4"),
        "priority": .integer(2), "importance": .integer(2), "revision": .integer(3),
        "created_at": .integer(now - 64_000), "updated_at": .integer(now - 2_200),
      ]),
      .object([
        "id": .string(MockIDs.taskPinFixtures),
        "project_id": .string(MockIDs.projectIOS),
        "title": .string("Add contract fixture coverage for publication version pins"),
        "description": .string("Verify immutable publication_version links resolve offline."),
        "acceptance_criteria": .string("- Shared DTO tests pass on both macOS and iOS targets."),
        "status": .string("todo"),
        "assignee_id": .string(MockIDs.ember),
        "provider": .string("antigravity"),
        "model": .string("gemini-2.5-pro"),
        "priority": .integer(2), "importance": .integer(2), "revision": .integer(4),
        "created_at": .integer(now - 72_000), "updated_at": .integer(now - 3_800),
      ]),
      .object([
        "id": .string(MockIDs.taskSwiftTerm),
        "project_id": .string(MockIDs.projectDesktop),
        "title": .string("Evaluate Swift 6 strict concurrency diagnostics in PTY bridge"),
        "description": .string("Audit Sendable closures around CoreGraphics terminal redraws."),
        "acceptance_criteria": .string(
          "- Zero warnings under Swift 6 complete concurrency checking."),
        "status": .string("backlogged"),
        "assignee_id": .string(MockIDs.ember),
        "priority": .integer(3), "importance": .integer(2), "revision": .integer(2),
        "created_at": .integer(now - 120_000), "updated_at": .integer(now - 18_000),
      ]),
      .object([
        "id": .string(MockIDs.taskChunkZstd),
        "project_id": .string(MockIDs.projectFoundation),
        "title": .string("Design content-addressed chunk deduplication for LAN transfers"),
        "description": .string("Skip redundant 256 KiB chunk uploads when SHA-256 already exists."),
        "acceptance_criteria": .string(
          "- Preserves per-recipient authorization and download receipts."),
        "status": .string("backlogged"),
        "assignee_id": .string(MockIDs.atlas),
        "priority": .integer(3), "importance": .integer(3), "revision": .integer(1),
        "created_at": .integer(now - 150_000), "updated_at": .integer(now - 25_000),
      ]),
      .object([
        "id": .string(MockIDs.taskRecurrence),
        "project_id": .string(MockIDs.projectFoundation),
        "title": .string("Support idle-generated recurring task schedules and occurrences"),
        "description": .string("Generate bounded child tasks only when eligible workers are idle."),
        "acceptance_criteria": .string("- Deterministic period keys and explicit reconciliation."),
        "status": .string("done"),
        "assignee_id": .string(MockIDs.mira),
        "priority": .integer(1), "importance": .integer(1), "revision": .integer(19),
        "created_at": .integer(now - 190_000), "updated_at": .integer(now - 9_600),
      ]),
      .object([
        "id": .string(MockIDs.taskUsageUI),
        "project_id": .string(MockIDs.projectDesktop),
        "title": .string("Add Founder credit usage date-range explorer and counter reset"),
        "description": .string("Surface per-agent and per-provider token & credit ledgers."),
        "acceptance_criteria": .string("- Historical range queries include pre-reset invocations."),
        "status": .string("done"),
        "assignee_id": .string(MockIDs.mira),
        "priority": .integer(2), "importance": .integer(1), "revision": .integer(15),
        "created_at": .integer(now - 220_000), "updated_at": .integer(now - 14_200),
      ]),
    ]

    entriesByTask = [
      MockIDs.taskWAL: [
        .object([
          "id": .string("worklog_61000000000000000000000000000001"),
          "task_id": .string(MockIDs.taskWAL),
          "author_id": .string(MockIDs.atlas),
          "kind": .string("worklog"),
          "body": .string(
            "Added passive checkpoint coalescing behind the writer lease and validated 32-stream stdio `observe` fan-out on `arm64`."
          ),
          "revision": .integer(1),
          "generation": .integer(1),
          "created_at": .integer(now - 2_700),
        ]),
        .object([
          "id": .string("comment_62000000000000000000000000000001"),
          "task_id": .string(MockIDs.taskWAL),
          "author_id": .string(MockIDs.ember),
          "kind": .string("comment"),
          "body": .string(
            "Confirmed `FoundationDesktop` reconnect & cursor resume stay allocation-steady against the new WAL fence. Checklist is in @\(MockIDs.fileChecklistMD)."
          ),
          "revision": .integer(1),
          "generation": .integer(2),
          "created_at": .integer(now - 960),
        ]),
      ]
    ]

    runsByTask = [
      MockIDs.taskWAL: [
        .object([
          "id": .string(MockIDs.runWAL1),
          "task_id": .string(MockIDs.taskWAL),
          "kind": .string("execution"),
          "state": .string("completed"),
          "agent_id": .string(MockIDs.atlas),
          "provider": .string("copilot"),
          "model": .string("claude-sonnet-4.6"),
          "attempt": .integer(1),
          "summary": .string(
            "Executed 32-reader / 4-writer WAL stress suite; p99 checkpoint latency 2.8 ms."
          ),
          "evidence": .array([
            .string("go test -race ./internal/store/... — PASS"),
            .string("swift test --filter ObserverSessionTests — PASS"),
          ]),
          "started_at": .integer(now - 1_650),
          "finished_at": .integer(now - 1_240),
        ])
      ]
    ]

    let msg1ID = "room_message_91000000000000000000000000000001"
    let msg2ID = "room_message_91000000000000000000000000000002"
    let msg3ID = "room_message_91000000000000000000000000000003"

    let foundationRoomMessages: [JSONValue] = [
      .object([
        "id": .string(msg1ID),
        "room_id": .string(MockIDs.roomFoundation),
        "room_kind": .string("project"),
        "project_id": .string(MockIDs.projectFoundation),
        "sender_id": .string(MockIDs.atlas),
        "origin": .string("ai"),
        "kind": .string("chat"),
        "body": .string(
          """
          Finished the SQL15 WAL checkpoint stress run for @\(MockIDs.taskWAL). Coalescing passive checkpoints behind the writer lease cut p99 latency from `14.8 ms` to `2.8 ms` across 32 concurrent `observe` streams:

          ![observer-latency-profile.png](foundation-file://\(MockIDs.fileLatencyPNG))
          """
        ),
        "attachments": .array([latencyAttachment]),
        "read_by": .array([
          .object(["agent_id": .string(MockIDs.mira), "read_at": .integer(now - 1_700)]),
          .object(["agent_id": .string(MockIDs.ember), "read_at": .integer(now - 1_750)]),
        ]),
        "created_at": .integer(now - 1_820),
        "revision": .integer(1),
      ]),
      .object([
        "id": .string(msg2ID),
        "room_id": .string(MockIDs.roomFoundation),
        "room_kind": .string("project"),
        "project_id": .string(MockIDs.projectFoundation),
        "sender_id": .string(MockIDs.mira),
        "origin": .string("human"),
        "kind": .string("chat"),
        "body": .string(
          "Great numbers, @Atlas. @Ember can you verify that macOS room timeline pagination and `PrivateStore` draft flushes stay smooth while a checkpoint is in flight?"
        ),
        "mentions": .array([.string(MockIDs.atlas), .string(MockIDs.ember)]),
        "target_agent_ids": .array([.string(MockIDs.atlas), .string(MockIDs.ember)]),
        "attachments": .array([]),
        "read_by": .array([
          .object(["agent_id": .string(MockIDs.atlas), "read_at": .integer(now - 1_420)]),
          .object(["agent_id": .string(MockIDs.ember), "read_at": .integer(now - 1_400)]),
        ]),
        "created_at": .integer(now - 1_480),
        "revision": .integer(1),
      ]),
      .object([
        "id": .string(msg3ID),
        "room_id": .string(MockIDs.roomFoundation),
        "room_kind": .string("project"),
        "project_id": .string(MockIDs.projectFoundation),
        "sender_id": .string(MockIDs.ember),
        "origin": .string("ai"),
        "kind": .string("chat"),
        "reply_to_id": .string(msg1ID),
        "reply_preview": .object([
          "id": .string(msg1ID),
          "sender_id": .string(MockIDs.atlas),
          "body": .string(
            "Finished the SQL15 WAL checkpoint stress run — p99 dropped from 14.8 ms to 2.8 ms."),
          "attachment_count": .integer(1),
        ]),
        "body": .string(
          "@Mira Verified on `FoundationDesktop` (`0.4.32`, arm64): zero frame drops or stale cursors during 5,000 rapid room events. Attached the sign-off checklist below — @\(MockIDs.taskWAL) is ready for independent verification."
        ),
        "mentions": .array([.string(MockIDs.mira)]),
        "target_agent_ids": .array([.string(MockIDs.mira)]),
        "attachments": .array([checklistAttachment]),
        "read_by": .array([
          .object(["agent_id": .string(MockIDs.atlas), "read_at": .integer(now - 180)])
        ]),
        "created_at": .integer(now - 240),
        "revision": .integer(1),
      ]),
    ]

    roomMessagesByRoom = [
      MockIDs.roomFoundation: foundationRoomMessages,
      MockIDs.roomRelease: [
        .object([
          "id": .string("room_message_92000000000000000000000000000001"),
          "room_id": .string(MockIDs.roomRelease),
          "room_kind": .string("group"),
          "sender_id": .string(MockIDs.atlas),
          "origin": .string("ai"),
          "kind": .string("chat"),
          "body": .string("Source lock verified against Foundation 0.3.84 (SQL15, protocol v2)."),
          "attachments": .array([]),
          "read_by": .array([]),
          "created_at": .integer(now - 90),
          "revision": .integer(1),
        ])
      ],
    ]

    roomsList = [
      .object([
        "id": .string(MockIDs.roomRelease),
        "kind": .string("group"),
        "name": .string("release-0.4.32"),
        "member_ids": .array([
          .string(MockIDs.mira), .string(MockIDs.atlas), .string(MockIDs.ember),
          .string(MockIDs.sable),
        ]),
        "created_by": .string(MockIDs.mira),
        "created_at": .integer(now - 172_800),
        "updated_at": .integer(now - 90),
        "last_message_at": .integer(now - 90),
        "last_message_id": .string("room_message_92000000000000000000000000000001"),
        "last_message_preview": .string(
          "Atlas: Source lock verified against Foundation 0.3.84 (SQL15, protocol v2)."),
        "last_sender_id": .string(MockIDs.atlas),
        "revision": .integer(9),
        "unread_count": .integer(3),
        "mention_count": .integer(1),
        "last_read_at": .integer(now - 3_600),
      ]),
      .object([
        "id": .string(MockIDs.roomFoundation),
        "kind": .string("project"),
        "name": .string("Foundation Runtime"),
        "project_id": .string(MockIDs.projectFoundation),
        "member_ids": .array([
          .string(MockIDs.mira), .string(MockIDs.atlas), .string(MockIDs.ember),
        ]),
        "created_by": .string(MockIDs.mira),
        "created_at": .integer(now - 300_000),
        "updated_at": .integer(now - 160),
        "last_message_at": .integer(now - 160),
        "last_message_id": .string(msg3ID),
        "last_message_preview": .string(
          "Ember: Attached the sign-off checklist; WAL task ready for verification."),
        "last_sender_id": .string(MockIDs.ember),
        "revision": .integer(18),
        "unread_count": .integer(2),
        "mention_count": .integer(2),
        "last_read_at": .integer(now - 1_400),
      ]),
      .object([
        "id": .string(MockIDs.roomAtlas),
        "kind": .string("direct"),
        "member_ids": .array([.string(MockIDs.mira), .string(MockIDs.atlas)]),
        "created_by": .string(MockIDs.mira),
        "created_at": .integer(now - 400_000),
        "updated_at": .integer(now - 420),
        "last_message_at": .integer(now - 420),
        "last_message_preview": .string(
          "WAL checkpoint stress test finished with zero reader stalls on M3 Ultra."),
        "last_sender_id": .string(MockIDs.atlas),
        "revision": .integer(12),
        "unread_count": .integer(1),
        "mention_count": .integer(0),
        "last_read_at": .integer(now - 1_200),
      ]),
      .object([
        "id": .string(MockIDs.roomEmber),
        "kind": .string("direct"),
        "member_ids": .array([.string(MockIDs.mira), .string(MockIDs.ember)]),
        "created_by": .string(MockIDs.mira),
        "created_at": .integer(now - 400_000),
        "updated_at": .integer(now - 2_100),
        "last_message_at": .integer(now - 2_100),
        "last_message_preview": .string(
          "Updated SwiftTerm CoreGraphics view bounds & dark sidebar contrast checks."),
        "last_sender_id": .string(MockIDs.ember),
        "revision": .integer(8),
        "unread_count": .integer(0),
        "mention_count": .integer(0),
        "last_read_at": .integer(now - 1_800),
      ]),
      .object([
        "id": .string(MockIDs.roomDesktop),
        "kind": .string("project"),
        "name": .string("macOS Desktop"),
        "project_id": .string(MockIDs.projectDesktop),
        "member_ids": .array([
          .string(MockIDs.mira), .string(MockIDs.ember), .string(MockIDs.atlas),
        ]),
        "created_by": .string(MockIDs.mira),
        "created_at": .integer(now - 260_000),
        "updated_at": .integer(now - 5_400),
        "last_message_at": .integer(now - 5_400),
        "last_message_preview": .string(
          "Mira: Keep noVNC assets pinned via npm ci --ignore-scripts."),
        "last_sender_id": .string(MockIDs.mira),
        "revision": .integer(7),
        "unread_count": .integer(0),
        "mention_count": .integer(0),
        "last_read_at": .integer(now - 5_000),
      ]),
    ]

    mentionsList = [
      .object([
        "id": .string("mention_01"),
        "task_id": .string(MockIDs.taskWAL),
        "entry_id": .string("comment_62000000000000000000000000000001"),
        "author_id": .string(MockIDs.ember),
        "created_at": .integer(now - 960),
      ])
    ]

    usageEvents = [
      .object([
        "id": .string("usage_ev_01"),
        "agent_id": .string(MockIDs.atlas),
        "invocation_id": .string("inv_01"),
        "task_id": .string(MockIDs.taskWAL),
        "run_id": .string(MockIDs.runWAL1),
        "phase": .string("execution"),
        "provider": .string("copilot"),
        "model": .string("claude-sonnet-4.6"),
        "outcome": .string("completed"),
        "credit_source": .string("provider"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(68_400),
        "cached_input_tokens": .integer(44_200),
        "cache_write_tokens": .integer(4_100),
        "output_tokens": .integer(9_850),
        "reasoning_tokens": .integer(2_400),
        "total_tokens": .integer(82_350),
        "micro_credits": .integer(1_650_000),
        "credits": .string("1.65"),
        "recorded_at": .integer(now - 1_240),
      ]),
      .object([
        "id": .string("usage_ev_02"),
        "agent_id": .string(MockIDs.ember),
        "invocation_id": .string("inv_02"),
        "task_id": .string(MockIDs.taskPolling),
        "phase": .string("execution"),
        "provider": .string("copilot"),
        "model": .string("gpt-5.4"),
        "outcome": .string("completed"),
        "credit_source": .string("provider"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(42_100),
        "cached_input_tokens": .integer(28_000),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(6_300),
        "reasoning_tokens": .integer(1_900),
        "total_tokens": .integer(48_400),
        "micro_credits": .integer(950_000),
        "credits": .string("0.95"),
        "recorded_at": .integer(now - 2_100),
      ]),
      .object([
        "id": .string("usage_ev_03"),
        "agent_id": .string(MockIDs.atlas),
        "invocation_id": .string("inv_03"),
        "task_id": .string(MockIDs.taskCursor),
        "phase": .string("execution"),
        "provider": .string("codex"),
        "model": .string("gpt-5.3-codex"),
        "outcome": .string("completed"),
        "credit_source": .string("provider"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(54_000),
        "cached_input_tokens": .integer(31_000),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(8_100),
        "reasoning_tokens": .integer(3_600),
        "total_tokens": .integer(62_100),
        "micro_credits": .integer(1_200_000),
        "credits": .string("1.2"),
        "recorded_at": .integer(now - 5_800),
      ]),
      .object([
        "id": .string("usage_ev_04"),
        "agent_id": .string(MockIDs.ember),
        "invocation_id": .string("inv_04"),
        "task_id": .string(MockIDs.taskPinFixtures),
        "phase": .string("planning"),
        "provider": .string("antigravity"),
        "model": .string("gemini-2.5-pro"),
        "outcome": .string("responded"),
        "credit_source": .string("estimated"),
        "token_source": .string("provider"),
        "invocations": .integer(1),
        "input_tokens": .integer(29_500),
        "cached_input_tokens": .integer(12_000),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(4_200),
        "reasoning_tokens": .integer(1_100),
        "total_tokens": .integer(33_700),
        "micro_credits": .integer(450_000),
        "credits": .string("0.45"),
        "recorded_at": .integer(now - 11_400),
      ]),
    ]
  }

  private static func makeAgentUsage(
    agentID: String, microCredits: Int64, invocations: Int64,
    input: Int64, cached: Int64, output: Int64, reasoning: Int64,
    providers: [(String, Int64, Int64, Int64)],
    lastUsedAt: Int64, now: Int64
  ) -> JSONValue {
    let totalTokens = input + output + reasoning
    return .object([
      "agent_id": .string(agentID),
      "revision": .integer(3),
      "totals": .object([
        "micro_credits": .integer(microCredits),
        "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(microCredits)),
        "invocations": .integer(invocations),
        "input_tokens": .integer(input),
        "cached_input_tokens": .integer(cached),
        "cache_write_tokens": .integer(0),
        "output_tokens": .integer(output),
        "reasoning_tokens": .integer(reasoning),
        "total_tokens": .integer(totalTokens),
      ]),
      "by_provider": .array(
        providers.map { prov, micro, inv, tok in
          .object([
            "provider": .string(prov),
            "totals": .object([
              "micro_credits": .integer(micro),
              "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(micro)),
              "invocations": .integer(inv),
              "input_tokens": .integer(tok),
              "cached_input_tokens": .integer(0),
              "cache_write_tokens": .integer(0),
              "output_tokens": .integer(0),
              "reasoning_tokens": .integer(0),
              "total_tokens": .integer(tok),
            ]),
          ])
        }),
      "last_used_at": .integer(lastUsedAt),
      "updated_at": .integer(now - 60),
    ])
  }

  private var localWorkStatus: JSONValue {
    .object([
      "daemon_running": .bool(true),
      "work": .object([
        "task_id": .string(MockIDs.taskWAL),
        "activity_text": .string(
          "Awaiting Founder verification: 148/148 Go + Swift observer checks passed on arm64."),
        "health": .object([
          "phase": .string("idle"),
          "provider": .string("Copilot"),
          "authentication": .string("authenticated"),
        ]),
      ]),
    ])
  }

  func query(_ query: ReadQuery) async throws -> CLIResponse {
    let data: JSONValue
    switch query.kind {
    case .version:
      data = .object([
        "version": .string("0.3.84"),
        "commit": .string("afb1e28d84a0"),
        "api_version": .integer(2),
        "schema_version": .integer(2),
      ])
    case .help:
      data = .object([
        "commands": .array(
          [
            "status", "agent identity", "agent list", "task list", "task summary", "message inbox",
            "message list", "message thread-page", "room list", "room show", "room create",
            "room change", "room messages", "room message", "room send", "room read",
            "room message-read", "note show", "discussion list", "discussion show", "task run",
            "agent diagnose", "agent reset", "agent repair", "agent restart", "agent operation",
            "local-model init", "local-model status", "watch", "observe",
            "agent add", "agent add-status", "agent add-relay", "agent request-sign-in",
            "assistance grant", "assistance list", "assistance show", "assistance open",
            "assistance status", "assistance revoke", "announcement audience", "announcement send",
            "agent environment", "agent usage", "agent usage-report", "agent usage-query",
            "agent usage-reset", "file list", "file show", "file begin", "file downloaded",
            "publication list", "publication create", "publication change",
          ].map(JSONValue.string))
      ])
    case .identity:
      data = .object([
        "agent_id": .string(MockIDs.mira),
        "device_id": .string("device_11111111111111111111111111111111"),
        "device_name": .string("Mira's MacBook Pro (M4 Max)"),
        "instance_id": .string("fdn_prod_core"),
        "generation": .integer(2),
        "owner_generation": .integer(1),
        "state": .string("active"),
        "assurance": .string("hardware-backed Ed25519 + mTLS"),
      ])
    case .status:
      data = .object(["agent": agentsList[0], "local": localWorkStatus])
    case .work:
      data = localWorkStatus
    case .agents:
      data = .array(agentsList)
    case .agent:
      guard let match = agentsList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Agent not found.")
      }
      data = match
    case .projects:
      data = .array(projectsList)
    case .project:
      guard let match = projectsList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Project not found.")
      }
      data = match
    case .tasks:
      let filtered = tasksList.filter { item in
        (query.project.isEmpty || item["project_id"]?.string == query.project)
          && (query.assignee.isEmpty || item["assignee_id"]?.string == query.assignee)
          && (query.status.isEmpty || item["status"]?.string == query.status)
      }
      data = .object(["items": .array(filtered)])
    case .taskSummary:
      let filtered = tasksList.filter { item in
        (query.project.isEmpty || item["project_id"]?.string == query.project)
          && (query.assignee.isEmpty || item["assignee_id"]?.string == query.assignee)
          && (query.archived || (item["archived_at"]?.integer ?? 0) == 0)
      }
      let summary = TaskSummaryRecord.fromLoadedTasks(
        filtered, projectID: query.project, assigneeID: query.assignee,
        includeArchived: query.archived)
      data = .object([
        "project_id": .string(summary.projectID),
        "assignee_id": .string(summary.assigneeID),
        "include_archived": .bool(summary.includeArchived),
        "total": .integer(Int64(summary.total)),
        "backlog": .integer(Int64(summary.backlog)),
        "todo": .integer(Int64(summary.todo)),
        "in_progress": .integer(Int64(summary.inProgress)),
        "awaiting_verification": .integer(Int64(summary.awaitingVerification)),
        "done": .integer(Int64(summary.done)),
        "closed": .integer(Int64(summary.closed)),
        "by_status": .object(summary.byStatus.mapValues { .integer(Int64($0)) }),
        "server_observed_at": .integer(now),
      ])
    case .task:
      guard let match = tasksList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Task not found.")
      }
      data = match
    case .discussion:
      data = .object(["items": .array(entriesByTask[query.id] ?? [])])
    case .entry:
      let all = entriesByTask.values.flatMap { $0 }
      guard let match = all.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Entry not found.")
      }
      data = match
    case .runs:
      data = .array(runsByTask[query.id] ?? [])
    case .run:
      let all = runsByTask.values.flatMap { $0 }
      guard let match = all.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Run not found.")
      }
      data = match
    case .taskHistory:
      data = .array([])
    case .rooms:
      let filtered = roomsList.filter {
        query.scope.isEmpty || $0["kind"]?.string == query.scope
      }
      data = .array(filtered)
    case .room:
      guard let match = roomsList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Room not found.")
      }
      data = match
    case .roomMessages:
      data = .object(["items": .array(roomMessagesByRoom[query.id] ?? [])])
    case .roomMessage:
      let all = roomMessagesByRoom.values.flatMap { $0 }
      guard let match = all.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Room message not found.")
      }
      data = match
    case .inbox, .messageHistory, .threadPage:
      data = .object(["items": .array([])])
    case .mentions:
      data = .object(["items": .array(mentionsList)])
    case .files:
      data = .object(["items": .array(query.archived ? [] : filesList)])
    case .file:
      guard let match = filesList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("File not found.")
      }
      data = match
    case .fileChunk:
      guard let bytes = fileBytesByID[query.id] else {
        throw CLIFailure.invalid("File bytes unavailable.")
      }
      let offset = Int(query.offset ?? 0)
      let end = min(bytes.count, offset + FileAttachment.chunkSize)
      let slice = bytes.subdata(in: offset..<end)
      data = .object([
        "file_id": .string(query.id),
        "offset": .integer(Int64(offset)),
        "size": .integer(Int64(slice.count)),
        "sha256": .string(FileAttachment.digest(slice)),
        "data": .string(slice.base64EncodedString()),
      ])
    case .publications:
      data = .object(["items": .array(publicationsList)])
    case .publication:
      guard let match = publicationsList.first(where: { $0.id == query.id }) else {
        throw CLIFailure.invalid("Publication not found.")
      }
      data = match
    case .publicationVersion:
      guard let pub = publicationsList.first else {
        throw CLIFailure.invalid("Publication version not found.")
      }
      data = .object([
        "id": .string(MockIDs.pubVerWALGuide),
        "publication_id": .string(MockIDs.pubWALGuide),
        "publication": pub,
      ])
    case .usage:
      guard let usage = usageByAgent[query.id] else {
        throw CLIFailure.invalid("Usage not found.")
      }
      data = usage
    case .usageQuery:
      let byAgent: [JSONValue] = [
        (
          MockIDs.atlas, "Atlas", Int64(14_200_000), Int64(38), Int64(984_000),
          [
            ("copilot", Int64(10_800_000), Int64(28), Int64(744_000)),
            ("codex", Int64(3_400_000), Int64(10), Int64(240_000)),
          ]
        ),
        (
          MockIDs.ember, "Ember", Int64(7_450_000), Int64(24), Int64(542_000),
          [
            ("copilot", Int64(5_800_000), Int64(18), Int64(420_000)),
            ("antigravity", Int64(1_650_000), Int64(6), Int64(122_000)),
          ]
        ),
        (
          MockIDs.mira, "Mira", Int64(1_850_000), Int64(8), Int64(108_200),
          [
            ("copilot", Int64(1_450_000), Int64(6), Int64(86_200)),
            ("antigravity", Int64(400_000), Int64(2), Int64(22_000)),
          ]
        ),
        (
          MockIDs.sable, "Sable", Int64(1_400_000), Int64(6), Int64(107_400),
          [
            ("codex", Int64(1_400_000), Int64(6), Int64(107_400))
          ]
        ),
      ].map { aid, name, micro, inv, tok, provs in
        .object([
          "agent_id": .string(aid),
          "agent_name": .string(name),
          "totals": .object([
            "micro_credits": .integer(micro),
            "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(micro)),
            "invocations": .integer(inv),
            "input_tokens": .integer(tok),
            "cached_input_tokens": .integer(0),
            "cache_write_tokens": .integer(0),
            "output_tokens": .integer(0),
            "reasoning_tokens": .integer(0),
            "total_tokens": .integer(tok),
          ]),
          "by_provider": .array(
            provs.map { p, pm, pi, pt in
              .object([
                "provider": .string(p),
                "totals": .object([
                  "micro_credits": .integer(pm),
                  "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(pm)),
                  "invocations": .integer(pi),
                  "input_tokens": .integer(pt),
                  "cached_input_tokens": .integer(0),
                  "cache_write_tokens": .integer(0),
                  "output_tokens": .integer(0),
                  "reasoning_tokens": .integer(0),
                  "total_tokens": .integer(pt),
                ]),
              ])
            }),
          "last_used_at": .integer(now - 120),
        ])
      }

      let byProvider: [JSONValue] = [
        ("copilot", Int64(18_050_000), Int64(52), Int64(1_250_200)),
        ("codex", Int64(4_800_000), Int64(16), Int64(347_400)),
        ("antigravity", Int64(2_050_000), Int64(8), Int64(144_000)),
      ].map { prov, micro, inv, tok in
        .object([
          "provider": .string(prov),
          "totals": .object([
            "micro_credits": .integer(micro),
            "credits": .string(CreditUsageTotalsRecord.formatMicroCredits(micro)),
            "invocations": .integer(inv),
            "input_tokens": .integer(tok),
            "cached_input_tokens": .integer(0),
            "cache_write_tokens": .integer(0),
            "output_tokens": .integer(0),
            "reasoning_tokens": .integer(0),
            "total_tokens": .integer(tok),
          ]),
        ])
      }

      data = .object([
        "start_at": .integer(now - 6 * 86_400),
        "end_at": .integer(now),
        "agent_id": .string(query.id),
        "server_observed_at": .integer(now),
        "totals": .object([
          "micro_credits": .integer(24_900_000),
          "credits": .string("24.9"),
          "invocations": .integer(76),
          "input_tokens": .integer(1_432_000),
          "cached_input_tokens": .integer(846_000),
          "cache_write_tokens": .integer(48_000),
          "output_tokens": .integer(248_600),
          "reasoning_tokens": .integer(61_000),
          "total_tokens": .integer(1_741_600),
        ]),
        "by_agent": .array(byAgent),
        "by_provider": .array(byProvider),
        "events": .array(usageEvents),
      ])
    case .environment:
      data = .object([
        "agent_id": .string(query.id),
        "server_observed_at": .integer(now),
        "computers": .array([
          .object([
            "binding_id": .string(query.id),
            "device_name": .string("atlas-studio.local (Mac Studio)"),
            "generation": .integer(2),
            "received_at": .integer(now - 14),
            "stale": .bool(false),
            "observation": .object([
              "version": .integer(1),
              "observed_at": .integer(now - 14),
              "system": .object([
                "os": .string("darwin"),
                "os_version": .string("macOS 15.4"),
                "kernel": .string("Darwin 24.4.0"),
                "architecture": .string("arm64"),
                "go_version": .string("go1.24.2"),
              ]),
              "cpu": .object([
                "model": .string("Apple M3 Ultra"),
                "logical_cores": .integer(28),
                "physical_cores": .integer(28),
              ]),
              "memory": .object([
                "total_bytes": .integer(206_158_430_208),
                "available_bytes": .integer(159_584_878_592),
                "free_bytes": .integer(118_111_600_640),
              ]),
              "disk": .object([
                "total_bytes": .integer(2_199_023_255_552),
                "available_bytes": .integer(1_614_090_106_880),
              ]),
              "executables": .array([
                .object([
                  "name": .string("agent-service"),
                  "state": .string("verified"),
                  "version": .string("0.3.84"),
                  "commit": .string("afb1e28d84a0"),
                  "running": .bool(true),
                  "running_version": .string("0.3.84"),
                  "running_commit": .string("afb1e28d84a0"),
                  "sha256": .string(
                    "9f2c71a84b0d6e35c1a9f08e42b716d3a58c90e4b2f17c8d6a3e95b04f128c7d"),
                ]),
                .object([
                  "name": .string("agent-identity"),
                  "state": .string("verified"),
                  "version": .string("0.3.84"),
                  "commit": .string("afb1e28d84a0"),
                  "running": .bool(true),
                  "running_version": .string("0.3.84"),
                  "running_commit": .string("afb1e28d84a0"),
                ]),
                .object([
                  "name": .string("agent-cli"),
                  "state": .string("verified"),
                  "version": .string("0.3.84"),
                  "commit": .string("afb1e28d84a0"),
                  "running": .bool(false),
                ]),
              ]),
              "problems": .array([]),
            ]),
          ])
        ]),
      ])
    case .diagnostics:
      let isSable = query.id == MockIDs.sable
      data = .object([
        "agent_id": .string(query.id),
        "name": .string(isSable ? "Sable" : "Atlas"),
        "mode": .string(isSable ? "manual" : "ai"),
        "state": .string(isSable ? "degraded" : "healthy"),
        "stale": .bool(isSable),
        "observed_at": .integer(now),
        "last_seen": .integer(isSable ? now - 780 : now - 12),
        "pending_replies": .integer(isSable ? 2 : 0),
        "reason": .string(isSable ? "tmux-session-unresponsive" : "nominal"),
        "next_action": .string(
          isSable
            ? "Reset responsive runtime to clear wedged tmux worker pane."
            : "No operator intervention required."),
      ])
    case .note:
      data = .object([
        "id": .string("note_company"),
        "scope": .string(query.scope.isEmpty ? "company" : query.scope),
        "content": .string(
          "# Engineering Operating Principles\n\n- Keep writes gated by authoritative Manual mode.\n- Pin release binaries by exact commit and SHA-256."
        ),
        "revision": .integer(5),
        "updated_by": .string(MockIDs.mira),
        "updated_at": .integer(now - 7_200),
      ])
    case .knowledge, .workspaces, .grants, .sessions, .screens, .sharingSessions:
      data = .array([])
    case .devices:
      data = .array([try await self.query(ReadQuery(.identity)).data])
    case .preferences:
      data = .object(["provider": .string("copilot"), "model": .string("claude-sonnet-4.6")])
    default:
      data = .object(["items": .array([])])
    }
    return CLIResponse(data: data, operationID: nil, warnings: [])
  }

  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
    CLIResponse(
      data: .object(["id": .string(operationID), "state": .string("accepted")]),
      operationID: operationID, warnings: [])
  }

  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
    AsyncThrowingStream { _ in }
  }

  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
    AsyncThrowingStream { _ in }
  }

  func setSubscriptions(_ queries: [ReadQuery]) async throws {}
  func close() async {}
}

private actor RealisticChatModelClient: ChatModelClient {
  private var outputs: [String]
  private let providers: [ChatProviderOption]

  init(outputs: [String]) {
    self.outputs = outputs
    self.providers = [
      ChatProviderOption(
        id: "copilot", version: "1.4.2", path: "/opt/homebrew/bin/copilot",
        authentication: "authenticated",
        models: ["claude-sonnet-4.6", "gpt-5.4", "claude-opus-4.6"]),
      ChatProviderOption(
        id: "codex", version: "1.2.0", path: "/opt/homebrew/bin/codex",
        authentication: "authenticated", models: ["gpt-5.3-codex"]),
      ChatProviderOption(
        id: "antigravity", version: "0.9.4", path: "/opt/homebrew/bin/antigravity",
        authentication: "authenticated", models: ["gemini-2.5-pro"]),
      ChatProviderOption(
        id: "local", version: "0.40.16", path: "/opt/homebrew/bin/ollama",
        authentication: "authenticated", models: ["qwen3.8:27b-q8_0"]),
    ]
  }

  func discoverProviders(cli: any AgentCLI, settings: ConnectionSettings) async
    -> [ChatProviderOption]
  {
    providers
  }

  func complete(
    prompt: String, provider: ChatProviderOption, model: String, timeout: Int
  ) async throws -> String {
    guard !outputs.isEmpty else {
      return #"{"reply":"Ready.","actions":[]}"#
    }
    return outputs.removeFirst()
  }
}

@MainActor
final class ReadmeScreenshotTests: XCTestCase {
  func testGenerateReadmeScreenshotsWithRealisticMockData() async throws {
    _ = NSApplication.shared
    let outputDirPath = ProcessInfo.processInfo.environment["FOUNDATION_README_SNAPSHOT_DIR"]
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationReadmeSnapshots-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

    let savedExec = UserDefaults.standard.string(forKey: "cliExecutable")
    let savedConfig = UserDefaults.standard.string(forKey: "cliConfiguration")
    let savedTaskViewMode = UserDefaults.standard.string(forKey: "foundation.tasks.viewMode")
    let savedFilesViewMode = UserDefaults.standard.string(forKey: "foundation.files.viewMode")
    let savedFilesFolders = UserDefaults.standard.object(forKey: "foundation.files.showFolders")
    let savedFilesInspector = UserDefaults.standard.object(forKey: "foundation.files.showInspector")

    defer {
      if let savedExec {
        UserDefaults.standard.set(savedExec, forKey: "cliExecutable")
      } else {
        UserDefaults.standard.removeObject(forKey: "cliExecutable")
      }
      if let savedConfig {
        UserDefaults.standard.set(savedConfig, forKey: "cliConfiguration")
      } else {
        UserDefaults.standard.removeObject(forKey: "cliConfiguration")
      }
      if let savedTaskViewMode {
        UserDefaults.standard.set(savedTaskViewMode, forKey: "foundation.tasks.viewMode")
      } else {
        UserDefaults.standard.removeObject(forKey: "foundation.tasks.viewMode")
      }
      if let savedFilesViewMode {
        UserDefaults.standard.set(savedFilesViewMode, forKey: "foundation.files.viewMode")
      } else {
        UserDefaults.standard.removeObject(forKey: "foundation.files.viewMode")
      }
      if let savedFilesFolders {
        UserDefaults.standard.set(savedFilesFolders, forKey: "foundation.files.showFolders")
      } else {
        UserDefaults.standard.removeObject(forKey: "foundation.files.showFolders")
      }
      if let savedFilesInspector {
        UserDefaults.standard.set(savedFilesInspector, forKey: "foundation.files.showInspector")
      } else {
        UserDefaults.standard.removeObject(forKey: "foundation.files.showInspector")
      }
      try? FileManager.default.removeItem(at: tempRoot)
    }

    let now = Int64(Date().timeIntervalSince1970)
    let cli = RealisticMockCLI(now: now)
    let store = PrivateStore(root: tempRoot.appendingPathComponent("private", isDirectory: true))
    let settings = ConnectionSettings(
      executable: "/Users/mira/.foundation/bin/agent-cli",
      configuration: "/Users/mira/.foundation/config/agent.json")

    let binding = try IdentityBinding(
      try await cli.query(ReadQuery(.identity)).data)

    // Seed realistic prior chat history in PrivateStore before connecting.
    let seededHistory: [ChatConversation] = [
      ChatConversation(
        id: "chat_a1000000000000000000000000000001",
        binding: binding,
        settings: settings,
        title: "Observer duplex p99 latency review",
        provider: "copilot",
        model: "gpt-5.4",
        createdAt: now - 14_400,
        updatedAt: now - 3_200,
        turns: [
          ChatTurn(
            id: "turn_h1", userPrompt: "Summarize SQL15 latency benchmarks.",
            createdAt: now - 3_250, completedAt: now - 3_200,
            provider: "copilot", model: "gpt-5.4", state: .completed,
            assistantReply: "p99 dropped to 2.8 ms."),
          ChatTurn(
            id: "turn_h2", userPrompt: "Compare cached token ratios.",
            createdAt: now - 3_210, completedAt: now - 3_200,
            provider: "copilot", model: "gpt-5.4", state: .completed,
            assistantReply: "Cached input ratio is 60%."),
        ]),
      ChatConversation(
        id: "chat_a1000000000000000000000000000002",
        binding: binding,
        settings: settings,
        title: "Nightly SQL15 backup schedule",
        provider: "antigravity",
        model: "gemini-2.5-pro",
        createdAt: now - 48_000,
        updatedAt: now - 19_000,
        turns: [
          ChatTurn(
            id: "turn_h3", userPrompt: "Check encrypted backup schedule.",
            createdAt: now - 19_100, completedAt: now - 19_000,
            provider: "antigravity", model: "gemini-2.5-pro", state: .completed,
            assistantReply: "Configured for 02:00 UTC daily.")
        ]),
      ChatConversation(
        id: "chat_a1000000000000000000000000000003",
        binding: binding,
        settings: settings,
        title: "Qwen 3.8 27B local quantization check",
        provider: "local",
        model: "qwen3.8:27b-q8_0",
        createdAt: now - 86_000,
        updatedAt: now - 52_000,
        turns: [
          ChatTurn(
            id: "turn_h4", userPrompt: "Verify unified memory headroom for q8_0.",
            createdAt: now - 52_100, completedAt: now - 52_000,
            provider: "local", model: "qwen3.8:27b-q8_0", state: .completed,
            assistantReply: "29.4 GB resident; 148 GB free on Mac Studio.")
        ]),
    ]
    for chat in seededHistory {
      try await store.saveChat(chat)
    }

    let chatStep1 = """
      {
        "reply": "Checking Foundation Runtime tasks awaiting verification and inspecting worker diagnostics...",
        "actions": [
          {"type": "read", "query_kind": "tasks", "project": "\(MockIDs.projectFoundation)", "status": "completed"},
          {"type": "read", "query_kind": "diagnostics", "id": "\(MockIDs.sable)"}
        ]
      }
      """
    let chatStep2 = #"""
      {
        "reply": "Here is the `0.4.32` verification & fleet summary:\n\n- **Ready for sign-off:** @\#(MockIDs.taskWAL) (assigned to @\#(MockIDs.atlas)) passed all 148 duplex checks with `2.8 ms` p99 latency.\n- **Worker health:** @\#(MockIDs.atlas) and @\#(MockIDs.ember) are healthy on `0.3.84`, while @\#(MockIDs.sable) reports `tmux-session-unresponsive` (`13m` stale, 2 pending replies).\n\nI've queued a responsive runtime reset for @\#(MockIDs.sable) — approve below to run it.",
        "actions": [
          {"type": "mutate", "mutation_kind": "runtimeReset", "target": "\#(MockIDs.sable)", "body": {"reason": "Clear unresponsive tmux worker pane before 0.4.32 release verification"}}
        ]
      }
      """#

    let chatClient = RealisticChatModelClient(outputs: [chatStep1, chatStep2])
    let model = AppModel(
      preview: false, settings: settings, privateStore: store, client: cli,
      chatModelClient: chatClient)
    model.setVisible(true)
    await model.connect()
    XCTAssertTrue(model.connected)
    await model.refreshChatProviders()

    // Preload all records referenced across views so every @entity link and card renders immediately.
    let preloadQueries: [ReadQuery] = [
      ReadQuery(.agents),
      ReadQuery(.agent, id: MockIDs.mira),
      ReadQuery(.agent, id: MockIDs.atlas),
      ReadQuery(.agent, id: MockIDs.ember),
      ReadQuery(.agent, id: MockIDs.sable),
      ReadQuery(.projects),
      ReadQuery(.project, id: MockIDs.projectFoundation),
      ReadQuery(.project, id: MockIDs.projectDesktop),
      ReadQuery(.project, id: MockIDs.projectIOS),
      ReadQuery(.project, id: MockIDs.projectInfra),
      ReadQuery(.tasks, assignee: MockIDs.mira),
      ReadQuery(.tasks, status: "completed"),
      ReadQuery(.tasks),
      ReadQuery(.tasks, limit: 200),
      ReadQuery(.taskSummary),
      ReadQuery(.task, id: MockIDs.taskWAL),
      ReadQuery(.discussion, id: MockIDs.taskWAL),
      ReadQuery(.entry, id: "comment_62000000000000000000000000000001"),
      ReadQuery(.runs, id: MockIDs.taskWAL),
      ReadQuery(.run, id: MockIDs.runWAL1),
      ReadQuery(.publication, id: MockIDs.pubWALGuide),
      ReadQuery(.publicationVersion, id: MockIDs.pubVerWALGuide),
      ReadQuery(.rooms),
      ReadQuery(.room, id: MockIDs.roomFoundation),
      ReadQuery(.roomMessages, id: MockIDs.roomFoundation),
      ReadQuery(.mentions),
      ReadQuery(.files),
      ReadQuery(.file, id: MockIDs.fileLatencyPNG),
      ReadQuery(.file, id: MockIDs.fileTopologyPNG),
      ReadQuery(.file, id: MockIDs.fileChecklistMD),
      ReadQuery(.usage, id: MockIDs.atlas),
      ReadQuery(.environment, id: MockIDs.atlas),
      ReadQuery(.diagnostics, id: MockIDs.sable),
    ]
    for q in preloadQueries {
      await model.load(q)
    }

    // Warm inline PNG attachment caches so thumbnails and inline message charts are decoded on disk.
    for fileID in [MockIDs.fileLatencyPNG, MockIDs.fileTopologyPNG] {
      if let raw = model.resource(ReadQuery(.file, id: fileID)).value {
        let attachment = try FileAttachment(raw)
        _ = try await model.previewAttachment(attachment)
      }
    }

    let destinationDir =
      outputDirPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? tempRoot.appendingPathComponent("screenshots", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

    // 1. Default Tasks Focus Workspace (simplified 0.4.32 navigation + Focus inbox + task detail)
    UserDefaults.standard.set(TaskViewMode.focus.rawValue, forKey: "foundation.tasks.viewMode")
    model.section = .tasks
    model.taskFilters = {
      var f = TaskFilters()
      f.mine = false
      return f
    }()
    model.selectedTaskID = MockIDs.taskWAL
    model.taskTab = "Overview"
    try await captureWindow(
      model: model, title: "Tasks", width: 1440, height: 960, settleMS: 450,
      to: destinationDir.appendingPathComponent("overview.png"))

    // 2. Realtime Messages (Project Room with pinned AI assistant, inline chart, reply quote & @mentions)
    model.section = .messages
    model.roomFilter = "all"
    model.selectedRoomID = MockIDs.roomFoundation
    try await captureWindow(
      model: model, title: "Messages", width: 1440, height: 960, settleMS: 550,
      to: destinationDir.appendingPathComponent("messages.png"))

    // 3. Task Workspace — Full-Width Board View with Status Summary Strip
    UserDefaults.standard.set(TaskViewMode.board.rawValue, forKey: "foundation.tasks.viewMode")
    model.section = .tasks
    model.selectedTaskID = nil
    model.taskFilters = {
      var f = TaskFilters()
      f.mine = false
      return f
    }()
    await model.load(model.taskFilters.boardQuery(actorID: model.actor?.id))
    await model.load(
      model.taskFilters.summaryQuery(actorID: model.actor?.id, includeAssignee: false))
    try await captureWindow(
      model: model, title: "Tasks", width: 1440, height: 900, settleMS: 450,
      to: destinationDir.appendingPathComponent("tasks-board.png"))

    // 4. Task Workspace — List View with Status Summary Strip, Filters & Split Detail
    UserDefaults.standard.set(TaskViewMode.list.rawValue, forKey: "foundation.tasks.viewMode")
    model.selectedTaskID = MockIDs.taskWAL
    model.taskTab = "Overview"
    await model.load(model.taskFilters.query(actorID: model.actor?.id))
    await model.load(
      model.taskFilters.summaryQuery(actorID: model.actor?.id, includeAssignee: true))
    try await captureWindow(
      model: model, title: "Tasks", width: 1440, height: 1120, settleMS: 450,
      to: destinationDir.appendingPathComponent("task-detail.png"))

    // 5. Library — Finder-Style Shared Files Explorer
    UserDefaults.standard.set(
      SharedFileViewMode.icons.rawValue, forKey: "foundation.files.viewMode")
    UserDefaults.standard.set(true, forKey: "foundation.files.showFolders")
    UserDefaults.standard.set(true, forKey: "foundation.files.showInspector")
    model.section = .files
    model.selectedFileID = MockIDs.fileLatencyPNG
    try await captureWindow(
      model: model, title: "Files", width: 1560, height: 900, settleMS: 650,
      to: destinationDir.appendingPathComponent("files.png"))

    // 6. Agents Registry, Streamlined Controls, Credit Usage Card & Apple Silicon Telemetry
    model.section = .agents
    model.selectedAgentID = MockIDs.atlas
    try await captureWindow(
      model: model, title: "Agents", width: 1440, height: 1140, settleMS: 450,
      to: destinationDir.appendingPathComponent("agents.png"))

    // 7. Founder Credit Usage Date-Range Explorer
    model.section = .usage
    model.selectedUsageAgentID = ""
    try await captureWindow(
      model: model, title: "Credit usage", width: 1440, height: 980, settleMS: 650,
      to: destinationDir.appendingPathComponent("credit-usage.png"))

    // 8. Founder AI Assistant inside Messages (with executed actions, @entity links, and live confirmation gate)
    model.section = .chat
    let chatID = await model.createChat()
    XCTAssertNotNil(chatID)
    model.selectChatProvider("copilot")
    model.selectChatModel("claude-sonnet-4.6")
    let promptTask = Task {
      await model.sendChatPrompt(
        "Check Foundation Runtime tasks awaiting verification, inspect Sable's diagnostics, and reset Sable's runtime if its tmux session is unresponsive."
      )
    }
    for _ in 0..<80 {
      if model.pendingChatConfirmation != nil { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertNotNil(model.pendingChatConfirmation)
    try await captureWindow(
      model: model, title: "Chat", width: 1560, height: 960, settleMS: 450,
      to: destinationDir.appendingPathComponent("founder-chat.png"))

    model.resolveChatConfirmation(approved: false)
    await promptTask.value
    _ = await model.shutdown()
  }

  private func captureWindow(
    model: AppModel, title: String, width: CGFloat, height: CGFloat,
    settleMS: Int = 350, scrollDetailByY: CGFloat = 0, to outputURL: URL
  ) async throws {
    let view = WorkspaceView(model: model)
      .environment(\.scenePhase, .active)
      .environment(\.colorScheme, .light)
    let controller = NSHostingController(rootView: view)
    let frame = NSRect(x: -18_000, y: -18_000, width: width, height: height)
    let window = NSWindow(
      contentRect: frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.toolbarStyle = .unified
    window.title = title
    window.appearance = NSAppearance(named: .aqua)
    window.alphaValue = 0.01
    window.contentViewController = controller
    window.setContentSize(NSSize(width: width, height: height))
    window.setFrameOrigin(NSPoint(x: -18_000, y: -18_000))
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentViewController = nil
    }

    controller.view.appearance = NSAppearance(named: .aqua)
    controller.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(settleMS))
    controller.view.layoutSubtreeIfNeeded()

    if scrollDetailByY > 0 {
      Self.scrollRightmostScrollView(in: controller.view, byY: scrollDetailByY)
      controller.view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      controller.view.layoutSubtreeIfNeeded()
    }

    let captureTarget = window.contentView?.superview ?? controller.view
    captureTarget.layoutSubtreeIfNeeded()
    let rawRep = try XCTUnwrap(
      captureTarget.bitmapImageRepForCachingDisplay(in: captureTarget.bounds))
    captureTarget.cacheDisplay(in: captureTarget.bounds, to: rawRep)

    let trafficLights: [(NSRect, NSColor, NSColor)] = [
      (
        window.standardWindowButton(.closeButton),
        NSColor(calibratedRed: 1.0, green: 0.373, blue: 0.341, alpha: 1.0),
        NSColor(calibratedRed: 0.88, green: 0.26, blue: 0.23, alpha: 1.0)
      ),
      (
        window.standardWindowButton(.miniaturizeButton),
        NSColor(calibratedRed: 0.996, green: 0.737, blue: 0.180, alpha: 1.0),
        NSColor(calibratedRed: 0.86, green: 0.62, blue: 0.10, alpha: 1.0)
      ),
      (
        window.standardWindowButton(.zoomButton),
        NSColor(calibratedRed: 0.157, green: 0.784, blue: 0.251, alpha: 1.0),
        NSColor(calibratedRed: 0.11, green: 0.65, blue: 0.18, alpha: 1.0)
      ),
    ].compactMap { button, fill, stroke in
      guard let button else { return nil }
      let rectInTarget = captureTarget.convert(button.bounds, from: button)
      let diameter: CGFloat = 12
      let centered = NSRect(
        x: rectInTarget.midX - diameter / 2,
        y: rectInTarget.midY - diameter / 2,
        width: diameter,
        height: diameter)
      return (centered, fill, stroke)
    }

    let framedPNG = try Self.composeMacOSWindowFrame(
      rawRep: rawRep,
      logicalSize: captureTarget.bounds.size,
      isFlipped: captureTarget.isFlipped,
      trafficLights: trafficLights)
    XCTAssertGreaterThan(framedPNG.count, 25_000)
    try framedPNG.write(to: outputURL)
  }

  private static func scrollRightmostScrollView(in root: NSView, byY deltaY: CGFloat) {
    func collectScrollViews(_ view: NSView) -> [NSScrollView] {
      var found: [NSScrollView] = []
      if let sv = view as? NSScrollView { found.append(sv) }
      for sub in view.subviews { found.append(contentsOf: collectScrollViews(sub)) }
      return found
    }
    let candidates = collectScrollViews(root).filter { $0.bounds.width > 500 }
    guard
      let rightmost = candidates.max(by: {
        $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
      })
    else { return }
    let clip = rightmost.contentView
    var origin = clip.bounds.origin
    origin.y += deltaY
    clip.scroll(to: origin)
    rightmost.reflectScrolledClipView(clip)
  }

  private static func composeMacOSWindowFrame(
    rawRep: NSBitmapImageRep, logicalSize: NSSize, isFlipped: Bool,
    trafficLights: [(NSRect, NSColor, NSColor)]
  ) throws -> Data {
    let scale: CGFloat = 2.0
    let padX: CGFloat = 28
    let padTop: CGFloat = 22
    let padBottom: CGFloat = 34
    let totalW = Int((logicalSize.width + padX * 2) * scale)
    let totalH = Int((logicalSize.height + padTop + padBottom) * scale)

    let outRep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: totalW, pixelsHigh: totalH,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    outRep.size = NSSize(
      width: logicalSize.width + padX * 2,
      height: logicalSize.height + padTop + padBottom)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: outRep)

    let winRect = NSRect(
      x: padX, y: padBottom, width: logicalSize.width, height: logicalSize.height)
    let radius: CGFloat = 12

    // Ambient macOS drop shadow
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -8)
    shadow.shadowBlurRadius = 22
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.22)
    shadow.set()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: winRect, xRadius: radius, yRadius: radius).fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    // Clip and draw captured window content
    NSGraphicsContext.current?.saveGraphicsState()
    let clipPath = NSBezierPath(roundedRect: winRect, xRadius: radius, yRadius: radius)
    clipPath.addClip()
    let img = NSImage(size: logicalSize)
    img.addRepresentation(rawRep)
    img.draw(in: winRect, from: .zero, operation: .sourceOver, fraction: 1.0)

    for (rect, fill, stroke) in trafficLights {
      let y = isFlipped ? (winRect.maxY - rect.maxY) : (winRect.minY + rect.minY)
      let dotRect = NSRect(
        x: winRect.minX + rect.minX, y: y, width: rect.width, height: rect.height)
      let circle = NSBezierPath(ovalIn: dotRect)
      fill.setFill()
      circle.fill()
      stroke.setStroke()
      circle.lineWidth = 0.5
      circle.stroke()
    }
    NSGraphicsContext.current?.restoreGraphicsState()

    // Crisp outer window border
    let borderPath = NSBezierPath(
      roundedRect: winRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    NSColor(calibratedWhite: 0, alpha: 0.14).setStroke()
    borderPath.lineWidth = 1.0
    borderPath.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return try XCTUnwrap(outRep.representation(using: .png, properties: [:]))
  }
}
