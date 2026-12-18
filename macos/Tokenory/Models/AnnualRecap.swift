// [INPUT]: Per-device yearly recap payloads from the Rust worker or CloudKit, plus optional bundled industry chronicles.
// [OUTPUT]: Wire-compatible annual recap models, deterministic multi-Mac aggregation, crown spans, chronicle matching, dynamic persona, and graceful-degradation flags.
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
    let revision: Int64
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
    let subagents: AnnualRecapSubagents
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
    let codexTopNames: [String: Int64]
    let codexPeakDay: String?
    let codexPeakCount: Int64
    let antigravityTotal: Int64
    let antigravityTopNames: [String: Int64]
    let claudeTotal: Int64
}

// MARK: - Industry Chronicle (Bundle Resource)

struct AnnualRecapChronicle: Codable, Sendable, Equatable {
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
        var codexPeakDayCounts: [String: Int64] = [:]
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
            if let day = s.codexPeakDay, s.codexPeakCount > 0 {
                codexPeakDayCounts[day, default: 0] += s.codexPeakCount
            }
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

        let topCodexPeak = codexPeakDayCounts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }
        let mergedSubagents = AnnualRecapSubagents(
            total: subagentTotal,
            codexTotal: codexTotal,
            codexMaxDepth: codexMaxDepth,
            codexTopNames: codexTopNames,
            codexPeakDay: topCodexPeak?.key,
            codexPeakCount: topCodexPeak?.value ?? 0,
            antigravityTotal: agTotal,
            antigravityTopNames: agTopNames,
            claudeTotal: claudeTotal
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

    private static func modelMatches(_ model: String, pattern: String) -> Bool {
        let m = model.lowercased()
        let p = pattern.lowercased()
        return m == p || m.hasPrefix(p + "-") || m.hasPrefix(p + "@")
    }

    private static func matchChronicle(
        chronicle: AnnualRecapChronicle?,
        models: [AnnualRecapModel],
        clients: [AnnualRecapClient]
    ) -> [ChronicleMatch] {
        guard let chronicle else { return [] }
        return chronicle.nodes.map { node in
            let hitModels = models.filter { item in
                node.matchedModels.contains { modelMatches(item.model, pattern: $0) }
            }
            let hitClients = clients.filter { item in
                node.matchedClients.contains { $0.lowercased() == item.client.lowercased() }
            }

            let earliestModel = hitModels
                .compactMap { m -> (String, String)? in m.firstDate.map { ($0, m.model) } }
                .min { a, b in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
            let earliestClient = hitClients
                .compactMap { c -> (String, String)? in c.firstDate.map { ($0, c.client) } }
                .min { a, b in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }

            let firstDate: String? = switch (earliestModel?.0, earliestClient?.0) {
            case let (m?, c?): min(m, c)
            case let (m?, nil): m
            case let (nil, c?): c
            case (nil, nil): nil
            }

            let matchedTokens: Int64 = !hitModels.isEmpty
                ? hitModels.reduce(0) { $0 + $1.tokens }
                : hitClients.reduce(0) { $0 + $1.tokens }

            return ChronicleMatch(
                node: node,
                firstDate: firstDate,
                matchedModel: earliestModel?.1 ?? hitModels.first?.model,
                matchedClient: earliestClient?.1 ?? hitClients.first?.client,
                totalTokens: matchedTokens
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
        return items.sorted { a, b in
            a.date == b.date ? a.kind < b.kind : a.date < b.date
        }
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
        if totalTokens == 0 || (activeDays < 7 && subagents.total < 50) {
            return Persona(
                id: "starter",
                titleZh: "初探行者",
                titleEn: "The First Spark",
                subtitleZh: "刚刚点亮 AI 协作账本，旅程才刚刚开始。",
                subtitleEn: "Just lit the ledger—your AI workflow is getting started."
            )
        }
        if subagents.total >= 50 {
            return Persona(
                id: "orchestrator",
                titleZh: "全天候架构师",
                titleEn: "The 24/7 Architect",
                subtitleZh: "终端、子代理与缓存：你把键盘敲成了流水线。",
                subtitleEn: "Terminals, subagents, and cache hits: you turned the keyboard into a factory."
            )
        }
        let hourlySum = hourlyTokens.reduce(0, +)
        let nightSum = hourlyTokens.count == 24
            ? hourlyTokens[0] + hourlyTokens[1] + hourlyTokens[2] + hourlyTokens[3] + hourlyTokens[4] + hourlyTokens[23]
            : 0
        if hourlySum > 0, Double(nightSum) / Double(hourlySum) >= 0.25 {
            return Persona(
                id: "nightOwl",
                titleZh: "深夜织码人",
                titleEn: "The Night Owl",
                subtitleZh: "万籁俱寂时，你的终端与推理引擎才刚刚进入高潮。",
                subtitleEn: "When the city sleeps, your terminal and models hit peak flow."
            )
        }
        let effortTotal = effortCounts.values.reduce(0, +)
        let highEffort = (effortCounts["high"] ?? 0) + (effortCounts["xhigh"] ?? 0) + (effortCounts["max"] ?? 0) + (effortCounts["ultra"] ?? 0)
        if effortTotal >= 20, Double(highEffort) / Double(effortTotal) >= 0.50 {
            return Persona(
                id: "deepReasoner",
                titleZh: "深度推理者",
                titleEn: "The Deep Reasoner",
                subtitleZh: "偏爱高档位深度思考，用算力换取架构级确定性。",
                subtitleEn: "Dialed into deep reasoning tiers to solve the hardest problems cleanly."
            )
        }
        if cacheHitRate >= 0.90, totalTokens >= 100_000_000 {
            return Persona(
                id: "cacheArchitect",
                titleZh: "缓存精算师",
                titleEn: "The Cache Architect",
                subtitleZh: "超高上下文命中率，把每一轮推理都压榨出极致复利。",
                subtitleEn: "Sky-high context reuse turning long sessions into compounding leverage."
            )
        }
        if longestStreak >= 30 {
            return Persona(
                id: "marathoner",
                titleZh: "长跑建设者",
                titleEn: "The Marathon Builder",
                subtitleZh: "日复一日的持续交付，把 AI 编织进了工程肌肉记忆。",
                subtitleEn: "Day after day of steady shipping—AI woven into engineering muscle memory."
            )
        }
        if modelCount >= 8, clientCount >= 3 {
            return Persona(
                id: "explorer",
                titleZh: "前沿探索者",
                titleEn: "The Frontier Explorer",
                subtitleZh: "第一时间试跑每一代新模型与工具，始终站在浪潮前排。",
                subtitleEn: "First in line for every new model and tool—always riding the frontier."
            )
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
