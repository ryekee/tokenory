// [INPUT]: Per-device yearly recap payloads from the Rust worker or CloudKit, authorized device usage snapshots, plus optional bundled industry chronicles.
// [OUTPUT]: Wire-compatible annual recap models, Beijing-year snapshot fallback, device selection and deterministic multi-Mac aggregation, crown spans, chronicle matching, dynamic persona, and graceful-degradation flags.
// [POS]: Multi-year annual recap domain boundary shared by IPC, CloudKit sync, and upcoming recap UI views.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

// MARK: - Wire Contract (matches cli/tokenory/src/annual_recap.rs)

struct AvailableRecapYearsResponse: Codable, Sendable, Equatable {
    let years: [Int]
}

struct AnnualRecapDevicePayload: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let year: Int
    var revision: Int64
    let timezone: String
    let dateMin: String?
    let dateMax: String?
    let activeDays: Int
    let totalTokens: Int64
    let totalInput: Int64
    let totalOutput: Int64
    let totalCacheRead: Int64
    let totalCacheWrite: Int64
    let totalReasoning: Int64
    let totalCostUsd: Double
    let unpricedTokens: Int64
    let cacheSavingsUsd: Double
    let pricedCacheTokens: Int64
    let totalRequests: Int64
    let totalAgentWorkMs: Int64
    let dailyTokens: [String: Int64]
    let dailyCostUsd: [String: Double]
    let dailyAgentWorkMs: [String: Int64]
    let months: [AnnualRecapMonth]
    let clients: [AnnualRecapClient]
    let models: [AnnualRecapModel]
    let hourlyTokens: [Int64]
    let hourlyHumanStarts: [Int64]
    let weekdayTokens: [Int64]
    let effortCounts: [String: Int64]
    let speedTokens: [String: Int64]
    let totalTurns: Int64
    let totalToolCalls: Int64
    let peakDays: [AnnualRecapPeakDay]
    let topHumanNights: [AnnualRecapHumanNight]
    let topAutoRuns: [AnnualRecapAutoRun]
    var subagents: AnnualRecapSubagents
    var isFallback: Bool? = nil
}

struct AnnualRecapMonth: Codable, Sendable, Equatable, Identifiable {
    let month: String
    let tokens: Int64
    let costUsd: Double
    let topClient: String?
    let clientTokens: [String: Int64]
    let topModel: String?
    let topModelTokens: Int64
    let modelTokens: [String: Int64]
    let speedTokens: [String: Int64]
    let effortCounts: [String: Int64]
    let turns: Int64
    let totalToolCalls: Int64
    let codexSubagents: Int64
    let antigravitySubagents: Int64
    let claudeSubagents: Int64

    var id: String { month }
    var totalSubagents: Int64 { codexSubagents + antigravitySubagents + claudeSubagents }
    var avgToolCalls: Double { turns > 0 ? Double(totalToolCalls) / Double(turns) : 0 }
}

struct AnnualRecapClient: Codable, Sendable, Equatable, Identifiable {
    let client: String
    let tokens: Int64
    let costUsd: Double
    let activeDays: Int
    let firstDate: String?
    let lastDate: String?

    var id: String { client }
}

struct AnnualRecapModel: Codable, Sendable, Equatable, Identifiable {
    let model: String
    let provider: String
    let tokens: Int64
    let costUsd: Double
    let activeDays: Int
    let firstDate: String?
    let lastDate: String?

    var id: String { model }
}

struct AnnualRecapPeakDay: Codable, Sendable, Equatable, Identifiable {
    let date: String
    let tokens: Int64
    let costUsd: Double
    let topClient: String?
    let topModel: String?

    var id: String { date }
}

struct AnnualRecapHumanNight: Codable, Sendable, Equatable, Identifiable {
    let date: String
    let hour: Int
    let client: String
    let tokens: Int64
    let turns: Int64

    var id: String { "\(date)-\(hour)-\(client)" }
}

struct AnnualRecapAutoRun: Codable, Sendable, Equatable, Identifiable {
    let date: String
    let hour: Int
    let client: String
    let model: String?
    let tokens: Int64
    let toolCalls: Int64
    let durationMs: Int64

    var id: String { "\(date)-\(hour)-\(client)-\(model ?? "")-\(tokens)" }
}

struct AnnualRecapSubagents: Codable, Sendable, Equatable {
    static let empty = AnnualRecapSubagents(
        total: 0,
        codexTotal: 0,
        codexMaxDepth: 0,
        codexTopNames: [:],
        codexPeakDay: nil,
        codexPeakCount: 0,
        antigravityTotal: 0,
        antigravityTopNames: [:],
        claudeTotal: 0
    )

    let total: Int64
    let codexTotal: Int64
    let codexMaxDepth: Int
    var codexTopNames: [String: Int64]
    let codexPeakDay: String?
    let codexPeakCount: Int64
    let antigravityTotal: Int64
    var antigravityTopNames: [String: Int64]
    let claudeTotal: Int64
    // Older archives only have a peak, so a missing series must not be treated as zero.
    var codexDailyCounts: [String: Int64]? = nil

    static func combinedPeak(_ devices: [Self]) -> (day: String?, count: Int64, daily: [String: Int64]?) {
        let active = devices.filter { $0.codexTotal > 0 }
        guard active.allSatisfy({ $0.codexDailyCounts != nil }) else {
            // A common peak is exact even without the daily series.
            guard let day = active.first?.codexPeakDay,
                  active.allSatisfy({ $0.codexPeakDay == day }) else { return (nil, 0, nil) }
            return (day, active.reduce(0) { $0 + $1.codexPeakCount }, nil)
        }
        var daily: [String: Int64] = [:]
        for device in active {
            for (day, count) in device.codexDailyCounts ?? [:] { daily[day, default: 0] += count }
        }
        let peak = daily.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
        return (peak?.key, peak?.value ?? 0, daily)
    }
}

// MARK: - Fallback from Legacy DeviceUsageSnapshot

extension AnnualRecapDevicePayload {
    /// Returns all calendar years present in a `DeviceUsageSnapshot` (sorted descending).
    static func availableYears(in snapshot: DeviceUsageSnapshot) -> [Int] {
        guard snapshot.timezone == DeviceUsageSnapshot.reportingTimezone else { return [] }
        var years: Set<Int> = []
        for bucket in snapshot.buckets where bucket.summary.tokens > 0 || bucket.summary.recordCount > 0 {
            if let year = Int(bucket.date.prefix(4)) {
                years.insert(year)
            }
        }
        return years.sorted(by: >)
    }

