// [INPUT]: Observable ledger, device scope, dashboard visibility and toolbar actions.
// [OUTPUT]: Retained AppKit pages, a unified native toolbar and a resizable sidebar.
// [POS]: Pauses hidden page queries, defers remote projections and signals overview readiness to cloud diagnostics.
import AppKit
import Observation

enum DashboardSection: String, CaseIterable {
    case overview, details, turns
    var title: String { L("nav." + rawValue) }
    var icon: DesktopGlyph {
        switch self {
        case .overview: .overview
        case .details: .records
        case .turns: .speed
        }
    }
}

private final class SidebarHandle: NSView {
    var resize: (CGFloat) -> Void = { _ in }
    var current: CGFloat = 200
    private var initial: (CGFloat, CGFloat)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { initial = (current, event.locationInWindow.x) }
    override func mouseDragged(with event: NSEvent) {
        if let (width, x) = initial { resize(width + event.locationInWindow.x - x) }
    }
    override func mouseUp(with event: NSEvent) { initial = nil }
    override func accessibilityPerformIncrement() -> Bool {
        resize(current + 1)
        return true
    }
    override func accessibilityPerformDecrement() -> Bool {
        resize(current - 1)
        return true
    }
}

private final class DashboardTint: TopView {
    let color: NSColor
    let alpha: CGFloat
    init(_ color: NSColor, alpha: CGFloat) {
        self.color = color
        self.alpha = alpha
        super.init(frame: .zero)
    }
    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : alpha).setFill()
        bounds.fill()
    }
}

private final class TabButton: ActionButton {
    private let icon: NSImage
    var active = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(active ? 1 : 0)
        }
    }
    private var hover = false
    private var area: NSTrackingArea?
    init(section: DashboardSection, action: @escaping () -> Void) {
        icon = NativeImage.asset(section.icon.assetName, size: 18, template: false)
        super.init(section.title, action: action)
        hoverBackground = false
        isBordered = false
        setAccessibilityLabel(section.title)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let a = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) {
        hover = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hover = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if hover || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.1 : 0.045).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let key = window?.isKeyWindow != false
        icon.draw(
            in: NSRect(x: 12, y: 9, width: 18, height: 18), from: .zero, operation: .sourceOver,
            fraction: key ? 1 : 0.45, respectFlipped: true, hints: nil)
        let textColor = (active ? WorkspaceStyle.selection : NSColor.labelColor).withAlphaComponent(key ? 1 : 0.45)
        (title as NSString).draw(
            at: CGPoint(x: 40, y: 10),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: active ? .semibold : .regular),
                .foregroundColor: textColor,
            ])
    }
}

final class DashboardView: TopView, NSToolbarDelegate {
    private let store: UsageStore
    private let defaults: UserDefaults
    private var section: DashboardSection = .overview
    private var scope: OverviewDeviceScope {
        let fallback: OverviewDeviceScope = defaults.bool(forKey: "overviewLocalOnly") ? .local : .all
        return store.cloud.resolvedScope(
            defaults.string(forKey: "overviewDeviceScope").flatMap(OverviewDeviceScope.init(rawValue:)) ?? fallback)
    }
    private let background = NSVisualEffectView()
    private let sidebar = DashboardTint(WorkspaceStyle.sidebarTint, alpha: 0.68)
    private let detail = DashboardTint(WorkspaceStyle.detailTint, alpha: 0.76)
    private let handle = SidebarHandle()
    private var sidebarWidth: CGFloat = 200
    private var tabs = [DashboardSection: TabButton]()
    private let indicator = NativeCard()
    private let status = UI.label("", 11, .regular, .secondaryLabelColor, wrap: true)
    private let dot = NSView()
    private let settings = ActionButton("", action: { openSettings() })
    private let warning = ActionButton("", action: {})
    private let spacer = NSView()
    private var spacerWidth: NSLayoutConstraint!
    private var toolbar: NSToolbar?
    private var filters: DashboardFilterButton!
    private var dates: UsageDatePicker!
    private var conversation: ConversationPicker!
    private var previous: ActionButton!
    private var next: ActionButton!
    private var scan: ActionButton!
    private let spinner = UI.spinner()
    private var previousSection: DashboardSection?
    private var previousFilter: UsageFilter?
    private var previousScope: OverviewDeviceScope?
    private var remoteTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var pending = false
    private var progressStart: ContinuousClock.Instant?
    private var firstLoad = false
    private var observation = 0
    private var retainedOverview: UsageReport?
    private var overview: OverviewView?
    private var records: RecordWorkspace?
    private var turns: TurnsView?
    private var fallbackView: NSView?
    private var warnings: [WorkspaceWarning] = []
    private var currentPage: NSView?
    private var observing = false

