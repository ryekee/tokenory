// [INPUT]: 接收引擎报告、目录和设置协议。主进程按需创建独立订阅状态。
// [OUTPUT]: 标记自动采集新增量供仪表发声。日期支持按原跨度回到今天，账本占用时等待释放并自动恢复，启动超时则结束尚未就绪的 worker。菜单与时速表按需共享对话活动流。当日实时刷新只读取用量和工具分组。复用后台设备快照投影，按设备读取洞察、活动日历与历史趋势，区分所选维度的全年读取、空态与重试；后台整理回合与价格目录，按设置分区取数。
// [POS]: 独立统计页在确认展示后查询，不读取主进程的实时数据。筛选仅保留三个分组，共享加载任务。仅保留可直接重开的总览所需的小型日历。原生界面与 worker 的状态边界。启动时预取首屏。隐藏时更新实时读数、同步与状态，仅保留当前筛选的一份报告。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation
import Observation

enum UsageDateRange: String, CaseIterable {
    case today, week, month, all, custom
    var title: String { L("range." + rawValue) }

    fileprivate var dayCount: Int? {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        case .all, .custom: nil
        }
    }
}

@MainActor @Observable
final class UsageStore {
    enum DateStep { case earlier, later, latest }
    enum ErrorAction { case refresh, reconnect, reinstall, acknowledge }

    enum ManagementSection { case prices, collection, data }
    private enum Recovery: Equatable {
        case scan, status, statistics, activity, todayUsage, management(ManagementSection)
    }

    private struct Failure {
        let id = UUID()
        let message: String
        let recovery: Recovery?
        let action: ErrorAction?
    }

    static let shared = UsageStore()
    let engine: EngineClient
    let conversations: ConversationStore
    @ObservationIgnored lazy var subscriptions = SubscriptionStore(directory: dataDirectory)
    let cloud: DeviceSyncStore
    var combinedOverview: UsageReport? { cloud.overview(for: reportFilter) }
    var cloudLocalOverview: UsageReport? { cloud.local(for: reportFilter) }
    var cloudLocalActivityCalendar: UsageActivity? { cloud.localCalendar }
    var remoteOverviewReports: [String: UsageReport] { cloud.remote(for: reportFilter) }
    var combinedActivity: ActivityReport? { cloud.activity }
    var remoteActivityReports: [String: ActivityReport] { cloud.remoteActivity }
    var combinedActivityCalendar: UsageActivity? { cloud.calendar }
    var remoteActivityCalendars: [String: UsageActivity] { cloud.remoteCalendars }
    var localDeviceName: String { cloud.localName }
    func deviceName(_ id: String) -> String { cloud.name(id) }
    let dataDirectory: URL
    var today: LiveUsage?
    @ObservationIgnored private(set) var collectedRevision: Int64?
    @ObservationIgnored private var awaitingInitialScan = true
    private(set) var todayUsageError: String?
    var todaySpeed: Double?
    var todaySpeedError: String?
    private var todayGeneration = 0
    private(set) var todayDay: String?
    var report: UsageReport?
    var reportFilter: UsageFilter?
    private(set) var reportIsProvisional = false
    var reportLoadError: String? {
        if let reportFailure, reportFailure.selection == reportSelection { return reportFailure.message }
        return connected || loading ? nil : error
    }
    var activity: ActivityReport?
    var activityCalendar: UsageActivity?
    @ObservationIgnored private var historyCache: [HistorySelection: UsageHistory] = [:]
    @ObservationIgnored private var reportCache: [UsageFilter: UsageReport] = [:]
    @ObservationIgnored private var reportCacheRevision: Int64?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var requestedProjectionCatchUp: ProjectionCatchUp?
    private struct ProjectionCatchUp: Equatable {
        let filter: UsageFilter
        let revision: Int64
    }
    func overviewActivity(for scope: OverviewDeviceScope) -> ActivityReport? {
        switch scope {
        case .all: combinedActivity ?? activity
        case .local: activity
        case .remote(let id): remoteActivityReports[id]
        }
    }

    func overviewCalendar(for scope: OverviewDeviceScope) -> UsageActivity? {
        switch scope {
        case .all: combinedActivityCalendar ?? activityCalendar
        case .local: activityCalendar
        case .remote(let id): remoteActivityCalendars[id]
        }
    }

    enum AnnualInsightAvailability: Equatable {
        case loading, empty, available, failed(String)
    }

    func annualInsightAvailability(for scope: OverviewDeviceScope, filter selection: UsageFilter) -> AnnualInsightAvailability {
        func availability(_ calendar: UsageActivity?) -> AnnualInsightAvailability {
            calendar?.weekdayTokens.contains { $0 > 0 } == true ? .available : .empty
        }
        switch scope {
        case .remote(let id):
            return availability(remoteActivityCalendars[id])
        case .all where cloud.overview(for: selection) != nil:
            return availability(combinedActivityCalendar)
        default:
            // A report for the previous tool/model cannot confirm that this selection is empty.
            func matches(_ annual: UsageFilter) -> Bool {
                guard let from = annual.from, let to = annual.to else { return false }
                return annual == annualFilter(for: selection, from: from, to: to)
            }
            if let activityFilter, matches(activityFilter) { return availability(activityCalendar) }
            if let activityFailure, matches(activityFailure.filter) { return .failed(activityFailure.message) }
            return .loading
        }
    }

    func retryAnnualActivity() async {
        guard requestedActivityFilter == nil else { return }
        await refreshActivity(for: filter, now: .now, force: true)
    }

