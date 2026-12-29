#if os(macOS)
  import Foundation
  import XCTest

  @testable import FoundationCore

  @MainActor
  final class FounderInstallationTests: XCTestCase {
    private let approved = FoundationUpdateSnapshot(
      server: .init(
        id: "server", name: "Foundation", platform: "linux-amd64", version: "1.2.3",
        commit: "new", phase: "verified"),
      founder: .init(
        id: "founder", name: "Founder", platform: "darwin-arm64", version: "1.2.2",
        commit: "old", phase: "separate", needsUpdate: true),
      workers: [], latestVersion: "1.2.3", latestCommit: "new", state: .ready)
    private let verified =
      #"{"phase":"verified","message":"OK","version":"1.2.3","commit":"new","official_rollbacks":1,"protected_archives":0,"current_rollback":true}"#
      + "\n"
    private var phases: [String] = []

    // A real child owns the exit status. Keep a separate writer in this
    // process when simulating a launch where stdout survives the child.
    private func observe(
      _ output: String, mode: FounderInstallation.Mode = .apply, keepWriter: Bool = false,
      ending: String = "exit 0"
    ) async throws -> FounderInstallation.Report {
      let pipe = Pipe()
      let reader = try FounderInstallation.ProgressReader(pipe.fileHandleForReading)
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/bin/sh")
      child.arguments = ["-c", #"printf '%s' "$1"; "# + ending, "fixture", output]
      child.standardInput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      let writer = pipe.fileHandleForWriting
      if keepWriter {
        child.standardOutput = writer
      } else {
        child.standardOutput = pipe
      }
      try child.run()
      // Release a blocked test if a regression starts waiting for EOF again.
      let safeguard = Task.detached {
        try await Task.sleep(for: .seconds(5))
        try? writer.close()
      }
      defer {
        safeguard.cancel()
        try? writer.close()
      }
      return try await reader.report(from: child, approved: approved, mode: mode) { phase in
        self.phases.append(phase)
      }
    }

    func testVerifiedReceiptReturnsAfterExactChildExitWithoutEOF() async throws {
      let start = ContinuousClock.now
      let result = try await observe(
        #"{"phase":"verifying","message":"Checking"}"# + "\n" + verified, keepWriter: true)
      XCTAssertLessThan(start.duration(to: .now), .seconds(3))
      XCTAssertEqual(phases, ["verifying", "verified"])
      XCTAssertEqual(result.commit, approved.latestCommit)
    }

    func testClosedOutputCannotHideLaterHelperFailure() async throws {
      do {
        _ = try await observe(verified, ending: "exec 1>&-; /bin/sleep 0.3; exit 7")
        XCTFail("The receipt alone cannot establish successful exit")
      } catch is CLIFailure {
        XCTAssertEqual(phases, ["verified"])
      }
    }

    func testReceiptIsRequiredEvenWhenHelperExitedSuccessfully() async throws {
      for output in [
        "", String(verified.dropLast()), verified + verified, verified + "unparsed",
        verified.replacingOccurrences(of: "new", with: "wrong"),
        verified.replacingOccurrences(of: "true", with: "false"),
      ] {
        do {
          _ = try await observe(output, mode: .status, keepWriter: true)
          XCTFail("Accepted missing or invalid evidence")
        } catch is CLIFailure {}
      }
    }

    func testPrecheckAcceptsReadyWithoutAReleaseReceipt() async throws {
      let result = try await observe(
        #"{"phase":"ready","message":"Ready"}"# + "\n", mode: .precheck)
      XCTAssertEqual(result.phase, "ready")
    }
  }
#endif