    init(store: UsageStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        super.init(frame: .zero)
        let width = defaults.double(forKey: "dashboard.sidebarWidth")
        sidebarWidth = width == 0 ? 200 : min(240, max(145, width))
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        addSubview(background)
        addSubview(sidebar)
        addSubview(detail)
        addSubview(handle)
        handle.setAccessibilityElement(true)
        handle.setAccessibilityRole(.slider)
        handle.setAccessibilityLabel(L("nav.sidebar_width"))
        handle.setAccessibilityMinValue(145)
        handle.setAccessibilityMaxValue(240)
        handle.resize = { [weak self] width in
            guard let self else { return }
            self.sidebarWidth = min(240, max(145, width))
            self.defaults.set(self.sidebarWidth, forKey: "dashboard.sidebarWidth")
            self.needsLayout = true
        }
        indicator.fill = WorkspaceStyle.selection.withAlphaComponent(0.13)
        indicator.radius = 8
        sidebar.addSubview(indicator)
        for item in DashboardSection.allCases {
            let button = TabButton(section: item) { [weak self] in self?.show(item) }
            button.active = item == section
            sidebar.addSubview(button)
            tabs[item] = button
        }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 2.5
        settings.image = NativeImage.asset(DesktopGlyph.globalSettings.assetName, size: 18, template: false)
        settings.isBordered = false
        settings.imagePosition = .imageOnly
        settings.setAccessibilityLabel(L("settings.title"))
        warning.isBordered = false
        warning.alignment = .left
        warning.font = .systemFont(ofSize: 11)
        warning.image = UI.line(.alert, size: 14)
        warning.imagePosition = .imageLeading
        warning.contentTintColor = WorkspaceStyle.warning
        warning.invoke = { [weak self] in
            guard let self else { return }
            self.warning.present(WorkspaceWarningDetails(self.warnings), edge: .maxY)
        }
        for v in [dot, status, settings, warning] { sidebar.addSubview(v) }
        spacerWidth = spacer.widthAnchor.constraint(equalToConstant: 116)
        spacerWidth.isActive = true
        spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    func changeLanguage() {
        guard let window else { return }
        let replacement = DashboardView(store: store, defaults: defaults)
        window.contentView = replacement
        replacement.show(section)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            observing = false
            observation += 1
            remoteTask?.cancel()
            reportTask?.cancel()
            progressTask?.cancel()
            return
        }
        if toolbar == nil { installToolbar(window) }
        store.recordsAreActive = section == .details
        observing = true
        refresh()
    }

