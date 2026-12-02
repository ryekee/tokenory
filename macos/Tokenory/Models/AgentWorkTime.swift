// [INPUT]: Overview date filters and tool totals aggregated by the local worker.
// [OUTPUT]: A half-open reporting window, localized elapsed times and per-tool work time.
// [POS]: Desktop work-time IPC and date-range projection.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

struct AgentWorkQuery: Encodable, Hashable {
    let byTool = true
    let fromMs: Int64?
    let toMs: Int64?
    let client: String?
    let model: String?
    let provider: String?

    init(filter: UsageFilter, calendar: Calendar) {
        func start(_ day: String) -> Date? { Localization.date(day, timeZone: calendar.timeZone) }
        func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
        fromMs = filter.from.flatMap(start).map(milliseconds)
        toMs = filter.to.flatMap(start).flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }.map(milliseconds)
        client = filter.client
        model = filter.model
        provider = filter.provider
    }
}

struct AgentWorkReport: Decodable, Sendable {
    let totalMs: Int64
    let tools: [Tool]

    struct Tool: Decodable, Identifiable, Equatable, Sendable {
        let client: String
        let workMs: Int64
        var id: String { client }
    }

    static func duration(_ milliseconds: Int64) -> String {
        let duration = Duration.milliseconds(milliseconds)
        let units: Set<Duration.UnitsFormatStyle.Unit> = milliseconds < 1_000 ? [.milliseconds]
            : milliseconds < 3_600_000 ? [.minutes, .seconds] : [.hours, .minutes]
        return duration.formatted(.units(allowed: units, width: .abbreviated,
                                          fractionalPart: .hide(rounded: .down)).locale(Localization.locale))
    }
}

struct AgentWorkHistoryQuery: Encodable, Hashable {
    let client: String?
    let model: String?
    let provider: String?
    let timeZone: String
    let utcOffsetSeconds: Int

    init(filter: UsageFilter, timeZone: TimeZone) {
        client = filter.client
        model = filter.model
        provider = filter.provider
        self.timeZone = timeZone.identifier
        utcOffsetSeconds = timeZone.secondsFromGMT()
    }
}

struct AgentWorkHistory: Decodable, Sendable {
    private struct ToolDays: Sendable {
        let client: String
        let days: [String]
        let totals: [Int64]

        func work(from start: String?, through end: String?) -> Int64 {
            let first = start.map { day in boundary { $0 >= day } } ?? 0
            let last = end.map { day in boundary { $0 > day } } ?? days.count
            return last > first ? totals[last] - totals[first] : 0
        }

        private func boundary(_ matches: (String) -> Bool) -> Int {
            var low = 0
            var high = days.count
            while low < high {
                let middle = low + (high - low) / 2
                if matches(days[middle]) { high = middle } else { low = middle + 1 }
            }
            return low
        }
    }

    private let tools: [ToolDays]

    init(from decoder: Decoder) throws {
        let daily = try decoder.singleValueContainer().decode([String: [String: Int64]].self)
        tools = daily.map { client, values in
            let ordered = values.sorted { $0.key < $1.key }
            var totals: [Int64] = [0]
            for entry in ordered { totals.append(totals[totals.count - 1] + entry.value) }
            return ToolDays(client: client, days: ordered.map(\.key), totals: totals)
        }
    }

    func report(from start: String?, through end: String?) -> AgentWorkReport {
        let rows = tools.compactMap { tool -> AgentWorkReport.Tool? in
            let work = tool.work(from: start, through: end)
            return work > 0 ? .init(client: tool.client, workMs: work) : nil
        }.sorted { lhs, rhs in
            lhs.workMs == rhs.workMs ? lhs.client < rhs.client : lhs.workMs > rhs.workMs
        }
        return AgentWorkReport(totalMs: rows.reduce(0) { $0 + $1.workMs }, tools: rows)
    }
}
