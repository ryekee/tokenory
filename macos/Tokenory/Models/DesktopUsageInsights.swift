// [INPUT]: Selected report with hourly samples, filtered daily history, reporting calendar and date range.
// [OUTPUT]: 30-day pace, next-month forecast against the last full month, trailing rhythm and request sizes.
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

struct InsightCostDay: Sendable {
    let key: String
    let cost: Double?
    let projected: Bool
}

struct NextMonthForecast: Sendable {
    struct CostComparison: Sendable {
        let month: Date
        let cost: Double
        let change: Double?
    }

    let month: Date
    let cutoff: Date
    let historyDays: Int
    let requests: Int64?
    let tokens: Int64
    let cost: Double?
    let comparison: CostComparison?
    let days: [InsightDay]
}

struct InsightRequestHour: Sendable {
    let start: Date
    let averageTokens: Double?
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
    static let projectionDays = 30

    let streakDays: [InsightDay]
    let recentPeriodDays: [InsightDay]
    let streakCurrent: Int
    let streakLongest: Int
    let monthlyPace: Double?
    let monthlyCostDays: [InsightCostDay]
    let nextMonthForecast: NextMonthForecast?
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
    let hourlyTokensPerRequest: [InsightRequestHour]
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
        let firstDay = datedHistory.map(\.date).min()
        if let end, let firstDay, firstDay <= end {
            streakDays = Self.recentDays(ending: end, starting: firstDay, limit: 14,
                                         summaries: summaries, calendar: calendar)
        } else {
            streakDays = []
        }
        if let start, let end, start <= end {
            recentPeriodDays = Self.recentDays(ending: end, starting: start, limit: Self.projectionDays,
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
            let patterns = Self.weeklyPatterns(ending: end, today: today, firstDay: firstDay ?? start,
                                               selectionStart: start, summaries: summaries, calendar: calendar)
            nextMonthForecast = Self.forecast(ending: end, today: today, firstDay: firstDay,
                                              summaries: summaries, pattern: patterns.tokens, calendar: calendar)
            periodDays = dayCount
            let average = cost.map { $0 / Double(dayCount) }
            monthlyPace = dayCount == Self.projectionDays ? cost : average.map { $0 * Double(Self.projectionDays) }
            var bars = recentPeriodDays.map {
                InsightCostDay(key: $0.key, cost: dayCount == 1 ? cost : $0.cost, projected: false)
            }
            if let average, dayCount < Self.projectionDays,
               let next = calendar.date(byAdding: .day, value: 1, to: end) {
                bars += Self.projection(starting: next, count: Self.projectionDays - dayCount,
                                        pattern: patterns.cost, calendar: calendar).map {
                    InsightCostDay(key: $0.key, cost: average * $0.weight, projected: true)
                }
            }
            monthlyCostDays = bars
        } else {
            nextMonthForecast = nil
            periodDays = nil
            monthlyPace = nil
            monthlyCostDays = []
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

        if dayCount == 1, let start, let tokensPerRequest {
            // Reuse the trend's real hour boundaries, including 23- and 25-hour days.
            let hours: [InsightRequestHour] = report.hourly == nil ? [] : UsageTrend(
                report: report, filter: filter, now: now, timeZone: calendar.timeZone
            ).points.map { point in
                let measured = point.isFuture ? nil : point.summary?.measuredRequests()
                return InsightRequestHour(start: point.start, averageTokens: measured.map {
                    Double($0.tokens) / Double($0.requests)
                })
            }
            if hours.contains(where: { $0.averageTokens != nil }) {
                hourlyTokensPerRequest = hours
                dailyTokensPerRequest = []
            } else {
                hourlyTokensPerRequest = []
                dailyTokensPerRequest = [.init(date: start, key: Localization.dayKey(start, timeZone: calendar.timeZone),
                                               averageTokens: tokensPerRequest)]
            }
        } else if requestCount != nil {
            hourlyTokensPerRequest = []
            dailyTokensPerRequest = datedHistory.compactMap { row -> DesktopRequestDay? in
                guard Self.contains(row.date, from: start, through: end),
                      let daySample = row.summary.measuredRequests() else { return nil }
                return DesktopRequestDay(date: row.date, key: row.key,
                                         averageTokens: Double(daySample.tokens) / Double(daySample.requests))
            }.sorted { $0.date < $1.date }
        } else {
            dailyTokensPerRequest = []
            hourlyTokensPerRequest = []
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
        // The selection fixes the end of the week. Inactive calendar days still count.
        if let end, dayCount > 0 {
            for offset in 0..<7 {
                guard let date = calendar.date(byAdding: .day, value: -offset, to: end) else { continue }
                let tokens = summaries[Localization.dayKey(date, timeZone: calendar.timeZone)]?.tokens ?? 0
                let weekday = calendar.component(.weekday, from: date)
                if weekday == 1 || weekday == 7 { weekendTotal += tokens }
                else { weekdayTotal += tokens }
            }
        }
        weekdayAverageDays = dayCount > 0 ? 5 : 0
        weekendAverageDays = dayCount > 0 ? 2 : 0
        weekdayAverageTokens = dayCount > 0 ? Double(weekdayTotal) / 5 : nil
        weekendAverageTokens = dayCount > 0 ? Double(weekendTotal) / 2 : nil
        if let weekdayAverageTokens, let weekendAverageTokens, weekendAverageTokens > 0 {
            weekdayToWeekendRatio = weekdayAverageTokens / weekendAverageTokens
        } else {
            weekdayToWeekendRatio = nil
        }
    }

    private struct ForecastWindow {
        var days = 0
        var tokens = 0.0
        var requests: Double? = 0
        var cost: Double? = 0

        mutating func append(_ row: UsageSummary?) {
            days += 1
            guard let row, row.recordCount > 0 || row.tokens > 0 else { return }
            tokens += Double(row.tokens)
            let sample = row.measuredRequests()
            // A missing price on a zero-token request can be invisible in the token total.
            if let sample, sample.estimatedCostUsd == nil { cost = nil }
            if let sample, sample.records == row.recordCount, sample.tokens == row.tokens {
                requests = requests.map { $0 + Double(sample.requests) }
            } else {
                requests = nil
            }
            cost = cost.flatMap { sum in completeCost(row).map { sum + $0 } }
        }
    }

    // The selected end determines the target month. Only completed days inform the rate,
    // even on the first day of a new month. Gaps after the first known day count as idle days.
    private static func forecast(ending end: Date, today: Date, firstDay: Date?,
                                 summaries: [String: UsageSummary], pattern: [Double],
                                 calendar: Calendar) -> NextMonthForecast? {
        guard let firstDay, let cutoff = calendar.date(byAdding: .day, value: end == today ? -1 : 0, to: end),
              let month = calendar.dateInterval(of: .month, for: end)?.end,
              let length = calendar.range(of: .day, in: .month, for: month)?.count else { return nil }
        var week = ForecastWindow()
        var history = ForecastWindow()
        for offset in 0..<28 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: cutoff), day >= firstDay else { break }
            let row = summaries[Localization.dayKey(day, timeZone: calendar.timeZone)]
            guard (row?.partialDays ?? 0) == 0 else { break }
            history.append(row)
            if history.days == 7 { week = history }
        }
        guard week.tokens > 0 else { return nil }

        func blendedDaily(_ recent: Double, _ total: Double) -> Double {
            (recent / 7 + total / Double(history.days)) / 2
        }
        let days = Double(length)
        let projectedRequests: Int64?
        let tokens: Double
        let cost: Double?
        if let recent = week.requests, let total = history.requests, recent > 0 {
            let requests = blendedDaily(recent, total) * days
            guard let rounded = Int64(exactly: requests.rounded()) else { return nil }
            projectedRequests = rounded
            tokens = requests * (week.tokens / recent)
            cost = week.cost.map { requests * ($0 / recent) }
        } else {
            // Partial request samples cannot be scaled to the whole ledger.
            projectedRequests = nil
            tokens = blendedDaily(week.tokens, history.tokens) * days
            cost = week.cost.flatMap { recent in history.cost.map { blendedDaily(recent, $0) * days } }
        }
        guard let roundedTokens = Int64(exactly: tokens.rounded()) else { return nil }
        // Round cumulative totals so integer bars add up to the exact displayed projection.
        let distribution = projection(starting: month, count: length, pattern: pattern, calendar: calendar)
        var cumulative = 0.0
        var allocated: Int64 = 0
        var bars: [InsightDay] = []
        for (index, day) in distribution.enumerated() {
            cumulative += day.weight / days
            let subtotal = index == length - 1 ? roundedTokens : Int64((Double(roundedTokens) * cumulative).rounded())
            bars.append(InsightDay(key: day.key, tokens: subtotal - allocated, cost: cost.map { $0 * day.weight / days }))
            allocated = subtotal
        }
        let comparison = cost.flatMap {
            monthComparison(forecast: $0, through: cutoff, firstDay: firstDay, summaries: summaries, calendar: calendar)
        }
        return NextMonthForecast(month: month, cutoff: cutoff, historyDays: history.days, requests: projectedRequests,
                                 tokens: roundedTokens, cost: cost, comparison: comparison, days: bars)
    }

