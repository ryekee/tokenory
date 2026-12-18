// [INPUT]: Synthetic wire JSON, legacy cloud manifests, multi-Mac annual recap payloads, and bundled 2026 chronicle.
// [OUTPUT]: Verification of wire decoding, backward-compatible yearly CloudKit sync, deterministic multi-Mac merge, chronicle matching, and light-user degradation.
import Foundation
import XCTest
@testable import Tokenory

private actor FakeRecapCloud: DeviceCloudTransport {
    var account = "account-recap"
    var manifests: [String: DeviceCloudManifest] = [:]
    var revisions: [String: Int] = [:]
    var assets: [String: [UUID: Data]] = [:]
    var writes = 0
    var downloads = 0

    func accountID() throws -> String { account }

    func head(account: String, createZone: Bool) throws -> DeviceCloudHead {
        let tag = revisions[account].map(String.init)
        return .init(manifest: manifests[account] ?? .init(), version: tag.map { Data($0.utf8) }, changeTag: tag)
    }

    func commit(account: String, previous: DeviceCloudHead, next: DeviceCloudManifest,
                write: DeviceCloudWrite?, removing: UUID?) async throws {
        let current = try head(account: account, createZone: false)
        guard previous.changeTag == current.changeTag else { throw DeviceCloudError.conflict }
        if previous.version != nil && current.manifest.epoch != next.epoch { assets[account] = [:] }
        if let write { writes += 1; assets[account, default: [:]][write.id] = write.bytes }
        if let removing { assets[account]?.removeValue(forKey: removing) }
        manifests[account] = next
        revisions[account, default: 0] += 1
    }

    func payloads(account: String, ids: [UUID]) throws -> [UUID: Data] {
        downloads += ids.count
        return assets[account, default: [:]].filter { ids.contains($0.key) }
    }
}