    /// Synthesizes a baseline annual recap payload when a Mac has not uploaded a dedicated annual recap archive yet.
    static func fallbackFromSnapshot(_ snapshot: DeviceUsageSnapshot, year: Int) -> AnnualRecapDevicePayload? {
        guard snapshot.timezone == DeviceUsageSnapshot.reportingTimezone else { return nil }
        let prefix = String(format: "%04d-", year)

        let yearStart = "\(prefix)01-01"
        let yearEnd = "\(prefix)12-31"

        var totalTokens: Int64 = 0
        var totalInput: Int64 = 0
        var totalOutput: Int64 = 0
        var totalCacheRead: Int64 = 0
        var totalCacheWrite: Int64 = 0
        var totalReasoning: Int64 = 0
        var totalCostUsd: Double = 0
        var unpricedTokens: Int64 = 0
        var cacheSavingsUsd: Double = 0
        var pricedCacheTokens: Int64 = 0
        var totalRequests: Int64 = 0
        var totalRecords: Int64 = 0
        var totalAgentWorkMs: Int64 = 0

        var dailyTokens: [String: Int64] = [:]
        var dailyCostUsd: [String: Double] = [:]
        var dailyAgentWorkMs: [String: Int64] = [:]
        var dailyClientTokens: [String: [String: Int64]] = [:]
        var dailyModelTokens: [String: [String: Int64]] = [:]

        var hourlyTokens = Array(repeating: Int64(0), count: 24)
        let hourlyHumanStarts = Array(repeating: Int64(0), count: 24)
        var weekdayTokens = Array(repeating: Int64(0), count: 7)
        var speedTokens: [String: Int64] = [:]

        struct MonthAccum {
            var tokens: Int64 = 0
            var costUsd: Double = 0
            var clientTokens: [String: Int64] = [:]
            var modelTokens: [String: Int64] = [:]
            var speedTokens: [String: Int64] = [:]
            var codexSubagents: Int64 = 0
            var antigravitySubagents: Int64 = 0
            var claudeSubagents: Int64 = 0
        }
        var monthMap: [String: MonthAccum] = [:]

        struct EntityAccum {
            var provider: String = ""
            var tokens: Int64 = 0
            var costUsd: Double = 0
            var dates: Set<String> = []
            var firstDate: String?
            var lastDate: String?
        }
        var clientMap: [String: EntityAccum] = [:]
        var modelMap: [String: EntityAccum] = [:]

        for bucket in snapshot.buckets where bucket.date.hasPrefix(prefix) {
            let s = bucket.summary
            let reliableRequests = snapshot.completeRequestCountsOnly == true || s.recordCount <= 1

            totalTokens += s.tokens
            totalInput += s.tokenBreakdown.input
            totalOutput += s.tokenBreakdown.output
            totalCacheRead += s.tokenBreakdown.cacheRead
            totalCacheWrite += s.tokenBreakdown.cacheWrite
            totalReasoning += s.tokenBreakdown.reasoning
            unpricedTokens += s.unpricedTokens
            totalRecords += s.recordCount

            if let c = s.knownEstimatedCostUsd { totalCostUsd += c }
            if let savings = s.knownCacheSavingsUsd, let priced = s.pricedCacheTokens {
                cacheSavingsUsd += savings
                pricedCacheTokens += priced
            } else if let savings = bucket.cacheSavingsUSD {
                cacheSavingsUsd += savings
                pricedCacheTokens += s.tokenBreakdown.cacheRead + s.tokenBreakdown.cacheWrite
            }
            if reliableRequests, let req = s.requests {
                totalRequests += req
            }

            if let fast = s.fastTokens, fast > 0 {
                speedTokens["fast", default: 0] += fast
                let standard = max(0, s.tokens - fast)
                if standard > 0 { speedTokens["standard", default: 0] += standard }
            } else if s.tokens > 0 {
                speedTokens["standard", default: 0] += s.tokens
            }

            // Daily
            if s.tokens > 0 {
                dailyTokens[bucket.date, default: 0] += s.tokens
                dailyClientTokens[bucket.date, default: [:]][bucket.client, default: 0] += s.tokens
                dailyModelTokens[bucket.date, default: [:]][bucket.model, default: 0] += s.tokens
            }
            if let c = s.knownEstimatedCostUsd {
                dailyCostUsd[bucket.date, default: 0] += c
            }

            // Month ("YYYY-MM")
            if bucket.date.count >= 7 {
                let monthKey = String(bucket.date.prefix(7))
                var m = monthMap[monthKey, default: MonthAccum()]
                m.tokens += s.tokens
                if let c = s.knownEstimatedCostUsd { m.costUsd += c }
                if s.tokens > 0 {
                    m.clientTokens[bucket.client, default: 0] += s.tokens
                    m.modelTokens[bucket.model, default: 0] += s.tokens
                }
                if let fast = s.fastTokens, fast > 0 {
                    m.speedTokens["fast", default: 0] += fast
                    let standard = max(0, s.tokens - fast)
                    if standard > 0 { m.speedTokens["standard", default: 0] += standard }
                } else if s.tokens > 0 {
                    m.speedTokens["standard", default: 0] += s.tokens
                }
                monthMap[monthKey] = m
            }

            // Hourly
            if let hour = bucket.hour, (0..<24).contains(hour) {
                hourlyTokens[hour] += s.tokens
            }

            // Client
            var client = clientMap[bucket.client, default: EntityAccum()]
            client.tokens += s.tokens
            if let c = s.knownEstimatedCostUsd { client.costUsd += c }
            if s.tokens > 0 {
                client.dates.insert(bucket.date)
                client.firstDate = client.firstDate.map { min($0, bucket.date) } ?? bucket.date
                client.lastDate = client.lastDate.map { max($0, bucket.date) } ?? bucket.date
            }
            clientMap[bucket.client] = client

            // Model
            var model = modelMap[bucket.model, default: EntityAccum()]
            if model.provider.isEmpty { model.provider = bucket.provider }
            model.tokens += s.tokens
            if let c = s.knownEstimatedCostUsd { model.costUsd += c }
            if s.tokens > 0 {
                model.dates.insert(bucket.date)
                model.firstDate = model.firstDate.map { min($0, bucket.date) } ?? bucket.date
                model.lastDate = model.lastDate.map { max($0, bucket.date) } ?? bucket.date
            }
            modelMap[bucket.model] = model
        }

        guard totalTokens > 0 || totalRecords > 0 else { return nil }

        // Snapshot days are already in Beijing time. Resolve each day only once.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: DeviceUsageSnapshot.reportingTimezone)!
        for (day, tokens) in dailyTokens {
            let parts = day.split(separator: "-")
            guard parts.count == 3, let month = Int(parts[1]), let d = Int(parts[2]),
                  let instant = calendar.date(from: DateComponents(year: year, month: month, day: d)),
                  calendar.component(.month, from: instant) == month else { continue }
            weekdayTokens[(calendar.component(.weekday, from: instant) + 5) % 7] += tokens
        }

        // Agent work time
        if let workDays = snapshot.agentWorkDays {
            for work in workDays where work.date.hasPrefix(prefix) && work.workMs > 0 {
                totalAgentWorkMs += work.workMs
                dailyAgentWorkMs[work.date, default: 0] += work.workMs
            }
        }

        // Subagent starts
        func startMatchesYear(_ start: DeviceUsageSnapshot.StartCount) -> Bool {
            guard start.provider == nil && start.model == nil else { return false }
            let inDate = start.date >= yearStart && start.date <= yearEnd
            let inBefore = start.nearestBefore.map { $0 >= yearStart && $0 <= yearEnd } ?? false
            let inAfter = start.nearestAfter.map { $0 >= yearStart && $0 <= yearEnd } ?? false
            return inDate && (inBefore || inAfter)
        }

        var codexSubTotal: Int64 = 0
        var codexDayCounts: [String: Int64] = [:]
        for start in snapshot.subagentStarts where startMatchesYear(start) {
            codexSubTotal += start.count
            codexDayCounts[start.date, default: 0] += start.count
            if start.date.count >= 7 {
                monthMap[String(start.date.prefix(7)), default: MonthAccum()].codexSubagents += start.count
            }
        }
        var claudeSubTotal: Int64 = 0
        for start in snapshot.claudeSubagentStarts ?? [] where startMatchesYear(start) {
            claudeSubTotal += start.count
            if start.date.count >= 7 {
                monthMap[String(start.date.prefix(7)), default: MonthAccum()].claudeSubagents += start.count
            }
        }
        var agSubTotal: Int64 = 0
        for start in snapshot.antigravitySubagentStarts ?? [] where startMatchesYear(start) {
            if let client = start.client, client == "antigravity" || client == "antigravity-cli" {
                agSubTotal += start.count
                if start.date.count >= 7 {
                    monthMap[String(start.date.prefix(7)), default: MonthAccum()].antigravitySubagents += start.count
                }
            }
        }

        let topCodexDay = codexDayCounts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
        let subagents = AnnualRecapSubagents(
            total: codexSubTotal + agSubTotal + claudeSubTotal,
            codexTotal: codexSubTotal,
            codexMaxDepth: codexSubTotal > 0 ? 1 : 0,
            codexTopNames: [:],
            codexPeakDay: topCodexDay?.key,
            codexPeakCount: topCodexDay?.value ?? 0,
            antigravityTotal: agSubTotal,
            antigravityTopNames: [:],
            claudeTotal: claudeSubTotal,
            codexDailyCounts: codexDayCounts
        )

        let activeDates = dailyTokens.compactMap { $0.value > 0 ? $0.key : nil }.sorted()
        let months: [AnnualRecapMonth] = monthMap.keys.sorted().map { key in
            let acc = monthMap[key]!
            let topClient = acc.clientTokens.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
            let topModel = acc.modelTokens.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
            return AnnualRecapMonth(
                month: key,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                topClient: topClient,
                clientTokens: acc.clientTokens,
                topModel: topModel?.key,
                topModelTokens: topModel?.value ?? 0,
                modelTokens: acc.modelTokens,
                speedTokens: acc.speedTokens,
                effortCounts: [:],
                turns: 0,
                totalToolCalls: 0,
                codexSubagents: acc.codexSubagents,
                antigravitySubagents: acc.antigravitySubagents,
                claudeSubagents: acc.claudeSubagents
            )
        }

        let clients: [AnnualRecapClient] = clientMap.map { name, acc in
            AnnualRecapClient(
                client: name,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                activeDays: acc.dates.count,
                firstDate: acc.firstDate,
                lastDate: acc.lastDate
            )
        }.sorted { a, b in a.tokens == b.tokens ? a.client < b.client : a.tokens > b.tokens }

        let models: [AnnualRecapModel] = modelMap.map { name, acc in
            AnnualRecapModel(
                model: name,
                provider: acc.provider,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                activeDays: acc.dates.count,
                firstDate: acc.firstDate,
                lastDate: acc.lastDate
            )
        }.sorted { a, b in a.tokens == b.tokens ? a.model < b.model : a.tokens > b.tokens }

        let peakDays: [AnnualRecapPeakDay] = dailyTokens
            .filter { $0.value > 0 }
            .sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value }
            .prefix(5)
            .map { date, tokens in
                let tc = dailyClientTokens[date]?.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
                let tm = dailyModelTokens[date]?.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
                return AnnualRecapPeakDay(
                    date: date,
                    tokens: tokens,
                    costUsd: dailyCostUsd[date] ?? 0,
                    topClient: tc,
                    topModel: tm
                )
            }

