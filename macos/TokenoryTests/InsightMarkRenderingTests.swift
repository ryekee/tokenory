// [INPUT]: Insight charts and revision-scoped queries hosted in a native window.
// [OUTPUT]: Verifies the insight reading position, fixed slots, chart focus and revision-scoped query behavior.
// [POS]: Protects the overview's compact insight chart against clipping and focus overlays.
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
            return grid.fittingSize.height
        }

        let oneRow = height(wide: true, usage: nil, work: .loading)
        let fourRows = height(wide: true, usage: .loading, work: .loading)
        let fiveRows = height(wide: false, usage: .loading, work: .loading)
        let rowStep = fiveRows - fourRows
        XCTAssertGreaterThan(rowStep, 180)
        XCTAssertEqual(fourRows - oneRow, 3 * rowStep, accuracy: 1)
        for wide in [true, false] {
            let expected = wide ? fourRows : fiveRows
            XCTAssertEqual(height(wide: wide, usage: .loading, work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loading), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .failed("Reload", retry: {}), work: .loading), expected, accuracy: 1)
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
            XCTAssertEqual(marks.count, days.count)
            XCTAssertEqual(marks.first?.accessibilityLabel(), Localization.day(days[0].key))
            XCTAssertEqual(marks.first?.accessibilityValue() as? String, value)
        }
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
