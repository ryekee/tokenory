// [INPUT]: Explicitly selected services, their existing sign-ins and the host worker.
// [OUTPUT]: Ordered services, bounded polling at local midnight and on wake, shared quota readings and per-account notifications.
// [POS]: The main application owns this store. The dashboard process never launches collectors or handles credentials.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation
import Observation
import UserNotifications

private actor SubscriptionArchive {
    let file: URL
    private var savedGeneration = -1

    init(directory: URL) { file = directory.appendingPathComponent("subscription-history.json") }

    func load() -> [String: SubscriptionHistory] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 16_777_216,
              let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: SubscriptionHistory].self, from: data)) ?? [:]
    }

    func save(_ history: [String: SubscriptionHistory], generation: Int) throws {
        guard generation > savedGeneration else { return }
        let data = try JSONEncoder().encode(history)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".subscription-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        savedGeneration = generation
    }
}

protocol SubscriptionFetching: Sendable {
    func catalog() async throws -> [SubscriptionProvider]
    func read(_ provider: String) async throws -> SubscriptionReading
    func readAfterConfirmation(_ provider: String) async throws -> SubscriptionReading
    func refreshBrowserLogin(_ provider: String, profile: SubscriptionBrowserProfile?, region: SubscriptionRegion?) async throws
}

extension SubscriptionFetching {
    func readAfterConfirmation(_ provider: String) async throws -> SubscriptionReading {
        throw SubscriptionClient.Failure.invalidProvider
    }
    func refreshBrowserLogin(_ provider: String, profile: SubscriptionBrowserProfile?, region: SubscriptionRegion?) async throws {
        throw SubscriptionClient.Failure.invalidProvider
    }
}

extension SubscriptionClient: SubscriptionFetching {}

/// A local presentation preference. This never enables collection or macOS notifications.
enum SubscriptionMenuMode: String, CaseIterable {
    case hidden, risk, always
}

@MainActor @Observable
final class SubscriptionStore {
    private static let menuKey = "subscriptions.menuMode"
    private static let enabledKey = "subscriptions.tracked"
    private static let notificationsKey = "subscriptions.warnEarly"
    private static let overridesKey = "subscriptions.localTools"
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let archive: SubscriptionArchive
    @ObservationIgnored private let source: any SubscriptionFetching
    @ObservationIgnored let client: SubscriptionClient
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var catalogUpdate: Task<Void, Never>?
    @ObservationIgnored private var browserLogin: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var checkpoint: Task<Void, Never>?
    @ObservationIgnored private var fetch: Task<Void, Never>?
    @ObservationIgnored private var queued = Set<String>()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var saveNumber = 0
    @ObservationIgnored private var prepared = false
    @ObservationIgnored private var active = false
    @ObservationIgnored private var lastAttempt: [String: Date] = [:]
    @ObservationIgnored private var failures: [String: Int] = [:]

    private(set) var catalog: [SubscriptionProvider] = []
    private(set) var selected: [String]
    private(set) var history: [String: SubscriptionHistory] = [:]
    private(set) var failed = Set<String>()
    private(set) var refreshing = Set<String>()
    private(set) var signingIn: String?
    private(set) var loginFailed: String?
    private(set) var loadingCatalog = false
    private(set) var catalogFailed = false
    private(set) var archiveFailed = false
    private(set) var notificationsEnabled: Bool
    private(set) var notificationDenied = false
    private(set) var localTools: [String: String]
    private(set) var menuMode: SubscriptionMenuMode
    private(set) var menuRevision = 0

    func setMenuMode(_ mode: SubscriptionMenuMode) {
        guard menuMode != mode else { return }
        menuMode = mode
        defaults.set(mode.rawValue, forKey: Self.menuKey)
        menuRevision &+= 1
    }