        return AnnualRecapDevicePayload(
            schemaVersion: Self.currentSchemaVersion,
            year: year,
            revision: snapshot.revision,
            timezone: snapshot.timezone,
            dateMin: activeDates.first,
            dateMax: activeDates.last,
            activeDays: activeDates.count,
            totalTokens: totalTokens,
            totalInput: totalInput,
            totalOutput: totalOutput,
            totalCacheRead: totalCacheRead,
            totalCacheWrite: totalCacheWrite,
            totalReasoning: totalReasoning,
            totalCostUsd: totalCostUsd,
            unpricedTokens: unpricedTokens,
            cacheSavingsUsd: cacheSavingsUsd,
            pricedCacheTokens: pricedCacheTokens,
            totalRequests: totalRequests,
            totalAgentWorkMs: totalAgentWorkMs,
            dailyTokens: dailyTokens,
            dailyCostUsd: dailyCostUsd,
            dailyAgentWorkMs: dailyAgentWorkMs,
            months: months,
            clients: clients,
            models: models,
            hourlyTokens: hourlyTokens,
            hourlyHumanStarts: hourlyHumanStarts,
            weekdayTokens: weekdayTokens,
            effortCounts: [:],
            speedTokens: speedTokens,
            totalTurns: 0,
            totalToolCalls: 0,
            peakDays: peakDays,
            topHumanNights: [],
            topAutoRuns: [],
            subagents: subagents,
            isFallback: true
        )
    }
}

// Names and IDs stay local to the picker, outside the archived payload and shared report.
struct AnnualRecapSource: Sendable, Identifiable {
    let id: String
    let name: String
    let payload: AnnualRecapDevicePayload
}

struct AnnualRecapScope: Sendable {
    private(set) var sources: [AnnualRecapSource] = []
    private(set) var selected: Set<String> = []

    var payloads: [AnnualRecapDevicePayload] {
        sources.compactMap { selected.contains($0.id) ? $0.payload : nil }
    }

    mutating func update(_ available: [AnnualRecapSource]) {
        let ids = Set(available.map(\.id))
        let keep = selected.intersection(ids)
        selected = selected.count == sources.count || keep.isEmpty ? ids : keep
        sources = available
    }

    mutating func toggle(_ id: String?) {
        guard let id else {
            selected = Set(sources.map(\.id))
            return
        }
        guard sources.contains(where: { $0.id == id }) else { return }
        if selected.contains(id) {
            if selected.count > 1 { selected.remove(id) }
        } else {
            selected.insert(id)
        }
    }
}

// MARK: - Industry Chronicle (Bundle Resource)