final class AnnualRecapTests: XCTestCase {
    private func makeCloudSyncPair(_ transport: FakeRecapCloud) -> (DeviceCloudSync, DeviceCloudSync) {
        let suite = "ee.ryek.tokenory.recap-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return (
            DeviceCloudSync(backend: transport, preferences: .init(defaults: defaults, host: "Mac-A")),
            DeviceCloudSync(backend: transport, preferences: .init(defaults: defaults, host: "Mac-B"))
        )
    }

    private func loadBundled2026Chronicle() throws -> AnnualRecapChronicle {
        if let bundled = AnnualRecapChronicle.load(year: 2026, bundle: .main) {
            return bundled
        }
        // Fallback for running from source tree before XcodeGen copies the new resource.
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Tokenory/Resources/RecapChronicles/2026.json")
        let data = try Data(contentsOf: sourceURL)
        return try JSONDecoder().decode(AnnualRecapChronicle.self, from: data)
    }

    // MARK: - 1. Wire JSON Decoding

    func testWireJSONDecoding() throws {
        let yearsJSON = Data(#"{"years":[2025,2026]}"#.utf8)
        let yearsResponse = try JSONDecoder().decode(AvailableRecapYearsResponse.self, from: yearsJSON)
        XCTAssertEqual(yearsResponse.years, [2025, 2026])

        let payloadJSON = Data("""
        {
          "schemaVersion": 1,
          "year": 2026,
          "revision": 42,
          "timezone": "Asia/Shanghai",
          "dateMin": "2026-01-09",
          "dateMax": "2026-12-19",
          "activeDays": 2,
          "totalTokens": 1500000,
          "totalInput": 300000,
          "totalOutput": 100000,
          "totalCacheRead": 1000000,
          "totalCacheWrite": 80000,
          "totalReasoning": 20000,
          "totalCostUsd": 12.5,
          "unpricedTokens": 0,
          "cacheSavingsUsd": 37.5,
          "pricedCacheTokens": 1000000,
          "totalRequests": 80,
          "totalAgentWorkMs": 7200000,
          "dailyTokens": {"2026-01-09": 500000, "2026-01-10": 1000000},
          "dailyCostUsd": {"2026-01-09": 4.0, "2026-01-10": 8.5},
          "dailyAgentWorkMs": {"2026-01-10": 7200000},
          "months": [{
            "month": "2026-01",
            "tokens": 1500000,
            "costUsd": 12.5,
            "topClient": "codex",
            "clientTokens": {"codex": 1500000},
            "topModel": "gpt-5.2-codex",
            "topModelTokens": 1500000,
            "modelTokens": {"gpt-5.2-codex": 1500000},
            "speedTokens": {"standard": 1500000},
            "effortCounts": {"xhigh": 12},
            "turns": 15,
            "totalToolCalls": 90,
            "codexSubagents": 3,
            "antigravitySubagents": 0,
            "claudeSubagents": 0
          }],
          "clients": [{
            "client": "codex",
            "tokens": 1500000,
            "costUsd": 12.5,
            "activeDays": 2,
            "firstDate": "2026-01-09",
            "lastDate": "2026-01-10"
          }],
          "models": [{
            "model": "gpt-5.2-codex",
            "provider": "openai",
            "tokens": 1500000,
            "costUsd": 12.5,
            "activeDays": 2,
            "firstDate": "2026-01-09",
            "lastDate": "2026-01-10"
          }],
          "hourlyTokens": [100000,0,0,0,0,0,0,0,0,400000,1000000,0,0,0,0,0,0,0,0,0,0,0,0,0],
          "hourlyHumanStarts": [1,0,0,0,0,0,0,0,0,4,10,0,0,0,0,0,0,0,0,0,0,0,0,0],
          "weekdayTokens": [0,0,0,0,500000,1000000,0],
          "effortCounts": {"xhigh": 12},
          "speedTokens": {"standard": 1500000},
          "totalTurns": 15,
          "totalToolCalls": 90,
          "peakDays": [{
            "date": "2026-01-10",
            "tokens": 1000000,
            "costUsd": 8.5,
            "topClient": "codex",
            "topModel": "gpt-5.2-codex"
          }],
          "topHumanNights": [{
            "date": "2026-01-09",
            "hour": 0,
            "client": "codex",
            "tokens": 100000,
            "turns": 1
          }],
          "topAutoRuns": [{
            "date": "2026-01-10",
            "hour": 10,
            "client": "codex",
            "model": "gpt-5.2-codex",
            "tokens": 400000,
            "toolCalls": 30,
            "durationMs": 1800000
          }],
          "subagents": {
            "total": 3,
            "codexTotal": 3,
            "codexMaxDepth": 2,
            "codexTopNames": {"reviewer": 3},
            "codexPeakDay": "2026-01-10",
            "codexPeakCount": 3,
            "antigravityTotal": 0,
            "antigravityTopNames": {},
            "claudeTotal": 0
          }
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: payloadJSON)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.year, 2026)
        XCTAssertEqual(decoded.totalTokens, 1_500_000)
        XCTAssertEqual(decoded.months.first?.topModel, "gpt-5.2-codex")
        XCTAssertEqual(decoded.subagents.codexMaxDepth, 2)
        XCTAssertEqual(decoded.topAutoRuns.first?.toolCalls, 30)
    }

    // MARK: - 2. Backward-Compatible Manifest & Per-Year CloudKit Sync

    func testLegacyManifestWithoutAnnualRecapsDecodesCleanly() throws {
        let epoch = UUID()
        let grant = UUID()
        let payload = UUID()
        let legacyJSON = Data("""
        {
          "epoch": "\(epoch.uuidString)",
          "devices": {
            "mac-legacy": {
              "grant": "\(grant.uuidString)",
              "sequence": 7,
              "deviceName": "MacBook Pro",
              "payload": "\(payload.uuidString)",
              "payloadGrant": "\(grant.uuidString)",
              "revision": 99,
              "digest": "abc123"
            }
          }
        }
        """.utf8)

        let manifest = try JSONDecoder().decode(DeviceCloudManifest.self, from: legacyJSON)
        XCTAssertEqual(manifest.epoch, epoch)
        let entry = try XCTUnwrap(manifest.devices["mac-legacy"])
        XCTAssertEqual(entry.deviceName, "MacBook Pro")
        XCTAssertNil(entry.annualRecaps)
    }

    func testPublishAndFetchAnnualRecapsAcrossDevicesWithoutAffectingMainSnapshots() async throws {
        let cloud = FakeRecapCloud()
        let (macA, macB) = makeCloudSyncPair(cloud)
        try await macA.enable()
        try await macB.enable()

        // Main snapshot published on Mac A remains untouched.
        let mainBytes = Data("{\"main\":1}".utf8)
        try await macA.publish(mainBytes, revision: 1)

        // Publish 2026 recap from both Macs.
        let recapA = Data("{\"device\":\"A\",\"year\":2026}".utf8)
        let recapB = Data("{\"device\":\"B\",\"year\":2026}".utf8)
        try await macA.publishAnnualRecap(year: 2026, data: recapA, finalized: false)
        try await macB.publishAnnualRecap(year: 2026, data: recapB, finalized: true)

        // Re-publishing identical bytes & finalized state should be a no-op write.
        let writesBeforeNoop = await cloud.writes
        try await macA.publishAnnualRecap(year: 2026, data: recapA, finalized: false)
        let writesAfterNoop = await cloud.writes
        XCTAssertEqual(writesBeforeNoop, writesAfterNoop)

        // Marking finalized without changing bytes updates manifest without rewriting payload blob.
        try await macA.publishAnnualRecap(year: 2026, data: recapA, finalized: true)
        let writesAfterFinalize = await cloud.writes
        XCTAssertEqual(writesAfterFinalize, writesAfterNoop)

        let fetchedAll = try await macA.fetchAnnualRecaps(year: 2026)
        XCTAssertEqual(fetchedAll.count, 2)
        XCTAssertTrue(fetchedAll.allSatisfy { $0.year == 2026 && $0.finalized })
        XCTAssertEqual(Set(fetchedAll.map(\.data)), [recapA, recapB])

        let fetchedRemoteOnly = try await macA.fetchAnnualRecaps(year: 2026, excludingLocal: true)
        XCTAssertEqual(fetchedRemoteOnly.count, 1)
        XCTAssertEqual(fetchedRemoteOnly.first?.data, recapB)

        // Another year with no uploads returns empty cleanly.
        let fetched2025 = try await macA.fetchAnnualRecaps(year: 2025)
        XCTAssertTrue(fetched2025.isEmpty)

        // Main snapshot flow still returns only the main snapshot.
        let mainSnapshots = try await macB.snapshots()
        XCTAssertEqual(mainSnapshots.count, 1)
        XCTAssertEqual(mainSnapshots.first?.data, mainBytes)
    }

    // MARK: - 3. Deterministic Multi-Mac Merge

    func testMultiMacMergeIsDeterministicAndComputesDerivedMetrics() throws {
        let macA = AnnualRecapDevicePayload(
            schemaVersion: 1,
            year: 2026,
            revision: 10,
            timezone: "Asia/Shanghai",
            dateMin: "2026-01-09",
            dateMax: "2026-05-02",
            activeDays: 3,
            totalTokens: 1_000_000,
            totalInput: 100_000,
            totalOutput: 50_000,
            totalCacheRead: 800_000,
            totalCacheWrite: 50_000,
            totalReasoning: 0,
            totalCostUsd: 10.0,
            unpricedTokens: 0,
            cacheSavingsUsd: 40.0,
            pricedCacheTokens: 800_000,
            totalRequests: 50,
            totalAgentWorkMs: 3_600_000,
            dailyTokens: [
                "2026-05-01": 400_000,
                "2026-05-02": 300_000,
                "2026-01-09": 300_000
            ],
            dailyCostUsd: ["2026-05-01": 4.0, "2026-05-02": 3.0, "2026-01-09": 3.0],
            dailyAgentWorkMs: ["2026-05-01": 3_600_000],
            months: [
                AnnualRecapMonth(
                    month: "2026-01", tokens: 300_000, costUsd: 3.0, topClient: "codex",
                    clientTokens: ["codex": 300_000], topModel: "gpt-5.2-codex", topModelTokens: 300_000,
                    modelTokens: ["gpt-5.2-codex": 300_000], speedTokens: ["standard": 300_000],
                    effortCounts: ["xhigh": 10], turns: 10, totalToolCalls: 40,
                    codexSubagents: 20, antigravitySubagents: 0, claudeSubagents: 0
                ),
                AnnualRecapMonth(
                    month: "2026-02", tokens: 200_000, costUsd: 2.0, topClient: "codex",
                    clientTokens: ["codex": 200_000], topModel: "gpt-5.2-codex", topModelTokens: 200_000,
                    modelTokens: ["gpt-5.2-codex": 200_000], speedTokens: ["standard": 200_000],
                    effortCounts: [:], turns: 5, totalToolCalls: 20,
                    codexSubagents: 10, antigravitySubagents: 0, claudeSubagents: 0
                ),
                AnnualRecapMonth(
                    month: "2026-05", tokens: 500_000, costUsd: 5.0, topClient: "claude",
                    clientTokens: ["claude": 500_000], topModel: "claude-opus-4-8", topModelTokens: 500_000,
                    modelTokens: ["claude-opus-4-8": 500_000], speedTokens: ["standard": 500_000],
                    effortCounts: ["xhigh": 15], turns: 15, totalToolCalls: 80,
                    codexSubagents: 0, antigravitySubagents: 0, claudeSubagents: 5
                )
            ],
            clients: [
                AnnualRecapClient(client: "codex", tokens: 500_000, costUsd: 5.0, activeDays: 2, firstDate: "2026-01-09", lastDate: "2026-02-10"),
                AnnualRecapClient(client: "claude", tokens: 500_000, costUsd: 5.0, activeDays: 2, firstDate: "2026-05-01", lastDate: "2026-05-02")
            ],
            models: [
                AnnualRecapModel(model: "gpt-5.2-codex", provider: "openai", tokens: 500_000, costUsd: 5.0, activeDays: 2, firstDate: "2026-01-09", lastDate: "2026-02-10"),
                AnnualRecapModel(model: "claude-opus-4-8", provider: "anthropic", tokens: 500_000, costUsd: 5.0, activeDays: 2, firstDate: "2026-05-01", lastDate: "2026-05-02")
            ],
            hourlyTokens: [100_000] + Array(repeating: 0, count: 23),
            hourlyHumanStarts: [2] + Array(repeating: 0, count: 23),
            weekdayTokens: [100_000, 0, 0, 0, 900_000, 0, 0],
            effortCounts: ["xhigh": 25],
            speedTokens: ["standard": 1_000_000],
            totalTurns: 30,
            totalToolCalls: 140,
            peakDays: [
                AnnualRecapPeakDay(date: "2026-05-01", tokens: 400_000, costUsd: 4.0, topClient: "claude", topModel: "claude-opus-4-8")
            ],
            topHumanNights: [
                AnnualRecapHumanNight(date: "2026-05-01", hour: 0, client: "claude", tokens: 100_000, turns: 2)
            ],
            topAutoRuns: [],
            subagents: AnnualRecapSubagents(
                total: 35, codexTotal: 30, codexMaxDepth: 2, codexTopNames: ["worker": 30],
                codexPeakDay: "2026-05-01", codexPeakCount: 20, antigravityTotal: 0, antigravityTopNames: [:], claudeTotal: 5
            )
        )

        let macB = AnnualRecapDevicePayload(
            schemaVersion: 1,
            year: 2026,
            revision: 12,
            timezone: "Asia/Shanghai",
            dateMin: "2026-05-02",
            dateMax: "2026-05-04",
            activeDays: 3,
            totalTokens: 1_000_000,
            totalInput: 100_000,
            totalOutput: 50_000,
            totalCacheRead: 800_000,
            totalCacheWrite: 50_000,
            totalReasoning: 0,
            totalCostUsd: 10.0,
            unpricedTokens: 0,
            cacheSavingsUsd: 40.0,
            pricedCacheTokens: 800_000,
            totalRequests: 50,
            totalAgentWorkMs: 7_200_000,
            dailyTokens: [
                "2026-05-02": 500_000,
                "2026-05-03": 300_000,
                "2026-05-04": 200_000
            ],
            dailyCostUsd: ["2026-05-02": 5.0, "2026-05-03": 3.0, "2026-05-04": 2.0],
            dailyAgentWorkMs: ["2026-05-02": 7_200_000],
            months: [
                AnnualRecapMonth(
                    month: "2026-05", tokens: 1_000_000, costUsd: 10.0, topClient: "claude",
                    clientTokens: ["claude": 1_000_000], topModel: "claude-opus-4-8", topModelTokens: 1_000_000,
                    modelTokens: ["claude-opus-4-8": 1_000_000], speedTokens: ["fast": 1_000_000],
                    effortCounts: ["ultra": 10], turns: 20, totalToolCalls: 100,
                    codexSubagents: 25, antigravitySubagents: 0, claudeSubagents: 0
                )
            ],
            clients: [
                AnnualRecapClient(client: "claude", tokens: 1_000_000, costUsd: 10.0, activeDays: 3, firstDate: "2026-04-08", lastDate: "2026-05-04")
            ],
            models: [
                AnnualRecapModel(model: "claude-opus-4-8", provider: "anthropic", tokens: 1_000_000, costUsd: 10.0, activeDays: 3, firstDate: "2026-05-02", lastDate: "2026-05-04")
            ],
            hourlyTokens: Array(repeating: 0, count: 10) + [1_000_000] + Array(repeating: 0, count: 13),
            hourlyHumanStarts: Array(repeating: 0, count: 10) + [5] + Array(repeating: 0, count: 13),
            weekdayTokens: [0, 200_000, 0, 0, 0, 500_000, 300_000],
            effortCounts: ["ultra": 10],
            speedTokens: ["fast": 1_000_000],
            totalTurns: 20,
            totalToolCalls: 100,
            peakDays: [
                AnnualRecapPeakDay(date: "2026-05-02", tokens: 500_000, costUsd: 5.0, topClient: "claude", topModel: "claude-opus-4-8")
            ],
            topHumanNights: [],
            topAutoRuns: [],
            subagents: AnnualRecapSubagents(
                total: 25, codexTotal: 25, codexMaxDepth: 3, codexTopNames: ["worker": 25],
                codexPeakDay: "2026-05-01", codexPeakCount: 15, antigravityTotal: 0, antigravityTopNames: [:], claudeTotal: 0
            )
        )

        let chronicle = try loadBundled2026Chronicle()
        let reportAB = AnnualRecapReport.merge(payloads: [macA, macB], year: 2026, chronicle: chronicle)
        let reportBA = AnnualRecapReport.merge(payloads: [macB, macA], year: 2026, chronicle: chronicle)

        // Order-independent determinism
        XCTAssertEqual(reportAB, reportBA)

        // Merged totals & derived rates
        XCTAssertEqual(reportAB.deviceCount, 2)
        XCTAssertEqual(reportAB.totalTokens, 2_000_000)
        XCTAssertEqual(reportAB.activeDays, 5) // 01-09, 05-01, 05-02, 05-03, 05-04
        XCTAssertEqual(reportAB.dailyAvgTokens, 400_000)
        XCTAssertEqual(reportAB.longestStreak, 4) // 05-01 through 05-04 across both Macs
        XCTAssertEqual(reportAB.longestStreakStart, "2026-05-01")
        XCTAssertEqual(reportAB.longestStreakEnd, "2026-05-04")
        XCTAssertEqual(reportAB.cacheHitRate, 1_600_000.0 / 1_900_000.0, accuracy: 0.0001)
        XCTAssertEqual(reportAB.cacheSavingsRate, 80.0 / 100.0, accuracy: 0.0001)

        // Peak day combines Mac A (300k) + Mac B (500k) on 2026-05-02 = 800k
        XCTAssertEqual(reportAB.peakDays.first?.date, "2026-05-02")
        XCTAssertEqual(reportAB.peakDays.first?.tokens, 800_000)

        // Crown spans merge consecutive months (2026-01 & 2026-02 -> gpt-5.2-codex; 2026-05 -> claude-opus-4-8)
        XCTAssertEqual(reportAB.crownSpans.count, 2)
        XCTAssertEqual(reportAB.crownSpans[0].model, "gpt-5.2-codex")
        XCTAssertEqual(reportAB.crownSpans[0].months, ["2026-01", "2026-02"])
        XCTAssertEqual(reportAB.crownSpans[1].model, "claude-opus-4-8")
        XCTAssertEqual(reportAB.crownSpans[1].tokens, 1_500_000)

        // Subagents summed across Macs (35 + 25 = 60 >= 50 -> orchestrator persona)
        XCTAssertEqual(reportAB.subagents.total, 60)
        XCTAssertEqual(reportAB.subagents.codexMaxDepth, 3)
        XCTAssertEqual(reportAB.subagents.codexPeakCount, 35)
        XCTAssertEqual(reportAB.persona.id, "orchestrator")
        XCTAssertTrue(reportAB.hasSubagents)
        XCTAssertTrue(reportAB.hasEffortData)
        XCTAssertTrue(reportAB.hasLateNightData)
        XCTAssertTrue(reportAB.hasCacheSavings)
    }

    // MARK: - 4. 2026 Chronicle Loading & Matching

    func test2026ChronicleLoadsSevenNodesAndMatchesPersonalFirstDates() throws {
        let chronicle = try loadBundled2026Chronicle()
        XCTAssertEqual(chronicle.year, 2026)
        XCTAssertEqual(chronicle.nodes.count, 7)
        XCTAssertEqual(chronicle.nodes.map(\.date), ["2026.01", "2026.04", "2026.05", "2026.07", "2026.09", "2026.11", "2026.12"])

        // Missing year returns nil safely
        XCTAssertNil(AnnualRecapChronicle.load(year: 2025))
        XCTAssertNil(AnnualRecapChronicle.load(year: 2099))

        let payload = AnnualRecapDevicePayload(
            schemaVersion: 1, year: 2026, revision: 1, timezone: "Asia/Shanghai",
            dateMin: "2026-01-09", dateMax: "2026-12-12", activeDays: 30,
            totalTokens: 10_000_000, totalInput: 2_000_000, totalOutput: 1_000_000,
            totalCacheRead: 7_000_000, totalCacheWrite: 0, totalReasoning: 0,
            totalCostUsd: 50, unpricedTokens: 0, cacheSavingsUsd: 100, pricedCacheTokens: 7_000_000,
            totalRequests: 100, totalAgentWorkMs: 0, dailyTokens: [:], dailyCostUsd: [:], dailyAgentWorkMs: [:],
            months: [],
            clients: [
                AnnualRecapClient(client: "codex", tokens: 6_000_000, costUsd: 30, activeDays: 20, firstDate: "2026-01-09", lastDate: "2026-12-12"),
                AnnualRecapClient(client: "claude", tokens: 4_000_000, costUsd: 20, activeDays: 10, firstDate: "2026-04-08", lastDate: "2026-06-30")
            ],
            models: [
                AnnualRecapModel(model: "gpt-5.2-codex", provider: "openai", tokens: 1_000_000, costUsd: 5, activeDays: 5, firstDate: "2026-01-09", lastDate: "2026-02-01"),
                AnnualRecapModel(model: "claude-opus-4-7", provider: "anthropic", tokens: 2_000_000, costUsd: 10, activeDays: 5, firstDate: "2026-04-20", lastDate: "2026-05-15"),
                AnnualRecapModel(model: "gpt-6.3-astra", provider: "openai", tokens: 3_000_000, costUsd: 15, activeDays: 3, firstDate: "2026-12-12", lastDate: "2026-12-19")
            ],
            hourlyTokens: Array(repeating: 0, count: 24),
            hourlyHumanStarts: Array(repeating: 0, count: 24),
            weekdayTokens: Array(repeating: 0, count: 7),
            effortCounts: [:], speedTokens: [:], totalTurns: 0, totalToolCalls: 0,
            peakDays: [], topHumanNights: [], topAutoRuns: [], subagents: .empty
        )

        let report = AnnualRecapReport.merge(payloads: [payload], year: 2026, chronicle: chronicle)
        XCTAssertTrue(report.hasChronicle)
        XCTAssertEqual(report.chronicleMatches.count, 7)

        // 2026.01 matches gpt-5.2-codex & codex on 2026-01-09
        XCTAssertEqual(report.chronicleMatches[0].firstDate, "2026-01-09")
        // 2026.04 matches earliest between claude (04-08) and opus-4-7 (04-20) -> 04-08
        XCTAssertEqual(report.chronicleMatches[1].firstDate, "2026-04-08")
        // 2026.09 GPT-6 Astra was not used -> nil (must NOT falsely match gpt-6.3-astra)
        XCTAssertNil(report.chronicleMatches[4].firstDate)
        XCTAssertFalse(report.chronicleMatches[4].isMatched)
        // 2026.12 GPT-6.3 Astra matched on 2026-12-12
        XCTAssertEqual(report.chronicleMatches[6].firstDate, "2026-12-12")
    }

    // MARK: - 5. Empty & Light User Graceful Degradation

    func testEmptyAndLightUserDegradeGracefully() {
        let emptyReport = AnnualRecapReport.merge(payloads: [], year: 2026, chronicle: nil)
        XCTAssertTrue(emptyReport.isEmpty)
        XCTAssertEqual(emptyReport.activeDays, 0)
        XCTAssertEqual(emptyReport.dailyAvgTokens, 0)
        XCTAssertEqual(emptyReport.cacheHitRate, 0)
        XCTAssertEqual(emptyReport.cacheSavingsRate, 0)
        XCTAssertFalse(emptyReport.hasLateNightData)
        XCTAssertFalse(emptyReport.hasEffortData)
        XCTAssertFalse(emptyReport.hasSubagents)
        XCTAssertFalse(emptyReport.hasCacheSavings)
        XCTAssertFalse(emptyReport.hasChronicle)
        XCTAssertEqual(emptyReport.persona.id, "starter")

        let lightPayload = AnnualRecapDevicePayload(
            schemaVersion: 1, year: 2027, revision: 1, timezone: "Asia/Shanghai",
            dateMin: "2027-03-01", dateMax: "2027-03-02", activeDays: 2,
            totalTokens: 50_000, totalInput: 40_000, totalOutput: 10_000,
            totalCacheRead: 0, totalCacheWrite: 0, totalReasoning: 0,
            totalCostUsd: 0.2, unpricedTokens: 0, cacheSavingsUsd: 0, pricedCacheTokens: 0,
            totalRequests: 5, totalAgentWorkMs: 0,
            dailyTokens: ["2027-03-01": 25_000, "2027-03-02": 25_000],
            dailyCostUsd: ["2027-03-01": 0.1, "2027-03-02": 0.1],
            dailyAgentWorkMs: [:],
            months: [],
            clients: [AnnualRecapClient(client: "codex", tokens: 50_000, costUsd: 0.2, activeDays: 2, firstDate: "2027-03-01", lastDate: "2027-03-02")],
            models: [AnnualRecapModel(model: "gpt-6.3-astra", provider: "openai", tokens: 50_000, costUsd: 0.2, activeDays: 2, firstDate: "2027-03-01", lastDate: "2027-03-02")],
            hourlyTokens: Array(repeating: 0, count: 14) + [50_000] + Array(repeating: 0, count: 9),
            hourlyHumanStarts: Array(repeating: 0, count: 14) + [5] + Array(repeating: 0, count: 9),
            weekdayTokens: [50_000, 0, 0, 0, 0, 0, 0],
            effortCounts: [:], speedTokens: [:], totalTurns: 5, totalToolCalls: 0,
            peakDays: [], topHumanNights: [], topAutoRuns: [], subagents: .empty
        )

        let lightReport = AnnualRecapReport.merge(payloads: [lightPayload], year: 2027, chronicle: nil)
        XCTAssertFalse(lightReport.isEmpty)
        XCTAssertEqual(lightReport.longestStreak, 2)
        XCTAssertFalse(lightReport.hasLateNightData)
        XCTAssertFalse(lightReport.hasEffortData)
        XCTAssertFalse(lightReport.hasSubagents)
        XCTAssertFalse(lightReport.hasCacheSavings)
        XCTAssertFalse(lightReport.hasChronicle)
        XCTAssertFalse(lightReport.personalMilestones.isEmpty)
        XCTAssertEqual(lightReport.persona.id, "starter")
    }
}
