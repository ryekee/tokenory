// [INPUT]: Versioned aggregate snapshots for two devices.
// [OUTPUT]: Checks replacement, additive totals, mixed-generation forecasts and samples, scoped model and subagent totals, and unique day/model counts.
// [POS]: Snapshot wire format and shared Overview calculations.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class DeviceUsageSnapshotTests: XCTestCase {
    private let firstDay = "2026-11-21"
    private let secondDay = "2026-11-22"

    private func bucket(_ date: String, hour: Int?, tokens: Int64, cost: Double?,
                        client: String = "codex", child: Bool = false, requests: Int64? = nil,
                        records: Int64 = 1, partialDays: Int64 = 1) -> DeviceUsageSnapshot.Bucket {
        let breakdown = TokenBreakdown(input: tokens - 1, output: 1, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let summary = UsageSummary(tokens: tokens, tokenBreakdown: breakdown, knownEstimatedCostUsd: cost,
                                   unpricedTokens: cost == nil ? tokens : 0, costStatus: cost == nil ? "unknown" : "complete",
                                   recordCount: records, activeDays: 1, partialDays: partialDays, requests: requests,
                                   fastTokens: child ? tokens : nil, fastEstimatedCostUsd: child ? cost : nil)
        return .init(date: date, hour: hour, client: client, provider: "provider", model: "model",
                     source: hour == nil ? "tokens-ci" : "local", isSubagent: child, summary: summary)
    }

    private func snapshot(_ rows: [DeviceUsageSnapshot.Bucket], starts: [DeviceUsageSnapshot.StartCount] = []) -> DeviceUsageSnapshot {
        DeviceUsageSnapshot(schemaVersion: 1, revision: 4, timezone: "Asia/Shanghai", buckets: rows, subagentStarts: starts)
    }

    func testInsightHistoryAndHoursRespectDifferentDateWindowsAndLegacyRequestCounts() throws {
        let legacy = snapshot([bucket(firstDay, hour: 18, tokens: 24, cost: 1),
                               bucket(secondDay, hour: 22, tokens: 48, cost: 1, requests: 2, records: 2)])
        let other = snapshot([bucket(secondDay, hour: nil, tokens: 10, cost: nil, client: "claude")])
        let filter = UsageFilter(from: secondDay, to: secondDay, client: "codex")
        let devices = ["a": legacy, "b": other]
        let context = DeviceUsageSnapshot.insightContext(devices: devices, filter: filter)
        let report = DeviceUsageSnapshot.overview(devices: devices, filter: filter)
        XCTAssertEqual(context.revision, report.revision)
        XCTAssertEqual(context.history.map(\.key), [firstDay, secondDay])
        XCTAssertEqual(context.hourlyTokens[22], 48)
        XCTAssertEqual(context.hourlyTokens.reduce(0, +), 48)
        XCTAssertNil(report.summary.requests)
        var current = legacy
        current.completeRequestCountsOnly = true
        let roundTrip = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(DeviceUsageSnapshot.overview(devices: ["a": roundTrip], filter: filter).summary.requests, 2)
        XCTAssertNil(DeviceUsageSnapshot.overview(devices: ["a": roundTrip, "b": other],
                                                  filter: UsageFilter(from: secondDay, to: secondDay)).summary.requests)
    }

    func testForecastRespectsDeviceAndToolScopeAndFallsBackForLegacyCounts() throws {
        let dates = (10...17).map { "2026-11-\($0)" }
        let local = snapshot(dates.map { bucket($0, hour: 9, tokens: 100, cost: 1, requests: 1, partialDays: 0) })
        var other = snapshot(dates.flatMap { day in [
            bucket(day, hour: 10, tokens: 300, cost: 2, requests: 2, records: 2, partialDays: 0),
            bucket(day, hour: 11, tokens: 800, cost: 8, client: "claude", partialDays: 0)
        ] })
        let filter = UsageFilter(from: "2026-11-17", to: "2026-11-17", client: "codex")
        let now = try XCTUnwrap(Localization.date("2026-11-18"))
        func forecast(_ devices: [String: DeviceUsageSnapshot]) throws -> NextMonthForecast {
            let context = DeviceUsageSnapshot.insightContext(devices: devices, filter: filter)
            let report = DeviceUsageSnapshot.overview(devices: devices, filter: filter)
            return try XCTUnwrap(DesktopUsageInsights(report: report, filter: filter, calendar: Localization.reportingCalendar,
                history: context.history, hourlyTokens: context.hourlyTokens, now: now).nextMonthForecast)
        }
        XCTAssertEqual(try forecast(["a": local]).requests, 31)
        let legacy = try forecast(["a": local, "b": other])
        XCTAssertNil(legacy.requests)
        XCTAssertEqual(legacy.tokens, 12_400)
        XCTAssertEqual(legacy.cost, 93)
        other.completeRequestCountsOnly = true
        let current = try forecast(["a": local, "b": other])
        XCTAssertEqual(current.requests, 93)
        XCTAssertEqual(current.tokens, legacy.tokens)
        XCTAssertEqual(current.cost, legacy.cost)
    }

    func testRequestVolumeCombinesOnlyMatchedRecordsAcrossSnapshotGenerations() throws {
        var local = snapshot([
            bucket(firstDay, hour: 11, tokens: 20, cost: 1, requests: 2, records: 2),
            bucket(secondDay, hour: 10, tokens: 60, cost: 2, requests: 3, records: 3)
        ])
        local.completeRequestCountsOnly = true
        let remote = snapshot([
            bucket(firstDay, hour: 11, tokens: 1000, cost: 10, requests: 2, records: 2),
            bucket(secondDay, hour: 10, tokens: 40, cost: 1, requests: 1),
            bucket(secondDay, hour: 12, tokens: 700, cost: nil, requests: 0)
        ])
        let devices = ["local": local, "remote": remote]
        let filter = UsageFilter(from: firstDay, to: secondDay)
        let report = DeviceUsageSnapshot.overview(devices: devices, filter: filter)
        let history = DeviceUsageSnapshot.insightContext(devices: devices, filter: filter)
        let insights = DesktopUsageInsights(report: report, filter: filter, calendar: Localization.reportingCalendar,
                                           history: history.history, hourlyTokens: history.hourlyTokens,
                                           now: try XCTUnwrap(Localization.date(secondDay)))
        XCTAssertNil(report.summary.requests)
        XCTAssertEqual(report.summary.tokens, 1820)
        XCTAssertEqual(insights.requestCount, 6)
        XCTAssertEqual(insights.tokensPerRequest, 20)
        XCTAssertTrue(insights.requestCoveragePartial)
        XCTAssertEqual(insights.dailyTokensPerRequest.map(\.averageTokens), [10, 25])
        XCTAssertNil(insights.costPerRequest)
        let localOnly = DeviceUsageSnapshot.overview(devices: ["local": local], filter: filter)
        XCTAssertEqual(localOnly.summary.measuredRequests()?.requests, 5)
        XCTAssertNil(localOnly.summary.requestSample)
    }

    func testUnpricedZeroTokenRequestKeepsItsUnknownCostAcrossDevices() {
        func row(tokens: Int64, cost: Double?, requests: Int64?, records: Int64 = 1,
                 sample: UsageRequestSample? = nil) -> DeviceUsageSnapshot.Bucket {
            let summary = UsageSummary(tokens: tokens,
                                       tokenBreakdown: .init(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                       knownEstimatedCostUsd: cost, unpricedTokens: cost == nil ? tokens : 0,
                                       costStatus: cost == nil ? "unknown" : "complete", recordCount: records,
                                       activeDays: tokens > 0 ? 1 : 0, partialDays: 0, requests: requests, requestSample: sample)
            return .init(date: firstDay, hour: 12, client: "codex", provider: "p", model: "m",
                         source: "local", isSubagent: false, summary: summary)
        }

        let expected = UsageRequestSample(requests: 3, tokens: 120, records: 2, estimatedCostUsd: nil)
        let filter = UsageFilter(from: firstDay, to: firstDay)
        let priced = snapshot([row(tokens: 120, cost: 1.25, requests: 2)])
        let unpriced = snapshot([row(tokens: 0, cost: nil, requests: 1)])
        var grouped = snapshot([row(tokens: 120, cost: 1.25, requests: 3, records: 2, sample: expected)])
        grouped.completeRequestCountsOnly = true
        // A legacy multi-record bucket has no verified counts to add to the sample.
        let legacy = snapshot([row(tokens: 300, cost: 5, requests: 2, records: 3)])
        for devices in [["a": priced, "b": unpriced], ["a": grouped], ["a": grouped, "legacy": legacy]] {
            let report = DeviceUsageSnapshot.overview(devices: devices, filter: filter)
            let context = DeviceUsageSnapshot.insightContext(devices: devices, filter: filter)
            XCTAssertEqual(report.summary.measuredRequests(), expected)
            XCTAssertEqual(context.history.first?.summary.measuredRequests(), expected)
            let insights = DesktopUsageInsights(report: report, filter: filter, calendar: Localization.reportingCalendar,
                                               history: context.history, hourlyTokens: context.hourlyTokens)
            XCTAssertEqual(insights.tokensPerRequest, 40)
            XCTAssertNil(insights.costPerRequest)
        }
    }

    func testCacheSavingsMergeIncludesLegacyTotalsAndTracksMissingRates() throws {
        func device(_ day: String, known: Double?, priced: Int64?, legacy: Double?) -> DeviceUsageSnapshot {
            let mix = TokenBreakdown(input: 0, output: 0, cacheRead: 80, cacheWrite: 20, reasoning: 0)
            let summary = UsageSummary(tokens: 100, tokenBreakdown: mix, knownEstimatedCostUsd: 1,
                                       unpricedTokens: 0, costStatus: "complete", recordCount: 1,
                                       activeDays: 1, partialDays: 0, requests: 1,
                                       knownCacheSavingsUsd: known, pricedCacheTokens: priced)
            let row = DeviceUsageSnapshot.Bucket(date: day, hour: 9, client: "claude", provider: "p",
                                                model: "m", source: "local", isSubagent: false,
                                                summary: summary, cacheSavingsUSD: legacy)
            return snapshot([row])
        }
        let devices = ["full": device(firstDay, known: nil, priced: nil, legacy: -0.2),
                       "partial": device(secondDay, known: 1.5, priced: 50, legacy: nil),
                       "unknown": device(secondDay, known: nil, priced: nil, legacy: nil)]
        let all = DeviceUsageSnapshot.overview(devices: devices, filter: .init()).summary
        XCTAssertEqual(all.knownCacheSavingsUsd, 1.3)
        XCTAssertEqual(all.pricedCacheTokens, 150)
        let selected = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: firstDay)).summary
        XCTAssertEqual(selected.knownCacheSavingsUsd, -0.2)
        XCTAssertEqual(selected.pricedCacheTokens, 100)
    }

    func testDeviceReplacementAndSharedModelDayKeepFullTokenTotals() throws {
        let first = snapshot([bucket(firstDay, hour: 11, tokens: 30, cost: 0.3, child: true)])
        let second = snapshot([bucket(firstDay, hour: nil, tokens: 20, cost: nil, client: "other")])
        var devices = ["a": first, "b": second]
        devices["a"] = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: JSONEncoder().encode(first))
        let report = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: firstDay))
        XCTAssertEqual(report.summary.tokens, 50)
        XCTAssertEqual(report.summary.tokenBreakdown.input, 48)
        XCTAssertEqual(report.summary.knownEstimatedCostUsd, 0.3)
        XCTAssertEqual(report.summary.unpricedTokens, 20)
        XCTAssertEqual(report.summary.costStatus, "partial")
        XCTAssertEqual(report.summary.fastTokens, 30)
        XCTAssertEqual(report.codexSubagents?.tokens, 30)
        XCTAssertEqual(report.summary.activeDays, 1)
        XCTAssertEqual(report.summary.partialDays, 1)
        XCTAssertEqual(report.models.map(\.key), ["model"])
        XCTAssertEqual(report.models.first?.summary.tokens, 50)
        XCTAssertEqual(report.clients.map(\.key), ["codex", "other"])
        XCTAssertEqual(report.hourly?.buckets.first?.key, firstDay + "T11:00:00+08:00")
        XCTAssertEqual(report.hourly?.unallocated.tokens, 20)
        XCTAssertEqual(report.details.count, 0)
        devices["a"] = snapshot([bucket(firstDay, hour: 11, tokens: 42, cost: 0)])
        XCTAssertEqual(DeviceUsageSnapshot.overview(devices: devices, filter: .init()).summary.tokens, 62)
    }

    func testScopedSubagentStartsAndAnnualActivityKeepSeparateDateRanges() {
        let starts: [DeviceUsageSnapshot.StartCount] = [
            .init(date: firstDay, provider: nil, model: nil, nearestBefore: firstDay, nearestAfter: firstDay, count: 1),
            .init(date: firstDay, provider: nil, model: "model", nearestBefore: nil, nearestAfter: secondDay, count: 1)
        ]
        let devices = ["a": snapshot([bucket(secondDay, hour: 10, tokens: 80, cost: nil, child: true)], starts: starts)]
        let full = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: secondDay, model: "model"))
        XCTAssertEqual(full.codexSubagents?.starts, 1)
        XCTAssertEqual(full.codexSubagents?.tokens, 80)
        XCTAssertNil(full.codexSubagents?.cost?.knownEstimatedCostUsd)
        XCTAssertEqual(full.codexSubagents?.cost?.unpricedTokens, 80)
        let filter = UsageFilter(from: firstDay, to: firstDay, model: "model")
        XCTAssertNil(DeviceUsageSnapshot.overview(devices: devices, filter: filter).codexSubagents)
        let activity = DeviceUsageSnapshot.activity(devices: devices, filter: filter, from: firstDay, to: secondDay)
        XCTAssertEqual(activity.daily.first?.summary.tokens, 80)
        XCTAssertEqual(activity.modelDays.first?.date, secondDay)
        XCTAssertEqual(activity.hourly?.buckets.first?.key, "10")
        XCTAssertEqual(DeviceUsageSnapshot.overview(devices: devices, filter: .init(source: "tokens-ci")).summary.tokens, 0)
    }

    func testModelsByToolUseFilteredBucketsAcrossDevices() throws {
        let first = snapshot([
            bucket(firstDay, hour: 11, tokens: 30, cost: 0.3, child: true),
            bucket(secondDay, hour: 8, tokens: 300, cost: 3.0)
        ])
        let second = snapshot([
            bucket(firstDay, hour: nil, tokens: 20, cost: nil),
            bucket(firstDay, hour: 13, tokens: 15, cost: 0.0, client: "other")
        ])
        let devices = ["a": first, "b": second]
        let report = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: firstDay))
        let model = try XCTUnwrap(report.clientModels?["codex"]?.first)
        XCTAssertEqual(model.key, "model")
        XCTAssertEqual(model.summary.tokens, 50)
        XCTAssertEqual(model.summary.activeDays, 1)
        XCTAssertEqual(model.summary.costStatus, "partial")
        XCTAssertEqual(model.summary.knownEstimatedCostUsd, 0.3)
        XCTAssertEqual(model.summary.unpricedTokens, 20)
        XCTAssertEqual(model.summary.fastTokens, 30)
        XCTAssertEqual(model.summary.fastEstimatedCostUsd, 0.3)
        XCTAssertEqual(report.clientModels?["other"]?.first?.summary.tokens, 15)
        let imported = DeviceUsageSnapshot.overview(devices: devices, filter: .init(source: "tokens-ci"))
        XCTAssertEqual(imported.clientModels?["codex"]?.first?.summary.tokens, 20)
        XCTAssertNil(imported.clientModels?["other"])
    }

    func testFutureSnapshotSchemaIsRejected() {
        let future = Data(#"{"schemaVersion":2,"revision":0,"timezone":"UTC","buckets":[],"subagentStarts":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(DeviceUsageSnapshot.self, from: future))
    }

    func testRemoteAntigravitySubagentsKeepTheirToolAndFilterScope() throws {
        let local = snapshot([
            bucket(firstDay, hour: 11, tokens: 80, cost: 0.2, client: "antigravity-cli")
        ])
        // Build the additive v1 fields on the wire. The local Mac still has a legacy snapshot.
        let remoteBase = snapshot([
            bucket(secondDay, hour: 9, tokens: 50, cost: nil, client: "antigravity"),
            bucket(secondDay, hour: 10, tokens: 10, cost: 0.1, client: "antigravity")
        ])
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(remoteBase)) as? [String: Any])
        var buckets = try XCTUnwrap(payload["buckets"] as? [[String: Any]])
        buckets[0]["isAntigravitySubagent"] = true
        payload["buckets"] = buckets
        payload["antigravitySubagentStarts"] = [
            ["client": "antigravity", "date": firstDay, "nearestBefore": firstDay, "nearestAfter": firstDay, "count": 1],
            ["client": "antigravity", "date": firstDay, "model": "model", "nearestAfter": secondDay, "count": 1]
        ]
        let remote = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: JSONSerialization.data(withJSONObject: payload))
        let republished = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: JSONEncoder().encode(remote))
        let devices = ["local": local, "remote": republished]

        let aggregate = DeviceUsageSnapshot.overview(devices: devices, filter: .init())
        XCTAssertEqual(aggregate.summary.tokens, 140)
        XCTAssertEqual(aggregate.antigravitySubagents?.tokens, 50)
        XCTAssertEqual(aggregate.antigravitySubagents?.starts, 1)
        XCTAssertEqual(aggregate.antigravitySubagents?.cost?.unpricedTokens, 50)
        XCTAssertEqual(aggregate.antigravitySubagents?.conversations.count, 0)
        XCTAssertNil(aggregate.codexSubagents)
        XCTAssertEqual(aggregate.subagents(forTool: "antigravity")?.tokens, 50)
        XCTAssertNil(aggregate.subagents(forTool: "antigravity-cli"))
        let cli = DeviceUsageSnapshot.overview(devices: devices, filter: .init(client: "antigravity-cli"))
        XCTAssertEqual(cli.summary.tokens, 80)
        XCTAssertNil(cli.antigravitySubagents)
        let firstDayOnly = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: firstDay, model: "model"))
        XCTAssertNil(firstDayOnly.antigravitySubagents)
        let bothDays = DeviceUsageSnapshot.overview(devices: devices, filter: .init(from: firstDay, to: secondDay, model: "model"))
        XCTAssertEqual(bothDays.antigravitySubagents?.starts, 1)
        XCTAssertEqual(bothDays.antigravitySubagents?.tokens, 50)
    }

    func testAntigravityRankingUsesOnlyTheMatchingToolReport() throws {
        let empty = DeviceUsageSnapshot.overview(devices: ["mac": snapshot([])], filter: .init())
        let payload: [String: Any] = [
            "revision": 4, "summary": try JSONSerialization.jsonObject(with: JSONEncoder().encode(empty.summary)),
            "daily": [], "clients": [], "providers": [], "models": [], "details": [],
            "antigravitySubagents": ["starts": 1, "tokens": 60, "conversations": []],
            "antigravitySubagentsByClient": ["antigravity": ["starts": 1, "tokens": 60, "conversations": []]]
        ]
        let report = try JSONDecoder().decode(UsageReport.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(report.subagents(forTool: "antigravity")?.starts, 1)
        XCTAssertEqual(report.subagents(forTool: "antigravity")?.tokens, 60)
        XCTAssertNil(report.subagents(forTool: "antigravity-cli"))
    }
}