    func insights(for report: UsageReport, filter: UsageFilter, calendar: Calendar,
                  snapshotScope: OverviewDeviceScope?) async throws -> DesktopUsageInsights {
        let context: InsightContext
        if let snapshotScope {
            let devices = cloud.insightSnapshots(for: snapshotScope)
            context = await Task.detached(priority: .utility) {
                DeviceUsageSnapshot.insightContext(devices: devices, filter: filter)
            }.value
        } else {
            context = try await engine.request("insightContext", payload: .encode(filter), as: InsightContext.self)
        }
        try Task.checkCancellation()
        guard context.revision == report.revision else {
            if snapshotScope == nil, requestedReportFilter == nil, filter == reportSelection {
                await refreshReport(filter, now: .now, force: true)
            }
            throw EngineError(code: "revision", message: L("insight.revision_changed"))
        }
        return await Task.detached(priority: .utility) {
            DesktopUsageInsights(report: report, filter: filter, calendar: calendar,
                                 history: context.history, hourlyTokens: context.hourlyTokens)
        }.value
    }

    private struct HistorySelection: Hashable {
        let revision: Int64
        let scope: OverviewDeviceScope
        let projectionVersion: Int
        let metric: UsageMetric
        let average: Bool
        let client: String?
    }

    func history(metric: UsageMetric, average: Bool, client: String?, scope: OverviewDeviceScope = .local) -> UsageHistory? {
        guard let activity = overviewActivity(for: scope) else { return nil }
        let version = cloud.annualVersion
        let key = HistorySelection(revision: activity.revision, scope: scope, projectionVersion: scope == .local ? 0 : version,
                                   metric: metric, average: average, client: client)
        if let cached = historyCache[key] { return cached }
        let data = UsageHistory(report: activity, metric: metric, average: average, client: client,
                                calendarDays: overviewCalendar(for: scope)?.days)
        historyCache = historyCache.filter { entry in
            (entry.key.scope == .local || entry.key.projectionVersion == version)
                && (entry.key.scope != scope || entry.key.revision == activity.revision)
        }
        historyCache[key] = data
        return data
    }
    private(set) var catalog: DeviceFilterCatalog?
    @ObservationIgnored private var catalogTask: Task<Void, Never>?
    @ObservationIgnored private var isDashboardChild = false

    // A conversation list can reopen without requesting a dashboard report.
    // Readers of its filter popover share any pending catalog read with refresh().
    func ensureCatalog() async {
        guard dashboardIsVisible, catalog == nil else { return }
        if let catalogTask { return await catalogTask.value }
        let task = Task { [weak self, engine] in
            let result = try? await engine.request("overview", as: DeviceFilterCatalog.self)
            guard let self, !Task.isCancelled else { return }
            self.catalog = result
            self.catalogTask = nil
        }
        catalogTask = task
        await task.value
    }

    private func cancelCatalogRead() {
        catalogTask?.cancel()
        catalogTask = nil
    }

    var turnAnalytics: TurnPresentation?
    var turnsQuery: TurnQuery?
    var turnModel: String?
    var turnClient: String?
    var turnsLoading = false
    var turnsError: String?
    // Keep one current selection across a long hide. Do not retain a second
    // copy of an unbounded range or its entire subagent drill-down.
    @ObservationIgnored private var initialReport: (UsageFilter, UsageReport)?
    private(set) var dashboardNeedsRefresh = false
    @ObservationIgnored private var refreshingDashboard = false
    var dashboardIsVisible = true {
        didSet {
            guard oldValue != dashboardIsVisible else { return }
            cloud.setDashboardVisible(dashboardIsVisible)
            if dashboardIsVisible {
                if report == nil, let (selection, cached) = initialReport,
                   selection == reportSelection, cached.revision == today?.revision,
                   cached.revision == status?.revision {
                    publishReport(cached, for: selection)
                }
                initialReport = nil
                if isDashboardChild {
                    Task { [weak self] in await self?.refreshChildStatus() }
                }
                return
            }
            cancelCatalogRead()
            pauseAgentTurns()
            conversations.pause()
            prefetchTask?.cancel()
            prefetchTask = nil
            if refreshingDashboard || requestedReportFilter != nil || requestedActivityFilter != nil {
                dashboardNeedsRefresh = true
            }
            // Replies may already be in the pipe. Do not let them repopulate a dormant window.
            refreshGeneration += 1
            refreshingDashboard = false
            reportGeneration += 1
            requestedReportFilter = nil
            loading = false
            activityGeneration += 1
            requestedActivityFilter = nil
        }
    }

    private func rememberFirstPage(_ value: UsageReport, for selection: UsageFilter) {
        guard value.daily.count <= 31, value.details.count <= 50, selection.conversation == nil,
              [value.codexSubagents, value.claudeSubagents, value.sharedClaudeSubagents,
               value.antigravitySubagents, value.sharedAntigravitySubagents].allSatisfy({
                  ($0?.conversations.count ?? 0) <= 100
              }) else { return }
        initialReport = (selection, value)
    }

    // Warm just the default selection after the live display is ready. This
    // keeps first-open latency independent of a cold SQLite daily rollup.
    private func prepareFirstPage() async {
        guard connected, !dashboardIsVisible, report == nil else { return }
        let selection = reportSelection
        let generation = refreshGeneration
        if let selected = try? await engine.request("overview", payload: .encode(selection), as: UsageReport.self),
           generation == refreshGeneration, !dashboardIsVisible {
            rememberFirstPage(selected, for: selection)
        }
    }

