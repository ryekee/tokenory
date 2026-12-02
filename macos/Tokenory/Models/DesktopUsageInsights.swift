// [INPUT]: A selected usage report, full daily history, a pre-aggregated hourly distribution, and the selected date range.
// [OUTPUT]: Desktop insight metrics, including single-day cost projections, recent activity and daily chart data.
// [POS]: Pure presentation model; it scans aggregates and never loads paged usage details.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

struct DesktopModelShare: Identifiable, Sendable {
    let model: String
    let share: Double
    var id: String { model }
}

struct DesktopRequestDay: Identifiable, Sendable {
    let date: Date
    let key: String
    let averageTokens: Double
    var id: String { key }
}

struct InsightDay: Identifiable, Sendable {
    let key: String
    let tokens: Int64
    let cost: Double?
    var id: String { key }
}

struct InsightContext: Decodable, Sendable {
    let revision: Int64
    let history: [UsageGroup]
    let hourlyTokens: [Int64]
}

struct DesktopUsageInsights: Sendable {
    let streakDays: [InsightDay]
    let recentPeriodDays: [InsightDay]
    let streakCurrent: Int
    let streakLongest: Int
    let monthlyPace: Double?
    let costChange: Double?
    let dayCount: Int
    let activeDays: Int64
    let timedTokenShare: Double?
    let periodDays: Int?
    let activeDayTokens: Double?
    let activeDayCost: Double?
    let cachedInputShare: Double?
    /// Ordinary-input estimate less the cached estimate, including cache writes and retention.
    let cacheReadSavingsUSD: Double?
    let cacheReadSavingsPartial: Bool
    let reasoningShare: Double?
    let reasoningTokens: Int64
    let visibleOutputTokens: Int64
    let tokensPerRequest: Double?
    let costPerRequest: Double?
    let requestCount: Int64?
    let requestCoveragePartial: Bool
    let dailyTokensPerRequest: [DesktopRequestDay]
    let reportingTimeZone: TimeZone
    let topModelShare: Double?
    let activeModelCount: Int
    let topModels: [DesktopModelShare]
    let hourlyTokens: [Int64]
    let peakWindowStart: Int?
    let peakWindowShare: Double?
    let weekdayAverageTokens: Double?
    let weekdayAverageDays: Int
    let weekendAverageTokens: Double?
    let weekendAverageDays: Int
    let weekdayToWeekendRatio: Double?

