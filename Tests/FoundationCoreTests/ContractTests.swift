import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ContractTests: XCTestCase {
  func testRecurringResultUsesExactChildAndOnlyLinksUniqueMessageEvidence() throws {
    let parent = "task_10000000000000000000000000000001"
    let child = "task_10000000000000000000000000000002"
    let first = "message_20000000000000000000000000000001"
    let second = "message_20000000000000000000000000000002"
    let status: JSONValue = .object([
      "task_id": .string(parent),
      "last_occurrence": .object([
        "id": .string("occurrence_123"), "status": .string("generated"),
        "period_key": .string("daily:2026-12-26"), "parent_id": .string(parent),
        "child_task_id": .string(child), "generated_at": .integer(1_798_297_200),
      ]),
    ])
    XCTAssertNil(LatestTaskOccurrence(parentID: child, status: status))
    XCTAssertNil(LatestTaskOccurrence(parentID: parent, status: .object([:])))
    let occurrence = try XCTUnwrap(LatestTaskOccurrence(parentID: parent, status: status))
    XCTAssertEqual(occurrence.child.query, ReadQuery(.task, id: child))
    var task: [String: JSONValue] = [
      "id": .string(child), "parent_id": .string(parent),
      "occurrence_id": .string("occurrence_123"),
      "occurrence_period_key": .string("daily:2026-12-26"),
    ]
    XCTAssertNil(occurrence.result(from: .object(task)))
    task["result"] = .object([
      "summary": .string("Report delivered."),
      "evidence": .array([
        .string("Verified receipt: \(first)."), .string("@\(first) and @\(second)"),
        .string("See \(child), message_invalid, \(second)extra and https://example.com/\(first)"),
      ]),
    ])
    let result = try XCTUnwrap(occurrence.result(from: .object(task)))
    XCTAssertEqual(result.summary, "Report delivered.")
    XCTAssertEqual(result.messages.map(\.id), [first, second])
    XCTAssertEqual(result.messages.first?.query, ReadQuery(.message, id: first))
    for key in ["id", "parent_id", "occurrence_id", "occurrence_period_key"] {
      var unrelated = task
      unrelated[key] = .string("wrong")
      XCTAssertNil(occurrence.result(from: .object(unrelated)))
    }
  }

  func testResourceLoadingOnlyBlocksBeforeTheFirstSuccessfulValue() {
    let state = ResourceState()
    XCTAssertFalse(state.initialLoading)
    state.loading = true
    XCTAssertTrue(state.initialLoading)
    state.value = .array([])
    XCTAssertFalse(state.initialLoading, "A successfully empty result still counts as loaded.")
    XCTAssertTrue(state.loading, "The read must remain in flight without a blocking indicator.")
    state.value = .object(["id": .string("message_fixture")])
    state.failure = "Fixture refresh failure"
    XCTAssertFalse(state.initialLoading)
    XCTAssertNotNil(state.failure, "Hiding the loader must not suppress a refresh error.")
  }

  func testTaskBoardKeepsBacklogVerificationAndDoneSeparate() {
    XCTAssertEqual(TaskBoardColumn(status: "draft"), .draft)
    XCTAssertEqual(TaskBoardColumn(status: "backlogged"), .backlog)
    XCTAssertEqual(TaskBoardColumn(status: "todo"), .todo)
    XCTAssertEqual(TaskBoardColumn(status: "in-progress"), .inProgress)
    XCTAssertEqual(TaskBoardColumn(status: "paused"), .paused)
    XCTAssertEqual(TaskBoardColumn(status: "completed"), .awaitingVerification)
    XCTAssertEqual(TaskBoardColumn(status: "done"), .done)
    XCTAssertEqual(TaskBoardColumn(status: "cancelled"), .closed)
    XCTAssertEqual(TaskBoardColumn(status: "wont-do"), .wontDo)
    XCTAssertEqual(TaskBoardColumn(status: "future-state"), .other)
    XCTAssertEqual(TaskPresentation.statusLabel("completed"), "Awaiting Verification")
    XCTAssertNotEqual(TaskPresentation.statusLabel("completed"), "Done")
  }

  func testTaskTimelineCombinesSourcesWithoutLosingRepliesOrCollidingIDs() {
    let discussion: [JSONValue] = [
      .object([
        "id": .string("shared"), "kind": .string("comment"), "created_at": .integer(10),
      ]),
      .object([
        "id": .string("reply"), "kind": .string("comment"), "parent_id": .string("shared"),
        "created_at": .integer(30),
      ]),
      .object([
        "id": .string("worklog"), "kind": .string("worklog"), "created_at": .integer(20),
      ]),
    ]
    let runs: [JSONValue] = [
      .object([
        "id": .string("shared"), "started_at": .integer(5), "finished_at": .integer(40),
      ]),
      .object([
        "id": .string("active"), "started_at": .integer(35), "finished_at": .integer(0),
      ]),
    ]
    let activity = TaskPresentation.timeline(discussion: discussion, runs: runs)
    XCTAssertEqual(activity.map(\.timestamp), [40, 35, 30, 20, 10])
    XCTAssertEqual(Set(activity.map(\.id)).count, 5)
    XCTAssertEqual(activity[2].record["parent_id"]?.string, "shared")
    for (filter, count) in [(TaskActivityFilter.comments, 2), (.worklogs, 1), (.runs, 2)] {
      let filtered = TaskPresentation.timeline(discussion: discussion, runs: runs, filter: filter)
      XCTAssertEqual(filtered.count, count)
      XCTAssertTrue(filtered.allSatisfy { $0.kind == filter })
    }
    XCTAssertTrue(TaskPresentation.timeline(discussion: [], runs: []).isEmpty)
  }

  func testTaskTimelineOrderingIsStableForEqualOrMissingTimestamps() {
    let entries: [JSONValue] = ["b", "a"].map {
      .object(["id": .string($0), "kind": .string("comment")])
    }
    let activity = TaskPresentation.timeline(discussion: entries, runs: [])
    XCTAssertEqual(activity.map { $0.record.id }, ["a", "b"])
    XCTAssertEqual(activity.map(\.timestamp), [0, 0])
  }

  func testCommentEditedAtDetectsSameSecondLaterAndLegacyEditsWithoutTouchingWorklogs() {
    let base: Int64 = 1_700_000_000
    let sameSecondRev2: JSONValue = .object([
      "id": .string("comment_same_second"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base), "revision": .integer(2),
    ])
    XCTAssertEqual(TaskPresentation.commentEditedAt(sameSecondRev2), base)

    let sameSecondMissingUpdated: JSONValue = .object([
      "id": .string("comment_rev2_no_updated"), "kind": .string("comment"),
      "created_at": .integer(base), "revision": .integer(2),
    ])
    XCTAssertEqual(TaskPresentation.commentEditedAt(sameSecondMissingUpdated), base)

    let uneditedRev1: JSONValue = .object([
      "id": .string("comment_rev1"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base), "revision": .integer(1),
    ])
    XCTAssertNil(TaskPresentation.commentEditedAt(uneditedRev1))

    let uneditedRev1CrossedSecond: JSONValue = .object([
      "id": .string("comment_rev1_crossed_second"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base + 1), "revision": .integer(1),
    ])
    XCTAssertNil(TaskPresentation.commentEditedAt(uneditedRev1CrossedSecond))

    let uneditedRev1MissingCreated: JSONValue = .object([
      "id": .string("comment_rev1_no_created"), "kind": .string("comment"),
      "updated_at": .integer(base), "revision": .integer(1),
    ])
    XCTAssertNil(TaskPresentation.commentEditedAt(uneditedRev1MissingCreated))

    let laterEdit: JSONValue = .object([
      "id": .string("comment_later"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base + 300), "revision": .integer(2),
    ])
    XCTAssertEqual(TaskPresentation.commentEditedAt(laterEdit), base + 300)

    let legacyUnedited: JSONValue = .object([
      "id": .string("comment_legacy_unedited"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base),
    ])
    XCTAssertNil(TaskPresentation.commentEditedAt(legacyUnedited))

    let legacyUneditedNoUpdated: JSONValue = .object([
      "id": .string("comment_legacy_no_updated"), "kind": .string("comment"),
      "created_at": .integer(base),
    ])
    XCTAssertNil(TaskPresentation.commentEditedAt(legacyUneditedNoUpdated))

    let legacyLaterEdit: JSONValue = .object([
      "id": .string("comment_legacy_edited"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base + 120),
    ])
    XCTAssertEqual(TaskPresentation.commentEditedAt(legacyLaterEdit), base + 120)

    let legacyZeroRevisionEdit: JSONValue = .object([
      "id": .string("comment_legacy_zero_rev"), "kind": .string("comment"),
      "created_at": .integer(base), "updated_at": .integer(base + 120), "revision": .integer(0),
    ])
    XCTAssertEqual(TaskPresentation.commentEditedAt(legacyZeroRevisionEdit), base + 120)

    for worklog: JSONValue in [
      .object([
        "id": .string("worklog_rev1"), "kind": .string("worklog"),
        "created_at": .integer(base), "updated_at": .integer(base), "revision": .integer(1),
      ]),
      .object([
        "id": .string("worklog_rev2"), "kind": .string("worklog"),
        "created_at": .integer(base), "updated_at": .integer(base), "revision": .integer(2),
      ]),
      .object([
        "id": .string("worklog_later"), "kind": .string("worklog"),
        "created_at": .integer(base), "updated_at": .integer(base + 60),
      ]),
    ] {
      XCTAssertNil(TaskPresentation.commentEditedAt(worklog))
    }
  }

  func testTaskFiltersUseExplicitAssigneeAndPreserveBackendArguments() throws {
    var filters = TaskFilters()
    filters.project = "project_fixture"
    filters.status = "completed"
    filters.assignee = "agent_selected"
    filters.archived = true
    XCTAssertEqual(filters.query(actorID: "agent_me").assignee, "agent_me")
    filters.mine = false
    XCTAssertEqual(
      try filters.query(actorID: "agent_me").arguments(),
      [
        "task", "list", "--project", "project_fixture", "--assignee", "agent_selected",
        "--status", "completed", "--include-archived", "--limit", "50",
      ])
    let saved = SavedTaskFilter(name: "Review queue", filters: filters)
    let restored = try JSONDecoder().decode(
      SavedTaskFilter.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(restored, saved)
    XCTAssertEqual(restored.filters.query(actorID: "another_actor").assignee, "agent_selected")
    filters.mine = true
    let mine = try JSONDecoder().decode(TaskFilters.self, from: JSONEncoder().encode(filters))
    XCTAssertEqual(mine.query(actorID: "another_actor").assignee, "another_actor")
  }

  func testTaskSearchMatchesIssueKeysAndSortsByUpdatedTime() {
    var filters = TaskFilters()
    let tasks: [JSONValue] = [
      .object(["id": .string("task_b"), "title": .string("Old"), "updated_at": .integer(10)]),
      .object(["id": .string("task_a"), "title": .string("New"), "updated_at": .integer(20)]),
    ]
    XCTAssertEqual(filters.matching(tasks).map(\.id), ["task_a", "task_b"])
    filters.search = " TASK_B "
    XCTAssertEqual(filters.matching(tasks).map(\.id), ["task_b"])
    filters.search = "new"
    XCTAssertEqual(filters.matching(tasks).map(\.id), ["task_a"])
  }

  func testLoadedTasksSortByPriorityThenUpdateTimeAndID() {
    func task(_ id: String, _ rank: Int64, _ time: Int64) -> JSONValue {
      .object([
        "id": .string(id), "priority": .integer(rank), "updated_at": .integer(time),
        "title": .string("Review"),
      ])
    }
    let records = [
      task("lowest", 1, 30), task("b", 4, 5), task("future", 5, 90), task("c", 4, 7),
      task("normal", 2, 21), task("a", 4, 5), task("higher", 3, 9),
      JSONValue.object(["id": .string("missing")]),
    ]
    XCTAssertNil(TaskPriorityLevel(task: records[2]))
    XCTAssertNil(TaskPriorityLevel(task: records[7]))
    let order = ["c", "a", "b", "higher", "normal", "lowest", "future", "missing"]
    XCTAssertEqual(TaskPriorityLevel.sorted(records).compactMap(\.id), order)
    var filters = TaskFilters()
    filters.search = "review"
    XCTAssertEqual(filters.matching(records).compactMap(\.id), Array(order.dropLast()))
  }

  func testPriorityLabelsPreserveStoredRanksAndSavedDrafts() throws {
    let request = EditorRequest(.taskCreate)
    var draft = EditorDraft(request: request, actorID: PreviewIDs.mira)
    draft.project = PreviewIDs.project
    draft.title = "Review"
    draft.description = "Review the change"
    draft.criteria = "Record the result"
    XCTAssertEqual(draft.priority, 2)
    XCTAssertEqual(TaskPriorityLevel(rawValue: draft.priority), .p3)
    XCTAssertEqual(TaskPriorityLevel.allCases.map(\.label), ["P1", "P2", "P3", "P4"])
    for (level, rank) in zip(TaskPriorityLevel.allCases, [4, 3, 2, 1]) {
      draft.priority = level.rawValue
      let encoded = try JSONEncoder().encode(draft)
      let saved = try JSONDecoder().decode(JSONValue.self, from: encoded)
      XCTAssertEqual(saved["priority"]?.integer, Int64(rank))
      let restored = try JSONDecoder().decode(EditorDraft.self, from: encoded)
      let body = try restored.mutation(for: request).body
      XCTAssertEqual(body["priority"]?.integer, Int64(rank))
      XCTAssertEqual(TaskPriorityLevel(task: body), level)
      XCTAssertEqual(body["importance"]?.integer, 2)
    }
  }

  func testBoardDrilldownCountsMatchEveryExactStatus() {
    let statuses = TaskPresentation.statuses + ["draft", "paused", "paused", "wont-do"]
    let tasks = statuses.map { JSONValue.object(["status": .string($0)]) }
    let loaded = TaskSummaryRecord.fromLoadedTasks(tasks)
    let remote = TaskSummaryRecord(.object([
      "total": .integer(Int64(tasks.count)), "backlog": .integer(3), "in_progress": .integer(4),
      "closed": .integer(3), "todo": .integer(1), "awaiting_verification": .integer(1),
      "done": .integer(1), "by_status": .object(loaded.byStatus.mapValues { .integer(Int64($0)) }),
    ]))
    for summary in [remote, loaded] {
      for status in TaskPresentation.statuses {
        let column = TaskBoardColumn(status: status)
        XCTAssertEqual(column.primaryStatus, status)
        XCTAssertEqual(summary.count(for: column), statuses.filter { $0 == status }.count)
      }
      XCTAssertEqual(TaskBoardColumn.allCases.map { summary.count(for: $0) }.reduce(0, +), tasks.count)
    }
  }

  func testTaskSummaryQueryArgumentsAndLaneCounts() throws {
    let query = ReadQuery(
      .taskSummary, project: "project_fixture", assignee: "agent_fixture", archived: true)
    XCTAssertEqual(
      try query.arguments(),
      [
        "task", "summary", "--project", "project_fixture", "--assignee", "agent_fixture",
        "--include-archived",
      ])
    XCTAssertTrue(query.subscribable)
    let summary = TaskSummaryRecord(
      .object([
        "total": .integer(10),
        "backlog": .integer(2),
        "todo": .integer(3),
        "in_progress": .integer(1),
        "awaiting_verification": .integer(2),
        "done": .integer(1),
        "closed": .integer(1),
      ]))
    XCTAssertEqual(summary.count(for: .backlog), 2)
    XCTAssertEqual(summary.count(for: .todo), 3)
    XCTAssertEqual(summary.count(for: .inProgress), 1)
    XCTAssertEqual(summary.count(for: .awaitingVerification), 2)
    XCTAssertEqual(summary.count(for: .done), 1)
    XCTAssertEqual(summary.count(for: .closed), 1)
    XCTAssertTrue(summary.isAuthoritative)
  }

  func testEditorActionsNameTheirEffectInsteadOfUsingAGenericPublishLabel() {
    let titles: [EditorKind: String] = [
      .message: "Send", .reply: "Send", .taskCreate: "Create task", .taskEdit: "Save changes",
      .comment: "Post comment", .commentEdit: "Save changes", .worklog: "Add worklog",
      .note: "Publish", .knowledge: "Save changes", .taskApprove: "Approve specification",
      .taskVerify: "Submit decision", .messageRead: "Mark read", .mode: "Change mode",
      .publicationCreate: "Publish", .publicationEdit: "Save changes",
    ]
    for (kind, title) in titles {
      XCTAssertEqual(kind.submitTitle, title)
    }
  }

  func testEnvelopeIntegerPrecisionAndFaultExitContracts() throws {
    let precise = Data(
      #"{"ok":true,"data":{"revision":9007199254740993},"operation_id":"op","warnings":[]}"#.utf8)
    XCTAssertEqual(
      try CLIResponse.decode(precise, exitStatus: 0).data["revision"]?.integer,
      9_007_199_254_740_993)
    let explicitNull = Data(#"{"ok":true,"data":null,"warnings":[]}"#.utf8)
    XCTAssertEqual(try CLIResponse.decode(explicitNull, exitStatus: 0).data, .null)
    let warning = Data(#"{"ok":true,"data":{},"warnings":["Review this observation"]}"#.utf8)
    XCTAssertEqual(
      try CLIResponse.decode(warning, exitStatus: 0).warnings, ["Review this observation"])
    let unsigned = try JSONDecoder().decode(JSONValue.self, from: Data("18446744073709551615".utf8))
    XCTAssertEqual(unsigned.display, "18446744073709551615")
    XCTAssertEqual(String(decoding: try unsigned.encoded(), as: UTF8.self), "18446744073709551615")
    for (code, exit) in [
      ("invalid", 2), ("not-found", 3), ("permission-denied", 4), ("conflict", 5),
      ("prerequisite", 6), ("unavailable", 7), ("provider-failed", 8), ("internal", 9),
      ("cancelled", 130),
    ] {
      let body = JSONValue.object([
        "ok": .bool(false), "warnings": .array([]),
        "error": .object([
          "code": .string(code), "message": .string("Intentional fixture fault"),
          "retryable": .bool(code == "unavailable"),
        ]),
      ])
      XCTAssertThrowsError(try CLIResponse.decode(body.encoded(), exitStatus: Int32(exit))) {
        error in
        XCTAssertEqual((error as? CLIFailure)?.code, code)
      }
    }
    XCTAssertThrowsError(try CLIResponse.decode(precise, exitStatus: 7))
    for body in [
      "", "not-json", #"{"ok":true,"warnings":[]}"#, #"{"ok":false,"warnings":[]}"#,
      #"{"ok":true,"data":[]}"#,
    ] {
      XCTAssertThrowsError(try CLIResponse.decode(Data(body.utf8), exitStatus: 0))
    }
  }

  func testCommandsUseArgvAndStdinNotAShell() throws {
    let text = #"literal "$(printf not-a-command)" and 'quotes'"#
    let mutation = Mutation(
      .messageSend,
      body: .object([
        "recipient_id": .string(PreviewIDs.atlas), "body": .string(text),
        "origin": .string("human"), "kind": .string("direct"), "response_requested": .bool(false),
      ]))
    try mutation.validate()
    let invocation = try Invocation(
      settings: ConnectionSettings(
        executable: "/EXPLICIT/agent-cli", configuration: "/PRIVATE/config.json"),
      command: mutation.arguments(), input: mutation.body.encoded(), operationID: "ui_fixture",
      revision: 12)
    XCTAssertEqual(Array(invocation.arguments.suffix(4)), ["message", "send", "--input", "-"])
    XCTAssertLessThan(
      try XCTUnwrap(invocation.arguments.firstIndex(of: "--expected-rev")),
      try XCTUnwrap(invocation.arguments.firstIndex(of: "message")))
    XCTAssertFalse(invocation.arguments.contains(text))
    XCTAssertEqual(
      try JSONDecoder().decode(JSONValue.self, from: invocation.input)["body"]?.string, text)
    XCTAssertThrowsError(
      try Invocation(settings: .init(executable: "agent-cli"), command: ["status"]))
    XCTAssertThrowsError(
      try Invocation(settings: .init(executable: "/agent-cli"), command: ["status"], timeout: 301))
    XCTAssertThrowsError(
      try Invocation(
        settings: .init(executable: "/agent-cli"), command: ["status"],
        input: Data(repeating: 1, count: 1_048_577)))
  }

  func testNoteAndMessageExactByteBoundaries() throws {
    func note(_ body: String) -> Mutation {
      Mutation(
        .noteSet,
        body: .object([
          "scope": .string("company"), "content": .string(body),
          "reason": .string("Fixture boundary"),
        ]), revision: 0)
    }
    XCTAssertNoThrow(try note(String(repeating: "a", count: 65_536)).validate())
    XCTAssertNoThrow(try note("").validate())
    XCTAssertThrowsError(try note(String(repeating: "a", count: 65_537)).validate())
    XCTAssertNoThrow(try note(String(repeating: "\u{1F600}", count: 16_384)).validate())
    XCTAssertThrowsError(try note(String(repeating: "\u{1F600}", count: 16_385)).validate())
    XCTAssertThrowsError(try note("bad\0note").validate())
    XCTAssertThrowsError(
      try Mutation(
        .noteSet, body: .object(["scope": .string("company"), "reason": .string("No content")]),
        revision: 0
      ).validate())
    for (count, accepted) in [(32_768, true), (32_769, false)] {
      let mutation = Mutation(
        .messageSend,
        body: .object([
          "body": .string(String(repeating: "a", count: count)), "origin": .string("human"),
          "kind": .string("direct"),
        ]))
      if accepted {
        XCTAssertNoThrow(try mutation.validate())
      } else {
        XCTAssertThrowsError(try mutation.validate())
      }
    }
    XCTAssertNoThrow(
      try Mutation(
        .status, body: .object(["text": .string(String(repeating: "\u{1F600}", count: 160))])
      ).validate())
    XCTAssertThrowsError(
      try Mutation(
        .status, body: .object(["text": .string(String(repeating: "\u{1F600}", count: 161))])
      ).validate())
  }

  func testNoSyntheticCompletionOrInventedReadShapes() throws {
    for status in ["in-progress", "completed", "done"] {
      XCTAssertThrowsError(
        try Mutation(
          .taskChange, target: PreviewIDs.task,
          body: .object([
            "kind": .string("status"), "reason": .string("Fixture"), "status": .string(status),
          ]), revision: 1
        ).validate())
    }
    XCTAssertThrowsError(try ReadQuery(.tasks).validate(.array([])))
    XCTAssertThrowsError(try ReadQuery(.agents).validate(.object([:])))
    XCTAssertThrowsError(
      try ReadQuery(.tasks).validate(
        .object(["items": .array([.object(["id": .string("incomplete")])])])))
    XCTAssertEqual(
      try ReadQuery(.inbox, cursor: "opaque", urgent: true).arguments(),
      ["message", "inbox", "--urgent", "--limit", "50", "--cursor", "opaque"])
    XCTAssertEqual(
      try ReadQuery(.events, cursor: "opaque").arguments(),
      ["watch", "--once", "--limit", "50", "--since", "opaque"])
    XCTAssertThrowsError(try ReadQuery(.note, scope: "project").arguments())
  }

  func testPolicyRequiresManualRoleRevisionAndIndependentActor() async throws {
    let preview = PreviewCLI()
    let actor = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let basis = try await preview.query(ReadQuery(.task, id: PreviewIDs.task)).data
    let project = try await preview.query(ReadQuery(.project, id: PreviewIDs.project)).data
    let edit = Mutation(
      .taskChange, target: PreviewIDs.task,
      body: .object([
        "kind": .string("edit"), "title": .string("New title"), "reason": .string("Reviewed"),
      ]), revision: 12)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        edit, actor: actor, binding: binding, basis: basis, project: project))
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        Mutation(.taskChange, target: PreviewIDs.task, body: edit.body, revision: 11), actor: actor,
        binding: binding, basis: basis, project: project))
    let verify = Mutation(
      .taskChange, target: PreviewIDs.task,
      body: .object([
        "kind": .string("verify"), "reason": .string("Reviewed"),
        "spec_generation": .integer(7), "result_generation": .integer(2),
        "decision": .string("accept"),
      ]), revision: 12)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        verify, actor: actor, binding: binding, basis: basis, project: project))
    var ai = try XCTUnwrap(actor.raw.object)
    ai["mode"] = .string("ai")
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        edit, actor: AgentSnapshot(.object(ai)), binding: binding, basis: basis, project: project))
    let incoming = JSONValue.object([
      "recipient_id": .string(actor.id), "kind": .string("direct"),
    ])
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        Mutation(.messageRead, target: "message_fixture"), actor: AgentSnapshot(.object(ai)),
        binding: binding, basis: incoming))
    for deniedBasis in [
      JSONValue.object(["recipient_id": .string(PreviewIDs.atlas), "kind": .string("direct")]),
      JSONValue.object(["recipient_id": .string(actor.id), "kind": .string("agent-operation")]),
    ] {
      XCTAssertThrowsError(
        try HumanWritePolicy.check(
          Mutation(.messageRead, target: "message_fixture"), actor: AgentSnapshot(.object(ai)),
          binding: binding, basis: deniedBasis))
    }
    let pause = Mutation(
      .mode, target: actor.id,
      body: .object(["mode": .string("manual"), "reason": .string("Human input")]), revision: 1)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        pause, actor: AgentSnapshot(.object(ai)), binding: binding, basis: .object(ai)))
    XCTAssertFalse(Mutation(.knowledgePut).exactReplaySupported)
    XCTAssertFalse(Mutation(.preferences).exactReplaySupported)
    XCTAssertTrue(Mutation(.messageRead, target: "message_fixture").exactReplaySupported)
  }

  func testOwnAdhocStandingReadinessDoesNotGrantOtherTaskOrVerificationAuthority() async throws {
    let preview = PreviewCLI()
    let original = try AgentSnapshot(
      try await preview.query(ReadQuery(.agent, id: PreviewIDs.mira)).data)
    var raw = try XCTUnwrap(original.raw.object)
    raw["founder"] = .bool(false)
    let actor = try AgentSnapshot(.object(raw))
    let binding = try IdentityBinding(try await preview.query(ReadQuery(.identity)).data)
    let project = JSONValue.object([
      "id": .string("project_adhoc"), "name": .string("Adhoc"), "delegates": .array([]),
    ])
    var task: [String: JSONValue] = [
      "id": .string("task_adhoc_fixture"), "project_id": .string("project_adhoc"),
      "created_by": .string(actor.id), "assignee_id": .string(actor.id),
      "revision": .integer(1), "spec_generation": .integer(1),
      "policy": .object(["required_actors": .array([])]),
    ]
    let approve = Mutation(
      .taskChange, target: "task_adhoc_fixture",
      body: .object([
        "kind": .string("approve"), "reason": .string("Standing Adhoc policy"),
        "spec_generation": .integer(1),
      ]), revision: 1)
    XCTAssertNoThrow(
      try HumanWritePolicy.check(
        approve, actor: actor, binding: binding, basis: .object(task), project: project))
    task["created_by"] = .string(PreviewIDs.atlas)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        approve, actor: actor, binding: binding, basis: .object(task), project: project))
    task["created_by"] = .string(actor.id)
    task["project_id"] = .string("project_ordinary")
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        approve, actor: actor, binding: binding, basis: .object(task), project: project))
    task["project_id"] = .string("project_adhoc")
    let verify = Mutation(
      .taskChange, target: "task_adhoc_fixture",
      body: .object([
        "kind": .string("verify"), "reason": .string("Not standing readiness"),
        "spec_generation": .integer(1), "result_generation": .integer(1),
        "decision": .string("accept"),
      ]), revision: 1)
    XCTAssertThrowsError(
      try HumanWritePolicy.check(
        verify, actor: actor, binding: binding, basis: .object(task), project: project))
  }

  func testRecurrenceAndRetentionQueriesAndEditorMutations() async throws {
    XCTAssertEqual(
      try ReadQuery(.taskRecurrence, id: PreviewIDs.task).arguments(),
      ["task", "recurrence", PreviewIDs.task])
    XCTAssertEqual(
      try ReadQuery(.taskOccurrences, id: PreviewIDs.task, cursor: "c1", limit: 15).arguments(),
      ["task", "occurrences", PreviewIDs.task, "--limit", "15", "--cursor", "c1"])
    XCTAssertEqual(try ReadQuery(.retention).arguments(), ["retention", "status"])

    let preview = PreviewCLI()
    let recStatus = try await preview.query(ReadQuery(.taskRecurrence, id: PreviewIDs.task)).data
    XCTAssertNoThrow(try ReadQuery(.taskRecurrence, id: PreviewIDs.task).validate(recStatus))
    let retReport = try await preview.query(ReadQuery(.retention)).data
    XCTAssertNoThrow(try ReadQuery(.retention).validate(retReport))

    let basis: JSONValue = .object([
      "id": .string(PreviewIDs.task), "revision": .integer(4), "repetitive": .bool(true),
    ])
    var draft = EditorDraft(
      request: .init(.taskRecurrence, target: PreviewIDs.task, basis: basis),
      actorID: PreviewIDs.mira)
    draft.recurrenceCadence = "weekly"
    draft.recurrenceTimezone = "UTC"
    draft.recurrenceWeekdays = [1, 4]
    draft.recurrenceMissedPolicy = "catch-up"
    draft.recurrenceMaxCatchUp = 3
    draft.recurrenceInheritReadiness = true
    draft.reason = "Configure biweekly audit schedule"
    let recMutation = try draft.mutation(
      for: .init(.taskRecurrence, target: PreviewIDs.task, basis: basis))
    XCTAssertNoThrow(try recMutation.validate())
    XCTAssertEqual(recMutation.kind, .taskChange)
    XCTAssertEqual(recMutation.body["kind"]?.string, "recurrence")
    XCTAssertEqual(recMutation.body["recurrence"]?["max_catch_up"]?.integer, 3)

    var recReconcile = EditorDraft(
      request: .init(.taskRecurrenceReconcile, target: PreviewIDs.task, basis: basis),
      actorID: PreviewIDs.mira)
    recReconcile.reconcileEffectiveFromAt = 1_796_200_000
    recReconcile.reconcileSkipPeriodKeys = "weekly:2026-12-07, weekly:2026-12-10"
    recReconcile.reason = "Skip externally executed pre-restore periods"
    let reconcileMut = try recReconcile.mutation(
      for: .init(.taskRecurrenceReconcile, target: PreviewIDs.task, basis: basis))
    XCTAssertNoThrow(try reconcileMut.validate())
    XCTAssertEqual(reconcileMut.body["kind"]?.string, "recurrence-reconcile")
    XCTAssertEqual(reconcileMut.body["reconcile"]?["skip_period_keys"]?.array?.count, 2)
  }
}

