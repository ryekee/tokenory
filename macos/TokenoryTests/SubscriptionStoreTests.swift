// [INPUT]: Isolated preferences, temporary files and a deterministic account source, without user credentials.
// [OUTPUT]: Exercises midnight scheduling, restart and wake, ordered selection, privacy and recovery.
// [POS]: Test fixtures are shared with the Overview and Settings subscription tests. They never contact a provider.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation
import XCTest
@testable import Tokenory

actor TestSubscriptionSource: SubscriptionFetching {
    let catalogItems: [SubscriptionProvider]
    let now: Date
    private var blocked = Set<String>()
    private var fail = Set<String>()
    private var unavailable = false
    private var overrides = [String: SubscriptionReading]()
    private(set) var calls = [String]()
    private(set) var paidRequests = [String]()
    private(set) var inventoryCalls = 0
    private(set) var running = 0
    private(set) var peak = 0

    init(_ ids: [String] = ["codex", "claude", "openai", "deepseek", "bedrock", "azureopenai", "doubao"],
         now: Date = Date().addingTimeInterval(-5)) {
        let names = ["codex": "Codex", "claude": "Claude", "openai": "OpenAI API", "deepseek": "DeepSeek",
                     "bedrock": "AWS Bedrock", "azureopenai": "Azure OpenAI", "doubao": "Doubao",
                     "antigravity": "Antigravity", "copilot": "Copilot", "devin": "Devin"]
        self.now = now
        catalogItems = ids.map { id in
            .init(provider: id, displayName: names[id] ?? id, enabled: id == "codex" || id == "claude",
                  supportsAPIKey: ["openai", "deepseek"].contains(id), supportsCookie: ["codex", "claude"].contains(id),
                  supportsBrowserLogin: ["codex", "claude"].contains(id))
        }
    }
    init(catalog: [SubscriptionProvider]) {
        now = Date().addingTimeInterval(-5)
        catalogItems = catalog
    }

    func hold(_ ids: Set<String>) { blocked = ids }
    func reject(_ ids: Set<String>) { fail = ids }
    func use(_ reading: SubscriptionReading) { overrides[reading.provider] = reading }
    func catalogUnavailable(_ value: Bool) { unavailable = value }

    func catalog() async throws -> [SubscriptionProvider] {
        inventoryCalls += 1
        if unavailable { throw SubscriptionClient.Failure.unavailable }
        return catalogItems
    }

    func readAfterConfirmation(_ provider: String) async throws -> SubscriptionReading {
        paidRequests.append(provider)
        return Self.reading(provider, now: now)
    }

    func read(_ provider: String) async throws -> SubscriptionReading {
        running += 1
        peak = max(peak, running)
        calls.append(provider)
        defer { running -= 1 }
        while blocked.contains(provider) { try await Task.sleep(for: .milliseconds(5)) }
        if fail.contains(provider) { throw SubscriptionClient.Failure.failed }
        return overrides[provider] ?? Self.reading(provider, now: now)
    }

    static func reading(_ provider: String, now: Date, weeklyUsed: Double = 72) -> SubscriptionReading {
        let weekly = SubscriptionWindow(id: "weekly", title: "Weekly", usedPercent: provider == "codex" ? weeklyUsed : 38,
                                        windowMinutes: 10_080, resetsAt: now.addingTimeInterval(3 * 86_400), isRolling: false)
        let session = SubscriptionWindow(id: "session", title: "Session", usedPercent: 32,
                                         windowMinutes: 300, resetsAt: now.addingTimeInterval(2.5 * 3600), isRolling: false)
        let monetary = ["deepseek", "openai", "bedrock"].contains(provider)
        let value = SubscriptionMetric(label: "subscription.metric.balance", value: "$32.18")
        return .init(provider: provider, accountKey: "test-owner", updatedAt: now,
                     windows: monetary ? [] : [session, weekly], metrics: monetary ? [value] : [],
                     isEstimated: false, isStale: false)
    }
}