    init(report: UsageReport, filter: UsageFilter, calendar: Calendar,
         history: [UsageGroup], hourlyTokens: [Int64], now: Date = .now) {
        reportingTimeZone = calendar.timeZone
        let datedHistory: [(key: String, date: Date, summary: UsageSummary)] = history.compactMap { row in
            guard let date = Localization.date(row.key, timeZone: calendar.timeZone) else { return nil }
            return (key: row.key, date: date, summary: row.summary)
        }
        let start = filter.from.flatMap { Localization.date($0, timeZone: calendar.timeZone) }
            ?? datedHistory.map(\.date).min()
        let requestedEnd = filter.to.flatMap { Localization.date($0, timeZone: calendar.timeZone) }
            ?? calendar.startOfDay(for: now)
        let today = calendar.startOfDay(for: now)
        let end: Date? = min(requestedEnd, today)
        let streak = Self.streak(history: datedHistory, through: end, calendar: calendar)
        streakCurrent = streak.current
        streakLongest = streak.longest
        let summaries = Dictionary(datedHistory.map { ($0.key, $0.summary) }, uniquingKeysWith: { _, latest in latest })
        if let end, let firstDay = datedHistory.map(\.date).min(), firstDay <= end {
            streakDays = Self.recentDays(ending: end, starting: firstDay, limit: 14,
                                         summaries: summaries, calendar: calendar)
        } else {
            streakDays = []
        }
        if let start, let end, start <= end {
            recentPeriodDays = Self.recentDays(ending: end, starting: start, limit: 30,
                                              summaries: summaries, calendar: calendar)
        } else {
            recentPeriodDays = []
        }

        let dayCount = Self.inclusiveDayCount(from: start, through: end, calendar: calendar)
        self.dayCount = dayCount
        let summary = report.summary
        activeDays = summary.activeDays
        timedTokenShare = summary.tokens > 0 && hourlyTokens.count == 24
            ? Double(hourlyTokens.reduce(0, +)) / Double(summary.tokens) : nil
        let cost = Self.completeCost(summary)
        if let start, let end, start <= end, dayCount > 0 {
            periodDays = dayCount
            monthlyPace = cost.map { $0 * 30 / Double(dayCount) }
        } else {
            periodDays = nil
            monthlyPace = nil
        }
        costChange = Self.costChange(currentCost: cost, start: start, end: end,
                                     history: history, calendar: calendar)

        activeDayTokens = summary.activeDays > 0
            ? Double(summary.tokens) / Double(summary.activeDays) : nil
        activeDayCost = summary.activeDays > 0
            ? cost.map { $0 / Double(summary.activeDays) } : nil

        let mix = summary.tokenBreakdown
        let inputTokens = Double(mix.input) + Double(mix.cacheRead) + Double(mix.cacheWrite)
        cachedInputShare = inputTokens > 0 ? Double(mix.cacheRead) / inputTokens : nil
        let pricedCacheTokens = summary.pricedCacheTokens ?? 0
        let cacheTokens = mix.cacheRead + mix.cacheWrite
        if cacheTokens > 0 {
            cacheReadSavingsUSD = pricedCacheTokens > 0 ? summary.knownCacheSavingsUsd : nil
        } else {
            cacheReadSavingsUSD = summary.tokens > 0 ? 0 : nil
        }
        cacheReadSavingsPartial = cacheReadSavingsUSD != nil && pricedCacheTokens < cacheTokens

        let generatedOutput = mix.output + mix.reasoning
        reasoningShare = generatedOutput > 0
            ? Double(mix.reasoning) / Double(generatedOutput) : nil
        reasoningTokens = mix.reasoning
        visibleOutputTokens = mix.output

        let sample = summary.measuredRequests()
        requestCount = sample?.requests
        requestCoveragePartial = sample.map { $0.records < summary.recordCount } ?? false
        tokensPerRequest = sample.map { Double($0.tokens) / Double($0.requests) }
        costPerRequest = sample.flatMap { measured in measured.estimatedCostUsd.map { $0 / Double(measured.requests) } }

        if requestCount != nil {
            let daily = datedHistory.compactMap { row -> DesktopRequestDay? in
                guard Self.contains(row.date, from: start, through: end),
                      let daySample = row.summary.measuredRequests() else { return nil }
                return DesktopRequestDay(date: row.date, key: row.key,
                                         averageTokens: Double(daySample.tokens) / Double(daySample.requests))
            }.sorted { $0.date < $1.date }
            dailyTokensPerRequest = daily.count >= 2 ? daily : []
        } else {
            dailyTokensPerRequest = []
        }

        let modelRows: [(key: String, tokens: Int64)] = report.models.compactMap { row in
            guard row.summary.tokens > 0 else { return nil }
            return (key: row.key, tokens: row.summary.tokens)
        }
        let rankedModels = modelRows.sorted { left, right in
            if left.tokens != right.tokens { return left.tokens > right.tokens }
            return left.key < right.key
        }
        let modelTokenTotal = rankedModels.reduce(Int64(0)) { $0 + $1.tokens }
        let modelDenominator = Double(max(summary.tokens, modelTokenTotal))
        activeModelCount = rankedModels.count
        topModelShare = rankedModels.first.flatMap { modelDenominator > 0 ? Double($0.tokens) / modelDenominator : nil }
        topModels = modelDenominator > 0
            ? rankedModels.prefix(3).map { DesktopModelShare(model: $0.key, share: Double($0.tokens) / modelDenominator) }
            : []

        self.hourlyTokens = hourlyTokens.count == 24 ? hourlyTokens : Array(repeating: 0, count: 24)
        if summary.tokens > 0, hourlyTokens.count == 24 {
            var bestStart: Int?
            var bestTotal: Int64 = 0
            for hour in 0..<24 {
                let nextHour = (hour + 1) % 24
                let lastHour = (hour + 2) % 24
                let total = hourlyTokens[hour] + hourlyTokens[nextHour] + hourlyTokens[lastHour]
                if total > bestTotal {
                    bestStart = hour
                    bestTotal = total
                }
            }
            if let bestStart, bestTotal > 0 {
                peakWindowStart = bestStart
                peakWindowShare = Double(bestTotal) / Double(summary.tokens)
            } else {
                peakWindowStart = nil
                peakWindowShare = nil
            }
        } else {
            peakWindowStart = nil
            peakWindowShare = nil
        }

        var weekdayTotal: Int64 = 0
        var weekendTotal: Int64 = 0
        for row in datedHistory where Self.contains(row.date, from: start, through: end) {
            let weekday = calendar.component(.weekday, from: row.date)
            if weekday == 1 || weekday == 7 {
                weekendTotal += row.summary.tokens
            } else {
                weekdayTotal += row.summary.tokens
            }
        }
        let dayCounts = Self.weekdayAndWeekendCounts(from: start, through: end, calendar: calendar)
        let weekdayDays = dayCounts.weekdays
        let weekendDays = dayCounts.weekend
        weekdayAverageDays = weekdayDays
        weekendAverageDays = weekendDays
        weekdayAverageTokens = weekdayDays > 0 ? Double(weekdayTotal) / Double(weekdayDays) : nil
        weekendAverageTokens = weekendDays > 0 ? Double(weekendTotal) / Double(weekendDays) : nil
        if let weekdayAverageTokens, let weekendAverageTokens, weekendAverageTokens > 0 {
            weekdayToWeekendRatio = weekdayAverageTokens / weekendAverageTokens
        } else {
            weekdayToWeekendRatio = nil
        }
    }

