// [INPUT]: Isolated device preferences, additive snapshot fields and a CloudKit-shaped batch storage fake.
// [OUTPUT]: Device sync lifecycle, local annual upload eligibility and invalidation, per-device reports and catalogs, dashboard layout and query demand during transitions.
import AppKit
import Foundation
import XCTest
@testable import Tokenory

private actor FakeDeviceCloud: DeviceCloudTransport {
    var account = "account-1"
    var online = true
    var manifests: [String: DeviceCloudManifest] = [:]
    var revisions: [String: Int] = [:]
    var assets: [String: [UUID: Data]] = [:]
    var writes = 0
    var commits = 0
    var downloads = 0
    var suspendNextWrite = false
    var dropAcknowledgement = false
    var conflictsRemaining = 0
    var rejectWrites = false
    var suspendedWrite: CheckedContinuation<Void, Never>?

    func setAccount(_ new: String) { account = new }
    func setOnline(_ value: Bool) { online = value }
    func gateNextWrite() { suspendNextWrite = true }
    func dropNextAcknowledgement() { dropAcknowledgement = true }
    func conflictNextCommits(_ count: Int) { conflictsRemaining = count }
    func setRejectWrites(_ value: Bool) { rejectWrites = value }
    func renameDevice(_ id: String, to name: String) {
        manifests[account]?.devices[id]?.deviceName = name
        manifests[account]?.devices[id]?.updatedAt = Date()
        revisions[account, default: 0] += 1
    }
    func isWaiting() -> Bool { suspendedWrite != nil }
    func releaseWrite() { suspendedWrite?.resume(); suspendedWrite = nil }
    func accountID() throws -> String {
        guard online else { throw URLError(.notConnectedToInternet) }
        return account
    }
    func head(account: String, createZone: Bool) throws -> DeviceCloudHead {
        guard try accountID() == account else { throw DeviceCloudError.accountChanged }
        let tag = revisions[account].map(String.init)
        return .init(manifest: manifests[account] ?? .init(), version: tag.map { Data($0.utf8) }, changeTag: tag)
    }
    func commit(account: String, previous: DeviceCloudHead, next: DeviceCloudManifest,
                saving: [DeviceCloudWrite], removing: [UUID]) async throws {
        if conflictsRemaining > 0 {
            conflictsRemaining -= 1
            throw DeviceCloudError.conflict
        }
        if !saving.isEmpty, rejectWrites { throw DeviceCloudError.invalidData }
        if !saving.isEmpty, suspendNextWrite {
            suspendNextWrite = false
            await withCheckedContinuation { suspendedWrite = $0 }
        }
        let current = try head(account: account, createZone: false)
        guard previous.changeTag == current.changeTag else { throw DeviceCloudError.conflict }
        if previous.version != nil && current.manifest.epoch != next.epoch { assets[account] = [:] }
        for write in saving { writes += 1; assets[account, default: [:]][write.id] = write.bytes }
        for id in removing { assets[account]?.removeValue(forKey: id) }
        manifests[account] = next
        revisions[account, default: 0] += 1
        commits += 1
        if dropAcknowledgement {
            dropAcknowledgement = false
            throw URLError(.networkConnectionLost)
        }
    }
    func payloads(account: String, ids: [UUID]) throws -> [UUID: Data] {
        guard try accountID() == account else { throw DeviceCloudError.accountChanged }
        downloads += ids.count
        return assets[account, default: [:]].filter { ids.contains($0.key) }
    }
}

@MainActor
final class DeviceCloudSyncTests: XCTestCase {
    private actor LocalLedger {
        var snapshot: DeviceUsageSnapshot
        private var holdRead = false
        private var blockedRead: CheckedContinuation<Void, Never>?
        init(_ snapshot: DeviceUsageSnapshot) { self.snapshot = snapshot }
        func replace(with value: DeviceUsageSnapshot) { snapshot = value }
        func gateNextRead() { holdRead = true }
        func isReading() -> Bool { blockedRead != nil }
        func resumeRead() { holdRead = false; blockedRead?.resume(); blockedRead = nil }
        func read() async -> DeviceUsageSnapshot {
            if holdRead {
                holdRead = false
                await withCheckedContinuation { blockedRead = $0 }
            }
            return snapshot
        }
    }

