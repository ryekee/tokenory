// [INPUT]: Isolated Codex and Claude logs, the bundled engine, real AppKit views and controlled asynchronous replies.
// [OUTPUT]: Live navigation, bounded page restoration, full-day headers, separate same-day and midnight drill-down fixtures, and aligned readings.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class ConversationTests: XCTestCase {
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("Timed out waiting for the conversation view", file: file, line: line)
    }

    func testInactivePagesAndMenuDoNoWorkAndOutdatedSearchIsDiscarded() async throws {
        actor Requests {
            var values: [ConversationQuery] = []
            func load(_ query: ConversationQuery) async -> ConversationReport {
                values.append(query)
                if query.search == "older" {
                    // Simulate a transport that delivers even after cancellation.
                    await Task.detached { try? await Task.sleep(for: .milliseconds(350)) }.value
                }
                return .init(revision: 1, total: query.search == "older" ? 9 : 1, sessions: [], turns: [], details: [], timings: [])
            }
        }
        let requests = Requests()
        let state = ConversationStore { await requests.load($0) }
        state.showPage(filter: .init())
        try await waitFor { state.report != nil }
        state.find("older")
        try await Task.sleep(for: .milliseconds(240))
        state.find("latest")
        try await waitFor { state.report?.total == 1 }
        try await Task.sleep(for: .milliseconds(230))
        XCTAssertEqual(state.report?.total, 1)
        state.pause()
        state.changed()
        await state.prepareMenu()
        state.setMenuVisible(false)
        state.changed()
        let values = await requests.values
        XCTAssertEqual(values.map(\.search), ["", "older", "latest", ""])
        XCTAssertEqual(values.map(\.activeOnly), [false, false, false, true])
        XCTAssertEqual(ConversationText.price(nil, partial: true), "—")
        XCTAssertEqual(ConversationText.price(0, partial: false), "$0.00")
        XCTAssertEqual(ConversationText.price(1.23, partial: true), "≈$1.23")
    }

    private func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    func testConversationRestorationDoesNotReapplyElasticOverscroll() async throws {
        let sessions = (0..<12).map { index in
            ConversationSummary(client: "codex", id: String(index), title: nil, model: nil, lastMs: 0,
                                expiresMs: nil, turnCount: 1, durationMs: 1_000, speed: nil, averageSpeed: nil,
                                tokens: 12, cost: nil, partial: false, requests: 1, records: 1)
        }
        let state = ConversationStore { _ in
            .init(revision: 1, total: sessions.count, sessions: sessions, turns: [], details: [], timings: [])
        }
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                               conversations: state)
        state.showPage(filter: store.filter)
        try await waitFor { state.report != nil }
        func mount(_ saved: ConversationsView.Restoration? = nil) throws -> (ConversationsView, NSScrollView) {
            let view = ConversationsView(store: store, restoring: saved)
            view.frame = .init(x: 0, y: 0, width: 760, height: 360)
            view.activate(filter: store.filter)
            view.layoutSubtreeIfNeeded()
            return (view, try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first))
        }
        let (first, scroll) = try mount()
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -30))
        XCTAssertLessThan(scroll.contentView.bounds.minY, 0)
        let saved = first.restoration()
        first.pause()
        let (second, restored) = try mount(saved)
        defer { second.pause() }
        XCTAssertEqual(restored.contentView.bounds.minY, 0)
    }

    func testLiveToolsRefreshOnActivityAndExpireWithoutALedgerWrite() async throws {
        actor Activity {
            var deadline = Date.now.addingTimeInterval(60)
            var updated = false
            func startExpiry() {
                updated = true
                deadline = .now.addingTimeInterval(1)
            }
            func read() -> ConversationReport {
                let row = ConversationSummary(client: "claude", id: "pending", title: nil,
                                              model: updated ? "claude-sonnet-4" : nil, lastMs: 0,
                                              expiresMs: Int64(deadline.timeIntervalSince1970 * 1000),
                                              turnCount: 0, durationMs: 0, speed: nil, averageSpeed: nil,
                                              tokens: 0, cost: nil, partial: false, requests: nil, records: 0)
                let rows = Date.now < deadline ? [row] : []
                return .init(revision: 1, total: rows.count, sessions: rows, turns: [], details: [], timings: [])
            }
        }
        let source = Activity()
        let state = ConversationStore { _ in await source.read() }
        state.changed(revision: 1)
        state.showPage(filter: .init())
        await state.prepareMenu()
        defer { state.pause(); state.setMenuVisible(false) }
        try await waitFor { state.report?.sessions.count == 1 && state.live.count == 1 }
        let pending = try XCTUnwrap(state.live.first)
        XCTAssertEqual(pending.costText, "—")
        XCTAssertEqual(pending.speedText, "—")
        await source.startExpiry()
        state.changed(revision: 1)
        try await waitFor { state.report?.sessions.first?.model != nil && state.live.first?.model != nil }
        XCTAssertEqual(state.report?.sessions, state.live)
        try await waitFor { state.report?.sessions.isEmpty == true && state.live.isEmpty }
    }

    func testCopySessionIDUsesOnlyTheRawID() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let id = UUID().uuidString
        let button = ConversationsView.copyIDButton(id, pasteboard: pasteboard)
        XCTAssertEqual(button.toolTip, L("conversation.copy_id"))
        button.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), id)
    }

    private func checkConversationColumns(_ rows: [NSButton], longTitle: String) throws {
        var reference: [NSRect]?
        var models = Set<String>()
        var requests = Set<String>()
        for row in rows {
            let labels = row.subviews.compactMap { $0 as? NSTextField }
            func field(_ key: String) throws -> NSTextField {
                try XCTUnwrap(labels.first { $0.identifier?.rawValue == "conversation-" + key })
            }
            XCTAssertNil(row.toolTip)
            let title = try field("title")
            let fields = try ["model", "time", "requests"].map(field)
            let frames = fields.map(\.frame)
            if let reference { XCTAssertEqual(frames, reference) }
            reference = frames
            XCTAssertEqual(fields[0].frame.minX, title.frame.minX)
            XCTAssertEqual(title.toolTip, title.stringValue == longTitle ? longTitle : nil)
            XCTAssertEqual(try XCTUnwrap(title.cell).cellSize.width > title.bounds.width, title.stringValue == longTitle)
            models.insert(fields[0].stringValue)
            requests.insert(fields[2].stringValue)
            for field in fields {
                XCTAssertNil(field.toolTip)
                XCTAssertTrue(row.bounds.contains(field.frame))
                XCTAssertLessThanOrEqual(try XCTUnwrap(field.cell).cellSize.width, field.bounds.width)
                XCTAssertFalse(labels.contains { $0 !== field && $0.frame.intersects(field.frame) })
                XCTAssertTrue(row.accessibilityLabel()?.contains(field.stringValue) == true)
            }
        }
        XCTAssertGreaterThan(models.count, 1)
        XCTAssertGreaterThan(requests.count, 1)
    }

    private func checkTurnColumns(live: NSButton, stopped: NSButton, completed: NSButton) async throws {
        func fields(_ row: NSButton) throws -> [NSTextField] {
            let labels = row.subviews.compactMap { $0 as? NSTextField }
            let fields = try ["model", "duration", "requests"].map { key in
                try XCTUnwrap(labels.first { $0.identifier?.rawValue == "conversation-" + key })
            }
            let title = try XCTUnwrap(labels.first { $0.identifier?.rawValue == "conversation-title" })
            XCTAssertEqual(title.frame.minX, fields[0].frame.minX)
            XCTAssertLessThan(title.frame.maxY, fields[0].frame.minY)
            XCTAssertEqual(fields[0].frame.minY, fields[1].frame.minY)
            XCTAssertEqual(fields[1].frame.minY, fields[2].frame.minY)
            for label in labels {
                XCTAssertTrue(row.bounds.contains(label.frame))
                XCTAssertFalse(labels.contains { $0 !== label && $0.frame.intersects(label.frame) })
                XCTAssertLessThanOrEqual(try XCTUnwrap(label.cell).cellSize.width, label.bounds.width)
            }
            return fields
        }
        let active = try fields(live), previous = try fields(completed), interrupted = try fields(stopped)
        let frames = previous.map(\.frame)
        XCTAssertEqual(active.map(\.frame), frames)
        XCTAssertEqual(interrupted.map(\.frame), frames)
        XCTAssertNotEqual(active[0].stringValue, interrupted[0].stringValue)
        XCTAssertEqual(previous[1].stringValue, "1:00:32")
        XCTAssertEqual(previous[2].stringValue, LF("conversation.requests", Int64(10)))
        XCTAssertEqual(interrupted[1].stringValue, "—")
        XCTAssertEqual(active[2].stringValue, LF("conversation.requests", Int64(1)))
        XCTAssertTrue(stopped.accessibilityLabel()?.contains(L("conversation.aborted")) == true)
        let elapsed = active[1].stringValue
        XCTAssertFalse(elapsed.isEmpty)
        try await waitFor { active[1].stringValue != elapsed }
        XCTAssertEqual(active.map(\.frame), frames)
        XCTAssertEqual(live.accessibilityValue() as? String, active[1].stringValue)
        XCTAssertEqual(previous[1].stringValue, "1:00:32")
    }

    private func snapshot(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name + ".png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLiveToolsWithSharedSessionIDRouteAndFinishIndependently() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-live-tools-" + UUID().uuidString)
        let home = root.appending(path: "home"), data = root.appending(path: "data")
        let codex = home.appending(path: ".codex/sessions"), claude = home.appending(path: ".claude/projects/example")
        for directory in [data, codex, claude] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(EngineSettings(homeDir: home.path, intervalSeconds: 86400, timezone: "UTC",
                                               extraScanPaths: [:])).write(to: data.appending(path: "settings.json"))
        let id = "01912345-1234-7abc-8abc-abcdef123454"
        let codexID = UsageConversation.ID(client: "codex", sessionId: id)
        let claudeID = UsageConversation.ID(client: "claude", sessionId: id)
        let stamp = Date.now.addingTimeInterval(-60)
        func time(_ sec: Int) -> String { stamp.addingTimeInterval(Double(sec)).ISO8601Format() }
        let rollout = """
        {"timestamp":"\(time(0))","type":"session_meta","payload":{"id":"\(id)","source":"cli","thread_source":"user","model_provider":"openai"}}
        {"timestamp":"\(time(5))","type":"event_msg","payload":{"type":"task_started","turn_id":"coding"}}
        {"timestamp":"\(time(5))","type":"turn_context","payload":{"turn_id":"coding","model":"gpt-5.3-codex"}}
        {"timestamp":"\(time(5))","type":"event_msg","payload":{"type":"user_message","message":"input"}}
        {"timestamp":"\(time(15))","type":"token_usage_record","payload":{"turn_id":"coding","response_id":"c1","usage":{"input_tokens":64000,"output_tokens":500,"reasoning_output_tokens":0},"turn_token_usage":{"output_tokens":500,"reasoning_output_tokens":0}}}
        {"timestamp":"\(time(15))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":64000,"output_tokens":500},"total_token_usage":{"input_tokens":64000,"output_tokens":500}}}}
        """ + "\n"
        try Data(rollout.utf8).write(to: codex.appending(path: "rollout-2026-11-21T23-59-00-" + id + ".jsonl"))
        let file = claude.appending(path: id + ".jsonl")
        let transcript = """
        {"type":"custom-title","sessionId":"\(id)","customTitle":"Review the release notes"}
        {"type":"user","uuid":"qa-user-1","sessionId":"\(id)","timestamp":"\(time(1))","message":{"content":"input"}}
        {"type":"assistant","sessionId":"\(id)","timestamp":"\(time(3))","requestRef":"req-1","message":{"id":"r1","model":"claude-sonnet-4","usage":{"input_tokens":100,"output_tokens":40},"stop_reason":"end_turn"}}
        {"type":"user","uuid":"qa-user-2","sessionId":"\(id)","timestamp":"\(time(20))","message":{"content":"review"}}
        {"type":"assistant","sessionId":"\(id)","timestamp":"\(time(30))","requestRef":"req-2","message":{"id":"r2","model":"claude-sonnet-4","content":[{"type":"tool_use","id":"tool1","name":"Read","input":{}}],"usage":{"input_tokens":100,"output_tokens":80},"stop_reason":"tool_use"}}
        """ + "\n"
        try Data(transcript.utf8).write(to: file)

        let store = UsageStore(directory: data)
        let state = store.conversations
        store.selectDateRange(.all)
        store.start()
        defer {
            state.pause()
            Task { await store.engine.stop(); try? FileManager.default.removeItem(at: root) }
        }
        try await waitFor { store.status?.lastScan != nil }
        let menu = MenuBarView(store: store)
        menu.beginPresentation()
        defer { menu.endPresentation() }
        let surface = MenuBarSurface(content: menu, reduceTransparency: true)
        let panel = NSWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        panel.contentView = surface
        let dashboard = DashboardView(store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = dashboard
        for host in [panel, window] { host.isReleasedWhenClosed = false; host.orderBack(nil) }
        defer { window.contentView = nil; window.close(); panel.close() }
        func action(_ key: String, in view: NSView) -> ActionButton? {
            views(view).compactMap { $0 as? ActionButton }.first { $0.accessibilityIdentifier() == key }
        }
        let codexMenu = "menu-active-conversation-" + id
        let claudeMenu = "menu-active-conversation-claude:" + id
        let claudeLive = "conversation-open-claude:" + id
        let claudeHistory = "conversation-row-claude:" + id
        menu.openThread = { [weak dashboard] in dashboard?.openConversation($0) }
        dashboard.show(.conversations)
        try await waitFor {
            action(codexMenu, in: menu) != nil && action(claudeMenu, in: menu) != nil &&
            action("conversation-open-" + id, in: dashboard) != nil && action(claudeLive, in: dashboard) != nil
        }
        XCTAssertEqual(Set(state.live.map(\.conversationID)), [codexID, claudeID])
        let live = try XCTUnwrap(state.live.first { $0.conversationID == claudeID })
        XCTAssertEqual(live.tokens, 320)
        XCTAssertEqual(live.speed, 8)
        XCTAssertEqual(live.averageSpeed, 20)
        XCTAssertTrue(action(claudeMenu, in: menu)?.accessibilityLabel()?.contains(live.speedText) == true)
        XCTAssertTrue(action(claudeLive, in: dashboard)?.accessibilityLabel()?.contains(live.speedText) == true)
        try await Task.sleep(for: .milliseconds(220))
        try snapshot(surface, "multi-live-menu")
        try snapshot(dashboard, "multi-live-list")

        try XCTUnwrap(action(claudeMenu, in: menu)).performClick(nil)
        try await waitFor { state.threadID == claudeID && action("conversation-timings", in: dashboard) != nil }
        XCTAssertEqual(state.report?.details.count, 2)
        XCTAssertEqual(state.report?.details.first?.client, "claude")
        let timings = try XCTUnwrap(action("conversation-timings", in: dashboard))
        XCTAssertTrue(timings.accessibilityLabel()?.contains(live.averageSpeedText) == true)
        timings.performClick(nil)
        try await waitFor { state.report?.timings.count == 1 && action("conversation-timings", in: dashboard) == nil }
        XCTAssertTrue(views(dashboard).compactMap { $0 as? NSTextField }.contains { $0.stringValue == live.averageSpeedText })

        try XCTUnwrap(action(codexMenu, in: menu)).performClick(nil)
        try await waitFor { state.threadID == codexID && action("conversation-open-coding", in: dashboard) != nil }
        XCTAssertFalse(state.showingTimings)
        try XCTUnwrap(action("conversation-back", in: dashboard)).performClick(nil)
        try await waitFor { action(claudeLive, in: dashboard) != nil }
        try XCTUnwrap(action(claudeLive, in: dashboard)).performClick(nil)
        try await waitFor {
            state.threadID == claudeID && state.report?.details.first?.client == "claude" &&
            action("conversation-timings", in: dashboard) != nil
        }
        try XCTUnwrap(action("conversation-back", in: dashboard)).performClick(nil)
        try await waitFor { action(claudeLive, in: dashboard) != nil }

        // Let the worker notify both surfaces without a manual scan or page refresh.
        let done = """
        {"type":"user","uuid":"qa-result","sessionId":"\(id)","timestamp":"\(time(40))","message":{"content":[{"type":"tool_result","tool_use_id":"tool1","content":"done"}]}}
        {"type":"assistant","sessionId":"\(id)","timestamp":"\(time(50))","requestRef":"req-3","message":{"id":"r3","model":"claude-sonnet-4","usage":{"input_tokens":100,"output_tokens":10},"stop_reason":"end_turn"}}
        """ + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(done.utf8))
        try handle.close()
        try await waitFor {
            action(claudeMenu, in: menu) == nil && action(claudeLive, in: dashboard) == nil &&
            action(claudeHistory, in: dashboard) != nil
        }
        XCTAssertEqual(state.live.map(\.conversationID), [codexID])
        XCTAssertNotNil(action(codexMenu, in: menu))
        XCTAssertNotNil(action("conversation-open-" + id, in: dashboard))
        let finished = try XCTUnwrap(state.report?.sessions.first { $0.conversationID == claudeID })
        XCTAssertFalse(finished.active)
        XCTAssertEqual(finished.tokens, 430)
        XCTAssertEqual(finished.turnCount, 2)
        XCTAssertTrue(action(claudeHistory, in: dashboard)?.accessibilityLabel()?.contains(finished.averageSpeedText) == true)
    }

    func testLiveMenuDashboardDrillDownAndCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-threads-" + UUID().uuidString)
        let home = root.appending(path: "home"), data = root.appending(path: "data")
        let dir = home.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try JSONEncoder().encode(EngineSettings(homeDir: home.path, intervalSeconds: 86400, timezone: TimeZone.current.identifier,
                                               extraScanPaths: [:])).write(to: data.appending(path: "settings.json"))
        let stamp = Date.now.addingTimeInterval(-150)
        let midnight = Int(Calendar.current.startOfDay(for: stamp).timeIntervalSince(stamp).rounded(.up))
        func time(_ seconds: Int) -> String { stamp.addingTimeInterval(Double(seconds)).ISO8601Format() }
        func sample(_ turn: String, _ sec: Int, _ input: Int, _ output: Int, _ totalIn: Int, _ totalOut: Int, turnOutput: Int? = nil) -> String {
            """
            {"timestamp":"\(time(sec))","type":"token_usage_record","payload":{"turn_id":"\(turn)","response_id":"r\(sec)","usage":{"input_tokens":\(input),"output_tokens":\(output),"reasoning_output_tokens":0},"turn_token_usage":{"output_tokens":\(turnOutput ?? output),"reasoning_output_tokens":0}}}
            {"timestamp":"\(time(sec))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(input),"output_tokens":\(output),"reasoning_output_tokens":0},"total_token_usage":{"input_tokens":\(totalIn),"output_tokens":\(totalOut),"reasoning_output_tokens":0}}}}
            """ + "\n"
        }
        func start(_ turn: String, _ sec: Int, model: String = "gpt-5.3-codex") -> String {
            """
            {"timestamp":"\(time(sec))","type":"event_msg","payload":{"type":"task_started","turn_id":"\(turn)"}}
            {"timestamp":"\(time(sec))","type":"turn_context","payload":{"turn_id":"\(turn)","model":"\(model)"}}
            {"timestamp":"\(time(sec))","type":"event_msg","payload":{"type":"user_message","message":"input"}}
            """ + "\n"
        }
        func finish(_ turn: String, _ sec: Int, _ duration: Int) -> String {
            """
            {"timestamp":"\(time(sec))","type":"event_msg","payload":{"type":"task_complete","turn_id":"\(turn)","duration_ms":\(duration)}}
            """ + "\n"
        }
        let ids = ["01912345-1234-7abc-8abc-abcdef123450", "01912345-1234-7abc-8abc-abcdef123451", "01912345-1234-7abc-8abc-abcdef123452"]
        let names = ["Tokenory · Conversation insights",
                     "Update the release notes for the December build and review the English and Chinese screenshots",
                     "Review the macOS build"]
        let index = zip(ids, names).map { "{\"id\":\"\($0)\",\"thread_name\":\"\($1)\"}" }
        try Data(index.joined(separator: "\n").utf8).write(to: home.appending(path: ".codex/session_index.jsonl"))
        let files = ids.map { dir.appending(path: "rollout-2026-11-21T23-59-00-" + $0 + ".jsonl") }
        // Keep the completed hour inside one archive day even when this runs
        // just after midnight. The independent “split” turn tests the boundary.
        let completed = midnight - 12 * 3_600
        for (i, file) in files.enumerated() {
            let sessionStart = i == 1 ? midnight - 15 : (i == 0 ? completed - 3600 : 0)
            var text = "{\"timestamp\":\"\(time(sessionStart))\",\"type\":\"session_meta\",\"payload\":{\"id\":\"\(ids[i])\",\"source\":\"cli\",\"thread_source\":\"user\",\"model_provider\":\"openai\"}}\n"
            switch i {
            case 0:
                // Exercise both hour and minute durations and different request count widths.
                text += start("first", completed - 3599)
                for request in 1...10 {
                    text += sample("first", completed + 3 * request, 10240, 92, 10240 * request, 92 * request, turnOutput: 92 * request)
                }
                text += finish("first", completed + 33, 3632000)
                text += start("stopped", 35, model: "gpt-5")
                text += """
                {"timestamp":"\(time(39))","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"stopped"}}
                """ + "\n"
                text += start("second", 50) + sample("second", 130, 212000, 2700, 314400, 3620)
            case 1:
                // The second request ends at midnight. Only the third started on the new ledger day.
                text += start("split", midnight - 10)
                text += sample("split", midnight - 6, 100000, 120, 100000, 120)
                text += sample("split", midnight, 120000, 120, 220000, 240, turnOutput: 240)
                text += sample("split", midnight + 1, 140000, 120, 360000, 360, turnOutput: 360)
                text += finish("split", midnight + 2, 12000)
                // End this independent session at "now" so the Today strip has a sample even at midnight.
                text += start("first", 118) + sample("first", 150, 102401, 920, 462401, 1280)
                text += finish("first", 150, 32000)
            default:
                text += start("third", 11) + sample("third", 103, 7500000, 9460, 7500000, 9460)
            }
            try Data(text.utf8).write(to: file)
        }
        let claude = home.appending(path: ".claude/projects/example")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        // Same raw ID as Codex. Each tool must keep its own title, usage, and timing evidence.
        var transcript = """
        {"type":"custom-title","sessionId":"\(ids[0])","customTitle":"Plan the December release"}
        """ + "\n"
        let shift = Calendar.current.isDate(stamp, inSameDayAs: stamp.addingTimeInterval(41)) ? 0 : -60
        for i in 0..<21 {
            transcript += """
            {"type":"user","uuid":"u\(i)","sessionId":"\(ids[0])","timestamp":"\(time(shift+2*i))","message":{"content":"input"}}
            {"type":"assistant","sessionId":"\(ids[0])","timestamp":"\(time(shift+2*i+1))","requestRef":"req-\(i)","message":{"id":"r\(i)","model":"claude-sonnet-4","usage":{"input_tokens":100,"output_tokens":40},"stop_reason":"end_turn"}}
            """ + "\n"
        }
        try Data(transcript.utf8).write(to: claude.appending(path: ids[0] + ".jsonl"))
        let previous = UserDefaults.standard.object(forKey: "appLanguage")
        UserDefaults.standard.set("zh-Hans", forKey: "appLanguage")
        let store = UsageStore(directory: data)
        store.start()
        defer {
            UserDefaults.standard.set(previous, forKey: "appLanguage")
            store.conversations.pause()
            store.conversations.setMenuVisible(false)
            Task { await store.engine.stop(); try? FileManager.default.removeItem(at: root) }
        }
        try await waitFor { store.today != nil && store.status?.lastScan != nil }
        store.selectDateRange(.all)
        await store.refreshToday()
        await store.conversations.prepareMenu()
        XCTAssertEqual(store.conversations.live.map(\.id), [ids[2], ids[0]])
        let summary = try XCTUnwrap(store.conversations.live.first { $0.id == ids[0] })
        XCTAssertEqual(summary.id, ids[0])
        XCTAssertEqual(summary.tokens, 318020)
        XCTAssertEqual(summary.name, names[0])
        XCTAssertEqual(try XCTUnwrap(summary.speed), 33.75, accuracy: 0.01)
        XCTAssertNotNil(summary.cost)
        XCTAssertEqual(summary.turnCount, 3)
        let menu = MenuBarView(store: store)
        menu.beginPresentation()
        defer { menu.endPresentation() }
        // The first scan can publish active sessions before today's per-tool totals arrive.
        // Wait for the open menu to render both before measuring its initial height.
        try await waitFor {
            store.today?.clients.isEmpty == false && self.views(menu).contains { $0 is MenuToolStrip }
        }
        func menuRow(_ id: String) -> NSButton? {
            views(menu).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "menu-active-conversation-" + id }
        }
        func readings(_ row: NSButton) -> [NSTextField] {
            row.subviews.compactMap { $0 as? NSTextField }.filter {
                $0.identifier?.rawValue.hasPrefix("menu-metric-") == true || $0.alignment == .right
            }
                .sorted { $0.frame.minX < $1.frame.minX }
        }
        let button = try XCTUnwrap(menuRow(ids[0]))
        XCTAssertNil(button.toolTip)
        let columns = readings(button)
        let frames = columns.map(\.frame)
        let second = readings(try XCTUnwrap(menuRow(ids[2])))
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames, second.map(\.frame))
        for (left, right) in zip(columns, second) {
            XCTAssertNotEqual(left.stringValue.count, right.stringValue.count)
        }
        for label in columns + second {
            XCTAssertLessThanOrEqual(label.intrinsicContentSize.width, label.frame.width)
            XCTAssertEqual(label.frame.minY, frames.first?.minY)
        }
        XCTAssertTrue(button.accessibilityLabel()?.contains(summary.name) == true)
        let fields = button.subviews.compactMap { $0 as? NSTextField }
        let title = try XCTUnwrap(fields.first { $0.stringValue == summary.name })
        let caption = try XCTUnwrap(fields.first { $0.stringValue.contains(" toks") })
        XCTAssertEqual(caption.frame.minX, title.frame.minX)
        XCTAssertEqual(columns.map(\.alignment), [.left, .center, .right])
        XCTAssertEqual(columns.last?.frame.maxX, title.frame.maxX)
        let expectedSpeed = TurnFormat.number(summary.speed) + " tok/s"
        XCTAssertEqual(columns.map(\.stringValue), [compactTokens(summary.tokens) + " toks", summary.costText, expectedSpeed])
        XCTAssertTrue(button.accessibilityLabel()?.hasSuffix(L("menubar.speed") + " " + expectedSpeed) == true)
        XCTAssertLessThan(try XCTUnwrap(caption.font).pointSize, try XCTUnwrap(title.font).pointSize)
        XCTAssertLessThanOrEqual(caption.intrinsicContentSize.width, caption.bounds.width)
        if !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            XCTAssertEqual(caption.textColor, NSColor.white.withAlphaComponent(0.74))
        }
        let surface = MenuBarSurface(content: menu, reduceTransparency: true)
        let menuWindow = NSWindow(contentRect: surface.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        menuWindow.isReleasedWhenClosed = false
        menuWindow.contentView = surface
        menuWindow.orderBack(nil)
        defer { menuWindow.close() }
        let initialMenuFrame = menuWindow.frame
        try snapshot(surface, "menu")
        let strip = try XCTUnwrap(views(menu).compactMap { $0 as? MenuToolStrip }.first)
        let tool = try XCTUnwrap(strip.subviews.last as? NSButton)
        let tokenLabel = try XCTUnwrap(tool.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment == .center })
        XCTAssertEqual(tokenLabel.frame.midX, tool.bounds.midX, accuracy: 0.5)
        let speedField = try XCTUnwrap(columns.last)
        XCTAssertEqual(speedField.convert(speedField.bounds, to: menu).maxX,
                       strip.convert(strip.bounds, to: menu).maxX - 16, accuracy: 0.5)
        tool.performClick(nil)
        try await Task.sleep(for: .milliseconds(250))
        try snapshot(surface, "menu-expanded")
        tool.performClick(nil)
        for (language, width, appearance) in [("zh-Hans", 1080, NSAppearance.Name.darkAqua), ("en", 800, .aqua)] {
            UserDefaults.standard.set(language, forKey: "appLanguage")
            store.conversations.open(nil)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 720),
                styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let dashboard = DashboardView(store: store)
            window.contentView = dashboard
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            func action(_ id: String) -> ActionButton? {
                views(dashboard).compactMap { $0 as? ActionButton }.first { $0.accessibilityIdentifier() == id }
            }
            try XCTUnwrap(action("sidebar-conversations")).performClick(nil)
            try await waitFor { action("conversation-open-" + ids[0]) != nil }
            XCTAssertEqual(store.conversations.report?.sessions.count, 4)
            XCTAssertFalse(store.recordsAreActive)
            XCTAssertFalse(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "conversation" && !$0.isHidden } == true)
            try await Task.sleep(for: .milliseconds(220))
            try snapshot(dashboard, "list-" + language)
            let openRows = [ids[0], ids[2]].compactMap { action("conversation-open-" + $0) }
            XCTAssertEqual(openRows.count, 2)
            let recent = try XCTUnwrap(action("conversation-row-" + ids[1]))
            let claudeRow = try XCTUnwrap(action("conversation-row-claude:" + ids[0]))
            try checkConversationColumns(openRows + [recent, claudeRow], longTitle: names[1])
            for row in openRows {
                let values = readings(row)
                XCTAssertEqual(values.count, 3)
                for value in values { XCTAssertLessThanOrEqual(value.intrinsicContentSize.width, value.bounds.width) }
                XCTAssertEqual(values.map(\.frame), readings(claudeRow).map(\.frame))
            }
            claudeRow.performClick(nil)
            try await waitFor { action("conversation-timings") != nil }
            XCTAssertEqual(action("conversation-copy-id")?.accessibilityLabel(), L("conversation.copy_id"))
            XCTAssertEqual(store.conversations.report?.sessions.first?.title, "Plan the December release")
            XCTAssertEqual(store.conversations.report?.sessions.first?.tokens, 2940)
            XCTAssertEqual(store.conversations.report?.details.count, 20)
            XCTAssertEqual(store.conversations.report?.details.first?.client, "claude")
            let day = try XCTUnwrap(store.conversations.report?.days?.first)
            XCTAssertEqual(day.requests, 21)
            XCTAssertEqual(day.tokens, 2940)
            XCTAssertEqual(day.averageSpeed, 40)
            func verifyHeader(_ day: ConversationDay) throws {
                let header = try XCTUnwrap(views(dashboard).first { $0.identifier?.rawValue == "conversation-day-" + day.date })
                let fields = header.subviews.compactMap { $0 as? NSTextField }
                let readings = fields.map(\.stringValue)
                XCTAssertTrue(readings.contains(LF("conversation.requests", try XCTUnwrap(day.requests))))
                XCTAssertTrue(readings.contains(compactTokens(day.tokens)))
                XCTAssertTrue(readings.contains(ConversationText.price(day.cost, partial: day.partial)))
                XCTAssertTrue(readings.contains(ConversationText.speed(day.averageSpeed)))
                for field in fields { XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, field.bounds.width + 1) }
            }
            try verifyHeader(day)
            try await Task.sleep(for: .milliseconds(200))
            try snapshot(dashboard, "claude-" + language)
            let page = try XCTUnwrap(views(dashboard).compactMap { $0 as? ConversationsView }.first)
            let viewport = try XCTUnwrap(page.subviews.compactMap { $0 as? NSScrollView }.first)
            viewport.contentView.scroll(to: NSPoint(x: 0, y: 56))
            XCTAssertEqual(viewport.contentView.bounds.minY, 56, accuracy: 1)
            try XCTUnwrap(action("conversation-timings")).invoke()
            try await waitFor { store.conversations.report?.timings.count == 20 && action("conversation-timings") == nil }
            XCTAssertEqual(viewport.contentView.bounds.minY, 0, accuracy: 1)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertNil(viewport.layer?.animation(forKey: "page-slide"))
            } else {
                XCTAssertNotNil(viewport.layer?.animation(forKey: "page-slide"))
            }
            try XCTUnwrap(action("conversation-back")).invoke()
            try await waitFor { action("conversation-timings")?.isEnabled == true }
            XCTAssertEqual(viewport.contentView.bounds.minY, 56, accuracy: 1)
            try XCTUnwrap(action("conversation-action.next")).performClick(nil)
            try await waitFor { store.conversations.report?.details.count == 1 }
            XCTAssertEqual(store.conversations.report?.days, [day])
            try verifyHeader(day)
            try XCTUnwrap(action("conversation-timings")).performClick(nil)
            try await waitFor { store.conversations.report?.timings.count == 20 }
            XCTAssertEqual(store.conversations.report?.timings.first?.speed, 40)
            try await Task.sleep(for: .milliseconds(200))
            let timingFields = views(page).filter { $0.identifier?.rawValue == "conversation-requests" }
            XCTAssertEqual(timingFields.count, 20)
            XCTAssertEqual(Set(timingFields.map { $0.frame.minX }).count, 1)
            try snapshot(dashboard, "timing-" + language)
            try XCTUnwrap(action("conversation-action.next")).performClick(nil)
            try await waitFor { store.conversations.report?.timings.count == 1 }
            try XCTUnwrap(action("conversation-back")).performClick(nil)
            try await waitFor { store.conversations.report?.details.count == 1 }
            try XCTUnwrap(action("conversation-back")).performClick(nil)
            try await waitFor { action("conversation-open-" + ids[0]) != nil }
            try XCTUnwrap(action("conversation-row-" + ids[1])).invoke()
            try await waitFor { action("conversation-row-split") != nil }
            let days = try XCTUnwrap(store.conversations.report?.days)
            XCTAssertEqual(days.map(\.tokens), [243441, 220240])
            XCTAssertEqual(days.map(\.requests), [2, 2])
            XCTAssertEqual(store.conversations.report?.sessions.first?.turnCount, 2)
            try days.forEach(verifyHeader)
            try await Task.sleep(for: .milliseconds(220))
            try snapshot(dashboard, "days-" + language)
            for (day, count) in zip(days, [1, 2]) {
                let row = try XCTUnwrap(views(dashboard).compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == day.date + ":split"
                })
                row.performClick(nil)
                try await waitFor { store.conversations.report?.details.count == count }
                XCTAssertEqual(store.conversations.selectedTurn?.date, day.date)
                XCTAssertTrue(store.conversations.report?.details.allSatisfy { $0.date == day.date } == true)
                try XCTUnwrap(action("conversation-back")).invoke()
                try await waitFor { action("conversation-row-split") != nil }
            }
            try XCTUnwrap(action("conversation-back")).invoke()
            try await waitFor { action("conversation-open-" + ids[0]) != nil }
            let open = try XCTUnwrap(action("conversation-open-" + ids[0]))
            XCTAssertTrue(open.bounds.width > 300)
            open.performClick(nil)
            try await waitFor { action("conversation-open-second") != nil }
            XCTAssertEqual(store.conversations.report?.turns.first?.tokens, 214700)
            XCTAssertEqual(store.conversations.report?.turns.last?.status, .completed)
            try await Task.sleep(for: .milliseconds(220))
            let detailTitle = try XCTUnwrap(views(dashboard).compactMap { $0 as? NSTextField }.first { $0.stringValue == names[0] })
            XCTAssertNil(detailTitle.toolTip)
            XCTAssertLessThanOrEqual(try XCTUnwrap(detailTitle.cell).cellSize.width, detailTitle.bounds.width)
            try await checkTurnColumns(live: XCTUnwrap(action("conversation-open-second")),
                                       stopped: XCTUnwrap(action("conversation-row-stopped")),
                                       completed: XCTUnwrap(action("conversation-row-first")))
            try snapshot(dashboard, "detail-" + language)
            try XCTUnwrap(action("conversation-open-second")).performClick(nil)
            try await waitFor { store.conversations.report?.details.first?.total == 214700 }
            try await Task.sleep(for: .milliseconds(220))
            try snapshot(dashboard, "request-" + language)
            let detail = try XCTUnwrap(store.conversations.report?.details.first)
            try XCTUnwrap(action("conversation-row-" + detail.id)).performClick(nil)
            try await waitFor { window.attachedSheet != nil }
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            try XCTUnwrap(action("conversation-back")).performClick(nil)
            try await waitFor { store.conversations.turnID == nil && store.conversations.report?.turns.count == 3 }
            dashboard.show(.overview)
            var dismissed = false
            menu.dismiss = { dismissed = true }
            menu.openThread = { [weak dashboard] id in
                XCTAssertEqual(id, UsageConversation.ID(client: "codex", sessionId: ids[0]))
                dashboard?.openConversation(id)
            }
            try XCTUnwrap(menuRow(ids[0])).performClick(nil)
            XCTAssertTrue(dismissed)
            try await waitFor { store.conversations.report?.sessions.first?.id == ids[0] }
            XCTAssertFalse(store.recordsAreActive)
            XCTAssertNil(views(dashboard).first { $0.accessibilityIdentifier() == "details-mode" })
            try XCTUnwrap(action("sidebar-details")).performClick(nil)
            XCTAssertTrue(store.recordsAreActive)
            XCTAssertTrue(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "conversation" && !$0.isHidden } == true)
        }
        // Apply the language change above before testing a usage-only refresh.
        menu.refresh()
        let unchanged = try XCTUnwrap(menuRow(ids[2]))
        let originalY = unchanged.frame.minY
        XCTAssertLessThan(originalY, try XCTUnwrap(menuRow(ids[0])).frame.minY)
        let handle = try FileHandle(forWritingTo: files[0])
        try handle.seekToEnd()
        let sample2 = sample("second", 140, 1000, 90, 315400, 3710, turnOutput: 2790)
        try handle.write(contentsOf: Data(sample2.utf8))
        try await waitFor { store.conversations.live.first { $0.id == ids[0] }?.tokens == 319110 }
        XCTAssertEqual(try XCTUnwrap(store.conversations.live.first { $0.id == ids[0] }?.speed), 31, accuracy: 0.01)
        try await waitFor { menuRow(ids[0])?.accessibilityLabel()?.contains("31.0 tok/s") == true }
        XCTAssertTrue(menuRow(ids[2]) === unchanged)
        XCTAssertEqual(unchanged.frame.minY, originalY)
        XCTAssertEqual(store.conversations.live.map(\.id), [ids[2], ids[0]])
        XCTAssertEqual(readings(try XCTUnwrap(menuRow(ids[0]))).map(\.frame), frames)
        menu.removeFromSuperview()
        let glass = MenuBarSurface(content: menu, reduceTransparency: false)
        menuWindow.contentView = glass
        menuWindow.layoutIfNeeded()
        let other = try FileHandle(forWritingTo: files[2])
        try other.seekToEnd()
        try other.write(contentsOf: Data(finish("third", 147, 136000).utf8))
        try await waitFor { menuRow(ids[2]) == nil }
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height - 60, accuracy: 0.5)
        XCTAssertEqual(menuWindow.frame.maxY, initialMenuFrame.maxY, accuracy: 0.5)
        try other.write(contentsOf: Data(start("fourth", 148).utf8))
        try await waitFor { menuRow(ids[2]) != nil }
        XCTAssertEqual(store.conversations.live.map(\.id), [ids[0], ids[2]])
        XCTAssertEqual(menuWindow.frame, initialMenuFrame)
        XCTAssertEqual(menu.bounds.size, glass.bounds.size)
        let extra = try FileHandle(forWritingTo: files[1])
        try extra.seekToEnd()
        try extra.write(contentsOf: Data(start("extra", 148).utf8))
        try await waitFor { menuRow(ids[1]) != nil }
        let longRow = try XCTUnwrap(menuRow(ids[1]))
        XCTAssertNil(longRow.toolTip)
        XCTAssertEqual(longRow.subviews.compactMap(\.toolTip), [names[1]])
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height + 60, accuracy: 0.5)
        XCTAssertEqual(menuWindow.frame.maxY, initialMenuFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(menu.bounds.size, glass.bounds.size)
        let readingsScroll = try XCTUnwrap(menu.subviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertEqual(readingsScroll.documentView?.bounds.height, readingsScroll.contentView.bounds.height)
        menu.beginPresentation(maximumHeight: initialMenuFrame.height)
        XCTAssertEqual(menuWindow.frame, initialMenuFrame)
        XCTAssertGreaterThan(try XCTUnwrap(readingsScroll.documentView?.bounds.height), readingsScroll.bounds.height)
        try extra.write(contentsOf: Data(finish("extra", 149, 1000).utf8))
        try extra.close()
        try other.write(contentsOf: Data(finish("fourth", 149, 1000).utf8))
        try other.close()
        try handle.write(contentsOf: Data(finish("second", 145, 95000).utf8))
        try handle.close()
        try await waitFor { store.conversations.live.isEmpty && menuRow(ids[0]) == nil }
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height - 167, accuracy: 0.5)
        XCTAssertEqual(menuWindow.frame.maxY, initialMenuFrame.maxY, accuracy: 0.5)
        store.conversations.showPage(filter: .init())
        try await waitFor { store.conversations.report?.turns.first?.status == .completed }
        let speed = try XCTUnwrap(store.conversations.report?.turns.first?.speed)
        XCTAssertEqual(speed, 2790.0 / 95.0, accuracy: 0.01)
    }
}