@MainActor
final class SubscriptionHarness {
    let key = "SubscriptionTests." + UUID().uuidString
    let directory: URL
    let defaults: UserDefaults
    let store: SubscriptionStore
    let source: TestSubscriptionSource

    init(source: TestSubscriptionSource = TestSubscriptionSource(), clock: @escaping @MainActor () -> Date = { Date() }) throws {
        self.source = source
        directory = FileManager.default.temporaryDirectory.appending(path: key)
        defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        store = SubscriptionStore(directory: directory, defaults: defaults, source: source, clock: clock)
    }
    func cleanup() {
        store.stop()
        defaults.removePersistentDomain(forName: key)
        try? FileManager.default.removeItem(at: directory)
    }

    func until(_ test: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<350 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for subscription state", file: file, line: line)
    }

    func prepare(_ selection: Set<String>) async throws {
        store.prepare()
        try await until { !store.loadingCatalog }
        store.track(selection)
    }
}

@MainActor
final class SubscriptionStoreTests: XCTestCase {
    @MainActor private final class TestClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    func testOrderedTrackingKeepsInFlightWorkAndRestoresOrderWithoutDuplicateIDs() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        await h.source.hold(["claude"])
        try await h.prepare(["claude", "codex", "deepseek"])
        try await h.until { h.store.refreshing == ["claude"] }
        let existing = h.store.history
        let revision = h.store.menuRevision
        h.store.trackOrdered(["deepseek", "claude", "unknown", "codex", "deepseek"])
        XCTAssertEqual(h.store.selected, ["deepseek", "claude", "codex"])
        XCTAssertEqual(h.store.menuRevision, revision + 1)
        XCTAssertEqual(h.store.history, existing)
        XCTAssertEqual(h.store.refreshing, ["claude"])
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
        let requests = await h.source.calls
        XCTAssertEqual(requests.sorted(), ["claude", "codex", "deepseek"])
        let restarted = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
        defer { restarted.stop() }
        XCTAssertEqual(restarted.selected, h.store.selected)
        h.store.track(["claude", "openai", "deepseek"])
        XCTAssertEqual(h.store.selected, ["deepseek", "claude", "openai"])
        try await h.until { h.store.refreshing.isEmpty }
        let after = await h.source.calls
        XCTAssertEqual(after.sorted(), ["claude", "codex", "deepseek", "openai"])
    }

    func testMenuRespectsManualOrderUnlessAServiceIsAtRisk() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let time = h.source.now
        await h.source.use(TestSubscriptionSource.reading("codex", now: time, weeklyUsed: 50))
        try await h.prepare(["codex", "claude", "deepseek"])
        try await h.until { h.store.refreshing.isEmpty }
        h.store.trackOrdered(["claude", "deepseek", "codex"])
        XCTAssertEqual(SubscriptionMenuItem.make(store: h.store, now: time)?.provider, "claude")
        h.store.trackOrdered(["deepseek", "codex", "claude"])
        XCTAssertEqual(SubscriptionMenuItem.make(store: h.store, now: time)?.provider, "deepseek")
        await h.source.use(TestSubscriptionSource.reading("codex", now: time.addingTimeInterval(1), weeklyUsed: 88))
        h.store.refresh("codex")
        try await h.until { h.store.refreshing.isEmpty }
        let urgent = try XCTUnwrap(SubscriptionMenuItem.make(store: h.store, now: time.addingTimeInterval(1)))
        XCTAssertTrue(urgent.warning)
        XCTAssertEqual(urgent.provider, "codex")
    }

    func testMidnightPreemptsTheNormalDelayAndCoalescesWakeAndClockNotifications() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let clock = TestClock(midnight.addingTimeInterval(-4))
        let h = try SubscriptionHarness(clock: { clock.now })
        defer { h.cleanup() }
        XCTAssertEqual(SubscriptionStore.nextPollDelay(900, now: clock.now), 4, accuracy: 0.001)
        XCTAssertEqual(SubscriptionStore.nextPollDelay(1, now: midnight), 10, accuracy: 0.001)
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now, weeklyUsed: 48))
        try await h.prepare(["codex", "azureopenai", "bedrock"])
        try await h.until { h.store.refreshing.isEmpty }
        await h.source.hold(["codex"])
        clock.now = midnight.addingTimeInterval(2)
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now, weeklyUsed: 49))
        h.store.start()
        XCTAssertEqual(h.store.refreshing, ["codex"])
        h.store.start()
        h.store.refreshDue()
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
        h.store.start()
        XCTAssertTrue(h.store.refreshing.isEmpty)
        let calls = await h.source.calls
        let paid = await h.source.paidRequests
        XCTAssertEqual(calls, ["codex", "codex"])
        XCTAssertTrue(paid.isEmpty)
        let file = h.directory.appending(path: "subscription-history.json")
        try await h.until {
            guard let bytes = try? Data(contentsOf: file),
                  let saved = try? JSONDecoder().decode([String: SubscriptionHistory].self, from: bytes) else { return false }
            return saved["codex"]?.weeks.last?.baseline == .init(at: midnight, used: 49, sampledAt: clock.now)
        }
    }

    func testMidnightSnapshotReachesDiskWhileAnotherProviderIsBlocked() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let clock = TestClock(midnight.addingTimeInterval(-120))
        let h = try SubscriptionHarness(clock: { clock.now })
        defer { h.cleanup() }
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now, weeklyUsed: 36))
        try await h.prepare(["codex", "claude"])
        try await h.until { h.store.refreshing.isEmpty }
        clock.now = midnight.addingTimeInterval(4)
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now, weeklyUsed: 40))
        await h.source.hold(["claude"])
        h.store.start()
        let file = h.directory.appending(path: "subscription-history.json")
        try await h.until {
            guard let bytes = try? Data(contentsOf: file),
                  let saved = try? JSONDecoder().decode([String: SubscriptionHistory].self, from: bytes) else { return false }
            return saved["codex"]?.weeks.last?.baseline == .init(at: midnight, used: 40, sampledAt: clock.now)
        }
        XCTAssertEqual(h.store.refreshing, ["claude"])
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
    }

    func testSlowReadReturningYesterdaysDataRechecksOnceAfterMidnight() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let clock = TestClock(midnight.addingTimeInterval(-4))
        let h = try SubscriptionHarness(clock: { clock.now })
        defer { h.cleanup() }
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now))
        await h.source.hold(["codex"])
        try await h.prepare(["codex"])
        XCTAssertEqual(h.store.refreshing, ["codex"])
        clock.now = midnight.addingTimeInterval(2)
        h.store.start()
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
        h.store.start()
        let calls = await h.source.calls
        XCTAssertEqual(calls, ["codex", "codex"])
        XCTAssertTrue(h.store.refreshing.isEmpty)
    }

    func testColdStartUsesLastArchivedReadingWithoutChangingTheLedgerDay() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let night = midnight.addingTimeInterval(-3_600)
        let clock = TestClock(night)
        let h = try SubscriptionHarness(clock: { clock.now })
        defer { h.cleanup() }
        await h.source.use(TestSubscriptionSource.reading("codex", now: night, weeklyUsed: 60))
        try await h.prepare(["codex"])
        let file = h.directory.appending(path: "subscription-history.json")
        try await h.until { h.store.refreshing.isEmpty && FileManager.default.fileExists(atPath: file.path) }
        h.store.stop()
        clock.now = midnight.addingTimeInterval(25_200)
        await h.source.use(TestSubscriptionSource.reading("codex", now: clock.now, weeklyUsed: 66))
        let restarted = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source, clock: { clock.now })
        defer { restarted.stop() }
        restarted.start()
        try await h.until { restarted.history["codex"]?.latest.updatedAt == clock.now }
        let entry = try XCTUnwrap(restarted.history["codex"])
        let lane = try XCTUnwrap(entry.latest.comparisonAllowance)
        let delta = try XCTUnwrap(entry.consumption(for: lane, now: clock.now))
        XCTAssertEqual(delta.period, .day)
        XCTAssertEqual(delta.previousDaySample, night)
        XCTAssertEqual(delta.points, 6)
        XCTAssertEqual(delta.ranges, [.init(from: midnight, to: clock.now)])
    }

    func testMenuOpensTheMostConstrainedWeeklyPool() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let time = h.source.now
        let regular = TestSubscriptionSource.reading("codex", now: time)
        let spark = SubscriptionWindow(id: "spark", title: "Spark", usedPercent: 96, windowMinutes: 10_080,
                                       resetsAt: time.addingTimeInterval(3 * 86_400), isRolling: false, modelGroup: .spark)
        await h.source.use(.init(provider: "codex", accountKey: "owner", updatedAt: time, windows: regular.windows + [spark],
                                 metrics: [], isEstimated: false, isStale: false))
        try await h.prepare(["codex"])
        try await h.until { h.store.refreshing.isEmpty }
        let item = try XCTUnwrap(SubscriptionMenuItem.make(store: h.store, now: .now))
        XCTAssertTrue(item.warning)
        XCTAssertEqual(item.lane, "spark")
        XCTAssertEqual(item.remaining, 4)
    }

    func testUnverifiedLangdockSessionClearsPriorReadingAndIsNeverArchived() async throws {
        let h = try SubscriptionHarness(source: TestSubscriptionSource(["langdock", "codex"]))
        defer { h.cleanup() }
        try await h.prepare(["langdock", "codex"])
        let file = h.directory.appending(path: "subscription-history.json")
        try await h.until {
            guard h.store.refreshing.isEmpty, let data = try? Data(contentsOf: file),
                  let saved = try? JSONDecoder().decode([String: SubscriptionHistory].self, from: data) else { return false }
            return Set(saved.keys) == ["codex"]
        }
        XCTAssertNotNil(h.store.history["langdock"])
        await h.source.reject(["langdock"])
        h.store.refresh("langdock")
        try await h.until { h.store.failed.contains("langdock") }
        XCTAssertNil(h.store.history["langdock"])
    }

    func testNoImplicitSignInsAndNoBillingOnLaunchOrBatchRefresh() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        h.store.start()
        XCTAssertFalse(h.store.loadingCatalog)
        XCTAssertFalse(h.store.notificationsEnabled)
        let before = await h.source.inventoryCalls
        XCTAssertEqual(before, 0)
        try await h.prepare(["bedrock", "azureopenai", "invalid"])
        XCTAssertEqual(h.store.selected, ["bedrock", "azureopenai"])
        h.store.start()
        h.store.setVisible(true)
        h.store.refreshDue(now: Date().addingTimeInterval(100_000))
        h.store.refresh()
        h.store.refresh("bedrock")
        h.store.refreshAfterConfirmation("azureopenai")
        XCTAssertTrue(h.store.refreshing.isEmpty)
        let normal = await h.source.calls
        let initial = await h.source.paidRequests
        XCTAssertTrue(normal.isEmpty)
        XCTAssertTrue(initial.isEmpty)
        h.store.refreshAfterConfirmation("bedrock")
        try await h.until { h.store.refreshing.isEmpty }
        h.store.refreshDue(now: Date().addingTimeInterval(100_000))
        let after = await h.source.paidRequests
        XCTAssertEqual(after, ["bedrock"])
        XCTAssertNotNil(h.store.history["bedrock"])
        XCTAssertNil(h.store.history["azureopenai"])
    }

    func testBoundedPollingAndSingleQueuedManualRetry() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        await h.source.hold(["codex", "claude", "openai"])
        try await h.prepare(["codex", "claude", "openai", "deepseek", "doubao"])
        for _ in 0..<150 where await h.source.peak < 3 { try await Task.sleep(for: .milliseconds(5)) }
        let peak = await h.source.peak
        XCTAssertEqual(peak, 3)
        h.store.refresh("codex")
        await h.source.hold(["claude"])
        try await h.until { h.store.refreshing == ["claude"] }
        h.store.refresh("codex")
        h.store.refresh("codex")
        XCTAssertEqual(h.store.refreshing, ["codex", "claude"])
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
        let calls = await h.source.calls
        XCTAssertEqual(calls.filter { $0 == "codex" }.count, 2)
        XCTAssertEqual(calls.count, 6)
        XCTAssertEqual(h.store.history.count, 5)
        h.store.refreshDue(now: Date().addingTimeInterval(360))
        XCTAssertTrue(h.store.refreshing.isEmpty)
        h.store.setVisible(true)
        h.store.refreshDue(now: Date().addingTimeInterval(360))
        XCTAssertEqual(h.store.refreshing.count, 5)
        try await h.until { h.store.refreshing.isEmpty }
        let finalPeak = await h.source.peak
        XCTAssertLessThanOrEqual(finalPeak, 3)
    }

    func testCatalogFailureAndProviderFailureKeepSuccessfulReadings() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        await h.source.catalogUnavailable(true)
        h.store.prepare()
        try await h.until { h.store.catalogFailed }
        XCTAssertTrue(h.store.selected.isEmpty)
        await h.source.catalogUnavailable(false)
        try await h.prepare(["codex", "claude"])
        try await h.until { h.store.refreshing.isEmpty }
        let previous = h.store.history["codex"]
        await h.source.reject(["codex"])
        h.store.refresh("codex")
        try await h.until { h.store.failed.contains("codex") }
        XCTAssertEqual(previous, h.store.history["codex"])
        XCTAssertNotNil(h.store.history["claude"])
        XCTAssertEqual(SubscriptionMenuItem.make(store: h.store, now: Date())?.provider, "claude")
        h.store.refreshDue(now: Date().addingTimeInterval(30))
        XCTAssertTrue(h.store.refreshing.isEmpty)
        await h.source.reject([])
        h.store.refresh("codex")
        try await h.until { h.store.failed.isEmpty }
        XCTAssertEqual(SubscriptionMenuItem.make(store: h.store, now: Date())?.provider, "codex")
        XCTAssertTrue(SubscriptionMenuItem.make(store: h.store, now: Date())?.warning == true)
    }

    func testDeselectCancelsProviderAndPreviousSignInIsNotShown() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        await h.source.hold(["claude"])
        try await h.prepare(["claude", "codex"])
        try await h.until { h.store.history["codex"] != nil }
        h.store.track(["codex"])
        await h.source.hold(["codex"])
        h.store.signInChanged("codex")
        XCTAssertTrue(h.store.history.isEmpty)
        XCTAssertEqual(h.store.refreshing, ["codex"])
        await h.source.hold([])
        try await h.until { h.store.refreshing.isEmpty }
        XCTAssertEqual(Set(h.store.history.keys), ["codex"])
        h.store.track([])
        XCTAssertTrue(h.store.history.isEmpty)
        XCTAssertTrue(h.store.refreshing.isEmpty)
    }

    func testPrivateCacheRestoresOnlySelectedProvidersAndKeepsToolOverride() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex"])
        try await h.until { h.store.history["codex"] != nil }
        h.store.setLocalTool("claude", for: "codex")
        let archive = h.directory.appending(path: "subscription-history.json")
        try await h.until {
            guard let data = try? Data(contentsOf: archive) else { return false }
            return (try? JSONDecoder().decode([String: SubscriptionHistory].self, from: data))?["codex"] != nil
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        await h.source.hold(["codex"])
        let restarted = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
        defer { restarted.stop() }
        restarted.start()
        try await h.until { restarted.history["codex"] != nil }
        XCTAssertEqual(restarted.history["codex"], h.store.history["codex"])
        XCTAssertEqual(restarted.scope("codex")?.clients, ["claude"])
        restarted.setLocalTool(nil, for: "codex")
        XCTAssertEqual(restarted.scope("codex")?.clients, ["codex"])
        XCTAssertTrue(restarted.refreshing.contains("codex"))
    }
}
