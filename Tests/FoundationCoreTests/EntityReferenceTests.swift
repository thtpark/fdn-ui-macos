import Foundation
import XCTest

@testable import FoundationCore

final class EntityReferenceTests: XCTestCase {
  private let suffix = String(repeating: "a", count: 32)

  func testEveryEntityHasAnExactRoundTrippingRouteAndReadQuery() throws {
    let queries: [(String, ReadQuery.Kind)] = [
      ("agent", .agent), ("project", .project), ("task", .task), ("message", .message),
      ("comment", .entry), ("worklog", .entry), ("entry", .entry), ("run", .run),
      ("session", .session), ("assistance", .grant), ("device", .devices), ("file", .file),
      ("publication", .publication), ("publication_version", .publicationVersion),
      ("responsibility", .responsibility),
    ]
    for (prefix, kind) in queries {
      let reference = try XCTUnwrap(EntityReference(id: "\(prefix)_\(suffix)"))
      XCTAssertEqual(EntityReference(url: reference.url), reference)
      XCTAssertEqual(reference.query.kind, kind)
      if kind != .devices { XCTAssertEqual(reference.query.id, reference.id) }
    }
    for (id, scope, target) in [
      ("note_company", "company", ""),
      ("note_project_adhoc", "project", "project_adhoc"),
      ("note_project_foundation", "project", "project_foundation"),
      ("note_project_\(suffix)", "project", "project_\(suffix)"),
      ("note_agent_\(suffix)", "agent", "agent_\(suffix)"),
    ] {
      let reference = try XCTUnwrap(EntityReference(id: id))
      XCTAssertEqual(reference.query, ReadQuery(.note, id: target, scope: scope))
      XCTAssertEqual(EntityReference(url: reference.url), reference)
    }
    let foundationProjectRef = try XCTUnwrap(EntityReference(id: "project_foundation"))
    XCTAssertEqual(foundationProjectRef.query, ReadQuery(.project, id: "project_foundation"))
    XCTAssertEqual(EntityReference(url: foundationProjectRef.url), foundationProjectRef)
    XCTAssertEqual(
      try ReadQuery(.run, id: "run_\(suffix)").arguments(), ["task", "run", "run_\(suffix)"])
    XCTAssertEqual(
      try ReadQuery(.responsibility, id: "responsibility_\(suffix)").arguments(),
      ["responsibility", "show", "responsibility_\(suffix)"])
  }

  func testStandingResponsibilityReferencesParseRawIDsProseMentionsAndURLsAndIgnoreMalformed()
    throws
  {
    let id = "responsibility_\(suffix)"
    let reference = try XCTUnwrap(EntityReference(id: id))
    XCTAssertEqual(reference.kind, .responsibility)
    XCTAssertEqual(reference.kind.title, "Responsibility")
    XCTAssertEqual(reference.query, ReadQuery(.responsibility, id: id))
    XCTAssertEqual(reference.url.absoluteString, "foundation://entity/\(id)")
    XCTAssertEqual(
      EntityReference(url: try XCTUnwrap(URL(string: "FOUNDATION://entity/\(id)"))), reference)

    let text =
      "Check @\(id), brace @{\(id)}, raw \(id), and [schedule](\(reference.url.absoluteString))."
    XCTAssertEqual(try EntityReference.references(in: text), [reference])
    let blocks = try AttachmentMarkdown.blocks(
      text, referenceLabel: { $0 == reference ? "Review field tests" : $0.id })
    XCTAssertEqual(
      String(blocks[0].content.characters),
      "Check Review field tests, brace Review field tests, raw Review field tests, and Review field tests."
    )
    XCTAssertEqual(
      blocks[0].content.runs.compactMap(\.link),
      [reference.url, reference.url, reference.url, reference.url])

    let literal = """
      `@\(id)` [@\(id)](https://example.org)

      ```text
      @\(id)
      ```

      owner@\(id).org https://example.org/\(id) /\(id) @\(id)x @\(id)_extra @responsibility_short @responsibilities_\(suffix)
      """
    XCTAssertTrue(try EntityReference.references(in: literal).isEmpty)

    for invalidID in [
      "responsibility_short", "responsibility_\(suffix)1", "responsibility_\(suffix.uppercased())",
      "responsibilities_\(suffix)", "@\(id)", "responsibility_company",
    ] {
      XCTAssertNil(EntityReference(id: invalidID), invalidID)
    }
    for invalidURL in [
      "foundation://entity/responsibility_short",
      "foundation://entity/\(id)/report",
      "foundation://entity/\(id)?owner=agent_\(suffix)",
      "foundation://entity/\(id)#edit",
      "foundation://entity/%72esponsibility_\(suffix)",
      "https://entity/\(id)",
    ] {
      XCTAssertNil(EntityReference(url: try XCTUnwrap(URL(string: invalidURL))), invalidURL)
    }

    let validRecord: JSONValue = .object([
      "id": .string(id),
      "project_id": .string(PreviewIDs.project),
      "owner_id": .string(PreviewIDs.atlas),
      "title": .string("Review field tests"),
      "instructions": .string("Flag field tests needing review."),
      "trigger": .string("project"),
      "interval_minutes": .integer(30),
      "paused": .bool(false),
      "revision": .integer(1),
    ])
    XCTAssertEqual(reference.record(in: validRecord), validRecord)
    XCTAssertEqual(try reference.title(for: validRecord), "Review field tests")
    XCTAssertNil(
      reference.record(in: .object(["id": .string(id), "title": .string("Incomplete")])))
    XCTAssertNil(
      reference.record(
        in: .object([
          "id": .string("responsibility_" + String(repeating: "b", count: 32)),
          "project_id": .string(PreviewIDs.project),
          "owner_id": .string(PreviewIDs.atlas),
          "title": .string("Other"),
          "instructions": .string("Other"),
          "trigger": .string("schedule"),
          "interval_minutes": .integer(30),
          "paused": .bool(false),
          "revision": .integer(1),
        ])))
  }

