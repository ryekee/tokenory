// [INPUT]: One versioned, aggregate-only worker snapshot per selected Mac.
// [OUTPUT]: Filtered insight history, matched request samples, per-tool models, subagent summaries and activity reports for one Mac or their sum.
// [POS]: The dashboard can restore a device selection independently of the shared CloudKit snapshot.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

enum OverviewDeviceScope: Hashable, Sendable, RawRepresentable, Codable {
    case all, local, remote(String)

    init?(rawValue: String) {
        switch rawValue {
        case "all": self = .all
        case "local": self = .local
        default:
            let prefix = "remote:"
            guard rawValue.hasPrefix(prefix), rawValue.count > prefix.count else { return nil }
            self = .remote(String(rawValue.dropFirst(prefix.count)))
        }
    }

    var rawValue: String {
        switch self {
        case .all: "all"
        case .local: "local"
        case .remote(let id): "remote:" + id
        }
    }
}

struct DeviceUsageSnapshot: Codable, Sendable {
    static let reportingTimezone = "Asia/Shanghai"
    enum DecodingIssue: Error { case unsupportedVersion }

    let schemaVersion: Int
    let revision: Int64
    let timezone: String
    let buckets: [Bucket]
    let subagentStarts: [StartCount]
    var antigravitySubagentStarts: [StartCount]? = nil
    var claudeSubagentStarts: [StartCount]? = nil
    var agentWorkDays: [AgentWorkDay]? = nil

    struct AgentWorkDay: Codable, Sendable {
        let date: String
        let client: String
        let workMs: Int64
    }

    var completeRequestCountsOnly: Bool? = nil

    struct Bucket: Codable, Sendable {
        let date: String
        let hour: Int?
        let client: String
        let provider: String
        let model: String
        let source: String
        let isSubagent: Bool
        let summary: UsageSummary
        var isAntigravitySubagent: Bool? = nil
        var isClaudeSubagent: Bool? = nil
        var cacheSavingsUSD: Double? = nil

        fileprivate func matches(_ filter: UsageFilter) -> Bool {
            filter.conversation == nil && filter.includesDay(date)
                && (filter.client == nil || client == filter.client)
                && (filter.provider == nil || provider == filter.provider)
                && (filter.model == nil || model == filter.model)
                && (filter.source == nil || source == filter.source)
        }
    }

    struct StartCount: Codable, Sendable {
        let date: String
        let provider: String?
        let model: String?
        let nearestBefore: String?
        let nearestAfter: String?
        let count: Int64
        var client: String? = nil

        fileprivate func matches(_ filter: UsageFilter) -> Bool {
            provider == filter.provider && model == filter.model && filter.includesDay(date)
                && (nearestBefore.map(filter.includesDay) == true || nearestAfter.map(filter.includesDay) == true)
        }
    }

    // Older snapshots could sum a mixture of known and missing counts inside a bucket.
    private func hasReliableRequestCount(_ bucket: Bucket) -> Bool {
        completeRequestCountsOnly == true || bucket.summary.recordCount <= 1
    }