    init(directory: URL, defaults: UserDefaults = .standard, source: (any SubscriptionFetching)? = nil,
         clock: @escaping @MainActor () -> Date = { Date() }) {
        self.clock = clock
        self.defaults = defaults
        client = SubscriptionClient(directory: directory)
        self.source = source ?? client
        archive = SubscriptionArchive(directory: directory)
        var seen = Set<String>()
        selected = (defaults.stringArray(forKey: Self.enabledKey) ?? []).filter { seen.insert($0).inserted }
        menuMode = defaults.string(forKey: Self.menuKey).flatMap(SubscriptionMenuMode.init(rawValue:)) ?? .hidden
        notificationsEnabled = defaults.bool(forKey: Self.notificationsKey)
        localTools = defaults.dictionary(forKey: Self.overridesKey) as? [String: String] ?? [:]
    }

    func name(_ id: String) -> String {
        catalog.first { $0.provider == id }?.displayName ?? id
    }

    func scope(_ id: String) -> SubscriptionScope? {
        localTools[id].map { SubscriptionScope(clients: [$0], providers: []) } ?? SubscriptionScope.local(for: id)
    }

    func setLocalTool(_ tool: String?, for id: String) {
        guard localTools[id] != tool else { return }
        localTools[id] = tool
        menuRevision &+= 1
        defaults.set(localTools, forKey: Self.overridesKey)
    }

    func start() {
        guard !selected.isEmpty else { return }
        prepare()
    }

    func setVisible(_ visible: Bool) {
        active = visible
        if visible { prepare() }
        schedule()
    }

    func prepare() {
        guard !loadingCatalog else { return }
        guard !prepared else { refreshDue(); return }
        loadingCatalog = true
        catalogFailed = false
        preparation = Task { [weak self, source, archive] in
            do {
                let available = try await source.catalog()
                guard !available.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                let saved = await archive.load()
                guard let self, !Task.isCancelled else { return }
                self.catalog = available
                let valid = Set(available.map(\.provider))
                self.selected = self.selected.filter { valid.contains($0) }
                self.history = saved.filter { self.selected.contains($0.key) && $0.key == $0.value.latest.provider
                    && $0.key != "langdock" }
                self.prepared = true
                self.loadingCatalog = false
                self.menuRevision &+= 1
                self.refreshDue()
            } catch {
                guard !Task.isCancelled else { return }
                self?.loadingCatalog = false
                self?.catalogFailed = true
                self?.schedule()
            }
        }
    }

    func track(_ ids: Set<String>) {
        let added = ids.subtracting(selected)
        trackOrdered(selected.filter(ids.contains) + catalog.map(\.provider).filter(added.contains))
    }

    /// Changing display order alone must leave logins, in-flight reads, retry timers and history intact.
    func trackOrdered(_ providers: [String]) {
        guard prepared else { return }
        var available = Set(catalog.map(\.provider))
        let next = providers.filter { available.remove($0) != nil }
        guard next != selected else { return }
        let ids = Set(next)
        let membershipChanged = ids != Set(selected)
        selected = next
        defaults.set(next, forKey: Self.enabledKey)
        menuRevision &+= 1
        guard membershipChanged else { return }
        cancelRefresh()
        failed.formIntersection(ids)
        history = history.filter { ids.contains($0.key) }
        lastAttempt = lastAttempt.filter { ids.contains($0.key) }
        failures = failures.filter { ids.contains($0.key) }
        persist()
        refreshDue()
    }

    func refresh(_ provider: String? = nil) {
        guard prepared else { prepare(); return }
        enqueue(selected.filter { SubscriptionAccess($0).scheduled && (provider == nil || provider == $0) && signingIn != $0 })
    }

    func refreshAfterConfirmation(_ provider: String) {
        guard prepared, selected.contains(provider), SubscriptionAccess(provider) == .manualCostExplorer else { return }
        enqueue([provider])
    }