struct AnnualRecapChronicle: Codable, Sendable, Equatable {
    enum Category: String, Codable, Sendable, CaseIterable {
        case model, agent

        func title(chinese: Bool) -> String {
            switch self {
            case .model: chinese ? "模型" : "Models"
            case .agent: chinese ? "Agent 工具" : "Agent tools"
            }
        }
    }

    struct Node: Codable, Sendable, Equatable, Identifiable {
        let date: String
        let vendor: String
        let eraZh: String
        let eraEn: String
        let eventZh: String
        let eventEn: String
        let matchedModels: [String]
        let matchedClients: [String]
        let colorHex: String
        let source: URL?
        let kind: Category?
        var category: Category { kind ?? .model }
        var officialURL: URL? {
            guard let source, source.scheme == "https", source.host != nil else { return nil }
            return source
        }

        var id: String { "\(date)-\(vendor)-\(eraEn)" }
    }

    let year: Int
    let titleZh: String
    let titleEn: String
    let nodes: [Node]

    /// Loads `RecapChronicles/<year>.json` from the bundle. Safely returns `nil` when no chronicle exists for that year.
    static func load(year: Int, bundle: Bundle = .main) -> AnnualRecapChronicle? {
        let candidates: [URL?] = [
            bundle.url(forResource: "\(year)", withExtension: "json", subdirectory: "RecapChronicles"),
            bundle.url(forResource: "\(year)", withExtension: "json"),
            bundle.url(forResource: "RecapChronicles/\(year)", withExtension: "json")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let chronicle = try? JSONDecoder().decode(AnnualRecapChronicle.self, from: data),
               chronicle.year == year {
                return chronicle
            }
        }
        return nil
    }
}

// MARK: - Merged Annual Recap Report (UI View Model)

struct AnnualRecapReport: Sendable, Equatable {
    struct PeakAgentDay: Sendable, Equatable {
        let date: String
        let workMs: Int64
        var hours: Double { Double(workMs) / 3_600_000.0 }
    }

    struct CrownSpan: Sendable, Equatable, Identifiable {
        let model: String
        let months: [String]
        let tokens: Int64
        var id: String { "\(model)-\(months.first ?? "")-\(months.last ?? "")" }
    }

    struct ChronicleMatch: Sendable, Equatable, Identifiable {
        let node: AnnualRecapChronicle.Node
        let firstDate: String?
        let matchedModel: String?
        let matchedClient: String?
        let totalTokens: Int64

        var isMatched: Bool { firstDate != nil }
        var id: String { node.id }
    }

    struct PersonalMilestone: Sendable, Equatable, Identifiable {
        let date: String
        let kind: String
        let label: String
        let tokens: Int64

        var id: String { "\(date)-\(kind)-\(label)" }
    }

    struct Persona: Sendable, Equatable {
        let id: String
        let titleZh: String
        let titleEn: String
        let subtitleZh: String
        let subtitleEn: String
    }

    let year: Int
    let deviceCount: Int
    let dateMin: String?
    let dateMax: String?
    let activeDays: Int
    let longestStreak: Int
    let longestStreakStart: String?
    let longestStreakEnd: String?

    let totalTokens: Int64
    let dailyAvgTokens: Int64
    let totalInput: Int64
    let totalOutput: Int64
    let totalCacheRead: Int64
    let totalCacheWrite: Int64
    let totalReasoning: Int64
    /// Ratio in `0...1`: `totalCacheRead / (totalInput + totalCacheRead + totalCacheWrite)`.
    let cacheHitRate: Double

    let totalCostUsd: Double
    let unpricedTokens: Int64
    /// Ratio in `0...1`: `(totalTokens - unpricedTokens) / totalTokens`.
    let pricedCoverageRate: Double
    let cacheSavingsUsd: Double
    let pricedCacheTokens: Int64
    let uncachedEstimatedCostUsd: Double
    /// Ratio in `0...1`: `cacheSavingsUsd / (totalCostUsd + cacheSavingsUsd)`.
    let cacheSavingsRate: Double

    let totalRequests: Int64
    let totalAgentWorkMs: Int64
    let peakAgentDay: PeakAgentDay?

    let dailyTokens: [String: Int64]
    let months: [AnnualRecapMonth]
    let clients: [AnnualRecapClient]
    let modelsByTokens: [AnnualRecapModel]
    let modelsByCost: [AnnualRecapModel]
    let hourlyTokens: [Int64]
    let hourlyHumanStarts: [Int64]
    let weekdayTokens: [Int64]
    let effortCounts: [String: Int64]
    let speedTokens: [String: Int64]
    let totalTurns: Int64
    let totalToolCalls: Int64
    let peakDays: [AnnualRecapPeakDay]
    let topHumanNights: [AnnualRecapHumanNight]
    let topAutoRuns: [AnnualRecapAutoRun]
    let subagents: AnnualRecapSubagents

    let crownSpans: [CrownSpan]
    let chronicle: AnnualRecapChronicle?
    let chronicleMatches: [ChronicleMatch]
    let personalMilestones: [PersonalMilestone]
    let persona: Persona

    // MARK: - Derived Convenience & Graceful Degradation Flags

    var totalAgentHours: Double { Double(totalAgentWorkMs) / 3_600_000.0 }
    var isEmpty: Bool { totalTokens == 0 && activeDays == 0 }
    var lateNightTokens: Int64 {
        guard hourlyTokens.count == 24 else { return 0 }
        return hourlyTokens[0] + hourlyTokens[1] + hourlyTokens[2] + hourlyTokens[3] + hourlyTokens[4] + hourlyTokens[23]
    }
    var hasLateNightData: Bool { !topHumanNights.isEmpty || lateNightTokens > 0 }
    var hasEffortData: Bool { effortCounts.values.reduce(0, +) > 0 }
    var hasSubagents: Bool { subagents.total > 0 }
    var hasCacheSavings: Bool { cacheSavingsUsd > 0.01 && pricedCacheTokens > 0 }
    var hasChronicle: Bool { chronicle != nil && !chronicleMatches.isEmpty }
    var hasAgentWorkTime: Bool { totalAgentWorkMs > 0 }
    var hasAutoRuns: Bool { !topAutoRuns.isEmpty }

    // MARK: - Deterministic Multi-Mac Merge

