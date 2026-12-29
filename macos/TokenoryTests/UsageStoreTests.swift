// [INPUT]: 使用真实 helper、临时源日志和 UsageStore。
// [OUTPUT]: 验证采集增量发声、日期跨度回到今天、账本状态更新、筛选请求、客户端目录、费率刷新与预览的独立结果、扫描失败重试、超时恢复及还原后重连失败。
// [POS]: 跨 Rust 和 Swift 的集成测试边界，包含窗口隐藏时的请求、弹窗目录、实页回收、慢刷新首屏与错误视图挂载、语言切换和独立统计进程预热。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class UsageStoreTests: XCTestCase {
    func testPreviewFailureAfterRefreshKeepsTheNewRates() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            reply = dict(version=1, id=req['id'])
            if req['operation'] == 'refreshPrices':
                reply['result'] = dict(id='new')
            elif req['operation'] == 'prices':
                reply['result'] = dict(current=dict(id='new'), catalog=[])
            else:
                reply['error'] = dict(code='fixture', message=req['operation'])
            print(json.dumps(reply), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        let session = PrefSession(store: UsageStore(engine: engine, directory: root))
        try await engine.start()
        session.refreshPricesAndPreview()
        for _ in 0..<200 where session.pricingBusy { try await Task.sleep(for: .milliseconds(10)) }
        await engine.stop()
        XCTAssertFalse(session.pricingBusy)
        XCTAssertNil(session.priceReview)
        XCTAssertEqual(session.store.priceCatalog?.snapshotID, "new")
        XCTAssertEqual(session.priceFailure?.title, L("price.preview_failed"))
        XCTAssertEqual(session.priceFailure?.detail, L("recovery.retry"))
    }

    func testRecordPagesReuseSummaryOnlyForTheSameLedgerRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-page-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys, time
        root = pathlib.Path(sys.argv[2])
        for line in sys.stdin:
            request = json.loads(line)
            op, payload = request['operation'], request['payload']
            with (root / 'requests').open('a') as log: print(op, file=log)
            offset = payload.get('offset', 0)
            if op == 'detailPage' and offset == 50 and (root / 'block').exists():
                (root / 'waiting').touch()
                while not (root / 'release').exists(): time.sleep(.01)
            revision = 2 if offset == 100 else 1
            row = dict(source='local', batchId='batch', key=str(offset), client='codex', provider='test',
                       model='model', date='2026-11-01', tokens=dict(input=1, output=0, cacheRead=0, cacheWrite=0, reasoning=0), metadata={})
            if op == 'overview':
                summary = dict(tokens=revision * 100, tokenBreakdown=dict(input=1, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                               unpricedTokens=0, costStatus='unknown', recordCount=120 if revision == 1 else 75, activeDays=1)
                result = dict(revision=revision, summary=summary, daily=[], clients=[], providers=[], models=[], details=[row])
            elif op == 'detailPage': result = dict(revision=revision, details=[row])
            else: result = dict(revision=revision, daily=[], modelDays=[], **{'from':payload['from'], 'to':payload['to']})
            print(json.dumps(dict(version=1, id=request['id'], result=result)), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        let store = UsageStore(engine: engine, directory: root)
        store.recordsAreActive = true
        store.filter = UsageFilter(from: "2026-11-01", to: "2026-11-01")
        try await engine.start()
        await store.refreshSelection(store.reportSelection)
        XCTAssertEqual(store.report?.summary.recordCount, 120)
        try Data().write(to: root.appending(path: "block"))
        store.filter.offset = 50
        let pending = Task { await store.refreshSelection(store.reportSelection) }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appending(path: "waiting").path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "waiting").path))
        store.filter.offset = 0
        await store.refreshSelection(store.reportSelection)
        try Data().write(to: root.appending(path: "release"))
        await pending.value
        XCTAssertEqual(store.report?.details.first?.key, "0")
        try FileManager.default.removeItem(at: root.appending(path: "block"))
        store.filter.offset = 50
        await store.refreshSelection(store.reportSelection)
        XCTAssertEqual(store.report?.details.first?.key, "50")
        XCTAssertEqual(store.report?.summary.tokens, 100)
        store.filter.limit = 100
        store.filter.offset = 0
        await store.refreshSelection(store.reportSelection)
        XCTAssertEqual(store.report?.details.first?.key, "0")
        XCTAssertEqual(store.reportFilter?.limit, 100)
        store.filter.limit = 50
        store.filter.offset = 0
        await store.refreshSelection(store.reportSelection)
        XCTAssertEqual(store.report?.details.first?.key, "0")
        store.filter.offset = 100
        await store.refreshSelection(store.reportSelection)
        XCTAssertEqual(store.report?.revision, 2)
        XCTAssertEqual(store.report?.summary.recordCount, 75)
        XCTAssertEqual(store.report?.details.first?.key, "100")
        await engine.stop()
        let requests = try String(contentsOf: root.appending(path: "requests"), encoding: .utf8)
        XCTAssertEqual(requests.split(separator: "\n"), ["overview", "activity", "detailPage", "detailPage", "detailPage", "detailPage", "overview"])
    }

    func testConversationSelectionResetsPaginationAndStaysInRecords() {
        let store = UsageStore()
        store.filter.offset = 100
        let id = UsageConversation.ID(client: "codex", sessionId: "conversation")
        let option = UsageConversation(id: id, title: "Review usage filters", lastDate: "2026-11-05",
                                       model: "gpt-5", lastTimestampMs: nil)
        store.selectConversation(option)
        XCTAssertEqual(store.filter.offset, 0)
        XCTAssertEqual(store.recordConversation?.title, "Review usage filters")
        XCTAssertNil(store.reportSelection.conversation)
        store.recordsAreActive = true
        XCTAssertEqual(store.reportSelection.conversation, id)
        store.recordsAreActive = false
        XCTAssertNil(store.reportSelection.conversation)
        store.recordsAreActive = true
        XCTAssertEqual(store.reportSelection.conversation, id)
        let dates = (store.filter.from, store.filter.to)
        store.clearRecordFilters()
        XCTAssertNil(store.reportSelection.conversation)
        XCTAssertNil(store.recordConversation)
        XCTAssertEqual(store.filter.from, dates.0)
        XCTAssertEqual(store.filter.to, dates.1)
    }

    func testDateArrowsKeepRangeLengthAndFiltersAcrossMonths() throws {
        let store = UsageStore()
        let today = try XCTUnwrap(Localization.date("2026-11-05"))
        store.updateDateRange(now: today)
        store.filter.client = "codex"
        store.filter.model = "gpt-5"
        store.filter.offset = 50
        XCTAssertNil(store.steppedDateRange(.later, now: today))

        store.stepDateRange(.earlier, now: today)
        XCTAssertEqual(store.dateRange, .custom)
        XCTAssertEqual(store.filter, UsageFilter(from: "2026-10-23", to: "2026-10-29", client: "codex", model: "gpt-5"))
        store.updateDateRange(now: today.addingTimeInterval(86_400))
        XCTAssertEqual(store.filter.to, "2026-10-29")

        store.stepDateRange(.later, now: today)
        XCTAssertEqual(store.dateRange, .week)
        XCTAssertEqual(store.filter, UsageFilter(from: "2026-10-30", to: "2026-11-05", client: "codex", model: "gpt-5"))
        XCTAssertNil(store.steppedDateRange(.later, now: today))
    }

    func testDateArrowsClampCustomRangesAndDisableForAllTime() throws {
        let store = UsageStore()
        let today = try XCTUnwrap(Localization.date("2026-11-05"))
        let from = try XCTUnwrap(Localization.date("2026-11-01"))
        let to = try XCTUnwrap(Localization.date("2026-11-03"))
        store.selectCustomDateRange(from...to)
        store.stepDateRange(.later, now: today)
        XCTAssertEqual(store.dateRange, .custom)
        XCTAssertEqual(store.filter.from, "2026-11-03")
        XCTAssertEqual(store.filter.to, "2026-11-05")

        store.selectDateRange(.today)
        store.updateDateRange(now: today)
        store.stepDateRange(.earlier, now: today)
        XCTAssertEqual(store.filter.from, "2026-11-04")
        XCTAssertEqual(store.filter.to, "2026-11-04")

        store.selectDateRange(.all)
        XCTAssertNil(store.steppedDateRange(.earlier, now: today))
        XCTAssertNil(store.steppedDateRange(.later, now: today))
    }

    func testDashboardReturnsToLatestWeekWhileSidebarShowsScan() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        store.selectDateRange(.week)
        store.stepDateRange(.earlier)
        store.stepDateRange(.earlier)
        store.connected = true
        store.scanning = true
        store.reportFilter = store.filter
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 870, height: 620),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        let dashboard = DashboardView(store: store)
        window.contentView = dashboard
        window.orderBack(nil)
        dashboard.layoutSubtreeIfNeeded()
        let items = try XCTUnwrap(window.toolbar?.items)
        XCTAssertFalse(items.contains { $0.itemIdentifier.rawValue == "scan" })
        let today = try XCTUnwrap(items.first { $0.itemIdentifier.rawValue == "today" }?.view as? NSButton)
        XCTAssertEqual(today.toolTip, L("calendar.back_to_today"))
        XCTAssertTrue(today.isEnabled)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let status = try XCTUnwrap(descendants(dashboard).first { $0.accessibilityIdentifier() == "sidebar-refresh-status" })
        let icon = try XCTUnwrap(status.layer?.sublayers?.first { $0 is CenteredSpinIconLayer })
        XCTAssertFalse(icon.isHidden)
        XCTAssertEqual(icon.animation(forKey: "tokenory.refresh.spin") == nil,
                       NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        today.performClick(nil)
        XCTAssertEqual(store.dateRange, .week)
        XCTAssertEqual(store.filter.to, UsageStore.day(.now))
        XCTAssertFalse(store.scanRequested)
    }

    func testBackToTodayPreservesLengthAndFiltersAcrossMultipleSteps() throws {
        let store = UsageStore()
        let today = try XCTUnwrap(Localization.date("2026-01-05"))
        let tomorrow = try XCTUnwrap(Localization.date("2026-01-06"))
        store.filter.client = "codex"
        store.filter.model = "gpt-5"
        for preset in [UsageDateRange.today, .week, .month] {
            store.selectDateRange(preset, now: today)
            let expected = store.filter
            store.stepDateRange(.earlier, now: today)
            store.stepDateRange(.earlier, now: today)
            store.filter.offset = 50
            store.stepDateRange(.latest, now: today)
            XCTAssertEqual(store.dateRange, preset)
            XCTAssertEqual(store.filter, expected)
            XCTAssertNil(store.steppedDateRange(.latest, now: today))
            store.updateDateRange(now: tomorrow)
            XCTAssertEqual(store.filter.to, "2026-01-06")
        }

        let from = try XCTUnwrap(Localization.date("2024-02-27"))
        let to = try XCTUnwrap(Localization.date("2024-03-06"))
        store.selectCustomDateRange(from...to)
        store.filter.offset = 50
        store.stepDateRange(.latest, now: today)
        XCTAssertEqual(store.dateRange, .custom)
        XCTAssertEqual(store.filter, UsageFilter(from: "2025-12-28", to: "2026-01-05", client: "codex", model: "gpt-5"))
        store.selectDateRange(.all, now: today)
        XCTAssertNil(store.steppedDateRange(.latest, now: today))
    }

    func testDateArrowsReturnToRollingPresets() throws {
        let store = UsageStore()
        let today = try XCTUnwrap(Localization.date("2026-11-05"))
        let tomorrow = try XCTUnwrap(Localization.date("2026-11-06"))
        for preset in [UsageDateRange.today, .week, .month] {
            store.selectDateRange(preset, now: today)
            let expected = store.filter
            store.stepDateRange(.earlier, now: today)
            XCTAssertEqual(store.dateRange, .custom)
            store.stepDateRange(.later, now: today)
            XCTAssertEqual(store.dateRange, preset)
            XCTAssertEqual(store.filter, expected)
            store.updateDateRange(now: tomorrow)
            XCTAssertEqual(store.filter.to, "2026-11-06")
        }
    }

    func testCodexLiveAppendUpdatesTodayAndExtendsActiveHUDRoll() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-live-\(UUID())")
        let home = root.appending(path: "home"), data = root.appending(path: "data")
        let logs = home.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let settings = EngineSettings(homeDir: home.path, intervalSeconds: 86400, timezone: "Asia/Shanghai", extraScanPaths: [:])
        try JSONEncoder().encode(settings).write(to: data.appending(path: "settings.json"))
        let stamp = ISO8601DateFormatter().string(from: Date())
        func usage(_ count: Int) -> String {
            "{\"timestamp\":\"\(stamp)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(count),\"output_tokens\":0,\"cached_input_tokens\":0,\"reasoning_output_tokens\":0,\"total_tokens\":\(count)}}}}\n"
        }
        let file = logs.appending(path: "active.jsonl")
        let header = """
        {"type":"session_meta","payload":{"id":"native-live-session","model_provider":"openai"}}
        {"type":"turn_context","payload":{"model":"gpt-5-codex"}}
        """ + "\n"
        try Data((header + usage(100)).utf8).write(to: file)
        let engine = EngineClient(helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/tokenory"), directory: data)
        let store = UsageStore(engine: engine, directory: data)
        do {
            store.start()
            func waitForTokens(_ value: Int64) async throws {
                for _ in 0..<160 {
                    if store.today?.summary.tokens == value { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTFail("Live total did not reach \(value); actual \(String(describing: store.today?.summary.tokens))")
            }
            try await waitForTokens(100)
            let suite = "LiveHUD-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let prefs = HUDPreferences(defaults: defaults)
            prefs.theme = .nixie
            prefs.metric = .cost
            prefs.soundEnabled = true
            prefs.volume = 0.5
            var sounds = 0
            let audio = HUDSound { _ in sounds += 1; return true }
            let view = MechanicalHUDView(store: store, preferences: prefs, canPlaySound: { true }, audio: audio)
            let panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.contentView = view
            defer { panel.contentView = nil }
            XCTAssertEqual(sounds, 0)
            let animator = HUDAnimator()
            func receive() {
                animator.receive(HUDReading(day: store.todayDay ?? "", metric: .tokens, summary: store.today?.summary), animated: true)
            }
            receive()
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(usage(150).utf8))
            try await waitForTokens(150)
            view.refresh()
            XCTAssertEqual(store.today?.revision, store.collectedRevision)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertEqual(sounds, 1, "Sub-cent usage should still drive the counter")
            }
            let priorSounds = sounds
            prefs.metric = .tokens
            view.refresh()
            prefs.soundEnabled = false
            view.refresh()
            receive(); animator.advance(elapsed: 1)
            XCTAssertTrue(animator.isRolling)
            let positions = animator.positions, generation = animator.generation
            try handle.write(contentsOf: Data(usage(200).utf8))
            try await waitForTokens(200)
            view.refresh()
            prefs.soundEnabled = true
            view.refresh()
            XCTAssertEqual(sounds, priorSounds, "No replay after switching metrics or unmuting")
            receive()
            XCTAssertEqual(animator.generation, generation)
            XCTAssertEqual(animator.positions, positions)
            XCTAssertEqual(animator.reading?.value, 200)
            await engine.stop()
            try FileManager.default.removeItem(at: root)
        } catch {
            await engine.stop()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func testRealEngineRestartAndInvalidFilterPreserveKnownUsage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-tests-\(UUID())")
        let home = root.appending(path: "home"); let data = root.appending(path: "data")
        let logs = home.appending(path: ".claude/projects/test")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let settings = EngineSettings(homeDir: home.path, intervalSeconds: 60, timezone: "Asia/Shanghai", extraScanPaths: [:])
        try JSONEncoder().encode(settings).write(to: data.appending(path: "settings.json"))
        let day = Localization.date("2026-11-05")!
        let nextDay = Localization.date("2026-11-06")!
        let turnDay = Localization.date("2026-11-14")!
        let nextTurnDay = Localization.date("2026-11-15")!
        let usageTime = day.addingTimeInterval(9 * 3600)
        let iso = ISO8601DateFormatter()
        let row = #"{"type":"assistant","timestamp":"\#(iso.string(from: usageTime))","message":{"id":"msg_test","role":"assistant","model":"deepseek-flash","usage":{"input_tokens":1000,"output_tokens":0}}}"# + "\n"
        try Data(row.utf8).write(to: logs.appending(path: "session.jsonl"))
        let codexLogs = home.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: codexLogs, withIntermediateDirectories: true)
        let index = codexLogs.deletingLastPathComponent().appending(path: "session_index.jsonl")
        try Data(#"{"id":"s","thread_name":"Review sync"}"#.utf8).write(to: index)
        let codex = """
        {"type":"session_meta","payload":{"id":"s","cwd":"/test/project","source":"cli"}}
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"t"}}
        {"type":"turn_context","payload":{"turn_id":"t","model":"model-a","effort":"medium"}}
        {"type":"token_usage_record","payload":{"turn_id":"t","response_id":"r","usage":{"output_tokens":100,"reasoning_output_tokens":20},"turn_token_usage":{"output_tokens":100,"reasoning_output_tokens":20}}}
        {"type":"event_msg","timestamp":"\(iso.string(from: turnDay.addingTimeInterval(3600 + 10)))","payload":{"type":"task_complete","turn_id":"t","duration_ms":10000,"time_to_first_token_ms":200}}
        """
        try Data(codex.utf8).write(to: codexLogs.appending(path: "rollout-turn-test.jsonl"))
        let claudeTurn = """
        {"type":"user","uuid":"u","sessionId":"claude-test","cwd":"/test/project","timestamp":"\(iso.string(from: turnDay.addingTimeInterval(3600)))","message":{"role":"user","content":"test"}}
        {"type":"assistant","sessionId":"claude-test","timestamp":"\(iso.string(from: turnDay.addingTimeInterval(3600 + 10)))","message":{"id":"claude-response","role":"assistant","model":"deepseek-flash","content":[],"stop_reason":"end_turn","usage":{"input_tokens":0,"output_tokens":0}}}
        """
        try Data(claudeTurn.utf8).write(to: logs.appending(path: "turn-session.jsonl"))
        let engine = EngineClient(helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/tokenory"), directory: data)
        let store = UsageStore(engine: engine, directory: data)
        XCTAssertEqual(store.dateRange, .week)
        store.dateRange = .all
        store.filter = UsageFilter()
        do {
            try await engine.start(); try await engine.start()
            for _ in 0..<50 {
                await store.refresh()
                if store.report?.summary.tokens == 1000 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(store.report?.summary.tokens, 1000)
            XCTAssertNil(store.turnAnalytics)
            let turnQuery = TurnQuery(from: "2026-11-14", to: "2026-11-14", model: nil, client: "codex")
            await store.loadAgentTurns(turnQuery)
            XCTAssertNil(store.turnsError)
            XCTAssertEqual(store.turnAnalytics?.points.count, 1)
            XCTAssertEqual(store.turnAnalytics?.sorted(by: .newest, search: "review SYNC").first?.turnId, "t")
            XCTAssertEqual(store.turnAnalytics?.averageSpeed, 10)
            XCTAssertEqual(store.turnAnalytics?.averageTTFTSeconds, 0.2)
            await store.loadAgentTurns(TurnQuery(from: "2026-11-14", to: "2026-11-14", model: "missing", client: "codex"))
            XCTAssertTrue(store.turnAnalytics?.points.isEmpty == true)
            XCTAssertEqual(store.turnAnalytics?.models, ["model-a"])
            await store.loadAgentTurns(turnQuery)
            XCTAssertEqual(store.turnAnalytics?.points.count, 1)
            await store.loadAgentTurns(TurnQuery(from: "2026-11-14", to: "2026-11-14", model: nil, client: "claude"))
            XCTAssertEqual(store.turnAnalytics?.points.map(\.client), ["claude"])
            XCTAssertTrue(store.turnAnalytics?.containsEstimates == true)
            XCTAssertNil(store.turnAnalytics?.averageTTFTSeconds)
            XCTAssertNil(store.turnAnalytics?.averageReasoning)
            XCTAssertTrue(store.turnAnalytics?.capabilities.contains { $0.client == "claude" && $0.supported } == true)
            // Menu speed uses the whole reporting day, even when the page selects one agent/model.
            store.turnClient = "codex"; store.turnModel = "missing"
            await store.refreshToday(now: turnDay.addingTimeInterval(2 * 3600))
            XCTAssertEqual(store.todaySpeed, 5)
            XCTAssertNil(store.todaySpeedError)
            XCTAssertEqual(store.turnAnalytics?.points.map(\.client), ["claude"])
            await store.refreshToday(now: nextTurnDay)
            XCTAssertNil(store.todaySpeed)
            XCTAssertNil(store.todaySpeedError)
            store.turnClient = nil; store.turnModel = nil
            await store.loadSources()
            XCTAssertEqual(store.clients.count, 43)
            XCTAssertEqual(Set(store.turnAnalytics?.capabilities.map(\.client) ?? []), Set(store.clients.map(\.id)))
            XCTAssertNil(store.priceCatalog)
            XCTAssertNil(store.settings)
            await store.loadManagement(.collection)
            XCTAssertNotNil(store.settings)
            XCTAssertNil(store.priceCatalog)
            await store.loadManagement(.prices)
            let prices = try XCTUnwrap(store.priceCatalog)
            XCTAssertEqual(store.clients.count, 43)
            XCTAssertTrue(prices.providers.contains { $0.id == "google" })
            XCTAssertTrue(prices.providers.contains { $0.id == "xiaomi" && $0.title == "Xiaomi MiMo" })
            XCTAssertGreaterThan(prices.providers.count, 200)
            XCTAssertEqual(Set(prices.usedModels.map(\.model)), ["deepseek-flash"])
            let supported = Set(store.clients.map(\.id))
            XCTAssertEqual(supported, Set(Brand.toolSlugs.keys).union(Brand.toolSymbols.keys))
            for client in store.clients {
                if let slug = Brand.slug(client.id, kind: .tool) {
                    XCTAssertNotNil(NSImage(named: "Brand-" + slug), client.id)
                } else if let symbol = Brand.toolSymbols[client.id] {
                    XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), client.id)
                } else { XCTFail("Missing icon: " + client.id) }
            }
            XCTAssertEqual(store.clients.first { $0.id == "paseo" }?.collectsAs, ["claude", "codex"])
            XCTAssertEqual(store.clients.first { $0.id == "orca" }?.collectsAs, ["micode"])
            XCTAssertTrue(store.clients.first { $0.id == "gemini" }?.supportsExtraPaths == true)
            await store.refreshToday(now: usageTime)
            XCTAssertEqual(store.today?.summary.tokens, 1000)
            await store.refreshToday(now: nextDay)
            XCTAssertEqual(store.today?.summary.tokens, 0)
            store.dateRange = .today
            await store.refresh(now: usageTime)
            XCTAssertEqual(store.report?.summary.tokens, 1000)
            await store.refreshToday(now: nextDay)
            XCTAssertEqual(store.filter.from, "2026-11-06")
            XCTAssertEqual(store.report?.summary.tokens, 0)
            store.dateRange = .week
            await store.refresh(now: nextDay)
            XCTAssertEqual(store.filter.from, "2026-10-31")
            XCTAssertEqual(store.activity?.from, "2025-11-07")
            XCTAssertEqual(store.activity?.to, "2026-11-06")
            XCTAssertEqual(store.activity?.hourly?.buckets.first?.key, "09")
            XCTAssertEqual(store.activity?.hourly?.buckets.first?.summary.tokens, 1000)
            XCTAssertEqual(store.activityCalendar?.activeDays, 1)
            XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .available)
            XCTAssertEqual(store.history(metric: .tokens, average: true, client: nil)?.total, 1000)
            XCTAssertEqual(store.activity?.modelDays.reduce(0) { $0 + $1.summary.tokens }, 1000)
            store.filter.model = "not-a-model"
            XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .loading)
            await store.refreshSelection(store.filter, now: nextDay)
            XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .empty)
            XCTAssertTrue(store.activity?.modelDays.isEmpty == true)
            store.filter.model = nil
            await store.refreshSelection(store.filter, now: nextDay)
            XCTAssertEqual(store.report?.summary.tokens, 1000)
            XCTAssertEqual(store.history(metric: .tokens, average: true, client: nil)?.total, 1000)
            store.dateRange = .month
            await store.refresh(now: nextDay)
            XCTAssertEqual(store.filter.from, "2026-10-08")
            store.dateRange = .custom
            store.filter.from = "2026-11-05"; store.filter.to = "2026-11-05"
            await store.refreshToday(now: Localization.date("2026-11-07")!)
            XCTAssertEqual(store.filter.to, "2026-11-05")
            let previousReportFilter = store.reportFilter
            store.filter.from = "2026-02-30"; await store.refresh()
            XCTAssertNotNil(store.reportLoadError)
            XCTAssertEqual(store.reportFilter, previousReportFilter)
            XCTAssertEqual(store.report?.summary.tokens, 1000)
            store.filter.from = "2026-11-05"
            await store.retryReport()
            XCTAssertNil(store.reportLoadError)
            XCTAssertEqual(store.reportFilter, store.filter)
            await engine.stop()
            do { _ = try await engine.request("status"); XCTFail("stopped engine accepted request") } catch {}
            let cachedSources = store.sources
            let previousGlobalError = store.error
            await store.loadSources()
            XCTAssertNotNil(store.sourcesError)
            XCTAssertEqual(store.sources, cachedSources)
            XCTAssertEqual(store.error, previousGlobalError)
            try await engine.start()
            await store.loadSources()
            XCTAssertNil(store.sourcesError)
            let report = try await engine.request("overview").decode(UsageReport.self)
            XCTAssertEqual(report.summary.tokens, 1000)
            let bad = root.appending(path: "bad.sqlite3")
            try Data("broken SQLite".utf8).write(to: bad)
            do { try await store.restore(from: bad); XCTFail("accepted corrupt backup") } catch {}
            try await engine.start()
            let retained = try await engine.request("overview").decode(UsageReport.self)
            XCTAssertEqual(retained.summary.tokens, 1000)
            await engine.stop()
            try FileManager.default.removeItem(at: root)
        } catch {
            await engine.stop()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    func testFirstReportFailureStopsLoadingAndDoesNotCarryToAnotherFilter() async {
        let store = UsageStore()
        let first = UsageFilter(from: "2026-11-14", to: "2026-11-14")
        store.filter = first
        store.connected = true
        // The worker has not started, so the first report request fails.
        await store.refreshSelection(first)
        XCTAssertNil(store.report)
        XCTAssertFalse(store.loading)
        XCTAssertNotNil(store.reportLoadError)
        XCTAssertNil(store.error)

        store.filter = UsageFilter(from: "2026-11-15", to: "2026-11-15")
        XCTAssertNil(store.reportLoadError)
    }

    func testScanTimeoutClearsAfterScanFinishesAndStatusResponds() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        store.scan()
        for _ in 0..<100 {
            if store.error != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.error, L("error.timeout"))
        XCTAssertEqual(store.errorAction, .refresh)

        store.scan()
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appending(path: "scan-accepted").path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "scan-accepted").path))
        XCTAssertTrue(store.scanInProgress)
        XCTAssertEqual(store.error, L("error.timeout"), "A scan acknowledgment does not confirm completion")

        await store.consume(Self.scanFinished)
        XCTAssertEqual(store.status?.revision, 1)
        XCTAssertNotNil(store.today)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.scanInProgress)

        store.fail(EngineError(code: "timeout", message: "Backup timed out"))
        await store.consume(Self.scanFinished)
        XCTAssertEqual(store.error, L("error.timeout"), "Scan success is independent of backup")
        XCTAssertEqual(store.errorAction, .acknowledge)
    }

    func testSuccessfulScanRetriesTimedOutActivityOnUnchangedLedger() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        await store.refresh()
        XCTAssertNotNil(store.report)
        XCTAssertNil(store.error, "A background activity failure should not interrupt the current report")
        XCTAssertNil(store.activity)

        await store.consume(Self.scanFinished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "activity-retried").path))
        XCTAssertEqual(store.activity?.revision, 1)
        XCTAssertNil(store.error)
    }

    func testEmptyRangeReservesInsightsUntilAnnualHistoryConfirmsOrRetries() async throws {
        let (store, _) = try await makeScanRecoveryStore()
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .loading)
        await store.refresh()
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .failed(L("error.timeout")))
        var other = store.filter
        other.client = "claude"
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: other), .loading)
        await store.retryAnnualActivity()
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .empty)
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: other), .loading)
    }

    func testQueuedManualScanRetainsProgressAndReportsFailure() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        try Data().write(to: root.appending(path: "queue-scan"))
        store.scan()
        let queued = root.appending(path: "scan-queued").path
        let deadline = ContinuousClock.now + .seconds(2)
        while !FileManager.default.fileExists(atPath: queued), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: queued))
        _ = try await store.perform("status")
        XCTAssertTrue(store.scanInProgress)

        await store.consume(EngineEnvelope(version: 1, id: nil, result: nil, error: nil,
                                           event: "scanStarted", payload: nil, message: nil, revision: nil))
        await store.consume(EngineEnvelope(version: 1, id: nil, result: nil, error: nil,
                                           event: "scanFailed", payload: nil, message: "Manual scan failed", revision: nil))
        XCTAssertFalse(store.scanInProgress)
        XCTAssertEqual(store.error, L("recovery.scan"))
        XCTAssertEqual(store.errorAction, .refresh)
        store.connected = true
        let menu = MenuBarView(store: store)
        menu.refresh()
        func retry(in view: NSView) -> NSButton? {
            if view.accessibilityIdentifier() == "menu-recovery-action" { return view as? NSButton }
            for child in view.subviews {
                if let button = retry(in: child) { return button }
            }
            return nil
        }
        XCTAssertEqual(retry(in: menu)?.title, L("action.refresh"))
    }

    func testBackgroundScanFailureDoesNotInterruptOrReplaceAnActionError() async {
        let store = UsageStore()
        let event = EngineEnvelope(version: 1, id: nil, result: nil, error: nil,
                                   event: "scanFailed", payload: nil, message: "Background scan failed", revision: nil)
        await store.consume(event)
        XCTAssertNil(store.error)

        store.fail(EngineError(code: "export", message: "Could not export"))
        await store.consume(event)
        XCTAssertEqual(store.error, L("recovery.destination"))
    }

    func testBackgroundTodayFailureKeepsTheCurrentDayReading() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        let now = try XCTUnwrap(Localization.date("2026-11-25"))
        await store.refreshToday(now: now)
        let revision = try XCTUnwrap(store.today?.revision)

        try Data().write(to: root.appending(path: "fail-today"))
        await store.refreshToday(now: now)
        XCTAssertEqual(store.today?.revision, revision)
        XCTAssertEqual(store.todayUsageError, L("error.timeout"))
        XCTAssertNil(store.error)
    }

    func testHiddenRefreshKeepsLiveReadingsWithoutRequestingDashboardReports() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        store.dashboardIsVisible = false
        await store.refresh()
        await store.consume(EngineEnvelope(version: 1, id: nil, result: nil, error: nil,
                                            event: "usageChanged", payload: nil, message: nil, revision: 1))
        await store.refreshSelection(store.reportSelection)
        let log = try String(contentsOf: root.appending(path: "operations"), encoding: .utf8)
        XCTAssertTrue(log.contains("liveUsage"))
        XCTAssertTrue(log.contains("status"))
        XCTAssertFalse(log.contains("overview"))
        XCTAssertFalse(log.contains("activity"))
        XCTAssertNotNil(store.today)
        XCTAssertNotNil(store.status)
        XCTAssertNil(store.report)
        XCTAssertNil(store.catalog)
        XCTAssertTrue(store.dashboardNeedsRefresh)
        store.dashboardIsVisible = true
        await store.refreshSelection(store.reportSelection)
        XCTAssertNotNil(store.report)
        XCTAssertNotNil(store.catalog)
        XCTAssertFalse(store.dashboardNeedsRefresh)
    }

    func testOnlyTheRetainedOverviewKeepsItsCalendarUntilRefresh() {
        let store = UsageStore()
        store.activity = ActivityReport(revision: 42, from: "2026-01-01", to: "2026-12-31", daily: [], modelDays: [])
        store.dashboardIsVisible = false
        store.releaseHiddenDashboard(keepingCalendar: true)
        XCTAssertEqual(store.activity?.revision, 42)
        XCTAssertTrue(store.dashboardNeedsRefresh)
        store.releaseHiddenDashboard()
        XCTAssertNil(store.activity)
    }

    func testDismissedPopupCannotRetainItsContentOrClearItsReplacement() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 90),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let button = ActionButton("Filter") {}
        button.frame = .init(x: 20, y: 20, width: 90, height: 28)
        try XCTUnwrap(window.contentView).addSubview(button)
        window.orderBack(nil)
        let panel = NSRect(x: 0, y: 0, width: 115, height: 80)
        let previous = button.present(NSView(frame: panel), size: panel.size)
        previous.animates = false
        previous.close()
        XCTAssertNil(button.popup)
        let current = button.present(NSView(frame: panel), size: panel.size)
        current.animates = false
        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: previous)
        XCTAssertTrue(button.popup === current)
        current.close()
        XCTAssertNil(button.popup)
    }

    func testConversationNavigationRestoresEachPageWithoutLoading() throws {
        let store = ConversationStore { _ in
            XCTFail("Restoring navigation must not query the ledger")
            throw CancellationError()
        }
        let id = UsageConversation.ID(client: "codex", sessionId: "session")
        store.find("project")
        store.page(to: 20)
        store.open(id)
        store.page(to: 40)
        store.selectTurn(.init(id: "turn", date: "2026-12-26"))
        store.page(to: 60)
        let data = try JSONEncoder().encode(store.navigation)
        store.open(nil)
        store.find("")
        store.restoreNavigation(try JSONDecoder().decode(ConversationStore.Navigation.self, from: data))
        XCTAssertEqual(store.searchText, "project")
        XCTAssertEqual(store.threadID, id)
        XCTAssertEqual(store.selectedTurn, .init(id: "turn", date: "2026-12-26"))
        XCTAssertEqual(store.offset, 60)
        store.selectTurn(nil)
        XCTAssertEqual(store.offset, 40)
        store.open(nil)
        XCTAssertEqual(store.offset, 20)
        XCTAssertNil(store.report)
    }

    func testDashboardProcessStateRestoresSelectionWithoutReports() throws {
        let store = UsageStore()
        store.dashboardIsVisible = false
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 890, height: 580),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let dashboard = DashboardView(store: store)
        window.contentView = dashboard
        dashboard.show(.details)
        let thread = UsageConversation.ID(client: "codex", sessionId: "selected")
        store.selectConversation(.init(id: thread, title: "Title", lastDate: "2026-12-23", model: nil, lastTimestampMs: nil))
        store.dateRange = .custom
        store.filter = UsageFilter(from: "2026-12-21", to: "2026-12-24", client: "codex", model: "a", offset: 100)
        store.turnClient = "codex"
        store.turnModel = "b"
        store.conversations.open(thread)
        store.activity = ActivityReport(revision: 42, from: "2026-01-01", to: "2026-12-31", daily: [], modelDays: [])
        let data = try XCTUnwrap(dashboard.processState())
        XCTAssertLessThan(data.count, 4096)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("revision"))
        let next = UsageStore()
        let restored = DashboardView(store: next, restoring: data)
        XCTAssertTrue(next.recordsAreActive)
        XCTAssertEqual(next.dateRange, .custom)
        XCTAssertEqual(next.reportSelection, store.reportSelection)
        XCTAssertEqual(next.recordConversation?.title, "Title")
        XCTAssertEqual(next.turnClient, store.turnClient)
        XCTAssertEqual(next.turnModel, store.turnModel)
        XCTAssertEqual(next.conversations.navigation, store.conversations.navigation)
        XCTAssertNil(next.activity)
        XCTAssertNotNil(restored.processState())
    }

    func testDashboardProcessStateAdvancesRelativeDatesAndIgnoresInvalidInput() throws {
        let store = UsageStore()
        store.selectDateRange(.today, now: Date(timeIntervalSince1970: 0))
        store.filter.offset = 50
        let data = try XCTUnwrap(DashboardView(store: store).processState())
        let restored = UsageStore()
        _ = DashboardView(store: restored, restoring: data)
        XCTAssertEqual(restored.dateRange, .today)
        XCTAssertEqual(restored.filter.from, UsageStore.day(.now))
        XCTAssertEqual(restored.filter.to, restored.filter.from)
        XCTAssertEqual(restored.filter.offset, 0)
        let fallback = UsageStore()
        let previous = fallback.filter
        _ = DashboardView(store: fallback, restoring: Data("invalid".utf8))
        XCTAssertEqual(fallback.filter, previous)
    }

    func testDashboardPagePositionsAndSelectionsSurviveEncoding() throws {
        func roundTrip<T: Codable>(_ state: T) throws -> T {
            try JSONDecoder().decode(T.self, from: JSONEncoder().encode(state))
        }
        let filter = UsageFilter(from: "2026-12-24", to: "2026-12-24")
        let date = Date(timeIntervalSinceReferenceDate: 123456)
        let overview = try roundTrip(OverviewView.Restoration(
            filter: filter, scope: .remote("mac"), offset: 520, pinned: date, metric: .cost, expanded: ["codex"],
            history: .init(pinned: "2026-12-24", metric: .cost, average: false, client: "codex", expanded: true),
            previousRange: .init(range: "week", from: "2026-12-18", to: "2026-12-24"), inspected: "2026-12-24"))
        XCTAssertEqual(overview.scope, .remote("mac"))
        XCTAssertEqual(overview.offset, 520)
        XCTAssertEqual(overview.pinned, date)
        XCTAssertEqual(overview.history.client, "codex")
        XCTAssertEqual(overview.previousRange?.range, "week")
        let position = NSPoint(x: 42, y: 123)
        let records = try roundTrip(RecordWorkspace.Restoration(filter: filter, position: position, selectedID: "record"))
        XCTAssertEqual(records.position, position)
        XCTAssertEqual(records.selectedID, "record")
        let turns = try roundTrip(TurnsView.Restoration(
            query: .init(from: filter.from, to: filter.to), order: .duration, search: "review", page: 2,
            selectedID: "turn", chartID: "mark", bucket: date, offset: position))
        XCTAssertEqual(turns.order, .duration)
        XCTAssertEqual(turns.offset, position)
        XCTAssertEqual(turns.bucket, date)
        XCTAssertEqual(turns.selectedID, "turn")
    }

    func testDashboardHotReopenRetainsPagesThenEvictsAndRestoresAfterLongHide() async throws {
        let (store, _) = try await makeScanRecoveryStore()
        await store.refresh()
        XCTAssertEqual(store.todaySpeed, 12.5)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 890, height: 580),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        let dashboard = DashboardView(store: store, hiddenRetention: .milliseconds(100))
        window.contentView = dashboard
        window.orderBack(nil)
        dashboard.layoutSubtreeIfNeeded()
        func overview(_ view: NSView) -> OverviewView? {
            if let page = view as? OverviewView { return page }
            for child in view.subviews {
                if let page = overview(child) { return page }
            }
            return nil
        }
        let original = overview(dashboard)
        XCTAssertNotNil(original)
        store.dashboardIsVisible = false
        await Task.yield()
        dashboard.prepareForDisplay()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(overview(dashboard) === original)
        XCTAssertNotNil(store.report)

        let selection = store.reportSelection
        store.dashboardIsVisible = false
        for _ in 0..<100 where store.report != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotEqual(overview(dashboard)?.isActive, true)
        XCTAssertNil(store.report)
        XCTAssertNil(store.activity)
        XCTAssertNil(store.catalog)
        XCTAssertNotNil(store.today)
        XCTAssertEqual(store.todaySpeed, 12.5)
        XCTAssertTrue(window.contentView === dashboard)
        dashboard.prepareForDisplay()
        for _ in 0..<200 where overview(dashboard)?.isActive != true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(overview(dashboard))
        // The previous first screen may be retained if it was small and at the top.
        XCTAssertTrue(overview(dashboard)?.isActive == true)
        XCTAssertEqual(store.reportFilter, selection)
    }

    func testSpeedPageRefreshesOnceAfterScansWhileAwayOrHidden() async throws {
        let (store, root) = try await makeScanRecoveryStore()
        let query = TurnQuery(from: "2026-11-15", to: "2026-11-21")
        let log = root.appending(path: "page-turns")
        func requests() throws -> Int {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count
        }

        await store.loadAgentTurns(query)
        store.pauseAgentTurns()
        await store.loadAgentTurns(query)
        XCTAssertEqual(try requests(), 1, "Reopening a fresh report reuses it")

        store.pauseAgentTurns()
        await store.consume(Self.scanFinished)
        await store.consume(Self.scanFinished)
        XCTAssertEqual(try requests(), 1, "The daily HUD refresh must not request the page's full date range")
        await store.loadAgentTurns(query)
        XCTAssertEqual(try requests(), 2)

        store.dashboardIsVisible = false
        await store.consume(Self.scanFinished)
        await store.loadAgentTurns(query)
        XCTAssertEqual(try requests(), 2, "Retaining a hidden window must not resubscribe the speed page")
        store.dashboardIsVisible = true
        await store.loadAgentTurns(query)
        await store.loadAgentTurns(query)
        XCTAssertEqual(try requests(), 3)
        await store.consume(Self.scanFinished)
        XCTAssertEqual(try requests(), 4, "The active page stays current")
    }

    private static let scanFinished = EngineEnvelope(version: 1, id: nil, result: nil, error: nil,
                                                     event: "scanFinished", payload: nil, message: nil, revision: nil)

    private func dashboardWindow(_ store: UsageStore, order: Bool = true) -> (NSWindow, DashboardView) {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1240, height: 610),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let dashboard = DashboardView(store: store, hiddenRetention: .milliseconds(60))
        window.contentView = dashboard
        if order { window.orderBack(nil) }
        dashboard.layoutSubtreeIfNeeded()
        return (window, dashboard)
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        if let match = view as? T { return [match] }
        return view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func waitForDashboard(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Dashboard state did not settle", file: file, line: line)
    }

    func testConversationFiltersRepopulateInPlaceAfterRealPageEviction() async throws {
        let (store, root) = try await makeScanRecoveryStore(dashboard: true)
        await store.refresh()
        XCTAssertEqual(store.catalog?.clients.first?.key, "codex")
        XCTAssertEqual(store.activity?.daily.count, 1)
        let (window, dashboard) = dashboardWindow(store)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        dashboard.show(.conversations)
        try await waitForDashboard { store.conversations.report != nil }
        let original = try XCTUnwrap(descendants(ConversationsView.self, in: dashboard).first)
        store.dashboardIsVisible = false
        try await waitForDashboard { store.report == nil && original.superview == nil }
        XCTAssertNil(store.activity)
        XCTAssertNil(store.catalog)
        XCTAssertNil(store.conversations.report)
        // A changed ledger invalidates the independent, bounded first-screen cache.
        try Data().write(to: root.appending(path: "new-revision"))
        await store.refresh()
        dashboard.prepareForDisplay()
        try await waitForDashboard { store.conversations.report != nil }
        let rebuilt = try XCTUnwrap(descendants(ConversationsView.self, in: dashboard).first)
        XCTAssertFalse(rebuilt === original)
        XCTAssertNil(store.report)
        try Data().write(to: root.appending(path: "hold-catalog"))
        let button = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? DashboardFilterButton }.first)
        button.invoke()
        let popup = try XCTUnwrap(button.popup)
        popup.animates = false
        defer { popup.close() }
        let panel = try XCTUnwrap(popup.contentViewController?.view)
        try await waitForDashboard { FileManager.default.fileExists(atPath: root.appending(path: "catalog-waiting").path) }
        XCTAssertTrue(descendants(WorkspaceDropdown<String>.self, in: panel).isEmpty)
        let duplicate = Task { await store.ensureCatalog() }
        await Task.yield()
        try Data().write(to: root.appending(path: "resume"))
        await duplicate.value
        try await waitForDashboard { self.descendants(WorkspaceDropdown<String>.self, in: panel).count == 3 }
        XCTAssertTrue(button.popup === popup)
        XCTAssertEqual(descendants(WorkspaceDropdown<String>.self, in: panel).map(\.options),
                       [["", "codex"], ["", "openai"], ["", "test-model"]])
        let reads = try String(contentsOf: root.appending(path: "catalog-reads"), encoding: .utf8)
        XCTAssertEqual(reads.split(separator: "\n").count, 2)
        XCTAssertNil(store.report, "The conversation filter must not restore the whole overview")
    }

    func testCatalogFailureRetriesWithoutReopeningAndHiddenReadCannotRepopulate() async throws {
        let (store, root) = try await makeScanRecoveryStore(dashboard: true)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let button = DashboardFilterButton(store: store) { _ in }
        button.refresh(speed: false, scope: .all)
        button.frame = .init(x: 16, y: 50, width: 110, height: 28)
        window.contentView?.addSubview(button)
        window.orderBack(nil)
        defer { button.popup?.close(); window.close() }
        try Data().write(to: root.appending(path: "fail-first-catalog"))
        button.invoke()
        let panel = try XCTUnwrap(button.popup?.contentViewController?.view)
        try await waitForDashboard { self.descendants(ActionButton.self, in: panel).contains { $0.title == L("action.retry") } }
        let devices = try XCTUnwrap(descendants(WorkspaceDropdown<OverviewDeviceScope>.self, in: panel).first)
        XCTAssertEqual(devices.options, [.all, .local])
        let retry = try XCTUnwrap(descendants(ActionButton.self, in: panel).first { $0.title == L("action.retry") })
        try Data().write(to: root.appending(path: "hold-catalog"))
        retry.invoke()
        try await waitForDashboard { FileManager.default.fileExists(atPath: root.appending(path: "catalog-waiting").path) }
        store.dashboardIsVisible = false
        store.releaseHiddenDashboard()
        try Data().write(to: root.appending(path: "resume"))
        _ = try await store.engine.request("status", as: EngineStatus.self)
        XCTAssertNil(store.catalog)
        store.dashboardIsVisible = true
        await store.ensureCatalog()
        XCTAssertEqual(store.catalog?.models.map(\.key), ["test-model"])
    }

    func testRetainedOverviewSurvivesSlowNewRevisionOnlyForSameSelection() async throws {
        let (store, root) = try await makeScanRecoveryStore(dashboard: true)
        await store.refresh()
        let (window, dashboard) = dashboardWindow(store)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        let original = try XCTUnwrap(descendants(OverviewView.self, in: dashboard).first)
        XCTAssertTrue(original.isActive)
        store.dashboardIsVisible = false
        try await waitForDashboard { store.report == nil }
        XCTAssertNotNil(original.superview)
        XCTAssertEqual(store.activity?.daily.count, 1)
        try Data().write(to: root.appending(path: "new-revision"))
        await store.refresh()
        XCTAssertEqual(store.today?.revision, 2)
        try Data().write(to: root.appending(path: "hold-report"))
        dashboard.prepareForDisplay()
        try await waitForDashboard { FileManager.default.fileExists(atPath: root.appending(path: "report-waiting").path) }
        XCTAssertFalse(original.isHidden)
        try await Task.sleep(for: .milliseconds(360))
        XCTAssertFalse(original.isHidden)
        XCTAssertNil(store.report)
        try Data().write(to: root.appending(path: "resume"))
        try await waitForDashboard { original.isActive && store.report?.revision == 2 }
        XCTAssertFalse(original.isHidden)
        store.dashboardIsVisible = false
        try await waitForDashboard { store.report == nil }
        store.filter.client = "other"
        try Data().write(to: root.appending(path: "fail-report"))
        dashboard.prepareForDisplay()
        // A filter change hides the retained page before the error view is mounted.
        try await waitForDashboard {
            store.reportLoadError != nil && original.isHidden
                && !self.descendants(WorkspaceRecoveryView.self, in: dashboard).isEmpty
        }
        XCTAssertNil(store.report)
        XCTAssertEqual(self.descendants(WorkspaceRecoveryView.self, in: dashboard).count, 1)
    }

    func testLanguageReplacementRestoresSelectedRecordAndScroll() async throws {
        let (store, _) = try await makeScanRecoveryStore(dashboard: true)
        await store.refresh()
        let (window, dashboard) = dashboardWindow(store)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        dashboard.show(.details)
        dashboard.layoutSubtreeIfNeeded()
        let workspace = try XCTUnwrap(descendants(RecordWorkspace.self, in: dashboard).first)
        let item = try XCTUnwrap(store.report?.details.last)
        workspace.restore(.init(filter: store.reportSelection, position: .init(x: 0, y: 170), selectedID: item.id))
        let before = workspace.restoration(cancelRequests: false)
        XCTAssertGreaterThan(before.position.y, 0)
        XCTAssertEqual(before.selectedID, item.id)
        dashboard.changeLanguage()
        let replacement = try XCTUnwrap(window.contentView as? DashboardView)
        replacement.layoutSubtreeIfNeeded()
        let current = try XCTUnwrap(descendants(RecordWorkspace.self, in: replacement).first)
        let after = current.restoration(cancelRequests: false)
        XCTAssertEqual(after.selectedID, before.selectedID)
        XCTAssertEqual(after.position.y, before.position.y, accuracy: 1)
    }

    func testSpeculativeChildCanMountHostChartWithoutAnyAdditionalRead() async throws {
        let (store, root) = try await makeScanRecoveryStore(dashboard: true)
        let cached = try await store.engine.request("overview", payload: .encode(store.reportSelection), as: UsageReport.self)
        let log = root.appending(path: "operations")
        let before = try String(contentsOf: log, encoding: .utf8)
        store.startDashboard(page: DashboardPage(filter: store.reportSelection, report: cached))
        let (window, dashboard) = dashboardWindow(store, order: false)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        dashboard.prepareCachedOverview()
        dashboard.layoutSubtreeIfNeeded()
        let overview = try XCTUnwrap(descendants(OverviewView.self, in: dashboard).first)
        let chart = try XCTUnwrap(descendants(UsageTrendChart.self, in: overview).first)
        XCTAssertGreaterThan(chart.bounds.width, 0)
        XCTAssertFalse(overview.isActive)
        XCTAssertFalse(store.dashboardIsVisible)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), before)
        dashboard.prepareForDisplay()
        try await waitForDashboard { overview.isActive && store.activity != nil }
        XCTAssertTrue(descendants(OverviewView.self, in: dashboard).first === overview)
        XCTAssertNil(store.todaySpeed)
    }

    func testChildWaitsForPresentationAndLeavesLiveReadingsToHost() async throws {
        let (store, root) = try await makeScanRecoveryStore(dashboard: true)
        store.startDashboard(page: nil)
        let (window, dashboard) = dashboardWindow(store)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        await store.consume(Self.scanFinished)
        await store.refreshToday()
        let log = root.appending(path: "operations")
        XCTAssertFalse(store.dashboardIsVisible)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        dashboard.prepareForDisplay()
        try await waitForDashboard { store.activity != nil && store.status != nil }
        XCTAssertNotNil(store.report)
        let operations = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(operations.filter { $0 == "overview" }.count, 1)
        XCTAssertFalse(operations.contains("liveUsage"))
        XCTAssertFalse(operations.contains("turnSpeed"))
        XCTAssertNil(store.catalog)
    }

    private func makeScanRecoveryStore(dashboard: Bool = false) async throws -> (UsageStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-recovery-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if dashboard { try Data().write(to: root.appending(path: "dashboard")) }
        let helper = root.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys, time
        root = pathlib.Path(sys.argv[2])
        seen = set()
        dashboard = (root / 'dashboard').exists()
        def wait_for(name):
            if (root / ('hold-' + name)).exists():
                (root / (name + '-waiting')).touch()
                for _ in range(500):
                    if (root / 'resume').exists(): return
                    time.sleep(0.01)
        for line in sys.stdin:
            request = json.loads(line)
            op, payload = request['operation'], request['payload']
            response = dict(version=1, id=request['id'])
            revision = 2 if (root / 'new-revision').exists() else 1
            summary = dict(tokens=0, tokenBreakdown=dict(input=0, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                           unpricedTokens=0, costStatus='unknown', recordCount=0, activeDays=0)
            def groups(key): return [dict(key=key, summary=summary)] if dashboard else []
            with (root / 'operations').open('a') as log: print(op, file=log)
            if op == 'scan' and (root / 'queue-scan').exists():
                response['result'] = dict(started=False, queued=True)
                (root / 'scan-queued').touch()
            elif op in ('scan', 'activity') and op not in seen and not dashboard:
                response['error'] = dict(code='timeout', message=op.capitalize() + ' timed out')
            elif op == 'scan':
                (root / 'scan-accepted').touch()
                response['result'] = dict(started=True)
            elif op == 'status':
                response['result'] = dict(scanning=False, dataDirectory=str(root), revision=revision, refreshingPrices=False)
            elif op == 'activity':
                (root / 'activity-retried').touch()
                response['result'] = dict(revision=revision, daily=groups(payload['to']), modelDays=[], **{'from':payload['from'], 'to':payload['to']})
            elif op == 'liveUsage' and (root / 'fail-today').exists():
                response['error'] = dict(code='timeout', message='Today timed out')
            elif op == 'turnSpeed':
                assert payload['timestampToMs'] > payload['timestampFromMs']
                response['result'] = dict(averageSpeed=12.5)
            elif op == 'overview' and not payload and (root / 'fail-first-catalog').exists() and op not in seen:
                response['error'] = dict(code='timeout', message='Catalog timed out')
            elif op in ('overview', 'liveUsage'):
                if op == 'overview' and dashboard:
                    if not payload:
                        with (root / 'catalog-reads').open('a') as log: print(op, file=log)
                    wait_for('report' if payload else 'catalog')
                if op == 'overview' and payload and (root / 'fail-report').exists():
                    response['error'] = dict(code='timeout', message='Report timed out')
                else:
                    rows = [dict(source='test', batchId='b', key=str(i), client='codex', provider='openai',
                                 model='test-model', date='2026-12-10', tokens=summary['tokenBreakdown'], metadata={})
                            for i in range(40)] if dashboard and op == 'overview' else []
                    response['result'] = dict(revision=revision, summary=summary, daily=[], clients=groups('codex'),
                                              providers=groups('openai'), models=groups('test-model'), details=rows)
            elif op == 'conversationReport':
                response['result'] = dict(revision=revision, total=0, sessions=[], turns=[], details=[], timings=[])
            elif op == 'turnAnalytics':
                if 'timestampFromMs' not in payload:
                    with (root / 'page-turns').open('a') as log: print('page', file=log)
                response['result'] = dict(revision=1, models=[], clients=[], capabilities=[], turns=[])
            seen.add(op)
            print(json.dumps(response), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: root)
        }
        try await engine.start()
        return (UsageStore(engine: engine, directory: root), root)
    }

    func testDateSelectionKeepsPreviousReportAndOnlyRequestsNewRange() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-range-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "worker.py")
        let script = #"""
        #!/usr/bin/python3
        import json, pathlib, sys, time
        root = pathlib.Path(sys.argv[2])
        for line in sys.stdin:
            r = json.loads(line)
            p, operation = r['payload'], r['operation']
            with (root / 'requests').open('a') as log:
                print(operation, file=log)
            if operation == 'overview':
                tokens = 100 if p['from'] == '2026-11-14' else 200
                if tokens == 200:
                    (root / 'waiting').touch()
                    while not (root / 'release').exists(): time.sleep(.01)
                summary = dict(tokens=tokens,tokenBreakdown=dict(input=tokens,output=0,cacheRead=0,cacheWrite=0,reasoning=0),unpricedTokens=0,costStatus='unknown',recordCount=1,activeDays=1)
                result = dict(revision=1,summary=summary,daily=[],clients=[],providers=[],models=[],details=[])
            else:
                result = dict(revision=1,daily=[],modelDays=[])
                result.update({k:p[k] for k in ('from','to')})
            print(json.dumps(dict(version=1,id=r['id'],result=result)),flush=True)
        """#
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        let store = UsageStore(engine: engine, directory: root)
        let now = try XCTUnwrap(Localization.date("2026-11-18"))
        store.dateRange = .custom
        let first = UsageFilter(from: "2026-11-14", to: "2026-11-14")
        let second = UsageFilter(from: "2026-11-15", to: "2026-11-15")
        try await engine.start()
        store.filter = first
        await store.refreshSelection(first, now: now)
        XCTAssertEqual(store.report?.summary.tokens, 100)
        XCTAssertNotNil(store.activity)
        store.filter = second
        let refresh = Task { await store.refreshSelection(second, now: now) }
        let waiting = root.appending(path: "waiting")
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: waiting.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: waiting.path))
        XCTAssertTrue(store.loading)
        XCTAssertEqual(store.reportFilter, first)
        XCTAssertEqual(store.report?.summary.tokens, 100)
        // Returning to the displayed date should end the wait immediately.
        store.filter = first
        await store.refreshSelection(first, now: now)
        XCTAssertFalse(store.loading)
        try Data().write(to: root.appending(path: "release"))
        await refresh.value
        XCTAssertEqual(store.reportFilter, first)
        XCTAssertEqual(store.report?.summary.tokens, 100)
        store.filter = second
        await store.refreshSelection(second, now: now)
        await engine.stop()
        XCTAssertFalse(store.loading)
        XCTAssertEqual(store.reportFilter, second)
        XCTAssertEqual(store.report?.summary.tokens, 200)
        let requests = try String(contentsOf: root.appending(path: "requests"), encoding: .utf8)
        XCTAssertEqual(requests.split(separator: "\n"), ["overview", "activity", "overview", "overview"])
    }

    func testRestoreRefreshesCachedDatesEvenWhenTheWorkerRevisionMatches() async throws {
        let data = FileManager.default.temporaryDirectory.appending(path: "Tokenory-restore-\(UUID())")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let helper = data.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        root = pathlib.Path(sys.argv[2])
        restored = root / 'restored'
        if sys.argv[3] == 'restore':
            restored.touch()
            sys.exit(0)
        for line in sys.stdin:
            request = json.loads(line)
            op, payload = request['operation'], request['payload']
            response = dict(version=1, id=request['id'])
            if op in ('overview', 'liveUsage'):
                tokens = 100 if restored.exists() else 200
                summary = dict(tokens=tokens, tokenBreakdown=dict(input=tokens, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                               unpricedTokens=tokens, costStatus='unknown', recordCount=1, activeDays=1)
                response['result'] = dict(revision=2, summary=summary, daily=[], clients=[], providers=[], models=[], details=[])
            elif op == 'activity':
                response['result'] = dict(revision=2, daily=[], modelDays=[], **{'from':payload['from'], 'to':payload['to']})
            elif op == 'status':
                response['result'] = dict(scanning=False, dataDirectory=str(root), revision=2, refreshingPrices=False)
            elif op == 'turnAnalytics':
                models = ['saved-model'] if restored.exists() else ['live-model']
                response['result'] = dict(revision=2, models=models, clients=[], capabilities=[], turns=[])
            else:
                response['result'] = {}
            print(json.dumps(response), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: data)
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: data)
        }
        try await engine.start()
        let store = UsageStore(engine: engine, directory: data)
        store.dateRange = .custom
        let earlier = UsageFilter(from: "2026-10-01", to: "2026-10-01")
        let later = UsageFilter(from: "2026-10-02", to: "2026-10-02")
        store.filter = earlier
        await store.refreshSelection(earlier)
        XCTAssertEqual(store.report?.summary.tokens, 200)
        store.filter = later
        await store.refreshSelection(later)
        XCTAssertEqual(store.report?.summary.tokens, 200)
        await store.loadAgentTurns(TurnQuery(from: "2026-10-01", to: "2026-10-02", model: nil, client: nil))
        XCTAssertEqual(store.turnAnalytics?.models, ["live-model"])

        try await store.restore(from: data.appending(path: "backup.sqlite3"))
        XCTAssertEqual(store.report?.summary.tokens, 100)
        XCTAssertEqual(store.today?.summary.tokens, 100)
        XCTAssertEqual(store.turnAnalytics?.models, ["saved-model"])
        store.filter = earlier
        await store.refreshSelection(earlier)

        XCTAssertEqual(store.report?.summary.tokens, 100)
    }

    func testOlderFullRefreshCannotReplaceNewDayMenuMetrics() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-today-race-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helper = root.appending(path: "worker.py")
        // Hold yesterday's replies until today's refresh has committed, then release them.
        let script = #"""
        #!/usr/bin/python3
        import json, pathlib, sys, threading, time
        root = pathlib.Path(sys.argv[2])
        lock = threading.Lock()
        threads = []
        def reply(r):
            p = r['payload']; op = r['operation']; day = p.get('from')
            old = day == '2026-11-14' and p.get('to') == day
            if op == 'turnSpeed':
                old = p['timestampFromMs'] == OLD_START
            if old and op in ('liveUsage', 'turnSpeed'):
                (root / 'waiting').touch()
                while not (root / 'release').exists(): time.sleep(.01)
            tokens = 100 if old else 200
            summary = dict(tokens=tokens, tokenBreakdown=dict(input=0,output=tokens,cacheRead=0,cacheWrite=0,reasoning=0), knownEstimatedCostUsd=0, unpricedTokens=0, costStatus='priced',recordCount=1,activeDays=1)
            if op in ('overview', 'liveUsage'):
                result = dict(revision=1,summary=summary,daily=[],clients=[],providers=[],models=[],details=[])
            elif op == 'turnSpeed':
                result = dict(averageSpeed=tokens)
            elif op == 'activity':
                result = dict(revision=1,from_=p.get('from'),to=p.get('to'),daily=[],modelDays=[])
                result['from'] = result.pop('from_')
            elif op == 'status':
                result = dict(scanning=False,dataDirectory=str(root),revision=1,refreshingPrices=False)
            else:
                turn = dict(client='codex',durationEstimated=False,id=day,sessionId='s',turnId=day,project='p',model='m',startMs=1,endMs=1001,durationMs=1000,generatedTokens=tokens,requests=1,toolCalls=0)
                result = dict(revision=1,models=['m'],clients=['codex'],capabilities=[],turns=[turn])
            with lock:
                print(json.dumps(dict(version=1,id=r['id'],result=result)),flush=True)
        for line in sys.stdin:
            t = threading.Thread(target=reply,args=(json.loads(line),));t.start();threads.append(t)
        for t in threads: t.join()
        """#
        let oldStart = LocalUsageDay(now: Localization.date("2026-11-14")!).startMs
        try Data(script.replacingOccurrences(of: "OLD_START", with: String(oldStart)).utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        let store = UsageStore(engine: engine, directory: root)
        store.dateRange = .all
        try await engine.start()
        let midnight = Localization.date("2026-11-15")!
        let old = Task { await store.refresh(now: midnight.addingTimeInterval(-60)) }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appending(path: "waiting").path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "waiting").path))
        await store.refreshToday(now: midnight.addingTimeInterval(60))
        XCTAssertEqual(store.today?.summary.tokens, 200)
        XCTAssertEqual(store.todaySpeed, 200)
        try Data().write(to: root.appending(path: "release"))
        await old.value
        XCTAssertEqual(store.today?.summary.tokens, 200)
        XCTAssertEqual(store.todaySpeed, 200)
        await engine.stop()
        XCTAssertEqual(store.todayDay, "2026-11-15")
        XCTAssertNil(store.todayUsageError)
        await store.refreshToday(now: midnight.addingTimeInterval(120))
        XCTAssertNotNil(store.todayUsageError)
        XCTAssertEqual(store.todayDay, "2026-11-15")
        try FileManager.default.removeItem(at: root)
    }

}

extension UsageStoreTests {
    func testSuccessfulRestoreWithMissingWorkerOnlyRequestsReconnectionOrInstall() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "restore-only")
        try """
        #!/bin/sh
        test "$3" = restore || exit 1
        chmod -x "$0"
        """.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let store = UsageStore(engine: EngineClient(helper: helper, directory: root), directory: root)
        try await store.restore(from: root.appending(path: "test.backup"))
        XCTAssertFalse(store.connected)
        XCTAssertEqual(store.errorAction, .reinstall)
    }
}
