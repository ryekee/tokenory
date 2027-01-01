// [INPUT]: Selected reports plus an optional locally scoped account disclosure, independent of the dashboard date filters.
// [OUTPUT]: Device-scoped overview with shared page margins that preserves the visible insight row and restores positions through lazy history layout. A hidden child can lay out the supplied chart without requesting data.
// [POS]: The overview drops offscreen sections while paused. Only value-type navigation crosses a process restart.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

// Geometry is sampled only for the insight section. A user scroll changes the viewport but
// not the section's origin in the document, so it never writes a programmatic scroll position.
struct OverviewInsightAnchor: Equatable {
    let section: CGRect
    let viewport: CGRect

    func restoredOffset(from previous: Self) -> CGFloat? {
        guard section.width == previous.section.width, viewport.size == previous.viewport.size,
              section.minY != previous.section.minY, previous.viewport.minY > 0,
              previous.section.minY <= previous.viewport.midY,
              previous.section.maxY >= previous.viewport.midY else { return nil }
        let target = section.minY - (previous.section.minY - previous.viewport.minY)
        return abs(target - viewport.minY) >= 0.5 ? target : nil
    }
}

private final class OVDocumentView: NSView {
    override var isFlipped: Bool { true }
}

// Empty sections reserve their final geometry without allocating a backing store or running spinners.
private final class OVSectionSlot: NSView {
    let make: (OverviewView) -> NSView
    init(width: CGFloat, height: CGFloat, make: @escaping (OverviewView) -> NSView) {
        self.make = make
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
    }
    required init?(coder: NSCoder) { nil }
}

final class OverviewView: NSView {
    struct Restoration: Codable {
        struct History: Codable {
            let pinned: String?
            let metric: UsageMetric
            let average: Bool
            let client: String
            let expanded: Bool
        }
        struct PreviousRange: Codable {
            let range: String
            let from: String?
            let to: String?
        }
        let filter: UsageFilter
        let scope: OverviewDeviceScope
        let offset: CGFloat
        let pinned: Date?
        let metric: UsageMetric
        let expanded: Set<String>
        let history: History
        let previousRange: PreviousRange?
        let inspected: String?
    }

    func restoration() -> Restoration? {
        guard let signature else { return nil }
        let history = Restoration.History(pinned: historyState.pinned, metric: historyState.metric,
                                          average: historyState.average, client: historyState.client, expanded: historyState.expanded)
        return Restoration(filter: signature.filter, scope: signature.scope,
                           offset: restoredOffset ?? scroll.contentView.bounds.minY, pinned: state.pinned,
                           metric: rankings.metric, expanded: rankings.expanded, history: history,
                           previousRange: previousRange, inspected: inspected)
    }

    func canKeepFirstScreen(for filter: UsageFilter, scope: OverviewDeviceScope) -> Bool {
        guard let signature, scope != .all || store.cloud.sources.isEmpty else { return false }
        return !multiDevice && !selectedRemote && signature.filter == filter && signature.scope == scope
            && signature.timeZone == reportingCalendar.timeZone && signature.language == Localization.identifier
    }

    // Rebuilding the visible cards and their backing surfaces delays the
    // next click. Reuse one bounded, local viewport while its queries pause.
    func retainFirstScreen() -> Bool {
        guard !isActive, !multiDevice, !selectedRemote, !isScrolling, let report,
              report.daily.count <= 31, report.details.count <= 50,
              (store.activity?.modelDays.count ?? 0) <= 1_000,
              topSections.count == 2, scroll.contentView.bounds.minY == 0 else { return false }
        if insightsRequested, let grid, !scroll.documentVisibleRect.intersects(grid.frame) {
            // Scrolling back to the top does not unmount visited sections.
            // Keep the measured first cards and rebuild the lazy slots on resume.
            for section in sections where !topSections.contains(section) { section.removeFromSuperview() }
            sections = topSections
            self.grid = nil
            insightsRequested = false
            insightQuery.releaseResults()
            workQuery.releaseResults()
            insightState = .loading
            workHistory = .loading
            needsRefresh = true
        }
        return true
    }

    private var restoredOffset: CGFloat?
    private let store: UsageStore
    private let openDatePicker: () -> Void
    private let scroll = NSScrollView()
    private let document = OVDocumentView()
    private var quota: SubscriptionsView?
    private var sizingQuota = false