    // Input uniqueness is structural: the caller replaces the snapshot at the same device ID.
    static func overview(devices: [String: Self], filter: UsageFilter) -> UsageReport {
        var result = DeviceOverviewAccumulator()
        var codex = DeviceSubagentTotals()
        var claude = DeviceSubagentTotals()
        var antigravity = DeviceSubagentTotals()
        var antigravityByClient: [String: DeviceSubagentTotals] = [:]
        let includeSubagents = filter.conversation == nil && filter.timestampFromMs == nil && filter.timestampToMs == nil
            && (filter.source == nil || filter.source == "local")
        for id in devices.keys.sorted() {
            guard let snapshot = devices[id] else { continue }
            for bucket in snapshot.buckets where bucket.matches(filter) {
                result.add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                guard includeSubagents, bucket.source == "local" else { continue }
                if bucket.client == "codex", bucket.isSubagent { codex.add(bucket.summary) }
                if bucket.client == "claude", bucket.isClaudeSubagent == true { claude.add(bucket.summary) }
                if Self.isAntigravity(bucket.client), bucket.isAntigravitySubagent == true {
                    antigravity.add(bucket.summary)
                    antigravityByClient[bucket.client, default: .init()].add(bucket.summary)
                }
            }
            guard includeSubagents else { continue }
            if filter.client == nil || filter.client == "codex" {
                for start in snapshot.subagentStarts where start.matches(filter) { codex.starts += start.count }
            }
            if filter.client == nil || filter.client == "claude" {
                for start in snapshot.claudeSubagentStarts ?? [] where start.matches(filter) { claude.starts += start.count }
            }
            for start in snapshot.antigravitySubagentStarts ?? [] where start.matches(filter) {
                guard let client = start.client, Self.isAntigravity(client),
                      filter.client == nil || filter.client == client else { continue }
                antigravity.starts += start.count
                antigravityByClient[client, default: .init()].starts += start.count
            }
        }
        return UsageReport(
            revision: combinedRevision(devices), summary: result.total.summary, daily: ordered(result.days),
            clients: ranked(result.clients), providers: ranked(result.providers), models: ranked(result.models),
            details: [], hourly: filter.from != nil && filter.from == filter.to ? result.hourly : nil,
            clientModels: result.clientModels.mapValues(ranked),
            codexSubagents: codex.report, antigravitySubagents: antigravity.report,
            antigravitySubagentsByClient: antigravityByClient.compactMapValues(\.report),
            claudeSubagents: claude.report
        )
    }

    static func insightContext(devices: [String: Self], filter: UsageFilter) -> InsightContext {
        var historyFilter = filter
        historyFilter.from = nil
        var days: [String: DeviceUsageAccumulator] = [:]
        var hours = Array(repeating: Int64(0), count: 24)
        for snapshot in devices.values {
            for bucket in snapshot.buckets where bucket.matches(historyFilter) {
                days[bucket.date, default: .init()].add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                if filter.includesDay(bucket.date), let hour = bucket.hour, hours.indices.contains(hour) {
                    hours[hour] += bucket.summary.tokens
                }
            }
        }
        return InsightContext(revision: combinedRevision(devices), history: ordered(days), hourlyTokens: hours)
    }

    private static func isAntigravity(_ client: String) -> Bool {
        client == "antigravity" || client == "antigravity-cli"
    }

    static func activity(devices: [String: Self], filter: UsageFilter, from: String, to: String) -> ActivityReport {
        var selected = filter
        selected.from = from
        selected.to = to
        var days: [String: DeviceUsageAccumulator] = [:]
        var models: [DeviceModelDay: DeviceUsageAccumulator] = [:]
        var hours: [String: DeviceUsageAccumulator] = [:]
        var unallocated = DeviceUsageAccumulator()
        for id in devices.keys.sorted() {
            guard let snapshot = devices[id] else { continue }
            for bucket in snapshot.buckets where bucket.matches(selected) {
                days[bucket.date, default: .init()].add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                let key = DeviceModelDay(date: bucket.date, client: bucket.client, model: bucket.model)
                models[key, default: .init()].add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                if let hour = bucket.hour {
                    hours[String(format: "%02d", hour), default: .init()].add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                } else {
                    unallocated.add(bucket, requestsVerified: snapshot.hasReliableRequestCount(bucket))
                }
            }
        }
        let modelDays = models.map { ModelDay(date: $0.key.date, client: $0.key.client, model: $0.key.model, summary: $0.value.summary) }
            .sorted { ($0.date, $0.client, $0.model) < ($1.date, $1.client, $1.model) }
        return ActivityReport(revision: combinedRevision(devices), from: from, to: to, daily: ordered(days),
                              modelDays: modelDays, hourly: HourlyUsage(buckets: ordered(hours), unallocated: unallocated.summary))
    }