actor RecordingRunner: ProcessRunning {
  private(set) var invocations: [Invocation] = []
  private var running = 0
  private(set) var maximum = 0
  func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
    -> ProcessOutput
  {
    invocations.append(invocation)
    running += 1
    maximum = max(maximum, running)
    defer { running -= 1 }
    try await Task.sleep(for: .milliseconds(30))
    var body: [String: JSONValue] = [
      "ok": .bool(true), "data": .object(["fixture": .bool(true)]), "warnings": .array([]),
    ]
    if let index = invocation.arguments.firstIndex(of: "--operation-id") {
      body["operation_id"] = .string(invocation.arguments[index + 1])
    }
    return ProcessOutput(stdout: try JSONValue.object(body).encoded(), exitStatus: 0)
  }
}

@MainActor
final class ClientTests: XCTestCase {
  func testReadConcurrencyAndWriterSerialization() async throws {
    let runner = RecordingRunner()
    let client = LocalCLI(settings: .init(executable: "/fixture"), runner: runner)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<12 { group.addTask { _ = try await client.query(ReadQuery(.help)) } }
      try await group.waitForAll()
    }
    let readMaximum = await runner.maximum
    XCTAssertEqual(readMaximum, 4)
    let writers = RecordingRunner()
    let writingClient = LocalCLI(settings: .init(executable: "/fixture"), runner: writers)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<5 {
        group.addTask {
          _ = try await writingClient.mutate(
            Mutation(.status, body: .object(["text": .string("fixture")])),
            operationID: "test_\(index)")
        }
      }
      try await group.waitForAll()
    }
    let writeMaximum = await writers.maximum
    XCTAssertEqual(writeMaximum, 1)
    let calls = await writers.invocations
    XCTAssertEqual(calls.count, 5)
    XCTAssertEqual(
      calls.allSatisfy { !$0.input.isEmpty && $0.arguments.contains("--non-interactive") }, true)
  }

  func testTaskCreateInFoundationRequiresSpecAndTaskEditEmitsMinimalPriorityDiff() throws {
    let createReq = EditorRequest(.taskCreate)
    var createDraft = EditorDraft(request: createReq, actorID: PreviewIDs.mira)
    createDraft.project = "project_foundation"
    createDraft.title = "Self-healing reconnect check"
    XCTAssertThrowsError(try createDraft.mutation(for: createReq))
    createDraft.description = "Reconnect cleanly on stream EOF so autonomous workers do not stall."
    XCTAssertThrowsError(try createDraft.mutation(for: createReq))
    createDraft.criteria = "Regression test reproduces EOF race and passes."
    createDraft.relatedTaskID = PreviewIDs.task
    let created = try createDraft.mutation(for: createReq)
    XCTAssertEqual(created.body["project_id"]?.string, "project_foundation")
    XCTAssertEqual(created.body["related_task_id"]?.string, PreviewIDs.task)

    let basis: JSONValue = .object([
      "id": .string(PreviewIDs.task),
      "project_id": .string("project_foundation"),
      "title": .string("Self-healing reconnect check"),
      "description": .string("Reconnect cleanly on stream EOF so autonomous workers do not stall."),
      "acceptance_criteria": .string("Regression test reproduces EOF race and passes."),
      "priority": .integer(2),
      "importance": .integer(2),
      "revision": .integer(3),
    ])
    let editReq = EditorRequest(.taskEdit, target: PreviewIDs.task, basis: basis)
    var editDraft = EditorDraft(request: editReq, actorID: PreviewIDs.mira)
    editDraft.reason = "Raise priority for immediate execution"
    XCTAssertThrowsError(try editDraft.mutation(for: editReq))
    XCTAssertEqual(TaskPriorityLevel(rawValue: editDraft.priority), .p3)
    editDraft.priority = TaskPriorityLevel.p1.rawValue
    let prioEdit = try editDraft.mutation(for: editReq)
    XCTAssertEqual(prioEdit.body["priority"]?.integer, 4)
    XCTAssertNil(prioEdit.body["title"])
    XCTAssertNil(prioEdit.body["description"])
    XCTAssertNil(prioEdit.body["acceptance_criteria"])
    XCTAssertNil(prioEdit.body["importance"])
  }
}