    private static func monthComparison(forecast: Double, through cutoff: Date, firstDay: Date,
                                        summaries: [String: UsageSummary], calendar: Calendar) -> NextMonthForecast.CostComparison? {
        // The day after a completed month-end belongs to the next month. A live month-end
        // is still in progress, so the forecast cutoff stays on the day before it.
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: cutoff),
              let boundary = calendar.dateInterval(of: .month, for: nextDay)?.start,
              let start = calendar.date(byAdding: .month, value: -1, to: boundary), firstDay <= start,
              let length = calendar.range(of: .day, in: .month, for: start)?.count else { return nil }

        var baseline = ForecastWindow()
        for offset in 0..<length {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            let row = summaries[Localization.dayKey(date, timeZone: calendar.timeZone)]
            guard (row?.partialDays ?? 0) == 0 else { return nil }
            baseline.append(row)
        }
        guard let cost = baseline.cost else { return nil }
        return .init(month: start, cost: cost, change: cost > 0 ? (forecast - cost) / cost : nil)
    }

    // Normalize over the target dates so the weekday mix never changes either card's total.
    private static func projection(starting start: Date, count: Int, pattern: [Double],
                                   calendar: Calendar) -> [(key: String, weight: Double)] {
        let dates = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let weights = dates.map { pattern[calendar.component(.weekday, from: $0) - 1] }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return [] }
        return zip(dates, weights).map { date, weight in
            (Localization.dayKey(date, timeZone: calendar.timeZone), weight * Double(count) / sum)
        }
    }

    private static func weeklyPatterns(ending end: Date, today: Date, firstDay: Date, selectionStart: Date,
                                       summaries: [String: UsageSummary], calendar: Calendar) -> (cost: [Double], tokens: [Double]) {
        // Start with an equal allocation. Even with all 12 weeks, history accounts for
        // only half of the pattern. One unusually expensive week gets no extra votes.
        let weeks = 12
        var cost = Array(repeating: Double(weeks), count: 7)
        var tokens = cost
        func addWeek(_ values: [Double], starting first: Int, to weights: inout [Double]) {
            let total = values.reduce(0, +)
            guard values.count == 7, total > 0 else { return }
            var daily = Array(repeating: 0.0, count: 7)
            for (index, value) in values.enumerated() {
                daily[(first + index) % 7] = value / total * 7
            }
            let weekday = daily[1...5].reduce(0, +) / 5
            let weekend = (daily[0] + daily[6]) / 2
            for index in daily.indices {
                let group = index == 0 || index == 6 ? weekend : weekday
                weights[index] += 0.75 * group + 0.25 * daily[index]
            }
        }
        let skipToday = end == today ? 1 : 0
        for week in 0..<weeks {
            let offset = skipToday + 7 * week
            guard let last = calendar.date(byAdding: .day, value: -offset, to: end),
                  let start = calendar.date(byAdding: .day, value: -6, to: last),
                  start >= min(firstDay, selectionStart) else { break }
            let days = recentDays(ending: last, starting: start, limit: 7, summaries: summaries, calendar: calendar)
            let first = calendar.component(.weekday, from: start) - 1
            addWeek(days.compactMap(\.cost), starting: first, to: &cost)
            // Price gaps must not erase measured usage or change the blue chart.
            if start >= firstDay, days.allSatisfy({ (summaries[$0.key]?.partialDays ?? 0) == 0 }) {
                addWeek(days.map { Double($0.tokens) }, starting: first, to: &tokens)
            }
        }
        return (cost, tokens)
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
