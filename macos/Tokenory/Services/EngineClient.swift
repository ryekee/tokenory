// [INPUT]: Native requests and the bundled worker's JSON lines.
// [OUTPUT]: Ordered diagnostics, recoverable startup timeouts, writer contention, directly decoded typed replies, per-record rates, complete device snapshots, annual recap queries, events and operation-specific timeout diagnostics.
// [POS]: Both child processes inherit the same allocator policy. Only the latest statistics connection can forward reads and manual scans.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation
import OSLog

actor EngineClient {
    private static let logger = Logger(subsystem: "ee.ryek.tokenory", category: "EngineIPC")

    // Route the frame by ID without constructing a recursive JSONValue tree
    // for each report. Stream chunks and unsolicited events keep their schema.
    private struct Header: Decodable {
        let version: Int
        let id: String?
    }

    private struct Reply<Value: Decodable>: Decodable {
        let result: Value?
        let error: EngineError?
    }

    private struct SnapshotRequest {
        let continuation: CheckedContinuation<Data, Error>
        var data = Data()
        var nextIndex = 0
    }

    let events: AsyncStream<EngineEnvelope>
    private let eventSink: AsyncStream<EngineEnvelope>.Continuation
    private var process: Process?
    private var input: FileHandle?
    private var outputPipe: Pipe?
    private var errorPipe: Pipe?
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var deadlines: [String: Task<Void, Never>] = [:]
    private var pendingSnapshots: [String: SnapshotRequest] = [:]
    private var generation = UUID()
    private var ready = false
    private var dashboard: DashboardConnection?
    private var dashboardGeneration: UInt64 = 0
    private var dashboardIDs = Set<String>()
    private var upstream: DashboardConnection?

    private struct DashboardRequest: Decodable {
        let version: Int
        let id: String
        let operation: String
    }

    // Dashboard controls cannot shut down or restore the shared writer.
    private static let dashboardOperations: Set<String> = [
        "overview", "activity", "status", "scan", "turnSpeed", "turnAnalytics", "liveUsage",
        "conversationReport", "conversations", "detailPage", "recordPricing", "priceSnapshot",
        "agentWorkHistory", "insightContext", "sources"
    ]

    func attachDashboard(_ link: DashboardConnection, generation: UInt64) {
        // Attachment tasks can reach this actor out of launch order, even after detach.
        guard generation > dashboardGeneration else { link.disconnect(); return }
        dashboardGeneration = generation
        dashboardIDs.removeAll()
        dashboard = link
    }

    func detachDashboard(_ link: DashboardConnection) {
        guard dashboard === link else { return }
        dashboard = nil
        dashboardIDs.removeAll()
    }

    func forwardDashboardRequest(_ data: Data, from link: DashboardConnection) {
        guard dashboard === link, process?.isRunning == true, let input, data.count <= 1_048_576,
              let request = try? JSONDecoder().decode(DashboardRequest.self, from: data),
              request.version == 1, UUID(uuidString: request.id) != nil,
              Self.dashboardOperations.contains(request.operation),
              pending[request.id] == nil, pendingSnapshots[request.id] == nil,
              dashboardIDs.count < 256, dashboardIDs.insert(request.id).inserted else {
            link.disconnect()
            return
        }
        var line = data
        line.append(10)
        do { try input.write(contentsOf: line) } catch { link.disconnect() }
    }

    func useHost(_ link: DashboardConnection) {
        upstream = link
    }

    func receiveFromHost(_ data: Data) {
        guard upstream != nil else { return }
        receive(data, generation: generation)
    }

    private let helper: URL
    private let directory: URL
    let requestTimeout: Duration

    init(helper: URL, directory: URL, requestTimeout: Duration = .seconds(180)) {
        self.helper = helper; self.directory = directory
        self.requestTimeout = requestTimeout
        (events, eventSink) = AsyncStream.makeStream()
    }

    static func childEnvironment(_ inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        // Direct launches (including Xcode) bypass the app's LSEnvironment.
        var environment = inherited
        if environment["MallocSpaceEfficient"] == nil { environment["MallocSpaceEfficient"] = "1" }
        return environment
    }

    func start() throws {
        if DashboardConnection.isChild || upstream != nil { return }
        if process?.isRunning == true { return }
        let token = UUID(); generation = token; ready = false
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw EngineError(code: "missingHelper", message: L("error.missing_helper")) }
        let child = Process(); let stdin = Pipe(); let stdout = Pipe(); let stderr = Pipe()
        child.executableURL = helper
        child.environment = Self.childEnvironment()
        child.arguments = ["--data-dir", directory.path, "worker", "--stdio"]
        child.standardInput = stdin; child.standardOutput = stdout; child.standardError = stderr
        let (chunks, sink) = AsyncStream<Data>.makeStream()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; sink.finish() } else { sink.yield(data) }
        }
        // A startup error may be the last bytes written immediately before exit.
        // Drain stderr in order before choosing the recovery action.
        let (diagnostics, diagnosticSink) = AsyncStream<Data>.makeStream()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; diagnosticSink.finish() }
            else { diagnosticSink.yield(data) }
        }
        let diagnostic = Task {
            var tail = Data()
            for await chunk in diagnostics { tail = (tail + chunk).suffix(12_000) }
            return String(decoding: tail, as: UTF8.self)
        }
        child.terminationHandler = { [weak self] child in
            Task {
                let detail = await diagnostic.value
                await self?.terminated(status: child.terminationStatus, lastDiagnostic: detail, generation: token)
            }
        }
        do { try child.run() }
        catch {
            stderr.fileHandleForReading.readabilityHandler = nil
            stdout.fileHandleForReading.readabilityHandler = nil
            diagnosticSink.finish()
            throw error
        }
        process = child; input = stdin.fileHandleForWriting; outputPipe = stdout; errorPipe = stderr
        Task { [weak self] in
            var framer = JSONLineFramer()
            do {
                for await chunk in chunks {
                    for line in try framer.append(chunk) { await self?.receive(line, generation: token) }
                }
            } catch { await self?.protocolFailed(error.localizedDescription, generation: token) }
        }
    }

    nonisolated func request(_ operation: String, payload: JSONValue = .object([:])) async throws -> JSONValue {
        try await request(operation, payload: payload, as: JSONValue.self)
    }

    private func requestData(_ request: EngineRequest) async throws -> Data {
        defer { deadlines.removeValue(forKey: request.id)?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[request.id] = continuation
            do { try send(request) }
            catch { pending.removeValue(forKey: request.id)?.resume(throwing: error) }
        }
    }

    nonisolated func request<Result: Decodable & Sendable>(_ operation: String, payload: JSONValue = .object([:]), as type: Result.Type) async throws -> Result {
        let request = EngineRequest(id: UUID().uuidString, operation: operation, payload: payload)
        do {
            let data = try await requestData(request)
            let reply = try JSONDecoder().decode(Reply<Result>.self, from: data)
            if let error = reply.error { throw error }
            guard let result = reply.result else { throw EngineError(code: "protocol", message: L("error.protocol")) }
            return result
        } catch let error as EngineError {
            Self.logger.error("Request failed: operation=\(operation, privacy: .public) detail=\(error.message, privacy: .private)")
            throw EngineError(code: error.code, message: error.message, operation: operation)
        }
    }

    func recordPricing(for record: UsageDetail) async throws -> RecordPricing {
        try Task.checkCancellation()
        return try await request("recordPricing", payload: .encode(record), as: RecordPricing.self)
    }

    func availableRecapYears() async throws -> [Int] {
        try Task.checkCancellation()
        return try await request("availableRecapYears", as: AvailableRecapYearsResponse.self).years
    }

    func annualRecap(year: Int) async throws -> AnnualRecapDevicePayload {
        try Task.checkCancellation()
        return try await request("annualRecap", payload: .encode(AnnualRecapRequest(year: year)), as: AnnualRecapDevicePayload.self)
    }

    nonisolated func deviceUsageSnapshot() async throws -> DeviceUsageSnapshot {
        let data = try await requestSnapshotData()
        return try JSONDecoder().decode(DeviceUsageSnapshot.self, from: data)
    }

    private func requestSnapshotData() async throws -> Data {
        try Task.checkCancellation()
        let request = EngineRequest(id: UUID().uuidString, operation: "deviceUsageSnapshot", payload: .object(["stream": .bool(true)]))
        defer { deadlines.removeValue(forKey: request.id)?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingSnapshots[request.id] = SnapshotRequest(continuation: continuation)
                do { try send(request) }
                catch { pendingSnapshots.removeValue(forKey: request.id)?.continuation.resume(throwing: error) }
            }
        } onCancel: {
            Task { await self.cancelSnapshot(request.id) }
        }
    }

    private func send(_ request: EngineRequest) throws {
        var data = try JSONEncoder().encode(request)
        if let upstream {
            upstream.forward(data)
        } else {
            guard process?.isRunning == true, let input else { throw EngineError(code: "stopped", message: L("error.stopped")) }
            data.append(10)
            try input.write(contentsOf: data)
        }
        let id = request.id
        let operation = request.operation
        deadlines[id] = Task { [weak self, requestTimeout] in
            do { try await Task.sleep(for: requestTimeout) } catch { return }
            await self?.expire(id, operation: operation)
        }
    }

    // Probe only after exit 75. Never keep a lock across launch or modify the lock file.
    func writerIsBusy() -> Bool {
        let fd = open(directory.appending(path: "writer.lock").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) == -1 && errno == EWOULDBLOCK
    }

    func stop() async {
        dashboard?.disconnect()
        guard let child = process else { return }
        try? input?.close(); input = nil
        // EOF is the shutdown contract. Waiting is asynchronous and bounded.
        for _ in 0..<20 {
            if !child.isRunning { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if child.isRunning { child.terminate() }
    }

    func restore(from file: URL) async throws {
        await stop()
        guard process?.isRunning != true else { throw EngineError(code: "busy", message: L("error.busy")) }
        let child = Process(); let stderr = Pipe(); let stdout = Pipe()
        child.executableURL = helper
        child.arguments = ["--data-dir", directory.path, "restore", file.path]
        child.standardOutput = stdout; child.standardError = stderr
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            child.terminationHandler = { process in
                let diagnostic = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.terminationHandler = nil
                if process.terminationStatus == 0 { continuation.resume() }
                else if process.terminationStatus == 75 {
                    continuation.resume(throwing: EngineError(code: "writerBusy", message: L("ledger.busy.detail")))
                } else { continuation.resume(throwing: EngineError(code: "restore", message: diagnostic)) }
            }
            do { try child.run() } catch { child.terminationHandler = nil; continuation.resume(throwing: error) }
        }
    }

    private func receive(_ data: Data, generation token: UUID) {
        guard token == generation else { return }
        do {
            let header = try JSONDecoder().decode(Header.self, from: data)
            guard header.version == 1 else { throw EngineError(code: "version", message: L("error.version")) }
            if let id = header.id, dashboardIDs.remove(id) != nil {
                dashboard?.forward(data)
                return
            }
            if let id = header.id, let continuation = pending.removeValue(forKey: id) {
                continuation.resume(returning: data)
                return
            }
            // Stale requests can finish after the client has gone away. Avoid
            // decoding an entire discarded report as a recursive JSON value.
            if let id = header.id, pendingSnapshots[id] == nil { return }
            let message = try JSONDecoder().decode(EngineEnvelope.self, from: data)
            if let id = message.id, pendingSnapshots[id] != nil {
                try receiveSnapshot(message, id: id)
            } else if message.event != nil {
                dashboard?.forward(data)
                if message.event == "ready" { ready = true }
                eventSink.yield(message)
            }
        } catch { protocolFailed(error.localizedDescription, generation: token) }
    }

    private func receiveSnapshot(_ message: EngineEnvelope, id: String) throws {
        let malformed = EngineError(code: "protocol", message: L("error.protocol"))
        guard message.event == nil else { throw malformed }
        if let chunk = message.snapshotChunk {
            guard message.result == nil, message.error == nil, pendingSnapshots[id]?.nextIndex == chunk.index,
                  !chunk.json.isEmpty, chunk.json.utf8.count <= 1024 * 1024 else { throw malformed }
            pendingSnapshots[id]?.data.append(contentsOf: chunk.json.utf8)
            pendingSnapshots[id]?.nextIndex += 1
        } else if let error = message.error, message.result == nil {
            pendingSnapshots.removeValue(forKey: id)?.continuation.resume(throwing: error)
        } else {
            guard let transfer = pendingSnapshots[id], transfer.nextIndex > 0, message.error == nil,
                  message.result?["chunks"].int == Int64(transfer.nextIndex) else { throw malformed }
            pendingSnapshots.removeValue(forKey: id)
            transfer.continuation.resume(returning: transfer.data)
        }
    }

    // A second start() would otherwise reuse the same unresponsive process.
    func stopIfUnready() async -> Bool {
        guard !ready, process?.isRunning == true else { return false }
        generation = UUID()
        failPending(EngineError(code: "timeout", message: L("error.timeout")))
        await stop()
        return true
    }
    private func cancelSnapshot(_ id: String) {
        pendingSnapshots.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }
    private func expire(_ id: String, operation: String) {
        let request = pending.removeValue(forKey: id)
        let snapshot = pendingSnapshots.removeValue(forKey: id)
        guard request != nil || snapshot != nil else { return }
        Self.logger.error("Engine request timed out: operation=\(operation, privacy: .public) id=\(id, privacy: .public)")
        let error = EngineError(code: "timeout", message: L("error.timeout"), operation: operation)
        request?.resume(throwing: error)
        snapshot?.continuation.resume(throwing: error)
    }
    private func failPending(_ error: EngineError) {
        dashboard?.disconnect()
        dashboardIDs.removeAll()
        for continuation in pending.values { continuation.resume(throwing: error) }
        pending.removeAll()
        for request in pendingSnapshots.values { request.continuation.resume(throwing: error) }
        pendingSnapshots.removeAll()
    }
    private func protocolFailed(_ reason: String, generation token: UUID) {
        guard token == generation else { return }
        Self.logger.error("Invalid worker reply: \(reason, privacy: .private)")
        let reason = L("error.protocol")
        failPending(EngineError(code: "protocol", message: reason))
        eventSink.yield(EngineEnvelope(version: 1, id: nil, result: nil, error: nil, event: "stopped", payload: nil, message: reason, revision: nil))
        process?.terminate()
    }
    private func terminated(status: Int32, lastDiagnostic: String, generation token: UUID) {
        guard token == generation else { return }
        input = nil; outputPipe?.fileHandleForReading.readabilityHandler = nil; errorPipe?.fileHandleForReading.readabilityHandler = nil
        generation = UUID()
        // WRITER_BUSY is reserved by cli/tokenory/src/main.rs.
        if status == 75 {
            let busy = EngineError(code: "writerBusy", message: L("ledger.busy.detail"))
            failPending(busy)
            eventSink.yield(EngineEnvelope(version: 1, id: nil, result: nil, error: busy, event: "stopped",
                                           payload: nil, message: busy.message, revision: nil))
            return
        }
        if status != 0 {
            Self.logger.error("Worker exited: status=\(status) detail=\(lastDiagnostic, privacy: .private)")
        }
        let requiresUpdate = status != 0 && lastDiagnostic.contains("database was created by a newer")
        let failure = EngineError(code: requiresUpdate ? "newerLedger" : "startup",
                                  message: status == 0 ? "" : lastDiagnostic)
        failPending(failure)
        eventSink.yield(EngineEnvelope(version: 1, id: nil, result: nil, error: failure, event: "stopped",
                                       payload: nil, message: failure.localizedDescription, revision: nil))
    }
}