    func releaseHiddenDashboard(keepingCalendar: Bool = false) {
        guard !dashboardIsVisible else { return }
        if let report, let reportFilter, !reportIsProvisional { rememberFirstPage(report, for: reportFilter) }
        dashboardNeedsRefresh = true
        reportCache = [:]
        reportCacheRevision = nil
        requestedProjectionCatchUp = nil
        historyCache = [:]
        report = nil
        reportFilter = nil
        reportIsProvisional = false
        if !keepingCalendar {
            activity = nil
            activityFilter = nil
            activityCalendar = nil
        }
        catalog = nil
        turnReportNeedsRefresh = true
        turnAnalytics = nil
        turnsQuery = nil
        conversations.releasePage()
        cloud.releaseDashboardProjections()
    }
    private var requestedTurnQuery: TurnQuery?
    private var turnReportNeedsRefresh = false
    private var turnsGeneration = 0
    var filter = UsageFilter()
    var recordsAreActive = false
    private(set) var recordConversation: UsageConversation?
    var reportSelection: UsageFilter {
        var selection = filter
        selection.conversation = recordsAreActive ? recordConversation?.id : nil
        return selection
    }
    var dateRange: UsageDateRange = .week
    var status: EngineStatus?
    var scanning = false
    private(set) var scanRequested = false
    var scanInProgress: Bool { scanning || scanRequested }
    var connected = false
    var loading = false
    private var failure: Failure?
    var error: String? { errorAction == nil ? nil : failure?.message }
    var errorAction: ErrorAction? { failure?.action }
    var needsConnection: Bool { errorAction == .reconnect || errorAction == .reinstall }
    var sources: JSONValue = .null
    private(set) var sourcesError: String?
    private var sourcesGeneration = 0
    private(set) var priceCatalog: PriceCatalogPresentation?
    @ObservationIgnored private var priceGeneration = 0
    @ObservationIgnored private var readingPrices = false
    @ObservationIgnored private var settingsGeneration = 0
    var settings: EngineSettings?
    var clients: [ClientInfo] = []
    private var eventTask: Task<Void, Never>?
    private var dayTask: Task<Void, Never>?
    private(set) var systemTimeZone = TimeZone.current
    private(set) var todayTimeZone: String?
    private var refreshGeneration = 0
    private var reportGeneration = 0
    private var requestedReportFilter: UsageFilter?
    private var reportFailure: (selection: UsageFilter, message: String)?
    private var activityFilter: UsageFilter?
    private var activityFailure: (filter: UsageFilter, message: String)?
    private var requestedActivityFilter: UsageFilter?
    private var activityGeneration = 0

    init(engine: EngineClient? = nil, directory: URL? = nil, cloud: DeviceSyncStore? = nil,
         conversations: ConversationStore? = nil) {
        let primaryLedger = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Tokenory")
        let directory = directory ?? ProcessInfo.processInfo.environment["TOKENORY_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? primaryLedger
        dataDirectory = directory
        self.engine = engine ?? EngineClient(helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/tokenory"), directory: directory)
        self.conversations = conversations ?? ConversationStore { [engine = self.engine] query in
            try await engine.request("conversationReport", payload: .encode(query), as: ConversationReport.self)
        }
        self.cloud = cloud ?? DeviceSyncStore(engine: self.engine, usesDefaultLedger: !DashboardConnection.isChild && directory.standardizedFileURL.path == primaryLedger.standardizedFileURL.path)
        self.cloud.localProjectionChanged = { [weak self] in self?.alignReportWithLocalProjection() }
        updateDateRange()
    }
    static func day(_ date: Date) -> String { Localization.dayKey(date) }
    @ObservationIgnored private var startup: Task<Void, Never>?
    private(set) var writerBlocked = false
    private(set) var olderApp: LaunchCoordinator.Peer?

    func cancelStartup() {
        startup?.cancel()
        startup = nil
    }

    func retryWriter() {
        olderApp?.requestQuit()
        start()
    }

    var dashboardPage: DashboardPage? {
        guard let (selection, value) = initialReport, value.revision == today?.revision,
              value.revision == status?.revision else { return nil }
        return DashboardPage(filter: selection, report: value)
    }

    func startDashboard(page: DashboardPage?) {
        guard eventTask == nil else { return }
        isDashboardChild = true
        dashboardIsVisible = false
        dashboardNeedsRefresh = true
        connected = true
        if let page, page.filter == reportSelection {
            publishReport(page.report, for: page.filter)
        }
        eventTask = Task { [weak self, engine] in
            for await event in engine.events { guard let self else { return }; await consume(event) }
        }
        scheduleDayRefresh()
    }

    private func refreshChildStatus() async {
        guard dashboardIsVisible else { return }
        do {
            let current = try await engine.request("status", as: EngineStatus.self)
            guard dashboardIsVisible else { return }
            status = current
            scanning = current.scanning
        } catch { if dashboardIsVisible { fail(error, recovery: .status) } }
    }

    func start() {
        cancelStartup()
        if eventTask == nil {
            eventTask = Task { [weak self, engine] in
                for await event in engine.events { guard let self else { return }; await consume(event) }
            }
            scheduleDayRefresh()
        }
        startup = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            do {
                try await engine.start()
                // A successful spawn does not imply that the worker acquired the ledger.
                try await Task.sleep(for: engine.requestTimeout)
                guard let self, !self.connected, !Task.isCancelled, await engine.stopIfUnready(), !Task.isCancelled else { return }
                self.clearWriterConflict()
                self.recordFailure(L("error.timeout"), action: .reconnect)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.connected = false
                self.clearWriterConflict()
                let missing = (error as? EngineError)?.code == "missingHelper"
                self.recordFailure(UserFacingError.message(error), action: missing ? .reinstall : .reconnect)
            }
        }
    }

    private func clearWriterConflict() {
        writerBlocked = false
        olderApp = nil
    }

    private func waitForWriter() {
        cancelStartup()
        startup = Task { [weak self, engine] in
            // Allow a normal upgrade to finish without flashing an alert. Back off for long waits.
            let deadline = ContinuousClock.now + .seconds(2)
            while !Task.isCancelled {
                let delayed = ContinuousClock.now >= deadline
                do { try await Task.sleep(for: delayed ? .seconds(2) : .milliseconds(200)) }
                catch { return }
                let busy = await engine.writerIsBusy()
                guard let self, !Task.isCancelled else { return }
                if !busy {
                    self.start()
                    return
                }
                if (!self.writerBlocked || self.olderApp?.isTerminated == true), ContinuousClock.now >= deadline {
                    let older = await LaunchCoordinator.runningOlderApp(in: self.dataDirectory)
                    guard !Task.isCancelled else { return }
                    self.writerBlocked = true
                    self.olderApp = older
                    let message = self.olderApp.map { LF("ledger.older.detail", $0.version) } ?? L("ledger.busy.detail")
                    self.recordFailure(message, action: .reconnect)
                }
            }
        }
    }

    private func scheduleDayRefresh() {
        dayTask?.cancel()
        let midnight = LocalUsageDay(now: .now).end
        dayTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, midnight.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.systemClockChanged()
        }
    }

