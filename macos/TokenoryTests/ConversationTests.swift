// [INPUT]: Isolated Codex and Claude logs, the bundled engine, real AppKit views and controlled asynchronous replies.
// [OUTPUT]: Aligned session, live turn and menu columns, title help, ID copying, navigation, paging, pricing and lifecycle regressions.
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

    func testLiveMenuDashboardDrillDownAndCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Tokenory-threads-" + UUID().uuidString)
        let home = root.appending(path: "home"), data = root.appending(path: "data")
        let dir = home.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try JSONEncoder().encode(EngineSettings(homeDir: home.path, intervalSeconds: 86400, timezone: "UTC",
                                               extraScanPaths: [:])).write(to: data.appending(path: "settings.json"))
        let stamp = Date.now.addingTimeInterval(-150)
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
        for (i, file) in files.enumerated() {
            var text = "{\"timestamp\":\"\(time(i == 0 ? -3600 : 0))\",\"type\":\"session_meta\",\"payload\":{\"id\":\"\(ids[i])\",\"source\":\"cli\",\"thread_source\":\"user\",\"model_provider\":\"openai\"}}\n"
            switch i {
            case 0:
                // Exercise both hour and minute durations and different request count widths.
                text += start("first", -3599)
                for request in 1...10 {
                    text += sample("first", 3 * request, 10240, 92, 10240 * request, 92 * request, turnOutput: 92 * request)
                }
                text += finish("first", 33, 3632000)
                text += start("stopped", 35, model: "gpt-5")
                text += """
                {"timestamp":"\(time(39))","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"stopped"}}
                """ + "\n"
                text += start("second", 50) + sample("second", 130, 212000, 2700, 314400, 3620)
            case 1:
                text += start("first", 1) + sample("first", 31, 102401, 920, 102401, 920)
                text += finish("first", 33, 32000)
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
        for i in 0..<21 {
            transcript += """
            {"type":"user","uuid":"u\(i)","sessionId":"\(ids[0])","timestamp":"\(time(2*i))","message":{"content":"input"}}
            {"type":"assistant","sessionId":"\(ids[0])","timestamp":"\(time(2*i+1))","requestRef":"req-\(i)","message":{"id":"r\(i)","model":"claude-sonnet-4","usage":{"input_tokens":100,"output_tokens":40},"stop_reason":"end_turn"}}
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
        let summary = try XCTUnwrap(store.conversations.live.first)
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
            XCTAssertEqual(caption.textColor, NSColor(rgb: 0xA1A1A6))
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
        try await Task.sleep(for: .milliseconds(200))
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
                XCTAssertEqual(id, ids[0])
                dashboard?.openConversation(id)
            }
            let currentButton = try XCTUnwrap(views(menu).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier().hasPrefix("menu-active-")
            })
            currentButton.performClick(nil)
            XCTAssertTrue(dismissed)
            try await waitFor { store.conversations.report?.sessions.first?.id == ids[0] }
            XCTAssertFalse(store.recordsAreActive)
            XCTAssertNil(views(dashboard).first { $0.accessibilityIdentifier() == "details-mode" })
            try XCTUnwrap(action("sidebar-details")).performClick(nil)
            XCTAssertTrue(store.recordsAreActive)
            XCTAssertTrue(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "conversation" && !$0.isHidden } == true)
        }
        let handle = try FileHandle(forWritingTo: files[0])
        try handle.seekToEnd()
        let sample2 = sample("second", 140, 1000, 90, 315400, 3710, turnOutput: 2790)
        try handle.write(contentsOf: Data(sample2.utf8))
        try await waitFor { store.conversations.live.first?.tokens == 319110 }
        XCTAssertEqual(try XCTUnwrap(store.conversations.live.first?.speed), 31, accuracy: 0.01)
        try await waitFor { menuRow(ids[0])?.accessibilityLabel()?.contains("31.0 tok/s") == true }
        XCTAssertEqual(readings(try XCTUnwrap(menuRow(ids[0]))).map(\.frame), frames)
        menu.removeFromSuperview()
        let glass = MenuBarSurface(content: menu, reduceTransparency: false)
        menuWindow.contentView = glass
        menuWindow.layoutIfNeeded()
        let other = try FileHandle(forWritingTo: files[2])
        try other.seekToEnd()
        try other.write(contentsOf: Data(finish("third", 147, 136000).utf8))
        try await waitFor { menuRow(ids[2]) == nil }
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height - 62, accuracy: 0.5)
        XCTAssertEqual(menuWindow.frame.maxY, initialMenuFrame.maxY, accuracy: 0.5)
        try other.write(contentsOf: Data(start("fourth", 148).utf8))
        try await waitFor { menuRow(ids[2]) != nil }
        XCTAssertEqual(menuWindow.frame, initialMenuFrame)
        XCTAssertEqual(menu.bounds.size, glass.bounds.size)
        let extra = try FileHandle(forWritingTo: files[1])
        try extra.seekToEnd()
        try extra.write(contentsOf: Data(start("extra", 148).utf8))
        try await waitFor { menuRow(ids[1]) != nil }
        let longRow = try XCTUnwrap(menuRow(ids[1]))
        XCTAssertNil(longRow.toolTip)
        XCTAssertEqual(longRow.subviews.compactMap(\.toolTip), [names[1]])
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height + 62, accuracy: 0.5)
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
        XCTAssertEqual(menuWindow.frame.height, initialMenuFrame.height - 171, accuracy: 0.5)
        XCTAssertEqual(menuWindow.frame.maxY, initialMenuFrame.maxY, accuracy: 0.5)
        store.conversations.showPage(filter: .init())
        try await waitFor { store.conversations.report?.turns.first?.status == .completed }
        let speed = try XCTUnwrap(store.conversations.report?.turns.first?.speed)
        XCTAssertEqual(speed, 2790.0 / 95.0, accuracy: 0.01)
    }
}
