// [INPUT]: Daily aggregates with gaps, free and unknown costs.
// [OUTPUT]: Regression coverage for calendar layout and pointer geometry, paired history totals and rounded axis ticks.
// [POS]: Pure native presentation tests.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class UsageActivityTests: XCTestCase {
    private func summary(_ tokens: Int64, _ cost: Double?) -> UsageSummary {
        UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: cost,
                     unpricedTokens: cost == nil ? tokens : 0, costStatus: cost == nil ? "unknown" : "complete", recordCount: 1, activeDays: tokens > 0 ? 1 : 0, partialDays: 0, requests: nil)
    }
    private var report: ActivityReport {
        ActivityReport(revision: 2, from: "2026-11-01", to: "2026-11-04", daily: [
            UsageGroup(key: "2026-11-01", summary: summary(30, 3)),
            UsageGroup(key: "2026-11-03", summary: summary(60, nil))
        ], modelDays: [
            ModelDay(date: "2026-11-01", client: "codex", model: "same-model", summary: summary(30, 3)),
            ModelDay(date: "2026-11-03", client: "claude", model: "same-model", summary: summary(60, nil))
        ])
    }
    func testMonthLabelsFavorFullMonthsAtBothEdges() {
        let candidates = [
            ActivityMonthLabelLayout.Candidate(week: 0, title: "Nov", width: 16, partial: true),
            ActivityMonthLabelLayout.Candidate(week: 1, title: "Dec", width: 16, partial: false),
            ActivityMonthLabelLayout.Candidate(week: 5, title: "Jan", width: 14, partial: false),
            ActivityMonthLabelLayout.Candidate(week: 9, title: "Feb", width: 16, partial: false)
        ]
        let labels = ActivityMonthLabelLayout.resolve(candidates, weeks: 10, cell: 7)
        XCTAssertNil(labels[0])
        XCTAssertEqual(labels[1]?.title, "Dec")
        XCTAssertEqual(labels[5]?.title, "Jan")
        XCTAssertEqual(labels[9]?.title, "Feb")
        XCTAssertEqual(labels[9]?.offset, -9)
    }

    func testMonthLabelsPreservePartialMonthWhenThereIsRoom() {
        let candidates = [
            ActivityMonthLabelLayout.Candidate(week: 0, title: "11月", width: 14, partial: true),
            ActivityMonthLabelLayout.Candidate(week: 3, title: "12月", width: 14, partial: false),
            ActivityMonthLabelLayout.Candidate(week: 7, title: "1月", width: 10, partial: false)
        ]
        for cell: CGFloat in [7, 10, 15] {
            let labels = ActivityMonthLabelLayout.resolve(candidates, weeks: 8, cell: cell)
            XCTAssertEqual(labels[0]?.title, "11月")
            XCTAssertEqual(labels[3]?.title, "12月")
            XCTAssertEqual(labels[7]?.title, "1月")
        }
    }

    func testCalendarFillsMissingDaysAndUsesMondayRows() {
        let activity = UsageActivity(report: report)
        XCTAssertEqual(activity.days.count, 4)
        XCTAssertEqual(activity.leadingDays, 6)
        XCTAssertEqual(activity.days[1].tokens, 0)
        XCTAssertEqual(activity.days[1].cost, 0)
        XCTAssertNil(activity.days[2].cost)
        XCTAssertEqual(activity.activeDays, 2)
        XCTAssertEqual(activity.peak?.key, "2026-11-03")
        XCTAssertEqual(activity.topWeekday, 1)
    }

    func testCalendarFitsEveryWeekAndEdgeSelectionAtNarrowAndWideWidths() {
        for width: CGFloat in [540, 896, 1320] {
            let layout = ActivityCalendarLayout(width: width, weeks: 54)
            XCTAssertEqual(layout.plot.width + 26, width, accuracy: 0.0001)
            for position in [0, 6, 53 * 7, 54 * 7 - 1] {
                let cell = layout.cellFrame(at: position)
                let selected = layout.insets(at: position, selected: position).frame(in: cell)
                XCTAssertEqual(selected.width / cell.width, 1.8, accuracy: 0.0001)
                XCTAssertEqual(selected.height / cell.height, 1.8, accuracy: 0.0001)
                XCTAssertGreaterThanOrEqual(selected.minX, layout.plot.minX - 0.0001)
                XCTAssertLessThanOrEqual(selected.maxX, layout.plot.maxX + 0.0001)
                XCTAssertGreaterThanOrEqual(selected.minY, layout.plot.minY - 0.0001)
                XCTAssertLessThanOrEqual(selected.maxY, layout.plot.maxY + 0.0001)
                XCTAssertEqual(layout.position(at: CGPoint(x: cell.midX, y: cell.midY)), position)
                XCTAssertNil(layout.position(at: CGPoint(x: cell.midX, y: cell.maxY + 1)))
            }
        }
    }

    func testHoveredCalendarDayCompressesOnlyItsEightNeighborsWithoutOverlap() {
        let layout = ActivityCalendarLayout(width: 896, weeks: 53)
        let selected = 24 * 7 + 3
        let expanded = layout.insets(at: selected, selected: selected).frame(in: layout.cellFrame(at: selected))
        for column in -1...1 {
            for row in -1...1 where column != 0 || row != 0 {
                let position = selected + column * 7 + row
                let cell = layout.cellFrame(at: position)
                let compressed = layout.insets(at: position, selected: selected).frame(in: cell)
                XCTAssertEqual(compressed.width / cell.width, column == 0 ? 1 : 0.6, accuracy: 0.0001)
                XCTAssertEqual(compressed.height / cell.height, row == 0 ? 1 : 0.6, accuracy: 0.0001)
                XCTAssertFalse(expanded.intersects(compressed))
                if column < 0 { XCTAssertEqual(compressed.minX, cell.minX, accuracy: 0.0001) }
                if column > 0 { XCTAssertEqual(compressed.maxX, cell.maxX, accuracy: 0.0001) }
                if row < 0 { XCTAssertEqual(compressed.minY, cell.minY, accuracy: 0.0001) }
                if row > 0 { XCTAssertEqual(compressed.maxY, cell.maxY, accuracy: 0.0001) }
            }
        }
        XCTAssertEqual(layout.insets(at: selected + 14, selected: selected), .zero)
        XCTAssertEqual(layout.insets(at: selected, selected: nil), .zero)
        // Sunday followed by Monday is a different column and the opposite edge.
        XCTAssertEqual(layout.insets(at: 7, selected: 6), .zero)
    }

    func testPointerCanFollowExpandedDayAndLeaveItWithoutJumpingToAGap() {
        let layout = ActivityCalendarLayout(width: 896, weeks: 53)
        let day = 24 * 7 + 3
        let cell = layout.cellFrame(at: day)
        let focus = layout.focusFrame(at: day)
        let expandedEdge = CGPoint(x: focus.maxX - 0.1, y: cell.midY)
        XCTAssertFalse(cell.contains(expandedEdge))
        XCTAssertEqual(layout.position(at: expandedEdge, retaining: day), day)
        XCTAssertNil(layout.position(at: CGPoint(x: focus.maxX + 0.1, y: cell.midY), retaining: day))
        let next = layout.cellFrame(at: day + 7)
        XCTAssertEqual(layout.position(at: CGPoint(x: next.midX, y: next.midY), retaining: day), day + 7)
        XCTAssertNil(layout.position(at: CGPoint(x: layout.plot.maxX + 1, y: cell.midY), retaining: day))
    }

    func testCalendarPointerResolvesExpandedDaysAndRejectsGapsAndPadding() {
        let layout = ActivityCalendarLayout(width: 896, weeks: 53, dayPositions: 2..<369)
        let day = 24 * 7 + 3
        let cell = layout.cellFrame(at: day)
        let below = layout.cellFrame(at: day + 1)
        let expanded = layout.focusFrame(at: day)
        XCTAssertGreaterThan(expanded.maxY, below.minY)
        let expandedEdge = CGPoint(x: cell.midX, y: (below.minY + expanded.maxY) / 2)
        XCTAssertEqual(layout.position(at: expandedEdge), day + 1)
        XCTAssertEqual(layout.position(at: expandedEdge, retaining: day), day)

        let compressed = layout.insets(at: day + 1, selected: day).frame(in: below)
        XCTAssertGreaterThan(compressed.minY, expanded.maxY)
        let gap = CGPoint(x: cell.midX, y: (expanded.maxY + compressed.minY) / 2)
        XCTAssertNil(layout.position(at: gap, retaining: day))
        XCTAssertEqual(layout.position(at: CGPoint(x: below.midX, y: below.midY), retaining: day), day + 1)

        for position in [0, 1, 369, 370] {
            let padding = layout.cellFrame(at: position)
            XCTAssertNil(layout.position(at: CGPoint(x: padding.midX, y: padding.midY), retaining: position))
        }
    }

    func testActivityStreakAndAverageUseOnlyDaysWithTokens() {
        let activity = UsageActivity(report: report)
        XCTAssertEqual(activity.streak.current, 0)
        XCTAssertEqual(activity.streak.longest, 1)
        XCTAssertEqual(activity.averageActiveDayTokens, 45)
    }

    func testInsightsSeparateActiveDaysFromCalendarDaysAndRequireCompleteCosts() {
        let now = Localization.date("2026-11-04")!
        let filter = UsageFilter(from: "2026-11-01", to: "2026-11-30")
        func insights(_ summary: UsageSummary, range: UsageFilter) -> DesktopUsageInsights {
            let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [],
                                     providers: [], models: [], details: [], hourly: nil)
            return DesktopUsageInsights(report: report, filter: range, calendar: Localization.reportingCalendar,
                                        history: [], hourlyTokens: Array(repeating: 0, count: 24), now: now)
        }
        let known = insights(summary(30, 3), range: filter)
        XCTAssertEqual(known.activeDayTokens, 30)
        XCTAssertEqual(known.activeDayCost, 3)
        XCTAssertEqual(known.cachedInputShare, 0)
        XCTAssertEqual(known.periodDays, 4)
        XCTAssertEqual(known.monthlyPace, 22.5)
        XCTAssertEqual(known.cacheReadSavingsUSD, 0)

        let unknown = insights(summary(60, nil), range: filter)
        XCTAssertEqual(unknown.activeDayTokens, 60)
        XCTAssertNil(unknown.activeDayCost)
        XCTAssertNil(unknown.monthlyPace)
        XCTAssertEqual(unknown.cacheReadSavingsUSD, 0)
        let singleDay = insights(summary(30, 3), range: .init(from: "2026-11-04", to: "2026-11-04"))
        XCTAssertEqual(singleDay.monthlyPace, 90)
    }

    @MainActor
    func testChartPinsImmediatelyWhileHoverIsPendingAndTogglesOffOnTheSameMark() {
        var inspection = ChartInspection<Int>()
        inspection.hover.update(2)
        XCTAssertEqual(inspection.selection, 2)
        XCTAssertNil(inspection.hover.readoutTarget)
        inspection.togglePin(2)
        inspection.hover.update(3)
        XCTAssertEqual(inspection.selection, 2)
        inspection.togglePin(2)
        XCTAssertNil(inspection.selection)
        inspection.pin(3)
        XCTAssertEqual(inspection.selection, 3)
        inspection.clear()
        XCTAssertNil(inspection.selection)
    }

    func testHistoryKeepsClientIdentityAndRawTotalsAcrossAverageAndReverse() {
        let daily = UsageHistory(report: report, metric: .tokens, average: false)
        let average = UsageHistory(report: report, metric: .tokens, average: true)
        let reverse = UsageHistory(report: report, metric: .tokens, average: true, newestFirst: true)
        XCTAssertEqual(daily.series.count, 2)
        XCTAssertNotEqual(daily.series[0].id, daily.series[1].id)
        XCTAssertEqual(daily.total, 90)
        XCTAssertEqual(daily.knownCost, 3)
        let unknown = UsageHistory(report: report, metric: .cost, average: true, client: "claude")
        XCTAssertEqual(unknown.totalTokens, 60)
        XCTAssertNil(unknown.knownCost)
        XCTAssertNil(unknown.total)
        XCTAssertEqual(average.total, 90)
        XCTAssertEqual(reverse.total, 90)
        let codex = average.series.first { $0.client == "codex" }!
        XCTAssertEqual(codex.values, [30, 15, 10, 7.5])
        XCTAssertEqual(reverse.series.first { $0.client == "codex" }!.values, [7.5, 10, 15, 30])
        XCTAssertEqual(reverse.days.first?.key, "2026-11-04")
        XCTAssertEqual(UsageHistory(report: report, metric: .tokens, average: false, client: "claude").total, 60)
    }
    func testUnknownPricesDoNotBecomeFreeAndAverageRecoversAfterWindow() {
        let costs = UsageHistory(report: report, metric: .cost, average: true, client: "claude")
        XCTAssertNil(costs.total)
        XCTAssertEqual(costs.unpricedTokens, 60)
        XCTAssertNil(costs.series[0].values[2])
        XCTAssertNil(costs.series[0].values[3])
        let raw: [Double?] = [nil] + Array(repeating: 3, count: 30)
        let average = UsageHistory.trailingAverage(raw)
        XCTAssertNil(average[29])
        XCTAssertEqual(average[30], 3)
        XCTAssertEqual(UsageHistory.trailingAverage([0, 2, 4]), [0, 1, 2])
    }
    func testZeroTokenSyntheticRowsDoNotInterruptCostAverage() {
        let report = ActivityReport(revision: 1, from: "2026-11-01", to: "2026-11-04", daily: [], modelDays: [
            ModelDay(date: "2026-11-01", client: "codex", model: "priced", summary: summary(30, 3)),
            ModelDay(date: "2026-11-03", client: "micode", model: "<synthetic>", summary: summary(0, nil))
        ])
        let history = UsageHistory(report: report, metric: .cost, average: true)
        XCTAssertEqual(history.series.first { $0.model == "<synthetic>" }?.values, [0, 0, 0, 0])
        XCTAssertEqual(history.series.first { $0.model == "priced" }?.values, [3, 1.5, 1, 0.75])
        XCTAssertEqual(history.total, 3)
        XCTAssertEqual(history.unpricedTokens, 0)
    }

    func testHistoryAxisKeepsRoundTicksUntilThePeakCrossesTheBand() {
        let chinese = Locale(identifier: "zh-Hans")
        let axis = HistoryAxisScale(paddedMaximum: 229_600_000, metric: .tokens, locale: chinese)
        XCTAssertLessThanOrEqual(axis.labels.count, HistoryAxisScale.maxLabels)
        XCTAssertEqual(axis.maximum, 300_000_000)
        XCTAssertEqual(axis.labels, ["3亿", "2亿", "1亿", "0"])
        XCTAssertEqual(HistoryAxisScale(paddedMaximum: 300_000_000, metric: .tokens, locale: chinese).labels, axis.labels)

        let tightTwo = HistoryAxisScale(paddedMaximum: 175_000_000, metric: .tokens, locale: chinese)
        XCTAssertEqual(tightTwo.maximum, 200_000_000)
        XCTAssertEqual(tightTwo.labels, ["2亿", "1亿", "0"])

        let halves = HistoryAxisScale(paddedMaximum: 140_000_000, metric: .tokens, locale: chinese)
        XCTAssertEqual(halves.maximum, 150_000_000)
        XCTAssertEqual(halves.labels, ["1.5亿", "1亿", "0.5亿", "0"])

        let english = HistoryAxisScale(paddedMaximum: 229_600_000, metric: .tokens, locale: Locale(identifier: "en"))
        XCTAssertEqual(english.labels, ["300M", "200M", "100M", "0"])
    }

    func testHistoryAxisUsesReadableUnitsForSmallAndLargeValues() {
        let english = Locale(identifier: "en")
        let empty = HistoryAxisScale(paddedMaximum: 0, metric: .tokens, locale: english)
        XCTAssertEqual(empty.labels, ["3", "2", "1", "0"])

        let cost = HistoryAxisScale(paddedMaximum: 2.31, metric: .cost, locale: english)
        XCTAssertEqual(cost.labels, ["$3", "$2", "$1", "$0"])
        let small = HistoryAxisScale(paddedMaximum: 0.09, metric: .cost, locale: english)
        XCTAssertEqual(small.maximum, 0.1, accuracy: 1e-12)
        XCTAssertEqual(small.labels, ["10¢", "5¢", "0¢"])

        let large = HistoryAxisScale(paddedMaximum: 1_090_000, metric: .cost, locale: english)
        XCTAssertEqual(large.labels, ["$1.5M", "$1M", "$0.5M", "$0"])
    }
}