    private static func recentDays(ending end: Date, starting start: Date, limit: Int,
                                   summaries: [String: UsageSummary], calendar: Calendar) -> [InsightDay] {
        (0..<limit).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: end), day >= start else { return nil }
            let key = Localization.dayKey(day, timeZone: calendar.timeZone)
            guard let summary = summaries[key] else { return InsightDay(key: key, tokens: 0, cost: 0) }
            return InsightDay(key: key, tokens: summary.tokens, cost: completeCost(summary))
        }
    }

    private static func completeCost(_ summary: UsageSummary) -> Double? {
        guard summary.costStatus == "complete", summary.unpricedTokens == 0,
              (summary.partialDays ?? 0) == 0 else { return nil }
        return summary.knownEstimatedCostUsd
    }

    private static func inclusiveDayCount(from start: Date?, through end: Date?, calendar: Calendar) -> Int {
        guard let start, let end, start <= end,
              let difference = calendar.dateComponents([.day], from: start, to: end).day else { return 0 }
        return difference + 1
    }

    private static func contains(_ date: Date, from start: Date?, through end: Date?) -> Bool {
        guard let start, let end else { return false }
        return date >= start && date <= end
    }

    private static func weekdayAndWeekendCounts(from start: Date?, through end: Date?,
                                                 calendar: Calendar) -> (weekdays: Int, weekend: Int) {
        guard let start, let end, start <= end else { return (0, 0) }
        let totalDays = inclusiveDayCount(from: start, through: end, calendar: calendar)
        let completeWeeks = totalDays / 7
        let remainder = totalDays % 7
        var weekdays = completeWeeks * 5
        var weekend = completeWeeks * 2
        let firstWeekday = calendar.component(.weekday, from: start)
        for offset in 0..<remainder {
            let weekday = (firstWeekday - 1 + offset) % 7 + 1
            if weekday == 1 || weekday == 7 { weekend += 1 } else { weekdays += 1 }
        }
        return (weekdays, weekend)
    }

    private static func costChange(currentCost: Double?, start: Date?, end: Date?,
                                   history: [UsageGroup], calendar: Calendar) -> Double? {
        guard let currentCost, let start, let end, start <= end,
              let dayCount = calendar.dateComponents([.day], from: start, to: end).day,
              dayCount >= 1,
              let previousStart = calendar.date(byAdding: .day, value: -dayCount - 1, to: start),
              let previousEnd = calendar.date(byAdding: .day, value: -1, to: start),
              let coverageStart = history.compactMap({ Localization.date($0.key, timeZone: calendar.timeZone) }).min(),
              previousStart >= coverageStart else { return nil }

        let previousStartKey = Localization.dayKey(previousStart, timeZone: calendar.timeZone)
        let previousEndKey = Localization.dayKey(previousEnd, timeZone: calendar.timeZone)
        let previous = history.filter { $0.key >= previousStartKey && $0.key <= previousEndKey }
        guard previous.allSatisfy({ completeCost($0.summary) != nil }) else { return nil }
        let previousCost = previous.compactMap { completeCost($0.summary) }.reduce(0, +)
        guard previousCost > 0 else { return nil }
        return (currentCost - previousCost) / previousCost
    }

    private static func streak(history: [(key: String, date: Date, summary: UsageSummary)],
                               through end: Date?, calendar: Calendar) -> (current: Int, longest: Int) {
        guard let end else { return (0, 0) }
        let endKey = Localization.dayKey(end, timeZone: calendar.timeZone)
        let activeDates = history.filter { $0.key <= endKey && $0.summary.tokens > 0 }
            .map(\.date).sorted()
        var current = 0
        var longest = 0
        var previous: Date?
        for date in activeDates {
            let consecutive = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == date
            current = consecutive ? current + 1 : 1
            longest = max(longest, current)
            previous = date
        }
        let endsOnSelectedDay = previous.map { Localization.dayKey($0, timeZone: calendar.timeZone) == endKey } ?? false
        if !endsOnSelectedDay { current = 0 }
        return (current, longest)
    }
}
