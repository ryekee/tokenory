// [INPUT]: Overview date filters and tool totals aggregated by the local worker.
// [OUTPUT]: A half-open reporting window, localized elapsed times and per-tool work time.
// [POS]: Desktop-only Agent work-time wire contract.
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