    func importBrowserLoginAfterConfirmation(_ id: String, profile: SubscriptionBrowserProfile?, region: SubscriptionRegion?) {
        guard signingIn == nil, selected.contains(id), !refreshing.contains(id),
              catalog.contains(where: { $0.provider == id && $0.supportsBrowserLogin }) else { return }
        signingIn = id
        loginFailed = nil
        browserLogin = Task { [weak self, source] in
            let success = (try? await source.refreshBrowserLogin(id, profile: profile, region: region)) != nil
            guard let self, !Task.isCancelled, self.signingIn == id else { return }
            self.signingIn = nil
            if success { self.signInChanged(id) } else { self.loginFailed = id }
        }
    }

    private func enqueue(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        if fetch != nil {
            // A provider can already be visible while other providers are still in flight.
            queued.formUnion(ids.filter { !refreshing.contains($0) })
            refreshing.formUnion(queued)
            return
        }
        collect(ids)
    }

    func signInChanged(_ provider: String) {
        cancelRefresh()
        history.removeValue(forKey: provider)
        failed.remove(provider)
        failures.removeValue(forKey: provider)
        lastAttempt.removeValue(forKey: provider)
        menuRevision &+= 1
        catalogUpdate?.cancel()
        catalogUpdate = Task { [weak self, source] in
            guard let list = try? await source.catalog(), !list.isEmpty, !Task.isCancelled else { return }
            self?.catalog = list
            self?.menuRevision &+= 1
        }
        persist()
        refreshDue()
    }

    func refreshDue(now time: Date? = nil) {
        guard prepared, fetch == nil else { return }
        let now = time ?? clock()
        let midnight = Calendar.current.startOfDay(for: now)
        let due = selected.filter { id in
            guard SubscriptionAccess(id).scheduled, signingIn != id else { return false }
            // Calendar notifications, waking and the poll timer may all arrive together.
            // A single attempt in this local day consumes the midnight refresh.
            guard let attempt = lastAttempt[id], attempt >= midnight else { return true }
            let interval = active ? 300.0 : 900.0
            let backoff = min(3600, interval * Double(1 << min(failures[id] ?? 0, 4)))
            if now.timeIntervalSince(attempt) >= backoff || attempt > now { return true }
            return history[id]?.latest.windows.contains { window in
                guard let reset = window.resetsAt else { return false }
                return attempt < reset && reset <= now
            } == true
        }
        if due.isEmpty { schedule() } else { collect(due) }
    }

    static func nextPollDelay(_ regular: TimeInterval, now: Date, calendar: Calendar = .current) -> TimeInterval {
        let delay = max(10, regular)
        guard let next = calendar.dateInterval(of: .day, for: now)?.end, next > now else { return delay }
        return min(delay, next.timeIntervalSince(now))
    }