    // A report revision for the current process. Cloud writes use a separate publication sequence.
    private static func combinedRevision(_ devices: [String: Self]) -> Int64 {
        var hasher = Hasher()
        for id in devices.keys.sorted() {
            hasher.combine(id)
            hasher.combine(devices[id]?.revision)
        }
        return Int64(hasher.finalize())
    }
}

extension DeviceUsageSnapshot {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        completeRequestCountsOnly = try fields.decodeIfPresent(Bool.self, forKey: .completeRequestCountsOnly)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else {
            throw DecodingIssue.unsupportedVersion
        }
        revision = try fields.decode(Int64.self, forKey: .revision)
        timezone = try fields.decode(String.self, forKey: .timezone)
        buckets = try fields.decode([Bucket].self, forKey: .buckets)
        subagentStarts = try fields.decode([StartCount].self, forKey: .subagentStarts)
        antigravitySubagentStarts = try fields.decodeIfPresent([StartCount].self, forKey: .antigravitySubagentStarts)
        claudeSubagentStarts = try fields.decodeIfPresent([StartCount].self, forKey: .claudeSubagentStarts)
        agentWorkDays = try fields.decodeIfPresent([AgentWorkDay].self, forKey: .agentWorkDays)
    }
}

private struct DeviceSubagentTotals {
    var starts: Int64 = 0
    private var tokens: Int64 = 0
    private var cost: Double?
    private var unpriced: Int64 = 0

    mutating func add(_ summary: UsageSummary) {
        tokens += summary.tokens
        if let amount = summary.knownEstimatedCostUsd { cost = (cost ?? 0) + amount }
        unpriced += summary.unpricedTokens
    }

    var report: CodexSubagentReport? {
        let amount = CodexSubagentCost(knownEstimatedCostUsd: cost, unpricedTokens: unpriced)
        let report = CodexSubagentReport(starts: starts, tokens: tokens, conversations: [], cost: amount)
        return report.hasActivity ? report : nil
    }
}

private extension UsageFilter {
    func includesDay(_ date: String) -> Bool {
        (from.map { date >= $0 } ?? true) && (to.map { date <= $0 } ?? true)
    }
}

private struct DeviceModelDay: Hashable {
    let date: String
    let client: String
    let model: String
}

private func ordered(_ groups: [String: DeviceUsageAccumulator]) -> [UsageGroup] {
    groups.map { UsageGroup(key: $0.key, summary: $0.value.summary) }.sorted { $0.key < $1.key }
}

private func ranked(_ groups: [String: DeviceUsageAccumulator]) -> [UsageGroup] {
    groups.map { UsageGroup(key: $0.key, summary: $0.value.summary) }.sorted {
        $0.summary.tokens == $1.summary.tokens ? $0.key < $1.key : $0.summary.tokens > $1.summary.tokens
    }
}

private struct DeviceOverviewAccumulator {
    var total = DeviceUsageAccumulator()
    var days: [String: DeviceUsageAccumulator] = [:]
    var clients: [String: DeviceUsageAccumulator] = [:]
    var providers: [String: DeviceUsageAccumulator] = [:]
    var models: [String: DeviceUsageAccumulator] = [:]
    var clientModels: [String: [String: DeviceUsageAccumulator]] = [:]
    var hours: [String: DeviceUsageAccumulator] = [:]
    var unallocated = DeviceUsageAccumulator()
    var hourly: HourlyUsage { HourlyUsage(buckets: ordered(hours), unallocated: unallocated.summary) }