  func testReferencesUseNamesAndPreserveFormattingPunctuationAndUnicode() throws {
    let message = try XCTUnwrap(EntityReference(id: "message_\(suffix)"))
    let task = try XCTUnwrap(EntityReference(id: "task_\(suffix)"))
    let text =
      "Review **@\(message.id)**, then @{Atlas Lee}: (@{\(task.id)}). Legacy \(message.id)."
    let atlas = try XCTUnwrap(EntityReference(id: "agent_\(suffix)"))
    let blocks = try AttachmentMarkdown.blocks(
      text, agentNamed: { $0 == "Atlas Lee" ? atlas : nil },
      referenceLabel: {
        $0 == message ? "Release notes" : $0 == task ? "Ship the app" : "Atlas Lee"
      })
    XCTAssertEqual(
      String(blocks[0].content.characters),
      "Review Release notes, then Atlas Lee: (Ship the app). Legacy Release notes.")
    XCTAssertTrue(
      blocks[0].content.runs.contains {
        $0.link == message.url && $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
      })
    XCTAssertEqual(
      try EntityReference.references(in: text, agentNamed: { $0 == "Atlas Lee" ? atlas : nil }),
      [message, atlas, task])
    let unicode = try EntityReference.linked(
      AttributedString("\u{1F680} Caf\u{00E9} @\(message.id)!")
    ) { _ in
      "R\u{00E9}sum\u{00E9}"
    }
    XCTAssertEqual(String(unicode.characters), "\u{1F680} Caf\u{00E9} R\u{00E9}sum\u{00E9}!")
    XCTAssertTrue(unicode.runs.contains { $0.link == message.url })
  }

  func testCodeExistingExternalLinksEmailsPathsAndMalformedIDsStayLiteral() throws {
    let id = "message_\(suffix)"
    let text = """
      `@\(id)` [@\(id)](https://example.org)

      ```text
      @\(id)
      ```

      person@\(id).org https://example.org/\(id) /\(id) @\(id)x @\(id)_extra
      """
    let blocks = try AttachmentMarkdown.blocks(text, referenceLabel: { _ in "Wrong replacement" })
    XCTAssertFalse(blocks.contains { String($0.content.characters).contains("Wrong replacement") })
    XCTAssertTrue(try EntityReference.references(in: text).isEmpty)
    for id in [
      "task_short", "task_\(suffix)1", "task_\(suffix.uppercased())", "unknown_\(suffix)", "@\(id)",
      "task_\(suffix)\n", " task_\(suffix)",
    ] {
      XCTAssertNil(EntityReference(id: id), id)
    }
    let ambiguous = try EntityReference.references(
      in: "@{Ambiguous name}", agentNamed: { _ in nil })
    XCTAssertTrue(ambiguous.isEmpty)
  }

  func testInternalURLsRejectExtraAuthorityPathsQueriesAndEncodedTargets() throws {
    let id = "message_\(suffix)"
    for address in [
      "https://entity/\(id)", "foundation://other/\(id)", "foundation://entity/\(id)/extra",
      "foundation://entity/\(id)?actor=other", "foundation://entity/\(id)#extra",
      "foundation://user@entity/\(id)", "foundation://entity:123/\(id)",
      "foundation://entity/%6dessage_\(suffix)", "foundation://entity/../\(id)",
      "foundation://entity//\(id)", "foundation://entity/task_short",
    ] {
      XCTAssertNil(EntityReference(url: try XCTUnwrap(URL(string: address))), address)
    }
    let reference = try XCTUnwrap(EntityReference(id: id))
    let blocks = try AttachmentMarkdown.blocks(
      "[**old** identifier](\(reference.url.absoluteString)) [unsafe](foundation://entity/task_short)",
      referenceLabel: { _ in "The actual message title" })
    XCTAssertEqual(String(blocks[0].content.characters), "The actual message title unsafe")
    XCTAssertEqual(blocks[0].content.runs.compactMap(\.link), [reference.url])
    XCTAssertEqual(
      try EntityReference.references(in: "[Message](\(reference.url.absoluteString))"), [reference])
  }