    private func installToolbar(_ window: NSWindow) {
        filters = DashboardFilterButton(store: store) { [weak self] scope in
            self?.defaults.set(scope.rawValue, forKey: "overviewDeviceScope")
            self?.refresh()
        }
        conversation = ConversationPicker(store: store)
        dates = UsageDatePicker(store: store)
        previous = ActionButton("") { [weak self] in self?.store.stepDateRange(.earlier) }
        next = ActionButton("") { [weak self] in self?.store.stepDateRange(.later) }
        scan = ActionButton("") { [weak self] in self?.store.scan() }
        for (b, glyph, label) in [
            (previous!, DesktopLineGlyph.chevronLeft, "calendar.previous_range"),
            (next!, .chevronRight, "calendar.next_range"), (scan!, .refresh, "action.scan"),
        ] {
            b.image = UI.line(glyph)
            b.imagePosition = .imageOnly
            b.setAccessibilityLabel(L(label))
            b.toolTip = L(label)
        }
        scan.addSubview(spinner)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.centerXAnchor.constraint(equalTo: scan.centerXAnchor).isActive = true
        spinner.centerYAnchor.constraint(equalTo: scan.centerYAnchor).isActive = true
        conversation.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        let bar = NSToolbar(identifier: "Tokenory.dashboard")
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.allowsUserCustomization = false
        toolbar = bar
        window.toolbar = bar
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .init("sidebar"), .init("filters"), .init("conversation"), .flexibleSpace, .init("dates"), .init("scan"),
            .init("reconnect"),
        ]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar).filter {
            ($0.rawValue != "conversation" || section == .details) && $0.rawValue != "reconnect"
        }
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.autovalidates = false
        switch id.rawValue {
        case "sidebar":
            item.view = spacer
            item.isBordered = false
            item.visibilityPriority = .low
        case "filters":
            item.view = filters
            item.label = L("filter.title")
        case "conversation":
            item.view = conversation
            item.label = L("record.conversation")
        case "dates":
            item.view = UI.row([dates!, previous!, next!], gap: 2)
            item.label = L("field.date")
        case "scan":
            item.view = scan
            item.label = L("action.scan")
        case "reconnect": item.view = ActionButton(L("action.reconnect"), action: store.start)
        default: return nil
        }
        return item
    }
    private func showToolbarItem(_ name: String, at index: Int, show: Bool) {
        guard let toolbar else { return }
        let location = toolbar.items.firstIndex { $0.itemIdentifier.rawValue == name }
        if show, location == nil { toolbar.insertItem(withItemIdentifier: .init(name), at: min(index, toolbar.items.count)) }
        if !show, let location { toolbar.removeItem(at: location) }
    }

    func show(_ value: DashboardSection) {
        guard section != value else { return }
        let old = section
        section = value
        if fallbackView != nil { displayPage(nil) }
        filters.popup?.close()
        conversation.popup?.close()
        store.recordsAreActive = section == .details
        if old == .turns { turns?.pause() }
        if old == .details, let report = store.report { records?.update(report: report, active: false) }
        for (item, b) in tabs { b.active = item == value }
        if let tab = tabs[value], !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DashboardMotion.tabDuration
                indicator.animator().frame = tab.frame
            }
        } else {
            indicator.frame = tabs[value]?.frame ?? .zero
        }
        UI.fade(detail)
        refresh()
    }
    private func refresh() {
        guard observing else { return }
        observation += 1
        let ticket = observation
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == ticket else { return }
                self.refresh()
            }
        }
    }
    private func render() {
        let visible = store.dashboardIsVisible
        if !visible {
            if let report = retainedOverview { overview?.update(report: report, scope: scope, isActive: false) }
            turns?.pause()
            remoteTask?.cancel()
            remoteTask = nil
            return
        }
        let scope = self.scope
        let filter = store.reportSelection
        let remote: Bool
        if case .remote = scope { remote = section == .overview } else { remote = false }
        let changed = previousFilter != filter || previousScope != scope || previousSection != section
        let first = previousFilter == nil
        previousFilter = filter
        previousScope = scope
        previousSection = section
        let allowPreview = section == .overview && scope == .all && store.combinedOverview != nil
        if remote, case .remote(let id) = scope {
            if store.cloud.remote(for: filter)[id] == nil && (changed || remoteTask == nil) {
                remoteTask?.cancel()
                remoteTask = Task { [weak self, store] in
                    let year = UsageStore.reportingYear(ending: .now)
                    await store.cloud.select(
                        filter, from: year.from, to: year.to,
                        whileCurrent: {
                            !Task.isCancelled && self?.section == .overview && store.dashboardIsVisible
                                && self?.scope == scope && store.filter == filter
                        })
                }
            }
        } else {
            remoteTask?.cancel()
            remoteTask = nil
            if section != .turns, changed, !first || store.connected,
                filter != store.reportFilter || store.loading || (store.reportIsProvisional && !allowPreview)
            {
                reportTask?.cancel()
                reportTask = Task { [store, section] in
                    guard !Task.isCancelled else { return }
                    await store.refreshSelection(filter, allowsProvisional: section == .overview && scope == .all)
                }
            }
        }
        filters.refresh(speed: section == .turns, scope: section == .overview ? scope : nil)
        dates.refresh()
        previous.isEnabled = store.steppedDateRange(.earlier) != nil
        next.isEnabled = store.steppedDateRange(.later) != nil
        conversation.refresh()
        showToolbarItem("conversation", at: 2, show: section == .details)
        var report: UsageReport?
        if remote, case .remote(let id) = scope {
            report = store.cloud.remote(for: filter)[id]
        } else if (allowPreview || !store.reportIsProvisional)
            && (section == .details || store.reportFilter?.conversation == nil)
        {
            report = store.report
        }
        let error = allowPreview && store.reportIsProvisional && store.reportFilter == filter ? nil : store.reportLoadError
        let waiting = section != .turns && error == nil && (report == nil || (!remote && store.loading))
        setProgress(waiting, first: report == nil)
        let spinning = store.scanRequested || (progressStart != nil && !firstLoad && error == nil && section != .turns)
        if spinning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        scan.image = spinning ? NSImage(size: .init(width: 16, height: 16)) : UI.line(.refresh)
        scan.isEnabled = !store.scanInProgress && store.connected
        scan.setAccessibilityValue(store.scanInProgress ? L("status.scanning") : spinning ? L("usage.loading_stats") : "")
        showToolbarItem("reconnect", at: 10, show: !store.connected && store.errorAction != .reconnect && error == nil)
        var issues: [WorkspaceWarning] = []
        if section != .turns, report != nil, let error {
            let range = store.reportFilter.flatMap { f in
                f.from.flatMap { from in f.to.map { Localization.dateRange(from, $0) } }
            }
            issues.append(
                .init(
                    title: L("usage.report_failed"),
                    detail: LF("usage.previous_report", range ?? L("range.all")) + "\n" + error,
                    action: L("action.retry"), retry: { [store] in Task { await store.retryReport() } }))
        }
        if section == .turns, let message = store.turnsError, store.turnAnalytics?.points.isEmpty == false,
            let displayed = store.turnsQuery
        {
            issues.append(TurnsView.warning(message, store: store, displayed: displayed))
        }
        if let issue = WorkspaceWarning.global(store),
            !(store.errorAction == .reconnect && section != .turns && !store.connected && error == store.error)
        {
            issues.append(issue)
        }
        warnings = issues
        warning.title = issues.first?.title ?? ""
        warning.isHidden = issues.isEmpty
        dot.isHidden = !issues.isEmpty
        status.isHidden = !issues.isEmpty
        if status.stringValue != store.statusText {
            status.stringValue = store.statusText
            needsLayout = true
        }
        dot.layer?.backgroundColor = (store.connected ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        let openDate: () -> Void = { [weak self] in self?.dates.performClick(nil) }
        if section == .turns {
            let page = turns ?? TurnsView(store: store, openDatePicker: openDate)
            turns = page
            displayPage(page)
            page.update()
        } else if firstLoad && progressStart != nil && error == nil {
            if fallbackView == nil {
                let view: NSView =
                    section == .overview
                    ? OverviewSummaryCard.placeholder(
                        for: filter, availableWidth: max(420, detail.bounds.width), store: store) : UI.spinner()
                (view as? NSProgressIndicator)?.startAnimation(nil)
                displayFallback(view)
            }
        } else if let report {
            if section == .overview {
                let view = overview ?? OverviewView(store: store, openDatePicker: openDate)
                overview = view
                retainedOverview = report
                #if CLOUD_DEVELOPMENT
                let appearing = currentPage !== view
                #endif
                displayPage(view)
                view.update(report: report, scope: scope, isActive: true)
                #if CLOUD_DEVELOPMENT
                if appearing, ProcessInfo.processInfo.arguments.contains("--cloud-sync-receipt") {
                    FileHandle.standardError.write(Data("TOKENORY_OVERVIEW_READY \(Date().timeIntervalSince1970)\n".utf8))
                }
                #endif
            } else {
                let view = records ?? RecordWorkspace(store: store, report: report, openDatePicker: openDate)
                records = view
                displayPage(view)
                view.update(report: report, active: true)
            }
        } else if let error {
            displayFallback(
                WorkspaceWarning(
                    title: L("usage.report_failed"), detail: error, action: L("action.retry"),
                    retry: { [store] in Task { await store.retryReport() } }
                ).card(width: max(320, detail.bounds.width - 44)))
        } else {
            displayPage(nil)
        }
    }
    private func setProgress(_ value: Bool, first: Bool) {
        guard value != pending else { return }
        pending = value
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            if value {
                guard self?.progressStart == nil else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.progressStart = .now
                self?.firstLoad = first
            } else if let began = self?.progressStart {
                try? await Task.sleep(until: began.advanced(by: .milliseconds(500)), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.progressStart = nil
            } else {
                return
            }
            self?.refresh()
        }
    }
    private func displayFallback(_ page: NSView) {
        displayPage(page)
        fallbackView = page
        needsLayout = true
    }
    private func displayPage(_ page: NSView?) {
        guard currentPage !== page else { return }
        // A device change can replace the overview with a loading or error view without changing tabs.
        if let overview, currentPage === overview, let report = retainedOverview {
            overview.update(report: report, scope: scope, isActive: false)
        }
        currentPage?.isHidden = true
        fallbackView?.removeFromSuperview()
        fallbackView = nil
        currentPage = page
        if let page {
            if page.superview == nil { detail.addSubview(page) }
            page.isHidden = false
            page.frame = detail.bounds
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let top = max(38, window.map { $0.frame.height - $0.contentLayoutRect.height } ?? 52)
        background.frame = bounds
        sidebar.frame = .init(x: 0, y: 0, width: sidebarWidth, height: bounds.height)
        detail.frame = .init(x: sidebarWidth, y: 0, width: max(0, bounds.width - sidebarWidth), height: bounds.height)
        handle.frame = .init(x: sidebarWidth - 4, y: 0, width: 8, height: bounds.height)
        handle.current = sidebarWidth
        handle.setAccessibilityValue(sidebarWidth)
        spacerWidth.constant = max(0, sidebarWidth - 84)
        for (index, item) in DashboardSection.allCases.enumerated() {
            tabs[item]?.frame = NSRect(x: 12, y: top + 4 + CGFloat(index) * 40, width: sidebarWidth - 24, height: 36)
        }
        indicator.frame = tabs[section]?.frame ?? .zero
        let footerCenter = bounds.height - 28
        settings.frame = .init(x: sidebarWidth - 40, y: footerCenter - 12, width: 24, height: 24)
        dot.frame = .init(x: 16, y: footerCenter - 2.5, width: 5, height: 5)
        let statusWidth = sidebarWidth - 71
        let statusHeight = min(34, ceil(status.cell?.cellSize(
            forBounds: .init(x: 0, y: 0, width: statusWidth, height: 34)).height ?? 16))
        status.frame = .init(x: 28, y: footerCenter - statusHeight / 2, width: statusWidth, height: statusHeight)
        warning.frame = .init(x: 16, y: bounds.height - 42, width: sidebarWidth - 61, height: 28)
        let area = NSRect(x: 0, y: top, width: detail.bounds.width, height: max(0, detail.bounds.height - top))
        overview?.frame = area
        turns?.frame = area
        records?.frame = .init(x: 22, y: top, width: max(0, area.width - 44), height: max(0, area.height - 22))
        if let fallbackView {
            let size = fallbackView.fittingSize
            if fallbackView is NSProgressIndicator {
                fallbackView.frame = NSRect(x: area.midX - 8, y: area.midY - 8, width: 16, height: 16)
            } else {
                fallbackView.frame = NSRect(
                    x: 22, y: top + 4, width: max(0, area.width - 44),
                    height: max(44, size.height, fallbackView.intrinsicContentSize.height))
            }
        }
    }
}