    static func merge(
        payloads: [AnnualRecapDevicePayload],
        year: Int,
        chronicle: AnnualRecapChronicle?
    ) -> AnnualRecapReport {
        let matchingPayloads = payloads.filter { $0.year == year }

        var totalTokens: Int64 = 0
        var totalInput: Int64 = 0
        var totalOutput: Int64 = 0
        var totalCacheRead: Int64 = 0
        var totalCacheWrite: Int64 = 0
        var totalReasoning: Int64 = 0
        var totalCostUsd: Double = 0
        var unpricedTokens: Int64 = 0
        var cacheSavingsUsd: Double = 0
        var pricedCacheTokens: Int64 = 0
        var totalRequests: Int64 = 0
        var totalAgentWorkMs: Int64 = 0
        var totalTurns: Int64 = 0
        var totalToolCalls: Int64 = 0

        var dailyTokens: [String: Int64] = [:]
        var dailyCostUsd: [String: Double] = [:]
        var dailyAgentWorkMs: [String: Int64] = [:]
        var hourlyTokens = Array(repeating: Int64(0), count: 24)
        var hourlyHumanStarts = Array(repeating: Int64(0), count: 24)
        var weekdayTokens = Array(repeating: Int64(0), count: 7)
        var effortCounts: [String: Int64] = [:]
        var speedTokens: [String: Int64] = [:]

        var dateMin: String?
        var dateMax: String?
        var fallbackActiveDays = 0

        struct MonthAccumulator {
            var tokens: Int64 = 0
            var costUsd: Double = 0
            var clientTokens: [String: Int64] = [:]
            var modelTokens: [String: Int64] = [:]
            var speedTokens: [String: Int64] = [:]
            var effortCounts: [String: Int64] = [:]
            var turns: Int64 = 0
            var totalToolCalls: Int64 = 0
            var codexSubagents: Int64 = 0
            var antigravitySubagents: Int64 = 0
            var claudeSubagents: Int64 = 0
            var fallbackTopClient: (name: String, tokens: Int64)?
            var fallbackTopModel: (name: String, tokens: Int64)?
        }
        var monthAccs: [String: MonthAccumulator] = [:]

        struct ClientAccumulator {
            var tokens: Int64 = 0
            var costUsd: Double = 0
            var activeDaysSum: Int = 0
            var firstDate: String?
            var lastDate: String?
        }
        var clientAccs: [String: ClientAccumulator] = [:]

        struct ModelAccumulator {
            var provider: String = ""
            var tokens: Int64 = 0
            var costUsd: Double = 0
            var activeDaysSum: Int = 0
            var firstDate: String?
            var lastDate: String?
        }
        var modelAccs: [String: ModelAccumulator] = [:]

        var peakDayHints: [String: (tokens: Int64, topClient: String?, topModel: String?)] = [:]
        var fallbackPeakDays: [String: AnnualRecapPeakDay] = [:]
        var humanNightMap: [String: AnnualRecapHumanNight] = [:]
        var allAutoRuns: [AnnualRecapAutoRun] = []

        var subagentTotal: Int64 = 0
        var codexTotal: Int64 = 0
        var codexMaxDepth = 0
        var codexTopNames: [String: Int64] = [:]
        var agTotal: Int64 = 0
        var agTopNames: [String: Int64] = [:]
        var claudeTotal: Int64 = 0

        for payload in matchingPayloads {
            totalTokens += payload.totalTokens
            totalInput += payload.totalInput
            totalOutput += payload.totalOutput
            totalCacheRead += payload.totalCacheRead
            totalCacheWrite += payload.totalCacheWrite
            totalReasoning += payload.totalReasoning
            totalCostUsd += payload.totalCostUsd
            unpricedTokens += payload.unpricedTokens
            cacheSavingsUsd += payload.cacheSavingsUsd
            pricedCacheTokens += payload.pricedCacheTokens
            totalRequests += payload.totalRequests
            totalAgentWorkMs += payload.totalAgentWorkMs
            totalTurns += payload.totalTurns
            totalToolCalls += payload.totalToolCalls
            fallbackActiveDays = max(fallbackActiveDays, payload.activeDays)

            if let minD = payload.dateMin { dateMin = dateMin.map { min($0, minD) } ?? minD }
            if let maxD = payload.dateMax { dateMax = dateMax.map { max($0, maxD) } ?? maxD }

            for (date, tokens) in payload.dailyTokens where tokens > 0 {
                dailyTokens[date, default: 0] += tokens
            }
            for (date, cost) in payload.dailyCostUsd {
                dailyCostUsd[date, default: 0] += cost
            }
            for (date, ms) in payload.dailyAgentWorkMs where ms > 0 {
                dailyAgentWorkMs[date, default: 0] += ms
            }

            for i in 0..<min(24, payload.hourlyTokens.count) {
                hourlyTokens[i] += payload.hourlyTokens[i]
            }
            for i in 0..<min(24, payload.hourlyHumanStarts.count) {
                hourlyHumanStarts[i] += payload.hourlyHumanStarts[i]
            }
            for i in 0..<min(7, payload.weekdayTokens.count) {
                weekdayTokens[i] += payload.weekdayTokens[i]
            }
            for (k, v) in payload.effortCounts { effortCounts[k, default: 0] += v }
            for (k, v) in payload.speedTokens { speedTokens[k, default: 0] += v }

            for month in payload.months {
                var acc = monthAccs[month.month] ?? MonthAccumulator()
                acc.tokens += month.tokens
                acc.costUsd += month.costUsd
                acc.turns += month.turns
                acc.totalToolCalls += month.totalToolCalls
                acc.codexSubagents += month.codexSubagents
                acc.antigravitySubagents += month.antigravitySubagents
                acc.claudeSubagents += month.claudeSubagents
                for (c, t) in month.clientTokens { acc.clientTokens[c, default: 0] += t }
                for (m, t) in month.modelTokens { acc.modelTokens[m, default: 0] += t }
                for (s, t) in month.speedTokens { acc.speedTokens[s, default: 0] += t }
                for (e, c) in month.effortCounts { acc.effortCounts[e, default: 0] += c }
                if let tc = month.topClient {
                    if acc.fallbackTopClient == nil || month.tokens > acc.fallbackTopClient!.tokens {
                        acc.fallbackTopClient = (tc, month.tokens)
                    }
                }
                if let tm = month.topModel {
                    if acc.fallbackTopModel == nil || month.topModelTokens > acc.fallbackTopModel!.tokens {
                        acc.fallbackTopModel = (tm, month.topModelTokens)
                    }
                }
                monthAccs[month.month] = acc
            }

            for client in payload.clients {
                var acc = clientAccs[client.client] ?? ClientAccumulator()
                acc.tokens += client.tokens
                acc.costUsd += client.costUsd
                acc.activeDaysSum += client.activeDays
                if let f = client.firstDate { acc.firstDate = acc.firstDate.map { min($0, f) } ?? f }
                if let l = client.lastDate { acc.lastDate = acc.lastDate.map { max($0, l) } ?? l }
                clientAccs[client.client] = acc
            }

            for model in payload.models {
                var acc = modelAccs[model.model] ?? ModelAccumulator()
                if acc.provider.isEmpty, !model.provider.isEmpty { acc.provider = model.provider }
                acc.tokens += model.tokens
                acc.costUsd += model.costUsd
                acc.activeDaysSum += model.activeDays
                if let f = model.firstDate { acc.firstDate = acc.firstDate.map { min($0, f) } ?? f }
                if let l = model.lastDate { acc.lastDate = acc.lastDate.map { max($0, l) } ?? l }
                modelAccs[model.model] = acc
            }

            for peak in payload.peakDays {
                if let existing = peakDayHints[peak.date] {
                    if peak.tokens > existing.tokens {
                        peakDayHints[peak.date] = (peak.tokens, peak.topClient, peak.topModel)
                    }
                } else {
                    peakDayHints[peak.date] = (peak.tokens, peak.topClient, peak.topModel)
                }
                if let prev = fallbackPeakDays[peak.date] {
                    let chosen = peak.tokens >= prev.tokens ? peak : prev
                    fallbackPeakDays[peak.date] = AnnualRecapPeakDay(
                        date: peak.date,
                        tokens: prev.tokens + peak.tokens,
                        costUsd: prev.costUsd + peak.costUsd,
                        topClient: chosen.topClient,
                        topModel: chosen.topModel
                    )
                } else {
                    fallbackPeakDays[peak.date] = peak
                }
            }

            for night in payload.topHumanNights {
                let key = "\(night.date)|\(night.hour)|\(night.client)"
                if let existing = humanNightMap[key] {
                    humanNightMap[key] = AnnualRecapHumanNight(
                        date: night.date,
                        hour: night.hour,
                        client: night.client,
                        tokens: existing.tokens + night.tokens,
                        turns: existing.turns + night.turns
                    )
                } else {
                    humanNightMap[key] = night
                }
            }

            allAutoRuns.append(contentsOf: payload.topAutoRuns)

            let s = payload.subagents
            subagentTotal += s.total
            codexTotal += s.codexTotal
            codexMaxDepth = max(codexMaxDepth, s.codexMaxDepth)
            for (name, count) in s.codexTopNames { codexTopNames[name, default: 0] += count }
            agTotal += s.antigravityTotal
            for (name, count) in s.antigravityTopNames { agTopNames[name, default: 0] += count }
            claudeTotal += s.claudeTotal
        }

        let sortedActiveDates = dailyTokens.compactMap { $0.value > 0 ? $0.key : nil }.sorted()
        let activeDays = sortedActiveDates.isEmpty ? fallbackActiveDays : sortedActiveDates.count
        if let first = sortedActiveDates.first { dateMin = dateMin.map { min($0, first) } ?? first }
        if let last = sortedActiveDates.last { dateMax = dateMax.map { max($0, last) } ?? last }

        let (longestStreak, streakStart, streakEnd) = computeLongestStreak(sortedDates: sortedActiveDates)
        let dailyAvgTokens: Int64 = activeDays > 0 ? totalTokens / Int64(activeDays) : 0

        let cacheDenominator = totalInput + totalCacheRead + totalCacheWrite
        let cacheHitRate = cacheDenominator > 0 ? Double(totalCacheRead) / Double(cacheDenominator) : 0
        let pricedTokens = max(0, totalTokens - unpricedTokens)
        let pricedCoverageRate = totalTokens > 0 ? Double(pricedTokens) / Double(totalTokens) : 0
        let uncachedEstimatedCostUsd = totalCostUsd + cacheSavingsUsd
        let cacheSavingsRate = uncachedEstimatedCostUsd > 0 ? cacheSavingsUsd / uncachedEstimatedCostUsd : 0

        let peakAgentDay: PeakAgentDay? = dailyAgentWorkMs
            .filter { $0.value > 0 }
            .max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
            .map { PeakAgentDay(date: $0.key, workMs: $0.value) }

        let mergedMonths: [AnnualRecapMonth] = monthAccs.keys.sorted().map { key in
            let acc = monthAccs[key]!
            let topClientEntry = acc.clientTokens.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
            let topModelEntry = acc.modelTokens.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
            let topClient = topClientEntry?.key ?? acc.fallbackTopClient?.name
            let topModel = topModelEntry?.key ?? acc.fallbackTopModel?.name
            let topModelTokens = topModelEntry?.value ?? acc.fallbackTopModel?.tokens ?? 0
            return AnnualRecapMonth(
                month: key,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                topClient: topClient,
                clientTokens: acc.clientTokens,
                topModel: topModel,
                topModelTokens: topModelTokens,
                modelTokens: acc.modelTokens,
                speedTokens: acc.speedTokens,
                effortCounts: acc.effortCounts,
                turns: acc.turns,
                totalToolCalls: acc.totalToolCalls,
                codexSubagents: acc.codexSubagents,
                antigravitySubagents: acc.antigravitySubagents,
                claudeSubagents: acc.claudeSubagents
            )
        }

        let mergedClients: [AnnualRecapClient] = clientAccs.map { name, acc in
            let days = activeDays > 0 ? min(activeDays, acc.activeDaysSum) : acc.activeDaysSum
            return AnnualRecapClient(
                client: name,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                activeDays: days,
                firstDate: acc.firstDate,
                lastDate: acc.lastDate
            )
        }.sorted { a, b in
            a.tokens == b.tokens ? a.client < b.client : a.tokens > b.tokens
        }

        let mergedModels: [AnnualRecapModel] = modelAccs.map { name, acc in
            let days = activeDays > 0 ? min(activeDays, acc.activeDaysSum) : acc.activeDaysSum
            return AnnualRecapModel(
                model: name,
                provider: acc.provider,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                activeDays: days,
                firstDate: acc.firstDate,
                lastDate: acc.lastDate
            )
        }
        let modelsByTokens = mergedModels.sorted { a, b in
            a.tokens == b.tokens ? a.model < b.model : a.tokens > b.tokens
        }
        let modelsByCost = mergedModels.sorted { a, b in
            a.costUsd == b.costUsd ? a.model < b.model : a.costUsd > b.costUsd
        }

        let peakDays: [AnnualRecapPeakDay]
        if !dailyTokens.isEmpty {
            peakDays = dailyTokens
                .filter { $0.value > 0 }
                .sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value }
                .prefix(5)
                .map { date, tokens in
                    let hint = peakDayHints[date]
                    return AnnualRecapPeakDay(
                        date: date,
                        tokens: tokens,
                        costUsd: dailyCostUsd[date] ?? 0,
                        topClient: hint?.topClient,
                        topModel: hint?.topModel
                    )
                }
        } else {
            peakDays = fallbackPeakDays.values
                .sorted { a, b in a.tokens == b.tokens ? a.date < b.date : a.tokens > b.tokens }
                .prefix(5)
                .map { $0 }
        }