    func systemClockChanged() {
        let zone = TimeZone.current
        let changedZone = zone != systemTimeZone
        if changedZone { systemTimeZone = zone }
        scheduleDayRefresh()
        guard connected else { return }
        Task {
            if changedZone {
                await refresh()
                await refreshVisibleAgentTurns()
            } else {
                await refreshToday()
            }
        }
    }

    func retryReport() async {
        if writerBlocked { retryWriter(); return }
        guard connected else {
            reportFailure = nil
            dismissError()
            start()
            return
        }
        await refreshSelection(reportSelection, forceReport: true)
    }

    func selectConversation(_ conversation: UsageConversation?) {
        if recordConversation?.id != conversation?.id { filter.offset = 0 }
        recordConversation = conversation
    }

    func clearRecordFilters() {
        recordConversation = nil
        var selection = filter
        selection.client = nil
        selection.provider = nil
        selection.model = nil
        selection.source = nil
        selection.offset = 0
        filter = selection
    }

    func findConversations(_ lookup: ConversationLookup) async throws -> [UsageConversation] {
        try await engine.request("conversations", payload: .encode(lookup), as: [UsageConversation].self)
    }

    func selectDateRange(_ range: UsageDateRange, now: Date = .now) {
        dateRange = range
        updateDateRange(now: now, resetOffset: true)
    }

    func selectCustomDateRange(_ range: ClosedRange<Date>) {
        dateRange = .custom
        var selection = filter
        selection.from = Self.day(range.lowerBound)
        selection.to = Self.day(range.upperBound)
        selection.offset = 0
        filter = selection
    }

    func steppedDateRange(_ step: DateStep, now: Date = .now) -> ClosedRange<Date>? {
        guard let from = filter.from.flatMap(Localization.date),
              let to = filter.to.flatMap(Localization.date), from <= to else { return nil }
        let calendar = Localization.reportingCalendar
        guard let distance = calendar.dateComponents([.day], from: from, to: to).day else { return nil }
        let length = distance + 1
        let days: Int
        switch step {
        case .earlier: days = -length
        case .later, .latest:
            let today = calendar.startOfDay(for: now)
            guard let available = calendar.dateComponents([.day], from: to, to: today).day,
                  available > 0 else { return nil }
            days = step == .latest ? available : min(length, available)
        }
        guard let start = calendar.date(byAdding: .day, value: days, to: from),
              let end = calendar.date(byAdding: .day, value: days, to: to) else { return nil }
        return start...end
    }

    func stepDateRange(_ step: DateStep, now: Date = .now) {
        guard let range = steppedDateRange(step, now: now) else { return }
        let calendar = Localization.reportingCalendar
        let dayCount = calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day.map { $0 + 1 }
        if calendar.isDate(range.upperBound, inSameDayAs: now),
           let dayCount,
           let preset = UsageDateRange.allCases.first(where: { $0.dayCount == dayCount }) {
            selectDateRange(preset, now: now)
        } else {
            selectCustomDateRange(range)
        }
    }

