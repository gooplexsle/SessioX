import Foundation

public actor AppServerClient: AppServerRequesting {
    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeout: Task<Void, Never>
    }

    public nonisolated let notifications: AsyncStream<AppServerNotification>
    private let notificationSink: AsyncStream<AppServerNotification>.Continuation
    private let executable: URL
    private let home: URL
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var stderr: FileHandle?
    private var readerTask: Task<Void, Never>?
    private var startupTask: Task<Void, Error>?
    private var pending: [Int: PendingRequest] = [:]
    private var nextID = 0
    private var generation = UUID()
    private var initialized = false

    public init(executable: URL, home: URL) {
        self.executable = executable
        self.home = home
        let stream = AsyncStream<AppServerNotification>.makeStream(bufferingPolicy: .bufferingNewest(512))
        notifications = stream.stream
        notificationSink = stream.continuation
    }

    public func request(method: String, params: JSONValue = .object([:])) async throws -> JSONValue {
        try await connect()
        return try await sendRequest(method: method, params: params)
    }

    public func disconnect() {
        generation = UUID()
        startupTask?.cancel()
        startupTask = nil
        initialized = false
        readerTask?.cancel()
        readerTask = nil
        output?.readabilityHandler = nil
        stderr?.readabilityHandler = nil
        try? input?.close()
        try? output?.close()
        try? stderr?.close()
        input = nil
        output = nil
        stderr = nil
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        failPending(AppServerFailure(message: "Codex App Server 连接已关闭。"))
    }

    private func connect() async throws {
        if initialized { return }
        if let startupTask { return try await startupTask.value }
        let currentGeneration = UUID()
        generation = currentGeneration
        let task = Task { try await self.startAndInitialize(generation: currentGeneration) }
        startupTask = task
        do {
            try await task.value
            guard generation == currentGeneration else { throw CancellationError() }
            startupTask = nil
        } catch {
            if generation == currentGeneration { disconnect() }
            throw error
        }
    }

    private func startAndInitialize(generation currentGeneration: UUID) async throws {
        try Task.checkCancellation()
        guard generation == currentGeneration else { throw CancellationError() }
        let child = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        child.executableURL = executable
        child.arguments = ["app-server", "--listen", "stdio://"]
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = home.path
        environment["PATH"] =
            executable.deletingLastPathComponent().path
            + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
        child.environment = environment
        child.standardInput = stdinPipe
        child.standardOutput = stdoutPipe
        child.standardError = stderrPipe
        let incoming = AsyncStream<Data>.makeStream()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                incoming.continuation.finish()
            } else {
                incoming.continuation.yield(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        process = child
        input = stdinPipe.fileHandleForWriting
        output = stdoutPipe.fileHandleForReading
        stderr = stderrPipe.fileHandleForReading
        readerTask = Task { [weak self] in
            var framer = JSONRPCFramer()
            do {
                for await data in incoming.stream {
                    guard !Task.isCancelled else { return }
                    for message in try framer.append(data) {
                        await self?.receive(message, generation: currentGeneration)
                    }
                }
                await self?.connectionEnded(generation: currentGeneration)
            } catch { await self?.connectionEnded(generation: currentGeneration, error: error) }
        }
        try child.run()
        _ = try await sendRequest(
            method: "initialize",
            params: .object([
                "clientInfo": .object([
                    "name": .string("codex_sessions"), "title": .string("SessioX"),
                    "version": .string(
                        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                            ?? "development"),
                ]),
                "capabilities": .object(["experimentalApi": .bool(false)]),
            ]))
        try Task.checkCancellation()
        guard generation == currentGeneration else { throw CancellationError() }
        try write(.object(["method": .string("initialized")]))
        initialized = true
    }

    private func sendRequest(method: String, params: JSONValue) async throws -> JSONValue {
        nextID += 1
        let identifier = nextID
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    await self?.expire(identifier)
                }
                pending[identifier] = PendingRequest(continuation: continuation, timeout: timeout)
                do {
                    try write(
                        .object(["id": .number(Double(identifier)), "method": .string(method), "params": params]))
                } catch {
                    if let request = pending.removeValue(forKey: identifier) {
                        request.timeout.cancel()
                        request.continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancel(identifier) }
        }
    }

    private func write(_ message: JSONValue) throws {
        guard let input, process?.isRunning == true else { throw AppServerFailure(message: "Codex App Server 尚未连接。") }
        var data = try JSONEncoder().encode(message)
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func receive(_ message: JSONValue, generation currentGeneration: UUID) {
        guard generation == currentGeneration else { return }
        if let method = message["method"].string {
            if message["id"] != .null {
                try? write(
                    .object([
                        "id": message["id"],
                        "error": .object([
                            "code": .number(-32601),
                            "message": .string("This history viewer does not handle server requests."),
                        ]),
                    ]))
            } else {
                notificationSink.yield(AppServerNotification(method: method, params: message["params"]))
            }
            return
        }
        guard let number = message["id"].number, number.isFinite, number.rounded(.towardZero) == number,
            number >= 0, number < Double(Int.max),
            let request = pending.removeValue(forKey: Int(number))
        else { return }
        request.timeout.cancel()
        if message["error"] != .null {
            let code = message["error"]["code"].number.flatMap { value -> Int? in
                guard value.isFinite, value >= Double(Int.min), value < Double(Int.max) else { return nil }
                return Int(value)
            }
            request.continuation.resume(
                throwing: AppServerFailure(code: code, message: message["error"]["message"].string ?? "Codex API 请求失败。")
            )
        } else {
            request.continuation.resume(returning: message["result"])
        }
    }

    private func connectionEnded(generation currentGeneration: UUID, error: Error? = nil) {
        guard generation == currentGeneration else { return }
        let reason = error?.localizedDescription ?? "Codex App Server 已断开。请手动刷新以重新连接。"
        disconnect()
        notificationSink.yield(
            AppServerNotification(method: "connection/closed", params: .object(["message": .string(reason)])))
    }

    private func expire(_ identifier: Int) {
        guard let request = pending.removeValue(forKey: identifier) else { return }
        request.continuation.resume(throwing: AppServerFailure(message: "Codex API 请求超时。请检查 CLI 配置后重试。"))
    }

    private func cancel(_ identifier: Int) {
        guard let request = pending.removeValue(forKey: identifier) else { return }
        request.timeout.cancel()
        request.continuation.resume(throwing: CancellationError())
    }

    private func failPending(_ error: Error) {
        let requests = Array(pending.values)
        pending.removeAll()
        for request in requests {
            request.timeout.cancel()
            request.continuation.resume(throwing: error)
        }
    }
}