    private func schedule() {
        polling?.cancel()
        let scheduled = selected.filter { SubscriptionAccess($0).scheduled }
        guard !scheduled.isEmpty, fetch == nil else { return }
        let now = clock()
        let regular: TimeInterval = active ? 300 : 900
        var delay = regular
        for id in scheduled {
            guard let attempt = lastAttempt[id] else { continue }
            if failed.contains(id) { continue }
            delay = min(delay, attempt.addingTimeInterval(regular).timeIntervalSince(now))
            for window in history[id]?.latest.windows ?? [] {
                if let end = window.resetsAt, end > attempt {
                    delay = min(delay, end.timeIntervalSince(now) + 2)
                }
            }
        }
        let wait = Self.nextPollDelay(delay, now: now)
        polling = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.prepare()
        }
    }

    private func cancelRefresh() {
        generation += 1
        fetch?.cancel()
        fetch = nil
        browserLogin?.cancel()
        signingIn = nil
        loginFailed = nil
        polling?.cancel()
        queued.removeAll()
        refreshing = []
    }

    private func collect(_ ids: [String]) {
        polling?.cancel()
        generation += 1
        let ticket = generation
        let started = clock()
        refreshing = Set(ids)
        fetch = Task { [weak self, source] in
            await withTaskGroup(of: (String, SubscriptionReading?).self) { group in
                var iterator = ids.makeIterator()
                func enqueue(_ id: String) {
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return (id, nil) }
                        if SubscriptionAccess(id) == .manualCostExplorer {
                            return (id, try? await source.readAfterConfirmation(id))
                        }
                        return (id, try? await source.read(id))
                    }
                }
                for _ in 0..<min(3, ids.count) { if let id = iterator.next() { enqueue(id) } }
                for await (id, result) in group {
                    guard !Task.isCancelled, let self, self.generation == ticket else {
                        group.cancelAll()
                        return
                    }
                    self.accept(result, for: id, started: started, now: self.clock())
                    if let next = iterator.next() { enqueue(next) }
                }
            }
            guard let self, !Task.isCancelled, self.generation == ticket else { return }
            self.fetch = nil
            self.persist()
            let next = self.selected.filter(self.queued.contains)
            self.queued.removeAll()
            if next.isEmpty { self.refreshDue() } else { self.collect(next) }
        }
    }

    private func accept(_ result: SubscriptionReading?, for id: String, started: Date, now: Date) {
        defer { menuRevision &+= 1 }
        // A slow batch may finish across midnight. Retry yesterday's result once,
        // but never start a second request for an already current reading.
        let midnight = Calendar.current.startOfDay(for: now)
        let missed = started < midnight && (result?.updatedAt ?? .distantPast) < midnight
        lastAttempt[id] = missed ? started : now
        refreshing.remove(id)
        guard let result, result.provider == id, result.updatedAt <= now.addingTimeInterval(60) else {
            // This session-only provider cannot revalidate a prior browser identity across CLI launches.
            if id == "langdock" { history.removeValue(forKey: id) }
            failed.insert(id)
            failures[id] = min(4, (failures[id] ?? 0) + 1)
            return
        }
        let uninterrupted = failed.remove(id) == nil
        if loginFailed == id { loginFailed = nil }
        failures[id] = nil
        let previous = history[id]?.latest.updatedAt
        var record = history[id] ?? SubscriptionHistory(result)
        let warning = record.accept(result, at: now, canNotify: notificationsEnabled && uninterrupted)
        history[id] = record
        if !refreshing.isEmpty, checkpoint == nil, result.updatedAt >= midnight,
           (previous ?? .distantPast) < midnight, !result.isStale, !result.isEstimated, result.accountKey != nil {
            // A slow or unavailable service must not hold every other midnight snapshot
            // in memory for the rest of the batch. Coalesce near-simultaneous responses.
            checkpoint = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.persist()
            }
        }
        if let warning { postWarning(warning, reading: record.latest) }
    }

    private func persist() {
        checkpoint?.cancel()
        checkpoint = nil
        saveNumber += 1
        let number = saveNumber
        Task { [weak self, archive, history] in
            let ok = (try? await archive.save(history.filter { $0.key != "langdock" }, generation: number)) != nil
            if let self, self.saveNumber == number { self.archiveFailed = !ok }
        }
    }

    func setWarnings(_ enabled: Bool) async {
        let granted = enabled ? (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true : false
        notificationDenied = enabled && !granted
        notificationsEnabled = granted
        defaults.set(granted, forKey: Self.notificationsKey)
    }

    private func postWarning(_ window: SubscriptionWindow, reading: SubscriptionReading) {
        guard let pace = SubscriptionPace(window, reading: reading, now: .now), let lead = pace.earlyBy else { return }
        let content = UNMutableNotificationContent()
        content.title = LF("subscription.warning.title", name(reading.provider), SubscriptionText.title(window))
        content.body = LF("subscription.warning.body", SubscriptionText.percent(window.remaining),
                          SubscriptionText.duration(lead), SubscriptionText.reset(window.resetsAt))
        content.userInfo = ["provider": reading.provider, "lane": window.id]
        let request = UNNotificationRequest(identifier: "subscription." + reading.provider + "." + window.id,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func stop() {
        preparation?.cancel()
        catalogUpdate?.cancel()
        if checkpoint != nil { persist() }
        cancelRefresh()
    }
}
