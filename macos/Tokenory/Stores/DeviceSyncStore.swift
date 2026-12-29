// [INPUT]: A local worker, the signed private CloudKit store and the selected reporting period.
// [OUTPUT]: Named annual sources with ordinary snapshot fallback, revision-matched annual uploads for years with local snapshot usage, range-scoped insight inputs, named device scopes, compact local and remote filter catalogs and reports, background-built reports and localized iCloud recovery guidance.
// [POS]: Sync continues without building dashboard projections while the window is hidden.
import CloudKit
import Foundation
import Observation
import OSLog

struct DeviceFilterCatalog: Decodable, Sendable {
    let clients: [UsageGroup]
    let providers: [UsageGroup]
    let models: [UsageGroup]

    init(_ report: UsageReport) {
        clients = report.clients
        providers = report.providers
        models = report.models
    }
}

struct DeviceSourceSummary: Identifiable, Sendable {
    let id: String
    let name: String
    let updatedAt: Date
    let catalog: DeviceFilterCatalog
    var clients: [UsageGroup] { catalog.clients }
}

private struct DeviceProjection: Sendable {
    let filter: UsageFilter
    let overview: UsageReport?
    let local: UsageReport?
    let localRevision: Int64?
    let remote: [String: UsageReport]
    let snapshotVersion: Int
    let annual: DeviceAnnualProjection
}

private struct DeviceAnnualProjection: Sendable {
    let filter: UsageFilter
    let localCalendar: UsageActivity?
    let activity: ActivityReport?
    let remoteActivity: [String: ActivityReport]
    let calendar: UsageActivity?
    let remoteCalendars: [String: UsageActivity]
}

@MainActor @Observable
final class DeviceSyncStore {
    private let service: DeviceCloudSync
    private let loadSnapshot: @Sendable () async throws -> DeviceUsageSnapshot
    typealias RecapLoader = @Sendable (Int) async throws -> AnnualRecapDevicePayload
    private let loadRecap: RecapLoader?
    @ObservationIgnored private var publishedRecaps: (revision: Int64, year: Int)?
    @ObservationIgnored private var recapTask: Task<Void, Never>?
    @ObservationIgnored private var nextRecapAttempt = ContinuousClock.now
    @ObservationIgnored var remoteRecapsChanged: (() -> Void)?
    @ObservationIgnored private var recapPublication: (token: DeviceCloudPublication, batch: RecapBatch)?
    let availableForLedger: Bool
    private(set) var enabled: Bool
    private(set) var busy = false
    private(set) var managing = false
    private(set) var pausing = false
    private(set) var lastContact: Date?
    private(set) var managementError: String?
    private var transferError: String?
    private var revoked = false
    private var incompatibleDevices = false
    var message: String? {
        managementError ?? (revoked ? DeviceCloudError.revoked.localizedDescription : nil) ?? transferError
    }
    var compatibilityNotice: String? { incompatibleDevices ? L("cloud.incompatibleDevices") : nil }
    private(set) var hasUnconfirmedDeviceDeletion = false
    private(set) var hasUnconfirmedAllDeletion = false
    private(set) var sources: [DeviceSourceSummary] = []
    private var projection: DeviceProjection?
    @ObservationIgnored private var snapshots: [String: DeviceUsageSnapshot] = [:]
    @ObservationIgnored private var remoteRecaps: [String: [String: AnnualRecapCloudRef]] = [:]
    @ObservationIgnored private var recapRevisions: [String: Int64] = [:]
    @ObservationIgnored private var remoteDates: [String: Date] = [:]
    @ObservationIgnored private var localDirty = true
    @ObservationIgnored private var requiredLocalRevision: Int64?
    @ObservationIgnored private var retainedLocalReport: (filter: UsageFilter, report: UsageReport)?
    @ObservationIgnored private var uploadPending = false
    @ObservationIgnored private var selection = UsageFilter()
    @ObservationIgnored private var year: (String, String)?
    @ObservationIgnored private var snapshotVersion = 0
    private(set) var annualVersion = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var accountObserver: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored var localProjectionChanged: (() -> Void)?

