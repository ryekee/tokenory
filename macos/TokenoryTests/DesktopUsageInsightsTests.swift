// [INPUT]: Selected usage summaries, complete daily history and hourly distributions.
// [OUTPUT]: Regression coverage for desktop insight values and reporting-range boundaries.
// [POS]: Pure presentation model tests.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class DesktopUsageInsightsTests: XCTestCase {
    private let calendar = Localization.reportingCalendar

    private func summary(_ tokens: Int64, cost: Double?, activeDays: Int64? = nil,
                         breakdown: TokenBreakdown? = nil, requests: Int64? = nil,
                         unpriced: Int64 = 0, status: String? = nil, partialDays: Int64 = 0) -> UsageSummary {
        UsageSummary(tokens: tokens,
                     tokenBreakdown: breakdown ?? TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                     knownEstimatedCostUsd: cost, unpricedTokens: unpriced,
                     costStatus: status ?? (cost == nil ? "unknown" : "complete"), recordCount: 1,
                     activeDays: activeDays ?? (tokens > 0 ? 1 : 0), partialDays: partialDays,
                     requests: requests)
    }

    private func group(_ date: String, _ tokens: Int64, _ cost: Double?) -> UsageGroup {
        UsageGroup(key: date, summary: summary(tokens, cost: cost))
    }

    private func report(summary: UsageSummary, models: [UsageGroup] = []) -> UsageReport {
        UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: models,
                    details: [], hourly: nil)
    }

    func testRangeInsightsExposeChartDistributionsAndTokenRatios() {
        let mix = TokenBreakdown(input: 400, output: 300, cacheRead: 100, cacheWrite: 100, reasoning: 100)
        var selectedSummary = summary(1_000, cost: 2, activeDays: 2, breakdown: mix, requests: 10)
        selectedSummary.knownCacheSavingsUsd = 0.03
        selectedSummary.pricedCacheTokens = 90
        let history = [group("2026-11-01", 20, 0.2), group("2026-11-02", 200, 0.5),
                       group("2026-11-04", 100, 0.3)]
        let models = [group("model-b", 200, 0.4), group("model-a", 700, 1.4)]
        var hours = Array(repeating: Int64(0), count: 24)
        hours[23] = 200
        hours[0] = 300
        hours[1] = 100
        let insights = DesktopUsageInsights(
            report: report(summary: selectedSummary, models: models),
            filter: UsageFilter(from: "2026-11-01", to: "2026-11-04"), calendar: calendar,
            history: history, hourlyTokens: hours,
            now: Localization.date("2026-11-04")!
        )

        XCTAssertEqual(insights.streakCurrent, 1)
        XCTAssertEqual(insights.streakLongest, 2)
        XCTAssertEqual(insights.monthlyPace ?? 0, 15, accuracy: 0.0001)
        XCTAssertEqual(insights.periodDays, 4)
        XCTAssertEqual(insights.activeDayTokens, 500)
        XCTAssertEqual(insights.activeDayCost ?? 0, 1, accuracy: 0.0001)
        XCTAssertEqual(insights.cachedInputShare ?? 0, 1.0 / 6.0, accuracy: 0.000001)
        XCTAssertEqual(insights.cacheReadSavingsUSD, 0.03)
        XCTAssertTrue(insights.cacheReadSavingsPartial)
        XCTAssertEqual(insights.reasoningShare ?? 0, 0.25, accuracy: 0.000001)
        XCTAssertEqual(insights.tokensPerRequest, 100)
        XCTAssertEqual(insights.costPerRequest ?? 0, 0.2, accuracy: 0.0001)
        XCTAssertEqual(insights.topModelShare ?? 0, 0.7, accuracy: 0.000001)
        XCTAssertEqual(insights.topModels.map(\.model), ["model-a", "model-b"])
        XCTAssertEqual(insights.peakWindowStart, 23)
        XCTAssertEqual(insights.peakWindowShare ?? 0, 0.6, accuracy: 0.000001)
        XCTAssertEqual(insights.weekdayAverageDays, 3)
        XCTAssertEqual(insights.weekdayAverageTokens, 100)
        XCTAssertEqual(insights.weekendAverageDays, 1)
        XCTAssertEqual(insights.weekendAverageTokens, 20)
        XCTAssertEqual(insights.weekdayToWeekendRatio, 5)
    }

    func testCostChangeNeedsCompleteCostAndPreviousRangeCoverage() {
        let filter = UsageFilter(from: "2026-11-04", to: "2026-11-05")
        let current = summary(100, cost: 3)
        let history = [group("2026-11-02", 100, 1), group("2026-11-03", 100, 1),
                       group("2026-11-04", 60, 1.5), group("2026-11-05", 40, 1.5)]
        let known = DesktopUsageInsights(report: report(summary: current), filter: filter, calendar: calendar,
                                        history: history, hourlyTokens: Array(repeating: 0, count: 24),
                                        now: Localization.date("2026-11-05")!)
        XCTAssertEqual(known.costChange ?? 0, 0.5, accuracy: 0.0001)

        let unknownHistory = [group("2026-11-02", 100, nil), history[1], history[2], history[3]]
        let unknown = DesktopUsageInsights(report: report(summary: current), filter: filter, calendar: calendar,
                                           history: unknownHistory, hourlyTokens: Array(repeating: 0, count: 24),
                                           now: Localization.date("2026-11-05")!)
        XCTAssertNil(unknown.costChange)

        let incompleteCurrent = summary(100, cost: 3, unpriced: 5, status: "partial")
        let partial = DesktopUsageInsights(report: report(summary: incompleteCurrent), filter: filter,
                                           calendar: calendar, history: history,
                                           hourlyTokens: Array(repeating: 0, count: 24),
                                           now: Localization.date("2026-11-05")!)
        XCTAssertNil(partial.monthlyPace)
        XCTAssertNil(partial.costChange)
        XCTAssertEqual(partial.cacheReadSavingsUSD, 0)
    }

    func testMonthlyProjectionIncludesCompleteSingleDayAndRejectsIncompletePrices() {
        let today = Localization.date("2026-11-05")!
        let hours = Array(repeating: Int64(0), count: 24)
        func insights(_ date: String, _ selected: UsageSummary) -> DesktopUsageInsights {
            DesktopUsageInsights(report: report(summary: selected),
                                 filter: UsageFilter(from: date, to: date), calendar: calendar,
                                 history: [], hourlyTokens: hours, now: today)
        }
        for date in ["2026-11-04", "2026-11-05"] {
            let day = insights(date, summary(100, cost: 1.25))
            XCTAssertEqual(day.periodDays, 1)
            XCTAssertEqual(day.monthlyPace ?? -1, 37.5, accuracy: 0.0001)
            XCTAssertNil(insights(date, summary(100, cost: nil)).monthlyPace)
            XCTAssertNil(insights(date, summary(100, cost: 1.25, unpriced: 1, status: "partial")).monthlyPace)
            XCTAssertNil(insights(date, summary(100, cost: 1.25, partialDays: 1)).monthlyPace)
        }
        let future = insights("2026-11-06", summary(100, cost: 1.25))
        XCTAssertNil(future.periodDays)
        XCTAssertNil(future.monthlyPace)
    }

    func testUnknownRequestsAndUnallocatedTokensDoNotCreateFalseInsights() {
        let selected = summary(140, cost: nil, activeDays: 1,
                               breakdown: TokenBreakdown(input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                               requests: nil, unpriced: 40, status: "partial")
        var hours = Array(repeating: Int64(0), count: 24)
        hours[9] = 100
        let insights = DesktopUsageInsights(
            report: report(summary: selected), filter: UsageFilter(from: "2026-11-04", to: "2026-11-04"),
            calendar: calendar, history: [group("2026-11-04", 140, nil)], hourlyTokens: hours,
            now: Localization.date("2026-11-04")!
        )
        XCTAssertNil(insights.monthlyPace)
        XCTAssertNil(insights.costChange)
        XCTAssertEqual(insights.cacheReadSavingsUSD, 0)
        XCTAssertNil(insights.requestCount)
        XCTAssertNil(insights.tokensPerRequest)
        XCTAssertNil(insights.costPerRequest)
        XCTAssertEqual(insights.peakWindowShare ?? 0, 100.0 / 140.0, accuracy: 0.000001)
        XCTAssertEqual(insights.timedTokenShare ?? 0, 100.0 / 140.0, accuracy: 0.000001)
        XCTAssertEqual(insights.peakWindowStart, 7)
    }

    func testDailyRequestAveragesRequireReliableRangeAndTwoMeasuredDays() {
        let history = [
            UsageGroup(key: "2026-11-01", summary: summary(999, cost: 1, requests: 1)),
            UsageGroup(key: "2026-11-02", summary: summary(200, cost: 1, requests: 2)),
            UsageGroup(key: "2026-11-03", summary: summary(300, cost: 1, requests: 0)),
            UsageGroup(key: "2026-11-04", summary: summary(600, cost: 1, requests: 3)),
            UsageGroup(key: "2026-11-05", summary: summary(500, cost: 1, requests: nil))
        ]
        let filter = UsageFilter(from: "2026-11-02", to: "2026-11-05")
        let now = Localization.date("2026-11-05")!
        func insights(_ total: UsageSummary, _ rows: [UsageGroup]) -> DesktopUsageInsights {
            DesktopUsageInsights(report: report(summary: total), filter: filter, calendar: calendar,
                                 history: rows, hourlyTokens: Array(repeating: 0, count: 24), now: now)
        }
        let reliable = insights(summary(1_600, cost: 4, requests: 5), history)
        XCTAssertEqual(reliable.dailyTokensPerRequest.map(\.key), ["2026-11-02", "2026-11-04"])
        XCTAssertEqual(reliable.dailyTokensPerRequest.map(\.averageTokens), [100, 200])
        XCTAssertTrue(insights(summary(1_600, cost: 4, requests: nil), history).dailyTokensPerRequest.isEmpty)
        XCTAssertTrue(insights(summary(200, cost: 1, requests: 2), [history[1]]).dailyTokensPerRequest.isEmpty)
    }

    func testDateBucketsUseTheProvidedCalendarTimezone() {
        let zone = TimeZone(secondsFromGMT: 14 * 60 * 60)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let selected = summary(400, cost: 4, activeDays: 3)
        let history = [group("2026-11-02", 100, 1), group("2026-11-03", 200, 2),
                       group("2026-11-04", 100, 1)]
        let insights = DesktopUsageInsights(
            report: report(summary: selected),
            filter: UsageFilter(from: "2026-11-02", to: "2026-11-04"), calendar: calendar,
            history: history, hourlyTokens: Array(repeating: 0, count: 24),
            now: Localization.date("2026-11-04", timeZone: zone)!
        )

        XCTAssertEqual(insights.periodDays, 3)
        XCTAssertEqual(insights.weekdayAverageTokens ?? 0, 400.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(insights.weekdayAverageDays, 3)
        XCTAssertEqual(insights.weekendAverageDays, 0)
        XCTAssertEqual(insights.streakCurrent, 3)
        XCTAssertEqual(insights.streakLongest, 3)
    }
}
