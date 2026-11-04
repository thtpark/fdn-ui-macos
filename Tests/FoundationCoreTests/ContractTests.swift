import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class ContractTests: XCTestCase {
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
    XCTAssertEqual(readMaximum, 2)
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
    XCTAssertTrue(
      calls.allSatisfy { !$0.input.isEmpty && $0.arguments.contains("--non-interactive") })
  }
}