    var localDeviceID: String { service.deviceID }
    var localName: String { service.deviceName }
    var deviceScopes: [OverviewDeviceScope] {
        [.all, .local] + sources.map { .remote($0.id) }
    }

    func resolvedScope(_ scope: OverviewDeviceScope) -> OverviewDeviceScope {
        if case .remote(let id) = scope, !sources.contains(where: { $0.id == id }) { return .all }
        return scope
    }

    func scopeTitle(_ scope: OverviewDeviceScope) -> String {
        switch scope {
        case .all: L("filter.all_devices")
        case .local: localName
        case .remote(let id): name(id)
        }
    }

    func filterCatalogs(for scope: OverviewDeviceScope, local: DeviceFilterCatalog?) -> [DeviceFilterCatalog] {
        switch scope {
        case .all: (local.map { [$0] } ?? []) + sources.map(\.catalog)
        case .local: local.map { [$0] } ?? []
        case .remote(let id): sources.first { $0.id == id }.map { [$0.catalog] } ?? []
        }
    }

    var hasLocalSnapshot: Bool { snapshots[service.deviceID] != nil }
    func name(_ id: String) -> String { sources.first { $0.id == id }?.name ?? id }
    func overview(for filter: UsageFilter?) -> UsageReport? { projection?.filter == filter ? projection?.overview : nil }
    func remote(for filter: UsageFilter?) -> [String: UsageReport] { projection?.filter == filter ? projection?.remote ?? [:] : [:] }
    func local(for filter: UsageFilter?) -> UsageReport? { projection?.filter == filter ? projection?.local : nil }
    func insightSnapshots(for scope: OverviewDeviceScope) -> [String: DeviceUsageSnapshot] {
        switch scope {
        case .local: [:]
        case .all: snapshots
        case .remote(let id): snapshots.filter { $0.key == id }
        }
    }

    func localRevision(for filter: UsageFilter) -> Int64? {
        projection?.filter == filter ? projection?.localRevision : nil
    }
    func retainMatchingLocalReport(_ report: UsageReport, for filter: UsageFilter) {
        guard localRevision(for: filter) == report.revision else { return }
        retainedLocalReport = (filter, report)
    }
    func matchingLocalReport(_ report: UsageReport?, for filter: UsageFilter) -> UsageReport? {
        guard let revision = localRevision(for: filter) else { return nil }
        if let report, report.revision == revision { return report }
        guard let retainedLocalReport, retainedLocalReport.filter == filter,
              retainedLocalReport.report.revision == revision else { return nil }
        return retainedLocalReport.report
    }
    var localCalendar: UsageActivity? { projection?.annual.localCalendar }
    var activity: ActivityReport? { projection?.annual.activity }
    var remoteActivity: [String: ActivityReport] { projection?.annual.remoteActivity ?? [:] }
    var calendar: UsageActivity? { projection?.annual.calendar }
    var remoteCalendars: [String: UsageActivity] { projection?.annual.remoteCalendars ?? [:] }

    convenience init(engine: EngineClient, usesDefaultLedger: Bool) {
        self.init(service: DeviceCloudSync(),
                  availableForLedger: usesDefaultLedger && ProcessInfo.processInfo.environment["TOKENORY_TESTING"] != "1",
                  loadRecap: { try await engine.annualRecap(year: $0) }) {
            try await engine.deviceUsageSnapshot()
        }
    }

    init(service: DeviceCloudSync, availableForLedger: Bool = true,
         loadRecap: RecapLoader? = nil,
         loadSnapshot: @escaping @Sendable () async throws -> DeviceUsageSnapshot) {
        self.loadRecap = loadRecap
        self.loadSnapshot = loadSnapshot
        self.service = service
        self.availableForLedger = availableForLedger
        enabled = availableForLedger && service.isEnabled
        revoked = availableForLedger && service.wasRevoked
        updatePendingDeletes()
    }

