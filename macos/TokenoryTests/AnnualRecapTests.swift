// [INPUT]: Synthetic wire JSON, local usage buckets, legacy cloud manifests, multi-Mac annual recap payloads, and bundled 2026 chronicle.
// [OUTPUT]: Verification of wire decoding, versioned CloudKit sync, atomic withdrawal, device selection, deterministic multi-Mac merge, chronicle matching, light-user degradation and cover motion lifetime.
import AppKit
import SwiftUI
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
                saving: [DeviceCloudWrite], removing: [UUID]) async throws {
        let current = try head(account: account, createZone: false)
        guard previous.changeTag == current.changeTag else { throw DeviceCloudError.conflict }
        if previous.version != nil && current.manifest.epoch != next.epoch { assets[account] = [:] }
        for write in saving { writes += 1; assets[account, default: [:]][write.id] = write.bytes }
        for id in removing { assets[account]?.removeValue(forKey: id) }
        manifests[account] = next
        revisions[account, default: 0] += 1
    }

    func payloads(account: String, ids: [UUID]) throws -> [UUID: Data] {
        downloads += ids.count
        return assets[account, default: [:]].filter { ids.contains($0.key) }
    }
}

final class AnnualRecapTests: XCTestCase {
    @MainActor func testCoverChangesGlyphsAndStopsWhenRemoved() async throws {
        var opened = false
        let root = AnnualRecapRootView(onSelectYear: { _ in }, onSelectDevice: { _ in },
                                       onSelectChapter: { _ in }, onPrev: {}, onNext: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = root
        defer { window.close() }
        window.center()
        root.updateYears([2026, 2025], selected: 2026)
        root.updateChrome(chapter: 0, scope: AnnualRecapScope(), accent: .systemGreen, showDock: false)
        let cover = AnnualRecapCover(year: 2026, activeDays: 268) { opened = true }
        root.setStageContent(cover)
        window.orderFrontRegardless()
        root.layoutSubtreeIfNeeded()
        let streams = try XCTUnwrap(cover.layer?.sublayers?.first?.sublayers)
        XCTAssertFalse(streams.isEmpty)
        cover.setMotion(true)
        let first = try XCTUnwrap(streams.first)
        let change = try XCTUnwrap(first.animation(forKey: "change") as? CAKeyframeAnimation)
        XCTAssertNotNil(first.animation(forKey: "fall"))
        XCTAssertEqual(change.calculationMode, .discrete)
        let frames = try XCTUnwrap(change.values as? [CGImage])
        XCTAssertGreaterThan(frames.count, 1)
        XCTAssertNotEqual(frames[0].dataProvider?.data as Data?, frames[1].dataProvider?.data as Data?)
        if let folder = ProcessInfo.processInfo.environment["TOKENORY_COVER_PROOF"] {
            let id = URL(fileURLWithPath: folder).appendingPathComponent("window")
            try String(window.windowNumber).write(to: id, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(10))
        }
        cover.setMotion(false)
        XCTAssertTrue(streams.allSatisfy { $0.animationKeys()?.isEmpty != false })
        window.setContentSize(NSSize(width: 960, height: 640))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(cover.frame.size, root.bounds.size)
        let button = try XCTUnwrap(cover.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertTrue(cover.bounds.contains(button.frame))
        button.performClick(nil)
        XCTAssertTrue(opened)
        cover.setMotion(true)
        root.clearStage()
        XCTAssertNil(first.animation(forKey: "change"))
        XCTAssertNil(first.animation(forKey: "fall"))
    }

    @MainActor func testTitleGradientStaysInsideItsTile() throws {
        let tile = AnnualRecapCenterPosterView(
            palette: .scene(6), year: 2026, kicker: "", title: "", subtitle: ""
        )
        tile.frame.size = NSSize(width: 300, height: 240)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 240, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.setFillColor(NSColor.white.cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 600, height: 240))
        context.cgContext.translateBy(x: 300, y: 0)
        tile.draw(tile.bounds)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 150, y: 120)).redComponent, 1, accuracy: 0.01)
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: 450, y: 120)).redComponent, 0.99)
    }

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

        let decoded = try wirePayload()
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.year, 2026)
        XCTAssertEqual(decoded.totalTokens, 1_500_000)
        XCTAssertEqual(decoded.months.first?.topModel, "gpt-5.2-codex")
        XCTAssertEqual(decoded.subagents.codexMaxDepth, 2)
        XCTAssertEqual(decoded.topAutoRuns.first?.toolCalls, 30)
    }

    @MainActor func testPhysicistCardsForAllPersonas() throws {
        let template = try JSONEncoder().encode(wirePayload())
        let output = ProcessInfo.processInfo.environment["TOKENORY_RECAP_ARTIFACTS"]
        for guest in RecapPhysicist.allCases {
            XCTAssertNotNil(NSImage(named: guest.asset))
            var data = try XCTUnwrap(JSONSerialization.jsonObject(with: template) as? [String: Any])
            let days = guest == .starter ? 3 : guest == .marathoner ? 90 : 24
            let daily = Dictionary(uniqueKeysWithValues: (0..<days).map { day in
                let date = Date(timeIntervalSince1970: 1_767_225_600 + Double(day * 86400))
                return (String(date.ISO8601Format().prefix(10)), 6_000_000)
            })
            data["dailyTokens"] = daily
            data["totalTokens"] = days * 6_000_000
            data["totalInput"] = days * (guest == .cacheArchitect ? 200_000 : 4_000_000)
            data["totalCacheRead"] = days * (guest == .cacheArchitect ? 5_500_000 : 1_000_000)
            data["effortCounts"] = guest == .deepReasoner ? ["high": 328] : [:]
            var hours = Array(repeating: 0, count: 24)
            hours[1] = guest == .nightOwl ? days * 2_000_000 : 0
            hours[13] = days * 6_000_000 - hours[1]
            data["hourlyTokens"] = hours
            if guest == .orchestrator {
                var agents = try XCTUnwrap(data["subagents"] as? [String: Any])
                agents["total"] = 1280
                agents["codexTotal"] = 1280
                data["subagents"] = agents
            }
            if guest == .explorer {
                for key in ["client", "model"] {
                    let item = try XCTUnwrap((data[key + "s"] as? [[String: Any]])?.first)
                    data[key + "s"] = (0..<(key == "client" ? 4 : 12)).map { i in
                        var copy = item
                        copy[key] = "sample-\(i)"
                        return copy
                    }
                }
            }
            let payload = try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: JSONSerialization.data(withJSONObject: data))
            let report = AnnualRecapReport.merge(payloads: [payload], year: 2026, chronicle: nil)
            XCTAssertEqual(report.persona.id, guest.rawValue)
            guard let output else { continue }
            for zh in [true, false] {
                let locale = Locale(identifier: zh ? "zh-Hans" : "en")
                for wide in [true, false] {
                    let view = AnnualRecapPoster(report: report, tokens: compactTokens(report.totalTokens, locale: locale),
                                                 chinese: zh, wide: wide)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = wide ? 2 : 3
                    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                    let name = "\(guest.rawValue)-\(zh ? "zh" : "en")-\(wide ? "wide" : "story").png"
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
                }
            }
        }
    }

    private func wirePayload() throws -> AnnualRecapDevicePayload {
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

        return try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: payloadJSON)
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

        try await macA.publishAnnualRecap(year: 2025, data: Data("history".utf8), finalized: true)
        let years = try await macB.remoteRecapYears()
        XCTAssertEqual(years, [2025, 2026])
        try await macA.deleteDevice()
        let remaining = await cloud.assets.values.flatMap { $0.values }
        XCTAssertEqual(remaining, [recapB])
        let withdrawn = try await macB.remoteRecapYears()
        XCTAssertTrue(withdrawn.isEmpty)
    }

    func testRevalidateUnchangedHistoryAndRemoveMissingYears() async throws {
        let cloud = FakeRecapCloud()
        let (macA, macB) = makeCloudSyncPair(cloud)
        try await macA.enable()
        try await macB.enable()
        var payload = try wirePayload()
        let first = try await macA.beginPublication()
        try await macA.publish(Data("42".utf8), revision: 42, publication: first)
        try await macA.replaceAnnualRecaps([payload], revision: 42, publication: first, currentYear: 2027)
        let second = try await macA.beginPublication()
        try await macA.publish(Data("43".utf8), revision: 43, publication: second)
        let stale = try await macB.fetchAnnualRecaps(year: 2026)
        XCTAssertTrue(stale.isEmpty)
        do {
            try await macA.replaceAnnualRecaps([payload], revision: 42, publication: first, currentYear: 2027)
            XCTFail("A superseded publication must not restore stale data")
        } catch DeviceCloudError.staleRevision {}
        payload.revision = 43
        let before = await cloud.writes
        try await macA.replaceAnnualRecaps([payload], revision: 43, publication: second, currentYear: 2027)
        let after = await cloud.writes
        XCTAssertEqual(before, after)
        let revalidated = try await macB.fetchAnnualRecaps(year: 2026)
        XCTAssertEqual(revalidated.count, 1)
        let bytes = try XCTUnwrap(revalidated.first?.data)
        let uploaded = try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: bytes)
        XCTAssertTrue(uploaded.subagents.codexTopNames.isEmpty)
        XCTAssertEqual(uploaded.subagents.codexTotal, payload.subagents.codexTotal)
        try await macA.replaceAnnualRecaps([], revision: 43, publication: second, currentYear: 2027)
        let remaining = await cloud.assets.values.flatMap { $0.values }
        XCTAssertEqual(remaining, [Data("43".utf8)])
    }

    @MainActor func testOrdinarySyncPublishesRecapWithoutOpeningWindow() async throws {
        let cloud = FakeRecapCloud()
        let (macA, macB) = makeCloudSyncPair(cloud)
        try await macA.enable()
        try await macB.enable()
        let payload = try wirePayload()
        let summary = UsageSummary(tokens: payload.totalTokens,
                                   tokenBreakdown: .init(input: payload.totalInput, output: payload.totalOutput,
                                                         cacheRead: payload.totalCacheRead, cacheWrite: payload.totalCacheWrite,
                                                         reasoning: payload.totalReasoning),
                                   knownEstimatedCostUsd: payload.totalCostUsd, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: payload.totalRequests)
        let bucket = DeviceUsageSnapshot.Bucket(date: "2026-01-09", hour: 9, client: "codex", provider: "openai",
                                                model: "gpt-5.2-codex", source: "local", isSubagent: false, summary: summary)
        let snapshot = DeviceUsageSnapshot(schemaVersion: 1, revision: payload.revision, timezone: payload.timezone,
                                           buckets: [bucket], subagentStarts: [])
        let store = DeviceSyncStore(service: macA, loadRecap: { year in
            XCTAssertEqual(year, payload.year)
            return payload
        }) { snapshot }
        store.refresh()
        for _ in 0..<100 {
            if try await macB.remoteRecapYears() == [2026] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let results = try await macB.fetchAnnualRecaps(year: 2026)
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(store.message)

        let viewer = DeviceSyncStore(service: macB) { snapshot }
        let visible = await viewer.fetchRemoteAnnualRecaps(year: 2026)
        XCTAssertEqual(visible.count, 1)
        XCTAssertNotEqual(visible.first?.payload.isFallback, true)
        XCTAssertEqual(visible.first?.id, macA.deviceID)
        XCTAssertEqual(visible.first?.name, macA.deviceName)
        var invalidated = false
        viewer.remoteRecapsChanged = { invalidated = true }
        try await macA.deleteDevice()
        viewer.refresh()
        for _ in 0..<100 where viewer.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(invalidated, "An open recap must notice a removal even before its first overview refresh")
    }

    // MARK: - 3. Deterministic Multi-Mac Merge

    @MainActor func testMultiMacMergeIsDeterministicAndComputesDerivedMetrics() async throws {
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
        var scope = AnnualRecapScope()
        let sources = [
            AnnualRecapSource(id: "A", name: "Mac Studio", payload: macA),
            AnnualRecapSource(id: "B", name: "MacBook Pro", payload: macB),
            AnnualRecapSource(id: "C", name: "MacBook Pro", payload: macA)
        ]
        scope.update(sources)
        XCTAssertEqual(scope.selected, ["A", "B", "C"])
        scope.toggle("C")
        let reportAB = AnnualRecapReport.merge(payloads: scope.payloads, year: 2026, chronicle: chronicle)
        scope.toggle("A")
        scope.toggle("B")
        XCTAssertEqual(scope.payloads, [macB])
        scope.update(Array(sources.reversed()))
        XCTAssertEqual(scope.selected, ["B"])
        scope.toggle("C")
        scope.update(Array(sources.prefix(2)))
        XCTAssertEqual(scope.selected, ["B"])
        scope.toggle(nil)
        XCTAssertEqual(scope.selected, ["A", "B"])
        scope.update([])
        XCTAssertTrue(scope.payloads.isEmpty)
        // First create the export, then replace the same destination with the other aspect ratio.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        for ratio in RecapPosterRatio.allCases {
            let poster = try XCTUnwrap(AnnualRecapPosterExporter.render(report: reportAB, ratio: ratio))
            XCTAssertEqual(poster.preview.size, ratio.pixelSize)
            try await AnnualRecapPosterExporter.writePNG(poster.pixels, to: file)
            let png = try Data(contentsOf: file)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertEqual(bitmap.pixelsWide, Int(ratio.pixelSize.width))
            XCTAssertEqual(bitmap.pixelsHigh, Int(ratio.pixelSize.height))
            if let output = ProcessInfo.processInfo.environment["TOKENORY_RECAP_ARTIFACTS"] {
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(ratio.fileTag + ".png"))
            }
        }
        let reportBA = AnnualRecapReport.merge(payloads: [macB, macA], year: 2026, chronicle: chronicle)

        // Order-independent determinism
        XCTAssertEqual(reportAB, reportBA)
        XCTAssertTrue(reportAB.hasChronicle)
        XCTAssertEqual(reportAB.personalMilestones.first?.kind, "firstTick")
        XCTAssertEqual(reportAB.personalMilestones.first { $0.kind == "peakDay" }?.tokens, 800_000)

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

        // Subagents summed across Macs (35 + 25 = 60); fewer than 7 active days stays starter.
        XCTAssertEqual(reportAB.subagents.total, 60)
        XCTAssertEqual(reportAB.subagents.codexMaxDepth, 3)
        XCTAssertEqual(reportAB.subagents.codexPeakCount, 35)
        XCTAssertEqual(reportAB.persona.id, "starter")
        XCTAssertTrue(reportAB.hasSubagents)
        XCTAssertTrue(reportAB.hasEffortData)
        XCTAssertTrue(reportAB.hasLateNightData)
        XCTAssertTrue(reportAB.hasCacheSavings)
    }

    // Rust fixture from recap_matches_snapshot_at_beijing_new_year. Two Macs share the same Beijing day.
    func testBeijingWorkerSampleAcrossDevices() throws {
        let json = #"""
        {
          "schemaVersion": 1,
          "year": 2026,
          "revision": 0,
          "timezone": "Asia/Shanghai",
          "dateMin": "2026-01-01",
          "dateMax": "2026-01-01",
          "activeDays": 1,
          "totalTokens": 1000,
          "totalInput": 900,
          "totalOutput": 0,
          "totalCacheRead": 100,
          "totalCacheWrite": 0,
          "totalReasoning": 0,
          "totalCostUsd": 1.0,
          "unpricedTokens": 0,
          "cacheSavingsUsd": 0.03,
          "pricedCacheTokens": 100,
          "totalRequests": 1,
          "totalAgentWorkMs": 120000,
          "dailyTokens": {"2026-01-01":1000},
          "dailyCostUsd": {"2026-01-01":1.0},
          "dailyAgentWorkMs": {"2026-01-01":120000},
          "months": [{"month":"2026-01","tokens":1000,"costUsd":1.0,"topClient":"claude","clientTokens":{"claude":1000},"topModel":"opus","topModelTokens":1000,"modelTokens":{"opus":1000},"speedTokens":{"standard":1000},"effortCounts":{},"turns":0,"totalToolCalls":0,"codexSubagents":1,"antigravitySubagents":0,"claudeSubagents":1}],
          "clients": [{"client":"claude","tokens":1000,"costUsd":1.0,"activeDays":1,"firstDate":"2026-01-01","lastDate":"2026-01-01"}],
          "models": [{"model":"opus","provider":"anthropic","tokens":1000,"costUsd":1.0,"activeDays":1,"firstDate":"2026-01-01","lastDate":"2026-01-01"}],
          "hourlyTokens": [0,0,0,0,0,0,0,0,0,0,0,0,1000,0,0,0,0,0,0,0,0,0,0,0],
          "hourlyHumanStarts": [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],
          "weekdayTokens": [0,0,0,1000,0,0,0],
          "effortCounts": {},
          "speedTokens": {"standard":1000},
          "totalTurns": 0,
          "totalToolCalls": 0,
          "peakDays": [{"date":"2026-01-01","tokens":1000,"costUsd":1.0,"topClient":"claude","topModel":"opus"}],
          "topHumanNights": [],
          "topAutoRuns": [],
          "subagents": {"total":2,"codexTotal":1,"codexMaxDepth":1,"codexTopNames":{"Worker":1},"codexPeakDay":"2026-01-01","codexPeakCount":1,"codexDailyCounts":{"2026-01-01":1},"antigravityTotal":0,"antigravityTopNames":{},"claudeTotal":1}
        }
        """#
        let payload = try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: Data(json.utf8))
        let report = AnnualRecapReport.merge(payloads: [payload, payload], year: 2026, chronicle: nil)
        XCTAssertEqual(payload.timezone, "Asia/Shanghai")
        XCTAssertEqual(report.activeDays, 1)
        XCTAssertEqual(report.totalTokens, 2000)
        XCTAssertEqual(report.hourlyTokens[12], 2000)
        XCTAssertEqual(report.totalAgentWorkMs, 240000)
        XCTAssertEqual(report.subagents.codexPeakDay, "2026-01-01")
        XCTAssertEqual(report.subagents.codexPeakCount, 2)
        XCTAssertEqual(report.subagents.claudeTotal, 2)
    }

    func testCombinedCodexPeak() {
        func device(_ first: String, _ second: String) -> AnnualRecapSubagents {
            AnnualRecapSubagents(total: 19, codexTotal: 19, codexMaxDepth: 1, codexTopNames: [:],
                codexPeakDay: first, codexPeakCount: 10, antigravityTotal: 0, antigravityTopNames: [:],
                claudeTotal: 0, codexDailyCounts: [first: 10, second: 9])
        }
        var a = device("2026-01-01", "2026-01-03")
        let b = device("2026-01-02", "2026-01-03")
        let peak = AnnualRecapSubagents.combinedPeak([a, b])
        XCTAssertEqual(peak.day, "2026-01-03")
        XCTAssertEqual(peak.count, 18)
        a.codexDailyCounts = nil
        XCTAssertNil(AnnualRecapSubagents.combinedPeak([a, b]).day)
    }

    // MARK: - 4. 2026 Chronicle Loading & Matching

    func testChronicleMatchesOnlyRelevantModelOrTool() throws {
        let chronicle = try loadBundled2026Chronicle()
        XCTAssertEqual(chronicle.year, 2026)
        XCTAssertTrue(chronicle.nodes.count > 7)
        XCTAssertEqual(chronicle.nodes.map(\.date), chronicle.nodes.map(\.date).sorted())
        XCTAssertEqual(Set(chronicle.nodes.map(\.id)).count, chronicle.nodes.count)
        XCTAssertTrue(chronicle.nodes.allSatisfy { $0.officialURL != nil && $0.kind != nil })
        XCTAssertEqual(Set(chronicle.nodes.map(\.category)), [.agent, .model])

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
        XCTAssertEqual(report.chronicleMatches.count, chronicle.nodes.count)
        for events in [report.chronicleMatches, report.chronicleMatches.filter { $0.node.category == .agent },
                       report.chronicleMatches.filter { $0.node.category == .model }] {
            let graph = ChronicleGraph(events)
            for (vendor, indices) in Dictionary(grouping: events.indices, by: { events[$0].node.vendor }) {
                let paths = graph.branches.filter { $0.vendor == vendor }
                XCTAssertEqual(paths.count, indices.count > 1 ? 1 : 0)
                if let path = paths.first {
                    XCTAssertEqual(path.start, indices.first)
                    XCTAssertEqual(path.end, indices.last)
                }
            }
            for index in events.indices {
                let lanes = graph.branches.filter { ($0.start...$0.end).contains(index) }.map(\.lane)
                XCTAssertEqual(Set(lanes).count, lanes.count)
            }
        }
        XCTAssertTrue(report.chronicleMatches.allSatisfy { match in
            match.node.category == .model ? match.matchedClient == nil : match.matchedModel == nil
        })
        XCTAssertTrue(report.chronicleMatches.contains { $0.matchedClient == "codex" && $0.firstDate == "2026-01-09" })
        XCTAssertTrue(report.chronicleMatches.contains { $0.matchedModel == "claude-opus-4-7" && $0.firstDate == "2026-04-20" })
        XCTAssertTrue(AnnualRecapReport.modelMatches("openai/gpt-5.4-2026-03-05", pattern: "gpt-5.4"))
        XCTAssertFalse(AnnualRecapReport.modelMatches("gpt-5.4-mini", pattern: "gpt-5.4"))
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

    func testPersonaPrefersDominantTraitOverModestSubagentCount() throws {
        let template = try JSONEncoder().encode(wirePayload())
        func buildReport(
            days: Int,
            subagentsTotal: Int,
            nightRatio: Double = 0,
            cacheHit: Double = 0.2,
            highEffort: Int = 0
        ) throws -> AnnualRecapReport {
            var data = try XCTUnwrap(JSONSerialization.jsonObject(with: template) as? [String: Any])
            let perDay = 20_000_000
            let total = days * perDay
            let daily = Dictionary(uniqueKeysWithValues: (0..<days).map { day in
                let date = Date(timeIntervalSince1970: 1_767_225_600 + Double(day * 86400))
                return (String(date.ISO8601Format().prefix(10)), perDay)
            })
            data["dailyTokens"] = daily
            data["totalTokens"] = total
            let cacheRead = Int(Double(total) * cacheHit)
            data["totalCacheRead"] = cacheRead
            data["totalInput"] = total - cacheRead
            data["effortCounts"] = highEffort > 0 ? ["high": highEffort] : [:]
            var hours = Array(repeating: 0, count: 24)
            let nightTokens = Int(Double(total) * nightRatio)
            hours[1] = nightTokens
            hours[14] = total - nightTokens
            data["hourlyTokens"] = hours
            var agents = try XCTUnwrap(data["subagents"] as? [String: Any])
            agents["total"] = subagentsTotal
            agents["codexTotal"] = subagentsTotal
            data["subagents"] = agents
            let payload = try JSONDecoder().decode(AnnualRecapDevicePayload.self, from: JSONSerialization.data(withJSONObject: data))
            return AnnualRecapReport.merge(payloads: [payload], year: 2026, chronicle: nil)
        }

        // 54 subagents over 61 days (~0.89/day) must not hijack into Feynman.
        XCTAssertEqual(try buildReport(days: 61, subagentsTotal: 54, nightRatio: 0.42).persona.id, "nightOwl")
        XCTAssertEqual(try buildReport(days: 61, subagentsTotal: 54).persona.id, "marathoner")
        XCTAssertEqual(try buildReport(days: 24, subagentsTotal: 54).persona.id, "builder")
        // Genuine heavy orchestrator still earns Feynman even alongside a long streak.
        XCTAssertEqual(try buildReport(days: 61, subagentsTotal: 1200, nightRatio: 0.26).persona.id, "orchestrator")
        // Strongest specialist trait wins when multiple traits qualify.
        XCTAssertEqual(try buildReport(days: 90, subagentsTotal: 180, cacheHit: 0.91).persona.id, "marathoner")
    }
}