    // Mount a single disclosure in the same document as the chart. Changing a
    // provider never rebuilds the graph, loses a filter or starts a second scroll.
    func presentQuota(_ view: SubscriptionsView?, reveal: Bool = false) {
        guard quota !== view || reveal else { return }
        if quota !== view {
            quota?.removeFromSuperview()
            quota = view
            if let view { document.addSubview(view) }
        }
        if reveal {
            restoredOffset = 0
            isScrolling = false
        }
        guard width > 80, !updating else { return }
        reflow()
        demand()
    }

    func quotaResized() {
        guard !sizingQuota, !updating, quota != nil, width > 80 else { return }
        reflow()
        demand()
    }
    private var report: UsageReport!
    private var scope = OverviewDeviceScope.all
    private(set) var isActive = false
    private var preparedFirstScreen = false
    private let state = OVSummaryState()
    private let rankings = OVRankingState()
    private var historyState = OVHistoryState()
    private var previousRange: Restoration.PreviousRange?
    private var calendarDrillDown: String?
    private var inspected: String?
    private var isScrolling = false
    private var width: CGFloat = 0
    private var needsRefresh = false
    private var updating = false
    private var workHistory: OverviewQueryState<AgentWorkHistory> = .loading
    private var insightState: OverviewQueryState<DesktopUsageInsights> = .loading
    private let insightQuery = OverviewQueryPanel<InsightSelection, InsightVersion, DesktopUsageInsights>()
    private let workQuery = OverviewQueryPanel<AgentWorkHistoryQuery, WorkVersion, AgentWorkHistory>()
    private var insightsRequested = false
    private var refreshPending = false
    private var signature: Signature?
    private var grid: NSView?
    private var topSections: [NSView] = []
    private var topSignature: Signature?
    private var mountedWidth: CGFloat = 0
    private var sections: [NSView] = []
    private weak var timeline: UsageHistoryChart?

    private struct Signature: Equatable {
        var filter: UsageFilter
        var scope: OverviewDeviceScope
        var revision: Int64
        var total: Int64
        var initial: Bool
        var projection: Int
        var annual: Int64?
        var calendarStart: String?
        var calendarEnd: String?
        var availability: UsageStore.AnnualInsightAvailability
        var notice: String?
        var names: [String]
        var language: String
        var timeZone: TimeZone

        func sameTotals(as other: Self) -> Bool {
            filter == other.filter && scope == other.scope && revision == other.revision &&
            total == other.total && initial == other.initial && projection == other.projection &&
            names == other.names && language == other.language && timeZone == other.timeZone
        }
    }