    private func snapshot(tokens: Int64, date: String = "2026-11-23", antigravitySubagent: Bool = false,
                          client: String = "codex", provider: String = "test", model: String = "test") -> DeviceUsageSnapshot {
        let summary = UsageSummary(tokens: tokens, tokenBreakdown: .init(input: tokens, output: 0, cacheRead: 0,
                                   cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: nil, unpricedTokens: tokens,
                                   costStatus: "unknown", recordCount: 1, activeDays: 1, partialDays: 0, requests: 1)
        let bucket = DeviceUsageSnapshot.Bucket(date: date, hour: 9, client: antigravitySubagent ? "antigravity" : client,
                                                provider: provider, model: model, source: "local", isSubagent: false, summary: summary,
                                                isAntigravitySubagent: antigravitySubagent ? true : nil)
        return DeviceUsageSnapshot(schemaVersion: 1, revision: tokens, timezone: "Asia/Shanghai",
                                   buckets: [bucket], subagentStarts: [])
    }

    private func waitForStore(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func devices(_ cloud: FakeDeviceCloud) -> (DeviceCloudSync, DeviceCloudSync) {
        let suite = "ee.ryek.tokenory.sync-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return (.init(backend: cloud, preferences: .init(defaults: defaults, host: "A")),
                .init(backend: cloud, preferences: .init(defaults: defaults, host: "B")))
    }

    func testOverviewPlaceholderKeepsSummaryCardHeightAcrossWidthAndDateRanges() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory)
        let device = snapshot(tokens: 1200)
        func height(_ view: OverviewSummaryCard, width: CGFloat) -> CGFloat {
            XCTAssertEqual(view.frame.width, width - 44, accuracy: 1)
            XCTAssertGreaterThan(view.frame.height, 0)
            return view.fittingSize.height
        }
        for filter in [UsageFilter(from: "2026-11-23", to: "2026-11-23"),
                       UsageFilter(from: "2026-11-17", to: "2026-11-23")] {
            let report = DeviceUsageSnapshot.overview(devices: ["local": device], filter: filter)
            for width: CGFloat in [610, 659, 660, 920] {
                let live = OverviewSummaryCard(overview: report, localAtSync: report, remoteReports: [:], scope: .local,
                                               timeZone: Localization.reportingCalendar.timeZone, reportFilter: filter,
                                               range: nil, availableWidth: width, openDatePicker: {}, store: store)
                XCTAssertEqual(height(OverviewSummaryCard.placeholder(for: filter, availableWidth: width, store: store), width: width),
                               height(live, width: width), accuracy: 1, "Viewport width \(width), filter \(filter)")
            }
        }
    }

    func testTokenMixKeepsItsVerticalPositionWhenSwitchingToThisMac() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let localSnapshot = snapshot(tokens: 100)
        let cloud = DeviceSyncStore(service: local) { localSnapshot }
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.hasLocalSnapshot && cloud.sources.count == 1 }

        let selection = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        let report = DeviceUsageSnapshot.overview(devices: ["local": localSnapshot], filter: selection)
        let store = UsageStore(cloud: cloud)
        store.report = report
        store.reportFilter = selection
        await cloud.select(selection, from: "2026-01-01", to: "2026-11-23")
        XCTAssertEqual(store.combinedOverview?.summary.tokens, 140)

        func stripY(width: CGFloat, scheme: NSAppearance.Name, localOnly: Bool) async throws -> CGFloat {
            let size = CGSize(width: width, height: 500)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = OverviewView(store: store, openDatePicker: {})
            window.appearance = NSAppearance(named: scheme)
            window.contentView = view
            view.update(report: report, scope: localOnly ? .local : .all, isActive: true)
            window.setContentSize(size)
            window.orderBack(nil)
            let content = try XCTUnwrap(window.contentView)
            for _ in 0..<20 {
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                // Locate the actual mix view. Its placement relative to the chart can
                // change independently of the invariant being checked here.
                func tokenMix(in parent: NSView) -> NSView? {
                    if parent.accessibilityIdentifier() == "overview-token-mix" { return parent }
                    for child in parent.subviews {
                        if let found = tokenMix(in: child) { return found }
                    }
                    return nil
                }
                guard let mix = tokenMix(in: content) else { continue }
                let region = mix.convert(mix.bounds, to: content)
                XCTAssertTrue(content.bounds.contains(region))
                let bitmap = try XCTUnwrap(mix.bitmapImageRepForCachingDisplay(in: mix.bounds))
                mix.cacheDisplay(in: mix.bounds, to: bitmap)
                let rows = (0..<bitmap.pixelsHigh).filter { y in
                    [1, 2, 3].allSatisfy { column in
                        let x = bitmap.pixelsWide * column / 4
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return color.blueComponent > color.redComponent + 0.3
                            && color.blueComponent > color.greenComponent + 0.15
                    }
                }
                if let top = rows.first, let bottom = rows.last, bottom - top < 16 {
                    return region.minY + CGFloat(top + bottom) / 2 * region.height / CGFloat(bitmap.pixelsHigh)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(nil, "Could not sample the Token Mix strip from the hosted overview")
        }

        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let originalArguments = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(originalArguments, forName: domain)
        }
        for language: AppLanguage in [.english, .simplifiedChinese] {
            var arguments = originalArguments
            arguments["appLanguage"] = language.rawValue
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(arguments, forName: domain)
            XCTAssertEqual(Localization.language, language)
            for scheme: NSAppearance.Name in [.aqua, .darkAqua] {
                for width: CGFloat in [620, 920] {
                    let combinedY = try await stripY(width: width, scheme: scheme, localOnly: false)
                    let localY = try await stripY(width: width, scheme: scheme, localOnly: true)
                    XCTAssertEqual(combinedY, localY, accuracy: 1, "\(language.rawValue), \(scheme), width \(width)")
                }
            }
        }
    }

    func testAnnualOverviewFollowsSelectedDeviceWithoutFallingBackToLocalHistory() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let localSnapshot = snapshot(tokens: 100)
        let cloud = DeviceSyncStore(service: local) { localSnapshot }
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.hasLocalSnapshot && cloud.sources.count == 1 }

        let day = "2026-11-23"
        let selection = UsageFilter(from: day, to: day)
        let store = UsageStore(cloud: cloud)
        let localActivity = DeviceUsageSnapshot.activity(devices: [local.deviceID: localSnapshot],
                                                         filter: selection, from: day, to: day)
        store.activity = localActivity
        store.activityCalendar = UsageActivity(report: localActivity)
        await cloud.select(selection, from: day, to: day)

        func history(_ scope: OverviewDeviceScope) -> Double? {
            store.history(metric: .tokens, average: false, client: nil, scope: scope)?.total
        }
        let remoteScope = OverviewDeviceScope.remote(peer.deviceID)
        XCTAssertEqual(history(.all), 140)
        XCTAssertEqual(history(.local), 100)
        XCTAssertEqual(history(remoteScope), 40)
        XCTAssertEqual(store.overviewActivity(for: remoteScope)?.daily.first?.summary.tokens, 40)
        XCTAssertEqual(store.overviewCalendar(for: remoteScope)?.days.first?.tokens, 40)
        XCTAssertNil(history(.remote("missing")))
        XCTAssertNil(store.overviewActivity(for: .remote("missing")))
        XCTAssertNil(store.overviewCalendar(for: .remote("missing")))

        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 15)), revision: 15)
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.remote(for: selection)[peer.deviceID]?.summary.tokens == 15 }
        XCTAssertEqual(history(remoteScope), 15)
        XCTAssertEqual(history(.all), 115)
        XCTAssertEqual(history(.local), 100)
    }

    func testRecordsRetryFailedExactReportAfterAnInstantCloudOverview() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let localSnapshot = snapshot(tokens: 100)
        let cloud = DeviceSyncStore(service: local) { localSnapshot }
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.hasLocalSnapshot }

        let data = FileManager.default.temporaryDirectory.appending(path: "Tokenory-exact-\(UUID())")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let helper = data.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, sys
        fail_overview = True
        for line in sys.stdin:
            request = json.loads(line)
            response = dict(version=1, id=request['id'])
            if request['operation'] == 'overview':
                if fail_overview:
                    response['error'] = dict(code='timeout', message='Exact local report timed out')
                    fail_overview = False
                else:
                    summary = dict(tokens=120, tokenBreakdown=dict(input=120, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                                   unpricedTokens=120, costStatus='unknown', recordCount=1, activeDays=1)
                    response['result'] = dict(revision=120, summary=summary, daily=[], clients=[], providers=[], models=[], details=[])
            else:
                payload = request['payload']
                response['result'] = dict(revision=120, daily=[], modelDays=[], **{'from':payload['from'], 'to':payload['to']})
            print(json.dumps(response), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: data)
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: data)
        }
        try await engine.start()
        let store = UsageStore(engine: engine, directory: data, cloud: cloud)
        store.connected = true
        let selection = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        store.filter = selection
        await store.refreshSelection(selection)
        XCTAssertEqual(store.combinedOverview?.summary.tokens, 140)
        XCTAssertEqual(store.reportLoadError, L("error.timeout"))

        store.recordsAreActive = true
        await store.refreshSelection(selection)

        XCTAssertEqual(store.report?.summary.tokens, 120)
        XCTAssertNil(store.reportLoadError)
    }

    func testStartupPublishesWorkDaysAndSavingsOverOlderSnapshotAtSameRevision() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        let old = snapshot(tokens: 100)
        let oldData = try JSONEncoder().encode(old)
        try await local.publish(oldData, revision: old.revision)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertNil(payload["agentWorkDays"])
        payload["agentWorkDays"] = [["date": "2026-11-23", "client": "codex", "workMs": 1_200]]
        var buckets = try XCTUnwrap(payload["buckets"] as? [[String: Any]])
        XCTAssertNil(buckets[0]["cacheSavingsUSD"])
        buckets[0]["cacheSavingsUSD"] = 1.25
        var summary = try XCTUnwrap(buckets[0]["summary"] as? [String: Any])
        summary["knownCacheSavingsUsd"] = 1.25
        summary["pricedCacheTokens"] = 40
        buckets[0]["summary"] = summary
        payload["buckets"] = buckets
        let workerData = try JSONSerialization.data(withJSONObject: payload)
        let store = DeviceSyncStore(service: local) {
            try JSONDecoder().decode(DeviceUsageSnapshot.self, from: workerData)
        }
        store.refresh()
        try await waitForStore { !store.busy && store.hasLocalSnapshot }

        let published = try await peer.snapshots(excludingLocal: true)
        let current = try XCTUnwrap(published.first)
        XCTAssertEqual(current.revision, old.revision)
        let received = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: current.data)
        XCTAssertEqual(received.agentWorkDays?.first?.workMs, 1_200)
        XCTAssertEqual(received.buckets.first?.cacheSavingsUSD, 1.25)
        XCTAssertEqual(received.buckets.first?.summary.knownCacheSavingsUsd, 1.25)
        XCTAssertEqual(received.buckets.first?.summary.pricedCacheTokens, 40)
    }

    func testDefaultOffStopPreservesDataAndDeletionClearsOnlyRequestedScope() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        XCTAssertFalse(a.isEnabled)
        XCTAssertFalse(a.hasParticipated)
        XCTAssertNotEqual(a.deviceID, b.deviceID)
        try await a.enable()
        try await b.enable()
        try await a.publish(Data([1]), revision: 1)
        try await b.publish(Data([2]), revision: 2)
        let before = await cloud.commits
        try await a.publish(Data([1]), revision: 1)
        let after = await cloud.commits
        XCTAssertEqual(before, after)
        await a.stop()
        XCTAssertTrue(a.hasParticipated)
        let retained = try await b.snapshots()
        XCTAssertEqual(Set(retained.map(\.data)), Set([Data([1]), Data([2])]))
        try await a.deleteDevice()
        let afterDelete = try await b.snapshots()
        XCTAssertEqual(afterDelete.map(\.deviceID), [b.deviceID])
        try await a.enable()
        try await a.publish(Data([3]), revision: 0)
        try await a.deleteAll()
        let empty = try await b.snapshots()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(b.isEnabled)
        let assets = await cloud.assets
        XCTAssertTrue(assets.values.allSatisfy(\.isEmpty))
    }

    func testNamedDeviceSelectionScopesFilterChoicesAndSurvivesRenaming() async throws {
        let transport = FakeDeviceCloud()
        let (local, mini) = devices(transport), (_, studio) = devices(transport)
        let localSnapshot = snapshot(tokens: 100, client: "local", provider: "local-provider", model: "local-model")
        let store = DeviceSyncStore(service: local) { localSnapshot }
        XCTAssertEqual(store.deviceScopes, [.all, .local])
        XCTAssertEqual(store.scopeTitle(.local), local.deviceName)

        try await local.enable()
        try await mini.enable()
        try await studio.enable()
        try await mini.publish(JSONEncoder().encode(snapshot(tokens: 40, client: "mini", provider: "mini-provider", model: "mini-model")), revision: 40)
        try await studio.publish(JSONEncoder().encode(snapshot(tokens: 70, client: "studio", provider: "studio-provider", model: "studio-model")), revision: 70)
        await transport.renameDevice(mini.deviceID, to: "Mac mini")
        await transport.renameDevice(studio.deviceID, to: "Mac Studio")
        store.refresh()
        try await waitForStore { !store.busy && store.sources.count == 2 }

        let miniScope = OverviewDeviceScope.remote(mini.deviceID)
        XCTAssertEqual(store.deviceScopes, [.all, .local, .remote(studio.deviceID), miniScope])
        XCTAssertEqual(store.scopeTitle(miniScope), "Mac mini")
        let localCatalog = DeviceFilterCatalog(DeviceUsageSnapshot.overview(devices: [local.deviceID: localSnapshot], filter: .init()))
        let miniCatalogs = store.filterCatalogs(for: miniScope, local: localCatalog)
        XCTAssertEqual(miniCatalogs.count, 1)
        let miniCatalog = try XCTUnwrap(miniCatalogs.first)
        XCTAssertEqual(miniCatalog.clients.map(\.key), ["mini"])
        XCTAssertEqual(miniCatalog.providers.map(\.key), ["mini-provider"])
        XCTAssertEqual(miniCatalog.models.map(\.key), ["mini-model"])
        XCTAssertEqual(store.filterCatalogs(for: .local, local: localCatalog).flatMap(\.clients).map(\.key), ["local"])
        XCTAssertEqual(Set(store.filterCatalogs(for: .all, local: localCatalog).flatMap(\.clients).map(\.key)), ["local", "mini", "studio"])

        await transport.renameDevice(mini.deviceID, to: "Office mini")
        store.refresh()
        try await waitForStore { !store.busy && store.scopeTitle(miniScope) == "Office mini" }
        XCTAssertEqual(store.resolvedScope(miniScope), miniScope)
        try await mini.deleteDevice()
        store.refresh()
        try await waitForStore { !store.busy && store.sources.count == 1 }
        XCTAssertEqual(store.resolvedScope(miniScope), .all)
    }

    func testOverviewPausesUntilAReplacementReportIsAvailable() async throws {
        let suite = "Tokenory.WaitingOverview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = UsageStore(directory: directory)
        let filter = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        let report = DeviceUsageSnapshot.overview(devices: ["local": snapshot(tokens: 40)], filter: filter)
        store.filter = filter
        store.reportFilter = filter
        store.report = report
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 820, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let dashboard = DashboardView(store: store, defaults: defaults)
        window.contentView = dashboard
        let overview = try XCTUnwrap(dashboard.subviews.flatMap(\.subviews).compactMap { $0 as? OverviewView }.first)
        XCTAssertTrue(overview.isActive)
        store.report = nil
        try await waitForStore { overview.isHidden && !overview.isActive }
        store.report = report
        try await waitForStore { !overview.isHidden && overview.isActive }
    }

    func testHiddenDashboardDefersRemoteDateSelectionUntilShown() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let localSnapshot = snapshot(tokens: 100)
        let cloud = DeviceSyncStore(service: local) { localSnapshot }
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.sources.count == 1 }

        let suite = "Tokenory.RemoteWindow.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(OverviewDeviceScope.remote(peer.deviceID).rawValue, forKey: "overviewDeviceScope")
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = UsageStore(directory: directory, cloud: cloud)
        let first = UsageFilter(from: "2026-11-22", to: "2026-11-22")
        let next = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        store.filter = first
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 820, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = DashboardView(store: store, defaults: defaults)
        window.orderBack(nil)
        try await waitForStore { cloud.remote(for: first)[peer.deviceID] != nil }

        store.dashboardIsVisible = false
        store.filter = next
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(cloud.remote(for: next)[peer.deviceID])
        store.dashboardIsVisible = true
        try await waitForStore { cloud.remote(for: next)[peer.deviceID]?.summary.tokens == 40 }
    }

    func testSingleRemoteReportAndCalendarRemainAvailableWhenLocalExportFails() async throws {
        let transport = FakeDeviceCloud(), (local, mini) = devices(transport)
        try await local.enable()
        try await mini.enable()
        try await mini.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let store = DeviceSyncStore(service: local) { throw DeviceCloudError.invalidData }
        let filter = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        await store.select(filter, from: "2026-01-01", to: "2026-12-31")
        store.refresh()
        try await waitForStore { !store.busy && store.remote(for: filter)[mini.deviceID]?.summary.tokens == 40 }
        XCTAssertEqual(store.remoteActivity[mini.deviceID]?.daily.first?.summary.tokens, 40)
        XCTAssertNotNil(store.remoteCalendars[mini.deviceID])
        XCTAssertNil(store.overview(for: filter))
        XCTAssertNil(store.local(for: filter))
        XCTAssertNil(store.activity)
        XCTAssertNil(store.calendar)
        XCTAssertNil(store.localCalendar)
    }

    func testStoreShowsFreshLocalUsageOfflineAndPublishesItOnOrdinaryRefresh() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        let peerData = try JSONEncoder().encode(snapshot(tokens: 40))
        try await peer.publish(peerData, revision: 40)
        let ledger = LocalLedger(snapshot(tokens: 100))
        let store = DeviceSyncStore(service: local, loadSnapshot: { await ledger.snapshot })
        let filter = UsageFilter()
        await store.select(filter, from: "2026-01-01", to: "2026-12-31")
        store.refresh()
        try await waitForStore { !store.busy && store.overview(for: filter)?.summary.tokens == 140 }
        let lastOnline = try XCTUnwrap(store.lastContact)

        await cloud.setOnline(false)
        await ledger.replace(with: snapshot(tokens: 130))
        store.refresh(localChanged: true)
        try await waitForStore { !store.busy && store.overview(for: filter)?.summary.tokens == 170 }
        XCTAssertEqual(store.local(for: filter)?.summary.tokens, 130)
        XCTAssertEqual(store.remote(for: filter)[peer.deviceID]?.summary.tokens, 40)
        XCTAssertEqual(store.lastContact, lastOnline)

        await cloud.setOnline(true)
        let beforeRetry = try await peer.snapshots()
        let old = try XCTUnwrap(beforeRetry.first { $0.deviceID == local.deviceID })
        XCTAssertEqual(try JSONDecoder().decode(DeviceUsageSnapshot.self, from: old.data).buckets.first?.summary.tokens, 100)
        store.refresh()
        try await waitForStore { !store.busy && store.lastContact != lastOnline }
        let afterRetry = try await peer.snapshots()
        let updated = try XCTUnwrap(afterRetry.first { $0.deviceID == local.deviceID })
        XCTAssertEqual(try JSONDecoder().decode(DeviceUsageSnapshot.self, from: updated.data).buckets.first?.summary.tokens, 130)
        XCTAssertEqual(store.overview(for: filter)?.summary.tokens, 170)
    }

    func testDateChangePublishesOneDeviceBreakdownAndReusesAnnualActivity() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        let realLocal = snapshot(tokens: 100)
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let store = DeviceSyncStore(service: local) { realLocal }
        let first = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        let second = UsageFilter(from: "2026-11-22", to: "2026-11-22")
        let from = "2026-01-01", to = "2026-12-31"
        await store.select(first, from: from, to: to)
        store.refresh()
        try await waitForStore { !store.busy && store.overview(for: first)?.summary.tokens == 140 }
        let annualVersion = store.annualVersion

        // Supersede the request between building the next range and committing it.
        var checks = 0
        await store.select(second, from: from, to: to, whileCurrent: {
            XCTAssertEqual(store.overview(for: first)?.summary.tokens, 140)
            XCTAssertEqual(store.local(for: first)?.summary.tokens, 100)
            XCTAssertEqual(store.remote(for: first)[peer.deviceID]?.summary.tokens, 40)
            checks += 1
            return checks == 1
        }) { XCTFail("A superseded selection published") }
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(store.overview(for: first)?.summary.tokens, 140)

        var committed = false
        await store.select(second, from: from, to: to, commit: {
            XCTAssertNil(store.overview(for: first))
            XCTAssertEqual(store.overview(for: second)?.summary.tokens, 0)
            XCTAssertEqual(store.local(for: second)?.summary.tokens, 0)
            XCTAssertEqual(store.remote(for: second)[peer.deviceID]?.summary.tokens, 0)
            XCTAssertEqual(store.annualVersion, annualVersion)
            XCTAssertEqual(store.activity?.daily.first?.summary.tokens, 140)
            committed = true
        })
        XCTAssertTrue(committed)

        var model = second
        model.model = "missing"
        await store.select(model, from: from, to: to)
        XCTAssertGreaterThan(store.annualVersion, annualVersion)
        XCTAssertTrue(store.activity?.daily.isEmpty == true)
    }

    func testStoreKeepsFailedDeleteVisibleAfterSuccessfulBackgroundRead() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        let value = snapshot(tokens: 100)
        let store = DeviceSyncStore(service: local, loadSnapshot: { value })
        store.refresh()
        try await waitForStore { !store.busy && store.lastContact != nil }
        let lastOnline = try XCTUnwrap(store.lastContact)

        await cloud.setOnline(false)
        await store.delete(all: false)
        let deletionError = try XCTUnwrap(store.message)
        XCTAssertFalse(store.enabled)
        await cloud.setOnline(true)
        store.refresh()
        try await waitForStore { !store.busy && store.lastContact != lastOnline }
        XCTAssertEqual(store.message, deletionError)
        let retained = try await peer.snapshots()
        XCTAssertEqual(retained.map(\.deviceID), [local.deviceID])

        await store.delete(all: false)
        try await waitForStore { !store.busy }
        XCTAssertNil(store.message)
        let deleted = try await peer.snapshots()
        XCTAssertTrue(deleted.isEmpty)
    }

    func testRefreshDownloadsOnlyChangedAssetsAndDropsRevokedData() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable(); try await b.enable()
        try await a.publish(Data([1]), revision: 1)
        try await b.publish(Data([2]), revision: 1)
        _ = try await a.snapshots()
        _ = try await a.snapshots()
        let loaded = await cloud.downloads
        XCTAssertEqual(loaded, 2)
        try await b.publish(Data([3]), revision: 2)
        let changed = try await a.snapshots()
        XCTAssertEqual(Set(changed.map(\.data)), [Data([1]), Data([3])])
        let incremental = await cloud.downloads
        XCTAssertEqual(incremental, 3)
        try await b.deleteDevice()
        let revoked = try await a.snapshots()
        XCTAssertEqual(revoked.map(\.data), [Data([1])])
        await cloud.setAccount("another-user")
        do { _ = try await a.snapshots(); XCTFail("Another account received cached data") }
        catch DeviceCloudError.accountChanged { }
        try await a.enable()
        let newAccount = try await a.snapshots()
        XCTAssertTrue(newAccount.isEmpty)
    }

    func testLostDeleteResponseRetryPreservesSubsequentExplicitRegistration() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable(); try await b.enable()
        try await a.publish(Data([1]), revision: 1)
        await cloud.dropNextAcknowledgement()
        do { try await a.deleteAll(); XCTFail("Deletion was prematurely confirmed") }
        catch DeviceCloudError.unconfirmedDeletion { }
        try await b.enable()
        try await b.publish(Data([2]), revision: 1)
        try await a.confirmPreviousDeletion(all: true)
        let remaining = try await a.snapshots()
        XCTAssertEqual(remaining.map(\.deviceID), [b.deviceID])
    }

    func testNewDeleteClearsDataSeenAfterAnUnconfirmedDelete() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable()
        try await a.publish(Data([1]), revision: 1)
        await cloud.dropNextAcknowledgement()
        do { try await a.deleteAll(); XCTFail("Expected a missing acknowledgement") }
        catch DeviceCloudError.unconfirmedDeletion { }
        try await b.enable()
        try await b.publish(Data([2]), revision: 2)
        let observed = try await a.snapshots()
        XCTAssertEqual(observed.map(\.data), [Data([2])])
        try await a.deleteAll()
        let remaining = try await b.snapshots()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testRejectedDeleteDoesNotAffectANewDelete() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable()
        try await a.publish(Data([1]), revision: 1)
        await cloud.conflictNextCommits(4)
        do { try await a.deleteAll(); XCTFail("Expected the previous delete to fail") }
        catch DeviceCloudError.conflict { }
        try await b.deleteAll()
        try await b.enable()
        try await b.publish(Data([2]), revision: 2)
        try await a.deleteAll()
        let remaining = try await b.snapshots()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testStoreReadsPeerUpdatesAfterAWriteFailsAndKeepsRevocationVisible() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        func publish(_ count: Int64) async throws {
            let data = try JSONEncoder().encode(snapshot(tokens: count))
            try await peer.publish(data, revision: count)
        }
        try await publish(2)
        let ledger = LocalLedger(snapshot(tokens: 1))
        let store = DeviceSyncStore(service: local) { await ledger.snapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        XCTAssertEqual(store.sources.first?.clients.first?.summary.tokens, 2)
        try await publish(4)
        await cloud.setRejectWrites(true)
        await ledger.replace(with: snapshot(tokens: 3))
        store.refresh(localChanged: true)
        try await waitForStore { !store.busy }
        XCTAssertEqual(store.sources.first?.clients.first?.summary.tokens, 4)
        XCTAssertNotNil(store.message)
        try await peer.deleteAll()
        for _ in 0..<2 {
            store.refresh()
            try await waitForStore { !store.busy }
            XCTAssertFalse(store.enabled)
            XCTAssertEqual(store.message, DeviceCloudError.revoked.localizedDescription)
        }
    }

    func testLocalRecapYearsUsePositiveTokensAndPreserveEmptyWithdrawals() throws {
        let buckets = [
            snapshot(tokens: 3, date: "2025-12-31"),
            snapshot(tokens: 5, date: "2026-01-01"),
            snapshot(tokens: 2, date: "2025-09-30"),
            snapshot(tokens: 0, date: "2024-12-31"),
            snapshot(tokens: 1, date: "0000-01-01")
        ].flatMap(\.buckets)
        let local = DeviceUsageSnapshot(schemaVersion: 1, revision: 42, timezone: "Asia/Shanghai",
                                        buckets: buckets, subagentStarts: [])
        let batch = try XCTUnwrap(DeviceSyncStore.RecapBatch(local))
        XCTAssertEqual(batch.revision, 42)
        XCTAssertEqual(batch.years, [2026, 2025])
        XCTAssertTrue(AnnualRecapDevicePayload.availableYears(in: local).contains(2024),
                      "The remote fallback still includes record-only years")

        let empty = DeviceUsageSnapshot(schemaVersion: 1, revision: 43, timezone: "Asia/Shanghai",
                                        buckets: [], subagentStarts: [])
        XCTAssertEqual(DeviceSyncStore.RecapBatch(empty)?.years, [])
        XCTAssertEqual(DeviceSyncStore.RecapBatch(snapshot(tokens: 0))?.years, [])
        let incompatible = DeviceUsageSnapshot(schemaVersion: 1, revision: 43, timezone: "UTC",
                                               buckets: buckets, subagentStarts: [])
        XCTAssertNil(DeviceSyncStore.RecapBatch(incompatible), "Invalid snapshots must not withdraw previously uploaded years")
    }

    func testRecapBatchStopsBeforeOlderYearsWhenLedgerRevisionChanges() async throws {
        let local = DeviceUsageSnapshot(schemaVersion: 1, revision: 42, timezone: "Asia/Shanghai",
                                        buckets: snapshot(tokens: 3).buckets + snapshot(tokens: 5, date: "2025-12-31").buckets,
                                        subagentStarts: [])
        let batch = try XCTUnwrap(DeviceSyncStore.RecapBatch(local))
        let stale = try XCTUnwrap(AnnualRecapDevicePayload.fallbackFromSnapshot(snapshot(tokens: 43), year: 2026))
        do {
            _ = try await batch.load { year in
                XCTAssertEqual(year, 2026, "A newer ledger revision makes the rest of the batch unusable")
                return stale
            }
            XCTFail("The store must retry with a fresh local snapshot")
        } catch DeviceCloudError.staleRevision {}
    }

    func testRecapIncludesOlderMacWithoutAnnualFileAndReplacesItOnce() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        let own = snapshot(tokens: 7)
        let store = DeviceSyncStore(service: local) { own }
        let regular = snapshot(tokens: 40)
        try await peer.publish(JSONEncoder().encode(regular), revision: 40)
        let years = await store.remoteRecapYears()
        XCTAssertEqual(years, [2026])
        let missingYear = await store.fetchRemoteAnnualRecaps(year: 2025)
        XCTAssertTrue(missingYear.isEmpty)
        let basic = await store.fetchRemoteAnnualRecaps(year: 2026)
        XCTAssertEqual(basic.map(\.id), [peer.deviceID])
        XCTAssertEqual(basic.first?.payload.isFallback, true)
        XCTAssertEqual(basic.first?.payload.totalTokens, 40)
        let ownYear = try XCTUnwrap(AnnualRecapDevicePayload.fallbackFromSnapshot(own, year: 2026))
        let merged = AnnualRecapReport.merge(payloads: [ownYear] + basic.map(\.payload), year: 2026, chronicle: nil)
        XCTAssertEqual(merged.totalTokens, 47)
        XCTAssertEqual(merged.deviceCount, 2)
        XCTAssertEqual(merged.activeDays, 1)

        var full = try XCTUnwrap(basic.first?.payload)
        full.isFallback = nil
        try await peer.publishAnnualRecap(year: 2026, data: JSONEncoder().encode(full), finalized: false)
        let preferred = await store.fetchRemoteAnnualRecaps(year: 2026)
        XCTAssertEqual(preferred.map(\.payload), [full])
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 60)), revision: 60)
        let updated = await store.fetchRemoteAnnualRecaps(year: 2026)
        XCTAssertEqual(updated.map(\.payload.totalTokens), [60])
        XCTAssertEqual(updated.first?.payload.isFallback, true)
        var invalidated = false
        store.remoteRecapsChanged = { invalidated = true }
        try await peer.deleteDevice()
        store.refresh()
        try await waitForStore { !store.busy }
        XCTAssertTrue(invalidated)
        let removed = await store.fetchRemoteAnnualRecaps(year: 2026)
        XCTAssertTrue(removed.isEmpty)
    }

    func testReadOnlyRefreshReportsRemoteRevocation() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        let localSnapshot = snapshot(tokens: 1)
        let store = DeviceSyncStore(service: local) { localSnapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        var invalidated = false
        store.remoteRecapsChanged = { invalidated = true }
        try await peer.deleteAll()
        store.refresh()
        try await waitForStore { !store.busy }
        XCTAssertFalse(store.enabled)
        XCTAssertTrue(invalidated)
        XCTAssertEqual(store.message, DeviceCloudError.revoked.localizedDescription)
        let reopenedStore = DeviceSyncStore(service: local) { localSnapshot }
        XCTAssertEqual(reopenedStore.message, DeviceCloudError.revoked.localizedDescription)
    }

    func testClaudeSnapshotPreservesUsageWhenAnAgentResumesOnAnotherDay() throws {
        let legacy = snapshot(tokens: 20)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        XCTAssertNil(try decoder.decode(DeviceUsageSnapshot.self, from: encoder.encode(legacy)).claudeSubagentStarts)

        let bucket = DeviceUsageSnapshot.Bucket(
            date: "2026-11-24", hour: 9, client: "claude", provider: "anthropic", model: "sonnet",
            source: "local", isSubagent: false, summary: legacy.buckets[0].summary, isClaudeSubagent: true
        )
        let start = DeviceUsageSnapshot.StartCount(
            date: "2026-11-23", provider: "anthropic", model: "sonnet",
            nearestBefore: nil, nearestAfter: "2026-11-24", count: 1
        )
        let current = DeviceUsageSnapshot(
            schemaVersion: 1, revision: 21, timezone: "Asia/Shanghai", buckets: [bucket],
            subagentStarts: [], claudeSubagentStarts: [start]
        )
        let roundTrip = try decoder.decode(DeviceUsageSnapshot.self, from: encoder.encode(current))
        var filter = UsageFilter(from: "2026-11-23", to: "2026-11-24", client: "claude",
                                 provider: "anthropic", model: "sonnet")
        let reports = ["a": roundTrip, "b": legacy]
        let range = DeviceUsageSnapshot.overview(devices: reports, filter: filter)
        XCTAssertEqual(range.subagents(forTool: "claude")?.starts, 1)
        XCTAssertEqual(range.claudeSubagents?.tokens, 20)

        filter.from = "2026-11-24"
        let resumed = DeviceUsageSnapshot.overview(devices: reports, filter: filter)
        XCTAssertEqual(resumed.claudeSubagents?.starts, 0)
        XCTAssertEqual(resumed.claudeSubagents?.tokens, 20)
    }

    func testSubagentDetailsMatchTheLocalSnapshotRevisionAndSharedCalendar() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 2)), revision: 2)
        let localSnapshot = snapshot(tokens: 1)
        let store = DeviceSyncStore(service: local) { localSnapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        let filter = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        await store.select(filter, from: "2026-01-01", to: "2026-11-23")

        func subagents(_ conversation: String, tokens: Int64) -> JSONValue {
            .object(["starts": .integer(1), "tokens": .integer(tokens), "conversations": .array([
                .object(["id": .string(conversation), "starts": .integer(1), "tokens": .integer(tokens), "agents": .array([])])
            ])])
        }
        func report(_ revision: Int64, includesSharedCalendar: Bool = true) throws -> UsageReport {
            var payload: [String: JSONValue] = [
                "revision": .integer(revision), "summary": try .encode(localSnapshot.buckets[0].summary),
                "daily": .array([]), "clients": .array([]), "providers": .array([]),
                "models": .array([]), "details": .array([]),
                "codexSubagents": subagents("codex", tokens: 1),
                "antigravitySubagents": subagents("local-day", tokens: 10)
            ]
            if includesSharedCalendar { payload["sharedAntigravitySubagents"] = subagents("shared-day", tokens: 20) }
            return try JSONValue.object(payload).decode(UsageReport.self)
        }

        let current = try report(1)
        XCTAssertEqual(store.matchingLocalReport(current, for: filter)?.codexSubagents?.starts, 1)
        XCTAssertEqual(current.antigravitySubagents?.conversations.first?.id, "local-day")
        XCTAssertEqual(store.matchingLocalReport(current, for: filter)?.sharedAntigravitySubagents?.conversations.first?.id, "shared-day")
        XCTAssertNil(try store.matchingLocalReport(report(3), for: filter))
        XCTAssertNil(store.matchingLocalReport(current, for: .init()))
        XCTAssertNil(try store.matchingLocalReport(report(1, includesSharedCalendar: false), for: filter)?.sharedAntigravitySubagents)
    }

    func testDeviceProjectionFollowsRecordPaginationAndFilters() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 2)), revision: 2)
        let localSnapshot = snapshot(tokens: 1)
        let store = DeviceSyncStore(service: local) { localSnapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        let first = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        await store.select(first, from: "2026-01-01", to: "2026-11-23")
        let total = try XCTUnwrap(store.overview(for: first)?.summary.tokens)
        var page = first
        page.offset = 50
        page.limit = 100
        await store.select(page, from: "2026-01-01", to: "2026-11-23")
        XCTAssertNil(store.overview(for: first))
        XCTAssertEqual(store.overview(for: page)?.summary.tokens, total)
        var changed = page
        changed.client = "nonexistent-client"
        await store.select(changed, from: "2026-01-01", to: "2026-11-23")
        XCTAssertEqual(store.overview(for: changed)?.summary.tokens, 0)
    }

    func testLocalSubagentDetailsStayAlignedAcrossBothRefreshOrders() async throws {
        let transport = FakeDeviceCloud(), (local, peer) = devices(transport)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 40)), revision: 40)
        let ledger = LocalLedger(snapshot(tokens: 100, antigravitySubagent: true))
        let cloud = DeviceSyncStore(service: local) { await ledger.read() }
        cloud.refresh()
        try await waitForStore { !cloud.busy && cloud.hasLocalSnapshot }

        let data = FileManager.default.temporaryDirectory.appending(path: "Tokenory-subagents-\(UUID())")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let helper = data.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        for line in sys.stdin:
            request = json.loads(line)
            revision = int(pathlib.Path(__file__).with_name('revision').read_text())
            if request['operation'] == 'overview':
                summary = dict(tokens=revision, tokenBreakdown=dict(input=revision, output=0, cacheRead=0, cacheWrite=0, reasoning=0),
                               unpricedTokens=revision, costStatus='unknown', recordCount=1, activeDays=1)
                conversations = [dict(id='local-shared', starts=1, tokens=revision, agents=[])]
                report = dict(revision=revision, summary=summary, daily=[], clients=[], providers=[], models=[], details=[],
                              sharedAntigravitySubagents=dict(starts=1, tokens=revision, conversations=conversations))
            else:
                payload = request['payload']
                report = dict(revision=revision, daily=[], modelDays=[], **{'from':payload['from'], 'to':payload['to']})
            print(json.dumps(dict(version=1, id=request['id'], result=report)), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        func setWorkerRevision(_ revision: Int64) throws {
            try String(revision).write(to: data.appending(path: "revision"), atomically: true, encoding: .utf8)
        }
        try setWorkerRevision(100)
        let engine = EngineClient(helper: helper, directory: data)
        addTeardownBlock {
            await ledger.resumeRead()
            await engine.stop()
            try FileManager.default.removeItem(at: data)
        }
        try await engine.start()
        let store = UsageStore(engine: engine, directory: data, cloud: cloud)
        store.connected = true
        let filter = UsageFilter(from: "2026-11-23", to: "2026-11-23")
        store.filter = filter
        await store.refreshSelection(filter)
        XCTAssertEqual(cloud.matchingLocalReport(store.report, for: filter)?.sharedAntigravitySubagents?.tokens, 100)

        await ledger.gateNextRead()
        await ledger.replace(with: snapshot(tokens: 110, antigravitySubagent: true))
        try setWorkerRevision(110)
        await store.refreshSelection(filter, forceReport: true)
        XCTAssertEqual(store.report?.revision, 110)
        XCTAssertEqual(cloud.matchingLocalReport(store.report, for: filter)?.sharedAntigravitySubagents?.tokens, 100)
        XCTAssertTrue(cloud.busy)
        await ledger.resumeRead()
        try await waitForStore { !cloud.busy && cloud.matchingLocalReport(store.report, for: filter)?.revision == 110 }

        try setWorkerRevision(120)
        await ledger.replace(with: snapshot(tokens: 120, antigravitySubagent: true))
        cloud.refresh(localChanged: true)
        try await waitForStore { cloud.matchingLocalReport(store.report, for: filter)?.revision == 120 }
        XCTAssertEqual(cloud.matchingLocalReport(store.report, for: filter)?.sharedAntigravitySubagents?.tokens, 120)
    }

    func testFailedManagementDoesNotConsumeThePendingLocalRefresh() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 2)), revision: 2)
        let ledger = LocalLedger(snapshot(tokens: 1))
        let store = DeviceSyncStore(service: local) { await ledger.read() }
        store.refresh()
        try await waitForStore { !store.busy }
        let filter = UsageFilter()
        await store.select(filter, from: "2026-01-01", to: "2026-11-23")
        XCTAssertEqual(store.local(for: filter)?.summary.tokens, 1)

        await ledger.replace(with: snapshot(tokens: 3))
        await ledger.gateNextRead()
        store.refresh(localChanged: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await ledger.isReading()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let reading = await ledger.isReading()
        XCTAssertTrue(reading)
        await cloud.setOnline(false)
        await store.delete(all: false)
        XCTAssertNotNil(store.managementError)
        await ledger.resumeRead()
        try await waitForStore { !store.busy }
        await cloud.setOnline(true)
        store.refresh()
        try await waitForStore { !store.busy && store.local(for: filter)?.summary.tokens == 3 }
    }

    func testPauseWaitsForACommittedUploadBeforeDisplayingOff() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        let ledger = LocalLedger(snapshot(tokens: 1))
        let store = DeviceSyncStore(service: local) { await ledger.snapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        await ledger.replace(with: snapshot(tokens: 3))
        await cloud.gateNextWrite()
        store.refresh(localChanged: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await cloud.isWaiting()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let waiting = await cloud.isWaiting()
        XCTAssertTrue(waiting)
        let pause = Task { await store.stop() }
        try await waitForStore { store.pausing }
        XCTAssertTrue(store.enabled)
        let stillPublished = try await peer.snapshots()
        XCTAssertEqual(stillPublished.first?.revision, 1)
        await cloud.releaseWrite()
        await pause.value
        XCTAssertFalse(store.enabled)
        XCTAssertFalse(store.pausing)
        let final = try await peer.snapshots()
        XCTAssertEqual(final.first?.revision, 3)
    }

    func testStoreSkipsIncompatibleSnapshotsAndRefreshesCompatiblePeers() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        let suite = "ee.ryek.tokenory.sync-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = DeviceCloudSync(backend: cloud, preferences: .init(defaults: defaults, host: "other"))
        try await local.enable()
        try await peer.enable()
        try await other.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 2)), revision: 2)
        let ourSnapshot = snapshot(tokens: 1)
        let store = DeviceSyncStore(service: local) { ourSnapshot }
        for (version, timezone, count) in [(2, "Asia/Shanghai", Int64(5)), (1, "America/Los_Angeles", 6)] {
            let incompatible = DeviceUsageSnapshot(schemaVersion: version, revision: count, timezone: timezone,
                                                   buckets: [], subagentStarts: [])
            try await other.publish(JSONEncoder().encode(incompatible), revision: count)
            try await peer.publish(JSONEncoder().encode(snapshot(tokens: count)), revision: count)
            store.refresh()
            try await waitForStore { !store.busy }
            XCTAssertEqual(store.sources.map(\.id), [peer.deviceID])
            XCTAssertEqual(store.sources.first?.clients.first?.summary.tokens, count)
            XCTAssertNotNil(store.compatibilityNotice)
        }
    }

    func testStoreDoesNotRedownloadItsOwnPublishedAsset() async throws {
        let cloud = FakeDeviceCloud(), (local, peer) = devices(cloud)
        try await local.enable()
        try await peer.enable()
        try await peer.publish(JSONEncoder().encode(snapshot(tokens: 2)), revision: 2)
        let ledger = LocalLedger(snapshot(tokens: 1))
        let store = DeviceSyncStore(service: local) { await ledger.snapshot }
        store.refresh()
        try await waitForStore { !store.busy }
        let firstDownloads = await cloud.downloads
        XCTAssertEqual(firstDownloads, 1)
        await ledger.replace(with: snapshot(tokens: 3))
        store.refresh(localChanged: true)
        try await waitForStore { !store.busy }
        let finalDownloads = await cloud.downloads
        XCTAssertEqual(finalDownloads, firstDownloads)
    }

    func testSigningEnvironmentsKeepIndependentPreferences() async throws {
        let suite = "ee.ryek.tokenory.sync-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let cloud = FakeDeviceCloud()
        let dev = DeviceCloudSync(backend: cloud, preferences: .init(defaults: defaults, host: "A", environment: "Development"))
        let release = DeviceCloudSync(backend: cloud, preferences: .init(defaults: defaults, host: "A", environment: "Production"))
        let unsigned = DeviceCloudSync(backend: cloud, preferences: .init(defaults: defaults, host: "A", environment: "local"))
        try await dev.enable()
        await unsigned.stop()
        XCTAssertTrue(dev.isEnabled)
        XCTAssertFalse(release.isEnabled)
        XCTAssertFalse(release.hasParticipated)
        XCTAssertFalse(unsigned.hasParticipated)
    }

    func testUseAcquisitionOrderAfterLedgerRestoreAndReuseUnchangedAsset() async throws {
        let cloud = FakeDeviceCloud(), (a, _) = devices(cloud)
        try await a.enable()
        let early = try await a.beginPublication()
        try await a.publish(Data([7]), revision: 200)
        try await a.publish(Data([9]), revision: 5)
        do {
            try await a.publish(Data([4]), revision: 300, publication: early)
            XCTFail("An out-of-order export reached the cloud")
        } catch DeviceCloudError.staleRevision { }
        try await a.publish(Data([9]), revision: 6)
        let latest = try await a.snapshots()
        XCTAssertEqual(latest.first?.data, Data([9]))
        XCTAssertEqual(latest.first?.revision, 6)
        let writes = await cloud.writes
        XCTAssertEqual(writes, 2)
    }

    func testInFlightWriteCannotReviveDeletedEpoch() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable()
        try await b.enable()
        try await a.publish(Data([1]), revision: 1)
        await cloud.gateNextWrite()
        let pending = Task { try await a.publish(Data([2]), revision: 2) }
        for _ in 0..<200 {
            if await cloud.isWaiting() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let waiting = await cloud.isWaiting()
        XCTAssertTrue(waiting)
        try await b.deleteAll()
        await cloud.releaseWrite()
        do { try await pending.value; XCTFail("Deleted data was republished") }
        catch DeviceCloudError.revoked { }
        XCTAssertFalse(a.isEnabled)
        let empty = try await b.snapshots()
        XCTAssertTrue(empty.isEmpty)
        try await a.enable()
        try await a.publish(Data([3]), revision: 1)
        let restored = try await b.snapshots()
        XCTAssertEqual(restored.map(\.data), [Data([3])])
        XCTAssertFalse(b.isEnabled)
    }

    func testOfflineDeleteCanBeRetriedAndAccountSwitchNeedsExplicitConsent() async throws {
        let cloud = FakeDeviceCloud(), (a, b) = devices(cloud)
        try await a.enable()
        try await a.publish(Data([8]), revision: 3)
        await cloud.setOnline(false)
        do { try await a.deleteDevice(); XCTFail("Offline delete reported success") }
        catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
        XCTAssertFalse(a.isEnabled)
        await cloud.setOnline(true)
        let stillPublished = try await b.snapshots()
        XCTAssertEqual(stillPublished.count, 1)
        try await a.deleteDevice()
        let empty = try await b.snapshots()
        XCTAssertTrue(empty.isEmpty)
        try await a.enable()
        await cloud.setAccount("account-2")
        do { try await a.publish(Data([8]), revision: 3); XCTFail("Another account received this Mac’s usage") }
        catch DeviceCloudError.accountChanged { }
        XCTAssertFalse(a.isEnabled)
        try await a.enable()
        try await a.publish(Data([9]), revision: 1)
        let newAccount = try await a.snapshots()
        XCTAssertEqual(newAccount.map(\.data), [Data([9])])
    }
}
