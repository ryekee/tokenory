// [INPUT]: Effective daily ledger aggregates in Beijing reporting dates.
// [OUTPUT]: Calendar cells, insights, habits and aligned model history with optional costs and a padded stacked peak. Model totals are computed once before ranking.
// [POS]: Pure presentation data; totals remain raw when averages or order change.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

enum UsageMetric: String, CaseIterable {
    case tokens, cost
    var title: String { L(self == .tokens ? "usage.tokens" : "history.cost") }
}

struct ActivityDay: Identifiable {
    let date: Date
    let key: String
    let summary: UsageSummary?
    var id: String { key }
    var tokens: Int64 { summary?.tokens ?? 0 }
    var cost: Double? { summary?.knownEstimatedCostUsd ?? (tokens == 0 ? 0 : nil) }
    static var labelStyle: Date.FormatStyle {
        let calendar = Localization.reportingCalendar
        return Date.FormatStyle(date: .abbreviated, time: .omitted, locale: calendar.locale ?? Localization.locale,
                                calendar: calendar, timeZone: calendar.timeZone)
    }
    var label: String { date.formatted(Self.labelStyle) }
}

struct UsageActivity {
    let days: [ActivityDay]
    let leadingDays: Int
    let weekdayTokens: [Int64]
    var activeDays: Int { days.filter { $0.tokens > 0 }.count }
    var streak: (current: Int, longest: Int) {
        var current = 0
        var longest = 0
        for day in days {
            current = day.tokens > 0 ? current + 1 : 0
            longest = max(longest, current)
        }
        return (current, longest)
    }
    var averageActiveDayTokens: Double? {
        let active = days.filter { $0.tokens > 0 }
        guard !active.isEmpty else { return nil }
        return active.reduce(0.0) { $0 + Double($1.tokens) } / Double(active.count)
    }
    var peak: ActivityDay? { days.filter { $0.tokens > 0 }.max { $0.tokens < $1.tokens } }
    var topWeekday: Int? {
        guard let highest = weekdayTokens.max(), highest > 0 else { return nil }
        return weekdayTokens.firstIndex(of: highest)
    }
    init(report: ActivityReport) {
        let calendar = Localization.reportingCalendar
        let lookup = Dictionary(uniqueKeysWithValues: report.daily.map { ($0.key, $0.summary) })
        guard let start = Localization.date(report.from), let end = Localization.date(report.to) else {
            days = []; leadingDays = 0; weekdayTokens = Array(repeating: 0, count: 7); return
        }
        let count = calendar.dateComponents([.day], from: start, to: end).day! + 1
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
        days = (0..<max(0, count)).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let key = formatter.string(from: date)
            return ActivityDay(date: date, key: key, summary: lookup[key])
        }
        leadingDays = (calendar.component(.weekday, from: start) + 5) % 7
        var weekdays = Array(repeating: Int64(0), count: 7)
        for day in days { weekdays[(calendar.component(.weekday, from: day.date) + 5) % 7] += day.tokens }
        weekdayTokens = weekdays
    }
    static func dayKey(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Localization.reportingCalendar.timeZone; f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

struct OverviewInsights {
    let activeDayTokens: Int64?
    let activeDayCost: Double?
    let cachedInputShare: Double?
    let costPerMillion: Double?
    let monthlyPace: Double?
    let periodDays: Int?

    init(summary: UsageSummary, filter: UsageFilter, calendar: Calendar, now: Date = .now) {
        activeDayTokens = summary.activeDays > 0 ? Int64(exactly: (Double(summary.tokens) / Double(summary.activeDays)).rounded()) : nil
        let mix = summary.tokenBreakdown
        let inputTokens = Double(mix.input) + Double(mix.cacheRead) + Double(mix.cacheWrite)
        cachedInputShare = inputTokens > 0 ? Double(mix.cacheRead) / inputTokens : nil
        let completeCost = summary.costStatus == "complete" && summary.unpricedTokens == 0 && (summary.partialDays ?? 0) == 0
            ? summary.knownEstimatedCostUsd : nil
        activeDayCost = summary.activeDays > 0 ? completeCost.map { $0 / Double(summary.activeDays) } : nil
        costPerMillion = summary.tokens > 0 ? completeCost.map { $0 / Double(summary.tokens) * 1_000_000 } : nil
        if let from = filter.from.flatMap({ Localization.date($0, timeZone: calendar.timeZone) }),
           let to = filter.to.flatMap({ Localization.date($0, timeZone: calendar.timeZone) }),
           let days = calendar.dateComponents([.day], from: from, to: min(to, calendar.startOfDay(for: now))).day,
           days >= 1 {
            periodDays = days + 1
            monthlyPace = completeCost.map { $0 / Double(days + 1) * 30 }
        } else {
            periodDays = nil
            monthlyPace = nil
        }
    }
}

struct HistorySeries: Identifiable {
    let client: String
    let model: String
    let shade: Int
    let values: [Double?]
    let rawValues: [Double?]
    let total: Double?
    var id: String { client + "\u{0}" + model }
}

struct UsageHistory {
    let days: [ActivityDay]
    let series: [HistorySeries]
    let maximum: Double
    let total: Double?
    let unpricedTokens: Int64
    let metric: UsageMetric
    let average: Bool

    init(report: ActivityReport, metric: UsageMetric, average: Bool, client: String? = nil, newestFirst: Bool = false, calendarDays preparedDays: [ActivityDay]? = nil) {
        self.metric = metric; self.average = average
        let calendarDays = preparedDays ?? UsageActivity(report: report).days
        let dayIndices = Dictionary(uniqueKeysWithValues: calendarDays.enumerated().map { ($0.element.key, $0.offset) })
        let rows = client.map { client in report.modelDays.filter { $0.client == client } } ?? report.modelDays
        let grouped = Dictionary(grouping: rows, by: { $0.client + "\u{0}" + $0.model })
        let ranked = grouped.map { key, group in
            (key: key, group: group, client: group[0].client, tokens: group.reduce(Int64(0)) { $0 + $1.summary.tokens })
        }.sorted { a, b in
            if a.client != b.client { return a.client < b.client }
            return a.tokens == b.tokens ? a.key < b.key : a.tokens > b.tokens
        }
        var shades: [String: Int] = [:]
        series = ranked.map { entry in
            let group = entry.group, first = group[0]
            var raw = Array<Double?>(repeating: 0, count: calendarDays.count)
            for row in group {
                guard let index = dayIndices[row.date] else { continue }
                let summary = row.summary
                raw[index] = metric == .tokens ? Double(summary.tokens)
                    : summary.knownEstimatedCostUsd ?? (summary.tokens == 0 ? 0 : nil)
            }
            let values = average ? Self.trailingAverage(raw) : raw
            let shade = shades[first.client, default: 0]; shades[first.client] = shade + 1
            return HistorySeries(client: first.client, model: first.model, shade: shade,
                                 values: newestFirst ? Array(values.reversed()) : values,
                                 rawValues: newestFirst ? Array(raw.reversed()) : raw,
                                 total: raw.contains(where: { $0 != nil }) ? raw.compactMap { $0 }.reduce(0, +) : nil)
        }
        days = newestFirst ? Array(calendarDays.reversed()) : calendarDays
        let costs = rows.compactMap(\.summary.knownEstimatedCostUsd)
        total = metric == .tokens ? Double(rows.reduce(Int64(0)) { $0 + $1.summary.tokens })
            : rows.isEmpty ? 0 : costs.isEmpty ? nil : costs.reduce(0, +)
        unpricedTokens = rows.reduce(0) { $0 + $1.summary.unpricedTokens }
        let plottedSeries = series
        let peak = calendarDays.indices.reduce(0.0) { peak, index in
            max(peak, plottedSeries.reduce(0.0) { $0 + ($1.values[index] ?? 0) })
        }
        maximum = peak * 1.08
    }

    static func trailingAverage(_ values: [Double?], window: Int = 30) -> [Double?] {
        var sum = 0.0, unknown = 0
        return values.enumerated().map { index, value in
            if let value { sum += value } else { unknown += 1 }
            if index >= window {
                if let old = values[index - window] { sum -= old } else { unknown -= 1 }
            }
            return unknown > 0 ? nil : sum / Double(min(window, index + 1))
        }
    }
}
