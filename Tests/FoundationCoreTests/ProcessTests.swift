import Foundation
import XCTest

@testable import FoundationCore

private final class ReceivedLines: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [Data] = []
  func add(_ value: Data) {
    lock.lock()
    storage.append(value)
    lock.unlock()
  }
  var lines: [Data] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

@MainActor
final class ProcessTests: XCTestCase {
  private var directory: URL!
  override func setUp() async throws { try createFixture() }
  override func tearDown() async throws { try removeFixture() }
  private func createFixture() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FoundationProcessTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  private func removeFixture() throws { try FileManager.default.removeItem(at: directory) }
  private func fixture(_ script: String) throws -> ConnectionSettings {
    let url = directory.appendingPathComponent("fixture-cli")
    try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return .init(executable: url.path)
  }

  func testRealChildReceivesExactArgumentsAndEOFDelimitedStdin() async throws {
    let settings = try fixture("printf '%s\\n' \"$@\"\n/bin/cat")
    let body = Data(#"{"body":"spaces, 'quotes' and $(printf literal)"}"#.utf8)
    let invocation = try Invocation(
      settings: settings, command: ["message", "send", "--input", "-"], input: body)
    let result = try await NativeProcessRunner().run(invocation)
    XCTAssertEqual(result.exitStatus, 0)
    let output = try XCTUnwrap(String(data: result.stdout, encoding: .utf8))
    XCTAssertTrue(output.contains("--non-interactive\n"))
    XCTAssertTrue(output.hasSuffix(String(decoding: body, as: UTF8.self)))
  }

  func testRealWatchLinesAreEnvelopesNotRawEvents() async throws {
    let settings = try fixture(
      #"printf '%s\n' '{"ok":true,"data":{"items":[],"next_cursor":"one"},"warnings":[]}' '{"ok":true,"data":{"items":[],"next_cursor":"two"},"warnings":[]}'"#
    )
    let lines = ReceivedLines()
    let result = try await NativeProcessRunner().run(
      Invocation(settings: settings, command: ["watch"], streaming: true)
    ) { lines.add($0) }
    XCTAssertEqual(result.exitStatus, 0)
    XCTAssertEqual(lines.lines.count, 2)
    XCTAssertEqual(try CLIResponse.decode(lines.lines[1]).data["next_cursor"]?.string, "two")
  }

  func testCancellationKillsOnlyOwnedChildAndJoinsOutput() async throws {
    let marker = directory.appendingPathComponent("ready")
    let settings = try fixture("trap '' TERM\nprintf ready > '\(marker.path)'\nwhile :; do :; done")
    let task = Task {
      try await NativeProcessRunner().run(Invocation(settings: settings, command: ["status"]))
    }
    let deadline = Date().addingTimeInterval(3)
    while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    let started = ContinuousClock.now
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "cancelled") }
    XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(450))
    XCTAssertLessThan(started.duration(to: .now), .seconds(3))
  }

  func testEarlyChildExitCannotSendSIGPIPEToTheApp() async throws {
    let settings = try fixture("exit 2")
    do {
      _ = try await NativeProcessRunner().run(
        Invocation(
          settings: settings, command: ["message", "send", "--input", "-"],
          input: Data(repeating: 65, count: 500_000)))
      XCTFail("Expected an explicit input-pipe failure")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "transport") }
  }

  func testOutputCapsAndUnterminatedWatchAreVisibleFailures() async throws {
    for script in [
      "exec /usr/bin/head -c 16777217 /dev/zero", "exec /usr/bin/head -c 65537 /dev/zero >&2",
    ] {
      let settings = try fixture(script)
      do {
        _ = try await NativeProcessRunner().run(Invocation(settings: settings, command: ["status"]))
        XCTFail("Expected explicit limit failure")
      } catch { XCTAssertEqual((error as? CLIFailure)?.code, "incompatible") }
    }
    let settings = try fixture(#"printf '{"ok":true,"data":{},"warnings":[]}'"#)
    do {
      _ = try await NativeProcessRunner().run(
        Invocation(settings: settings, command: ["watch"], streaming: true))
      XCTFail("Expected incomplete-line failure")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "incompatible") }
  }

  func testDeadlineAndMissingExecutableDoNotReturnEmptySuccess() async throws {
    let settings = try fixture("exec /bin/sleep 20")
    do {
      _ = try await NativeProcessRunner().run(
        Invocation(settings: settings, command: ["status"], timeout: 1))
      XCTFail("Expected timeout")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "unavailable") }
    do {
      _ = try await NativeProcessRunner().run(
        Invocation(
          settings: .init(executable: directory.appendingPathComponent("missing").path),
          command: ["status"]))
      XCTFail("Expected launch failure")
    } catch { XCTAssertEqual((error as? CLIFailure)?.code, "transport") }
  }
}
