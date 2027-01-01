// [INPUT]: A host-owned subscription store, worker revisions and the service currently selected by the user.
// [OUTPUT]: Account readings and their exact cycle ranges embedded in the overview scroll view.
// [POS]: Only fully matched recent layouts are reused. Minimize, close and hide cancel queries and drop inactive layouts.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

@MainActor
final class SubscriptionLedger {
    typealias Load = @Sendable (SubscriptionUsageQuery) async throws -> SubscriptionUsageReport
    private let load: Load
    private var task: Task<Void, Never>?
    // There are at most five very small totals per query. Keep only the last
    // twelve selections and never reuse them under a different source or period.
    private var recent: [(query: SubscriptionUsageQuery, report: SubscriptionUsageReport)] = []
    private var requested: (SubscriptionUsageQuery, Int64?)?
    private(set) var report: SubscriptionUsageReport?
    private(set) var failed = false
    var changed: () -> Void = {}

    init(load: @escaping Load) { self.load = load }

    convenience init(usage: UsageStore) {
        self.init { [engine = usage.engine] query in
            try await engine.request("subscriptionUsage", payload: .encode(query), as: SubscriptionUsageReport.self)
        }
    }

    func discardReports() { recent.removeAll() }

    func show(_ query: SubscriptionUsageQuery?, revision: Int64?) {
        guard let query else { pause(); return }
        guard requested?.0 != query || requested?.1 != revision else { return }
        task?.cancel()
        failed = false
        requested = (query, revision)
        if let index = recent.firstIndex(where: { $0.query == query }) {
            let hit = recent.remove(at: index)
            recent.append(hit)
            report = hit.report
        } else {
            report = nil
        }
        if let revision, report?.ledgerRevision == revision { return }
        task = Task { [weak self, load] in
            do {
                let response = try await load(query)
                guard let self, !Task.isCancelled else { return }
                guard response.matches(query), response.ledgerRevision >= (revision ?? 0) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                self.recent.removeAll { $0.query == query }
                if self.recent.count >= 12 { self.recent.removeFirst() }
                self.recent.append((query, response))
                self.report = response
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed = true
            }
            self?.changed()
        }
    }

    func pause() {
        task?.cancel()
        task = nil
        requested = nil
        report = nil
        failed = false
    }
}

final class SubscriptionsView: TopView {
    private let usage: UsageStore
    private let store: SubscriptionStore
    private let ledger: SubscriptionLedger
    var onResize: () -> Void = {}
    var onClose: () -> Void = {}
    var onSettings: () -> Void = { (NSApp.delegate as? AppDelegate)?.showSubscriptionSettings() }
    private var document = SubscriptionDocument(frame: .zero)
    private var recent: [(state: SubscriptionDetailState, document: SubscriptionDocument)] = []
    private var displayed: SubscriptionDetailState?
    private(set) var currentID: String?
    private(set) var laneID: String?
    private var observing = false
    private var observation = 0
    private var clock: Task<Void, Never>?
    private var lastWidth: CGFloat = 0
    private var layoutWidth: CGFloat = 0
    var isReading: Bool { observing }

    init(usage: UsageStore, store: SubscriptionStore? = nil, ledger: SubscriptionLedger? = nil) {
        self.usage = usage
        self.store = store ?? usage.subscriptions
        self.ledger = ledger ?? SubscriptionLedger(usage: usage)
        super.init(frame: .zero)
        setAccessibilityIdentifier("overview-subscription")
        addSubview(document)
        connect(document)
        self.ledger.changed = { [weak self] in self?.update() }
    }

    private func connect(_ document: SubscriptionDocument) {
        document.onRefresh = { [weak self] in
            guard let self, let id = self.currentID else { return }
            if self.ledger.failed { self.ledger.pause(); self.update() }
            switch SubscriptionAccess(id) {
            case .manualCostExplorer: self.confirmCostExplorer(id)
            case .localOnly:
                self.ledger.pause()
                self.update()
            case .automatic, .arkCLI: self.store.refresh(id)
            }
        }
        document.onRetryCatalog = { [weak store] in store?.prepare() }
        document.onSettings = { [weak self] in self?.onSettings() }
        document.onSelectTool = { [weak self] provider, tool in
            guard let self, self.store.selected.contains(provider) else { return }
            self.store.setLocalTool(tool, for: provider)
        }
        document.onClose = { [weak self] in self?.onClose() }
        document.onLane = { [weak self] id in
            self?.laneID = id
            self?.update()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func changeLanguage() {
        recent.removeAll()
        displayed = nil
        update()
    }

    // An offscreen selection can be restored without waking the provider scheduler.
    func select(_ provider: String, lane: String?) {
        guard currentID != provider || laneID != lane else { return }
        currentID = provider
        laneID = lane
        update()
    }

    func setVisible(_ visible: Bool, provider: String? = nil, lane: String? = nil) {
        if let provider { select(provider, lane: lane) }
        guard visible != observing else { return }
        observing = visible
        observation += 1
        clock?.cancel()
        store.setVisible(visible)
        if !visible { ledger.pause(); recent.removeAll(); return }
        update()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.observing else { return }
                self.update()
            }
        }
    }