    func updateDateRange(now: Date = Date(), resetOffset: Bool = false) {
        guard dateRange != .custom else { return }
        let calendar = Localization.reportingCalendar
        let today = calendar.startOfDay(for: now)
        var selection = filter
        selection.to = dateRange == .all ? nil : Self.day(now)
        selection.from = dateRange.dayCount
            .flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
            .map(Self.day)
        if resetOffset || selection != filter { selection.offset = 0 }
        if selection != filter { filter = selection }
    }
    func refresh(now: Date = Date()) async {
        let previous = failure
        updateDateRange(now: now)
        refreshGeneration += 1
        let generation = refreshGeneration
        let localDay = LocalUsageDay(now: now)
        let quickGeneration = beginTodayRefresh(window: localDay)
        let visible = dashboardIsVisible
        dashboardNeedsRefresh = !visible
        refreshingDashboard = visible
        defer { if generation == refreshGeneration { refreshingDashboard = false } }
        catalog = nil
        if isDashboardChild {
            guard visible else { return }
            await refreshReport(reportSelection, now: now, force: true)
            guard generation == refreshGeneration else { return }
            await refreshActivity(for: filter, now: now, force: true)
            return
        }
        async let quick: Void = loadToday(window: localDay, generation: quickGeneration)
        guard visible else {
            do {
                let newStatus = try await engine.request("status", as: EngineStatus.self)
                if generation == refreshGeneration {
                    status = newStatus; scanning = newStatus.scanning; connected = true
                    resolveFailure(previous, for: .status)
                }
            } catch { if generation == refreshGeneration { fail(error, recovery: .status) } }
            _ = await quick
            return
        }
        await refreshReport(reportSelection, now: now, force: true)
        guard generation == refreshGeneration else { return }
        async let history: Void = refreshActivity(for: filter, now: now, force: true)
        do {
            async let catalogRead: Void = ensureCatalog()
            let newStatus = try await engine.request("status", as: EngineStatus.self)
            await catalogRead
            if generation == refreshGeneration {
                status = newStatus; scanning = newStatus.scanning; connected = true
                resolveFailure(previous, for: .statistics, .status)
            }
        } catch { if generation == refreshGeneration { fail(error, recovery: .statistics) } }
        _ = await (history, quick)
        if generation == refreshGeneration {
            prefetchPresetRanges(now: now)
        }
    }
    private func cacheReport(_ selected: UsageReport, for selection: UsageFilter) {
        if reportCacheRevision != selected.revision {
            reportCache.removeAll(keepingCapacity: true)
            reportCacheRevision = selected.revision
        }
        if reportCache.count >= 24 { reportCache.removeAll(keepingCapacity: true) }
        reportCache[selection] = selected
    }
    private func prefetchPresetRanges(now: Date) {
        prefetchTask?.cancel()
        guard dashboardIsVisible, connected, let expectedRevision = reportCacheRevision else { return }
        let calendar = Localization.reportingCalendar
        let today = calendar.startOfDay(for: now)
        let base = filter
        let presets: [UsageDateRange] = [.today, .week, .month, .all]
        let candidates: [UsageFilter] = presets.compactMap { preset in
            var selection = base
            selection.conversation = nil
            selection.offset = 0
            selection.to = preset == .all ? nil : Self.day(now)
            selection.from = preset.dayCount
                .flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
                .map(Self.day)
            return reportCache[selection] == nil ? selection : nil
        }
        guard !candidates.isEmpty else { return }
        prefetchTask = Task(priority: .utility) { [weak self] in
            for candidate in candidates {
                guard !Task.isCancelled, let self, self.connected, self.reportCacheRevision == expectedRevision else { return }
                if self.reportCache[candidate] != nil { continue }
                guard let prefetched = try? await self.engine.request("overview", payload: .encode(candidate), as: UsageReport.self) else {
                    continue
                }
                guard !Task.isCancelled, self.reportCacheRevision == expectedRevision, prefetched.revision == expectedRevision else { return }
                self.cacheReport(prefetched, for: candidate)
            }
        }
    }
    func refreshSelection(_ selection: UsageFilter, now: Date = Date(), forceReport: Bool = false,
                          allowsProvisional: Bool = true) async {
        guard dashboardIsVisible, selection == reportSelection else { return }
        if dashboardNeedsRefresh {
            await refresh(now: now)
            return
        }
        await refreshReport(selection, now: now, force: forceReport, allowsProvisional: allowsProvisional)
        guard selection == reportSelection, reportFilter == selection else { return }
        await refreshActivity(for: selection, now: now, force: false)
    }
    private func refreshReport(_ selection: UsageFilter, now: Date, force: Bool,
                               allowsProvisional: Bool = false) async {
        guard dashboardIsVisible else { return }
        if !force, reportFilter == selection, !reportIsProvisional {
            if let pending = requestedReportFilter, pending != selection {
                reportGeneration += 1
                requestedReportFilter = nil
                loading = false
            }
            return
        }
        guard force || requestedReportFilter != selection else { return }
        reportGeneration += 1
        let generation = reportGeneration
        requestedReportFilter = selection
        reportFailure = nil
        defer {
            if generation == reportGeneration {
                requestedReportFilter = nil
                loading = false
                alignReportWithLocalProjection()
            }
        }
        let isCurrent = { self.reportGeneration == generation && self.reportSelection == selection }
        let year = Self.reportingYear(ending: now)
        if !force, let cached = reportCache[selection] {
            if selection.conversation != nil {
                publishReport(cached, for: selection)
                return
            }
            await cloud.select(selection, from: year.from, to: year.to, whileCurrent: isCurrent) {
                self.publishReport(cached, for: selection)
            }
            return
        }
        loading = true
        if !force, allowsProvisional, !recordsAreActive, reportFilter != selection,
           selection.conversation == nil, selection.source == nil, cloud.hasLocalSnapshot {
            await cloud.select(selection, from: year.from, to: year.to, whileCurrent: isCurrent) {
                // Snapshot days use the shared device time zone and have no record rows.
                guard self.cloud.overview(for: selection) != nil, let local = self.cloud.local(for: selection) else { return }
                self.publishReport(local, for: selection, provisional: true)
                self.loading = false
            }
        }
        guard isCurrent() else { return }
        do {
            if !force, recordsAreActive, !reportIsProvisional,
               var previous = report, let previousFilter = reportFilter,
               previousFilter.matchesIgnoringPagination(selection) {
                let page = try? await engine.request("detailPage", payload: .encode(selection), as: UsageDetailPage.self)
                guard isCurrent() else { return }
                if let page, page.revision == previous.revision {
                    previous.details = page.details
                    cacheReport(previous, for: selection)
                    if selection.conversation != nil {
                        publishReport(previous, for: selection)
                    } else {
                        await cloud.select(selection, from: year.from, to: year.to, whileCurrent: isCurrent) {
                            self.publishReport(previous, for: selection)
                        }
                    }
                    return
                }
            }
            let selected = try await engine.request("overview", payload: .encode(selection), as: UsageReport.self)
            guard isCurrent() else { return }
            cacheReport(selected, for: selection)
            if selection.conversation != nil || (reportIsProvisional && reportFilter == selection) {
                publishReport(selected, for: selection)
            } else {
                await cloud.select(selection, from: year.from, to: year.to, whileCurrent: isCurrent) {
                    self.publishReport(selected, for: selection)
                }
            }
        } catch {
            if isCurrent() {
                reportFailure = (selection, UserFacingError.message(error))
            }
        }
    }
    private func publishReport(_ selected: UsageReport, for selection: UsageFilter, provisional: Bool = false) {
        if let report, reportFilter == selection, !reportIsProvisional {
            cloud.retainMatchingLocalReport(report, for: selection)
        }
        report = selected
        reportFilter = selection
        reportIsProvisional = provisional
        if !provisional { cloud.retainMatchingLocalReport(selected, for: selection) }
    }
    private func alignReportWithLocalProjection() {
        guard dashboardIsVisible, connected, !recordsAreActive, requestedReportFilter == nil,
              let report, !reportIsProvisional, let filter = reportFilter, filter == reportSelection,
              let revision = cloud.localRevision(for: filter), report.revision != revision else { return }
        if report.revision > revision {
            cloud.catchUpLocalSnapshot(to: report.revision)
            return
        }
        let local = cloud.local(for: filter)
        guard local?.codexSubagents?.hasActivity == true
                || local?.antigravitySubagents?.hasActivity == true
                || local?.claudeSubagents?.hasActivity == true else { return }
        let catchUp = ProjectionCatchUp(filter: filter, revision: revision)
        Task { [weak self] in
            guard let self, self.requestedProjectionCatchUp != catchUp, self.requestedReportFilter == nil,
                  !self.recordsAreActive, self.reportSelection == filter, self.reportFilter == filter,
                  self.cloud.localRevision(for: filter) == revision,
                  let currentReport = self.report, currentReport.revision < revision else { return }
            self.requestedProjectionCatchUp = catchUp
            await self.refreshReport(filter, now: Date(), force: true)
        }
    }
    static func reportingYear(ending now: Date) -> (from: String, to: String) {
        let calendar = Localization.reportingCalendar
        let start = calendar.date(byAdding: .year, value: -1, to: calendar.startOfDay(for: now))!
        return (day(calendar.date(byAdding: .day, value: 1, to: start)!), day(now))
    }
    private func refreshActivity(for selection: UsageFilter, now: Date, force: Bool) async {
        guard dashboardIsVisible else { return }
        let (from, to) = Self.reportingYear(ending: now)
        let annual = annualFilter(for: selection, from: from, to: to)
        guard force || (requestedActivityFilter != annual && activityFilter != annual) else { return }
        activityGeneration += 1
        let generation = activityGeneration
        let previous = failure
        requestedActivityFilter = annual
        activityFailure = nil
        defer { if generation == activityGeneration { requestedActivityFilter = nil } }
        do {
            let newActivity = try await engine.request("activity", payload: .encode(annual), as: ActivityReport.self)
            guard generation == activityGeneration, annual == annualFilter(for: filter, from: from, to: to) else { return }
            let calendar = await Self.makeActivityCalendar(newActivity)
            guard generation == activityGeneration, annual == annualFilter(for: filter, from: from, to: to) else { return }
            activityFilter = annual
            activityCalendar = calendar
            historyCache.removeAll(keepingCapacity: true)
            activity = newActivity
            resolveFailure(previous, for: .activity)
        } catch {
            if generation == activityGeneration, annual == annualFilter(for: filter, from: from, to: to) {
                activityFailure = (annual, UserFacingError.message(error))
                fail(error, recovery: .activity)
            }
        }
    }
    @concurrent private static func makeActivityCalendar(_ report: ActivityReport) async -> UsageActivity {
        UsageActivity(report: report)
    }

