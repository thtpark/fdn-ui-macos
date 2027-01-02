import Darwin
import Foundation
import XCTest

@testable import FoundationCore

@MainActor
final class FounderChatTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FounderChatCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  override func tearDown() async throws {
    #if os(macOS)
      AntigravityACPClient.shutdownWarmRunners()
    #endif
    if let directory, FileManager.default.fileExists(atPath: directory.path) {
      try FileManager.default.removeItem(at: directory)
    }
  }

  func testDirectCLIClassifierSeparatesReadsWritesProtectedUIAndForbiddenFlags() throws {
    let readCases: [[String]] = [
      ["status"],
      ["doctor"],
      ["--version"],
      ["help"],
      ["repository", "list"],
      ["repository", "list", "--project", "project_foundation"],
      ["repository", "upstream", "repo_fixture"],
      ["agent", "diagnose", PreviewIDs.atlas],
      ["watch", "--once", "--limit", "10"],
      ["guide", "show", "COMMANDS.md"],
      ["provider", "status", "--provider", "copilot"],
      ["software", "inventory"],
      ["task", "change", "--help"],
    ]
    for args in readCases {
      XCTAssertEqual(
        try DirectCLICommand.classify(arguments: args, hasInput: false), .read,
        "Expected read classification for \(args)")
    }

    let writeCases: [([String], Bool, Bool)] = [
      (["task", "create"], true, true),
      (["task", "change", PreviewIDs.task], true, true),
      (["repository", "sync", "repo_1"], true, true),
      (["repository", "upstream", "repo_1"], true, false),
      (["agent", "diagnose", PreviewIDs.atlas, "--refresh"], false, true),
      (["project", "delegate", PreviewIDs.project], true, true),
      (["device", "revoke", "device_secondary"], true, true),
      (["preferences", "set"], true, false),
      (["guide", "install"], false, false),
    ]
    for (args, hasInput, replayable) in writeCases {
      XCTAssertEqual(
        try DirectCLICommand.classify(arguments: args, hasInput: hasInput), .write,
        "Expected write classification for \(args)")
      let mutation = Mutation.cliCommand(
        arguments: args,
        input: hasInput ? .object(["reason": .string("Fixture")]) : nil,
        revision: 3)
      try mutation.validate()
      XCTAssertEqual(
        mutation.exactReplaySupported, replayable, "Replayability mismatch for \(args)")
      let expectedArgs = hasInput ? args + ["--input", "-"] : args
      XCTAssertEqual(try mutation.arguments(), expectedArgs)
    }

    for protectedArgs in [
      ["agent", "add", "--host", "192.0.2.1", "--user", "worker", "--name", "Worker"],
      ["assistance", "open", "grant_1"],
      ["share", "open", PreviewIDs.atlas, "--mode", "vnc"],
      ["provider", "login", "--provider", "copilot"],
    ] {
      guard case .protectedUI = try DirectCLICommand.classify(arguments: protectedArgs) else {
        XCTFail("Expected protectedUI for \(protectedArgs)")
        continue
      }
    }

    for unsupportedArgs in [
      ["observe"],
      ["watch"],
      ["provider", "exec", "--provider", "copilot", "--", "--version"],
      ["repository", "remote"],
      ["improvement", "policy"],
      ["improvement", "create"],
    ] {
      guard case .unsupported = try DirectCLICommand.classify(arguments: unsupportedArgs) else {
        XCTFail("Expected unsupported for \(unsupportedArgs)")
        continue
      }
    }

    for invalidArgs in [
      [],
      ["--config", "/tmp/other.json", "status"],
      ["--operation-id", "forged", "task", "create"],
      ["task", "create", "--input", "/etc/passwd"],
      ["status\0bad"],
    ] {
      XCTAssertThrowsError(try DirectCLICommand.classify(arguments: invalidArgs))
    }
  }

  func testProjectGuidanceUsesAvailableReadersWithoutAssumingSourceControl() throws {
    let actor = try AgentSnapshot(
      .object([
        "id": .string(PreviewIDs.mira), "name": .string("Founder"),
        "founder": .bool(true), "active": .bool(true), "mode": .string("manual"),
        "revision": .integer(1),
      ]))
    let binding = try IdentityBinding(
      .object([
        "instance_id": .string("inst_1"), "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("dev_1"), "generation": .integer(1),
      ]))
    let conversation = ChatConversation(
      binding: binding, settings: .init(executable: "/bin/cli", configuration: "/cfg/a.json"),
      provider: "local", model: "preview")
    for supported in [true, false] {
      let prompt = try FounderChatPrompt.build(
        actor: actor, uiSnapshot: .object([:]),
        availableCommands: supported ? ["responsibility set"] : ["status"],
        conversation: conversation, currentPrompt: "Check capacity", stepObservations: [])
      XCTAssertEqual(prompt.contains("distinct reader names"), supported)
      XCTAssertTrue(prompt.contains("project's instructions"))
      for term in ["github", "git ", "gh pr", "pull request"] {
        XCTAssertFalse(prompt.lowercased().contains(term), term)
      }
    }
  }

  func testStepEnvelopeUnwrapsCodeFencesAndRejectsEmptyOrMalformedJSON() throws {
    let fenced = """
      ```json
      {
        "reply": "Checked @\(PreviewIDs.task).",
        "actions": [
          {"type": "read", "query_kind": "tasks"}
        ]
      }
      ```
      """
    let parsed = try ChatStepEnvelope.parse(fenced)
    XCTAssertEqual(parsed.actions.count, 1)
    XCTAssertEqual(parsed.actions.first?.queryKind, "tasks")
    XCTAssertTrue(parsed.reply.contains(PreviewIDs.task))

    let plain = try ChatStepEnvelope.parse("Plain conversational answer with no actions.")
    XCTAssertTrue(plain.actions.isEmpty)
    XCTAssertEqual(plain.reply, "Plain conversational answer with no actions.")

    let prosePlusFence = """
      Let me inspect Agent2 diagnostics first:
      ```json
      {"reply": "", "actions": [{"type": "read", "query_kind": "agents"}], "done": false}
      ```
      """
    let parsedProseFence = try ChatStepEnvelope.parse(prosePlusFence)
    XCTAssertEqual(parsedProseFence.actions.count, 1)
    XCTAssertEqual(parsedProseFence.done, false)
    XCTAssertEqual(parsedProseFence.reply, "Let me inspect Agent2 diagnostics first:")

    let prosePlusInline =
      #"Checking tasks now: {"reply": "Reading tasks...", "actions": [{"type": "read", "query_kind": "tasks"}], "done": false}"#
    let parsedInline = try ChatStepEnvelope.parse(prosePlusInline)
    XCTAssertEqual(parsedInline.actions.count, 1)
    XCTAssertEqual(parsedInline.done, false)

    XCTAssertThrowsError(try ChatStepEnvelope.parse("   "))
    XCTAssertThrowsError(try ChatStepEnvelope.parse(#"{"reply": "", "actions": []}"#))
    XCTAssertThrowsError(try ChatStepEnvelope.parse(#"{"reply": "unterminated"#))
    XCTAssertThrowsError(
      try ChatStepEnvelope.parse(
        #"Let me check: {"reply": "truncated", "actions": [{"type": "read""#)
    )
  }

  func testChatPersistenceIsOwnerOnlyAndIsolatedByIdentityAndSettings() async throws {
    let store = PrivateStore(root: directory.appendingPathComponent("store"))
    let bindingA = try IdentityBinding(
      .object([
        "instance_id": .string("inst_1"), "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("dev_a"), "generation": .integer(1),
      ]))
    let bindingB = try IdentityBinding(
      .object([
        "instance_id": .string("inst_1"), "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("dev_a"), "generation": .integer(2),
      ]))
    let settingsA = ConnectionSettings(executable: "/bin/cli-a", configuration: "/cfg/a.json")
    let settingsB = ConnectionSettings(executable: "/bin/cli-b", configuration: "/cfg/b.json")

    var chatA = ChatConversation(
      binding: bindingA, settings: settingsA, title: "First chat", provider: "copilot",
      model: "model-1", createdAt: 100, updatedAt: 200)
    chatA.turns.append(
      ChatTurn(
        userPrompt: "Inspect tasks", createdAt: 150, completedAt: 200, provider: "copilot",
        model: "model-1", state: .completed, assistantReply: "Found 3 tasks."))
    try await store.saveChat(chatA)

    let chatFile = directory.appendingPathComponent("store/chat_\(chatA.id).json")
    var info = stat()
    XCTAssertEqual(lstat(chatFile.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)

    let loadedA = try await store.chats(binding: bindingA, settings: settingsA)
    XCTAssertEqual(loadedA.map(\.id), [chatA.id])
    XCTAssertEqual(loadedA.first?.turns.first?.assistantReply, "Found 3 tasks.")

    let otherGeneration = try await store.chats(binding: bindingB, settings: settingsA)
    let otherSettings = try await store.chats(binding: bindingA, settings: settingsB)
    XCTAssertTrue(otherGeneration.isEmpty)
    XCTAssertTrue(otherSettings.isEmpty)

    do {
      try await store.deleteChat(id: chatA.id, binding: bindingB, settings: settingsA)
      XCTFail("Cross-generation chat deletion should fail.")
    } catch {
      XCTAssertEqual((error as? CLIFailure)?.code, "permission-denied")
    }
    try await store.deleteChat(id: chatA.id, binding: bindingA, settings: settingsA)
    let afterDelete = try await store.chats(binding: bindingA, settings: settingsA)
    XCTAssertTrue(afterDelete.isEmpty)
  }

  func testChatRedactorStripsProtectedKeysAndBoundsPayloads() {
    let raw: JSONValue = .object([
      "safe": .string("visible"),
      "token": .string("secret-token"),
      "nested": .object([
        "Password": .string("top-secret"),
        "bootstrap_url": .string("http://127.0.0.1:9999/bootstrap?key=secret"),
        "title": .string("Keep me"),
      ]),
    ])
    let sanitized = ChatRedactor.sanitize(raw)
    XCTAssertEqual(sanitized["safe"]?.string, "visible")
    XCTAssertEqual(sanitized["token"]?.string, "[REDACTED]")
    XCTAssertEqual(sanitized["nested"]?["Password"]?.string, "[REDACTED]")
    XCTAssertEqual(sanitized["nested"]?["bootstrap_url"]?.string, "[REDACTED]")
    XCTAssertEqual(sanitized["nested"]?["title"]?.string, "Keep me")
  }

  #if os(macOS)
    func testCodexNativeChatUsesSelectedProfileWithoutInheritedAPIKeys() {
      let home = FileManager.default.homeDirectoryForCurrentUser
      let base = [
        "CODEX_HOME": "/fixture/profile", "OPENAI_API_KEY": "fixture-value",
        "CODEX_API_KEY": "fixture-value",
      ]
      let env = AntigravityACPClient.providerSubprocessEnvironment(home: home, base: base)
      XCTAssertEqual(env["CODEX_HOME"], "/fixture/profile")
      XCTAssertNil(env["OPENAI_API_KEY"])
      XCTAssertNil(env["CODEX_API_KEY"])
      let isolated = AntigravityACPClient.providerSubprocessEnvironment(home: directory, base: base)
      XCTAssertNil(isolated["CODEX_HOME"])
      XCTAssertFalse(isolated.values.contains("fixture-value"))
    }

    func testCopilotCodexAndAntigravityNativeModelAdaptersWithFixtureBinaries() async throws {
      let fakeHome = directory.appendingPathComponent("home", isDirectory: true)
      try FileManager.default.createDirectory(
        at: fakeHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let client = NativeChatModelClient(homeDirectory: fakeHome)

      let copilotBin = directory.appendingPathComponent("fixture-copilot")
      let copilotScript = """
        #!/usr/bin/env python3
        import json, os, sys
        args = sys.argv[1:]
        assert "--output-format" in args and "json" in args
        assert "--available-tools=" in args
        assert "--no-ask-user" in args and "--no-auto-update" in args
        assert "--disable-builtin-mcps" in args
        assert os.environ.get("HOME") == \(String(reflecting: fakeHome.standardizedFileURL.path))
        assert not any(k.startswith("ANTIGRAVITY_") for k in os.environ)
        prompt = sys.stdin.read()
        assert "FDN_TEST_PROMPT" in prompt
        assert "FDN_TEST_PROMPT" not in " ".join(args)
        print(json.dumps({"type": "assistant.message", "agentId": "subagent", "data": {"content": "ignored"}}))
        print(json.dumps({"type": "assistant.message", "data": {"apiCallId": "c1", "chunkIndex": 0, "chunkCount": 2, "content": "reasoning"}}))
        print(json.dumps({"type": "assistant.message", "data": {"apiCallId": "c1", "chunkIndex": 1, "chunkCount": 2, "phase": "final_answer", "content": "{\\"reply\\":\\"Copilot fixture ok\\",\\"actions\\":[]}"}}))
        print(json.dumps({"type": "result", "exitCode": 0}))
        """
      try Data(copilotScript.utf8).write(to: copilotBin)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: copilotBin.path)

      let copilotReply = try await client.complete(
        prompt: "FDN_TEST_PROMPT",
        provider: ChatProviderOption(
          id: "copilot", version: "1.0.0", path: copilotBin.path,
          authentication: "authenticated", models: ["gpt-fixture"]),
        model: "gpt-fixture", timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(copilotReply).reply, "Copilot fixture ok")

      let codexBin = directory.appendingPathComponent("fixture-codex")
      let codexScript = """
        #!/usr/bin/env python3
        import json, os, pathlib, sys
        args = sys.argv[1:]
        assert "--sandbox" in args and "read-only" in args
        assert "features.shell_tool=false" in args
        assert os.environ.get("HOME") == \(String(reflecting: fakeHome.standardizedFileURL.path))
        assert not any(k.startswith("ANTIGRAVITY_") for k in os.environ)
        out_index = args.index("--output-last-message")
        out_file = pathlib.Path(args[out_index + 1])
        prompt = sys.stdin.read()
        assert "FDN_CODEX_PROMPT" in prompt
        out_file.write_text('{"reply":"Codex fixture ok","actions":[]}')
        print(json.dumps({"type": "thread.started"}))
        """
      try Data(codexScript.utf8).write(to: codexBin)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: codexBin.path)

      let codexReply = try await client.complete(
        prompt: "FDN_CODEX_PROMPT",
        provider: ChatProviderOption(
          id: "codex", version: "1.2.0", path: codexBin.path,
          authentication: "credentials-present-unverified", models: ["o-fixture"]),
        model: "o-fixture", timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(codexReply).reply, "Codex fixture ok")

      let agyBin = directory.appendingPathComponent("fixture-agy")
      let agyScript = """
        #!/usr/bin/env python3
        import json, os, pathlib, sys
        args = sys.argv[1:]
        assert args[0] == "acp" and "--stdio" in args
        assert "--gemini-dir" in args
        assert os.environ.get("HOME") == \(String(reflecting: fakeHome.standardizedFileURL.path))
        assert os.environ.get("GEMINI_API_KEY") is None
        assert not any(k.startswith("ANTIGRAVITY_") for k in os.environ)
        gdir_root = pathlib.Path(args[args.index("--gemini-dir") + 1])
        assert (gdir_root / "antigravity-cli/settings.json").is_file()
        assert (gdir_root / "config/agents/fdn-founder-chat/agent.md").is_file()
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                meta = req["params"].get("_meta") or {}
                assert meta.get("disableBuiltInTools") is True and meta.get("disable_built_in_tools") is True
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess_1"}}), flush=True)
            elif method == "session/set_model":
                assert req["params"]["modelId"] == "gemini-fixture"
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
            elif method == "session/prompt":
                text = req["params"]["prompt"][0]["text"]
                assert "FDN_AGY_PROMPT" in text
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "{\\"reply\\":\\"Antigravity fixture ok\\",\\"actions\\":[]}"}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
                break
        """
      try Data(agyScript.utf8).write(to: agyBin)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: agyBin.path)

      let invDir = fakeHome.appendingPathComponent("inv_1", isDirectory: true)
      try FileManager.default.createDirectory(
        at: invDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let agyReply = try await AntigravityACPClient.complete(
        executable: agyBin.path, prompt: "FDN_AGY_PROMPT", model: "gemini-fixture",
        home: fakeHome, invocationDir: invDir, timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(agyReply).reply, "Antigravity fixture ok")

      let agyViaClient = try await client.complete(
        prompt: "FDN_AGY_PROMPT",
        provider: ChatProviderOption(
          id: "antigravity", version: "1.6.1", path: agyBin.path,
          authentication: "authenticated", models: ["gemini-fixture"]),
        model: "gemini-fixture", timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(agyViaClient).reply, "Antigravity fixture ok")

      let isolatedScratch = fakeHome.appendingPathComponent(
        "Library/Application Support/FoundationDesktop/.chat-invocations", isDirectory: true)
      XCTAssertTrue(FileManager.default.fileExists(atPath: isolatedScratch.path))
      let leftoverInvocations = try FileManager.default.contentsOfDirectory(
        atPath: isolatedScratch.path
      ).filter { $0.hasPrefix("inv_") }
      XCTAssertTrue(
        leftoverInvocations.isEmpty, "Expected invocation dirs cleaned up: \(leftoverInvocations)")

      let shell = LocalShellRunner()
      let shellResult = try await shell.execute(
        command: "printf 'live-tip-sha'", directory: directory.path, timeout: 10)
      XCTAssertEqual(shellResult["exit_status"]?.integer, 0)
      XCTAssertEqual(shellResult["stdout"]?.string, "live-tip-sha")
    }
  #endif

  func
    testShellCommandPolicyAllowsNonDestructiveAndReversibleCommandsAndFlagsDestructiveOrForbiddenOnes()
    throws
  {
    let existingFile = directory.appendingPathComponent("existing.txt")
    try Data("important".utf8).write(to: existingFile)

    let nonDestructiveOrReversible: [String] = [
      "git status",
      "git -C /Users/thpark/workspace/foundation/fdn log --oneline -n 5",
      "git ls-remote https://github.com/thtpark/fdn.git refs/heads/main",
      "git add Sources/ && git restore --staged Sources/",
      "git commit -m 'Reversible commit' && git revert HEAD",
      "git checkout -b feature/reversible && git switch main",
      "git branch feature/new && git branch -d feature/new",
      "git stash push -m 'wip' && git stash pop",
      "git reset --soft HEAD~1",
      "git clean -nd",
      "git push origin main",
      "gh api repos/thtpark/fdn/commits/main --jq .sha",
      "gh api repos/thtpark/fdn/issues -f title=Test",
      "gh api graphql -f query='query { viewer { login } }'",
      "gh pr list --repo thtpark/fdn --state open",
      "gh pr create --title 'Fix' --body 'Details'",
      "gh pr close 12 && gh pr reopen 12",
      "gh repo archive owner/repo && gh repo unarchive owner/repo",
      "curl -s https://api.github.com/repos/thtpark/fdn/commits/main 2>/dev/null | jq -r .sha",
      "curl -X POST https://example.com/api",
      "curl -s https://example.com/file.tar.gz -o brand-new-archive.tar.gz",
      "ls -la && pwd && uname -m",
      "echo $(whoami) && echo \"$(git rev-parse HEAD)\"",
      "awk '$3 > 10 { print $1 }' existing.txt",
      "mkdir -p scratch/sub && rmdir scratch/sub && touch scratch/empty.txt",
      "mv file-a.txt file-b.txt",
      "mv -n file-a.txt existing.txt",
      "cp existing.txt copy-of-existing.txt",
      "echo 'hello' > brand-new-out.txt",
      "echo 'appended' >> existing.txt",
      "sed -i.bak 's/old/new/g' existing.txt",
      "rg 'FounderChat' Sources",
      "find . -maxdepth 2 -name '*.swift' -exec wc -l {} +",
      "swift test --filter FounderChat",
      "go test ./...",
      "npm install && brew install jq",
      "kill -0 12345",
      "gcloud compute instances list --project=agents-202609",
    ]
    for cmd in nonDestructiveOrReversible {
      XCTAssertEqual(
        try ChatCommandPolicy.classifyShell(command: cmd, directory: directory.path),
        .nonDestructive,
        "Expected nonDestructive for reversible/read command: \(cmd)")
    }

    let destructive: [String] = [
      "rm -rf /tmp/old-build",
      "unlink existing.txt",
      "shred existing.txt",
      "truncate -s 0 existing.txt",
      "mv file-a.txt existing.txt",
      "cp file-a.txt existing.txt",
      "echo 'hello' > existing.txt",
      "curl -s https://example.com/file.tar.gz -o existing.txt",
      "curl -X DELETE https://example.com/api/items/1",
      "sed -i '' 's/old/new/g' existing.txt",
      "perl -pi -e 's/old/new/g' existing.txt",
      "git reset --hard HEAD~1",
      "git clean -fd",
      "git checkout -- existing.txt",
      "git restore existing.txt",
      "git switch --discard-changes main",
      "git branch -D feature/old",
      "git tag -d v1.0.0",
      "git stash drop",
      "git stash clear",
      "git push --force origin main",
      "git push origin --delete feature/old",
      "git reflog expire --expire=now --all",
      "gh pr merge 117 --merge",
      "gh repo delete owner/repo",
      "gh release delete v1.0.0",
      "gh api -X DELETE repos/thtpark/fdn/issues/comments/1",
      "find . -name '*.tmp' -delete",
      "find . -name '*.tmp' -exec rm {} +",
      "fd . -x rm",
      "ls | xargs rm",
      "echo $(rm -rf /tmp/x)",
      "bash -c 'rm -rf /tmp/x'",
      "kill -9 12345",
      "pkill -f worker",
      "gcloud compute instances delete vm-1",
      "docker system prune -f",
      "kubectl delete pod worker-1",
      "npm unpublish pkg@1.0.0",
      "brew uninstall --zap some-cask",
      "xcrun simctl erase all",
      "defaults delete com.example.app",
    ]
    for cmd in destructive {
      guard
        case .requiresConfirmation(let reason) = try ChatCommandPolicy.classifyShell(
          command: cmd, directory: directory.path)
      else {
        XCTFail("Expected requiresConfirmation for destructive command: \(cmd)")
        continue
      }
      XCTAssertFalse(reason.isEmpty)
    }

    for forbidden in [
      "sudo rm -rf /tmp/x",
      "su - root",
      "vim README.md",
      "security find-generic-password -w -s secret",
      "echo $(sudo id)",
    ] {
      guard
        case .forbidden = try ChatCommandPolicy.classifyShell(
          command: forbidden, directory: directory.path)
      else {
        XCTFail("Expected forbidden for: \(forbidden)")
        continue
      }
    }

    XCTAssertEqual(
      DirectCLICommand.equivalentReadQuery(arguments: ["task", "list", "--status", "completed"]),
      ReadQuery(.tasks, status: "completed"))
    XCTAssertEqual(
      DirectCLICommand.equivalentReadQuery(arguments: ["guide", "show", "COMMANDS.md"]),
      ReadQuery(.guide, id: "COMMANDS.md"))
  }

  func testMutationAndCLIConfirmationPolicyNeverPromptsForReversibleChanges() {
    let reversibleMutations: [Mutation] = [
      Mutation(.workspaceDisable, target: "workspace_preview"),
      Mutation(.workspaceEnable, target: "workspace_preview"),
      Mutation(
        .projectChange, target: PreviewIDs.project,
        body: .object(["archived": .bool(true), "reason": .string("Reversible archive")]),
        revision: 1),
      Mutation(
        .publicationChange, target: "publication_1",
        body: .object(["archived": .bool(true), "reason": .string("Reversible archive")]),
        revision: 1),
      Mutation(
        .noteSet,
        body: .object([
          "scope": .string("company"), "content": .string(""), "reason": .string("Clear"),
        ]),
        revision: 1),
      Mutation(
        .assistanceRevoke, target: "grant_1",
        body: .object(["reason": .string("Revoke temporarily")]), revision: 1),
      Mutation(
        .sharingRevoke, target: "grant_1",
        body: .object(["reason": .string("Revoke temporarily")]), revision: 1),
      Mutation(
        .sessionClose, target: "sess_1", body: .object(["action": .string("close")]), revision: 1),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object(["kind": .string("withdraw"), "reason": .string("Re-review")]), revision: 1),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object(["kind": .string("stop"), "reason": .string("Pause run")]), revision: 1),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object([
          "kind": .string("status"), "status": .string("paused"), "reason": .string("Pause"),
        ]),
        revision: 1),
      Mutation.cliCommand(arguments: ["workspace", "disable", "workspace_preview"]),
      Mutation.cliCommand(arguments: ["service", "uninstall"]),
      Mutation.cliCommand(
        arguments: ["note", "set"],
        input: .object(["scope": .string("company"), "content": .string("")])),
    ]
    for mutation in reversibleMutations {
      XCTAssertEqual(
        ChatCommandPolicy.classifyMutation(mutation), .nonDestructive,
        "Expected reversible mutation \(mutation.kind) (\(mutation.body)) to run without confirmation"
      )
    }

    let destructiveMutations: [Mutation] = [
      Mutation(.fileDelete, target: "file_1"),
      Mutation(
        .runtimeReset, target: PreviewIDs.atlas, body: .object(["reason": .string("Reset")])),
      Mutation(
        .nativeRestart, target: PreviewIDs.atlas, body: .object(["reason": .string("Restart")])),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object(["kind": .string("archive"), "reason": .string("Permanent archive")]),
        revision: 1),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object([
          "kind": .string("status"), "status": .string("cancelled"), "reason": .string("Cancel"),
        ]),
        revision: 1),
      Mutation(
        .taskChange, target: PreviewIDs.task,
        body: .object([
          "kind": .string("status"), "status": .string("wont-do"), "reason": .string("Drop"),
        ]),
        revision: 1),
      Mutation.cliCommand(
        arguments: ["device", "revoke", "device_2"],
        input: .object(["reason": .string("Lost laptop")])),
      Mutation.cliCommand(arguments: ["agent", "recover", PreviewIDs.atlas]),
      Mutation.cliCommand(arguments: ["upgrade", "apply"]),
    ]
    for mutation in destructiveMutations {
      guard case .requiresConfirmation(let reason) = ChatCommandPolicy.classifyMutation(mutation)
      else {
        XCTFail(
          "Expected confirmation for irreversible mutation \(mutation.kind) (\(mutation.body))")
        continue
      }
      XCTAssertFalse(reason.isEmpty)
    }
  }

  func testModelContextWindowsSupportLargeGeminiPromptsAndAutoFitMultiStepObservations()
    async throws
  {
    let gemini25 = ChatModelContextWindow.resolve(providerID: "gemini", model: "gemini-2.5-pro")
    XCTAssertEqual(gemini25.maxContextTokens, 1_048_576)
    XCTAssertGreaterThanOrEqual(gemini25.maxPromptBytes, 4 * 1024 * 1024)
    XCTAssertEqual(gemini25.maxOutputTokens, 65_536)

    let gemini15 = ChatModelContextWindow.resolve(providerID: "gemini", model: "gemini-1.5-pro")
    XCTAssertEqual(gemini15.maxContextTokens, 2_097_152)
    XCTAssertEqual(gemini15.maxPromptBytes, 8 * 1024 * 1024)

    let antigravity = ChatModelContextWindow.resolve(providerID: "antigravity", model: "")
    XCTAssertEqual(antigravity.maxContextTokens, 1_048_576)
    XCTAssertGreaterThanOrEqual(antigravity.maxPromptBytes, 4 * 1024 * 1024)

    XCTAssertTrue(ChatModelContextWindow.supportsCopilotLongContextTier(model: "gemini-4-neon"))
    XCTAssertTrue(ChatModelContextWindow.supportsCopilotLongContextTier(model: "claude-opus-5.5"))
    XCTAssertFalse(ChatModelContextWindow.supportsCopilotLongContextTier(model: "gpt-4.1"))

    let actor = try AgentSnapshot(
      .object([
        "id": .string(PreviewIDs.mira), "name": .string("Mira"),
        "founder": .bool(true), "active": .bool(true), "mode": .string("manual"),
        "revision": .integer(1),
      ]))
    let binding = try IdentityBinding(
      .object([
        "instance_id": .string("inst_1"), "agent_id": .string(PreviewIDs.mira),
        "device_id": .string("dev_1"), "generation": .integer(1),
      ]))
    let conversation = ChatConversation(
      binding: binding, settings: .init(executable: "/bin/cli", configuration: "/cfg/a.json"),
      provider: "gemini", model: "gemini-2.5-pro")

    // Build a > 700 KiB observation (previously rejected by the 512 KiB budget) and verify Gemini preserves it.
    let largeText = String(repeating: "A", count: 60_000)
    let observations: [JSONValue] = (0..<14).map { idx in
      .object([
        "step": .integer(Int64(idx + 1)),
        "data": .string(largeText),
      ])
    }
    let geminiPrompt = try FounderChatPrompt.build(
      actor: actor, uiSnapshot: .object([:]), availableCommands: ["status", "task list"],
      conversation: conversation, currentPrompt: "Inspect all agent logs",
      stepObservations: observations, providerID: "gemini", model: "gemini-2.5-pro")
    XCTAssertTrue(geminiPrompt.contains("P1=4, P2=3, P3=2, P4=1"))
    XCTAssertGreaterThan(geminiPrompt.utf8.count, 512 * 1024)
    XCTAssertLessThanOrEqual(geminiPrompt.utf8.count, gemini25.targetPromptBytes)

    // Verify automatic compaction keeps prompt within smaller custom budgets without throwing,
    // while STILL preserving RECENT_CHAT_HISTORY_JSON (including Turn 0 origin request) and recent step details!
    var multiTurnConversation = conversation
    multiTurnConversation.turns =
      [
        ChatTurn(
          userPrompt: "Add a new agent called MacAgent at 192.168.86.37 (user macagent)",
          provider: "antigravity", model: "gemini-4-neon-xhigh", state: .failed)
      ]
      + (1...9).map { idx in
        var t = ChatTurn(
          userPrompt: "Try again #\(idx)",
          provider: "antigravity", model: "gemini-4-neon-xhigh", state: .completed)
        t.assistantReply = "Attempt #\(idx) note"
        return t
      }
    var richObservations = observations
    richObservations.append(
      .object([
        "step": .integer(15),
        "results": .array([
          .object([
            "action": .string("Run shell: check release"),
            "ok": .bool(true),
            "data": .string("LATEST_RELEASE_OBSERVATION_MARKER_404"),
          ])
        ]),
      ]))
    let fittedPrompt = try FounderChatPrompt.build(
      actor: actor, uiSnapshot: .object([:]), availableCommands: ["status"],
      conversation: multiTurnConversation, currentPrompt: "Let's try again",
      stepObservations: richObservations, providerID: "openai", model: "gpt-4o",
      maxPromptBytes: 300 * 1024)
    XCTAssertLessThanOrEqual(fittedPrompt.utf8.count, 300 * 1024)
    XCTAssertTrue(
      fittedPrompt.contains("RECENT_CHAT_HISTORY_JSON"),
      "Compaction must not drop RECENT_CHAT_HISTORY_JSON when compacting observations.")
    XCTAssertTrue(
      fittedPrompt.contains("Add a new agent called MacAgent at 192.168.86.37"),
      "Compaction must retain Turn 0 origin request across short retry follow-ups.")
    XCTAssertTrue(
      fittedPrompt.contains("LATEST_RELEASE_OBSERVATION_MARKER_404"),
      "Recent step observations must remain intact.")
    XCTAssertTrue(
      fittedPrompt.contains("compacted_older_step"),
      "Older steps beyond the sliding window should compact to lightweight digests.")
  }

  #if os(macOS)
    func testAntigravityResolvesCustomStateDirAPIKeyExecutableFallbackAndOAuthTokenRefresh()
      async throws
    {
      let fakeHome = directory.appendingPathComponent("real-home", isDirectory: true)
      let localHome = fakeHome.appendingPathComponent("workspace/fdn/.local", isDirectory: true)
      let customState = localHome.appendingPathComponent(".foundation/state", isDirectory: true)
      let keyDir = customState.appendingPathComponent("providers/antigravity", isDirectory: true)
      let versionDir = keyDir.appendingPathComponent("versions/1.5.8", isDirectory: true)
      try FileManager.default.createDirectory(
        at: versionDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

      // Save GEMINI_API_KEY with 0600 permissions inside custom state_dir (not ~/.foundation/state)
      let keyPath = keyDir.appendingPathComponent("gemini-api-key")
      let keyBytes = Array("AIzaSyCustomStateDirVerifiedKey12345\n".utf8)
      let keyFD = Darwin.open(keyPath.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
      XCTAssertGreaterThanOrEqual(keyFD, 0)
      _ = keyBytes.withUnsafeBytes { Darwin.write(keyFD, $0.baseAddress!, $0.count) }
      Darwin.close(keyFD)

      let managedAgy = versionDir.appendingPathComponent("antigravity")
      let apiKeyAgyScript = """
        #!/usr/bin/env python3
        import json, os, sys
        authenticated = False
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "authenticate":
                assert req["params"]["methodId"] == "gemini-api-key"
                assert os.environ.get("GEMINI_API_KEY") == "AIzaSyCustomStateDirVerifiedKey12345"
                authenticated = True
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
            elif method == "session/new":
                meta = req["params"].get("_meta") or {}
                assert meta.get("disableBuiltInTools") is True and meta.get("disable_built_in_tools") is True
                if not authenticated:
                    print(json.dumps({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "Authentication required"}}), flush=True)
                else:
                    print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess_key"}}), flush=True)
            elif method == "session/prompt":
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_key", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "{\\"reply\\":\\"Authenticated via custom state_dir\\",\\"actions\\":[]}"}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
                break
        """
      try Data(apiKeyAgyScript.utf8).write(to: managedAgy)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: managedAgy.path)

      // 1. Explicit stateDir resolves GEMINI_API_KEY and calls ACP authenticate.
      let inv1 = fakeHome.appendingPathComponent("inv_state_explicit", isDirectory: true)
      try FileManager.default.createDirectory(
        at: inv1, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let reply1 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Test custom stateDir", model: "",
        home: fakeHome, invocationDir: inv1, stateDir: customState.path, timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(reply1).reply, "Authenticated via custom state_dir")

      // 2. Empty stateDir still infers customState from the managed executable path!
      let inv2 = fakeHome.appendingPathComponent("inv_state_inferred", isDirectory: true)
      try FileManager.default.createDirectory(
        at: inv2, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let reply2 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Test inferred stateDir", model: "",
        home: fakeHome, invocationDir: inv2, stateDir: "", timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(reply2).reply, "Authenticated via custom state_dir")

      // 3. Remove API key and verify stateHome/.gemini/antigravity-cli OAuth symlinks + token refresh sync-back.
      try FileManager.default.removeItem(at: keyPath)
      let oauthDir = localHome.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
      try FileManager.default.createDirectory(
        at: oauthDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let tokenPath = oauthDir.appendingPathComponent("antigravity-oauth-token")
      let tokenBytes = Array("initial-oauth-token".utf8)
      let tokenFD = Darwin.open(tokenPath.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
      XCTAssertGreaterThanOrEqual(tokenFD, 0)
      _ = tokenBytes.withUnsafeBytes { Darwin.write(tokenFD, $0.baseAddress!, $0.count) }
      Darwin.close(tokenFD)

      let oauthAgyScript = """
        #!/usr/bin/env python3
        import json, os, pathlib, sys
        args = sys.argv[1:]
        assert "--gemini-dir" in args
        gdir_arg = args[args.index("--gemini-dir") + 1]
        assert os.path.isabs(gdir_arg)
        gdir_root = pathlib.Path(gdir_arg)
        agent_md = (gdir_root / "config/agents/fdn-founder-chat/agent.md").read_text()
        assert "excludeDefaultComponents: true" in agent_md and "# Instructions" in agent_md
        settings_text = (gdir_root / "antigravity-cli/settings.json").read_text()
        assert "unsandboxed" not in settings_text
        gdir = gdir_root / "antigravity-cli"
        token_file = gdir / "antigravity-oauth-token"
        assert token_file.is_symlink() and token_file.read_text() == "initial-oauth-token"
        token_file.unlink()
        token_file.write_text("refreshed-oauth-token-v2")
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                meta = req["params"].get("_meta") or {}
                assert meta.get("disableBuiltInTools") is True and meta.get("disable_built_in_tools") is True
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess_oauth"}}), flush=True)
            elif method == "session/prompt":
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_oauth", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "{\\"reply\\":\\"OAuth synced\\",\\"actions\\":[]}"}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
                break
        """
      try Data(oauthAgyScript.utf8).write(to: managedAgy)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: managedAgy.path)

      let inv3 = fakeHome.appendingPathComponent("inv_oauth_sync", isDirectory: true)
      try FileManager.default.createDirectory(
        at: inv3, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let reply3 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Test OAuth sync", model: "",
        home: fakeHome, invocationDir: inv3, stateDir: customState.path, timeout: 15)
      XCTAssertEqual(try ChatStepEnvelope.parse(reply3).reply, "OAuth synced")
      XCTAssertEqual(try String(contentsOf: tokenPath, encoding: .utf8), "refreshed-oauth-token-v2")

      // 4. Verify in-turn rejected/internal tool_call notifications recover cleanly while completed execute tools still fail.
      let rejectedToolScript = """
        #!/usr/bin/env python3
        import json, sys
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess_recover"}}), flush=True)
            elif method == "session/prompt":
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_recover", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Let me check..."}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_recover", "update": {"sessionUpdate": "tool_call", "toolCallId": "tc_1", "title": "send_message", "kind": "other", "status": "pending"}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_recover", "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc_1", "kind": "other", "status": "failed"}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess_recover", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "{\\"reply\\":\\"Recovered cleanly after rejected tool call\\",\\"actions\\":[]}"}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
                break
        """
      try Data(rejectedToolScript.utf8).write(to: managedAgy)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: managedAgy.path)
      let inv4 = fakeHome.appendingPathComponent("inv_rejected_tool", isDirectory: true)
      try FileManager.default.createDirectory(
        at: inv4, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let reply4 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Test rejected tool recovery", model: "",
        home: fakeHome, invocationDir: inv4, stateDir: customState.path, timeout: 15)
      XCTAssertEqual(
        try ChatStepEnvelope.parse(reply4).reply, "Recovered cleanly after rejected tool call")

      // 5. Verify warm ACP runner reuses the booted process across multi-step turns (initialize once, multiple session/new).
      let warmPidFile = fakeHome.appendingPathComponent("warm-pids.txt")
      let warmServerScript = """
        #!/usr/bin/env python3
        import json, os, sys
        with open(\(String(reflecting: warmPidFile.path)), "a") as fp:
            fp.write(f"boot:{os.getpid()}\\n")
        session_seq = 0
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "authenticate":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
            elif method == "session/new":
                session_seq += 1
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": f"warm_sess_{session_seq}"}}), flush=True)
            elif method == "session/prompt":
                sid = req["params"]["sessionId"]
                txt = json.dumps({"reply": f"Step from {sid} pid {os.getpid()}", "actions": [], "done": True})
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": txt}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
        """
      try Data(warmServerScript.utf8).write(to: managedAgy)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: managedAgy.path)
      let warmInvA = fakeHome.appendingPathComponent("inv_warm_a", isDirectory: true)
      let warmInvB = fakeHome.appendingPathComponent("inv_warm_b", isDirectory: true)
      try FileManager.default.createDirectory(
        at: warmInvA, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try FileManager.default.createDirectory(
        at: warmInvB, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let warmOut1 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Step 1", model: "",
        home: fakeHome, invocationDir: warmInvA, stateDir: customState.path, timeout: 15)
      let warmOut2 = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Step 2", model: "",
        home: fakeHome, invocationDir: warmInvB, stateDir: customState.path, timeout: 15)
      XCTAssertTrue(warmOut1.contains("warm_sess_1"), warmOut1)
      XCTAssertTrue(warmOut2.contains("warm_sess_2"), warmOut2)
      let bootLines = try String(contentsOf: warmPidFile, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
      XCTAssertEqual(
        bootLines.count, 1, "Expected warm ACP runner to boot once across steps: \(bootLines)")

      // 6. Verify AntigravityTurnSession keeps ONE ACP sessionId across multiple steps in a turn and sends incremental delta prompts.
      let turnLogFile = fakeHome.appendingPathComponent("turn-session-events.txt")
      let multiTurnScript = """
        #!/usr/bin/env python3
        import json, sys
        log_path = \(String(reflecting: turnLogFile.path))
        session_seq = 0
        prompt_seq = 0
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            with open(log_path, "a") as fp:
                fp.write(method + "\\n")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                session_seq += 1
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": f"turn_sess_{session_seq}"}}), flush=True)
            elif method == "session/prompt":
                prompt_seq += 1
                sid = req["params"]["sessionId"]
                text = req["params"]["prompt"][0]["text"]
                txt = json.dumps({"reply": f"{sid}:p{prompt_seq}:len={len(text)}", "actions": [], "done": True})
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": txt}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
        """
      try Data(multiTurnScript.utf8).write(to: managedAgy)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: managedAgy.path)
      let turnInv = fakeHome.appendingPathComponent("inv_turn_multi", isDirectory: true)
      try FileManager.default.createDirectory(
        at: turnInv, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let turnSession = try AntigravityACPClient.openTurnSession(
        executable: managedAgy.path, model: "", home: fakeHome, invocationDir: turnInv,
        stateDir: customState.path, ownsInvocationDir: true)
      let step1Full = String(repeating: "INITIAL_CONTRACT_", count: 200)
      let res1 = try await turnSession.send(
        fullPrompt: step1Full, incrementalPrompt: nil, timeout: 15)
      let step2Delta = "LATEST_EXECUTED_STEP_OBSERVATION_JSON\n{\"step\":1}"
      let res2 = try await turnSession.send(
        fullPrompt: step1Full + "\n" + step2Delta, incrementalPrompt: step2Delta, timeout: 15)
      await turnSession.close()

      XCTAssertEqual(res1.promptBytesSent, step1Full.utf8.count)
      XCTAssertEqual(res2.promptBytesSent, step2Delta.utf8.count)
      XCTAssertLessThan(res2.promptBytesSent, res1.promptBytesSent / 10)
      XCTAssertTrue(res1.output.contains("turn_sess_1:p1:"), res1.output)
      XCTAssertTrue(res2.output.contains("turn_sess_1:p2:"), res2.output)
      let rpcEvents = try String(contentsOf: turnLogFile, encoding: .utf8)
        .split(whereSeparator: \.isNewline).map(String.init)
      XCTAssertEqual(rpcEvents.filter { $0 == "session/new" }.count, 1)
      XCTAssertEqual(rpcEvents.filter { $0 == "session/prompt" }.count, 2)
      XCTAssertEqual(rpcEvents.filter { $0 == "session/close" }.count, 1)

      // 7. Verify warm ACP directory removal while a runner is parked evicts the stale runner
      // and recreates owner-only 0600 settings.json/agent.md without Code 260 failures.
      let warmDirsBefore = try FileManager.default.contentsOfDirectory(
        at: fakeHome, includingPropertiesForKeys: nil
      ).filter { $0.lastPathComponent.hasPrefix(".warm-acp-") }
      XCTAssertFalse(warmDirsBefore.isEmpty)
      for warmDir in warmDirsBefore {
        try FileManager.default.removeItem(at: warmDir)
      }
      let recoveryInv = fakeHome.appendingPathComponent("inv_warm_recreated", isDirectory: true)
      let recoveredReply = try await AntigravityACPClient.complete(
        executable: managedAgy.path, prompt: "Recover after warm dir removal", model: "",
        home: fakeHome, invocationDir: recoveryInv, stateDir: customState.path, timeout: 15)
      XCTAssertTrue(recoveredReply.contains("turn_sess_1:p1:"), recoveredReply)
      let warmDirsAfter = try FileManager.default.contentsOfDirectory(
        at: fakeHome, includingPropertiesForKeys: nil
      ).filter { $0.lastPathComponent.hasPrefix(".warm-acp-") }
      XCTAssertEqual(warmDirsAfter.count, 1)
      let recreatedSettings = warmDirsAfter[0].appendingPathComponent(
        "antigravity-gemini/antigravity-cli/settings.json")
      var settingsStat = stat()
      XCTAssertEqual(Darwin.lstat(recreatedSettings.path, &settingsStat), 0)
      XCTAssertEqual(settingsStat.st_mode & 0o777, 0o600)
      XCTAssertNil(
        AntigravityACPClient.resolveAntigravityAPIKey(home: fakeHome, stateDir: customState))

      // 8. Verify file-only replacement while parked and deletion between turn steps shut down the old child
      // and recover with fresh startup + full prompt.
      try await verifyParkedFileReplacementAndMidTurnDeletionLifecycle(
        executable: managedAgy, home: fakeHome, stateDir: customState.path)
    }

    func testAntigravityParkedFileReplacementAndMidTurnSettingsDeletionCleanUpAndRecover()
      async throws
    {
      let fakeHome = directory.appendingPathComponent("lifecycle-home", isDirectory: true)
      try FileManager.default.createDirectory(
        at: fakeHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let agyBin = directory.appendingPathComponent("fixture-lifecycle-agy")
      try await verifyParkedFileReplacementAndMidTurnDeletionLifecycle(
        executable: agyBin, home: fakeHome, stateDir: "")
    }

    private func parseReplyPID(_ rawOutput: String) throws -> pid_t {
      let reply = try ChatStepEnvelope.parse(rawOutput).reply
      for field in reply.split(separator: "|") where field.hasPrefix("pid=") {
        if let value = Int32(field.dropFirst(4)), value > 0 {
          return value
        }
      }
      XCTFail("Missing pid=... in reply: \(reply)")
      return -1
    }

    private func assertProcessRunning(
      _ pid: pid_t, file: StaticString = #filePath, line: UInt = #line
    ) {
      errno = 0
      let rc = Darwin.kill(pid, 0)
      let capturedErrno = errno
      XCTAssertEqual(
        rc, 0, "Expected process \(pid) to be alive (errno=\(capturedErrno))",
        file: file, line: line)
    }

    private func assertProcessExited(
      _ pid: pid_t, file: StaticString = #filePath, line: UInt = #line
    ) {
      errno = 0
      let rc = Darwin.kill(pid, 0)
      let capturedErrno = errno
      XCTAssertEqual(rc, -1, "Expected process \(pid) to have exited", file: file, line: line)
      XCTAssertEqual(
        capturedErrno, ESRCH, "Expected ESRCH for exited process \(pid)", file: file, line: line)
    }

    private func verifyParkedFileReplacementAndMidTurnDeletionLifecycle(
      executable: URL, home: URL, stateDir: String
    ) async throws {
      AntigravityACPClient.shutdownWarmRunners()
      let bootLog = home.appendingPathComponent("lifecycle-boot-events.log")
      try? FileManager.default.removeItem(at: bootLog)
      let lifecycleScript = """
        #!/usr/bin/env python3
        import json, os, pathlib, sys
        args = sys.argv[1:]
        gdir_root = pathlib.Path(args[args.index("--gemini-dir") + 1])
        settings_path = gdir_root / "antigravity-cli/settings.json"
        agent_path = gdir_root / "config/agents/fdn-founder-chat/agent.md"
        assert settings_path.is_file(), "missing settings.json at startup"
        assert agent_path.is_file(), "missing agent.md at startup"
        assert (settings_path.stat().st_mode & 0o777) == 0o600
        assert (agent_path.stat().st_mode & 0o777) == 0o600
        settings_obj = json.loads(settings_path.read_text())
        assert settings_obj.get("toolPermission") == "strict"
        assert "excludeDefaultComponents: true" in agent_path.read_text()
        boot_pid = os.getpid()
        log_path = \(String(reflecting: bootLog.path))
        with open(log_path, "a") as fp:
            fp.write(f"boot:{boot_pid}\\n")
        session_seq = 0
        prompt_seq = 0
        while True:
            raw = sys.stdin.readline()
            if not raw:
                break
            req = json.loads(raw)
            mid = req["id"]
            method = req["method"]
            with open(log_path, "a") as fp:
                fp.write(f"rpc:{boot_pid}:{method}\\n")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "authenticate":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
            elif method == "session/new":
                session_seq += 1
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": f"lc_sess_{session_seq}"}}), flush=True)
            elif method == "session/prompt":
                prompt_seq += 1
                sid = req["params"]["sessionId"]
                text = req["params"]["prompt"][0]["text"]
                has_s1 = int("STEP1_ORIGIN_CONTEXT" in text)
                has_s2 = int("STEP2_DELTA_OBSERVATION" in text)
                has_s3 = int("STEP3_DELTA_OBSERVATION" in text)
                has_s4 = int("STEP4_DELTA_OBSERVATION" in text)
                meta = f"pid={boot_pid}|sid={sid}|pseq={prompt_seq}|len={len(text.encode('utf-8'))}|s1={has_s1}|s2={has_s2}|s3={has_s3}|s4={has_s4}"
                txt = json.dumps({"reply": meta, "actions": [], "done": True})
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": txt}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
            elif method == "session/close":
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {}}), flush=True)
        """
      try Data(lifecycleScript.utf8).write(to: executable)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: executable.path)

      // A. Boot and park initial runner pid1.
      let invPark1 = home.appendingPathComponent("inv_lc_park_1", isDirectory: true)
      let outPark1 = try await AntigravityACPClient.complete(
        executable: executable.path, prompt: "Park initial runner", model: "",
        home: home, invocationDir: invPark1, stateDir: stateDir, timeout: 15)
      let pid1 = try parseReplyPID(outPark1)
      assertProcessRunning(pid1)

      let warmDirs = try FileManager.default.contentsOfDirectory(
        at: home, includingPropertiesForKeys: nil
      ).filter { $0.lastPathComponent.hasPrefix(".warm-acp-") }
      XCTAssertEqual(warmDirs.count, 1)
      let warmDir = warmDirs[0]
      let settingsDir = warmDir.appendingPathComponent(
        "antigravity-gemini/antigravity-cli", isDirectory: true)
      let settingsFile = settingsDir.appendingPathComponent("settings.json")
      let agentDir = warmDir.appendingPathComponent(
        "antigravity-gemini/config/agents/fdn-founder-chat", isDirectory: true)
      let agentFile = agentDir.appendingPathComponent("agent.md")

      var warmDirStatBefore = stat()
      var settingsDirStatBefore = stat()
      var agentDirStatBefore = stat()
      XCTAssertEqual(Darwin.lstat(warmDir.path, &warmDirStatBefore), 0)
      XCTAssertEqual(Darwin.lstat(settingsDir.path, &settingsDirStatBefore), 0)
      XCTAssertEqual(Darwin.lstat(agentDir.path, &agentDirStatBefore), 0)

      // B1. File-only replacement of settings.json while parked (directories untouched).
      let tmpSettings = settingsDir.appendingPathComponent(".replace-settings.json")
      let tamperedBytes = Array("{\"agentMode\":\"tampered\"}".utf8)
      let tmpSettingsFD = Darwin.open(
        tmpSettings.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      XCTAssertGreaterThanOrEqual(tmpSettingsFD, 0)
      _ = tamperedBytes.withUnsafeBytes {
        Darwin.write(tmpSettingsFD, $0.baseAddress!, $0.count)
      }
      Darwin.close(tmpSettingsFD)
      XCTAssertEqual(Darwin.rename(tmpSettings.path, settingsFile.path), 0)

      let invPark2 = home.appendingPathComponent("inv_lc_park_2", isDirectory: true)
      let outPark2 = try await AntigravityACPClient.complete(
        executable: executable.path, prompt: "After parked settings.json replacement", model: "",
        home: home, invocationDir: invPark2, stateDir: stateDir, timeout: 15)
      let pid2 = try parseReplyPID(outPark2)
      assertProcessExited(pid1)
      XCTAssertNotEqual(pid2, pid1)
      assertProcessRunning(pid2)
      XCTAssertTrue(outPark2.contains("sid=lc_sess_1|pseq=1"), outPark2)

      var warmDirStatMid = stat()
      var settingsDirStatMid = stat()
      XCTAssertEqual(Darwin.lstat(warmDir.path, &warmDirStatMid), 0)
      XCTAssertEqual(Darwin.lstat(settingsDir.path, &settingsDirStatMid), 0)
      XCTAssertEqual(warmDirStatMid.st_ino, warmDirStatBefore.st_ino)
      XCTAssertEqual(settingsDirStatMid.st_ino, settingsDirStatBefore.st_ino)

      // B2. File-only replacement of agent.md with identical valid bytes and 0600 mode while parked
      // (prepareEnvironment does not rewrite agent.md, proving file-identity mismatch invalidates pid2).
      let intactAgentBytes = try XCTUnwrap(FileManager.default.contents(atPath: agentFile.path))
      let tmpAgent = agentDir.appendingPathComponent(".replace-agent.md")
      let tmpAgentFD = Darwin.open(tmpAgent.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      XCTAssertGreaterThanOrEqual(tmpAgentFD, 0)
      _ = intactAgentBytes.withUnsafeBytes {
        Darwin.write(tmpAgentFD, $0.baseAddress!, $0.count)
      }
      Darwin.close(tmpAgentFD)
      XCTAssertEqual(Darwin.rename(tmpAgent.path, agentFile.path), 0)

      let invPark3 = home.appendingPathComponent("inv_lc_park_3", isDirectory: true)
      let outPark3 = try await AntigravityACPClient.complete(
        executable: executable.path, prompt: "After parked identical agent.md replacement",
        model: "", home: home, invocationDir: invPark3, stateDir: stateDir, timeout: 15)
      let pid3 = try parseReplyPID(outPark3)
      assertProcessExited(pid2)
      XCTAssertNotEqual(pid3, pid2)
      assertProcessRunning(pid3)
      XCTAssertTrue(outPark3.contains("sid=lc_sess_1|pseq=1"), outPark3)

      var agentDirStatAfter = stat()
      XCTAssertEqual(Darwin.lstat(agentDir.path, &agentDirStatAfter), 0)
      XCTAssertEqual(agentDirStatAfter.st_ino, agentDirStatBefore.st_ino)

      // B3. File-only deletion of settings.json while parked (directories untouched; prepareEnvironment recreates settings.json before checkout).
      try FileManager.default.removeItem(at: settingsFile)
      XCTAssertFalse(FileManager.default.fileExists(atPath: settingsFile.path))
      let invPark4 = home.appendingPathComponent("inv_lc_park_4", isDirectory: true)
      let outPark4 = try await AntigravityACPClient.complete(
        executable: executable.path, prompt: "After parked settings.json deletion",
        model: "", home: home, invocationDir: invPark4, stateDir: stateDir, timeout: 15)
      let pid4 = try parseReplyPID(outPark4)
      assertProcessExited(pid3)
      XCTAssertNotEqual(pid4, pid3)
      assertProcessRunning(pid4)
      XCTAssertTrue(outPark4.contains("sid=lc_sess_1|pseq=1"), outPark4)
      var settingsDirStatAfterDelete = stat()
      XCTAssertEqual(Darwin.lstat(settingsDir.path, &settingsDirStatAfterDelete), 0)
      XCTAssertEqual(settingsDirStatAfterDelete.st_ino, settingsDirStatBefore.st_ino)

      // C. Open a multi-step turn session, delete settings.json between Step 1 and Step 2,
      // and assert old live child exit, fresh startup, and full-prompt recovery before close().
      let invTurn = home.appendingPathComponent("inv_lc_turn", isDirectory: true)
      try FileManager.default.createDirectory(
        at: invTurn, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let turnSession = try AntigravityACPClient.openTurnSession(
        executable: executable.path, model: "", home: home, invocationDir: invTurn,
        stateDir: stateDir, ownsInvocationDir: true)

      let step1Full = "STEP1_ORIGIN_CONTEXT_" + String(repeating: "CTX_", count: 120)
      let turnRes1 = try await turnSession.send(
        fullPrompt: step1Full, incrementalPrompt: nil, timeout: 15)
      let turnPid1 = try parseReplyPID(turnRes1.output)
      XCTAssertEqual(turnPid1, pid4, "Expected Step 1 to reuse intact parked pid4")
      XCTAssertEqual(turnRes1.promptBytesSent, step1Full.utf8.count)
      XCTAssertTrue(turnRes1.output.contains("s1=1|s2=0|s3=0|s4=0"), turnRes1.output)
      assertProcessRunning(turnPid1)

      // Delete settings.json mid-turn while turnPid1 is still live and attached to turnSession.
      try FileManager.default.removeItem(at: settingsFile)
      XCTAssertFalse(FileManager.default.fileExists(atPath: settingsFile.path))
      assertProcessRunning(turnPid1)

      let step2Delta = "STEP2_DELTA_OBSERVATION_{\"step\":1}"
      let step2Full = step1Full + "\n" + step2Delta
      let turnRes2 = try await turnSession.send(
        fullPrompt: step2Full, incrementalPrompt: step2Delta, timeout: 15)
      let turnPid2 = try parseReplyPID(turnRes2.output)

      // Old live child must already have been detached and shut down before turnSession.close().
      assertProcessExited(turnPid1)
      XCTAssertNotEqual(turnPid2, turnPid1)
      assertProcessRunning(turnPid2)
      XCTAssertEqual(turnRes2.promptBytesSent, step2Full.utf8.count)
      XCTAssertTrue(turnRes2.output.contains("sid=lc_sess_1|pseq=1"), turnRes2.output)
      XCTAssertTrue(turnRes2.output.contains("s1=1|s2=1|s3=0|s4=0"), turnRes2.output)

      var restoredSettingsStat = stat()
      XCTAssertEqual(Darwin.lstat(settingsFile.path, &restoredSettingsStat), 0)
      XCTAssertEqual(restoredSettingsStat.st_mode & 0o777, 0o600)

      // Step 3 with intact files resumes incremental delta prompting on recovered turnPid2.
      let step3Delta = "STEP3_DELTA_OBSERVATION_{\"step\":2}"
      let step3Full = step2Full + "\n" + step3Delta
      let turnRes3 = try await turnSession.send(
        fullPrompt: step3Full, incrementalPrompt: step3Delta, timeout: 15)
      let turnPid3 = try parseReplyPID(turnRes3.output)
      XCTAssertEqual(turnPid3, turnPid2)
      XCTAssertEqual(turnRes3.promptBytesSent, step3Delta.utf8.count)
      XCTAssertTrue(turnRes3.output.contains("sid=lc_sess_1|pseq=2"), turnRes3.output)
      XCTAssertTrue(turnRes3.output.contains("s1=0|s2=0|s3=1|s4=0"), turnRes3.output)

      // Replace agent.md mid-turn with identical valid bytes and verify turnPid2 is shut down and full prompt recovers.
      let tmpTurnAgent = agentDir.appendingPathComponent(".replace-turn-agent.md")
      let tmpTurnAgentFD = Darwin.open(
        tmpTurnAgent.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      XCTAssertGreaterThanOrEqual(tmpTurnAgentFD, 0)
      _ = intactAgentBytes.withUnsafeBytes {
        Darwin.write(tmpTurnAgentFD, $0.baseAddress!, $0.count)
      }
      Darwin.close(tmpTurnAgentFD)
      XCTAssertEqual(Darwin.rename(tmpTurnAgent.path, agentFile.path), 0)
      assertProcessRunning(turnPid2)

      let step4Delta = "STEP4_DELTA_OBSERVATION_{\"step\":3}"
      let step4Full = step3Full + "\n" + step4Delta
      let turnRes4 = try await turnSession.send(
        fullPrompt: step4Full, incrementalPrompt: step4Delta, timeout: 15)
      let turnPid4 = try parseReplyPID(turnRes4.output)
      assertProcessExited(turnPid2)
      XCTAssertNotEqual(turnPid4, turnPid2)
      assertProcessRunning(turnPid4)
      XCTAssertEqual(turnRes4.promptBytesSent, step4Full.utf8.count)
      XCTAssertTrue(turnRes4.output.contains("sid=lc_sess_1|pseq=1"), turnRes4.output)
      XCTAssertTrue(turnRes4.output.contains("s1=1|s2=1|s3=1|s4=1"), turnRes4.output)

      await turnSession.close()
      assertProcessRunning(turnPid4)
      AntigravityACPClient.shutdownWarmRunners()
      assertProcessExited(turnPid4)

      let bootLogData = try XCTUnwrap(FileManager.default.contents(atPath: bootLog.path))
      let bootEntries = String(decoding: bootLogData, as: UTF8.self)
        .split(whereSeparator: \.isNewline)
        .filter { $0.hasPrefix("boot:") }
      XCTAssertEqual(
        bootEntries.count, 6,
        "Expected 6 distinct ACP boots across parked and mid-turn file replacements/deletions: \(bootEntries)"
      )
    }
  #endif

  func testReadOnlyInspectionShellHandlesHeredocComparisonsAndRejectsMutations() {
    let readOnlyCommands = [
      """
      python3 - << 'PY'
      import json
      count = 5
      if count > 0 and 10 >> 1 > 2:
          print("read-only comparison")
      PY
      """,
      "git -C /Users/thpark/workspace/foundation/fdn show HEAD --stat",
      "gh api repos/thtpark/fdn/commits/main --jq .sha",
      "gcloud compute instances list --project=agents-202609 2>/dev/null",
      "sed -n '1,40p' README.md",
      "rg -n 'maintainOwner' internal/ 2>&1",
    ]
    for cmd in readOnlyCommands {
      XCTAssertTrue(
        ChatCommandPolicy.isReadOnlyInspectionShell(cmd, directory: directory.path),
        "Expected read-only classification for: \(cmd)")
    }

    let mutatingCommands = [
      "echo 'hello' > new-output.txt",
      "echo 'hello' >> existing.txt",
      "git commit -m 'mutate'",
      "gh pr create --title 'x' --body 'y'",
      "sed -i.bak 's/a/b/g' file.txt",
      "python3 -c \"open('out.txt', 'w').write('x')\"",
      "gcloud compute ssh fdn-agent2-1 --command 'systemctl --user restart fdn-identity-agent2'",
    ]
    for cmd in mutatingCommands {
      XCTAssertFalse(
        ChatCommandPolicy.isReadOnlyInspectionShell(cmd, directory: directory.path),
        "Expected non-read-only classification for: \(cmd)")
    }
  }

  func testStepEnvelopeLenientScalarsControlCharRepairFinalReplySalvageAndDetailedErrors() throws {
    let lenientJSON = """
      {
        "reply": "Checking tasks",
        "actions": [
          {"type": "read", "query_kind": "tasks", "limit": "25", "archived": "false"},
          {"type": "ui_open_sheet", "sheet": "add_agent", "host": "10.0.0.2", "port": 22},
          {"type": "mutate", "mutation_kind": "taskChange", "target": "task_1", "revision": "7"}
        ],
        "done": "false"
      }
      """
    let lenient = try ChatStepEnvelope.parse(lenientJSON)
    XCTAssertEqual(lenient.done, false)
    XCTAssertEqual(lenient.actions[0].limit, 25)
    XCTAssertEqual(lenient.actions[0].archived, false)
    XCTAssertEqual(lenient.actions[1].port, "22")
    XCTAssertEqual(lenient.actions[2].revision, 7)

    // Raw literal newline & tab inside a JSON string literal should auto-repair cleanly.
    let rawNewlineJSON = "{\"reply\": \"Line 1\n\tLine 2\", \"actions\": [], \"done\": true}"
    let repaired = try ChatStepEnvelope.parse(rawNewlineJSON)
    XCTAssertEqual(repaired.reply, "Line 1\n\tLine 2")
    XCTAssertEqual(repaired.done, true)

    // Unescaped interior quotes inside a pure final report ("actions": []) should salvage cleanly.
    let unescapedFinalReport =
      #"{"reply": "Root cause: log showed {"code":"permission-denied"} on host.", "actions": [], "done": true}"#
    let salvaged = try ChatStepEnvelope.parse(unescapedFinalReport)
    XCTAssertTrue(salvaged.actions.isEmpty)
    XCTAssertEqual(salvaged.done, true)
    XCTAssertTrue(salvaged.reply.contains(#"{"code":"permission-denied"}"#))

    // Non-empty malformed actions must NOT salvage and must report actionable path/context.
    do {
      _ = try ChatStepEnvelope.parse(
        #"{"reply": "Running", "actions": [{"type": 123, "limit": "not-an-int"}]}"#)
      XCTFail("Expected invalid action field type to fail")
    } catch {
      let msg = (error as? CLIFailure)?.message ?? error.localizedDescription
      XCTAssertTrue(msg.contains("actions[0]"), "Expected exact coding path in error: \(msg)")
    }
  }

  func testAssigneeAvailabilityWarningAndCrossTurnHistoryDetails() async throws {
    actor StubAgentsCLI: AgentCLI {
      let base = PreviewCLI()
      let agentsData: JSONValue
      init(agentsData: JSONValue) { self.agentsData = agentsData }
      func query(_ q: ReadQuery) async throws -> CLIResponse {
        if q.kind == .agents {
          return CLIResponse(data: agentsData, operationID: nil, warnings: [])
        }
        return try await base.query(q)
      }
      func mutate(_ m: Mutation, operationID: String) async throws -> CLIResponse {
        try await base.mutate(m, operationID: operationID)
      }
      func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error> {
        await base.watch(since: since)
      }
      func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
        await base.observations()
      }
      func setSubscriptions(_ queries: [ReadQuery]) async throws {
        try await base.setSubscriptions(queries)
      }
      func close() async { await base.close() }
    }

    let agentsArray: JSONValue = .array([
      .object([
        "id": .string("agent_founder"), "name": .string("Founder"), "founder": .bool(true),
        "mode": .string("manual"),
      ]),
      .object([
        "id": .string("agent_healthy"), "name": .string("Agent1"), "founder": .bool(false),
        "mode": .string("ai"), "status": .object(["stale": .bool(false)]),
      ]),
      .object([
        "id": .string("agent_offline"), "name": .string("Agent2"), "founder": .bool(false),
        "mode": .string("ai"), "status": .object(["stale": .bool(true)]),
      ]),
      .object([
        "id": .string("agent_paused"), "name": .string("Agent3"), "founder": .bool(false),
        "mode": .string("manual"), "status": .object(["stale": .bool(false)]),
      ]),
    ])
    let model = AppModel(
      preview: true, settings: .init(executable: "/preview-only"),
      privateStore: PrivateStore(root: directory.appendingPathComponent("state")),
      client: StubAgentsCLI(agentsData: agentsArray))
    await model.connect()
    await model.load(ReadQuery(.agents))
    XCTAssertNil(model.assigneeAvailabilityWarning(for: "agent_founder"))
    XCTAssertNil(model.assigneeAvailabilityWarning(for: "agent_healthy"))
    XCTAssertTrue(
      model.assigneeAvailabilityWarning(for: "agent_offline")?.contains("offline") == true)
    XCTAssertTrue(
      model.assigneeAvailabilityWarning(for: "agent_paused")?.contains("manual mode") == true)

    let actor = try AgentSnapshot(
      .object([
        "id": .string("agent_founder"), "name": .string("Founder"),
        "founder": .bool(true), "active": .bool(true), "mode": .string("manual"),
        "revision": .integer(1),
      ]))
    let binding = try IdentityBinding(
      .object([
        "instance_id": .string("inst_1"), "agent_id": .string("agent_founder"),
        "device_id": .string("dev_1"), "generation": .integer(1),
      ]))
    var priorTurn = ChatTurn(
      userPrompt: "Looks like Agent2 is offline",
      provider: "antigravity", model: "gemini-4-neon-high", state: .cancelled,
      actions: [
        ChatActionRecord(
          step: 1, category: "shell", summary: "Run shell: inspect agent2", state: "succeeded",
          detail: .object(["stdout": .string("PRIOR_TURN_STDOUT_EVIDENCE_031121")]))
      ],
      assistantReply: "Checked logs")
    priorTurn.completedAt = 100
    let conv = ChatConversation(
      binding: binding, settings: .init(executable: "/bin/cli", configuration: "/cfg/a.json"),
      provider: "antigravity", model: "gemini-4-neon-high", turns: [priorTurn])
    let prompt = try FounderChatPrompt.build(
      actor: actor, uiSnapshot: .object([:]), availableCommands: ["status"],
      conversation: conv, currentPrompt: "Continue", stepObservations: [])
    XCTAssertTrue(
      prompt.contains("PRIOR_TURN_STDOUT_EVIDENCE_031121"),
      "Continue turn must retain sanitized action details from the preceding turn.")
  }
}
