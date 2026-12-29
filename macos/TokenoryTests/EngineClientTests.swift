// [INPUT]: 使用 IPC 消息、报告、分行器和 worker 管道。
// [OUTPUT]: 核对整数和可空费用。验证统计进程共用 worker、私有套接字转发与异常断开。验证碎片消息、完整大目录、分块快照和协议错误。
// [POS]: 原生解析边界、两个子进程的启动环境与统计进程启动、重连和移交时的命令顺序。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class EngineClientTests: XCTestCase {
    func testChildEnvironmentRespectsExplicitAllocatorPolicy() {
        XCTAssertEqual(EngineClient.childEnvironment(["LANG": "C"]), ["LANG": "C", "MallocSpaceEfficient": "1"])
        let custom = ["LANG": "C", "MallocSpaceEfficient": "0"]
        XCTAssertEqual(EngineClient.childEnvironment(custom), custom)
    }

    func testDashboardDisconnectReplaysNavigationUntilMatchingResult() {
        var session = DashboardPresentation()
        let request = UUID()
        session.request(.navigate(request, overview: true), duringHandoff: false)
        session.visible()
        session.finished(UUID())
        session.request(.show, duringHandoff: false)
        guard case .navigate(let id, true) = session.current else { return XCTFail("Lost overview request") }
        XCTAssertEqual(id, request)
        session.finished(request)
        guard case .show = session.current else { return XCTFail("Completed navigation must not be repeated") }
    }

    func testDashboardCloseCancelsOnlyItsOwnNavigation() {
        var session = DashboardPresentation()
        let first = UUID()
        session.request(.navigate(first, overview: false), duringHandoff: false)
        session.visible()
        session.finished(first, cancelled: true)
        XCTAssertNil(session.current, "A disconnect after cancellation must not reopen the window")

        let second = UUID()
        session.request(.navigate(second, overview: true), duringHandoff: false)
        session.snapshot(Data("earlier close".utf8), visible: false)
        session.finished(first, cancelled: true)
        guard case .navigate(let id, true) = session.current else { return XCTFail("Stale close erased new navigation") }
        XCTAssertEqual(id, second)
    }

    func testDashboardHandoffKeepsSelectionAndLaterCommandsSeparateFromWindowState() throws {
        var session = DashboardPresentation()
        let saved = Data("records page 3".utf8)
        let request = UUID()
        session.request(.show, duringHandoff: false)
        session.visible()
        session.request(.navigate(request, overview: true), duringHandoff: true)
        let frame = try JSONEncoder().encode(DashboardCommand.handoff(navigation: saved, visible: true))
        guard case .handoff(let data, let visible) = try JSONDecoder().decode(DashboardCommand.self, from: frame) else {
            return XCTFail("Missing handoff")
        }
        session.snapshot(data, visible: visible)
        guard case .show = session.current else { return XCTFail("Lost visible window") }
        session.snapshot(nil, visible: false)
        XCTAssertNil(session.current, "Never reopen a closed window just to switch processes")
        guard case .navigate(let id, true) = session.deferred else { return XCTFail("Lost later navigation") }
        XCTAssertEqual(id, request)
        session.reset()
        XCTAssertNil(session.deferred)
        XCTAssertEqual(session.takeNavigation(), saved)
        XCTAssertNil(session.takeNavigation())
    }

    func testDashboardLaunchKeepsPressOpenAndLinkInOrder() throws {
        let inbox = DashboardInbox()
        let request = UUID()
        let state = Data("selection".utf8)
        XCTAssertTrue(inbox.append(.prepare(navigation: state, page: nil)))
        XCTAssertFalse(inbox.hasPresentation)
        XCTAssertFalse(inbox.append(.show))
        XCTAssertTrue(inbox.hasPresentation)
        guard case .prepare(let saved, nil) = inbox.next() else { return XCTFail("Missing setup") }
        XCTAssertEqual(saved, state)
        // A URL can arrive while the window for the original double-click is being built.
        XCTAssertFalse(inbox.append(.navigate(request, overview: true)))
        guard case .show = inbox.next(), case .navigate(let id, true) = inbox.next() else {
            return XCTFail("Dropped or reordered a presentation")
        }
        XCTAssertEqual(id, request)
        XCTAssertNil(inbox.next())
        XCTAssertFalse(inbox.hasPresentation)
        XCTAssertTrue(inbox.append(.languageChanged))
        guard case .languageChanged = inbox.next() else { return XCTFail("Reader must wake again") }
        XCTAssertNil(inbox.next())
    }

    func testFramingHandlesSplitUTF8AndSeveralMessages() throws {
        var framer = JSONLineFramer()
        let bytes = Data("{\"label\":\"今日\"}\n{\"value\":12}\n".utf8)
        var lines: [Data] = []
        for byte in bytes { lines += try framer.append(Data([byte])) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: lines[0])["label"].string, "今日")
    }
    func testLargeCatalogFramesAcrossChunksWithoutLosingFollowingMessages() throws {
        var framer = JSONLineFramer()
        let chunk = Data(repeating: 65, count: 4096)
        for _ in 0..<512 { XCTAssertTrue(try framer.append(chunk).isEmpty) }
        let lines = try framer.append(Data("\nnext\npart".utf8))
        XCTAssertEqual(lines.map(\.count), [2 * 1024 * 1024, 4])
        XCTAssertEqual(try framer.append(Data("ial\n".utf8)), [Data("partial".utf8)])
    }
    func testErrorEnvelopeDoesNotDecodeAsReport() throws {
        let data = Data(#"{"version":1,"id":"bad","error":{"code":"invalidRequest","message":"invalid date"}}"#.utf8)
        let message = try JSONDecoder().decode(EngineEnvelope.self, from: data)
        XCTAssertNil(message.result)
        XCTAssertEqual(message.error?.message, "invalid date")
    }
    func testSnapshotRequestErrorsLeaveWorkerAvailableForCompleteSnapshots() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let helper = directory.appendingPathComponent("worker")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"""
        #!/bin/sh
        sent_error=false
        while IFS= read -r line; do
            id=${line#*'"id":"'}
            id=${id%%'"'*}
            case "$line" in
                *'"operation":"counter"'*)
                    printf '{"version":1,"id":"%s","result":{"tokens":9007199254740993,"cost":null}}\n' "$id"
                    ;;
                *'"stream":true'*)
                    printf '{"version":1,"id":"%s","snapshotChunk":{"index":0,"json":%s}}\n' "$id" '"{\"schemaVersion\":1,\"revision\":7,"'
                    if [ "$sent_error" = false ]; then
                        printf '{"version":1,"id":"%s","error":{"code":"snapshotTooLarge","message":"Too large"}}\n' "$id"
                        sent_error=true
                    else
                        printf '{"version":1,"id":"%s","snapshotChunk":{"index":1,"json":%s}}\n' "$id" '"\"timezone\":\"Asia/Shanghai\",\"buckets\":[],\"subagentStarts\":[]}"'
                        printf '{"version":1,"id":"%s","result":{"chunks":2}}\n' "$id"
                    fi
                    ;;
                *) printf '{"version":1,"id":"%s","result":{"revision":7}}\n' "$id" ;;
            esac
        done
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: directory)
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try await engine.start()
        do {
            _ = try await engine.deviceUsageSnapshot()
            XCTFail("A worker error must fail the snapshot request")
        } catch let error as EngineError {
            XCTAssertEqual(error.code, "snapshotTooLarge")
        }
        let status = try await engine.request("status")
        XCTAssertEqual(status["revision"].int, 7)
        struct Counter: Decodable, Sendable {
            let tokens: Int64
            let cost: Double?
        }
        let counter = try await engine.request("counter", as: Counter.self)
        XCTAssertEqual(counter.tokens, 9_007_199_254_740_993)
        XCTAssertNil(counter.cost)
        let snapshot = try await engine.deviceUsageSnapshot()
        XCTAssertEqual(snapshot.schemaVersion, 1)
        XCTAssertEqual(snapshot.revision, 7)
        XCTAssertEqual(snapshot.timezone, "Asia/Shanghai")
        XCTAssertTrue(snapshot.buckets.isEmpty)
        XCTAssertTrue(snapshot.subagentStarts.isEmpty)
    }

    func testTimeoutIdentifiesOrdinaryAndSnapshotOperations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let helper = directory.appendingPathComponent("worker")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"""
        #!/bin/sh
        while IFS= read -r line; do
            id=${line#*'"id":"'}
            id=${id%%'"'*}
            case "$line" in
                *'"operation":"status"'*)
                    printf '{"version":1,"id":"%s","result":{"revision":7}}\n' "$id"
                    ;;
            esac
        done
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: directory, requestTimeout: .milliseconds(500))
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try await engine.start()

        do {
            _ = try await engine.request("activity")
            XCTFail("The silent worker must time out")
        } catch let error as EngineError {
            XCTAssertEqual(error.code, "timeout")
            XCTAssertEqual(error.operation, "activity")
        }
        do {
            _ = try await engine.deviceUsageSnapshot()
            XCTFail("A silent snapshot must time out")
        } catch let error as EngineError {
            XCTAssertEqual(error.code, "timeout")
            XCTAssertEqual(error.operation, "deviceUsageSnapshot")
        }
        let status = try await engine.request("status")
        XCTAssertEqual(status["revision"].int, 7)
    }

    func testRealProtocolSummaryDecodesInt64AndUnknownCost() throws {
        let data = Data(#"{"revision":1,"summary":{"tokens":8694071481,"tokenBreakdown":{"input":10003733,"output":44047254,"cacheRead":8434857502,"cacheWrite":205162992,"reasoning":0},"knownEstimatedCostUsd":null,"unpricedTokens":8694071481,"costStatus":"unknown","recordCount":165,"activeDays":96,"requests":40573},"daily":[],"clients":[],"providers":[],"models":[],"details":[]}"#.utf8)
        let report = try JSONDecoder().decode(UsageReport.self, from: data)
        XCTAssertEqual(report.summary.tokens, 8_694_071_481)
        XCTAssertNil(report.summary.knownEstimatedCostUsd)
    }
}

