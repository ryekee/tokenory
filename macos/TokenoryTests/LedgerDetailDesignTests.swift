// [INPUT]: Synthetic turns, conversations and local usage in an isolated AppKit window.
// [OUTPUT]: Checks shared pagination, column alignment, archive day anchors and the selected turn in both languages.
// [POS]: Optional reference renders stay in .build/polish/windows. No account or local history is read.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class LedgerDetailDesignTests: XCTestCase {
    private func show(_ page: NSView, name: String, wide: Bool, dark: Bool, inset: CGFloat = 22,
                      prepare: () -> Void = {}) async throws {
        let size = NSSize(width: wide ? 1024 : 560, height: wide ? 930 : 662)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = .init(named: dark ? .darkAqua : .aqua)
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            content.layer?.backgroundColor = WorkspaceStyle.canvas.cgColor
        }
        page.frame = content.bounds.insetBy(dx: inset, dy: 16)
        content.addSubview(page)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        prepare()
        content.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        await Task.yield()
        content.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        var build = Bundle.main.bundleURL
        for _ in 0..<5 { build.deleteLastPathComponent() }
        let output = build.appending(path: "polish/windows")
        guard build.lastPathComponent == ".build", FileManager.default.fileExists(atPath: output.path) else { return }
        try await Task.sleep(for: .milliseconds(60))
        window.displayIfNeeded()
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let path = [name, Localization.identifier, wide ? "wide" : "min", dark ? "dark" : "light"].joined(separator: "-")
        try data.write(to: output.appending(path: path + ".png"))
    }

    private func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private func checkConversationHeadings(_ chat: ConversationsView, sessions: Int) throws {
        let fields = views(chat).compactMap { $0 as? NSTextField }
        let time = try XCTUnwrap(fields.first { $0.identifier?.rawValue == "conversation-time" })
        let requests = try XCTUnwrap(fields.first { $0.identifier?.rawValue == "conversation-requests" })
        if chat.bounds.width >= 900 {
            XCTAssertEqual(time.frame.minX, requests.frame.minX)
            XCTAssertLessThanOrEqual(time.frame.maxY, requests.frame.minY)
        } else {
            XCTAssertEqual(time.frame.minY, requests.frame.minY)
            XCTAssertLessThanOrEqual(time.frame.maxX, requests.frame.minX)
        }
        for index in 0..<3 {
            let headers = fields.filter { $0.identifier?.rawValue == "conversation-column-\(index)" && !$0.isHidden }
            XCTAssertEqual(headers.count, 1)
            let heading = try XCTUnwrap(headers.first)
            XCTAssertTrue(heading.superview === chat)
            let cells = fields.filter { $0.identifier?.rawValue == "conversation-metric-\(index)" }
            XCTAssertEqual(cells.count, sessions)
            for cell in cells {
                XCTAssertEqual(cell.convert(cell.bounds, to: chat).maxX, heading.frame.maxX, accuracy: 0.5)
                XCTAssertLessThanOrEqual(cell.intrinsicContentSize.width, cell.bounds.width)
            }
        }
    }

    private func checkRecordInspectorEdges(_ workspace: RecordWorkspace) throws {
        let inspector = try XCTUnwrap(views(workspace).compactMap { $0 as? RecordInspector }.first)
        let fields = views(inspector).compactMap { $0 as? NSTextField }
        let tokens = try XCTUnwrap(fields.first { $0.identifier?.rawValue == "record-inspector-tokens" })
        let cost = try XCTUnwrap(fields.first { $0.identifier?.rawValue == "record-inspector-cost" })
        let left = tokens.convert(tokens.bounds, to: inspector)
        let right = cost.convert(cost.bounds, to: inspector)
        XCTAssertLessThanOrEqual(left.minX, 20)
        XCTAssertLessThanOrEqual(inspector.bounds.width - right.maxX, 36)
        XCTAssertLessThanOrEqual(left.maxX + 14, right.minX)
    }

    private func checkFixedPager(_ root: NSView, scroll: NSScrollView, scope: String,
                                 limit: Int, total: Int) throws {
        let footer = try XCTUnwrap(views(root).compactMap { $0 as? LedgerPagination }.first)
        let bounds = footer.convert(footer.bounds, to: root)
        XCTAssertFalse(footer.isHidden)
        XCTAssertEqual(bounds.maxY, root.bounds.maxY, accuracy: 0.5)
        let label = try XCTUnwrap(footer.subviews.first { $0.identifier?.rawValue == "pagination-range" } as? NSTextField)
        XCTAssertEqual(label.stringValue, LF("record.range", 1, limit, total))
        let original = scroll.contentView.bounds.origin
        scroll.restorePosition(.init(x: 0, y: 1_000_000))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        XCTAssertEqual(footer.convert(footer.bounds, to: root), bounds)
        XCTAssertLessThanOrEqual(scroll.convert(scroll.bounds, to: root).maxY, bounds.minY + 0.5)
        scroll.restorePosition(original)
        let next = try XCTUnwrap(footer.subviews.compactMap { $0 as? ActionButton }.first {
            $0.accessibilityIdentifier() == scope + "-action.next"
        })
        next.invoke()
    }

    func testSpeedAxisUsesEvenStepsAndIncludesFastestPoint() {
        for (maximum, limit) in [(0.0, 10.0), (14, 16), (129, 140), (203, 220), (1710, 1800)] {
            XCTAssertEqual(TurnSpeedChart.axisLimit(maximum: maximum), limit)
        }
    }

    func testLedgerPaginationKeepsArrowsAndEditsOnlyOnReturn() throws {
        var selected = [Int]()
        let pager = LedgerPagination(scope: "fixture") { selected.append($0) }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 516, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        root.addSubview(pager)
        window.orderBack(nil)
        func show(_ page: Int, total: Int, width: CGFloat = 516, enabled: Bool = true) {
            let offset = page * 50
            pager.update(.init(offset: offset, limit: 50, total: total, rows: min(50, total - offset)), enabled: enabled)
            pager.frame = .init(x: 0, y: 0, width: width, height: pager.height(for: width))
            pager.layoutSubtreeIfNeeded()
        }
        for count in [0, 1, 50] {
            show(0, total: count)
            XCTAssertTrue(pager.isHidden)
            XCTAssertEqual(pager.frame.height, 0)
        }
        show(0, total: 513)
        let buttons = pager.subviews.compactMap { $0 as? ActionButton }
        let previous = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "fixture-action.previous" })
        let next = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "fixture-action.next" })
        let field = try XCTUnwrap(pager.subviews.first { $0.identifier?.rawValue == "pagination-page" } as? NSTextField)
        let current = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "pagination-current" })
        XCTAssertTrue(field.isHidden)
        XCTAssertNil(field.currentEditor())
        let range = try XCTUnwrap(pager.subviews.first { $0.identifier?.rawValue == "pagination-range" } as? NSTextField)
        let arrows = [previous.frame, next.frame]
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.isEnabled)
        XCTAssertEqual(field.stringValue, "1")
        XCTAssertEqual(range.stringValue, LF("record.range", 1, 50, 513))
        previous.invoke()
        next.invoke()
        XCTAssertEqual(selected, [1])
        let last = try XCTUnwrap(buttons.first { !$0.isHidden && $0.title == "11" })
        XCTAssertEqual(last.accessibilityRole(), .button)
        XCTAssertEqual(last.accessibilityIdentifier(), "pagination-go-11")
        XCTAssertEqual(current.accessibilityRole(), .button)
        XCTAssertFalse(buttons.contains { $0.title == "…" && $0.isAccessibilityElement() })
        last.invoke()
        XCTAssertEqual(selected, [1, 10])
        show(10, total: 513)
        XCTAssertEqual([previous.frame, next.frame], arrows)
        XCTAssertTrue(previous.isEnabled)
        XCTAssertFalse(next.isEnabled)
        XCTAssertEqual(field.stringValue, "11")
        XCTAssertEqual(range.stringValue, LF("record.range", 501, 513, 513))
        show(5, total: 513, enabled: false)
        XCTAssertEqual([previous.frame, next.frame], arrows)
        XCTAssertFalse(field.isEnabled)
        XCTAssertFalse(buttons.contains(where: { $0.isEnabled }))
        next.invoke()
        previous.invoke()
        XCTAssertEqual(selected, [1, 10])

        func edit(_ text: String, command: Selector) throws {
            current.invoke()
            XCTAssertFalse(field.isHidden)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.string = text
            editor.doCommand(by: command)
            XCTAssertTrue(field.isHidden)
            XCTAssertFalse(current.isHidden)
        }
        show(5, total: 513)
        current.invoke()
        let uncommitted = try XCTUnwrap(field.currentEditor() as? NSTextView)
        uncommitted.string = "8"
        window.makeFirstResponder(nil)
        XCTAssertTrue(field.isHidden)
        XCTAssertNil(field.currentEditor())
        XCTAssertEqual(field.stringValue, "6")
        let enter = #selector(NSResponder.insertNewline(_:))
        try edit("3", command: #selector(NSResponder.cancelOperation(_:)))
        for value in ["", "0", "-1", "12", "3x", "6"] { try edit(value, command: enter) }
        XCTAssertEqual(selected, [1, 10])
        XCTAssertEqual(field.stringValue, "6")
        try edit("9", command: enter)
        XCTAssertEqual(selected, [1, 10, 8])
        for width: CGFloat in [300, 516, 980] {
            show(0, total: 50_000_000, width: width)
            let initial = [previous.frame, next.frame]
            show(499_999, total: 50_000_000, width: width)
            XCTAssertEqual([previous.frame, next.frame], initial)
            XCTAssertTrue(pager.bounds.contains(field.frame))
            XCTAssertFalse(range.frame.intersects(field.frame))
            XCTAssertEqual(field.stringValue, "500000")
        }
        try edit("1000000", command: enter)
        XCTAssertEqual(selected.last, 999_999)
    }

    func testReadingLayouts() async throws {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        let day = "2026-11-18"
        let start = Int64(try XCTUnwrap(Localization.date(day)).timeIntervalSince1970 * 1000)
        let tools = ["codex", "claude", "gemini"]
        let models = ["gpt-5-codex", "claude-sonnet-4-5", "gemini-2.5-pro"]
        for language in ["zh-Hans", "en"] {
            var args = saved
            args["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(args, forName: domain)
            let titles = language == "zh-Hans"
                ? ["调整周额度显示", "整理图标和主题颜色", "检查导出记录", "让筛选结果支持按模型排序"]
                : ["Review weekly limits", "Tune chart colors", "Check export", "Sort filtered records by model"]
            let allSessions = (0..<213).map { (i: Int) -> ConversationSummary in
                let last = start + Int64(20 - i % 20) * 3_600_000
                let expires: Int64? = i < 2 ? 4_102_444_800_000 : nil
                let speed: Double? = i == 0 ? 124.8 : nil
                let tokens = Int64(75_440 * (i + 1))
                let cost = Double(i + 1) * 1.05
                return ConversationSummary(
                    client: tools[i % 3], id: "session-\(i)", title: titles[i % 4], model: models[i % 3],
                    lastMs: last, expiresMs: expires, turnCount: 12, durationMs: 284_000, speed: speed, averageSpeed: Double(44 + i),
                    tokens: tokens, cost: cost, partial: false, requests: Int64(i + 6), records: 8)
            }
            let sessions = allSessions.prefix(ConversationQuery.pageSize)
            let state = ConversationStore { query in
                let slice = allSessions.dropFirst(query.offset).prefix(ConversationQuery.pageSize)
                return .init(revision: 1, total: allSessions.count, sessions: Array(slice), turns: [], details: [], timings: [])
            }
            let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                                   conversations: state)
            store.filter = UsageFilter(from: day, to: day)
            let details = (0..<50).map { (i: Int) -> UsageDetail in
                let timestamp = start + Int64(19 - i - (i < 7 ? 0 : 13)) * 3_600_000
                let archive = i < 7 ? day : (i < 31 ? "2026-11-17" : "2026-11-16")
                return UsageDetail(source: "local", batchId: "sample", key: "\(i)", client: tools[i % 3],
                            provider: ["openai", "anthropic", "google"][i % 3], model: models[i % 3],
                            date: archive, timezone: nil, sessionId: nil, timestampMs: timestamp,
                            tokens: .init(input: 5760, output: 1921, cacheRead: 24000, cacheWrite: 0, reasoning: 769),
                            requests: 1, sourceCostUsd: nil, estimatedCostUsd: 0.13, costBasis: nil,
                            priceSnapshotId: nil, metadata: .null)
            }
            let count: Int64 = 513
            let breakdown = TokenBreakdown(input: 5760 * count, output: 1921 * count, cacheRead: 24000 * count,
                                           cacheWrite: 0, reasoning: 769 * count)
            let summary = UsageSummary(
                tokens: 32_450 * count, tokenBreakdown: breakdown, knownEstimatedCostUsd: 66.69,
                unpricedTokens: 0, costStatus: "complete", recordCount: count,
                activeDays: 3, partialDays: nil, requests: count)
            let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [],
                                     models: [], details: details, hourly: nil)
            let turns = (0..<72).map { (i: Int) -> AgentTurn in
                let stamp = start + Int64(i + 32) * 600_000
                let tokens = Int64(1800 + (i * 79) % 2350)
                return AgentTurn(id: "\(i)", sessionId: "sample", turnId: "\(i)", project: titles[i % 4],
                                 model: models[i % 3], effort: "medium", startMs: stamp, endMs: stamp + 32_500,
                                 durationMs: 32_500, ttftMs: 1400, generatedTokens: tokens, reasoningTokens: 700,
                                 requests: 7, toolCalls: 4, toolWaitMs: 8600, client: tools[i % 3])
            }
            let query = TurnsView.selectedQuery(in: store)
            store.turnsQuery = query
            store.turnAnalytics = TurnPresentation(report: .init(revision: 1, models: models, turns: turns), query: query)
            for wide in [false, true] {
                let dark = wide == (language == "en")
                state.showPage(filter: store.filter)
                let deadline = ContinuousClock.now + .seconds(2)
                while state.report == nil, .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                let chat = ConversationsView(store: store)
                try await show(chat, name: "conversations", wide: wide, dark: dark) { chat.activate(filter: store.filter) }
                let names = views(chat).filter { $0.identifier?.rawValue == "conversation-title" }
                XCTAssertEqual(names.count, sessions.count)
                try checkConversationHeadings(chat, sessions: sessions.count)
                let modelFields = views(chat).compactMap { $0 as? NSTextField }.filter { $0.identifier?.rawValue == "conversation-model" }
                XCTAssertEqual(modelFields.count, sessions.count)
                for field in modelFields {
                    XCTAssertLessThanOrEqual(try XCTUnwrap(field.cell).cellSize.width, field.bounds.width, field.stringValue)
                }
                let viewport = try XCTUnwrap(chat.subviews.compactMap { $0 as? NSScrollView }.first)
                try checkFixedPager(chat, scroll: viewport, scope: "conversation", limit: 20, total: 213)
                XCTAssertEqual(state.offset, 20)
                chat.pause()
                state.page(to: 0)
                let records = RecordWorkspace(store: store, report: report, openDatePicker: {})
                try await show(records, name: "records", wide: wide, dark: dark) {
                    if wide { records.select(details[1]) }
                }
                let table = try XCTUnwrap(views(records).compactMap { $0 as? NSTableView }.first)
                let list = try XCTUnwrap(views(records).compactMap { $0 as? RecordsView }.first)
                XCTAssertTrue(list.isDateAnchor(0))
                XCTAssertFalse(list.isDateAnchor(1))
                XCTAssertTrue(list.isDateAnchor(7))
                XCTAssertFalse(list.isDateAnchor(8))
                XCTAssertEqual(table.numberOfRows, details.count)
                let sample = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
                let icons = sample.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
                XCTAssertEqual(icons.count, 1)
                XCTAssertEqual(try XCTUnwrap(icons.first).frame.midY, sample.bounds.midY, accuracy: 0.5)
                XCTAssertTrue(sample.accessibilityLabel()?.contains(details[1].model) == true)
                XCTAssertTrue(sample.accessibilityLabel()?.contains(Localization.day(day, compact: true)) == true)
                if wide {
                    try checkRecordInspectorEdges(records)
                    let stamp = Localization.day(day) + " 18:00"
                    let date = try XCTUnwrap(views(records).compactMap { $0 as? NSTextField }.first { $0.stringValue == stamp })
                    XCTAssertGreaterThanOrEqual(date.frame.width, date.intrinsicContentSize.width)
                    records.select(nil)
                    records.layoutSubtreeIfNeeded()
                    let row = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
                    row.layoutSubtreeIfNeeded()
                    let inline = row.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
                    XCTAssertEqual(inline.count, 2)
                    if inline.count == 2 { XCTAssertEqual(inline[0].frame.minY, inline[1].frame.minY) }
                    XCTAssertNil(records.restoration().selectedID)

                    // Opening a record near the bottom should keep that record on screen as the rows get taller.
                    records.frame.size.height = 388
                    records.layoutSubtreeIfNeeded()
                    table.scrollRowToVisible(13)
                    let viewport = try XCTUnwrap(table.enclosingScrollView?.contentView)
                    XCTAssertTrue(table.rows(in: viewport.bounds).contains(13))
                    viewport.scroll(to: .init(x: 0, y: table.rowHeight * 8))
                    XCTAssertTrue(list.isDateAnchor(8))
                    XCTAssertFalse(list.isDateAnchor(9))
                    records.select(details[13])
                    records.layoutSubtreeIfNeeded()
                    XCTAssertEqual(records.restoration().selectedID, details[13].id)
                    XCTAssertTrue(table.rows(in: viewport.bounds).contains(13))
                }
                try checkFixedPager(records, scroll: XCTUnwrap(table.enclosingScrollView), scope: "records", limit: 50, total: 513)
                XCTAssertEqual(store.filter.offset, 50)
                XCTAssertEqual(store.filter.from, day)
                XCTAssertEqual(store.filter.to, day)
                store.filter.offset = 0
                let speed = TurnsView(store: store, openDatePicker: {})
                try await show(speed, name: "turns", wide: wide, dark: dark, inset: 0) { speed.update() }
                let chart = try XCTUnwrap(views(speed).compactMap { $0 as? TurnSpeedChart }.first)
                XCTAssertEqual(chart.frame.height, 190)
                let summary = try XCTUnwrap(chart.superview)
                let averages = summary.subviews.compactMap { $0 as? DashboardRollingValue }
                XCTAssertEqual(averages.count, 3)
                XCTAssertTrue(averages.allSatisfy { $0.frame.maxY <= chart.frame.minY })
                let reading = try XCTUnwrap(views(speed).compactMap { $0 as? NSTextField }.first {
                    $0.identifier?.rawValue == "turns-chart-reading"
                })
                let selected = try XCTUnwrap(turns.last)
                let titles = views(speed).compactMap { $0 as? NSTextField }.filter { $0.identifier?.rawValue == "turns-list-title" }
                XCTAssertEqual(titles.first?.stringValue, selected.model)
                XCTAssertTrue(reading.stringValue.contains(TurnFormat.timestamp(selected.start, timeZone: store.systemTimeZone)))
                XCTAssertTrue(reading.stringValue.contains(TurnFormat.number(selected.speed)))
                XCTAssertLessThanOrEqual(reading.intrinsicContentSize.width, reading.bounds.width)
                XCTAssertEqual(reading.frame.maxX, try XCTUnwrap(reading.superview).bounds.maxX + 2, accuracy: 0.5)
                let next = try XCTUnwrap(turns.dropLast().last)
                let time = TurnFormat.timestamp(next.start, timeZone: store.systemTimeZone)
                let row = try XCTUnwrap(views(speed).compactMap { $0 as? ActionButton }.first {
                    $0.accessibilityLabel()?.contains(time) == true
                })
                row.invoke()
                XCTAssertTrue(reading.stringValue.contains(time))
                XCTAssertTrue(reading.stringValue.contains(TurnFormat.number(next.speed)))
                let stamp = views(speed).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "turns-detail-time" }
                XCTAssertEqual(stamp?.stringValue, time)
                speed.pause()
            }
        }
    }
}