    mutating func add(_ bucket: DeviceUsageSnapshot.Bucket, requestsVerified: Bool) {
        total.add(bucket, requestsVerified: requestsVerified)
        days[bucket.date, default: .init()].add(bucket, requestsVerified: requestsVerified)
        clients[bucket.client, default: .init()].add(bucket, requestsVerified: requestsVerified)
        providers[bucket.provider, default: .init()].add(bucket, requestsVerified: requestsVerified)
        models[bucket.model, default: .init()].add(bucket, requestsVerified: requestsVerified)
        clientModels[bucket.client, default: [:]][bucket.model, default: .init()].add(bucket, requestsVerified: requestsVerified)
        if let hour = bucket.hour {
            let key = "\(bucket.date)T\(String(format: "%02d", hour)):00:00+08:00"
            hours[key, default: .init()].add(bucket, requestsVerified: requestsVerified)
        } else {
            unallocated.add(bucket, requestsVerified: requestsVerified)
        }
    }
}

private struct DeviceUsageAccumulator {
    var tokens: Int64 = 0
    var input: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    var reasoning: Int64 = 0
    var unpriced: Int64 = 0
    var records: Int64 = 0
    var cost: Double?
    var requests: Int64?
    var measured = UsageRequestSample(requests: 0, tokens: 0, records: 0, estimatedCostUsd: 0)
    var hasMissingRequests = false
    var fastTokens: Int64?
    var fastCost: Double?
    var cacheSavings: Double?
    var pricedCacheTokens: Int64 = 0
    var activeDates: Set<String> = []
    var partialDates: Set<String> = []

    mutating func add(_ bucket: DeviceUsageSnapshot.Bucket, requestsVerified: Bool) {
        let value = bucket.summary
        tokens += value.tokens
        input += value.tokenBreakdown.input
        output += value.tokenBreakdown.output
        cacheRead += value.tokenBreakdown.cacheRead
        cacheWrite += value.tokenBreakdown.cacheWrite
        reasoning += value.tokenBreakdown.reasoning
        records += value.recordCount
        unpriced += value.unpricedTokens
        if let n = value.knownEstimatedCostUsd { cost = (cost ?? 0) + n }
        if requestsVerified, let n = value.requests { requests = (requests ?? 0) + n }
        else if value.recordCount > 0 || value.tokens > 0 { hasMissingRequests = true }
        if let sample = value.measuredRequests(verifiedCount: requestsVerified) { measured.add(sample) }
        if let n = value.fastTokens { fastTokens = (fastTokens ?? 0) + n }
        if let n = value.fastEstimatedCostUsd { fastCost = (fastCost ?? 0) + n }
        if let amount = value.knownCacheSavingsUsd, let priced = value.pricedCacheTokens {
            cacheSavings = (cacheSavings ?? 0) + amount
            pricedCacheTokens += priced
        } else if let amount = bucket.cacheSavingsUSD {
            cacheSavings = (cacheSavings ?? 0) + amount
            pricedCacheTokens += value.tokenBreakdown.cacheRead + value.tokenBreakdown.cacheWrite
        }
        if value.tokens > 0 { activeDates.insert(bucket.date) }
        if (value.partialDays ?? 0) > 0 { partialDates.insert(bucket.date) }
    }

    var summary: UsageSummary {
        let status: String
        if records == 0 { status = "empty" }
        else if cost == nil { status = "unknown" }
        else if unpriced > 0 { status = "partial" }
        else { status = "complete" }
        var result = UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: input, output: output,
                              cacheRead: cacheRead, cacheWrite: cacheWrite, reasoning: reasoning),
                            knownEstimatedCostUsd: cost, unpricedTokens: unpriced, costStatus: status,
                            recordCount: records, activeDays: Int64(activeDates.count), partialDays: Int64(partialDates.count),
                            requests: hasMissingRequests ? nil : requests, fastTokens: fastTokens, fastEstimatedCostUsd: fastCost,
                            knownCacheSavingsUsd: cacheSavings, pricedCacheTokens: pricedCacheTokens)
        if measured.records > 0, result.measuredRequests() != measured {
            result.requestSample = measured
        }
        return result
    }
}
