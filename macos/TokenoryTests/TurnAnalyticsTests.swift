// [INPUT]: Typed turn fixtures and IPC-shaped JSON.
// [OUTPUT]: Verifies summaries, search control spacing, Fast indicators, pagination, async scroll restoration, chart and detail layout.
// [POS]: Native turn analytics contract; no synthetic observations in gaps.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

final class TurnAnalyticsTests: XCTestCase {
    @MainActor
    func testSearchAndSortKeepsTheLabelAndChevronAnchored() throws {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "appLanguage")
        defer { defaults.set(original, forKey: "appLanguage") }
        for language in ["zh-Hans", "en"] {
            defaults.set(language, forKey: "appLanguage")
            let picker = TurnPickerButton(action: {})
            let label = try XCTUnwrap(picker.subviews.compactMap { $0 as? NSTextField }.first)
            let arrow = try XCTUnwrap(picker.subviews.compactMap { $0 as? NSImageView }.first)
            let width = picker.preferredWidth
            picker.frame.size = .init(width: width, height: WorkspaceLayout.controlHeight)
            for title in [L("turns.search_sort"), "QA", String(repeating: "Long search ", count: 8)] {
                picker.displayText = title
                picker.layoutSubtreeIfNeeded()
                XCTAssertEqual(picker.preferredWidth, width)
                XCTAssertGreaterThanOrEqual(arrow.frame.minX - label.frame.maxX, 8)
                XCTAssertEqual(label.frame.minX, WorkspaceMenuLabel.leading - WorkspaceLayout.fieldInset, accuracy: 0.5)
                XCTAssertEqual(picker.bounds.maxX - arrow.frame.maxX, 7, accuracy: 0.5)
                if title == L("turns.search_sort") || title == "QA" {
                    let textWidth = ceil(label.attributedStringValue.size().width)
                    XCTAssertGreaterThanOrEqual(label.frame.width - 4, textWidth)
                }
            }
        }
    }

    @MainActor
    func testFastSymbolHugsTheTitleAndSurvivesTruncation() throws {
        for name in ["样式优化", String(repeating: "Layout review ", count: 10)] {
            let row = OVBox(frame: .init(x: 0, y: 0, width: 150, height: 20))
            let title = row.turnTitle(name, speed: .init(speed: "fast", source: "reported"),
                                      in: row.bounds, size: 12, weight: .medium)
            let mark = try XCTUnwrap(row.subviews.compactMap { $0 as? FastMark }.first)
            XCTAssertEqual(title.stringValue, name)
            XCTAssertLessThanOrEqual(mark.frame.maxX, row.bounds.maxX)
            XCTAssertEqual(mark.frame.midY, row.bounds.midY)
            XCTAssertEqual(mark.frame.minX, min(134, OVText.width(name, 12, weight: .medium)) + 4)
            XCTAssertNotNil(mark.toolTip)
        }
        let row = OVBox(frame: .init(x: 0, y: 0, width: 150, height: 20))
        row.turnTitle("Standard", speed: nil, in: row.bounds, size: 12, weight: .medium)
        XCTAssertFalse(row.subviews.contains { $0 is FastMark })
    }

    @MainActor
    func testSpeedPageKeepsTheTrendCardForASuccessfulEmptyResult() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let query = TurnQuery(from: store.filter.from, to: store.filter.to, model: nil, client: nil)
        let page = TurnsView(store: store, openDatePicker: {})
        page.frame = CGRect(x: 0, y: 0, width: 560, height: 700)
        func chart(in view: NSView) -> TurnSpeedChart? {
            if let chart = view as? TurnSpeedChart { return chart }
            return view.subviews.lazy.compactMap { chart(in: $0) }.first
        }
        var heights = [CGFloat]()
        let populated = [turn("test", start: 1_797_000_000_000, duration: 2_000, tokens: 200)]
        for turns: [AgentTurn] in [populated, []] {
            store.turnAnalytics = TurnPresentation(report: .init(revision: 1, models: [], turns: turns), query: query)
            store.turnsQuery = query
            page.update()
            page.layoutSubtreeIfNeeded()
            heights.append(try XCTUnwrap(chart(in: page)).frame.height)
        }
        XCTAssertEqual(heights, [190, 190])
    }

    @MainActor
    private func restoredTurns(order: TurnSort, page: Int, offset: NSPoint) throws -> (TurnsView, NSScrollView) {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let day = "2026-11-18"
        store.filter = UsageFilter(from: day, to: day)
        let start = Int64(try XCTUnwrap(Localization.date(day)).timeIntervalSince1970 * 1000)
        let query = TurnsView.selectedQuery(in: store)
        let rows = (0..<9).map { index in
            turn("turn-\(index)", start: start + Int64(index) * 10_000, duration: 2_000, tokens: 100 - Int64(index))
        }
        store.turnAnalytics = TurnPresentation(report: .init(revision: 1, models: [], turns: rows), query: query)
        store.turnsQuery = query
        let saved = TurnsView.Restoration(query: query, order: order, search: "", page: page,
                                          selectedID: nil, chartID: nil, bucket: nil, offset: offset)
        let decoded = try JSONDecoder().decode(TurnsView.Restoration.self, from: JSONEncoder().encode(saved))
        let view = TurnsView(store: store, restoring: decoded, openDatePicker: {})
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 420)
        view.update()
        view.layoutSubtreeIfNeeded()
        return (view, try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first))
    }

    @MainActor
    func testTurnsClampRestoredPageAndScrollPositionToTheCurrentResults() throws {
        let (first, _) = try restoredTurns(order: .newest, page: -1, offset: .init(x: -30, y: -50))
        XCTAssertEqual(first.restoration().page, 0)
        XCTAssertEqual(first.restoration().offset, .zero)

        let (last, scroll) = try restoredTurns(order: .newest, page: .max, offset: .init(x: 500, y: 10_000))
        let end = try XCTUnwrap(scroll.documentView).frame.height - scroll.contentSize.height
        XCTAssertGreaterThan(end, 0)
        XCTAssertEqual(last.restoration().page, 1)
        XCTAssertEqual(last.restoration().offset.x, 0, accuracy: 1)
        XCTAssertEqual(last.restoration().offset.y, end, accuracy: 1)
    }

    @MainActor
    func testUserScrollWinsOverPendingTurnSortRestoration() async throws {
        let (view, scroll) = try restoredTurns(order: .speed, page: 0, offset: .init(x: 0, y: 300))
        func rowButton(in view: NSView) -> ActionButton? {
            if let button = view as? ActionButton, button.frame.height == 52 { return button }
            return view.subviews.lazy.compactMap { rowButton(in: $0) }.first
        }
        XCTAssertFalse(try XCTUnwrap(rowButton(in: view)).isEnabled)
        XCTAssertEqual(view.restoration().offset.y, 300)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 72))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        let deadline = ContinuousClock.now + .seconds(2)
        while rowButton(in: view)?.isEnabled != true, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(try XCTUnwrap(rowButton(in: view)).isEnabled)
        XCTAssertEqual(scroll.contentView.bounds.minY, 72, accuracy: 1)
        XCTAssertEqual(view.restoration().offset.y, 72, accuracy: 1)
    }

    @MainActor
    func testChartSelectionReplacesThePendingTurnSortRestoration() throws {
        let (view, scroll) = try restoredTurns(order: .duration, page: 0, offset: .init(x: 0, y: 300))
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { view.pause(); window.close() }
        window.contentView = view
        let chart = try XCTUnwrap(scroll.documentView?.subviews.flatMap(\.subviews).compactMap { $0 as? TurnSpeedChart }.first)
        let mark = try XCTUnwrap(chart.accessibilityChildren()?.first as? NSAccessibilityElement)
        XCTAssertEqual(view.restoration().offset.y, 300)
        XCTAssertTrue(mark.accessibilityPerformPress())
        XCTAssertNotNil(view.restoration().bucket)
        XCTAssertEqual(view.restoration().offset, scroll.contentView.bounds.origin)
        XCTAssertTrue(mark.accessibilityPerformPress())
        XCTAssertNil(view.restoration().bucket)
    }

    @MainActor
    func testTurnDetailAlignsMetricsAndFitsOptionalBreakdowns() throws {
        let start: Int64 = 1_797_000_000_000
        func detail(wait: Int64?, reasoning: Int64?, width: CGFloat) -> TurnDetailCard {
            let turn = AgentTurn(id: "qa", sessionId: "qa", turnId: "qa", project: "", model: "gpt-6.2-sol",
                                 effort: "xhigh", startMs: start, endMs: start + 279_000, durationMs: 279_000,
                                 ttftMs: wait == nil ? nil : 34_200, generatedTokens: 9_998,
                                 reasoningTokens: reasoning, requests: 13, toolCalls: 12, toolWaitMs: wait)
            return TurnDetailCard(turn: turn, width: width)
        }
        for width: CGFloat in [340, 416, 660] {
            let full = detail(wait: 29_000, reasoning: 6_244, width: width)
            let compact = detail(wait: nil, reasoning: nil, width: width)
            XCTAssertGreaterThan(full.frame.height - compact.frame.height, 44)
            let fields = full.subviews.compactMap { $0 as? NSTextField }
            let speed = try XCTUnwrap(fields.first { $0.stringValue.hasSuffix(" tok/s") })
            let reasoning = try XCTUnwrap(fields.first { $0.stringValue == Int64(6_244).formatted(.number.locale(Localization.locale)) })
            let ttft = try XCTUnwrap(fields.first { $0.stringValue.hasSuffix(" " + L("turns.seconds_unit")) })
            XCTAssertEqual(speed.frame.minY, reasoning.frame.minY)
            XCTAssertEqual(speed.frame.minY, ttft.frame.minY)
            let heading = try XCTUnwrap(fields.first { $0.stringValue == L("turns.speed") })
            XCTAssertEqual(speed.frame.minY - heading.frame.maxY, 10)
            XCTAssertEqual(speed.frame.minX, heading.frame.minX)
            XCTAssertGreaterThan(full.frame.height, fields.map { $0.frame.maxY }.max() ?? 0)
            for value in [speed, reasoning, ttft] {
                XCTAssertLessThanOrEqual(value.attributedStringValue.size().width, value.frame.width)
            }
        }
    }

    private func turn(_ id: String, start: Int64, duration: Int64, tokens: Int64,
                      reasoning: Int64? = 20, ttft: Int64? = 1_000) -> AgentTurn {
        AgentTurn(id: id, sessionId: "session", turnId: id, project: "project", model: "model",
                  effort: "medium", startMs: start, endMs: start + duration, durationMs: duration,
                  ttftMs: ttft, generatedTokens: tokens, reasoningTokens: reasoning,
                  requests: 1, toolCalls: 0, toolWaitMs: 0)
    }
    func testWorkQueryUsesLocalMidnightsAcrossDaylightSavingChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (day, hours) in [("2026-03-08", 23), ("2026-11-01", 25)] {
            let query = AgentWorkQuery(filter: .init(from: day, to: day, client: "codex", provider: "openai",
                                                      model: "gpt"), calendar: calendar)
            let start = try XCTUnwrap(query.fromMs)
            let end = try XCTUnwrap(query.toMs)
            XCTAssertEqual(end - start, Int64(hours * 3_600_000))
            XCTAssertEqual(query.client, "codex")
            XCTAssertEqual(query.provider, "openai")
            XCTAssertEqual(query.model, "gpt")
        }
        let all = AgentWorkQuery(filter: .init(), calendar: calendar)
        XCTAssertNil(all.fromMs)
        XCTAssertNil(all.toMs)
    }

    func testFullRangeWeightedSpeedAndMissingMeasurements() {
        let rows = [turn("a", start: 1000, duration: 10000, tokens: 100, reasoning: 20, ttft: 1000),
                    turn("b", start: 20000, duration: 4000, tokens: 200, reasoning: 80, ttft: 3000),
                    turn("c", start: 50000, duration: 6000, tokens: 300, reasoning: nil, ttft: nil)]
        let data = TurnPresentation(report: TurnReport(revision: 1, models: ["model"], turns: rows))
        XCTAssertEqual(data.averageSpeed, 30)
        XCTAssertEqual(data.averageTTFTSeconds, 2)
        XCTAssertEqual(data.averageReasoning, 50)
        XCTAssertEqual(data.reasoningCoverage, 2)
        XCTAssertEqual(data.reasoningShare!, 100.0 / 300, accuracy: 0.0001)
    }
    @MainActor func testTrendKeepsItsHeightWhenSpeedDataArrives() {
        let query = TurnQuery(from: nil, to: nil)
        func height(_ rows: [AgentTurn]) -> CGFloat {
            let data = TurnPresentation(report: .init(revision: 1, models: [], turns: rows), query: query)
            XCTAssertEqual(data.speedTimeline?.buckets.isEmpty, rows.isEmpty)
            let chart = TurnSpeedChart(data: data, range: .init(from: nil, to: nil), animateRangeChanges: false,
                                       selected: nil, selectedBucketStart: nil, hasChartSelection: false,
                                       onSelect: { _, _ in }, onClearSelection: {})
            chart.frame.size.width = 540
            return chart.intrinsicContentSize.height
        }
        let loaded = height([turn("timed", start: 1000, duration: 3000, tokens: 60)])
        XCTAssertGreaterThan(loaded, 0)
        XCTAssertEqual(height([]), loaded)
    }
    func testChartKeepsOnlyObservedTurnsAndSortIsIndependent() {
        let rows = [turn("late", start: 100_000_000, duration: 3000, tokens: 100),
                    turn("early", start: 1000, duration: 1000, tokens: 40),
                    turn("middle", start: 1001, duration: 2000, tokens: 80)]
        let data = TurnPresentation(report: TurnReport(revision: 2, models: [], turns: rows))
        XCTAssertEqual(data.points.map(\.id), ["early", "middle", "late"])
        XCTAssertEqual(data.sorted(by: .newest).map(\.id), ["late", "middle", "early"])
        XCTAssertEqual(data.sorted(by: .oldest).map(\.id), ["early", "middle", "late"])
        XCTAssertEqual(data.sorted(by: .duration).map(\.id), ["late", "middle", "early"])
        XCTAssertEqual(data.nearest(to: Date(timeIntervalSince1970: 100_001))?.id, "late")
        XCTAssertEqual(data.points.count, 3)
    }
    func testListSearchIncludesProjectTitleAndTurnIDWithinTheSelectedBucket() throws {
        let day = try XCTUnwrap(Localization.date("2026-11-18"))
        let midnight = Int64(day.timeIntervalSince1970 * 1000)
        let rows: [AgentTurn] = (0..<12).map { index in
            let start = midnight + Int64(index) * 3_600_000
            return AgentTurn(id: "row-\(index)", sessionId: index == 0 ? "named" : "other", turnId: "turn-\(index)",
                      project: index == 0 ? "Tokenory" : "Other", model: "m", effort: nil,
                      startMs: start, endMs: start + 1_000,
                      durationMs: 1000, ttftMs: nil, generatedTokens: 100, reasoningTokens: nil,
                      requests: 1, toolCalls: 0, toolWaitMs: nil)
        }
        let report = TurnReport(revision: 1, models: [], turns: rows, conversationTitles: [
            "codex": ["named": "Review sync"], "antigravity": ["other": "Review sync"]
        ])
        let data = TurnPresentation(report: report, query: TurnQuery(from: "2026-11-18", to: "2026-11-18"))
        XCTAssertEqual(data.displayName(for: rows[0]), "Review sync")
        XCTAssertEqual(data.displayName(for: rows[1]), L("turns.untitled"))
        XCTAssertEqual(data.sorted(by: .newest, search: " review SYNC ").map(\.id), ["row-0"])
        XCTAssertEqual(data.sorted(by: .newest, search: "TOKENORY").map(\.id), ["row-0"])
        XCTAssertEqual(data.sorted(by: .newest, search: "turn-11").map(\.id), ["row-11"])
        let bucket = try XCTUnwrap(data.speedTimeline?.buckets.last)
        XCTAssertTrue(data.sorted(by: .newest, in: bucket, search: "sync").isEmpty)
        XCTAssertEqual(data.sorted(by: .newest, in: bucket, search: "").map(\.id), ["row-11"])
    }
    @MainActor
    func testListOrderingRefreshesWhenInputsChangeWithinOneLedgerRevision() async throws {
        let day = try XCTUnwrap(Localization.date("2026-11-18"))
        let start = Int64(day.timeIntervalSince1970 * 1000)
        let first = turn("first", start: start, duration: 1000, tokens: 10)
        let second = turn("second", start: start + 3_600_000, duration: 2000, tokens: 20)
        let query = TurnQuery(from: "2026-11-18", to: "2026-11-18")
        let data = TurnPresentation(report: .init(revision: 5, models: [], turns: [first, second]), query: query)
        let cache = TurnListOrdering()
        func ids(_ data: TurnPresentation, _ order: TurnSort, bucket: Date? = nil, search: String = "") async -> [String] {
            let selection = TurnListOrdering.Selection(data: data, order: order, bucketStart: bucket, search: search)
            await cache.prepare(selection)
            return cache.rows(for: selection)?.map(\.id) ?? []
        }

        let newest = await ids(data, .newest)
        XCTAssertEqual(newest, ["second", "first"])
        let oldest = await ids(data, .oldest)
        XCTAssertEqual(oldest, ["first", "second"])
        let inBucket = await ids(data, .oldest, bucket: day)
        XCTAssertEqual(inBucket, ["first"])
        let matching = await ids(data, .oldest, search: "second")
        XCTAssertEqual(matching, ["second"])
        let replacement = TurnPresentation(report: .init(revision: 5, models: [], turns: [first]), query: query)
        let afterReplacement = await ids(replacement, .oldest, search: "second")
        XCTAssertTrue(afterReplacement.isEmpty)
    }

    @MainActor
    func testChronologicalPagesAreImmediateAndCancelledSearchCannotReplaceTheList() async {
        let turns = (0..<15).map { turn(String($0), start: Int64($0 + 1), duration: 1000, tokens: 20) }
        let data = TurnPresentation(report: .init(revision: 1, models: [], turns: turns))
        let ordering = TurnListOrdering()
        let newest = TurnListOrdering.Selection(data: data, order: .newest, bucketStart: nil, search: "")
        let secondPage = ordering.rows(for: newest)?.dropFirst(6).prefix(6)
        XCTAssertEqual(secondPage?.map(\.id), ["8", "7", "6", "5", "4", "3"])

        let first = TurnListOrdering.Selection(data: data, order: .oldest, bucketStart: nil, search: "12")
        let cancelled = TurnListOrdering.Selection(data: data, order: .oldest, bucketStart: nil, search: "14")
        await ordering.prepare(first)
        let task = Task { await ordering.prepare(cancelled) }
        task.cancel()
        await task.value
        XCTAssertNil(ordering.rows(for: cancelled))
        XCTAssertEqual(ordering.rows(for: first)?.map(\.id), ["12"])
    }

    func testEmptyAndZeroGenerationDoNotInventValues() {
        let empty = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: []))
        XCTAssertNil(empty.averageSpeed); XCTAssertNil(empty.averageTTFTSeconds); XCTAssertNil(empty.averageReasoning)
        let data = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: [
            turn("zero", start: 1, duration: 1000, tokens: 0, reasoning: 0, ttft: nil)]))
        XCTAssertEqual(data.averageSpeed, 0); XCTAssertEqual(data.averageReasoning, 0)
        XCTAssertNil(data.reasoningShare)
    }

    func testHourlySpeedGroupsKeepSparsePointsAndEmptyHours() throws {
        let start = try XCTUnwrap(Localization.date("2026-11-18"))
        let midnight = Int64(start.timeIntervalSince1970 * 1000)
        let rows = [
            turn("late", start: midnight + 7_200_000, duration: 1000, tokens: 9, reasoning: nil, ttft: nil),
            turn("first", start: midnight, duration: 1000, tokens: 0, reasoning: nil, ttft: nil),
            turn("last", start: midnight + 3_599_999, duration: 1000, tokens: 10, reasoning: nil, ttft: nil)
        ]
        let data = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: rows),
                                    query: TurnQuery(from: "2026-11-18", to: "2026-11-18"))
        let timeline = try XCTUnwrap(data.speedTimeline)
        XCTAssertEqual(timeline.granularity, .hour)
        XCTAssertEqual(timeline.domain, start...start.addingTimeInterval(86_400))
        XCTAssertEqual(timeline.buckets.map(\.start), [start, start.addingTimeInterval(7200)])
        XCTAssertNil(timeline.bucket(at: start.addingTimeInterval(3600)))
        let first = try XCTUnwrap(timeline.bucket(at: start))
        XCTAssertNil(first.distribution)
        XCTAssertEqual(first.visiblePoints.map(\.id), ["first", "last"])
        XCTAssertEqual(first.visiblePoints.map(\.speed), [0, 10])
        XCTAssertTrue(timeline.points(in: start..<(start + 1)).isEmpty)
        XCTAssertEqual(timeline.points(in: first.center..<(first.center + 1)).map(\.id), ["first", "last"])
        XCTAssertEqual(timeline.plotTime(for: first.visiblePoints[1]), first.center)
        XCTAssertEqual(timeline.axisTicks.first?.labelDate, start)
        XCTAssertEqual(timeline.axisTicks.first?.position, first.center)
    }

    func testHourlyDistributionKeepsOutliersAndSelectsAnObservedTurnForTheMedian() throws {
        let day = try XCTUnwrap(Localization.date("2026-11-18"))
        let midnight = Int64(day.timeIntervalSince1970 * 1000)
        let rows = [0, 20, 22, 24, 25, 26, 28, 100].enumerated().map { index, speed in
            turn(String(index), start: midnight + Int64(index) * 500_000, duration: 1000, tokens: Int64(speed),
                 reasoning: nil, ttft: nil)
        }
        let data = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: rows.reversed()),
                                    query: TurnQuery(from: "2026-11-18", to: "2026-11-18"))
        let timeline = try XCTUnwrap(data.speedTimeline)
        let center = day.addingTimeInterval(1800)
        let hour = try XCTUnwrap(timeline.bucket(at: center))
        let stats = try XCTUnwrap(hour.distribution)
        XCTAssertEqual(stats.middle, 21.5...26.5)
        XCTAssertEqual(stats.median, 24.5)
        XCTAssertEqual(stats.whiskers, 20...28)
        XCTAssertEqual(hour.visiblePoints.map(\.speed), [0, 100])
        XCTAssertEqual(hour.visiblePoints.map(\.startMs), [midnight, midnight + 3_500_000])
        XCTAssertEqual(timeline.points(in: center..<(center + 1)).map(\.id), ["0", "7"])
        XCTAssertTrue(timeline.points(in: day..<(day + 1)).isEmpty)
        XCTAssertEqual(timeline.plotTime(for: stats.representative), center)
        XCTAssertEqual(stats.representative.id, "3")
    }

    func testSevenSelectedDaysUseDailyBucketsEvenWhenOnlyTwoDaysHaveData() throws {
        let saturday = try XCTUnwrap(Localization.date("2026-11-14"))
        let monday = try XCTUnwrap(Localization.date("2026-11-16"))
        let tuesday = try XCTUnwrap(Localization.date("2026-11-17"))
        let end = try XCTUnwrap(Localization.date("2026-11-21"))
        let midnight = Int64(monday.timeIntervalSince1970 * 1000)
        let rows = [turn("first", start: midnight, duration: 1000, tokens: 20),
                    turn("median", start: midnight + 10_800_000, duration: 1000, tokens: 30),
                    turn("last", start: midnight + 86_399_999, duration: 1000, tokens: 40),
                    turn("next-day", start: midnight + 86_400_000, duration: 1000, tokens: 60)]
        let data = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: rows),
                                    query: TurnQuery(from: "2026-11-14", to: "2026-11-20"))
        let timeline = try XCTUnwrap(data.speedTimeline)
        XCTAssertEqual(timeline.granularity, .day)
        XCTAssertEqual(timeline.domain, saturday...end)
        XCTAssertEqual(timeline.buckets.map(\.start), [monday, tuesday])
        XCTAssertNil(timeline.bucket(at: saturday))
        let bucket = try XCTUnwrap(timeline.bucket(at: monday))
        XCTAssertEqual(bucket.end, tuesday)
        XCTAssertEqual(bucket.turns.map(\.id), ["first", "median", "last"])
        XCTAssertEqual(data.sorted(by: .newest, in: bucket).map(\.id), ["last", "median", "first"])
        XCTAssertEqual(bucket.distribution?.representative.id, "median")
        XCTAssertEqual(timeline.axisTicks.count, 7)
        for bucket in timeline.buckets {
            let tick = try XCTUnwrap(timeline.axisTicks.first { $0.labelDate == bucket.start })
            XCTAssertEqual(tick.position, bucket.center)
            XCTAssertTrue(bucket.turns.allSatisfy { timeline.plotTime(for: $0) == tick.position })
        }
        XCTAssertEqual(timeline.bucket(at: tuesday)?.visiblePoints.map(\.id), ["next-day"])
        XCTAssertEqual(timeline.points(in: monday..<end).map(\.id), ["next-day"])
    }

    func testLongAndUnboundedRangesUseLocalMondayWeeks() throws {
        let firstMonday = try XCTUnwrap(Localization.date("2026-11-09"))
        let sunday = try XCTUnwrap(Localization.date("2026-11-15"))
        let monday = try XCTUnwrap(Localization.date("2026-11-16"))
        let lastMonday = try XCTUnwrap(Localization.date("2026-12-07"))
        let lastDay = try XCTUnwrap(Localization.date("2026-12-12"))
        let lastEnd = try XCTUnwrap(Localization.date("2026-12-13"))
        let rows = [turn("sunday", start: Int64(monday.timeIntervalSince1970 * 1000) - 1, duration: 1000, tokens: 20),
                    turn("monday", start: Int64(monday.timeIntervalSince1970 * 1000), duration: 1000, tokens: 30),
                    turn("last", start: Int64(lastDay.timeIntervalSince1970 * 1000), duration: 1000, tokens: 40)]
        let report = TurnReport(revision: 1, models: [], turns: rows)
        let month = try XCTUnwrap(TurnPresentation(report: report, query: TurnQuery(from: "2026-11-15", to: "2026-12-14")).speedTimeline)
        let custom = try XCTUnwrap(TurnPresentation(report: report, query: TurnQuery(from: "2026-11-15", to: "2026-12-12")).speedTimeline)
        let all = try XCTUnwrap(TurnPresentation(report: report, query: TurnQuery(from: nil, to: nil)).speedTimeline)
        let eightDays = try XCTUnwrap(TurnPresentation(report: report, query: TurnQuery(from: "2026-11-15", to: "2026-11-22")).speedTimeline)
        XCTAssertEqual([month.granularity, custom.granularity, all.granularity, eightDays.granularity], [.week, .week, .week, .week])
        XCTAssertEqual(custom.domain, sunday...lastEnd)
        XCTAssertEqual(custom.buckets.map(\.start), [sunday, monday, lastMonday])
        XCTAssertEqual(custom.bucket(at: sunday)?.end, monday)
        XCTAssertEqual(custom.bucket(at: monday)?.turns.map(\.id), ["monday"])
        XCTAssertEqual(custom.bucket(at: lastDay)?.end, lastEnd)
        XCTAssertNil(custom.bucket(at: lastEnd))
        XCTAssertEqual(all.buckets.map(\.start), [firstMonday, monday, lastMonday])
        for bucket in custom.buckets {
            let tick = try XCTUnwrap(custom.axisTicks.first { $0.labelDate == bucket.start })
            XCTAssertEqual(tick.position, bucket.center)
            XCTAssertTrue(bucket.turns.allSatisfy { custom.plotTime(for: $0) == tick.position })
        }
    }
    func testMixedAgentsPreserveEstimateAndUnknownMetrics() throws {
        let estimated = AgentTurn(id: "claude-1", sessionId: "s", turnId: "t", project: "p", model: "m",
                                  effort: nil, startMs: 1000, endMs: 11000, durationMs: 10000,
                                  ttftMs: nil, generatedTokens: 100, reasoningTokens: nil,
                                  requests: 1, toolCalls: 0, toolWaitMs: nil, client: "claude", durationEstimated: true)
        let decoded = try JSONDecoder().decode(AgentTurn.self, from: JSONEncoder().encode(estimated))
        XCTAssertEqual(decoded.client, "claude")
        XCTAssertTrue(decoded.durationEstimated)
        let data = TurnPresentation(report: TurnReport(revision: 1, models: ["m"], turns: [decoded]))
        XCTAssertTrue(data.containsEstimates)
        XCTAssertEqual(data.averageSpeed, 10)
        XCTAssertNil(data.averageTTFTSeconds)
        XCTAssertNil(data.averageReasoning)
        XCTAssertEqual(data.ttftCoverage, 0)
    }

    func testDecodingRejectsInvalidTimingAndTokenContracts() throws {
        let row = turn("valid", start: 1000, duration: 10000, tokens: 100)
        let encoded = try JSONEncoder().encode(row)
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for (key, invalid) in [("durationMs", 0), ("reasoningTokens", 101), ("ttftMs", -1), ("toolWaitMs", 10001)] {
            var changed = value; changed[key] = invalid
            XCTAssertThrowsError(try JSONDecoder().decode(AgentTurn.self, from: JSONSerialization.data(withJSONObject: changed)), key)
        }
        value["ttftMs"] = NSNull(); value["reasoningTokens"] = NSNull(); value["requests"] = NSNull(); value["toolCalls"] = NSNull()
        let decoded = try JSONDecoder().decode(AgentTurn.self, from: JSONSerialization.data(withJSONObject: value))
        XCTAssertNil(decoded.ttftMs); XCTAssertNil(decoded.reasoningTokens); XCTAssertNil(decoded.requests); XCTAssertNil(decoded.toolCalls)
    }

    func testFastModeRequiresExplicitWireEvidence() throws {
        let original = turn("turn", start: 1000, duration: 10000, tokens: 100)
        let encoded = try JSONEncoder().encode(original)
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(AgentTurn.self, from: encoded).inferenceSpeed)
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        for (speed, source, expected) in [
            ("fast", "selected", true), ("fast", "reported", true), ("fast", "inferred", false),
            ("standard", "reported", false), ("ultrafast", "selected", false)
        ] {
            value["inferenceSpeed"] = ["speed": speed, "source": source]
            let decoded = try decoder.decode(AgentTurn.self, from: JSONSerialization.data(withJSONObject: value))
            XCTAssertEqual(decoded.inferenceSpeed?.isFast, expected)
        }
    }
}