    @concurrent private static func makeTurnPresentation(_ report: TurnReport, query: TurnQuery? = nil) async -> TurnPresentation {
        TurnPresentation(report: report, query: query)
    }

    private func annualFilter(for selection: UsageFilter, from: String, to: String) -> UsageFilter {
        UsageFilter(from: from, to: to, client: selection.client, provider: selection.provider, model: selection.model,
                    source: selection.source, timestampFromMs: selection.timestampFromMs, timestampToMs: selection.timestampToMs)
    }
    func refreshToday(now: Date = Date(), collectionRevision: Int64? = nil) async {
        let prior = filter
        updateDateRange(now: now)
        if prior != filter { await refresh(now: now); return }
        let window = LocalUsageDay(now: now)
        let generation = beginTodayRefresh(window: window)
        guard !isDashboardChild else { return }
        await loadToday(window: window, generation: generation, collectionRevision: collectionRevision)
    }
    private func beginTodayRefresh(window: LocalUsageDay) -> Int {
        todayGeneration += 1
        if todayDay != window.day || todayTimeZone != window.timeZone {
            today = nil; todaySpeed = nil; todaySpeedError = nil; todayUsageError = nil
            todayDay = window.day; todayTimeZone = window.timeZone
        }
        return todayGeneration
    }
    private func loadToday(window: LocalUsageDay, generation: Int, collectionRevision: Int64? = nil) async {
        let previous = failure
        async let usage = engine.request("liveUsage", payload: .encode(UsageFilter(from: window.day, to: window.day, timestampFromMs: window.startMs, timestampToMs: window.endMs)), as: LiveUsage.self)
        async let speed = engine.request("turnSpeed", payload: .encode(SpeedWindow(timestampFromMs: window.startMs, timestampToMs: window.endMs)), as: DailySpeed.self)
        do {
            let data = try await usage
            if generation == todayGeneration {
                // A later import or correction may have overtaken this collection event.
                collectedRevision = todayUsageError == nil && collectionRevision == data.revision ? data.revision : nil
                today = data; todayUsageError = nil
                resolveFailure(previous, for: .todayUsage)
            }
        } catch {
            if generation == todayGeneration {
                todayUsageError = UserFacingError.message(error)
                fail(error, recovery: .todayUsage)
            }
        }
        do {
            let data = try await speed
            guard generation == todayGeneration else { return }
            todaySpeed = data.averageSpeed; todaySpeedError = nil
        } catch {
            guard generation == todayGeneration else { return }
            todaySpeed = nil; todaySpeedError = UserFacingError.message(error)
        }
    }
    func restore(from file: URL) async throws {
        guard !writerBlocked else { throw EngineError(code: "writerBusy", message: L("ledger.busy.detail")) }
        do { try await engine.restore(from: file) }
        catch { start(); throw error }
        invalidateLedgerReports()
        // Restore has committed. A launch failure must never prompt a second restore.
        do { try await engine.start() }
        catch {
            let missing = (error as? EngineError)?.code == "missingHelper"
            recordFailure(UserFacingError.message(error), action: missing ? .reinstall : .reconnect)
            return
        }
        connected = true
        dismissError()
        cloud.refresh(localChanged: true)
        await refresh()
        await loadManagement(.data)
        await refreshVisibleAgentTurns()
    }
    private func invalidateLedgerReports() {
        conversations.reset()
        prefetchTask?.cancel()
        prefetchTask = nil
        initialReport = nil
        reportCache.removeAll(keepingCapacity: true)
        reportCacheRevision = nil
        requestedProjectionCatchUp = nil
        historyCache.removeAll(keepingCapacity: true)
        connected = false
        loading = false
        refreshGeneration += 1
        reportGeneration += 1
        requestedReportFilter = nil
        reportFailure = nil
        report = nil
        reportFilter = nil
        reportIsProvisional = false
        activityGeneration += 1
        requestedActivityFilter = nil
        activity = nil
        activityFilter = nil
        activityFailure = nil
        activityCalendar = nil
        cancelCatalogRead()
        catalog = nil
        priceGeneration += 1
        priceCatalog = nil
        readingPrices = false
        settingsGeneration += 1
        settings = nil
        sourcesGeneration += 1
        sources = .null
        clients = []
        sourcesError = nil
        todayGeneration += 1
        today = nil
        todaySpeed = nil
        todayUsageError = nil
        todaySpeedError = nil
        turnReportNeedsRefresh = true
        turnsGeneration += 1
        turnAnalytics = nil
        turnsQuery = nil
        turnsLoading = false
        turnsError = nil
        cloud.invalidateLocalSnapshot()
    }
    func loadSources() async {
        // SourcesView presents this failure inline and offers its own retry.
        try? await readSources()
    }
    private func readSources() async throws {
        sourcesGeneration += 1
        let generation = sourcesGeneration
        do {
            let response = try await engine.request("sources")
            let decodedClients = try response["clients"].decode([ClientInfo].self)
            guard generation == sourcesGeneration else { return }
            sources = response; clients = decodedClients
            sourcesError = nil
        } catch {
            guard generation == sourcesGeneration else { return }
            sourcesError = UserFacingError.message(error)
            throw error
        }
    }
    func pauseAgentTurns() {
        requestedTurnQuery = nil
        if turnsLoading {
            turnsGeneration += 1
            turnsLoading = false
            turnReportNeedsRefresh = true
        }
    }