    func start() {
        guard availableForLedger, timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        accountObserver = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged).map({ _ in true }) {
                guard let self else { return }
                generation += 1
                resetSnapshots()
                revoked = false
                lastContact = nil
                refresh(localChanged: true)
            }
        }
        #if CLOUD_DEVELOPMENT
        if ProcessInfo.processInfo.arguments.contains("--enable-icloud-sync"), !enabled { Task { await enable() } }
        #endif
    }

    @ObservationIgnored private var projectionCache: [UsageFilter: DeviceProjection] = [:]
    @ObservationIgnored private var projectionCacheVersion = -1
    @ObservationIgnored private var dashboardVisible = true

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        if visible, projection?.snapshotVersion != snapshotVersion { updateDashboardProjection() }
    }

    func releaseDashboardProjections() {
        guard !dashboardVisible else { return }
        year = nil
        projectionCache = [:]
        projection = nil
        retainedLocalReport = nil
    }

    /// Publish the matching local report and device breakdown in a single main-actor turn.
    func select(_ filter: UsageFilter, from: String, to: String,
                whileCurrent: () -> Bool = { true }, commit: () -> Void = {}) async {
        var annualFilter = filter
        annualFilter.from = from
        annualFilter.to = to
        annualFilter.offset = 0
        annualFilter.limit = UsageFilter().limit
        while dashboardVisible, whileCurrent() {
            let version = snapshotVersion
            if projectionCacheVersion != version {
                projectionCache.removeAll(keepingCapacity: true)
                projectionCacheVersion = version
            }
            let old = projection
            let reusable = old?.snapshotVersion == version && old?.annual.filter == annualFilter
            let next: DeviceProjection?
            if reusable, old?.filter == filter {
                next = old
            } else if reusable, let old, old.filter.matchesIgnoringPagination(filter) {
                next = DeviceProjection(filter: filter, overview: old.overview, local: old.local,
                                        localRevision: old.localRevision, remote: old.remote,
                                        snapshotVersion: old.snapshotVersion, annual: old.annual)
            } else if let cached = projectionCache[filter], cached.snapshotVersion == version, cached.annual.filter == annualFilter {
                next = cached
            } else if !sources.isEmpty {
                let all = snapshots, id = service.deviceID
                let cachedAnnual = reusable ? old?.annual : nil
                next = await Task.detached(priority: .userInitiated) { [annualFilter] in
                    let local = all.filter { $0.key == id }
                    let others = all.filter { $0.key != id }
                    let annual = cachedAnnual ?? Self.buildAnnual(all: all, local: local, others: others,
                                                                  filter: annualFilter, from: from, to: to)
                    return DeviceProjection(filter: filter,
                                            overview: local.isEmpty ? nil : DeviceUsageSnapshot.overview(devices: all, filter: filter),
                                            local: local.isEmpty ? nil : DeviceUsageSnapshot.overview(devices: local, filter: filter),
                                            localRevision: local[id]?.revision,
                                            remote: others.reduce(into: [:]) { rows, item in
                                                rows[item.key] = DeviceUsageSnapshot.overview(devices: [item.key: item.value], filter: filter)
                                            }, snapshotVersion: version, annual: annual)
                }.value
            } else {
                next = nil
            }
            guard dashboardVisible, whileCurrent() else { return }
            guard version == snapshotVersion else { continue }
            if let next {
                if projectionCache.count >= 16 { projectionCache.removeAll(keepingCapacity: true) }
                projectionCache[filter] = next
            }
            selection = filter
            year = (from, to)
            if !reusable, next != nil || projection != nil { annualVersion += 1 }
            if old?.filter != filter { retainedLocalReport = nil }
            projection = next
            commit()
            if old?.filter != next?.filter || old?.localRevision != next?.localRevision {
                localProjectionChanged?()
            }
            return
        }
    }

    nonisolated private static func buildAnnual(all: [String: DeviceUsageSnapshot], local: [String: DeviceUsageSnapshot],
                                                others: [String: DeviceUsageSnapshot], filter: UsageFilter,
                                                from: String, to: String) -> DeviceAnnualProjection {
        func activity(_ devices: [String: DeviceUsageSnapshot]) -> ActivityReport {
            DeviceUsageSnapshot.activity(devices: devices, filter: filter, from: from, to: to)
        }
        let combined = local.isEmpty ? nil : activity(all)
        let remote = others.reduce(into: [String: ActivityReport]()) { results, item in
            results[item.key] = activity([item.key: item.value])
        }
        return DeviceAnnualProjection(filter: filter, localCalendar: local.isEmpty ? nil : UsageActivity(report: activity(local)),
                                      activity: combined, remoteActivity: remote, calendar: combined.map(UsageActivity.init(report:)),
                                      remoteCalendars: remote.mapValues(UsageActivity.init(report:)))
    }

    func markDirty() { localDirty = true }

    func catchUpLocalSnapshot(to revision: Int64) {
        guard let local = snapshots[service.deviceID], local.revision < revision,
              requiredLocalRevision.map({ $0 < revision }) ?? true else { return }
        requiredLocalRevision = revision
        refresh()
    }

    func invalidateLocalSnapshot() {
        generation += 1
        resetRecaps()
        snapshots.removeValue(forKey: service.deviceID)
        localDirty = true
        requiredLocalRevision = nil
        retainedLocalReport = nil
        uploadPending = false
        annualVersion += 1
        projection = nil
        snapshotsChanged()
    }

    func refresh(localChanged: Bool = false) {
        guard availableForLedger else { return }
        if localChanged { localDirty = true }
        guard enabled || service.hasParticipated else { return }
        if busy || managing { pending = true; return }
        busy = true
        let ticket = generation
        Task {
            defer {
                busy = false
                if pending { pending = false; refresh() }
            }
            var localError: Error?
            do { try await refreshLocal(ticket: ticket) }
            catch { localError = error }
            guard ticket == generation else { return }
            if let localError { noteFailure(localError) }
            do {
                let id = service.deviceID
                let others = try await service.snapshots(excludingLocal: true)
                guard generation == ticket else { return }
                let lostGrant = enabled && !service.isEnabled
                enabled = service.isEnabled
                if service.wasRevoked { markRevoked() }
                if lostGrant { resetRecaps() }
                let dates = Dictionary(uniqueKeysWithValues: others.map { ($0.deviceID, $0.updatedAt) })
                let refs = Dictionary(uniqueKeysWithValues: others.map { ($0.deviceID, $0.annualRecaps) })
                let revisions = Dictionary(uniqueKeysWithValues: others.map { ($0.deviceID, $0.revision) })
                let recapChanged = refs != remoteRecaps || revisions != recapRevisions
                if dates != remoteDates {
                    let (decoded, rows, incompatible) = try await Task.detached(priority: .utility) {
                        var values: [String: DeviceUsageSnapshot] = [:]
                        var rows: [DeviceSourceSummary] = []
                        var incompatible = false
                        for item in others {
                            do {
                                let snapshot = try JSONDecoder().decode(DeviceUsageSnapshot.self, from: item.data)
                                guard snapshot.timezone == DeviceUsageSnapshot.reportingTimezone else {
                                    incompatible = true
                                    continue
                                }
                                values[item.deviceID] = snapshot
                                let full = DeviceUsageSnapshot.overview(devices: [item.deviceID: snapshot], filter: .init())
                                rows.append(DeviceSourceSummary(id: item.deviceID, name: item.deviceName,
                                                                updatedAt: item.updatedAt, catalog: DeviceFilterCatalog(full)))
                            } catch DeviceUsageSnapshot.DecodingIssue.unsupportedVersion {
                                incompatible = true
                            }
                        }
                        return (values, rows.sorted { ($0.name, $0.id) < ($1.name, $1.id) }, incompatible)
                    }.value
                    guard ticket == generation else { return }
                    snapshots = decoded.merging(snapshots.filter { $0.key == id }) { _, local in local }
                    sources = rows
                    remoteDates = dates
                    incompatibleDevices = incompatible
                    snapshotsChanged()
                }
                if recapChanged {
                    remoteRecaps = refs
                    recapRevisions = revisions
                    remoteRecapsChanged?()
                }
                lastContact = Date()
                if localError == nil { transferError = nil }
                #if CLOUD_DEVELOPMENT
                if ProcessInfo.processInfo.arguments.contains("--cloud-sync-receipt") {
                    let totals = snapshots.mapValues { $0.buckets.reduce(Int64(0)) { $0 + $1.summary.tokens } }
                    let items = totals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                    FileHandle.standardError.write(Data("TOKENORY_SYNC local=\(id) devices=\(snapshots.count) enabled=\(enabled) \(items)\n".utf8))
                }
                #endif
            } catch {
                guard ticket == generation else { return }
                noteFailure(error)
                #if CLOUD_DEVELOPMENT
                if ProcessInfo.processInfo.arguments.contains("--cloud-sync-receipt") {
                    FileHandle.standardError.write(Data("TOKENORY_SYNC_ERROR \(error.localizedDescription)\n".utf8))
                }
                #endif
            }
        }
    }

    private func refreshLocal(ticket: Int) async throws {
        let id = service.deviceID
        let currentRevision = snapshots[id]?.revision
        let needsLocal = localDirty || currentRevision == nil ||
            requiredLocalRevision.map { $0 > (currentRevision ?? .min) } == true
        let publication = enabled && (needsLocal || uploadPending) ? try await service.beginPublication() : nil
        guard ticket == generation else { return }
        if needsLocal {
            localDirty = false
            defer { if ticket != generation { localDirty = true } }
            do {
                let snapshot = try await loadSnapshot()
                guard ticket == generation else { return }
                snapshots[id] = snapshot
                uploadPending = enabled
                snapshotsChanged()
            } catch {
                localDirty = true
                throw error
            }
        }
        if let publication, uploadPending, let snapshot = snapshots[id] {
            let (data, batch) = try await Task.detached(priority: .utility) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return (try encoder.encode(snapshot), RecapBatch(snapshot))
            }.value
            guard ticket == generation else { return }
            try await service.publish(data, revision: snapshot.revision, publication: publication)
            guard ticket == generation else { return }
            uploadPending = false
            recapPublication = batch.map { (publication, $0) }
        }
        scheduleRecaps(ticket: ticket)
    }

    struct RecapBatch: Sendable {
        let revision: Int64
        let years: [Int]

        // Local buckets sum nonnegative effective usage on the same Beijing dates as
        // annual_recap::years_in. A zero-token record alone does not qualify a year.
        init?(_ snapshot: DeviceUsageSnapshot) {
            guard snapshot.schemaVersion == 1, snapshot.timezone == DeviceUsageSnapshot.reportingTimezone else { return nil }
            revision = snapshot.revision
            var years = Set<Int>()
            for bucket in snapshot.buckets where bucket.summary.tokens > 0 {
                guard let year = Int(bucket.date.prefix(4)) else { return nil }
                if year > 0 { years.insert(year) }
            }
            self.years = years.sorted(by: >)
        }

        func load(using loadRecap: RecapLoader) async throws -> [AnnualRecapDevicePayload] {
            var payloads: [AnnualRecapDevicePayload] = []
            for year in years {
                try Task.checkCancellation()
                let payload = try await loadRecap(year)
                guard payload.revision == revision else { throw DeviceCloudError.staleRevision }
                payloads.append(payload)
            }
            return payloads
        }
    }

    // A busy ledger can change several times per minute. Let the overview publish first,
    // then coalesce annual reads without delaying downloads, retries or pause.
    private func scheduleRecaps(ticket: Int) {
        guard enabled, let loadRecap, let (publication, batch) = recapPublication,
              let revision = snapshots[service.deviceID]?.revision, revision == batch.revision,
              recapTask == nil, ContinuousClock.now >= nextRecapAttempt else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: DeviceUsageSnapshot.reportingTimezone)!
        let year = calendar.component(.year, from: Date())
        guard publishedRecaps?.revision != revision || publishedRecaps?.year != year else { return }
        nextRecapAttempt = .now.advanced(by: .seconds(60))
        recapTask = Task(priority: .utility) { [weak self, service] in
            defer { if self?.generation == ticket { self?.recapTask = nil } }
            do {
                let payloads = try await batch.load(using: loadRecap)
                guard self?.generation == ticket, !Task.isCancelled else { return }
                try await service.replaceAnnualRecaps(payloads, revision: revision, publication: publication, currentYear: year)
                guard self?.generation == ticket, !Task.isCancelled else { return }
                self?.publishedRecaps = (revision, year)
            } catch {
                guard let self, self.generation == ticket, !Task.isCancelled else { return }
                if error as? DeviceCloudError == .staleRevision {
                    self.localDirty = true
                } else {
                    self.noteFailure(error)
                }
            }
        }
    }

    private func resetRecaps() {
        recapTask?.cancel()
        recapTask = nil
        publishedRecaps = nil
        recapPublication = nil
        nextRecapAttempt = .now
        remoteRecapsChanged?()
    }

    private func markRevoked() {
        revoked = true
        uploadPending = false
    }

    private static let logger = Logger(subsystem: "ee.ryek.tokenory", category: "DeviceSync")

    private func failureMessage(_ error: Error) -> String {
        let diagnostic = error as NSError
        Self.logger.error("Sync failed: \(diagnostic.domain, privacy: .public) \(diagnostic.code) \(diagnostic.localizedDescription, privacy: .private)")
        return CloudFailure.message(error)
    }

    private func noteFailure(_ error: Error) {
        if let cloudError = error as? DeviceCloudError {
            switch cloudError {
            case .revoked:
                resetSnapshots(keepingLocal: true)
                markRevoked()
            case .accountChanged, .noAccount, .accountRestricted, .accountUnavailable: resetSnapshots()
            default: break
            }
        }
        enabled = service.isEnabled
        transferError = failureMessage(error)
    }

    func enable() async { await manage { try await self.service.enable(); self.revoked = false } }
    func stop() async {
        await manage {
            self.pausing = true
            await self.service.stop()
            self.pausing = false
        }
    }
    func delete(all: Bool) async {
        await manage(operation: all ? "cloud.deleteAll" : "cloud.deleteDevice") {
            if all { try await self.service.deleteAll() } else { try await self.service.deleteDevice() }
            if all { self.resetSnapshots(keepingLocal: true) }
        }
    }

    func confirmPreviousDeletion(all: Bool) async {
        await manage { try await self.service.confirmPreviousDeletion(all: all) }
    }

    // Use the same verified, revision-matched snapshots as the overview, including
    // on a cold start before its first refresh. Never merge from an old device list.
    private func recapSnapshots() async throws -> [DeviceCloudSnapshot] {
        let items = try await service.snapshots(excludingLocal: true)
        try Task.checkCancellation()
        guard service.isEnabled else { throw DeviceCloudError.stopped }
        return items
    }

    private nonisolated static func decodedSnapshot(_ item: DeviceCloudSnapshot,
                                                    cached: [String: DeviceUsageSnapshot]) -> DeviceUsageSnapshot? {
        let snapshot = cached[item.deviceID].flatMap { $0.revision == item.revision ? $0 : nil }
            ?? (try? JSONDecoder().decode(DeviceUsageSnapshot.self, from: item.data))
        guard let snapshot, snapshot.revision == item.revision,
              snapshot.timezone == DeviceUsageSnapshot.reportingTimezone else { return nil }
        return snapshot
    }

    func remoteRecapYears() async -> Set<Int> {
        guard availableForLedger, enabled, !managing else { return [] }
        let ticket = generation
        guard let items = try? await recapSnapshots() else { return [] }
        let years = await Task.detached(priority: .userInitiated) { [cached = snapshots] in
            var years = Set<Int>()
            for item in items {
                years.formUnion(item.annualRecaps.keys.compactMap(Int.init))
                if let snapshot = Self.decodedSnapshot(item, cached: cached) {
                    years.formUnion(AnnualRecapDevicePayload.availableYears(in: snapshot))
                }
            }
            return years
        }.value
        return ticket == generation && service.isEnabled && !Task.isCancelled ? years : []
    }

    func fetchRemoteAnnualRecaps(year: Int) async -> [AnnualRecapSource] {
        guard availableForLedger, enabled, !managing else { return [] }
        let ticket = generation
        let archives = (try? await service.fetchAnnualRecaps(year: year, excludingLocal: true)) ?? []
        // Recheck membership after downloading archives. A replacement, newer
        // snapshot or withdrawal during the download invalidates the old ref.
        guard !Task.isCancelled, ticket == generation, let items = try? await recapSnapshots() else { return [] }
        let results = await Task.detached(priority: .userInitiated) { [cached = snapshots] in
            let byDevice = Dictionary(uniqueKeysWithValues: archives.map { ($0.deviceID, $0) })
            return items.compactMap { item -> AnnualRecapSource? in
                let payload: AnnualRecapDevicePayload
                if let archive = byDevice[item.deviceID], archive.ref == item.annualRecaps[String(year)],
                   let full = try? JSONDecoder().decode(AnnualRecapDevicePayload.self, from: archive.data),
                   full.schemaVersion == AnnualRecapDevicePayload.currentSchemaVersion, full.year == year,
                   full.timezone == DeviceUsageSnapshot.reportingTimezone,
                   archive.ref.revision != nil || full.revision == item.revision {
                    payload = full
                } else {
                    guard let snapshot = Self.decodedSnapshot(item, cached: cached),
                          let basic = AnnualRecapDevicePayload.fallbackFromSnapshot(snapshot, year: year) else { return nil }
                    payload = basic
                }
                return AnnualRecapSource(id: item.deviceID, name: item.deviceName, payload: payload)
            }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
        }.value
        guard ticket == generation, service.isEnabled, !Task.isCancelled else { return [] }
        remoteRecaps = Dictionary(uniqueKeysWithValues: items.map { ($0.deviceID, $0.annualRecaps) })
        recapRevisions = Dictionary(uniqueKeysWithValues: items.map { ($0.deviceID, $0.revision) })
        return results
    }

    private func updatePendingDeletes() {
        hasUnconfirmedDeviceDeletion = service.hasDeletionToConfirm(all: false)
        hasUnconfirmedAllDeletion = service.hasDeletionToConfirm(all: true)
    }

    private func manage(operation: String? = nil, _ action: () async throws -> Void) async {
        guard availableForLedger, !managing else { return }
        managing = true
        generation += 1
        resetRecaps()
        do { try await action(); managementError = nil; transferError = nil }
        catch {
            let reason = failureMessage(error)
            managementError = operation.map { L($0) + " · " + reason } ?? reason
        }
        enabled = service.isEnabled
        updatePendingDeletes()
        managing = false
        remoteRecapsChanged?()
        if managementError == nil { refresh(localChanged: true) }
    }

    private func resetSnapshots(keepingLocal: Bool = false) {
        snapshots = keepingLocal ? snapshots.filter { $0.key == service.deviceID } : [:]
        remoteDates = [:]
        remoteRecaps = [:]
        recapRevisions = [:]
        resetRecaps()
        sources = []
        incompatibleDevices = false
        uploadPending = false
        requiredLocalRevision = nil
        retainedLocalReport = nil
        snapshotVersion += 1
        annualVersion += 1
        projection = nil
        localDirty = true
    }

    private func snapshotsChanged() {
        snapshotVersion += 1
        updateDashboardProjection()
    }

    private func updateDashboardProjection() {
        guard dashboardVisible, let year else { return }
        guard !sources.isEmpty else {
            if projection != nil { annualVersion += 1 }
            projection = nil
            return
        }
        let filter = selection, version = snapshotVersion
        Task {
            await select(filter, from: year.0, to: year.1, whileCurrent: {
                self.snapshotVersion == version && self.selection == filter && self.year?.0 == year.0 && self.year?.1 == year.1
            })
        }
    }
}