    private func confirmCostExplorer(_ id: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = L("subscription.awsConfirm")
        alert.informativeText = L("subscription.awsHelp")
        alert.addButton(withTitle: L("subscription.checkOnce"))
        alert.addButton(withTitle: L("action.cancel"))
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            self?.store.refreshAfterConfirmation(id)
        }
    }

    private func update() {
        guard observing else { return }
        observation += 1
        let stamp = observation
        // The quota sample fixes the ledger cutoff. Check newer revisions on the page clock,
        // on user actions and on fresh samples, not on every live token update.
        let revision = max(usage.today?.revision ?? 0, usage.status?.revision ?? 0)
        withObservationTracking {
            let now = Date()
            let ids = store.selected
            if !ids.contains(currentID ?? "") { currentID = ids.first; laneID = nil }
            let chosen = currentID
            let service = store.catalog.first { $0.provider == chosen }
            let history = chosen.flatMap { store.history[$0] }
            let sample = history?.latest
            let lane = sample?.windows.first { $0.id == laneID } ?? sample?.featured
            let unavailable = chosen.map(store.failed.contains) ?? false
            let showLocal = service.map { !SubscriptionAccess($0.provider).scheduled || unavailable } ?? false
            let periods = history.map { entry in
                let weekly = entry.latest.comparisonWeek(for: lane)
                guard !unavailable, entry.latest.isFresh(at: now), (weekly?.resetsAt ?? .distantFuture) > now else {
                    return SubscriptionPeriods(localAt: now)
                }
                return SubscriptionPeriods(history: entry, window: weekly)
            } ?? (showLocal ? SubscriptionPeriods(localAt: now) : nil)
            let scope = chosen.flatMap(store.scope)?.matching(lane)
            let query = scope.flatMap { periods?.query(for: $0) }
            let online = usage.connected
            if online, let query {
                ledger.show(query, revision: revision)
            } else { ledger.pause() }

            let item = SubscriptionDetailState(
                service: service, sample: history?.latest, lane: lane, periods: periods, scope: scope,
                customTool: chosen.flatMap { store.localTools[$0] },
                report: ledger.report, ledgerFailed: ledger.failed || (query != nil && !online),
                pending: chosen.map { store.refreshing.contains($0) || store.signingIn == $0 } ?? false,
                failed: unavailable, loginFailed: chosen != nil && store.loginFailed == chosen, loginInProgress: store.signingIn != nil,
                catalogFailed: store.catalogFailed, archiveFailed: store.archiveFailed,
                minute: Int(now.timeIntervalSince1970 / 60))
            if displayed != item {
                let previous = displayed
                displayed = item
                reloadDocument(previous: previous)
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, stamp == self.observation else { return }
                self.update()
            }
        }
    }

    func fit(width: CGFloat) {
        guard width > 100, width != layoutWidth else { return }
        layoutWidth = width
        frame.size = NSSize(width: width, height: max(frame.height, 170))
        reloadDocument()
    }

    override func layout() {
        super.layout()
        if bounds.width > 100, bounds.width != layoutWidth { fit(width: bounds.width) }
    }

    private func reloadDocument(previous: SubscriptionDetailState? = nil) {
        guard let displayed, layoutWidth > 100 else { return }
        let sameWidth = lastWidth == layoutWidth
        lastWidth = layoutWidth
        // Match the complete presentation, including the sample, model, tool, ledger revision and minute.
        // Keep at most two inactive selections. A resize or a change of language invalidates the layout.
        recent.removeAll { !sameWidth || $0.state.minute != displayed.minute }
        let cached = recent.firstIndex { $0.state == displayed }.map { recent.remove(at: $0).document }
        if let previous, sameWidth, previous.minute == displayed.minute,
           previous.report != nil, !previous.pending, !previous.failed, !previous.ledgerFailed,
           previous.service != displayed.service || previous.lane != displayed.lane,
           store.selected.contains(previous.service?.provider ?? "") {
            recent.append((previous, document))
            if let cached { document = cached }
            else if recent.count > 2 { document = recent.removeFirst().document }
            else {
                document = SubscriptionDocument(frame: .zero)
                connect(document)
            }
        } else if let cached { document = cached }
        if cached == nil { document.populate(displayed, width: lastWidth) }
        if document.superview !== self { subviews = [document] }
        if frame.size != document.frame.size {
            frame.size = document.frame.size
            onResize()
        }
    }
}