    private func refreshVisibleAgentTurns() async {
        turnReportNeedsRefresh = true
        if dashboardIsVisible, let query = requestedTurnQuery { await loadAgentTurns(query, force: true) }
    }

    func loadAgentTurns(_ query: TurnQuery, force: Bool = false) async {
        guard dashboardIsVisible, !Task.isCancelled else { return }
        let alreadyLoading = requestedTurnQuery == query && turnsLoading
        requestedTurnQuery = query
        if !force, alreadyLoading || (!turnsLoading && !turnReportNeedsRefresh && turnsQuery == query && turnsError == nil) { return }
        turnReportNeedsRefresh = false
        turnsGeneration += 1
        let generation = turnsGeneration
        turnsLoading = true; turnsError = nil
        do {
            let response = try await engine.request("turnAnalytics", payload: .encode(query), as: TurnReport.self)
            guard generation == turnsGeneration else { return }
            let data = await Self.makeTurnPresentation(response, query: query)
            guard generation == turnsGeneration else { return }
            turnAnalytics = data
            turnsQuery = query
        } catch {
            if generation == turnsGeneration { turnsError = UserFacingError.message(error) }
        }
        if generation == turnsGeneration { turnsLoading = false }
    }
    @discardableResult
    func loadManagement(_ section: ManagementSection, notifyOnFailure: Bool = true) async -> Bool {
        let previous = failure
        do {
            switch section {
            case .prices:
                priceGeneration += 1
                let generation = priceGeneration
                readingPrices = true
                defer { if generation == priceGeneration { readingPrices = false } }
                do {
                    let response = try await engine.request("prices", payload: .object(["forSettings": .bool(true)]))
                    guard generation == priceGeneration else { return false }
                    let catalog = try await PriceCatalogPresentation.prepare(response)
                    guard generation == priceGeneration else { return false }
                    priceCatalog = catalog
                } catch {
                    guard generation == priceGeneration else { return false }
                    throw error
                }
            case .collection:
                settingsGeneration += 1
                let generation = settingsGeneration
                async let readClients: Void = readSources()
                let current = try await engine.request("settings", as: EngineSettings.self)
                try await readClients
                guard generation == settingsGeneration else { return false }
                settings = current
            case .data:
                try await readSources()
            }
            resolveFailure(previous, for: .management(section))
            return true
        } catch {
            fail(error, recovery: .management(section), action: notifyOnFailure ? .acknowledge : nil)
            return false
        }
    }
    @discardableResult
    func perform(_ operation: String, payload: JSONValue = .object([:])) async throws -> JSONValue {
        return try await engine.request(operation, payload: payload)
    }
    func scan() {
        guard !scanRequested else { return }
        scanRequested = true
        Task {
            do {
                let response = try await perform("scan")
                if response["started"].bool == false, response["queued"].bool != true, !scanning {
                    scanRequested = false
                }
            } catch {
                scanRequested = false
                fail(error, recovery: .scan, action: .refresh)
            }
        }
    }

