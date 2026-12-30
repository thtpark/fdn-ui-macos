import Darwin
import Foundation

public enum ObservationEvent: Sendable {
  case snapshot(ReadQuery, CLIResponse)
  case failure(ReadQuery?, CLIFailure)
  case connection(Bool)
}

#if os(macOS)
  public actor ObserverSession {
    private let settings: ConnectionSettings
    private var child: ObserverChild?
    private var generation = UUID()
    private var ready = false
    private var readyWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var pending: [String: CheckedContinuation<CLIResponse, any Error>] = [:]
    private var reader: Task<Void, Never>?
    private var listener: AsyncThrowingStream<ObservationEvent, any Error>.Continuation?
    private var subscriptions = Set<ReadQuery>()
    private var sendQueue: [(String, Data)] = []
    private var writer: Task<Void, Never>?

    public init(settings: ConnectionSettings) { self.settings = settings }
    public var started: Bool { child != nil }

    public func events() -> AsyncThrowingStream<ObservationEvent, any Error> {
      listener?.finish()
      return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(512)) { continuation in
        listener = continuation
        continuation.yield(.connection(ready))
      }
    }

    public func query(_ query: ReadQuery) async throws -> CLIResponse {
      _ = try query.arguments()
      let response = try await request(op: "get", query: query)
      try query.validate(response.data)
      return response
    }

    public func subscribe(_ queries: [ReadQuery]) async throws {
      let distinct = Array(Set(queries.filter(\.subscribable)))
      guard distinct.count <= 32 else {
        throw CLIFailure.invalid("At most 32 visible resources can be observed.")
      }
      subscriptions = Set(distinct)
      _ = try await request(op: "subscribe", queries: distinct)
    }

    public func close() async {
      let owned = child
      generation = UUID()
      child = nil
      ready = false
      reader?.cancel()
      reader = nil
      writer?.cancel()
      writer = nil
      sendQueue.removeAll()
      owned?.stop()
      let failure = CLIFailure(
        code: "cancelled", message: "Local observation closed; no write was retried.")
      for waiter in readyWaiters.values { waiter.resume(throwing: failure) }
      readyWaiters.removeAll()
      for waiter in pending.values { waiter.resume(throwing: failure) }
      pending.removeAll()
      listener?.finish()
      listener = nil
      subscriptions.removeAll()
      if let owned { await Task.detached { owned.waitForExit() }.value }
    }

    private func start() async throws {
      try Task.checkCancellation()
      if child == nil {
        let token = UUID()
        generation = token
        let owned = try ObserverChild(settings: settings)
        child = owned
        reader = Task { [weak self] in
          do {
            for try await data in owned.lines {
              try Task.checkCancellation()
              await self?.receive(data, token: token)
            }
            await self?.fail(
              CLIFailure(
                code: "unavailable",
                message: "The CLI observer closed. Reconnect to revalidate visible resources."),
              token: token)
          } catch {
            if !Task.isCancelled {
              await self?.fail(
                (error as? CLIFailure)
                  ?? CLIFailure(code: "transport", message: error.localizedDescription),
                token: token)
            }
          }
        }
        do { try owned.launch() } catch {
          fail(
            (error as? CLIFailure) ?? .init(code: "transport", message: error.localizedDescription),
            token: token)
          throw error
        }
        Task { [weak self] in
          do { try await Task.sleep(for: .seconds(15)) } catch { return }
          await self?.expireStartup(token)
        }
      }
      if ready { return }
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { readyWaiters[id] = $0 }
      } onCancel: {
        Task { await self.cancelReady(id) }
      }
    }

    private func request(op: String, query: ReadQuery? = nil, queries: [ReadQuery]? = nil)
      async throws -> CLIResponse
    {
      try await start()
      try Task.checkCancellation()
      guard pending.count < 32, let child else {
        throw CLIFailure(code: "unavailable", message: "Observer request budget exceeded.")
      }
      let id = "read_" + UUID().uuidString.lowercased()
      var object: [String: JSONValue] = ["id": .string(id), "op": .string(op)]
      if let query {
        object["query"] = try JSONDecoder().decode(
          JSONValue.self, from: JSONEncoder().encode(query))
      }
      if let queries {
        object["queries"] = try JSONDecoder().decode(
          JSONValue.self, from: JSONEncoder().encode(queries))
      }
      let bytes = try JSONValue.object(object).encoded() + Data([10])
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          pending[id] = continuation
          enqueue(id: id, data: bytes, child: child)
          Task {
            do { try await Task.sleep(for: .seconds(32)) } catch { return }
            self.cancelRequest(id, timeout: true)
          }
        }
      } onCancel: {
        Task { await self.cancelRequest(id, timeout: false) }
      }
    }

    private func receive(_ data: Data, token: UUID) {
      guard token == generation else { return }
      do {
        let frame = try JSONDecoder().decode(JSONValue.self, from: data)
        guard frame["protocol"]?.integer == 1, let type = frame["type"]?.string else {
          do { _ = try CLIResponse.decode(data) } catch { throw error }
          throw CLIFailure.protocolError("This CLI does not implement observer protocol 1.")
        }

        let fault: CLIFailure?
        if let error = frame["error"], error != .null {
          fault = try JSONDecoder().decode(CLIFailure.self, from: error.encoded())
        } else {
          fault = nil
        }
        switch type {
        case "ready":
          guard frame["data"]?["api_version"]?.integer == 2,
            frame["data"]?["schema_version"]?.integer == 2
          else {
            throw CLIFailure.protocolError("Incompatible observer application contract.")
          }
          ready = true
          for waiter in readyWaiters.values { waiter.resume() }
          readyWaiters.removeAll()
          yield(.connection(true))
          if !subscriptions.isEmpty, let child {
            let currentSubscriptions = Array(subscriptions)
            let subID = "read_" + UUID().uuidString.lowercased()
            if let encodedQueries = try? JSONDecoder().decode(
              JSONValue.self, from: JSONEncoder().encode(currentSubscriptions)),
              let subBytes = try? JSONValue.object([
                "id": .string(subID), "op": .string("subscribe"), "queries": encodedQueries,
              ]).encoded()
            {
              enqueue(id: subID, data: subBytes + Data([10]), child: child)
            }
          }
        case "result":
          guard let id = frame["id"]?.string, let waiter = pending.removeValue(forKey: id) else {
            return
          }
          if let fault {
            waiter.resume(throwing: fault)
          } else if let value = frame["data"] {
            waiter.resume(returning: CLIResponse(data: value, operationID: nil, warnings: []))
          } else {
            waiter.resume(throwing: CLIFailure.protocolError("Observer response omitted data."))
          }
        case "snapshot":
          guard let raw = frame["query"] else {
            throw CLIFailure.protocolError("Observer snapshot omitted its query.")
          }
          let query = try ReadQuery(observed: raw)
          guard subscriptions.contains(query) else { return }
          if let fault {
            yield(.failure(query, fault))
          } else if let value = frame["data"] {
            do {
              try query.validate(value)
              yield(.snapshot(query, CLIResponse(data: value, operationID: nil, warnings: [])))
            } catch {
              if [.identity, .status].contains(query.kind) { throw error }
              yield(
                .failure(
                  query,
                  (error as? CLIFailure) ?? .protocolError("Invalid observer snapshot payload.")))
            }
          } else {
            throw CLIFailure.protocolError("Observer snapshot omitted data.")
          }
        case "connection":
          if let fault {
            yield(.failure(nil, fault))
            yield(.connection(false))
          } else {
            yield(.connection(frame["data"]?["live"]?.boolean == true))
          }
        default: throw CLIFailure.protocolError("Unknown observer frame type.")
        }
      } catch {
        fail((error as? CLIFailure) ?? .protocolError("Malformed observer frame."), token: token)
      }
    }

    private func enqueue(id: String, data: Data, child: ObserverChild) {
      sendQueue.append((id, data))
      guard writer == nil else { return }
      let token = generation
      writer = Task {
        while !sendQueue.isEmpty && token == generation && !Task.isCancelled {
          let next = sendQueue.removeFirst()
          do { try await Task.detached { try child.write(next.1) }.value } catch {
            fail(
              (error as? CLIFailure)
                ?? .init(code: "transport", message: error.localizedDescription),
              token: token)
            break
          }
        }
        if token == generation { writer = nil }
      }
    }

    private func yield(_ event: ObservationEvent) {
      if let result = listener?.yield(event), case .dropped = result {
        fail(
          .init(
            code: "unavailable",
            message: "UI observation queue filled. Reconnect for a fresh snapshot."),
          token: generation)
      }
    }
    private func fail(_ failure: CLIFailure, token: UUID) {
      guard generation == token else { return }
      generation = UUID()
      ready = false
      reader?.cancel()
      reader = nil
      writer?.cancel()
      writer = nil
      child?.stop()
      child = nil
      sendQueue.removeAll()
      for waiter in readyWaiters.values { waiter.resume(throwing: failure) }
      readyWaiters.removeAll()
      for waiter in pending.values { waiter.resume(throwing: failure) }
      pending.removeAll()
      listener?.finish(throwing: failure)
      listener = nil
    }
    private func failRequest(_ id: String, failure: CLIFailure) {
      pending.removeValue(forKey: id)?.resume(throwing: failure)
    }
    private func cancelReady(_ id: UUID) {
      readyWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
    private func expireStartup(_ token: UUID) {
      if token == generation && !ready {
        fail(.init(code: "unavailable", message: "CLI observer startup timed out."), token: token)
      }
    }
    private func cancelRequest(_ id: String, timeout: Bool) {
      guard let waiter = pending.removeValue(forKey: id) else { return }
      waiter.resume(
        throwing: CLIFailure(
          code: timeout ? "unavailable" : "cancelled",
          message: timeout ? "Observer read timed out." : "Observer read cancelled."))
      if let child {
        do {
          let data =
            try JSONValue.object(["id": .string(id), "op": .string("cancel")]).encoded()
            + Data([10])
          enqueue(id: id, data: data, child: child)
        } catch {
          fail(
            (error as? CLIFailure) ?? .protocolError("Could not encode read cancellation."),
            token: generation)
        }
      }
    }
  }

  // Pipe I/O and process ownership are protected independently; no main-thread waits.
  private final class ObserverChild: @unchecked Sendable {
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let process = Process()
    private let input = Pipe(), output = Pipe(), diagnostic = Pipe()
    private var stopped = false
    private var launched = false
    private let drained = DispatchGroup()
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    let lines: AsyncThrowingStream<Data, any Error>

    init(settings: ConnectionSettings) throws {
      let pair = AsyncThrowingStream<Data, any Error>.makeStream(
        bufferingPolicy: .bufferingOldest(512))
      lines = pair.stream
      continuation = pair.continuation
      let invocation = try Invocation(settings: settings, command: ["observe"])
      process.executableURL = URL(fileURLWithPath: settings.executable)
      process.arguments = invocation.arguments
      process.environment = ProcessInfo.processInfo.environment
      process.standardInput = input
      process.standardOutput = output
      process.standardError = diagnostic
      let descriptor = input.fileHandleForWriting.fileDescriptor
      guard fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0,
        fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0
      else {
        throw CLIFailure(
          code: "transport", message: "Could not initialize the observer's protected input pipe.")
      }
    }

    func launch() throws {
      lock.lock()
      do {
        try process.run()
        launched = true
        lock.unlock()
      } catch {
        lock.unlock()
        throw CLIFailure(
          code: "transport",
          message: "Could not launch local observer: \(error.localizedDescription)"
        )
      }
      drained.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        defer { self.drained.leave() }
        var buffer = Data()
        do {
          while true {
            let chunk = try self.readChunk(self.output.fileHandleForReading)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
              let line = Data(buffer[..<end])
              buffer.removeSubrange(...end)
              guard line.count <= 16 * 1024 * 1024 else {
                throw CLIFailure.protocolError("Observer frame exceeded 16 MiB.")
              }
              if !line.isEmpty, case .dropped = self.continuation.yield(line) {
                throw CLIFailure(
                  code: "unavailable", message: "Observer frame queue overflow; resynchronize.")
              }
            }
            guard buffer.count <= 16 * 1024 * 1024 else {
              throw CLIFailure.protocolError("Observer frame exceeded 16 MiB.")
            }
          }
          guard buffer.isEmpty else {
            throw CLIFailure.protocolError("Observer ended inside a JSON frame.")
          }
        } catch {
          self.continuation.finish(throwing: error)
          self.stop()
        }
      }
      drained.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        defer { self.drained.leave() }
        do {
          while true {
            let chunk = try self.readChunk(self.diagnostic.fileHandleForReading)
            if chunk.isEmpty { break }
          }
        } catch {
          self.continuation.finish(throwing: error)
          self.stop()
        }
      }
      DispatchQueue.global().async {
        self.process.waitUntilExit()
        self.drained.wait()
        self.continuation.finish()
      }
    }

    private func readChunk(_ handle: FileHandle) throws -> Data {
      var bytes = [UInt8](repeating: 0, count: 8192)
      while true {
        let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
        if count >= 0 { return Data(bytes.prefix(count)) }
        if errno == EINTR { continue }
        throw CLIFailure(code: "transport", message: "Observer output pipe could not be read.")
      }
    }

    func write(_ data: Data) throws {
      guard data.count <= 1_048_576 else {
        throw CLIFailure.invalid("Observer input exceeded 1 MiB.")
      }
      writeLock.lock()
      defer { writeLock.unlock() }
      let deadline = Date().addingTimeInterval(5)
      try data.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
          lock.lock()
          let closed = stopped
          lock.unlock()
          guard !closed else { throw CLIFailure(code: "cancelled", message: "Observer closed.") }
          let count = Darwin.write(
            input.fileHandleForWriting.fileDescriptor, base.advanced(by: offset),
            bytes.count - offset
          )
          if count > 0 {
            offset += count
            continue
          }
          if errno == EINTR { continue }
          if errno == EAGAIN && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
            continue
          }
          throw CLIFailure(
            code: "transport", message: "Observer input pipe failed or exceeded its write deadline."
          )
        }
      }
    }
    func stop() {
      lock.lock()
      if stopped {
        lock.unlock()
        return
      }
      stopped = true
      if launched && process.isRunning { process.terminate() }
      lock.unlock()
      DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
        guard let self else { return }
        self.lock.lock()
        if self.launched && self.process.isRunning {
          _ = Darwin.kill(self.process.processIdentifier, SIGKILL)
        }
        self.lock.unlock()
      }
    }
    func waitForExit() {
      lock.lock()
      let running = launched
      lock.unlock()
      if running {
        process.waitUntilExit()
        drained.wait()
      }
      writeLock.lock()
      do { try input.fileHandleForWriting.close() } catch { continuation.finish(throwing: error) }
      writeLock.unlock()
    }
  }
#endif
