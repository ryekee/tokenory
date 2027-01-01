// [INPUT]: Insight charts and revision-scoped queries hosted in a native window.
// [OUTPUT]: Verifies failed insight layout and retry placement, cost card order, comparison captions, forecast area and daily focus, calendar slots, request bars, Fast legend, focus, layer-only backgrounds, query reuse and idle eviction.
// [POS]: Protects the overview's compact insight chart, dynamic card styling and lazy history scroll restoration.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class InsightMarkRenderingTests: XCTestCase {
    func testSubagentConversationAlignsItsTitleMetricsAndBars() throws {
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let conversation = CodexSubagentConversation(id: "qa", title: "Audit UI layout", starts: 1, tokens: 20,
                                                     mainTurns: nil, mainTokens: nil, agents: [])
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [.init(key: "codex", summary: summary)],
                                 providers: [], models: [], details: [], hourly: nil,
                                 codexSubagents: .init(starts: 1, tokens: 20, conversations: [conversation]))
        let state = OVRankingState()
        state.toggle("sub:codex")
        let section = try XCTUnwrap(OVSubagents(width: 660, report: report, local: report, localAtSync: report,
                                               remote: [:], multi: false, remoteOnly: false, state: state))
        let card = try XCTUnwrap(section.subviews.last)
        let fields = card.subviews.compactMap { $0 as? NSTextField }
        let title = try XCTUnwrap(fields.first { $0.stringValue == conversation.title })
        let tokens = try XCTUnwrap(fields.first { $0.stringValue == L("usage.tokens") + "  20" })
        let bar = try XCTUnwrap(card.subviews.first { $0.frame.height == 4 && $0.frame.minY > tokens.frame.maxY })
        XCTAssertEqual(title.frame.minX, tokens.frame.minX)
        XCTAssertEqual(title.frame.minX + 2, bar.frame.minX)
        let buttons = card.subviews.compactMap { $0 as? OVButton }
        let toolButton = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == clientName("codex") })
        XCTAssertEqual(toolButton.frame.minX, 6)
        XCTAssertEqual(toolButton.frame.maxX, card.bounds.width - 6)
        let conversationButton = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == conversation.title })
        XCTAssertEqual(conversationButton.frame.minX, 22)
        XCTAssertEqual(conversationButton.frame.maxX, card.bounds.width - 6)
    }

    func testRankingDisclosureRevealsRowsByHeightAndKeepsTheOtherColumnInPlace() async throws {
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let tool = UsageGroup(key: "codex", summary: summary)
        let model = UsageGroup(key: "gpt-test", summary: summary)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [tool], providers: [],
                                 models: [model], details: [], hourly: nil, clientModels: [tool.key: [model]])
        let rankings = OVRankings(width: 880, report: report, local: nil, remote: [:], multi: false,
                                  state: OVRankingState(), sideBySide: true, range: nil)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 880, height: 440), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = TopView(frame: window.contentView!.bounds)
        root.addSubview(rankings)
        window.contentView = root
        window.orderBack(nil)

        func card() throws -> OVBox { try XCTUnwrap(rankings.subviews.last as? OVBox) }
        func toggle() throws {
            let button = try XCTUnwrap(try card().subviews.compactMap { $0 as? OVButton }.first)
            button.invoke()
        }
        func modelFrame() throws -> CGRect {
            let rightColumn = try card().subviews.compactMap { $0 as? NSTextField }
            return try XCTUnwrap(rightColumn.first { $0.stringValue == model.key && $0.frame.minX > 440 }).frame
        }

        let closedHeight = rankings.frame.height
        let rightModel = try modelFrame()
        var heights = [CGFloat]()
        rankings.resized = { [weak rankings] in
            if let height = rankings?.frame.height { heights.append(height) }
        }
        defer { rankings.resized = nil }
        try toggle()
        if !rankings.reduceMotion {
            XCTAssertEqual(rankings.frame.height, closedHeight)
            let clip = try XCTUnwrap(try card().subviews.compactMap { $0 as? TopView }.last)
            XCTAssertTrue(clip.clipsToBounds)
            XCTAssertEqual(clip.frame.height, 0)
            XCTAssertEqual(clip.alphaValue, 1)
        }
        try await Task.sleep(for: .milliseconds(350))
        let openHeight = rankings.frame.height
        XCTAssertGreaterThan(openHeight, closedHeight)
        XCTAssertEqual(try modelFrame(), rightModel)
        if !rankings.reduceMotion { XCTAssertTrue(heights.contains { $0 > closedHeight && $0 < openHeight }) }
        try toggle()
        try toggle()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(rankings.frame.height, openHeight)
        try toggle()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(rankings.frame.height, closedHeight)
        XCTAssertEqual(try modelFrame(), rightModel)
    }

    func testOverviewRestoresVisibleInsightAfterEarlierSectionsChangeHeight() {
        func geometry(sectionY: CGFloat, viewportY: CGFloat, width: CGFloat = 800) -> OverviewInsightAnchor {
            OverviewInsightAnchor(section: CGRect(x: 22, y: sectionY, width: width - 44, height: 880),
                                  viewport: CGRect(x: 0, y: viewportY, width: width, height: 540))
        }

        let reading = geometry(sectionY: 960, viewportY: 904)
        let compact = geometry(sectionY: 908, viewportY: 904)
        XCTAssertEqual(compact.restoredOffset(from: reading), 852)
        // The scroll view may already have compensated, for example near the end of the document.
        XCTAssertNil(geometry(sectionY: 908, viewportY: 852).restoredOffset(from: reading))
        // Ordinary scrolling, resizing, and content below the fold must not set a scroll target.
        XCTAssertNil(geometry(sectionY: 960, viewportY: 924).restoredOffset(from: reading))
        XCTAssertNil(geometry(sectionY: 908, viewportY: 904, width: 600).restoredOffset(from: reading))
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 960, viewportY: 128)))
        // A glimpse of insights below the ranking being expanded is not the reading position.
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 960, viewportY: 520)))
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 430, viewportY: 0)))
    }

    func testInsightGridKeepsItsRowsAcrossLoadingFailureAndResults() {
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [], details: [], hourly: nil)
        let insights = DesktopUsageInsights(report: report, filter: UsageFilter(), calendar: Localization.reportingCalendar,
                                           history: [], hourlyTokens: Array(repeating: 0, count: 24))
        let manyTools = AgentWorkReport(totalMs: 20_000, tools: (1...20).map { .init(client: "tool-\($0)", workMs: 1_000) })

        func height(wide: Bool, usage: OverviewQueryState<DesktopUsageInsights>?,
                    work: OverviewQueryState<AgentWorkReport>) -> CGFloat {
            let grid = DesktopInsightsView(wide: wide, insights: usage, work: work, deviceName: "Test Mac")
            if usage != nil {
                let ids = grid.subviews.compactMap { ($0 as? OVInsightTile)?.accessibilityIdentifier() }
                XCTAssertEqual(Array(ids.prefix(3)), ["insight.streak", "insight.monthly_pace", "insight.next_month"])
            }
            return grid.fittingSize.height
        }

        let oneRow = height(wide: true, usage: nil, work: .loading)
        let fourRows = height(wide: true, usage: .loading, work: .loading)
        let sixRows = height(wide: false, usage: .loading, work: .loading)
        let rowStep = (sixRows - fourRows) / 2
        XCTAssertEqual(rowStep, 212, accuracy: 1)
        XCTAssertEqual(fourRows - oneRow, 3 * rowStep, accuracy: 1)
        XCTAssertEqual(DesktopInsightsView.height(wide: false, usage: true, work: false), sixRows - rowStep)
        for wide in [true, false] {
            let expected = wide ? fourRows : sixRows
            XCTAssertEqual(height(wide: wide, usage: .loading, work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loading), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .failed("Reload", retry: {}), work: .loading), expected, accuracy: 1)
        }
    }

    func testDailyMarkFormatsOnlyForSustainedHoverOrVoiceOver() async throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 120),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let card = OVInsightSurface(frame: window.contentView!.bounds)
        window.contentView = card
        defer { card.leave(); window.close() }
        var readings = [String]()
        for (index, day) in ["2027-01-01", "2027-01-02"].enumerated() {
            card.addDayMark(.init(x: 10 + CGFloat(index) * 25, y: 20, width: 20, height: 50),
                            day: day, color: .systemBlue, projected: true) {
                readings.append(day)
                return "10 Tokens"
            }
        }
        window.displayIfNeeded()
        card.track(.init(x: 15, y: 25))
        XCTAssertEqual(card.focused, "2027-01-01")
        card.track(.init(x: 40, y: 25))
        XCTAssertEqual(card.focused, "2027-01-02")
        XCTAssertTrue(readings.isEmpty)
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(readings, ["2027-01-02"])
        card.leave()
        XCTAssertNil(card.focused)
        _ = card.accessibilityChildren()
        XCTAssertEqual(readings.suffix(2), ["2027-01-01", "2027-01-02"])
    }

    func testForecastAreaJoinsDayCentersAndHighlightsOnlyTheFocusedDay() throws {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 80)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let chart = OVInsightSurface(frame: frame)
        chart.surface = .black
        window.contentView = chart
        defer { chart.leave(); window.close() }
        for (index, height) in [20, 60, 0, 20].enumerated() {
            let x = 10 + index * 20
            chart.addDayMark(CGRect(x: x, y: 70 - height, width: 20, height: height),
                             day: "2027-01-0\(index + 1)", color: .blue,
                             hit: CGRect(x: x, y: 10, width: 20, height: 60), projected: true) { "Tokens" }
        }
        chart.connectForecastDays()
        window.orderBack(nil)
        func render() throws -> NSBitmapImageRep {
            chart.displayIfNeeded()
            let bitmap = try XCTUnwrap(chart.bitmapImageRepForCachingDisplay(in: frame))
            chart.cacheDisplay(in: frame, to: bitmap)
            return bitmap
        }
        func blue(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> CGFloat {
            let color = bitmap.colorAt(x: x * bitmap.pixelsWide / 100, y: y * bitmap.pixelsHigh / 80)
            return try XCTUnwrap(color?.usingColorSpace(.sRGB)).blueComponent
        }
        let normal = try render()
        // At the slot boundary the line is halfway up the slope, with no bar gap.
        XCTAssertLessThan(try blue(normal, 30, 20), 0.03)
        XCTAssertGreaterThan(try blue(normal, 30, 40), 0.08)
        XCTAssertLessThan(try blue(normal, 30, 40), 0.5)
        chart.track(CGPoint(x: 40, y: 40))
        XCTAssertEqual(chart.focused, "2027-01-02")
        let focused = try render()
        XCTAssertGreaterThan(try blue(focused, 40, 40), 0.5)
        XCTAssertEqual(try blue(focused, 30, 40), try blue(normal, 30, 40), accuracy: 0.01)
        chart.track(CGPoint(x: 60, y: 40))
        XCTAssertEqual(chart.focused, "2027-01-03")
    }

    func testNextMonthCardFillsThePlotAndReadsTheRealCalendarDates() throws {
        var calendar = Localization.reportingCalendar
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        let summary = UsageSummary(tokens: 200, tokenBreakdown: .init(input: 180, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [], details: [], hourly: nil)
        for (month, count) in [("2024-01", 29), ("2024-12", 31)] {
            let days = (10...17).map { UsageGroup(key: month + "-\($0)", summary: summary) }
            let end = month + "-17"
            let insights = DesktopUsageInsights(report: report, filter: .init(from: end, to: end), calendar: calendar,
                                               history: days, hourlyTokens: [],
                                               now: try XCTUnwrap(Localization.date(end, timeZone: calendar.timeZone)))
            let grid = DesktopInsightsView(wide: false, insights: .loaded(insights), work: nil, deviceName: nil, width: 502)
            let card = try XCTUnwrap(grid.subviews.first { $0.accessibilityIdentifier() == "insight.next_month" })
            let title = try XCTUnwrap(card.accessibilityLabel())
            XCTAssertTrue(title.contains(count == 29 ? "2024" : "2025"))
            let group = try XCTUnwrap(card.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first {
                $0.accessibilityLabel() == L("insight.forecast_tokens")
            })
            let marks = try XCTUnwrap(group.accessibilityChildren() as? [NSAccessibilityElement])
            XCTAssertEqual(marks.count, count)
            let last = count == 29 ? "2024-02-29" : "2025-01-31"
            XCTAssertEqual(marks.last?.accessibilityLabel(), LF("insight.projected_cost_day", Localization.day(last)))
            XCTAssertEqual(marks.last?.accessibilityValue() as? String, usd(1) + " · 200 Tokens")
            let labels = card.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(labels.map(\.stringValue), [usd(Double(count)), compactTokens(Int64(count * 200)) + " Tokens"])
            let amount = try XCTUnwrap(labels.first?.font)
            let tokens = try XCTUnwrap(labels.last?.font)
            XCTAssertGreaterThan(amount.pointSize, tokens.pointSize)
        }
    }

    func testNextMonthComparesCostsBelowTokensAndExposesTheBaseline() throws {
        var calendar = Localization.reportingCalendar
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        func sample(_ cost: Double) -> UsageSummary {
            UsageSummary(tokens: 200, tokenBreakdown: .init(input: 180, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                         knownEstimatedCostUsd: cost, unpricedTokens: 0, costStatus: "complete",
                         recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        }
        let report = UsageReport(revision: 1, summary: sample(1), daily: [], clients: [], providers: [], models: [], details: [], hourly: nil)
        let recent = (2...29).map { UsageGroup(key: String(format: "2026-12-%02d", $0), summary: sample(1)) }
        let now = try XCTUnwrap(Localization.date("2026-12-30", timeZone: calendar.timeZone))
        let month = try XCTUnwrap(Localization.date("2026-11-01", timeZone: calendar.timeZone))
            .formatted(Date.FormatStyle(locale: Localization.locale, timeZone: calendar.timeZone).year().month(.abbreviated))
        for (base, delta) in [(62.0, "↓ 50%"), (15.5, "↑ 100%"), (31, "0%"), (0, "")] {
            let history = [UsageGroup(key: "2026-11-01", summary: sample(base))] + recent
            let insights = DesktopUsageInsights(report: report, filter: .init(from: "2026-12-29", to: "2026-12-29"),
                                               calendar: calendar, history: history, hourlyTokens: [], now: now)
            let grid = DesktopInsightsView(wide: false, insights: .loaded(insights), work: nil, deviceName: nil, width: 480)
            let card = try XCTUnwrap(grid.subviews.first { $0.accessibilityIdentifier() == "insight.next_month" })
            let labels = card.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
            let amount = LF("insight.forecast_month_cost", month, usd(base))
            let line = base == 0 ? amount : LF("insight.forecast_month_change", delta, month)
            XCTAssertEqual(labels.map(\.stringValue), [usd(31), compactTokens(6_200) + " Tokens", line])
            if base > 0 { XCTAssertTrue(try XCTUnwrap(card.accessibilityHelp()).contains(amount)) }
            let caption = try XCTUnwrap(labels.last)
            XCTAssertLessThanOrEqual(caption.attributedStringValue.size().width, caption.frame.width)
        }
    }

    func testInsightChartsKeepTheirAccessibleNamesAndDailyReadings() throws {
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let days = ["2025-01-01", "2025-01-02"].map { UsageGroup(key: $0, summary: summary) }
        let report = UsageReport(revision: 1, summary: summary, daily: days, clients: [], providers: [], models: [], details: [], hourly: nil)
        let insights = DesktopUsageInsights(report: report, filter: UsageFilter(from: days[0].key, to: days[1].key),
                                           calendar: Localization.reportingCalendar, history: days, hourlyTokens: [])
        let grid = DesktopInsightsView(wide: true, insights: .loaded(insights), work: nil, deviceName: nil)
        let groups = grid.subviews.compactMap { $0 as? OVInsightTile }.flatMap { tile in
            (tile.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        }
        for (name, value) in [("insight.recent_streak_days", "100 Tokens"),
                              ("insight.daily_cost", usd(1)), ("insight.daily_request_average", "50 Tokens")] {
            let group = try XCTUnwrap(groups.first { $0.accessibilityLabel() == L(name) }, name)
            let marks = try XCTUnwrap(group.accessibilityChildren() as? [NSAccessibilityElement])
            XCTAssertEqual(marks.count, name == "insight.daily_cost" ? 30 : days.count)
            XCTAssertEqual(marks.first?.accessibilityLabel(), Localization.day(days[0].key))
            XCTAssertEqual(marks.first?.accessibilityValue() as? String, value)
            if name == "insight.daily_cost" {
                XCTAssertEqual(marks[2].accessibilityLabel(), LF("insight.projected_cost_day", Localization.day("2025-01-03")))
                XCTAssertEqual(marks[2].accessibilityValue() as? String, usd(0.5))
            }
        }
    }

    func testHourlyRequestReadingsAndFastLegendUseTheSelectedReport() throws {
        var calendar = Localization.reportingCalendar
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2, fastTokens: 20)
        let day = "2025-01-02"
        let hours = HourlyUsage(buckets: [.init(key: day + "T09:00:00+08:00", summary: summary)], unallocated: summary)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [],
                                 details: [], hourly: hours)
        let insights = DesktopUsageInsights(report: report, filter: .init(from: day, to: day), calendar: calendar,
                                           history: [.init(key: day, summary: summary)], hourlyTokens: [])
        let grid = DesktopInsightsView(wide: false, insights: .loaded(insights), work: nil, deviceName: nil)
        let tile = try XCTUnwrap(grid.subviews.first { $0.accessibilityIdentifier() == "insight.per_request" })
        let group = try XCTUnwrap(tile.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first {
            $0.accessibilityLabel() == L("insight.hourly_request_average")
        })
        let marks = try XCTUnwrap(group.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks.first?.accessibilityLabel(), "09:00")
        XCTAssertEqual(marks.first?.accessibilityValue() as? String, "50 Tokens")
        let ticks = tile.subviews.compactMap { $0 as? NSTextField }.filter { $0.frame.minY > 165 }
        XCTAssertEqual(ticks.map(\.stringValue), ["00", "06", "12", "18", "23"])
        for tick in ticks {
            XCTAssertGreaterThanOrEqual(tick.frame.width - 4, ceil(tick.attributedStringValue.size().width))
        }
        let state = OVRankingState()
        let panel = OVRankings(width: 560, report: report, local: report, remote: [:],
                               multi: true, state: state, sideBySide: false, range: nil)
        func bolts() -> [FastMark] { panel.subviews.flatMap { $0.subviews.compactMap { $0 as? FastMark } } }
        XCTAssertEqual(bolts().count, 1)
        XCTAssertNotNil(bolts().first?.image)
        state.metric = .cost
        panel.populate()
        XCTAssertTrue(bolts().isEmpty)
    }

    func testOverviewRestoresTheBottomAfterTheExpandedHistoryLegendLoads() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Tokenory-history-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let worker = directory.appending(path: "worker.py")
        let engine = EngineClient(helper: worker, directory: directory, requestTimeout: .seconds(3))
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            assert request['operation'] == 'activity'
            p = request['payload']
            summary = dict(tokens=100, tokenBreakdown=dict(input=100, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                           unpricedTokens=100, costStatus='unknown', recordCount=1, activeDays=1)
            models = [dict(date=p['to'], client='codex', model='model'+str(i), summary=summary) for i in range(30)]
            result = dict(revision=1, daily=[dict(key=p['to'], summary=summary)], modelDays=models,
                          **{'from': p['from'], 'to': p['to']})
            print(json.dumps(dict(version=1, id=request['id'], result=result)), flush=True)
        """#.write(to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)
        try await engine.start()
        let store = UsageStore(engine: engine, directory: directory)
        await store.retryAnnualActivity()
        let activity = try XCTUnwrap(store.activity)
        XCTAssertEqual(store.annualInsightAvailability(for: .local, filter: store.filter), .available)
        let report = UsageReport(revision: 1, summary: try XCTUnwrap(activity.daily.first?.summary), daily: activity.daily,
                                 clients: [], providers: [], models: [], details: [], hourly: nil)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 670, height: 550), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func mount(_ saved: OverviewView.Restoration) throws -> (OverviewView, NSScrollView) {
            let view = OverviewView(store: store, openDatePicker: {})
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            view.update(report: report, scope: .local, isActive: true, restoring: saved)
            view.layoutSubtreeIfNeeded()
            return (view, try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first))
        }
        func end(_ scroll: NSScrollView) throws -> CGFloat {
            try XCTUnwrap(scroll.documentView).frame.height - scroll.contentSize.height
        }
        let (original, scroll) = try mount(.init(filter: store.filter, scope: .local, offset: 0, pinned: nil,
                                                metric: .tokens, expanded: [], history: .init(pinned: nil, metric: .tokens,
                                                average: false, client: "", expanded: true), previousRange: nil, inspected: nil))
        let placeholderEnd = try end(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: placeholderEnd))
        scroll.reflectScrolledClipView(scroll.contentView)
        original.needsLayout = true
        original.layoutSubtreeIfNeeded()
        let expandedEnd = try end(scroll)
        XCTAssertGreaterThan(expandedEnd, placeholderEnd + 100)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: expandedEnd))
        scroll.reflectScrolledClipView(scroll.contentView)
        let saved = try XCTUnwrap(original.restoration())
        XCTAssertTrue(saved.history.expanded)
        XCTAssertEqual(saved.offset, expandedEnd, accuracy: 1)
        let (_, restored) = try mount(saved)
        XCTAssertEqual(try end(restored), expandedEnd, accuracy: 1)
        XCTAssertEqual(restored.contentView.bounds.minY, expandedEnd, accuracy: 1)
    }

    func testOverviewCardUpdatesItsLayerAcrossAppearancesWithoutARasterBackground() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 430),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let card = OVCardSurface(frame: .init(x: 8, y: 8, width: 720, height: 390))
        try XCTUnwrap(window.contentView).addSubview(card)
        let label = card.label("Total", 10, 10, 90)
        window.orderBack(nil)
        var fills: [CGColor] = []
        var borders: [CGColor] = []
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            card.appearance = NSAppearance(named: appearance)
            card.layoutSubtreeIfNeeded()
            card.displayIfNeeded()
            let layer = try XCTUnwrap(card.layer)
            XCTAssertTrue(card.wantsUpdateLayer)
            XCTAssertNil(layer.contents)
            fills.append(try XCTUnwrap(layer.backgroundColor))
            borders.append(try XCTUnwrap(layer.borderColor))
            XCTAssertEqual(layer.shadowOpacity, appearance == .aqua ? 0.045 : 0, accuracy: 0.0001)
            XCTAssertEqual(layer.cornerRadius, WorkspaceStyle.panelRadius)
            XCTAssertEqual(layer.borderWidth, 0.5)
            XCTAssertTrue(label.window === window)
        }
        XCTAssertNotEqual(fills[0], fills[1])
        XCTAssertNotEqual(borders[0], borders[1])
    }

    func testOverviewQueryWaitsForDemandAndReplacesOldRevisions() async throws {
        var calls = 0
        var failures = 0
        var seen: [String] = []
        var retry: (() -> Void)?
        var fail = false

        let host = OverviewQueryPanel<String, Int, String>()
        func panel(_ key: String, _ version: Int, active: Bool = true) {
            host.update(key: key, version: version, isActive: active) {
                calls += 1
                try await Task.sleep(for: .milliseconds(25))
                if fail {
                    failures += 1
                    throw CocoaError(.fileReadUnknown)
                }
                return "\(key)-\(version)"
            } content: { result in
                let value: String = {
                    switch result {
                    case .loading: return "loading"
                    case .failed(_, let action): retry = action; return "failed"
                    case .loaded(let text): return text
                    }
                }()
                seen.append(value)
            }
        }
        func wait(for value: String, failures expectedFailures: Int = 0) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while (seen.last != value || failures < expectedFailures), .now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(seen.last, value)
            XCTAssertGreaterThanOrEqual(failures, expectedFailures)
        }

        panel("local", 1, active: false)
        try await wait(for: "loading")
        XCTAssertEqual(calls, 0)

        panel("local", 1)
        try await wait(for: "local-1")
        panel("remote", 1)
        try await wait(for: "remote-1")
        panel("local", 1)
        try await wait(for: "local-1")
        XCTAssertEqual(calls, 2)

        seen.removeAll()
        fail = true
        panel("local", 2)
        try await wait(for: "failed")
        XCTAssertFalse(seen.contains("local-1"))
        panel("remote", 1)
        try await wait(for: "remote-1")
        XCTAssertEqual(calls, 3)
        panel("local", 2)
        try await wait(for: "failed", failures: 2)
        fail = false
        try XCTUnwrap(retry)()
        try await wait(for: "local-2")
        XCTAssertEqual(calls, 5)

        host.pause()
        panel("local", 2)
        XCTAssertEqual(seen.last, "local-2")
        XCTAssertEqual(calls, 5)
        host.releaseResults()
        panel("local", 2, active: false)
        XCTAssertEqual(seen.last, "loading")
        XCTAssertEqual(calls, 5)
        panel("local", 2)
        try await wait(for: "local-2")
        XCTAssertEqual(calls, 6)
    }

    func testHourlyEdgeBarsAndFocusedMark() throws {
        let width = 240
        let height = 56
        var values = Array(repeating: Int64(0), count: 24)
        values[0] = 45
        values[23] = 100

        func render(focused: String?) throws -> NSBitmapImageRep {
            let chart = InsightHourlyChart(values: values, peakStart: nil)
            chart.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
            chart.surface = .black
            chart.corner = 0
            chart.focused = focused
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = chart
            window.setContentSize(NSSize(width: CGFloat(width), height: CGFloat(height)))
            window.orderBack(nil)
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return bitmap
        }

        let normal = try render(focused: nil)
        let focused = try render(focused: "0")
        XCTAssertEqual(normal.pixelsWide, focused.pixelsWide)
        XCTAssertEqual(normal.pixelsHigh, focused.pixelsHigh)

        for (name, bitmap) in [("hourly-normal", normal), ("hourly-focus-00", focused)] {
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                          uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func components(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> [CGFloat] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }

        var changed: [(x: Int, y: Int)] = []
        var bluePixels = Set<Int>()
        var clippedLabelPixels: [(x: Int, y: Int)] = []
        for y in 0..<normal.pixelsHigh {
            for x in 0..<normal.pixelsWide {
                let before = try components(normal, x: x, y: y)
                let after = try components(focused, x: x, y: y)
                if zip(before, after).contains(where: { abs($0 - $1) > 0.025 }) {
                    changed.append((x, y))
                    // Every changed pixel must have been part of a blue mark.
                    XCTAssertGreaterThan(before[2], before[0] + 0.003, "Focus changed background at (\(x), \(y))")
                }
                if (x == 0 || x == normal.pixelsWide - 1), y > normal.pixelsHigh * 3 / 4,
                   before[0] > 0.15, abs(before[0] - before[2]) < 0.05 {
                    clippedLabelPixels.append((x, y))
                }
                if before[2] > before[0] + 0.04 && before[2] > 0.08 {
                    bluePixels.insert(x)
                }
            }
        }
        let scale = CGFloat(normal.pixelsWide) / CGFloat(width)
        let leftEdge = try XCTUnwrap(bluePixels.min())
        let rightEdge = try XCTUnwrap(bluePixels.max())
        XCTAssertLessThan(leftEdge, Int(12 * scale), "The 00 bar is not near the start")
        XCTAssertGreaterThan(rightEdge, normal.pixelsWide - Int(12 * scale), "The 23 bar is not near the end")
        let leftColumns = bluePixels.filter { $0 < Int(12 * scale) }.count
        let rightColumns = bluePixels.filter { $0 >= normal.pixelsWide - Int(12 * scale) }.count
        XCTAssertGreaterThan(leftColumns, Int(2 * scale))
        XCTAssertEqual(leftColumns, rightColumns, accuracy: Int(scale) + 1,
                       "The edge bars must retain equal widths")
        XCTAssertTrue(clippedLabelPixels.isEmpty, "An edge label is clipped at the chart boundary: \(clippedLabelPixels)")
        XCTAssertFalse(changed.isEmpty, "Focusing hour 00 did not alter its bar")
        for point in changed {
            XCTAssertLessThan(point.x, Int(12 * scale), "Focus changed a different hour at (\(point.x), \(point.y))")
        }
    }
}

extension InsightMarkRenderingTests {
    func testFailedInsightKeepsItsValueSlotAndRetry() throws {
        for width: CGFloat in [148, 252, 350] {
            var attempts = 0
            let state = OverviewQueryState<Int>.failed(L("error.timeout"), retry: { attempts += 1 })
            let tile = OVInsightTile.status("insight.next_month", glyph: .nextMonth, width: width, state: state, show: true)
            let labels = tile.subviews.compactMap { $0 as? NSTextField }
            let value = try XCTUnwrap(labels.first { $0.stringValue == "—" })
            let detail = try XCTUnwrap(labels.first { $0.stringValue == L("error.timeout") })
            let retry = try XCTUnwrap(tile.subviews.compactMap { $0 as? ActionButton }.first)
            XCTAssertTrue(retry.isWorkspaceAction)
            XCTAssertEqual(retry.frame.maxX, width - WorkspaceLayout.card)
            XCTAssertEqual(retry.frame.maxY, tile.bounds.height - WorkspaceLayout.card)
            XCTAssertEqual(retry.frame.height, WorkspaceLayout.controlHeight)
            XCTAssertEqual(detail.font, WorkspaceType.caption)
            XCTAssertEqual(value.frame.minY, 40, accuracy: 1)
            XCTAssertGreaterThan(detail.frame.minY, value.frame.maxY)
            XCTAssertTrue(tile.bounds.contains(retry.frame))
            XCTAssertFalse(retry.frame.intersects(detail.frame))
            retry.invoke()
            XCTAssertEqual(attempts, 1)
        }
    }
}
