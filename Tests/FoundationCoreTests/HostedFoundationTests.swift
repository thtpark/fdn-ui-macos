#if os(macOS)
  import Foundation
  import XCTest

  @testable import FoundationCore

  private actor VersionRunner: ProcessRunning {
    private var replies: [JSONValue]
    private(set) var commands: [[String]] = []

    init(_ replies: [JSONValue]) { self.replies = replies }

    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
    {
      let prefix = ["--json", "--non-interactive", "--timeout", "12", "--config", "/fixture.json"]
      guard invocation.arguments.starts(with: prefix),
        invocation.settings.executable == "/agent-cli",
        invocation.input.isEmpty, !invocation.streaming, onLine == nil, !replies.isEmpty
      else { throw CLIFailure.invalid("Sensitive fixture details.") }
      commands.append(Array(invocation.arguments.dropFirst(prefix.count)))
      let response = JSONValue.object([
        "ok": .bool(true), "warnings": .array([]), "data": replies.removeFirst(),
      ])
      return try ProcessOutput(stdout: response.encoded(), exitStatus: 0)
    }
  }

  @MainActor
  final class HostedFoundationTests: XCTestCase {
    private let identity = JSONValue.object([
      "instance_id": .string("instance"), "agent_id": .string("owner"),
      "device_id": .string("mac"), "generation": .integer(2), "state": .string("active"),
    ])
    private let owner = JSONValue.object([
      "id": .string("owner"), "active": .bool(true), "founder": .bool(true),
    ])
    private let id = "product_" + String(repeating: "a", count: 32)
    private var product: JSONValue {
      .object([
        "id": .string(id), "kind": .string("foundation"), "provenance": .string("fork"),
        "project_id": .string("project"), "repository_id": .string("repo"),
      ])
    }

    private func reader(_ runner: VersionRunner) throws -> HostedFoundation {
      try HostedFoundation(
        settings: .init(executable: "/agent-cli", configuration: "/fixture.json"),
        binding: IdentityBinding(identity), runner: runner)
    }

    private func page(_ items: [JSONValue], next: String? = nil) -> JSONValue {
      var fields = ["items": JSONValue.array(items)]
      if let next { fields["next_cursor"] = .string(next) }
      return .object(fields)
    }

    private func release(
      _ version: String, revoked: Bool = false, instance: String = "instance", source: String = "a"
    ) -> JSONValue {
      let releaseID = "release_" + version + source
      return .object([
        "id": .string(releaseID), "revoked": .bool(revoked), "key_id": .string("key"),
        "signature": .string("fixture"),
        "manifest": .object([
          "format_version": .integer(1), "kind": .string("foundation"),
          "instance_id": .string(instance), "project_id": .string("project"),
          "product_id": .string(id), "release_id": .string(releaseID), "version": .string(version),
          "source": .object([
            "repository_id": .string("repo"),
            "commit": .string(String(repeating: source, count: 40)),
          ]),
        ]),
      ])
    }

    func testDoctorDoesNotContactGitHubOrTheReleaseCatalog() async throws {
      let runner = VersionRunner([
        identity, owner,
        .object([
          "agent_id": .string("owner"), "tls_and_authentication": .string("verified"),
          "service": .object(["version": .string("0.3.92")]),
        ]), identity,
      ])
      let version = try await reader(runner).runningVersion()
      XCTAssertEqual(version, "0.3.92")
      let commands = await runner.commands
      XCTAssertEqual(
        commands,
        [
          ["agent", "identity"], ["agent", "show", "owner"], ["doctor"], ["agent", "identity"],
        ])
    }

    func testLatestStableHostedVersionAcrossUnorderedPages() async throws {
      let runner = VersionRunner([
        identity, owner,
        page([.object(["kind": .string("cli")])], next: "products"), page([product]),
        page([release("0.4.0", revoked: true), release("0.3.9")], next: "more"),
        page([release("1.0.0-dev"), release("0.3.10"), release("0.2.4")]), identity,
      ])
      let version = try await reader(runner).hostedVersion()
      XCTAssertEqual(version, "0.3.10")
      let commands = await runner.commands
      XCTAssertEqual(
        Array(commands.dropFirst(2).prefix(4)),
        [
          ["software", "list", "--limit", "50"],
          ["software", "list", "--limit", "50", "--cursor", "products"],
          ["release", "list", "--product", id, "--limit", "50"],
          ["release", "list", "--product", id, "--limit", "50", "--cursor", "more"],
        ])
    }

    func testNoHostedProductOrNoActiveStableRelease() async throws {
      for data in [[page([])], [page([product]), page([release("1.0.0", revoked: true)])]] {
        let observed = try await reader(VersionRunner([identity, owner] + data + [identity]))
          .hostedVersion()
        XCTAssertNil(observed)
      }
    }

    func testRejectsAmbiguityOrIncompleteCatalogWithoutLeakingCLIErrors() async throws {
      for data in [
        [page([product, product])],
        [page([product]), page([release("1.2.3", instance: "other")])],
        [page([product]), page([release("1.2.3"), release("1.2.3", source: "b")])],
        [page([product], next: "loop"), page([], next: "loop")],
        [page([product], next: "--unexpected input")],
        [],
      ] {
        do {
          _ = try await reader(VersionRunner([identity, owner] + data + [identity])).hostedVersion()
          XCTFail("Accepted an ambiguous or incomplete catalog")
        } catch let error as CLIFailure {
          XCTAssertFalse(error.message.contains("Sensitive"))
        }
      }
    }

    func testRejectsNonFounderAndIdentityDrift() async throws {
      let worker = JSONValue.object([
        "id": .string("owner"), "active": .bool(true), "founder": .bool(false),
      ])
      var changed = try XCTUnwrap(identity.object)
      changed["generation"] = .integer(3)
      for data in [[identity, worker], [identity, owner, page([]), .object(changed)]] {
        do {
          _ = try await reader(VersionRunner(data)).hostedVersion()
          XCTFail("Accepted an unbound version")
        } catch let error as CLIFailure {
          XCTAssertEqual(error.code, "permission-denied")
        }
      }
    }
  }
#endif