    init(store: UsageStore, openDatePicker: @escaping () -> Void) {
        self.store = store
        self.openDatePicker = openDatePicker
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView = document
        addSubview(scroll)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(demand), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(beginScroll), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        center.addObserver(self, selector: #selector(endScroll), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let newWidth = scroll.contentSize.width
        guard newWidth > 80 else { return }
        if width != newWidth {
            width = newWidth
            needsRefresh = true
        }
        if needsRefresh, isActive, report != nil { rebuild() }
        demand()
    }

    @objc private func beginScroll() { isScrolling = true; restoredOffset = nil }
    @objc private func endScroll() { isScrolling = false; demand() }

    func update(report: UsageReport, scope: OverviewDeviceScope, isActive: Bool, restoring saved: Restoration? = nil) {
        let wasActive = self.isActive
        self.isActive = isActive && store.dashboardIsVisible
        self.report = report
        self.scope = scope
        guard self.isActive else {
            insightQuery.pause()
            workQuery.pause()
            quota?.setVisible(false)
            if wasActive { endHover(document) }
            return
        }
        applyReport(restoring: saved)
        if preparedFirstScreen || (!wasActive && quota != nil) {
            preparedFirstScreen = false
            demand()
        }
    }

    func prepareFirstScreen(report: UsageReport, scope: OverviewDeviceScope, restoring saved: Restoration?) {
        guard !isActive, self.report == nil else { return }
        preparedFirstScreen = true
        self.report = report
        self.scope = scope
        applyReport(restoring: saved)
    }

    private func applyReport(restoring saved: Restoration?) {
        let annual = store.overviewActivity(for: scope)
        let current = Signature(filter: reportFilter, scope: scope, revision: overview.revision, total: overview.summary.tokens,
                                initial: store.reportIsProvisional, projection: store.cloud.annualVersion, annual: annual?.revision,
                                calendarStart: annual?.from, calendarEnd: annual?.to, availability: availability,
                                notice: store.cloud.compatibilityNotice, names: store.cloud.sources.map { $0.id + $0.name },
                                language: Localization.identifier, timeZone: reportingCalendar.timeZone)
        if signature != current {
            if signature?.filter != current.filter || signature?.scope != current.scope || signature?.timeZone != current.timeZone {
                state.pinned = nil
                restoredOffset = nil
            }
            if signature?.scope != current.scope {
                inspected = nil
                historyState.pinned = nil
            }
            if let saved, saved.scope == scope, saved.filter == current.filter {
                restoredOffset = saved.offset
                state.pinned = saved.pinned
                rankings.metric = saved.metric
                rankings.expanded = saved.expanded
                historyState.pinned = saved.history.pinned
                historyState.metric = saved.history.metric
                historyState.average = saved.history.average
                historyState.client = saved.history.client
                historyState.expanded = saved.history.expanded
                previousRange = saved.previousRange
                inspected = saved.inspected
            }
            signature = current
            needsRefresh = true
        }
        if width <= 80 { needsLayout = true; layoutSubtreeIfNeeded() }
        if needsRefresh, width > 80 { rebuild() }
        if insightsRequested { query() }
    }

    private func endHover(_ view: NSView) {
        (view as? OVTrackingView)?.leave()
        view.subviews.forEach { endHover($0) }
    }

    private var overview: UsageReport { scope == .all ? (store.combinedOverview ?? report) : report }
    private var localAtSync: UsageReport { scope == .all ? (store.cloudLocalOverview ?? report) : report }
    private var selectedRemote: Bool {
        if case .remote = scope { return true }
        return false
    }
    private var remoteReports: [String: UsageReport] {
        switch scope {
        case .all: store.combinedOverview == nil ? [:] : store.remoteOverviewReports
        case .local: [:]
        case .remote(let id): [id: report]
        }
    }
    private var multiDevice: Bool { scope == .all && !remoteReports.isEmpty }
    private var reportFilter: UsageFilter { selectedRemote ? store.filter : (store.reportFilter ?? store.filter) }

    private var annualCalendar: UsageActivity? {
        store.overviewCalendar(for: scope)
    }

    private var reportingCalendar: Calendar {
        var calendar = Localization.reportingCalendar
        if selectedRemote || multiDevice { calendar.timeZone = TimeZone(identifier: DeviceUsageSnapshot.reportingTimezone)! }
        return calendar
    }

    private struct InsightSelection: Hashable {
        let filter: UsageFilter
        let scope: OverviewDeviceScope?
        let timeZone: TimeZone
    }

    private struct InsightVersion: Hashable {
        let revision: Int64
        let projection: Int
        let today: String?
    }

    private struct WorkVersion: Hashable {
        let revision: Int64
        let lastScan: String?
    }

    private var localSubagentReport: UsageReport? {
        if selectedRemote { return nil }
        if multiDevice { return store.cloud.matchingLocalReport(store.reportIsProvisional ? nil : report, for: reportFilter) }
        return report
    }

    private var availability: UsageStore.AnnualInsightAvailability {
        overview.summary.tokens > 0 ? .available : store.annualInsightAvailability(for: scope, filter: reportFilter)
    }

    @objc private func demand() {
        guard !updating, isActive, window != nil, report != nil else { return }
        let viewport = scroll.documentVisibleRect
        if let quota { quota.setVisible(viewport.intersects(quota.frame)) }
        let nearby = viewport.insetBy(dx: 0, dy: -72)
        var changed = false
        updating = true
        for index in sections.indices {
            guard let slot = sections[index] as? OVSectionSlot, nearby.intersects(slot.frame) else { continue }
            if grid === slot, !viewport.intersects(slot.frame) { continue }
            let view = slot.make(self)
            view.frame.origin = slot.frame.origin
            if grid === slot { grid = view }
            sections[index] = view
            document.replaceSubview(slot, with: view)
            changed = changed || abs(view.frame.height - slot.frame.height) > 0.5
        }
        if changed { reflow() }
        updating = false
        if let grid, viewport.intersects(grid.frame), !insightsRequested {
            insightsRequested = true
            query()
        }
        if let timeline, viewport.insetBy(dx: 0, dy: -120).intersects(timeline.frame) {
            timeline.loadIfNeeded()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            insightQuery.pause()
            workQuery.pause()
        } else {
            if isActive, insightsRequested, report != nil { query() }
            demand()
        }
    }

    private func query() {
        let overview = overview
        let filter = reportFilter
        let calendar = reportingCalendar
        let device: OverviewDeviceScope? = multiDevice || selectedRemote ? scope : nil
        let selection = InsightSelection(filter: filter, scope: device, timeZone: calendar.timeZone)
        let version = InsightVersion(revision: overview.revision, projection: device == nil ? 0 : store.cloud.annualVersion,
                                     today: store.todayDay)
        let visible = isActive && store.dashboardIsVisible && insightsRequested && window != nil
        insightQuery.update(key: selection, version: version, isActive: visible && availability == .available) { [store] in
            try await store.insights(for: overview, filter: filter, calendar: calendar, snapshotScope: device)
        } content: { [weak self] next in
            self?.insightState = next
            self?.scheduleGrid()
        }
        let key = AgentWorkHistoryQuery(filter: filter, timeZone: calendar.timeZone)
        let work = WorkVersion(revision: report.revision, lastScan: store.status?.lastScan?.startedAt)
        workQuery.update(key: key, version: work, isActive: visible && !selectedRemote, retainWhileRefreshing: true) { [store] in
            try await store.engine.request("agentWorkHistory", payload: .encode(key), as: AgentWorkHistory.self)
        } content: { [weak self] next in
            self?.workHistory = next
            self?.scheduleGrid()
        }
    }

    private func scheduleGrid() {
        guard !refreshPending else { return }
        refreshPending = true
        Task { [weak self] in
            guard let self else { return }
            refreshPending = false
            guard isActive, let grid, !(grid is OVSectionSlot) else { return }
            let replacement = makeGrid()
            replacement.frame.origin = grid.frame.origin
            document.replaceSubview(grid, with: replacement)
            if let index = sections.firstIndex(of: grid) { sections[index] = replacement }
            self.grid = replacement
            if replacement.frame.height != grid.frame.height { reflow() }
        }
    }

    private func makeGrid() -> DesktopInsightsView {
        let tiles: OverviewQueryState<DesktopUsageInsights>?
        switch availability {
        case .loading: tiles = .loading
        case .available: tiles = insightState
        case .empty: tiles = nil
        case .failed(let message): tiles = .failed(message) { [store] in Task { await store.retryAnnualActivity() } }
        }
        let filter = reportFilter
        let work = workHistory.map { $0.report(from: filter.from, through: filter.to) }
        return DesktopInsightsView(wide: width >= 790, insights: tiles, work: selectedRemote ? nil : work,
                                   deviceName: multiDevice ? store.localDeviceName : nil, width: width - 2 * WorkspaceLayout.page)
    }

    private func anchor() -> OverviewInsightAnchor? {
        grid.map { OverviewInsightAnchor(section: $0.frame, viewport: scroll.documentVisibleRect) }
    }
    private func reflow(previous: OverviewInsightAnchor? = nil) {
        let before = previous ?? anchor()
        let point = scroll.documentVisibleRect.origin
        var y: CGFloat = 4
        if let quota {
            sizingQuota = true
            quota.fit(width: width - 2 * WorkspaceLayout.page)
            sizingQuota = false
            quota.frame.origin = NSPoint(x: WorkspaceLayout.page, y: y)
            y += quota.frame.height + OverviewSpacing.sectionGap
        }
        for section in sections {
            section.frame.origin = CGPoint(x: WorkspaceLayout.page, y: y)
            y += section.frame.height + OverviewSpacing.sectionGap
        }
        let desired = max(1, y - OverviewSpacing.sectionGap + WorkspaceLayout.page)
        document.frame = CGRect(x: 0, y: 0, width: width, height: desired)
        var next = point.y
        if let offset = restoredOffset {
            next = offset
            // Both a pending annual report and a history footer that has not
            // laid out its expanded legend can make the document too short.
            if desired >= offset + scroll.contentSize.height ||
                (timeline?.isLoaded != false && store.annualInsightAvailability(for: scope, filter: reportFilter) != .loading) {
                restoredOffset = nil
            }
        } else if let day = calendarDrillDown, reportFilter.from == day && reportFilter.to == day {
            next = 0
            calendarDrillDown = nil
        } else if let before, !isScrolling, calendarDrillDown == nil, let y = anchor()?.restoredOffset(from: before) {
            next = y
        }
        let destination = NSPoint(x: 0, y: max(0, min(next, desired - scroll.contentSize.height)))
        if scroll.documentVisibleRect.origin != destination {
            scroll.contentView.scroll(to: destination)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func rebuild() {
        guard !updating, width > 80 else { return }
        needsRefresh = false
        updating = true
        defer { updating = false; demand() }
        let old = anchor()
        let contentWidth = width - 2 * WorkspaceLayout.page
        let range = DashboardDateSpan(from: reportFilter.from, to: reportFilter.to)
        if insightsRequested { query() }
        sections.removeAll()
        grid = nil
        timeline = nil
        if previousRange != nil {
            let back = OVButton("←  " + L("overview.back")) { [weak self] in self?.restoreRange() }
            back.sizeToFit()
            sections.append(back)
        }
        if scope == .all, let notice = store.cloud.compatibilityNotice {
            let box = OVBox(frame: .init(x: 0, y: 0, width: contentWidth, height: 18))
            box.label(notice, 0, 0, contentWidth, 18, size: 12)
            sections.append(box)
        }
        let unchanged = topSignature.flatMap { old in signature.map { old.sameTotals(as: $0) } } ?? false
        if mountedWidth != width || !unchanged {
            topSignature = signature
            mountedWidth = width
            topSections.removeAll(keepingCapacity: true)
            let cloud = multiDevice ? remoteReports : [:]
            let top = OverviewSummaryCard(overview: overview, localAtSync: localAtSync, remoteReports: cloud, scope: scope,
                                          timeZone: reportingCalendar.timeZone, reportFilter: reportFilter, range: range,
                                          availableWidth: width, openDatePicker: openDatePicker, store: store, state: state) { [weak self] day in
                guard let self else { return }
                state.pinned = day
                reflow()
            }
            topSections.append(top)
            let ranking = OVRankings(width: contentWidth, report: overview, local: localSubagentReport, remote: remoteReports,
                                     multi: multiDevice, state: rankings, sideBySide: width >= 720, range: range)
            ranking.resized = { [weak self] in self?.reflow() }
            topSections.append(ranking)
            if let agents = OVSubagents(width: contentWidth, report: overview, local: localSubagentReport, localAtSync: localAtSync,
                                         remote: remoteReports, multi: multiDevice, remoteOnly: selectedRemote, state: rankings) {
                agents.resized = { [weak self] in self?.reflow() }
                topSections.append(agents)
            }
        }
        sections.append(contentsOf: topSections)
        let annual = store.overviewActivity(for: scope)
        if let annual, !annual.daily.isEmpty, let activity = annualCalendar {
            let showDevices = scope == .all && store.combinedActivity != nil && !store.remoteActivityReports.isEmpty
            let slot = OVSectionSlot(width: contentWidth, height: ActivityCalendarLayout.height + 104) { owner in
                let calendar = UsageActivityView(width: contentWidth, report: annual, activity: activity, store: owner.store,
                                                 showsDeviceBreakdown: showDevices, selected: owner.inspected)
                calendar.selectDay = { [weak owner] day in owner?.openDay(day) }
                calendar.changed = { [weak owner] value in owner?.inspected = value; owner?.reflow() }
                return calendar
            }
            sections.append(inspected == nil ? slot : slot.make(self))
        }
        if availability != .empty || !selectedRemote {
            let height = DesktopInsightsView.height(wide: width >= 790, usage: availability != .empty, work: !selectedRemote)
            let slot = OVSectionSlot(width: contentWidth, height: height) { $0.makeGrid() }
            sections.append(slot)
            grid = slot
        }
        if let annual, !annual.daily.isEmpty, let activity = annualCalendar {
            let horizontal = width >= 760
            let height = UsageHabitsView.height(report: annual, activity: activity, horizontal: horizontal)
            sections.append(OVSectionSlot(width: contentWidth, height: height) { _ in
                UsageHabitsView(width: contentWidth, report: annual, activity: activity, horizontal: horizontal)
            })
            let history = UsageHistoryChart(width: contentWidth, report: annual, store: store, scope: scope, state: historyState)
            history.resized = { [weak self] in self?.reflow() }
            timeline = history
            sections.append(history)
        }
        for previous in document.subviews where previous !== quota && !sections.contains(previous) { previous.removeFromSuperview() }
        for section in sections where section.superview == nil { document.addSubview(section) }
        reflow(previous: old)
    }

    private func openDay(_ day: String) {
        if reportFilter.from == day, reportFilter.to == day, store.filter == reportFilter {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        }
        if previousRange == nil {
            previousRange = .init(range: store.dateRange.rawValue, from: store.filter.from, to: store.filter.to)
        }
        calendarDrillDown = day
        store.dateRange = .custom
        var filter = store.filter
        filter.from = day
        filter.to = day
        filter.offset = 0
        store.filter = filter
    }
    private func restoreRange() {
        guard let previousRange, let range = UsageDateRange(rawValue: previousRange.range) else { return }
        store.dateRange = range
        var filter = store.filter
        filter.from = previousRange.from
        filter.to = previousRange.to
        filter.offset = 0
        store.filter = filter
        store.updateDateRange()
        self.previousRange = nil
    }
}