    func dismissError() { failure = nil }
    func fail(_ error: Error) { recordFailure(UserFacingError.message(error), action: .acknowledge) }

    private func fail(_ error: Error, recovery: Recovery, action: ErrorAction? = nil) {
        let canRetry = (error as? EngineError)?.code == "timeout" || action == .refresh
        recordFailure(UserFacingError.message(error), recovery: canRetry ? recovery : nil, action: action)
    }

    private func recordFailure(_ message: String, recovery: Recovery? = nil, action: ErrorAction? = nil) {
        guard action != nil || errorAction == nil else { return }
        failure = Failure(message: message, recovery: recovery, action: action)
    }

    private func resolveFailure(_ previous: Failure?, for recovered: Recovery...) {
        guard let previous, let recovery = previous.recovery, recovered.contains(recovery),
              failure?.id == previous.id else { return }
        dismissError()
    }

    func consume(_ event: EngineEnvelope) async {
        switch event.event {
        case "ready":
            awaitingInitialScan = true
            let needsRefresh = !connected
            cancelStartup()
            clearWriterConflict()
            connected = true
            conversations.changed()
            if needsConnection { dismissError() }
            if needsRefresh {
                cloud.start()
                Task {
                    await refresh()
                    await prepareFirstPage()
                }
            }
        case "scanStarted": scanning = true
        case "conversationChanged": conversations.changed(revision: event.revision)
        case "scanFinished":
            if isDashboardChild, !dashboardIsVisible {
                scanning = false
                scanRequested = false
                dashboardNeedsRefresh = true
                return
            }
            let automaticRevision = awaitingInitialScan ? nil : event.payload?["revision"].int
            awaitingInitialScan = false
            conversations.changed(revision: event.payload?["revision"].int)
            let userRequested = scanRequested
            scanning = false
            let previous = failure
            do {
                status = try await engine.request("status", as: EngineStatus.self)
                resolveFailure(previous, for: .scan, .status)
            } catch {
                fail(error, recovery: .status, action: userRequested ? .refresh : nil)
            }
            if userRequested {
                scanRequested = false
                reportCache.removeAll(keepingCapacity: true)
            }
            if userRequested || previous?.recovery == .statistics || previous?.recovery == .activity ||
                reportFailure?.selection == reportSelection {
                await refresh()
            } else {
                await refreshToday(collectionRevision: automaticRevision)
            }
            if case .management(let section) = previous?.recovery {
                await loadManagement(section, notifyOnFailure: previous?.action != nil)
            } else if sources != .null || sourcesError != nil {
                await loadSources()
            }
            await refreshVisibleAgentTurns()
        case "todayUsageChanged": cloud.markDirty(); await refreshToday(collectionRevision: event.revision)
        case "usageChanged":
            cancelCatalogRead()
            conversations.ledgerChanged(revision: event.revision)
            cloud.refresh(localChanged: true)
            await refresh()
        case "pricesUpdated":
            if priceCatalog != nil || readingPrices { await loadManagement(.prices, notifyOnFailure: false) }
        case "scanFailed":
            awaitingInitialScan = false
            let action: ErrorAction? = scanRequested ? .refresh : nil
            scanRequested = false
            scanning = false
            recordFailure(UserFacingError.recovery(for: event.message ?? "", operation: "scan"), recovery: .scan, action: action)
        case "stopped":
            initialReport = nil
            cancelStartup()
            conversations.reset()
            connected = false
            scanRequested = false
            scanning = false
            if event.error?.code == "writerBusy" {
                reportFailure = nil
                waitForWriter()
                return
            }
            clearWriterConflict()
            let reason = event.error?.localizedDescription ?? L("error.stopped")
            recordFailure(reason, action: event.error?.code == "newerLedger" ? .reinstall : .reconnect)
        default: break
        }
    }
    var statusText: String {
        if !connected { return L("status.stopped") }
        if scanning { return L("status.scanning") }
        if let scan = status?.lastScan {
            if scan.sources.contains(where: { $0.status == "partial" }) { return L("status.partial") }
            return L("status.updated")
        }
        return L("status.waiting")
    }
}
