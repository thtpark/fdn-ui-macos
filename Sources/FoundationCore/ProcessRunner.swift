#if os(macOS)
  import Darwin
  import Foundation

  public struct ProcessOutput: Sendable {
    public let stdout: Data
    public let exitStatus: Int32
    public init(stdout: Data, exitStatus: Int32) {
      self.stdout = stdout
      self.exitStatus = exitStatus
    }
  }

  public protocol ProcessRunning: Sendable {
    func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) async throws
      -> ProcessOutput
  }

  public struct NativeProcessRunner: ProcessRunning {
    public init() {}
    public func run(_ invocation: Invocation, onLine: (@Sendable (Data) -> Void)? = nil)
      async throws
      -> ProcessOutput
    {
      let execution = ProcessExecution(invocation: invocation, onLine: onLine)
      return try await withTaskCancellationHandler {
        try await Task.detached(priority: .userInitiated) { try execution.run() }.value
      } onCancel: {
        execution.stop(
          .init(
            code: "cancelled",
            message:
              "The app-owned CLI command was cancelled; a dispatched write may still have been accepted."
          ))
      }
    }
  }

  // Foundation.Process and pipe callbacks share only state protected by this lock.
  private final class ProcessExecution: @unchecked Sendable {
    private let lock = NSLock()
    private let invocation: Invocation
    private let onLine: (@Sendable (Data) -> Void)?
    private var process: Process?
    private var finished = false
    private var failure: CLIFailure?
    private var stdout = Data()
    private var stderrBytes = 0
    private var pendingLine = Data()

    init(invocation: Invocation, onLine: (@Sendable (Data) -> Void)?) {
      self.invocation = invocation
      self.onLine = onLine
    }

    func run() throws -> ProcessOutput {
      let child = Process()
      let output = Pipe()
      let diagnostic = Pipe()
      let input = Pipe()
      guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
        throw CLIFailure(
          code: "transport", message: "Could not protect the app-owned CLI input pipe from SIGPIPE."
        )
      }
      child.executableURL = URL(fileURLWithPath: invocation.settings.executable)
      child.arguments = invocation.arguments
      child.environment = ProcessInfo.processInfo.environment
      child.standardOutput = output
      child.standardError = diagnostic
      child.standardInput = input
      lock.lock()
      if let failure {
        lock.unlock()
        throw failure
      }
      process = child
      do { try child.run() } catch {
        finished = true
        lock.unlock()
        throw CLIFailure(
          code: "transport",
          message: "Could not launch the selected local CLI: \(error.localizedDescription)")
      }
      lock.unlock()

      let group = DispatchGroup()
      for (handle, isDiagnostic) in [
        (output.fileHandleForReading, false), (diagnostic.fileHandleForReading, true),
      ] {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
          defer { group.leave() }
          do {
            while let chunk = try handle.read(upToCount: 8192), !chunk.isEmpty {
              self.receive(chunk, diagnostic: isDiagnostic)
            }
            try handle.close()
          } catch {
            self.stop(
              .init(
                code: "transport",
                message: "The CLI output pipe failed: \(error.localizedDescription)"))
          }
        }
      }
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        defer { group.leave() }
        do {
          if !self.invocation.input.isEmpty {
            try input.fileHandleForWriting.write(contentsOf: self.invocation.input)
          }
          try input.fileHandleForWriting.close()
        } catch {
          self.stop(
            .init(
              code: "transport", message: "The CLI input pipe failed: \(error.localizedDescription)"
            ))
        }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + Double(invocation.timeout) + 2) {
        [weak self] in
        self?.stop(
          .init(
            code: "unavailable",
            message:
              "The local CLI exceeded its deadline. A dispatched write has an unknown outcome.",
            retryable: true))
      }
      child.waitUntilExit()
      group.wait()
      lock.lock()
      finished = true
      let result = stdout
      let lastLine = pendingLine
      let failed = failure
      lock.unlock()
      if let failed { throw failed }
      if invocation.streaming && !lastLine.isEmpty {
        throw CLIFailure.protocolError(
          "The watch ended with an incomplete JSON line; its cursor was not advanced.")
      }
      return ProcessOutput(
        stdout: result, exitStatus: child.terminationReason == .exit ? child.terminationStatus : 130
      )
    }

    private func receive(_ chunk: Data, diagnostic: Bool) {
      var lines: [Data] = []
      var limitFailure: CLIFailure?
      lock.lock()
      if failure != nil {
        lock.unlock()
        return
      }
      if diagnostic {
        stderrBytes += chunk.count
        if stderrBytes > 65_536 {
          limitFailure = .protocolError("CLI stderr exceeded the private 64 KiB limit.")
        }
      } else if stdout.count + chunk.count > 16 * 1024 * 1024 {
        limitFailure = .protocolError(
          "CLI output exceeded 16 MiB. Reduce the requested page; no truncated result was accepted."
        )
      } else {
        stdout.append(chunk)
        if invocation.streaming {
          pendingLine.append(chunk)
          while let newline = pendingLine.firstIndex(of: 10) {
            let line = Data(pendingLine[..<newline])
            pendingLine.removeSubrange(...newline)
            if !line.isEmpty { lines.append(line) }
          }
          if pendingLine.count > 1_048_576 || lines.contains(where: { $0.count > 1_048_576 }) {
            limitFailure = .protocolError("A watch envelope exceeded 1 MiB.")
          }
        }
      }
      lock.unlock()
      if let limitFailure {
        stop(limitFailure)
        return
      }
      for line in lines { onLine?(line) }
    }

    func stop(_ reason: CLIFailure) {
      lock.lock()
      guard !finished, failure == nil else {
        lock.unlock()
        return
      }
      failure = reason
      let child = process
      if let child, child.isRunning { child.terminate() }
      lock.unlock()
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self, weak child] in
        guard let self, let child else { return }
        self.lock.lock()
        if !self.finished && child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        self.lock.unlock()
      }
    }
  }
#endif