        let topHumanNights = Array(
            humanNightMap.values
                .sorted { a, b in
                    if a.tokens != b.tokens { return a.tokens > b.tokens }
                    if a.date != b.date { return a.date < b.date }
                    return a.hour < b.hour
                }
                .prefix(5)
        )

        let topAutoRuns = Array(
            allAutoRuns
                .sorted { a, b in
                    if a.tokens != b.tokens { return a.tokens > b.tokens }
                    if a.date != b.date { return a.date < b.date }
                    return a.hour < b.hour
                }
                .prefix(5)
        )

        let topCodexPeak = AnnualRecapSubagents.combinedPeak(matchingPayloads.map(\.subagents))
        let mergedSubagents = AnnualRecapSubagents(
            total: subagentTotal,
            codexTotal: codexTotal,
            codexMaxDepth: codexMaxDepth,
            codexTopNames: codexTopNames,
            codexPeakDay: topCodexPeak.day,
            codexPeakCount: topCodexPeak.count,
            antigravityTotal: agTotal,
            antigravityTopNames: agTopNames,
            claudeTotal: claudeTotal,
            codexDailyCounts: topCodexPeak.daily
        )

        let crownSpans = computeCrownSpans(months: mergedMonths)
        let chronicleMatches = matchChronicle(chronicle: chronicle, models: modelsByTokens, clients: mergedClients)
        let personalMilestones = buildPersonalMilestones(
            dateMin: dateMin,
            clients: mergedClients,
            models: modelsByTokens,
            peakDays: peakDays
        )
        let persona = determinePersona(
            totalTokens: totalTokens,
            activeDays: activeDays,
            longestStreak: longestStreak,
            cacheHitRate: cacheHitRate,
            hourlyTokens: hourlyTokens,
            effortCounts: effortCounts,
            subagents: mergedSubagents,
            clientCount: mergedClients.count,
            modelCount: modelsByTokens.count
        )

