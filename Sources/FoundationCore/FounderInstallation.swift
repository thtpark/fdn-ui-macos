#if os(macOS)
  import Darwin
  import Foundation

  // The Founder cannot send a delegated upgrade request to itself. Only this
  // app's bundled native helper may handle the local, signed part of the update.
  struct FounderInstallation: Sendable {
    enum Mode: String, Sendable { case precheck, apply, status }
    struct Report: Decodable, Sendable {
      let phase: String
      let message: String
      let version, commit: String?
      let official_rollbacks, protected_archives: Int?
      let current_rollback: Bool?

      func validate(for approved: FoundationUpdateSnapshot, mode: Mode) throws {
        guard phase != "failed" else {
          let safe = message.count <= 220 && !message.contains("/") && !message.contains("\n")
          throw CLIFailure.invalid(
            safe ? message : "The local Founder check failed. Check the original receipt.")
        }
        if mode == .precheck && phase == "ready" { return }
        guard mode != .precheck, phase == "verified", version == approved.latestVersion,
          commit == approved.latestCommit, current_rollback == true, official_rollbacks == 1,
          let protected_archives, (0...1023).contains(protected_archives)
        else {
          throw CLIFailure.protocolError("The Founder installation or its rollback is unconfirmed.")
        }
      }
    }

    let binding: IdentityBinding
    let settings: ConnectionSettings

    static var executable: URL? {
      let file = Bundle.main.bundleURL.appendingPathComponent(
        "Contents/Helpers/FoundationFounderUpdate")
      var info = stat()
      guard file.resolvingSymlinksInPath().path == file.path, lstat(file.path, &info) == 0,
        info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
        info.st_uid == getuid() || info.st_uid == 0, info.st_mode & 0o022 == 0,
        access(file.path, X_OK) == 0
      else { return nil }
      return file
    }

    func run(
      _ mode: Mode, approved: FoundationUpdateSnapshot,
      onPhase: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> Report {
      guard let executable = Self.executable, !settings.configuration.isEmpty,
        approved.founder.id == binding.agentID, approved.server.id == binding.instanceID,
        mode != .apply
          || (approved.server.version == approved.latestVersion
            && approved.server.commit == approved.latestCommit)
      else {
        throw CLIFailure.invalid(
          "Check the enrolled Founder installation and the signed Mac updater.")
      }
      try settings.validate()
      let args =
        [
          "--mode", mode.rawValue, "--config", settings.configuration,
          "--instance", binding.instanceID, "--founder", binding.agentID,
          "--generation", String(binding.generation), "--from-version", approved.founder.version,
          "--from-commit", approved.founder.commit, "--version", approved.latestVersion,
          "--commit", approved.latestCommit,
        ] + (approved.automaticWorkers == true ? ["--server-only"] : [])
      // A service restart may outlive the sheet or CLI observer. Never time out
      // or terminate a native installation in response to view cancellation.
      return try await Task.detached(priority: .userInitiated) {
        let pipe = Pipe()
        let child = Process()
        child.executableURL = executable
        child.arguments = args
        child.environment = [
          "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
          "HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(),
          "TMPDIR": NSTemporaryDirectory(), "LC_ALL": "C",
        ]
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.standardOutput = pipe
        let reader = try ProgressReader(pipe.fileHandleForReading)
        try child.run()
        return try await reader.report(
          from: child, approved: approved, mode: mode, onPhase: onPhase)
      }.value
    }

    // The launched helper owns the result. A copy of the pipe's write end can
    // outlive it, so EOF cannot be the signal to start checking for exit.
    struct ProgressReader {
      private let input: FileHandle

      init(_ input: FileHandle) throws {
        let fd = input.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
          throw CLIFailure.invalid("Could not open the Founder updater progress channel.")
        }
        self.input = input
      }

      func report(
        from child: Process, approved: FoundationUpdateSnapshot, mode: Mode,
        onPhase: @escaping @MainActor @Sendable (String) -> Void
      ) async throws -> Report {
        var chunk = [UInt8](repeating: 0, count: 8192)
        var buffer = Data()
        var size = 0
        var malformed = false
        var last: Report?
        while true {
          // Sample exit first. Even a helper that exits between two reads gets
          // a final drain, including any receipt queued just before it exited.
          let exited = !child.isRunning
          let count = Darwin.read(input.fileDescriptor, &chunk, chunk.count)
          if count <= 0 {
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno != EAGAIN { malformed = true }
            if exited { break }
            // A quiet or closed progress channel does not end an installation.
            try await Task.sleep(for: .milliseconds(150))
            continue
          }
          if count > 65_536 - size {
            malformed = true
            if exited { break }
            continue
          }
          size += count
          buffer.append(contentsOf: chunk.prefix(count))
          while let line = buffer.firstIndex(of: 10) {
            let bytes = Data(buffer[..<line])
            buffer.removeSubrange(...line)
            guard let item = try? JSONDecoder().decode(Report.self, from: bytes),
              ["checking", "ready", "preparing", "installing", "verifying", "verified", "failed"]
                .contains(item.phase),
              last?.phase != "failed", last?.phase != "verified", last?.phase != "ready"
            else {
              malformed = true
              continue
            }
            last = item
            await onPhase(item.phase)
          }
        }
        guard let last, buffer.isEmpty, !malformed else {
          throw CLIFailure.protocolError(
            "No confirmed Founder result. Check the original receipt before continuing.")
        }
        try last.validate(for: approved, mode: mode)
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
          throw CLIFailure.protocolError("The Founder updater stopped without a confirmed result.")
        }
        return last
      }
    }
  }
#endif
