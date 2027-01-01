// [INPUT]: Isolated snapshots covering Fast, high-volume device comparisons, models and unallocated hourly usage.
// [OUTPUT]: Check chart scales, token mix, device captions and stable ranking and history selectors in both languages and appearances.
// [POS]: No worker, account or persistent language changes. Optional PNGs require an existing local review directory.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class OverviewDesignTests: XCTestCase {
    private let filter = UsageFilter(from: "2026-12-07", to: "2026-12-13")

    static func snapshot(firstModel: String = "gpt-5.4", costScale: Double = 1) -> DeviceUsageSnapshot {
        let models = [("codex", "openai", firstModel, 42), ("codex", "openai", "gpt-5.3-codex", 15),
                      ("claude", "anthropic", "claude-opus-4-6", 23), ("claude", "anthropic", "claude-sonnet-4-6", 5),
                      ("gemini", "google", "gemini-3-pro-preview", 11), ("copilot", "openai", "gpt-5.2", 4)]
        var buckets: [DeviceUsageSnapshot.Bucket] = []
        for (day, volume) in [66, 105, 76, 57, 89, 28, 49].enumerated() {
            for (index, item) in models.enumerated() {
                let (tool, provider, model, weight) = item
                let base = Int64(volume * weight * 10)
                let cost = Double(base) * Double((index + day) % 4 + 1) * 0.00009 * costScale
                let mix = TokenBreakdown(input: 23 * base, output: 12 * base, cacheRead: 59 * base,
                                         cacheWrite: 4 * base, reasoning: 2 * base)
                let total = UsageSummary(tokens: 100 * base, tokenBreakdown: mix, knownEstimatedCostUsd: cost,
                                         unpricedTokens: 0, costStatus: "complete", recordCount: 30, activeDays: 1,
                                         partialDays: 0, requests: 30, fastTokens: index == 0 ? 8 * base : 0,
                                         fastEstimatedCostUsd: index == 0 ? cost * 0.2 : 0)
                buckets.append(.init(date: String(format: "2026-12-%02d", day + 7), hour: index == 5 ? nil : 8 + index * 2, client: tool,
                                     provider: provider, model: model, source: "local", isSubagent: false, summary: total))
            }
        }
        return DeviceUsageSnapshot(schemaVersion: 1, revision: 24, timezone: DeviceUsageSnapshot.reportingTimezone,
                                   buckets: buckets, subagentStarts: [], completeRequestCountsOnly: true)
    }

    func testOverviewInLocalizedWindows() async throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let report = DeviceUsageSnapshot.overview(devices: ["local": Self.snapshot()], filter: filter)
        store.report = report
        store.reportFilter = filter
        let frame = NSRect(x: 0, y: 0, width: 830, height: 820)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            window.close()
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        for language in ["zh-Hans", "en"] {
            var volatile = saved
            volatile["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(volatile, forName: domain)
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for narrow in [false, true] {
                    let size = NSSize(width: narrow ? 560 : 830, height: narrow ? 760 : 820)
                    let root = OVBox(frame: .init(origin: .zero, size: size))
                    root.surface = WorkspaceStyle.detailTint
                    root.corner = 0
                    let view = OverviewView(store: store, openDatePicker: {})
                    root.place(view, 0, 0, size.width, size.height)
                    window.setContentSize(size)
                    window.contentView = root
                    window.orderBack(nil)
                    view.update(report: report, scope: .local, isActive: true)
                    root.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    let scroll = try XCTUnwrap(view.subviews.first { $0 is NSScrollView } as? NSScrollView)
                    let sections = try XCTUnwrap(scroll.documentView?.subviews)
                    let summary = try XCTUnwrap(sections.first { $0 is OverviewSummaryCard } as? OverviewSummaryCard)
                    let ranking = try XCTUnwrap(sections.first { $0 is OVRankings } as? OVRankings)
                    try checkSummary(summary, report: report)
                    XCTAssertEqual(summary.frame.minX, ranking.frame.minX)
                    XCTAssertEqual(summary.frame.maxX, ranking.frame.maxX)
                    XCTAssertEqual(summary.frame.maxX + summary.frame.minX, scroll.contentSize.width, accuracy: 1)
                    XCTAssertLessThan(summary.frame.maxY, ranking.frame.minY)
                    // Capture the two sections supported by this isolated fixture.
                    // The complete insights grid has its own historical data below.
                    if !narrow {
                        window.setContentSize(NSSize(width: size.width, height: min(size.height, ranking.frame.maxY + 16)))
                    }
                    try await capture(root, name: ["overview", language, dark ? "dark" : "light", narrow ? "min" : "wide"].joined(separator: "-"))
                    if !narrow {
                        try checkRankingAlignment(ranking)
                        try await capture(ranking, name: "rankings-\(language)-\(dark ? "dark" : "light")-tokens")
                    }
                    let metric = try XCTUnwrap(ranking.subviews.flatMap(\.subviews).compactMap { $0 as? WorkspaceSegments }.first)
                    let original = metric.convert(metric.bounds, to: ranking)
                    XCTAssertEqual(original.maxX, ranking.bounds.width - WorkspaceLayout.card, accuracy: 0.5)
                    XCTAssertEqual(original.height, WorkspaceLayout.controlHeight, accuracy: 0.5)
                    metric.selectedSegment = 1
                    XCTAssertTrue(metric.sendAction(metric.action, to: metric.target))
                    XCTAssertEqual(view.restoration()?.metric, .cost)
                    XCTAssertTrue(metric.isDescendant(of: ranking))
                    XCTAssertEqual(metric.convert(metric.bounds, to: ranking), original)
                    if !narrow {
                        try await capture(ranking, name: "rankings-\(language)-\(dark ? "dark" : "light")-cost")
                    }
                    view.update(report: report, scope: .local, isActive: false)
                }
            }
            try checkDeviceCaptions(store: store)
            try await checkLargeReadings(window, store: store, language: language)
            window.appearance = NSAppearance(named: .darkAqua)
            try await checkHourly(window, store: store, language: language)
            try await checkInsights(window, report: report, language: language)
        }
    }

    private func checkSummary(_ summary: OverviewSummaryCard, report: UsageReport) throws {
        let chart = try XCTUnwrap(summary.chart)
        XCTAssertEqual(summary.subviews.compactMap { $0 as? DashboardRollingValue }.count, 2)
        XCTAssertFalse(summary.subviews.compactMap { $0 as? NSTextField }
            .contains { [L("overview.models"), L("overview.active_days")].contains($0.stringValue) })
        XCTAssertEqual(chart.axisLabels.count, 17, "Expected five tick pairs and all seven dates")
        for label in chart.axisLabels {
            XCTAssertGreaterThanOrEqual(label.rect.width, ceil(label.text.size().width), label.text.string)
        }
        let plot = try XCTUnwrap(chart.subviews.first { $0 is DashboardChartMarks.PlotView })
        let strokes = try XCTUnwrap(plot.layer?.sublayers?.flatMap { $0.sublayers?.compactMap { $0 as? CAShapeLayer } ?? [] })
        XCTAssertEqual(strokes.count, 2)
        let edge = try XCTUnwrap(strokes.first)
        let line = try XCTUnwrap(strokes.last)
        XCTAssertGreaterThan(edge.lineWidth, line.lineWidth)
        XCTAssertEqual(edge.path, line.path)
        XCTAssertNotEqual(edge.strokeColor, line.strokeColor)
        let mix = try XCTUnwrap(summary.subviews.first { $0.accessibilityIdentifier() == "overview-token-mix" })
        XCTAssertEqual(mix.frame.minY - chart.frame.maxY, 16)
        XCTAssertEqual(summary.frame.height - mix.frame.maxY, 16)
        let parts = try XCTUnwrap(mix.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(parts.count, 5)
        let cached = try XCTUnwrap(parts[2].accessibilityLabel())
        XCTAssertTrue(cached.contains(L("token.cache_read")))
        XCTAssertTrue(cached.contains(report.summary.tokenBreakdown.cacheRead.formatted(.number.locale(Localization.locale))))
        for figure in (summary.subviews + mix.subviews).compactMap({ $0 as? DashboardRollingValue }) {
            XCTAssertGreaterThanOrEqual(figure.bounds.width + 1, figure.intrinsicContentSize.width)
        }
        let track = try XCTUnwrap(mix as? OVTrackingView)
        track.leave()
        let normal = try firstSegmentColor(track)
        // The cache section covers 35–94% of the bar but owns the middle label column.
        track.track(.init(x: track.bounds.width * 0.82, y: 3))
        let fromBar = try firstSegmentColor(track)
        track.track(.init(x: track.bounds.width * 0.5, y: 24))
        XCTAssertEqual(try firstSegmentColor(track), fromBar)
        XCTAssertNotEqual(fromBar, normal)
        track.leave()
        XCTAssertEqual(try firstSegmentColor(track), normal)
    }

    private func firstSegmentColor(_ mix: NSView) throws -> NSColor {
        mix.displayIfNeeded()
        let bitmap = try XCTUnwrap(mix.bitmapImageRepForCachingDisplay(in: mix.bounds))
        mix.cacheDisplay(in: mix.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 10, y: bitmap.pixelsHigh / 16)?.usingColorSpace(.sRGB))
    }

    func testHistoryKeepsBothSelectorsAndMenuClearOfTheTotal() async throws {
        let sample = DeviceUsageSnapshot.activity(devices: ["local": Self.snapshot()], filter: filter,
                                                  from: "2026-11-01", to: "2026-12-13")
        let large = DeviceUsageSnapshot.activity(devices: ["local": Self.snapshot(costScale: 1_000_000)], filter: filter,
                                                 from: "2026-11-01", to: "2026-12-13")
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let original = defaults.volatileDomain(forName: domain)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 812, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(original, forName: domain)
        }
        for language in ["en", "zh-Hans"] {
            var localized = original
            localized["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(localized, forName: domain)
            let threshold: CGFloat = language == "en" ? 636 : 544
            for width: CGFloat in [444, 510, threshold, 812] {
                let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
                let report = width == threshold ? large : sample
                store.activity = report
                let state = OVHistoryState()
                let chart = UsageHistoryChart(width: width, report: report, store: store, scope: .local, state: state)
                let root = OVBox(frame: window.contentView!.bounds)
                root.surface = WorkspaceStyle.canvas
                window.contentView = root
                window.setContentSize(.init(width: width, height: 520))
                window.appearance = NSAppearance(named: width == 812 ? .darkAqua : .aqua)
                root.addSubview(chart)
                window.orderBack(nil)
                chart.loadIfNeeded()
                root.layoutSubtreeIfNeeded()
                let panel = try XCTUnwrap(chart.subviews.compactMap { $0 as? OVCardSurface }.first)
                let switches = panel.subviews.compactMap { $0 as? WorkspaceSegments }
                let metric = try XCTUnwrap(switches.first { $0.accessibilityLabel() == L("history.metric") })
                let display = try XCTUnwrap(switches.first { $0.accessibilityLabel() == L("history.display") })
                let tool = try XCTUnwrap(panel.subviews.compactMap { $0 as? WorkspaceDropdown<String> }.first)
                let filters: [NSControl] = [metric, display, tool]
                let frames = filters.map(\.frame)
                XCTAssertEqual(display.frame.midY, tool.frame.midY)
                XCTAssertEqual(tool.frame.minX - display.frame.maxX, WorkspaceLayout.related)
                if width == 812 { XCTAssertEqual(metric.frame.midY, tool.frame.midY) }
                if width == 444 || width == threshold { XCTAssertLessThan(metric.frame.maxY, display.frame.minY) }
                for option in [metric, display, metric, display] {
                    option.selectedSegment = 1 - option.selectedSegment
                    XCTAssertTrue(option.sendAction(option.action, to: option.target))
                    panel.layoutSubtreeIfNeeded()
                    XCTAssertEqual(filters.map(\.frame), frames)
                    for control in filters {
                        XCTAssertTrue(control.superview === panel)
                        XCTAssertTrue(panel.bounds.contains(control.frame))
                        let point = NSPoint(x: control.frame.midX, y: control.frame.midY)
                        XCTAssertTrue(panel.hitTest(panel.convert(point, to: chart)) === control)
                        for field in panel.subviews.compactMap({ $0 as? NSTextField }) {
                            XCTAssertFalse(field.frame.intersects(control.frame))
                            XCTAssertGreaterThanOrEqual(field.frame.width + 1, field.intrinsicContentSize.width)
                        }
                    }
                }
                XCTAssertEqual(state.metric, .tokens)
                XCTAssertTrue(state.average)
                let inset = WorkspaceLayout.section
                chart.frame.origin = NSPoint(x: inset, y: inset)
                window.setContentSize(.init(width: width + 2 * inset, height: chart.frame.height + 2 * inset))
                try await capture(root, name: "history-\(language)-\(Int(width))")
            }
        }
    }

    func testSharesDoNotRoundAwaySmallUsage() {
        XCTAssertEqual(OVRankings.shareText(nil), "—")
        XCTAssertEqual(OVRankings.shareText(0), "0%")
        XCTAssertEqual(OVRankings.shareText(0.0001), "<1%")
        XCTAssertEqual(OVRankings.shareText(0.0099), "<1%")
        XCTAssertEqual(OVRankings.shareText(0.01), "1%")
        XCTAssertEqual(OVRankings.shareText(0.571), "57%")
        XCTAssertEqual(OVRankings.shareText(0.9999), ">99%")
        XCTAssertEqual(OVRankings.shareText(1), "100%")
    }

    private func checkRankingAlignment(_ ranking: OVRankings) throws {
        let rows = try XCTUnwrap(ranking.subviews.last as? OVCardSurface)
        let names = rows.subviews.compactMap { $0 as? NSTextField }
        let bars = rows.subviews.compactMap { $0 as? OverviewShareBar }
        XCTAssertFalse(bars.isEmpty)
        XCTAssertTrue(bars.allSatisfy { !$0.showsTrack })
        XCTAssertFalse(names.contains { $0.stringValue == L("overview.tools_models") })
        for (tool, model) in [("codex", "gpt-5.4"), ("claude", "claude-opus-4-6"), ("gemini", "gpt-5.3-codex")] {
            let left = try XCTUnwrap(names.first { $0.stringValue == clientName(tool) })
            let right = try XCTUnwrap(names.first { $0.stringValue == model })
            XCTAssertEqual(left.frame.minY, right.frame.minY, accuracy: 1)
        }
    }

    private func checkInsights(_ window: NSWindow, report: UsageReport, language: String) async throws {
        let context = DeviceUsageSnapshot.insightContext(devices: ["local": Self.snapshot()], filter: filter)
        let insights = DesktopUsageInsights(report: report, filter: filter, calendar: Localization.reportingCalendar,
                                            history: context.history, hourlyTokens: context.hourlyTokens)
        XCTAssertEqual(insights.activeDays, report.summary.activeDays)
        XCTAssertEqual(insights.activeModelCount, report.overviewModelCount)
        for wide in [true, false] {
            let width: CGFloat = wide ? 786 : 516
            let grid = DesktopInsightsView(wide: wide, insights: .loaded(insights), work: nil, deviceName: nil, width: width)
            let root = OVBox(frame: .init(x: 0, y: 0, width: width + 44, height: grid.frame.height + 30))
            root.surface = WorkspaceStyle.detailTint
            root.corner = 0
            root.place(grid, 22, 12, width, grid.frame.height)
            window.appearance = NSAppearance(named: wide ? .aqua : .darkAqua)
            window.setContentSize(root.frame.size)
            window.contentView = root
            window.orderBack(nil)
            let cards = grid.subviews.compactMap { $0 as? OVInsightTile }
            XCTAssertEqual(cards.count, 10)
            let rows = Dictionary(grouping: cards, by: { $0.frame.minY }).sorted { $0.key < $1.key }.map(\.value)
            XCTAssertEqual(rows.map(\.count), wide ? [3, 3, 2, 2] : [2, 2, 2, 2, 2])
            for row in rows {
                XCTAssertEqual(try XCTUnwrap(row.last).frame.maxX, width, accuracy: 0.5)
                for (left, right) in zip(row, row.dropFirst()) {
                    XCTAssertEqual(right.frame.minX - left.frame.maxX, OverviewSpacing.insightGridGap, accuracy: 0.5)
                }
            }
            for card in cards {
                XCTAssertLessThanOrEqual(card.frame.maxX, width + 0.5)
                XCTAssertTrue(cards.allSatisfy { $0 === card || !card.frame.intersects($0.frame) })
            }
            try await capture(root, name: "overview-" + language + (wide ? "-insights-wide" : "-insights-min"))
        }
    }

    private func checkDeviceCaptions(store: UsageStore) throws {
        let device = Self.snapshot()
        let other = Self.snapshot(firstModel: "gpt-5.1")
        for selection in [filter, UsageFilter(from: "2026-12-11", to: "2026-12-11")] {
            let local = DeviceUsageSnapshot.overview(devices: ["local": device], filter: selection)
            let remote = DeviceUsageSnapshot.overview(devices: ["other": other], filter: selection)
            let all = DeviceUsageSnapshot.overview(devices: ["local": device, "other": other], filter: selection)
            let shared = DeviceUsageSnapshot.overview(devices: ["local": device, "other": device], filter: selection)
            for width: CGFloat in [560, 659, 660, 830] {
                let card = OverviewSummaryCard(overview: all, localAtSync: local, remoteReports: ["other": remote], scope: .all,
                                               timeZone: Localization.reportingCalendar.timeZone, reportFilter: selection,
                                               range: nil, availableWidth: width, openDatePicker: {}, store: store)
                let empty = DeviceUsageSnapshot.overview(devices: [:], filter: selection)
                let quiet = OverviewSummaryCard(overview: local, localAtSync: local, remoteReports: ["other": empty], scope: .all,
                                                timeZone: Localization.reportingCalendar.timeZone, reportFilter: selection,
                                                range: nil, availableWidth: width, openDatePicker: {}, store: store)
                XCTAssertFalse(quiet.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == L("cloud.overview.local") })
                let inspectors = quiet.subviews.compactMap { $0 as? OVTrackingView }
                    .filter { $0.content?() is OverviewDeviceReadout }
                XCTAssertEqual(inspectors.count, 2)
                XCTAssertEqual(quiet.frame.height, card.frame.height)
                let sameModels = OverviewSummaryCard(overview: shared, localAtSync: local, remoteReports: ["other": local], scope: .all,
                                                     timeZone: Localization.reportingCalendar.timeZone, reportFilter: selection,
                                                     range: nil, availableWidth: width, openDatePicker: {}, store: store)
                XCTAssertEqual(sameModels.subviews.compactMap { $0 as? NSTextField }
                    .filter { $0.stringValue == L("cloud.overview.local") }.count, 2)
                XCTAssertEqual(sameModels.frame.height, card.frame.height)
                let fields = card.subviews.compactMap { $0 as? NSTextField }
                let captions = fields.filter { $0.stringValue == L("cloud.overview.local") }
                XCTAssertEqual(captions.count, 2)
                XCTAssertTrue(fields.contains { $0.stringValue == compactTokens(local.summary.tokens) })
                XCTAssertTrue(fields.contains { $0.stringValue == usd(local.summary.knownEstimatedCostUsd) })
                let tokens = try XCTUnwrap(card.subviews.compactMap { $0 as? DashboardRollingValue }
                    .first { $0.accessibilityLabel() == L("usage.tokens") })
                let hover = try XCTUnwrap(card.subviews.compactMap { $0 as? OVTrackingView }
                    .first { $0.frame == tokens.frame }?.content?() as? OverviewDeviceReadout)
                XCTAssertNotEqual(all.overviewModelCount, local.overviewModelCount)
                XCTAssertEqual(hover.rows.first { $0.id == "local" }?.models, local.overviewModelCount)
                XCTAssertEqual(hover.rows.first { $0.id == "total" }?.models, all.overviewModelCount)
            }
        }
    }

    // Reproduce the scale of a busy account using synthetic buckets only. One peer contributes
    // two cents with no visible change in rounded tokens. The other changes both totals.
    private func largeSnapshot(singleDay: Bool, peer: (tokens: Int64, cost: Double)? = nil) -> DeviceUsageSnapshot {
        let data: [(tokens: Int64, fast: Int64, cost: Double)] = peer.map { [(tokens: $0.tokens, fast: Int64(0), cost: $0.cost)] } ?? [
            (768_000_000, 23_000_000, 440.23), (1_030_000_000, 48_000_000, 590.11),
            (750_000_000, 21_000_000, 380.17), (700_000_000, 41_000_000, 410.21),
            (1_320_000_000, 55_000_000, 750.12), (842_000_000, 23_000_000, 439.43),
            (746_000_000, 18_000_000, 394.34)
        ]
        let buckets: [DeviceUsageSnapshot.Bucket] = data.enumerated().map { index, row in
            let n = row.tokens / 100
            let mix = TokenBreakdown(input: 20 * n, output: 10 * n, cacheRead: 66 * n, cacheWrite: 3 * n, reasoning: n)
            let summary = UsageSummary(tokens: row.tokens, tokenBreakdown: mix, knownEstimatedCostUsd: row.cost,
                                       unpricedTokens: 0, costStatus: "complete", recordCount: 100, activeDays: 1,
                                       partialDays: 0, requests: 100, fastTokens: row.fast)
            return .init(date: singleDay || peer != nil ? "2026-12-11" : String(format: "2026-12-%02d", index + 7),
                         hour: peer != nil ? 13 : 8 + index * 2, client: "codex", provider: "openai",
                         model: peer != nil ? "peer" : "model-\(index)", source: "local", isSubagent: false, summary: summary)
        }
        return DeviceUsageSnapshot(schemaVersion: 1, revision: 25, timezone: DeviceUsageSnapshot.reportingTimezone,
                                   buckets: buckets, subagentStarts: [], completeRequestCountsOnly: true)
    }

    private func checkLargeReadings(_ window: NSWindow, store: UsageStore, language: String) async throws {
        let zone = try XCTUnwrap(TimeZone(identifier: DeviceUsageSnapshot.reportingTimezone))
        for singleDay in [false, true] {
            let selection = singleDay ? UsageFilter(from: "2026-12-11", to: "2026-12-11") : filter
            let device = largeSnapshot(singleDay: singleDay)
            let local = DeviceUsageSnapshot.overview(devices: ["local": device], filter: selection)
            XCTAssertEqual(local.summary.tokens, 6_156_000_000)
            XCTAssertEqual(local.summary.fastTokens, 229_000_000)
            for rounded in [false, true] {
                let peer = largeSnapshot(singleDay: singleDay, peer: rounded ? (20_000, 0.02) : (1_357_000_000, 1_639.20))
                let remote = DeviceUsageSnapshot.overview(devices: ["other": peer], filter: selection)
                let all = DeviceUsageSnapshot.overview(devices: ["local": device, "other": peer], filter: selection)
                XCTAssertEqual(compactTokens(all.summary.tokens) == compactTokens(local.summary.tokens), rounded)
                if rounded { XCTAssertEqual(usd(all.summary.knownEstimatedCostUsd), "$3,404.63") }
                for width: CGFloat in [560, 890] {
                    let card = OverviewSummaryCard(overview: all, localAtSync: local, remoteReports: ["other": remote],
                                                   scope: .all, timeZone: zone, reportFilter: selection, range: nil,
                                                   availableWidth: width, openDatePicker: {}, store: store)
                    let figures = card.subviews.compactMap { $0 as? DashboardRollingValue }
                    XCTAssertEqual(figures.count, 2)
                    let token = try XCTUnwrap(figures.first)
                    let cost = try XCTUnwrap(figures.first { $0.accessibilityLabel() == L("cost.estimate") + " (USD)" })
                    XCTAssertEqual(token.frame.midY, cost.frame.midY)
                    XCTAssertEqual(token.frame.minX, card.chart?.frame.minX)
                    XCTAssertEqual(cost.frame.maxX, card.chart?.frame.maxX)
                    for figure in figures {
                        XCTAssertGreaterThanOrEqual(figure.frame.width, figure.intrinsicContentSize.width)
                        XCTAssertTrue(figures.allSatisfy { $0 === figure || !$0.frame.intersects(figure.frame) })
                    }
                    let fields = card.subviews.compactMap { $0 as? NSTextField }
                    let captions = fields.filter { $0.stringValue == L("cloud.overview.local") }
                    XCTAssertEqual(captions.count, rounded ? 1 : 2)
                    let amount = try XCTUnwrap(fields.first { $0.stringValue == "$3,404.61" })
                    XCTAssertEqual(amount.frame.maxX - 2, cost.frame.maxX, accuracy: 1)
                    let bolt = try XCTUnwrap(card.subviews.compactMap { $0 as? FastMark }.first)
                    let fast = try XCTUnwrap(fields.first { $0.stringValue == compactTokens(229_000_000) })
                    XCTAssertGreaterThanOrEqual(fast.frame.minY, token.frame.maxY)
                    XCTAssertEqual(fast.frame.midY, amount.frame.midY, accuracy: 1)
                    XCTAssertLessThan(fast.frame.maxX, try XCTUnwrap(captions.last).frame.minX)
                    if rounded {
                        XCTAssertEqual(bolt.frame.minX, token.frame.minX)
                    } else {
                        let localTokens = try XCTUnwrap(fields.first { $0.stringValue == compactTokens(local.summary.tokens) })
                        XCTAssertLessThan(localTokens.frame.maxX, bolt.frame.minX)
                        XCTAssertEqual(localTokens.frame.midY, fast.frame.midY, accuracy: 1)
                    }
                    for field in fields {
                        XCTAssertGreaterThanOrEqual(field.frame.width + 1, field.intrinsicContentSize.width, field.stringValue)
                        XCTAssertTrue(fields.allSatisfy { $0 === field || !$0.frame.intersects(field.frame) }, field.stringValue)
                    }
                    let root = OVBox(frame: NSRect(x: 0, y: 0, width: width, height: card.frame.height + 24))
                    root.surface = WorkspaceStyle.detailTint
                    root.corner = 0
                    root.place(card, 22, 12, card.frame.width, card.frame.height)
                    window.setContentSize(root.frame.size)
                    window.contentView = root
                    window.orderBack(nil)
                    for dark in [false, true] {
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        let name = ["overview", language, "large", singleDay ? "day" : "week", rounded ? "rounded" : "both",
                                    dark ? "dark" : "light", width == 560 ? "min" : "wide"].joined(separator: "-")
                        try await capture(root, name: name)
                    }
                }
            }
        }
    }

    private func checkHourly(_ window: NSWindow, store: UsageStore, language: String) async throws {
        let selection = UsageFilter(from: "2026-12-11", to: "2026-12-11")
        let device = Self.snapshot()
        let local = DeviceUsageSnapshot.overview(devices: ["local": device], filter: selection)
        let all = DeviceUsageSnapshot.overview(devices: ["local": device, "other": device], filter: selection)
        let zone = try XCTUnwrap(TimeZone(identifier: DeviceUsageSnapshot.reportingTimezone))
        let summary = OverviewSummaryCard(overview: all, localAtSync: local, remoteReports: ["other": local], scope: .all,
                                          timeZone: zone, reportFilter: selection, range: nil, availableWidth: 560,
                                          openDatePicker: {}, store: store)
        let state = OVRankingState()
        state.metric = .cost
        state.expanded.insert("tool:codex")
        let ranking = OVRankings(width: summary.frame.width, report: all, local: local, remote: ["other": local],
                                 multi: true, state: state, sideBySide: false, range: nil)
        let root = OVBox(frame: .init(x: 0, y: 0, width: 560, height: 860))
        root.surface = WorkspaceStyle.detailTint
        root.corner = 0
        root.place(summary, 22, 4, summary.frame.width, summary.frame.height)
        root.place(ranking, 22, summary.frame.maxY + OverviewSpacing.sectionGap, ranking.frame.width, ranking.frame.height)
        window.setContentSize(root.frame.size)
        window.contentView = root
        window.orderBack(nil)
        let labels = summary.subviews.compactMap { $0 as? NSTextField }
        let titles = labels.filter { [L("usage.tokens"), L("cost.estimate"), L("overview.models")].contains($0.stringValue) }
        XCTAssertEqual(titles.count, 2)
        let origins = titles.map { $0.frame.minY }
        XCTAssertEqual(try XCTUnwrap(origins.min()), try XCTUnwrap(origins.max()), accuracy: 1)
        XCTAssertFalse(labels.contains { $0.stringValue == L("overview.active_days") })
        let chart = try XCTUnwrap(summary.chart)
        XCTAssertTrue(chart.trend.hourly)
        XCTAssertGreaterThan(chart.trend.unallocatedTokens, 0)
        let readings = summary.subviews.compactMap { $0 as? DashboardRollingValue }
        XCTAssertEqual(readings.count, 2)
        XCTAssertEqual(Set(readings.map { $0.frame.midY }).count, 1)
        for field in chart.subviews.compactMap({ $0 as? NSTextField }) {
            XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, field.frame.width + 1, field.stringValue)
        }
        try await capture(root, name: "overview-" + language + "-hourly")

        // Pin a bucket and release it. The detail must never obscure the token composition.
        let mix = try XCTUnwrap(summary.subviews.first { $0.accessibilityIdentifier() == "overview-token-mix" })
        let initial = mix.frame
        let point = chart.convert(NSPoint(x: chart.bounds.midX, y: 90), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 0, clickCount: 1, pressure: 1))
        chart.mouseDown(with: click)
        XCTAssertGreaterThan(mix.frame.minY, initial.minY)
        XCTAssertEqual(mix.frame.minY - chart.frame.maxY, 16)
        XCTAssertEqual(summary.frame.height - mix.frame.maxY, 16)
        chart.mouseDown(with: click)
        XCTAssertEqual(mix.frame, initial)
    }

    private func capture(_ view: NSView, name: String) async throws {
        var build = Bundle.main.bundleURL
        for _ in 0..<5 { build.deleteLastPathComponent() }
        guard build.lastPathComponent == ".build" else { return }
        let folder = build.appending(path: "polish/windows")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try await Task.sleep(for: .milliseconds(80))
        view.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: name + ".png"))
    }
}