        return AnnualRecapReport(
            year: year,
            deviceCount: matchingPayloads.count,
            dateMin: dateMin,
            dateMax: dateMax,
            activeDays: activeDays,
            longestStreak: longestStreak,
            longestStreakStart: streakStart,
            longestStreakEnd: streakEnd,
            totalTokens: totalTokens,
            dailyAvgTokens: dailyAvgTokens,
            totalInput: totalInput,
            totalOutput: totalOutput,
            totalCacheRead: totalCacheRead,
            totalCacheWrite: totalCacheWrite,
            totalReasoning: totalReasoning,
            cacheHitRate: cacheHitRate,
            totalCostUsd: totalCostUsd,
            unpricedTokens: unpricedTokens,
            pricedCoverageRate: pricedCoverageRate,
            cacheSavingsUsd: cacheSavingsUsd,
            pricedCacheTokens: pricedCacheTokens,
            uncachedEstimatedCostUsd: uncachedEstimatedCostUsd,
            cacheSavingsRate: cacheSavingsRate,
            totalRequests: totalRequests,
            totalAgentWorkMs: totalAgentWorkMs,
            peakAgentDay: peakAgentDay,
            dailyTokens: dailyTokens,
            months: mergedMonths,
            clients: mergedClients,
            modelsByTokens: modelsByTokens,
            modelsByCost: modelsByCost,
            hourlyTokens: hourlyTokens,
            hourlyHumanStarts: hourlyHumanStarts,
            weekdayTokens: weekdayTokens,
            effortCounts: effortCounts,
            speedTokens: speedTokens,
            totalTurns: totalTurns,
            totalToolCalls: totalToolCalls,
            peakDays: peakDays,
            topHumanNights: topHumanNights,
            topAutoRuns: topAutoRuns,
            subagents: mergedSubagents,
            crownSpans: crownSpans,
            chronicle: chronicle,
            chronicleMatches: chronicleMatches,
            personalMilestones: personalMilestones,
            persona: persona
        )
    }

    // MARK: - Helpers

    private static func computeLongestStreak(sortedDates: [String]) -> (Int, String?, String?) {
        guard !sortedDates.isEmpty else { return (0, nil, nil) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func parseDay(_ s: String) -> Date? {
            let parts = s.split(separator: "-")
            guard parts.count == 3,
                  let y = Int(parts[0]),
                  let m = Int(parts[1]),
                  let d = Int(parts[2]) else { return nil }
            return calendar.date(from: DateComponents(year: y, month: m, day: d))
        }

        var bestLen = 0
        var bestStart: String?
        var bestEnd: String?

        var curLen = 0
        var curStart: String?
        var prevDate: Date?

        for raw in sortedDates {
            guard let date = parseDay(raw) else { continue }
            if let prev = prevDate,
               let expected = calendar.date(byAdding: .day, value: 1, to: prev),
               expected == date {
                curLen += 1
            } else {
                curLen = 1
                curStart = raw
            }
            prevDate = date
            if curLen > bestLen {
                bestLen = curLen
                bestStart = curStart
                bestEnd = raw
            }
        }
        return (bestLen, bestStart, bestEnd)
    }

    private static func computeCrownSpans(months: [AnnualRecapMonth]) -> [CrownSpan] {
        var spans: [CrownSpan] = []
        for month in months {
            guard month.tokens > 0, let model = month.topModel, !model.isEmpty else { continue }
            if let last = spans.last, last.model == model {
                spans[spans.count - 1] = CrownSpan(
                    model: last.model,
                    months: last.months + [month.month],
                    tokens: last.tokens + month.topModelTokens
                )
            } else {
                spans.append(CrownSpan(model: model, months: [month.month], tokens: month.topModelTokens))
            }
        }
        return spans
    }

    // A related product or a smaller model in the same family is not proof of use.
    // Accept provider-qualified IDs and dated snapshots of an explicitly listed model.
    static func modelMatches(_ model: String, pattern: String) -> Bool {
        let id = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let name = pattern.lowercased()
        guard !name.isEmpty else { return false }
        if id == name || id.hasPrefix(name + "@") { return true }
        guard id.hasPrefix(name + "-") else { return false }
        let suffix = id.dropFirst(name.count + 1)
        let parts = suffix.split(separator: "-", omittingEmptySubsequences: false)
        return (parts.map(\.count) == [8] || parts.map(\.count) == [4, 2, 2])
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private static func matchChronicle(
        chronicle: AnnualRecapChronicle?,
        models: [AnnualRecapModel],
        clients: [AnnualRecapClient]
    ) -> [ChronicleMatch] {
        guard let chronicle else { return [] }
        return chronicle.nodes.map { node in
            // Show the first related model or client recorded in the selected year.
            // Usage of an app alone cannot establish usage of a newly announced feature.
            let records: [(name: String, date: String, tokens: Int64)]
            switch node.category {
            case .model:
                records = models.compactMap { model in
                    guard let date = model.firstDate, model.tokens > 0,
                          node.matchedModels.contains(where: { modelMatches(model.model, pattern: $0) })
                    else { return nil }
                    return (model.model, date, model.tokens)
                }
            case .agent:
                records = clients.compactMap { client in
                    guard let date = client.firstDate, client.tokens > 0,
                          node.matchedClients.contains(where: { $0.lowercased() == client.client.lowercased() })
                    else { return nil }
                    return (client.client, date, client.tokens)
                }
            }
            let first = records.min { ($0.date, $0.name) < ($1.date, $1.name) }
            return ChronicleMatch(
                node: node,
                firstDate: first?.date,
                matchedModel: node.category == .model ? first?.name : nil,
                matchedClient: node.category == .agent ? first?.name : nil,
                totalTokens: first?.tokens ?? 0
            )
        }
    }

    private static func buildPersonalMilestones(
        dateMin: String?,
        clients: [AnnualRecapClient],
        models: [AnnualRecapModel],
        peakDays: [AnnualRecapPeakDay]
    ) -> [PersonalMilestone] {
        var items: [PersonalMilestone] = []
        if let first = dateMin {
            items.append(PersonalMilestone(date: first, kind: "firstTick", label: "First Activity", tokens: 0))
        }
        for client in clients.prefix(3) {
            if let first = client.firstDate {
                items.append(PersonalMilestone(date: first, kind: "client", label: client.client, tokens: client.tokens))
            }
        }
        for model in models.prefix(3) {
            if let first = model.firstDate {
                items.append(PersonalMilestone(date: first, kind: "model", label: model.model, tokens: model.tokens))
            }
        }
        if let peak = peakDays.first {
            items.append(PersonalMilestone(date: peak.date, kind: "peakDay", label: peak.topModel ?? peak.topClient ?? peak.date, tokens: peak.tokens))
        }
        // Stable sorting keeps first activity ahead of tools and models on the same day.
        return items.sorted { $0.date < $1.date }
    }

    private static func determinePersona(
        totalTokens: Int64,
        activeDays: Int,
        longestStreak: Int,
        cacheHitRate: Double,
        hourlyTokens: [Int64],
        effortCounts: [String: Int64],
        subagents: AnnualRecapSubagents,
        clientCount: Int,
        modelCount: Int
    ) -> Persona {
        if totalTokens == 0 || activeDays < 7 {
            return Persona(
                id: "starter",
                titleZh: "初探行者",
                titleEn: "The First Spark",
                subtitleZh: "刚刚点亮 AI 协作账本，旅程才刚刚开始。",
                subtitleEn: "Just lit the ledger—your AI workflow is getting started."
            )
        }

        // Score every qualified specialist trait on a comparable ~1.0–3.9 scale so the user's
        // most distinctive habit wins instead of an early threshold short-circuiting everyone.
        var candidates: [(score: Double, persona: Persona)] = []
        let days = Double(max(1, activeDays))

        let subagentsPerDay = Double(subagents.total) / days
        if (subagents.total >= 150 && subagentsPerDay >= 3.0)
            || (subagents.total >= 500 && subagentsPerDay >= 1.5) {
            let density = min(2.0, max(0, (subagentsPerDay - 3.0) / 7.0))
            let volume = min(1.0, max(0, log10(Double(subagents.total) / 150.0)))
            candidates.append((1.0 + density + volume, Persona(
                id: "orchestrator",
                titleZh: "全天候架构师",
                titleEn: "The 24/7 Architect",
                subtitleZh: "今年，你启动了 \(subagents.total) 次子代理。",
                subtitleEn: "You started subagents \(subagents.total) times this year."
            )))
        }

        let hourlySum = hourlyTokens.reduce(0, +)
        let nightSum = hourlyTokens.count == 24
            ? hourlyTokens[0] + hourlyTokens[1] + hourlyTokens[2] + hourlyTokens[3] + hourlyTokens[4] + hourlyTokens[23]
            : 0
        if hourlySum > 0 {
            let nightShare = Double(nightSum) / Double(hourlySum)
            if nightShare >= 0.25 {
                let score = 1.0 + min(2.5, (nightShare - 0.25) / 0.12)
                candidates.append((score, Persona(
                    id: "nightOwl",
                    titleZh: "深夜织码人",
                    titleEn: "The Night Owl",
                    subtitleZh: "你的用量有四分之一以上集中在深夜。",
                    subtitleEn: "At least a quarter of your tokens were used late at night."
                )))
            }
        }

        let effortTotal = effortCounts.values.reduce(0, +)
        let highEffort = (effortCounts["high"] ?? 0) + (effortCounts["xhigh"] ?? 0) + (effortCounts["max"] ?? 0) + (effortCounts["ultra"] ?? 0)
        if effortTotal >= 30 {
            let highShare = Double(highEffort) / Double(effortTotal)
            if highShare >= 0.55 {
                let shareBonus = min(2.0, (highShare - 0.55) / 0.18)
                let volumeBonus = min(0.8, max(0, log10(Double(max(1, highEffort)) / 30.0) * 0.5))
                candidates.append((1.0 + shareBonus + volumeBonus, Persona(
                    id: "deepReasoner",
                    titleZh: "深度推理者",
                    titleEn: "The Deep Reasoner",
                    subtitleZh: "偏爱高档位深度思考，用算力换取架构级确定性。",
                    subtitleEn: "Dialed into deep reasoning tiers to solve the hardest problems cleanly."
                )))
            }
        }

        if cacheHitRate >= 0.90, totalTokens >= 100_000_000 {
            let score = 1.0 + min(2.5, (cacheHitRate - 0.90) / 0.032)
            candidates.append((score, Persona(
                id: "cacheArchitect",
                titleZh: "缓存精算师",
                titleEn: "The Cache Architect",
                subtitleZh: "超高上下文命中率，把每一轮推理都压榨出极致复利。",
                subtitleEn: "Sky-high context reuse turning long sessions into compounding leverage."
            )))
        }

        if longestStreak >= 30 {
            let streakBonus = min(2.2, Double(longestStreak - 30) / 30.0)
            let spanBonus = min(0.6, Double(max(0, activeDays - 60)) / 180.0)
            candidates.append((1.0 + streakBonus + spanBonus, Persona(
                id: "marathoner",
                titleZh: "长跑建设者",
                titleEn: "The Marathon Builder",
                subtitleZh: "日复一日的持续交付，把 AI 编织进了工程肌肉记忆。",
                subtitleEn: "Day after day of steady shipping—AI woven into engineering muscle memory."
            )))
        }

        if modelCount >= 8, clientCount >= 3 {
            let modelBonus = min(1.8, Double(modelCount - 8) / 8.0)
            let clientBonus = min(1.0, Double(clientCount - 3) / 4.0)
            candidates.append((1.0 + modelBonus + clientBonus, Persona(
                id: "explorer",
                titleZh: "前沿探索者",
                titleEn: "The Frontier Explorer",
                subtitleZh: "第一时间试跑每一代新模型与工具，始终站在浪潮前排。",
                subtitleEn: "First in line for every new model and tool—always riding the frontier."
            )))
        }

        if let winner = candidates.max(by: { lhs, rhs in lhs.score < rhs.score }) {
            return winner.persona
        }

        return Persona(
            id: "builder",
            titleZh: "稳健建造者",
            titleEn: "The Steady Builder",
            subtitleZh: "专注节奏与产出，让 AI 成为日常工程的可靠搭档。",
            subtitleEn: "Focused rhythm and consistent output with AI as a reliable daily partner."
        )
    }
}
