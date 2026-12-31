import Foundation

public protocol AgentCLI: Sendable {
  func query(_ query: ReadQuery) async throws -> CLIResponse
  func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse
  func watch(since: String?) async -> AsyncThrowingStream<JSONValue, any Error>
  func observations() async -> AsyncThrowingStream<ObservationEvent, any Error>
  func setSubscriptions(_ queries: [ReadQuery]) async throws
  func close() async
  func readOperations(_ request: OperationsRead) async throws -> CLIResponse
  func runRead(arguments: [String]) async throws -> CLIResponse
}

extension AgentCLI {
  public func readOperations(_ request: OperationsRead) async throws -> CLIResponse {
    try await runRead(arguments: request.arguments())
  }

  public func runRead(arguments: [String]) async throws -> CLIResponse {
    throw CLIFailure(
      code: "prerequisite",
      message: "Direct CLI read execution requires a local CLI adapter.")
  }
}

private actor PermitPool {
  private var available: Int
  private var waiters: [(UUID, CheckedContinuation<Void, any Error>)] = []
  init(_ count: Int) { available = count }

  func acquire() async throws {
    try Task.checkCancellation()
    if available > 0 {
      available -= 1
      return
    }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { waiters.append((id, $0)) }
    } onCancel: {
      Task { await self.cancel(id) }
    }
    if Task.isCancelled {
      release()
      throw CancellationError()
    }
  }
  private func cancel(_ id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return }
    waiters.remove(at: index).1.resume(throwing: CancellationError())
  }
  func release() {
    if waiters.isEmpty { available += 1 } else { waiters.removeFirst().1.resume() }
  }
}

#if os(macOS)
  public actor LocalCLI: AgentCLI {
    private let settings: ConnectionSettings
    private let runner: any ProcessRunning
    private let readers = PermitPool(4)
    private let writers = PermitPool(1)
    private let observer: ObserverSession

    public init(settings: ConnectionSettings, runner: any ProcessRunning = NativeProcessRunner()) {
      self.settings = settings
      self.runner = runner
      self.observer = ObserverSession(settings: settings)
    }

    public func query(_ query: ReadQuery) async throws -> CLIResponse {
      let direct = [
        .additionStatus, .assistanceStatus, .sharingStatus, .responsibility, .responsibilities,
      ].contains(query.kind)
      let offline = [.version, .help, .guides, .guide, .foundationHistory].contains(query.kind)
      let started = await observer.started
      if !direct && (!offline || started) {
        do {
          let response = try await observer.query(query)
          try query.validate(response.data)
          return response
        } catch let failure as CLIFailure
          where failure.code == "unavailable" || failure.code == "transport"
        {
          try Task.checkCancellation()
        }
      }
      let invocation = try Invocation(settings: settings, command: query.arguments())
      try await readers.acquire()
      do {
        let output = try await runner.run(invocation, onLine: nil)
        let response = try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)
        try query.validate(response.data)
        await readers.release()
        return response
      } catch {
        await readers.release()
        throw error
      }
    }

    public func observations() async -> AsyncThrowingStream<ObservationEvent, any Error> {
      await observer.events()
    }
    public func setSubscriptions(_ queries: [ReadQuery]) async throws {
      try await observer.subscribe(queries)
    }
    public func close() async { await observer.close() }

    public func runRead(arguments: [String]) async throws -> CLIResponse {
      guard try DirectCLICommand.classify(arguments: arguments) == .read else {
        throw CLIFailure.invalid("Only bounded read-only agent-cli commands may use runRead.")
      }
      return try await executeRead(arguments)
    }

    public func readOperations(_ request: OperationsRead) async throws -> CLIResponse {
      try await executeRead(request.arguments())
    }

    private func executeRead(_ arguments: [String]) async throws -> CLIResponse {
      let invocation = try Invocation(settings: settings, command: arguments)
      try await readers.acquire()
      do {
        let output = try await runner.run(invocation, onLine: nil)
        let response = try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)
        if let mapped = DirectCLICommand.equivalentReadQuery(arguments: arguments),
          [.modelOptions, .environment].contains(mapped.kind)
        {
          try mapped.validate(response.data)
        }
        await readers.release()
        return response
      } catch {
        await readers.release()
        throw error
      }
    }

    public func mutate(_ mutation: Mutation, operationID: String) async throws -> CLIResponse {
      try mutation.validate()
      guard !mutation.requiresProtectedTerminal else {
        throw CLIFailure.invalid(
          "This action requires the app's explicit protected human terminal, never captured JSON.")
      }
      let args = try mutation.arguments()
      let input = args.suffix(2) == ["--input", "-"] ? try mutation.stdinBody.encoded() : Data()
      let invocation = try Invocation(
        settings: settings, command: args, input: input, operationID: operationID,
        revision: mutation.revision)
      try await writers.acquire()
      do {
        let output = try await runner.run(invocation, onLine: nil)
        let response = try CLIResponse.decode(output.stdout, exitStatus: output.exitStatus)
        guard response.operationID == operationID else {
          throw CLIFailure.protocolError(
            "The write response belongs to a different operation. Preserve the original proposal.")
        }
        await writers.release()
        return response
      } catch {
        await writers.release()
        throw error
      }
    }

    public func watch(since: String?) -> AsyncThrowingStream<JSONValue, any Error> {
      let settings = self.settings
      let runner = self.runner
      return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(32)) { continuation in
        let task = Task {
          do {
            var args = ["watch", "--limit", "50"]
            if let since, !since.isEmpty { args += ["--since", since] }
            let invocation = try Invocation(
              settings: settings, command: args, timeout: 300, streaming: true)
            let output = try await runner.run(invocation) { line in
              do {
                let response = try CLIResponse.decode(line)
                try ReadQuery(.events).validate(response.data)
                if case .dropped = continuation.yield(response.data) {
                  continuation.finish(
                    throwing: CLIFailure(
                      code: "unavailable",
                      message:
                        "Public watch queue filled. Revalidate snapshots and replay from the last consumed cursor.",
                      retryable: true))
                }
              } catch { continuation.finish(throwing: error) }
            }
            if output.exitStatus != 0 && output.exitStatus != 130 {
              throw CLIFailure(
                code: "unavailable",
                message: "Public watch ended; visible snapshots need revalidation.", retryable: true
              )
            }
            continuation.finish()
          } catch { continuation.finish(throwing: error) }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }
  }
#endif