extension EngineClientTests {
    func testDashboardRelayUsesExistingWriterAndPreservesLargeReplies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let helper = directory.appendingPathComponent("worker")
        try #"""
        #!/bin/sh
        while IFS= read -r line; do
            id=${line#*'"id":"'}
            id=${id%%'"'*}
            printf '{"version":1,"id":"%s","result":{"pid":%s,"allocation":"%s","tokens":9007199254740993,"text":"' "$id" "$$" "$MallocSpaceEfficient"
            head -c 262144 /dev/zero | tr '\0' a
            printf '"}}\n'
        done
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let resident = EngineClient(helper: helper, directory: directory, requestTimeout: .seconds(5))
        let client = EngineClient(helper: helper, directory: directory, requestTimeout: .seconds(5))
        let (host, file) = try DashboardConnection.pair()
        let child = DashboardConnection(socket: file)
        addTeardownBlock {
            host.disconnect()
            await resident.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try await resident.start()
        await resident.attachDashboard(host, generation: 2)
        // An older launch can arrive and then disconnect after the replacement
        // has attached. The replacement must still use this exact worker.
        let (stale, staleFile) = try DashboardConnection.pair()
        defer { try? staleFile.close() }
        await resident.attachDashboard(stale, generation: 1)
        await resident.detachDashboard(stale)
        await client.useHost(child)
        host.read({ await resident.forwardDashboardRequest($0, from: host) },
                  ended: { await resident.detachDashboard(host) })
        let closed = expectation(description: "only the unauthorized client disconnects")
        child.read({ await client.receiveFromHost($0) }, ended: { closed.fulfill() })
        struct Reply: Decodable, Sendable {
            let pid: Int
            let allocation: String
            let tokens: Int64
            let text: String
        }
        async let direct = resident.request("status", as: Reply.self)
        async let relayed = client.request("overview", as: Reply.self)
        let (first, second) = try await (direct, relayed)
        XCTAssertEqual(first.pid, second.pid)
        XCTAssertEqual(first.allocation, ProcessInfo.processInfo.environment["MallocSpaceEfficient"] ?? "1")
        XCTAssertEqual(second.tokens, 9_007_199_254_740_993)
        XCTAssertEqual(second.text.count, 262_144)
        child.forward(try JSONEncoder().encode(EngineRequest(id: UUID().uuidString, operation: "shutdown", payload: .object([:]))))
        await fulfillment(of: [closed], timeout: 3)
        let final = try await resident.request("status", as: Reply.self)
        XCTAssertEqual(first.pid, final.pid)
    }
}