  func testMessageCommentRunAndVersionLabelsComeFromTheActualRecord() throws {
    for prefix in ["message", "comment", "worklog"] {
      let reference = try XCTUnwrap(EntityReference(id: "\(prefix)_\(suffix)"))
      XCTAssertEqual(
        try reference.title(for: .object(["body": .string("# **Deployment review**\n\nDetails.")])),
        "Deployment review")
    }
    let run = try XCTUnwrap(EntityReference(id: "run_\(suffix)"))
    XCTAssertEqual(
      try run.title(for: .object(["kind": .string("verification"), "attempt": .integer(2)])),
      "Verification run 2")
    XCTAssertEqual(
      try run.title(for: .object(["summary": .string("Verified all acceptance checks.")])),
      "Verified all acceptance checks.")
    let version = try XCTUnwrap(EntityReference(id: "publication_version_\(suffix)"))
    XCTAssertEqual(
      try version.title(
        for: .object(["publication": .object(["title": .string("Release diary")])])),
      "Release diary")
    let device = try XCTUnwrap(EntityReference(id: "device_\(suffix)"))
    let record: JSONValue = .object([
      "device_id": .string(device.id), "device_name": .string("Founder phone"),
    ])
    XCTAssertEqual(device.record(in: .array([record])), record)
    XCTAssertEqual(try device.title(for: record), "Founder phone")
  }

  func testRunAndEntryResponsesCannotRouteToAnUnrelatedRecord() throws {
    let query = ReadQuery(.run, id: "run_\(suffix)")
    let record: JSONValue = .object([
      "id": .string(query.id), "task_id": .string(PreviewIDs.task),
      "agent_id": .string(PreviewIDs.mira), "state": .string("completed"),
      "attempt": .integer(1), "evidence": .array([]),
    ])
    XCTAssertNoThrow(try query.validate(record))
    XCTAssertThrowsError(try ReadQuery(.run, id: "run_other").validate(record))
    XCTAssertThrowsError(
      try ReadQuery(.run, id: query.id).validate(.object(["id": .string(query.id)])))
    XCTAssertThrowsError(
      try ReadQuery(.entry, id: "comment_\(suffix)").validate(
        .object([
          "id": .string("comment_other"), "kind": .string("comment"),
          "body": .string("Wrong record"),
        ])))
  }

  func testPublicationVersionValidatesExactSnapshotAndNeverMatchesCurrentMutableHead() throws {
    let pubID = "publication_11111111111111111111111111111111"
    let v1ID = "publication_version_11111111111111111111111111111111"
    let v2ID = "publication_version_22222222222222222222222222222222"

    let v1Publication: JSONValue = .object([
      "id": .string(pubID),
      "version_id": .string(v1ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Release Checklist v1"),
      "body": .string("APPROVED_V1_CHECKLIST"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(1),
    ])
    let v2Publication: JSONValue = .object([
      "id": .string(pubID),
      "version_id": .string(v2ID),
      "kind": .string("skill"),
      "scope": .string("project"),
      "target_id": .string(PreviewIDs.project),
      "title": .string("Unapproved Draft v2"),
      "body": .string("UNAPPROVED_V2_DRAFT"),
      "attachments": .array([]),
      "created_by": .string(PreviewIDs.atlas),
      "revision": .integer(2),
    ])
    let validV1Wrapper: JSONValue = .object([
      "id": .string(v1ID),
      "publication_id": .string(pubID),
      "publication": v1Publication,
    ])
    let substitutedV2Wrapper: JSONValue = .object([
      "id": .string(v1ID),
      "publication_id": .string(pubID),
      "publication": v2Publication,
    ])
    let wrongVersionWrapper: JSONValue = .object([
      "id": .string(v2ID),
      "publication_id": .string(pubID),
      "publication": v2Publication,
    ])

    let v1Ref = try XCTUnwrap(EntityReference(id: v1ID))
    XCTAssertEqual(v1Ref.kind, .publicationVersion)
    XCTAssertEqual(v1Ref.query, ReadQuery(.publicationVersion, id: v1ID))
    XCTAssertEqual(v1Ref.record(in: validV1Wrapper), validV1Wrapper)
    XCTAssertNil(v1Ref.record(in: v2Publication))
    XCTAssertNil(v1Ref.record(in: substitutedV2Wrapper))
    XCTAssertNil(v1Ref.record(in: wrongVersionWrapper))
    XCTAssertNil(v1Ref.record(in: .object(["id": .string(v1ID), "body": .string("bare object")])))

    XCTAssertNoThrow(try ReadQuery(.publicationVersion, id: v1ID).validate(validV1Wrapper))
    XCTAssertThrowsError(
      try ReadQuery(.publicationVersion, id: v1ID).validate(substitutedV2Wrapper))
    XCTAssertThrowsError(try ReadQuery(.publicationVersion, id: v1ID).validate(wrongVersionWrapper))
    XCTAssertThrowsError(try ReadQuery(.publicationVersion, id: v1ID).validate(v2Publication))
    XCTAssertNoThrow(try ReadQuery(.publication, id: pubID).validate(v2Publication))
    XCTAssertThrowsError(
      try ReadQuery(.publication, id: "publication_99999999999999999999999999999999").validate(
        v2Publication))
  }
}
