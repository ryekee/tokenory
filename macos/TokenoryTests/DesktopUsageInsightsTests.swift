// [INPUT]: Selected usage summaries, complete daily history and hourly distributions.
// [OUTPUT]: Selected pace, calendar forecasts and full-month comparisons, weekday allocation and request buckets.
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

    private func report(summary: UsageSummary, models: [UsageGroup] = [], hourly: HourlyUsage? = nil) -> UsageReport {
        UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: models,
                    details: [], hourly: hourly)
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
        XCTAssertEqual(insights.weekdayAverageDays, 5)
        XCTAssertEqual(insights.weekdayAverageTokens, 60)
        XCTAssertEqual(insights.weekendAverageDays, 2)
        XCTAssertEqual(insights.weekendAverageTokens, 10)
        XCTAssertEqual(insights.weekdayToWeekendRatio, 6)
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
        XCTAssertFalse(partial.monthlyCostDays.contains(where: \.projected))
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
            XCTAssertEqual(day.monthlyCostDays.count, 30)
            XCTAssertEqual(day.monthlyCostDays.filter(\.projected).count, 29)
            XCTAssertTrue(day.monthlyCostDays.allSatisfy { $0.cost == 1.25 })
            XCTAssertNil(insights(date, summary(100, cost: nil)).monthlyPace)
            XCTAssertNil(insights(date, summary(100, cost: 1.25, unpriced: 1, status: "partial")).monthlyPace)
            XCTAssertNil(insights(date, summary(100, cost: 1.25, partialDays: 1)).monthlyPace)
        }
        let future = insights("2026-11-06", summary(100, cost: 1.25))
        XCTAssertNil(future.periodDays)
        XCTAssertNil(future.monthlyPace)
        XCTAssertTrue(future.monthlyCostDays.isEmpty)
    }

    func testMonthlyBarsPreserveTheSelectedRateAndLastThirtyActualDays() throws {
        let now = try XCTUnwrap(Localization.date("2026-12-31"))
        let history = (0..<42).map { offset in
            group(Localization.dayKey(calendar.date(byAdding: .day, value: -offset, to: now)!),
                  100, Double(offset + 1))
        }
        for count in Array(1...30) + [42] {
            let total = Double(count * (count + 1)) / 2
            let values = DesktopUsageInsights(report: report(summary: summary(100 * Int64(count), cost: total)),
                filter: UsageFilter(from: history[count - 1].key, to: "2026-12-31"), calendar: calendar,
                history: history, hourlyTokens: [], now: now)
            let bars = values.monthlyCostDays
            XCTAssertEqual(bars.count, 30)
            XCTAssertEqual(bars.filter(\.projected).count, max(0, 30 - count))
            XCTAssertEqual(bars.first?.key, history[min(count, 30) - 1].key)
            XCTAssertEqual(bars.first?.cost, Double(min(count, 30)))
            XCTAssertEqual(bars[min(30, count) - 1].cost, 1)
            XCTAssertEqual(try XCTUnwrap(values.monthlyPace), 30 * total / Double(count), accuracy: 1e-8)
            if count < 30 {
                XCTAssertEqual(bars[count].key, "2027-01-01")
                XCTAssertTrue(bars[count...].allSatisfy { $0.projected && ($0.cost ?? -1) >= 0 })
                XCTAssertEqual(bars.compactMap(\.cost).reduce(0, +), 30 * total / Double(count), accuracy: 1e-8)
            }
        }
    }

    func testWeeklyAllocationLearnsTheWeekdayPatternWithoutChangingTheSelectedAmount() throws {
        let end = try XCTUnwrap(Localization.date("2026-12-06")) // Sunday
        let profile = [2.0, 3, 10, 10, 10, 15, 20]
        let history = try (0..<84).map { daysAgo in
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: end))
            return group(Localization.dayKey(date), 100, profile[daysAgo % 7])
        }
        func values(_ rows: [UsageGroup]) -> DesktopUsageInsights {
            DesktopUsageInsights(report: report(summary: summary(700, cost: 70)),
                filter: UsageFilter(from: "2026-11-30", to: "2026-12-06"), calendar: calendar,
                history: rows, hourlyTokens: [], now: end.addingTimeInterval(86_400))
        }
        let week = values(history)
        XCTAssertEqual(week.monthlyPace, 300)
        XCTAssertEqual(week.monthlyCostDays.prefix(7).compactMap(\.cost), profile.reversed())
        let forecast = week.monthlyCostDays.filter(\.projected).compactMap(\.cost)
        XCTAssertEqual(forecast.count, 23)
        XCTAssertEqual(forecast.reduce(0, +), 230, accuracy: 1e-8)
        XCTAssertGreaterThan(forecast[0], forecast[1]) // Monday vs Tuesday
        XCTAssertGreaterThan(forecast[4], forecast[5]) // Friday vs Saturday
        XCTAssertEqual(forecast[0], forecast[7])
        let short = values(Array(history.prefix(7)))
        XCTAssertLessThan(try XCTUnwrap(short.monthlyCostDays[7].cost), forecast[0])
        let otherScale = history.enumerated().map { index, row in
            group(row.key, 100, profile[index % 7] * (index < 7 ? 1 : 100))
        }
        XCTAssertEqual(values(otherScale).monthlyCostDays.map(\.cost), week.monthlyCostDays.map(\.cost))
        let outside = [group("2026-12-07", 100, 1_000), group("2026-09-13", 100, 9_999)]
        XCTAssertEqual(values(history + outside).monthlyCostDays.map(\.cost), week.monthlyCostDays.map(\.cost))
    }

    func testTodayAffectsOnlyTheSelectedRateAndIncompleteHistoryDoesNotCreateAPattern() throws {
        let today = try XCTUnwrap(Localization.date("2026-12-07"))
        let current = group("2026-12-07", 100, 300)
        let prior = try (1...7).map { daysAgo in
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: today))
            return group(Localization.dayKey(date), 100, 5)
        }
        func forecast(_ rows: [UsageGroup]) -> DesktopUsageInsights {
            DesktopUsageInsights(report: report(summary: current.summary),
                filter: UsageFilter(from: current.key, to: current.key), calendar: calendar,
                history: rows + [current], hourlyTokens: [], now: today.addingTimeInterval(3_600))
        }
        let live = forecast(prior)
        XCTAssertEqual(live.monthlyPace, 9_000)
        XCTAssertTrue(live.monthlyCostDays.allSatisfy { $0.cost == 300 })
        var incomplete = prior
        incomplete[0] = group(prior[0].key, 100, nil)
        incomplete[2] = group(prior[2].key, 100, 10_000)
        XCTAssertTrue(forecast(incomplete).monthlyCostDays.allSatisfy { $0.cost == 300 })
        let idleWeekend = forecast(Array(prior.dropFirst(2)))
        XCTAssertLessThan(try XCTUnwrap(idleWeekend.monthlyCostDays[5].cost), 300)
        XCTAssertEqual(idleWeekend.monthlyCostDays.compactMap(\.cost).reduce(0, +), 9_000, accuracy: 1e-8)
    }

    private func forecastHistory(through end: Date, days: Int = 28, in zone: Calendar,
                                 sample: (Int) -> UsageSummary?) throws -> [UsageGroup] {
        try (0..<days).compactMap { offset in
            let date = try XCTUnwrap(zone.date(byAdding: .day, value: -offset, to: end))
            return sample(offset).map { UsageGroup(key: Localization.dayKey(date, timeZone: zone.timeZone), summary: $0) }
        }
    }

    func testForecastSeparatesRequestFrequencyFromRecentIntensityAndSelectedPace() throws {
        let today = try XCTUnwrap(Localization.date("2026-12-12"))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let spike = summary(9_000_000, cost: 9_000, requests: 90_000)
        let history = try forecastHistory(through: yesterday, in: calendar) { offset in
            offset < 7 ? summary(2_000, cost: 10, requests: 20) : summary(200, cost: 40, requests: 4)
        } + [UsageGroup(key: "2026-12-12", summary: spike)]
        for start in ["2026-12-12", "2026-12-06", "2026-12-01"] {
            let result = DesktopUsageInsights(report: report(summary: spike),
                filter: .init(from: start, to: "2026-12-12"), calendar: calendar, history: history,
                hourlyTokens: [], now: today)
            let forecast = try XCTUnwrap(result.nextMonthForecast)
            // (20 recent + 8 four-week) / 2 = 14 requests per day, at 100 tokens and $0.50 per request.
            XCTAssertEqual(forecast.historyDays, 28)
            XCTAssertEqual(forecast.requests, 434)
            XCTAssertEqual(forecast.tokens, 43_400)
            XCTAssertEqual(forecast.cost, 217)
            XCTAssertEqual(forecast.days.count, 31)
            XCTAssertEqual(forecast.days.reduce(0) { $0 + $1.tokens }, forecast.tokens)
            XCTAssertEqual(forecast.days.first?.key, "2027-01-01")
            XCTAssertEqual(forecast.days.last?.key, "2027-01-31")
            XCTAssertEqual(forecast.days.compactMap(\.cost).reduce(0, +), 217, accuracy: 1e-8)
            XCTAssertEqual(result.monthlyPace, 9_000 * 30 / Double(result.dayCount))
            XCTAssertEqual(result.monthlyCostDays.count, 30)
        }
    }

    func testForecastUsesSelectedCalendarMonthAndNeverLearnsFromLaterDates() throws {
        for (end, now, last, count, zoneID) in [
            ("2024-01-01", "2024-01-01", "2024-02-29", 29, "Pacific/Kiritimati"),
            ("2025-01-30", "2026-03-10", "2025-02-28", 28, "America/Los_Angeles"),
            ("2026-03-14", "2026-06-10", "2026-04-30", 30, "America/Los_Angeles"),
            ("2026-02-28", "2026-06-10", "2026-03-31", 31, "America/New_York")
        ] {
            var zone = calendar
            zone.timeZone = try XCTUnwrap(TimeZone(identifier: zoneID))
            let date = try XCTUnwrap(Localization.date(end, timeZone: zone.timeZone))
            let current = try XCTUnwrap(Localization.date(now, timeZone: zone.timeZone))
            let data = try forecastHistory(through: date, days: 85, in: zone) { offset in
                summary(offset.isMultiple(of: 7) ? 400 : 50, cost: 2, requests: 2)
            } + [UsageGroup(key: last, summary: summary(900_000, cost: nil, requests: 9_000))]
            let result = DesktopUsageInsights(report: report(summary: data[0].summary),
                filter: .init(from: end, to: end), calendar: zone, history: data, hourlyTokens: [], now: current)
            let forecast = try XCTUnwrap(result.nextMonthForecast)
            XCTAssertEqual(forecast.days.last?.key, last)
            XCTAssertEqual(forecast.days.count, count)
            XCTAssertEqual(Set(forecast.days.map(\.key)).count, count)
            XCTAssertEqual(forecast.tokens, Int64(count * 100))
            XCTAssertEqual(try XCTUnwrap(forecast.cost), Double(count * 2), accuracy: 1e-9)
            XCTAssertEqual(forecast.days.compactMap(\.cost).reduce(0, +), Double(count * 2), accuracy: 1e-8)
            XCTAssertGreaterThan(Set(forecast.days.compactMap(\.cost)).count, 1)
        }
    }

    func testForecastComparesWholeMonthsThroughTheLastFinishedDay() throws {
        for (end, now, baseline, days, targetDays, zoneID) in [
            ("2026-12-12", "2026-12-12", "2026-11-01", 30, 31, "Asia/Shanghai"),
            ("2026-12-31", "2026-12-31", "2026-11-01", 30, 31, "Pacific/Kiritimati"),
            ("2026-12-31", "2027-01-01", "2026-12-01", 31, 31, "Pacific/Kiritimati"),
            ("2027-01-01", "2027-01-01", "2026-12-01", 31, 28, "America/Los_Angeles"),
            ("2024-03-14", "2026-12-12", "2024-02-01", 29, 30, "America/Los_Angeles"),
            ("2024-04-10", "2026-12-12", "2024-03-01", 31, 31, "America/New_York")
        ] {
            var zone = calendar
            zone.timeZone = try XCTUnwrap(TimeZone(identifier: zoneID))
            let date = try XCTUnwrap(Localization.date(end, timeZone: zone.timeZone))
            let today = try XCTUnwrap(Localization.date(now, timeZone: zone.timeZone))
            let usage = summary(100, cost: 2, requests: 1)
            let data = try forecastHistory(through: date, days: 70, in: zone) { offset in
                offset == 0 && end == now ? self.summary(900, cost: 999, requests: 90) : usage
            }
            let result = DesktopUsageInsights(report: report(summary: usage), filter: .init(from: end, to: end),
                                               calendar: zone, history: data, hourlyTokens: [], now: today)
            let comparison = try XCTUnwrap(result.nextMonthForecast?.comparison, end)
            XCTAssertEqual(Localization.dayKey(comparison.month, timeZone: zone.timeZone), baseline)
            XCTAssertEqual(comparison.cost, Double(days * 2))
            XCTAssertEqual(try XCTUnwrap(comparison.change), Double(targetDays - days) / Double(days), accuracy: 1e-10)
        }
    }

    func testForecastComparisonNeedsFullCoverageAndKeepsIdleDays() throws {
        let end = try XCTUnwrap(Localization.date("2026-12-29"))
        let usage = summary(100, cost: 1, requests: 1)
        let recent = try forecastHistory(through: end, in: calendar) { _ in usage }
        func forecast(_ baseline: [UsageGroup], unpriced: Bool = false) throws -> NextMonthForecast {
            let rows = baseline + recent + (unpriced ? [group("2026-12-29", 100, nil)] : [])
            let result = DesktopUsageInsights(report: report(summary: usage),
                filter: .init(from: "2026-12-25", to: "2026-12-29"), calendar: calendar, history: rows,
                hourlyTokens: [], now: end.addingTimeInterval(150_000))
            return try XCTUnwrap(result.nextMonthForecast)
        }
        let first = group("2026-11-01", 100, 42)
        let last = group("2026-11-30", 100, 20)
        let covered = [group("2026-10-31", 20, 100), first, last, group("2026-12-01", 500, 500)]
        let comparison = try XCTUnwrap(forecast(covered).comparison)
        XCTAssertEqual(comparison.cost, 62)
        XCTAssertEqual(comparison.change, -0.5)
        XCTAssertNil(try forecast([last]).comparison)
        XCTAssertNil(try forecast(covered, unpriced: true).comparison)
        for invalid in [summary(100, cost: nil), summary(100, cost: 1, partialDays: 1),
                        summary(100, cost: 1, unpriced: 5, status: "partial")] {
            let result = try forecast(covered + [.init(key: "2026-11-14", summary: invalid)])
            XCTAssertEqual(result.cost, 31)
            XCTAssertNil(result.comparison)
        }
        let zero = try XCTUnwrap(forecast([group("2026-11-01", 100, 0)]).comparison)
        XCTAssertEqual(zero.cost, 0)
        XCTAssertNil(zero.change)
    }

    func testForecastRequiresAWeekAndCountsIdleDaysButNeverExtrapolatesPartialSamples() throws {
        let end = try XCTUnwrap(Localization.date("2026-11-15"))
        let complete = summary(100, cost: 1, requests: 2)
        func forecast(_ days: Int, _ row: (Int) -> UsageSummary?) throws -> NextMonthForecast? {
            let history = try forecastHistory(through: end, days: days, in: calendar, sample: row)
            return DesktopUsageInsights(report: report(summary: complete),
                filter: .init(from: "2026-11-15", to: "2026-11-15"), calendar: calendar, history: history,
                hourlyTokens: [], now: end.addingTimeInterval(150_000)).nextMonthForecast
        }
        XCTAssertNil(try forecast(6) { _ in complete })
        XCTAssertNil(try forecast(28) { $0 < 7 ? nil : complete })
        XCTAssertNil(try forecast(28) { $0 == 3 ? summary(100, cost: 1, requests: 2, partialDays: 1) : complete })
        let short = try XCTUnwrap(forecast(7) { _ in complete })
        XCTAssertEqual(short.historyDays, 7)
        XCTAssertEqual(short.tokens, 3_100)
        let sparse = try XCTUnwrap(forecast(14) { $0 == 6 ? nil : complete })
        XCTAssertEqual(sparse.historyDays, 14)
        XCTAssertEqual(sparse.tokens, 2_768) // (600/7 + 1300/14) / 2 × 31, rounded only once
        var partial = summary(400, cost: 2)
        partial.requestSample = .init(requests: 1, tokens: 100, records: 1, estimatedCostUsd: 0.5)
        let fallback = try XCTUnwrap(forecast(28) { $0 < 7 ? partial : complete })
        XCTAssertNil(fallback.requests)
        XCTAssertEqual(fallback.tokens, 8_913)
        XCTAssertEqual(fallback.cost, 50.375)
        let unpriced = summary(100, cost: nil, requests: 2)
        let missing = try XCTUnwrap(forecast(28) { $0 == 1 ? unpriced : complete })
        XCTAssertEqual(missing.requests, 62)
        XCTAssertEqual(missing.tokens, 3_100)
        XCTAssertNil(missing.cost)
        XCTAssertEqual(missing.days.count, 31)
        XCTAssertTrue(missing.days.allSatisfy { $0.cost == nil })
        XCTAssertEqual(missing.days.map(\.tokens), short.days.map(\.tokens))
        XCTAssertEqual(try forecast(28) { $0 == 10 ? unpriced : complete }?.cost, 31)
        XCTAssertNil(try forecast(28) { $0 == 10 ? unpriced : partial }?.cost)
    }

    func testRhythmUsesSevenCalendarDaysEndingAtSelectedDateRegardlessOfRange() throws {
        let history = [group("2026-10-28", 20_000, 4), group("2026-10-29", 400, 1),
                       group("2026-10-31", 40, 1), group("2026-11-01", 60, 1),
                       group("2026-11-04", 100, 1), group("2026-11-05", 20_000, 4)]
        let now = try XCTUnwrap(Localization.date("2026-11-20"))
        for start in ["2026-11-04", "2026-11-02", "2026-10-29", "2026-10-01"] {
            let values = DesktopUsageInsights(report: report(summary: summary(100, cost: 1)),
                filter: UsageFilter(from: start, to: "2026-11-04"), calendar: calendar,
                history: history, hourlyTokens: [], now: now)
            XCTAssertEqual(values.weekdayAverageTokens, 100)
            XCTAssertEqual(values.weekendAverageTokens, 50)
            XCTAssertEqual(values.weekdayToWeekendRatio, 2)
        }
        let current = DesktopUsageInsights(report: report(summary: summary(100, cost: 1)),
            filter: UsageFilter(from: "2026-11-01", to: "2026-11-30"), calendar: calendar,
            history: history, hourlyTokens: [], now: try XCTUnwrap(Localization.date("2026-11-04")))
        XCTAssertEqual(current.weekdayToWeekendRatio, 2)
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

    func testDailyRequestAveragesKeepOneMeasuredDayAndSkipUnknownCounts() {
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
        XCTAssertEqual(insights(summary(200, cost: 1, requests: 2), [history[1]]).dailyTokensPerRequest.map(\.averageTokens), [100])
    }

    func testSingleDayRequestChartUsesMeasuredHoursAndFallsBackToDailyTotals() throws {
        var calendar = calendar
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let date = "2026-11-01"
        let now = try XCTUnwrap(Localization.date("2026-11-02", timeZone: calendar.timeZone))
        let day = summary(1_500, cost: 1, requests: 10)
        let hourly = HourlyUsage(buckets: [
            .init(key: date + "T01:00:00-07:00", summary: summary(600, cost: 0.4, requests: 3)),
            .init(key: date + "T01:00:00-08:00", summary: summary(700, cost: 0.5, requests: 7)),
            .init(key: date + "T02:00:00-08:00", summary: summary(200, cost: 0.1, requests: nil))
        ], unallocated: summary(0, cost: 0))
        func insights(_ hours: HourlyUsage?) -> DesktopUsageInsights {
            DesktopUsageInsights(report: report(summary: day, hourly: hours),
                filter: UsageFilter(from: date, to: date), calendar: calendar, history: [], hourlyTokens: [], now: now)
        }
        let measured = insights(hourly)
        XCTAssertEqual(measured.hourlyTokensPerRequest.count, 25)
        XCTAssertEqual(measured.hourlyTokensPerRequest.compactMap(\.averageTokens), [200, 100])
        XCTAssertTrue(measured.dailyTokensPerRequest.isEmpty)
        let daily = insights(nil)
        XCTAssertTrue(daily.hourlyTokensPerRequest.isEmpty)
        XCTAssertEqual(daily.dailyTokensPerRequest.map(\.averageTokens), [150])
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
        XCTAssertEqual(insights.weekdayAverageTokens, 80)
        XCTAssertEqual(insights.weekdayAverageDays, 5)
        XCTAssertEqual(insights.weekendAverageDays, 2)
        XCTAssertNil(insights.weekdayToWeekendRatio)
        XCTAssertEqual(insights.streakCurrent, 3)
        XCTAssertEqual(insights.streakLongest, 3)
    }
}
