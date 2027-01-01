// [INPUT]: Observable ledger, device scope, menu selections, host-owned subscriptions, visibility and toolbar actions.
// [OUTPUT]: Account readings expand in the existing overview document. Speed HUD opens the list or one conversation. Back to Today preserves the selected span. Sidebar collection status owns scan feedback. 32 pt mobile download sidebar entry, sidebar retry for retained conversations, centered page recovery, revision-safe first screen and language restoration, separate Conversations and Details sidebar entries, a unified native toolbar and a resizable sidebar with aligned navigation and account labels.
// [POS]: Pause on hide and retain a bounded warm viewport. A hidden child can mount the supplied chart. Only navigation is handed back to the resident process.
import AppKit
import Observation

enum DashboardSection: String, CaseIterable, Codable {
    case overview, conversations, details, turns
    var title: String { L("nav." + rawValue) }
    var icon: DesktopGlyph {
        switch self {
        case .overview: .overview
        case .conversations: .conversation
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
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshTint),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    @objc private func refreshTint() { needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
    }
    // A uniform tint needs a layer color, not a window-sized raster surface.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let opacity = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : alpha
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.withAlphaComponent(opacity).cgColor
        }
    }
}

/// Floating macOS 26+ Liquid Glass sidebar shell with 4-state fallback (clear/regular glass → sidebar material → solid).
final class FloatingSidebarShell: NSView {
    static let radius: CGFloat = 18
    let content = TopView(frame: .zero)
    private let glassView: NSView?
    private let legacyBackdrop: NSView?
    private let borderLayer = CALayer()

    init() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if #available(macOS 26, *), !reduceTransparency {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = .regular
            glass.cornerRadius = Self.radius
            glass.contentView = content
            self.glassView = glass
            self.legacyBackdrop = nil
        } else if reduceTransparency {
            let solid = DashboardTint(WorkspaceStyle.sidebarTint, alpha: 1.0)
            solid.wantsLayer = true
            solid.layer?.cornerCurve = .continuous
            solid.layer?.cornerRadius = Self.radius
            solid.layer?.masksToBounds = true
            solid.addSubview(content)
            self.glassView = nil
            self.legacyBackdrop = solid
        } else {
            let material = NSVisualEffectView(frame: .zero)
            material.material = .sidebar
            material.blendingMode = .behindWindow
            material.state = .followsWindowActiveState
            material.wantsLayer = true
            material.layer?.cornerCurve = .continuous
            material.layer?.cornerRadius = Self.radius
            material.layer?.masksToBounds = true
            material.addSubview(content)
            self.glassView = nil
            self.legacyBackdrop = material
        }
        super.init(frame: .zero)
        wantsLayer = true
        if let glassView {
            addSubview(glassView)
        } else if let legacyBackdrop {
            addSubview(legacyBackdrop)
            borderLayer.cornerCurve = .continuous
            borderLayer.cornerRadius = Self.radius
            borderLayer.borderWidth = 0.5
            layer?.addSublayer(borderLayer)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glassView?.frame = bounds
        legacyBackdrop?.frame = bounds
        content.frame = bounds
        if legacyBackdrop != nil {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            borderLayer.frame = bounds
            borderLayer.borderColor = (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)).cgColor
            CATransaction.commit()
        }
    }
}

/// Clickable relative-time status trigger at the bottom of the floating sidebar.
private final class SidebarStatusTrigger: ActionButton {
    private let dot = NSView()
    private let refreshIcon = CenteredSpinIconLayer()
    private let label = UI.label("", 11, .medium, WorkspaceStyle.subtext)
    private var fullText = ""
    private var fullWidth: CGFloat = 0
    private var compactText = ""
    private var spinning = false
    private var hovered = false
    private var area: NSTrackingArea?

    init() {
        super.init("", action: {})
        hoverBackground = false
        isBordered = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.masksToBounds = false
        dot.setAccessibilityElement(false)
        wantsLayer = true
        layer?.addSublayer(refreshIcon)
        refreshIcon.isHidden = true
        refreshIcon.setIcon(UI.line(.refresh, size: 14), size: 14, scale: NSScreen.main?.backingScaleFactor ?? 2)
        setAccessibilityIdentifier("sidebar-refresh-status")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.setAccessibilityIdentifier("sidebar-status-text")
        label.setAccessibilityElement(false)
        addSubview(dot)
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        label.textColor = WorkspaceStyle.text
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        label.textColor = WorkspaceStyle.subtext
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshIcon.updateContents(scale: window?.backingScaleFactor ?? 2)
    }

    func pause() {
        refreshIcon.setSpinning(false, key: "tokenory.refresh.spin", reduceMotion: true)
    }

    func configure(_ status: CollectionStatusPresentation) {
        if fullText != status.text {
            fullText = status.text
            label.stringValue = fullText
            fullWidth = ceil(label.intrinsicContentSize.width)
            compactText = switch status.kind {
            case .waiting: L("status.compact_waiting")
            case .scanning: L("status.compact_scanning")
            case .stopped: L("status.compact_stopped")
            case .warning, .healthy: fullText
            }
        }
        let dotColor = status.dotColor
        spinning = status.spinning
        dot.isHidden = spinning
        refreshIcon.isHidden = !spinning
        refreshIcon.setSpinning(spinning, key: "tokenory.refresh.spin",
                                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if spinning {
            refreshIcon.setTint(WorkspaceStyle.text)
        } else {
            dot.layer?.backgroundColor = dotColor.cgColor
            dot.layer?.shadowColor = dotColor.cgColor
            dot.layer?.shadowRadius = 3
            dot.layer?.shadowOpacity = 0.55
            dot.layer?.shadowOffset = .zero
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        if spinning {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            refreshIcon.position = CGPoint(x: 11, y: h / 2)
            CATransaction.commit()
            label.frame = NSRect(x: 23, y: (h - 15) / 2, width: max(0, bounds.width - 28), height: 15)
        } else {
            dot.frame = NSRect(x: 8, y: (h - 6) / 2, width: 6, height: 6)
            label.frame = NSRect(x: 20, y: (h - 15) / 2, width: max(0, bounds.width - 24), height: 15)
        }
        let value = fullWidth > label.frame.width ? compactText : fullText
        if value != label.stringValue { label.stringValue = value }
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.055).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
    }
}

private class TabButton: ActionButton {
    var titleCenter: CGFloat { isFlipped ? 19 : bounds.height - 19 }
    private let icon: DesktopSymbol
    var active = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(active ? 1 : 0)
        }
    }
    private var hover = false
    private var area: NSTrackingArea?
    convenience init(section: DashboardSection, action: @escaping () -> Void) {
        self.init(section.title, glyph: section.icon, id: section.rawValue, action: action)
    }
    init(_ label: String, glyph: DesktopGlyph, id: String, action: @escaping () -> Void) {
        icon = DesktopSymbol(glyph, size: 18)
        super.init(label, action: action)
        hoverBackground = false
        isBordered = false
        addSubview(icon)
        setAccessibilityLabel(label)
        setAccessibilityIdentifier("sidebar-" + id)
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
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 12, y: titleCenter - 9, width: 18, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        if !active && (hover || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.10 : 0.055).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
        let key = window?.isKeyWindow != false
        let alpha: CGFloat = key ? 1 : 0.78
        if icon.alphaValue != alpha { icon.alphaValue = alpha }
        let textColor = (active ? WorkspaceStyle.selectedText : WorkspaceStyle.text).withAlphaComponent(alpha)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: WorkspaceStyle.rounded(bounds.width < 136 ? 12 : 13, active ? .semibold : .medium),
            .foregroundColor: textColor,
        ]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: CGPoint(x: WorkspaceLayout.sidebarLabelX(width: bounds.width), y: floor(titleCenter - size.height / 2)), withAttributes: attrs)
    }
}

/// Persistent sidebar entry for Annual Recap. Shows a subtle orange dot between Dec 15 and Jan 15 until opened.
private final class AnnualRecapSidebarRow: TopView {
    private let defaults: UserDefaults
    private var hovering = false { didSet { needsDisplay = true } }
    private let iconView = NSImageView()
    private let caption: NSTextField
    private let captionWidth: CGFloat
    private let fullCaption: String
    private let dot = NSView()
    private let button = ActionButton("", action: {})

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let label = RecapFormat.text("年度回顾", "Annual Recap")
        let caption = UI.label(label, 12, .medium, .secondaryLabelColor)
        caption.setAccessibilityIdentifier("sidebar-recap-text")
        self.caption = caption
        self.fullCaption = label
        self.captionWidth = ceil(caption.intrinsicContentSize.width) + 4
        super.init(frame: .zero)

        button.isBordered = false
        button.hoverBackground = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier("sidebar-annual-recap")
        addSubview(button)

        iconView.image = UI.line(.calendar, size: 15)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        caption.setAccessibilityElement(false)
        addSubview(iconView, positioned: .below, relativeTo: button)
        addSubview(caption, positioned: .below, relativeTo: button)
        button.separateIcon = iconView

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = NSColor(recapHex: "#F05A28").cgColor
        dot.setAccessibilityElement(false)
        dot.isHidden = !AnnualRecapBadge.shouldShowDot(defaults: defaults)
        addSubview(dot, positioned: .below, relativeTo: button)

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
            owner: self
        ))

        button.invoke = { [weak self] in
            guard let self else { return }
            AnnualRecapBadge.markViewed(defaults: self.defaults)
            self.dot.isHidden = true
            self.needsLayout = true
            openAnnualRecap()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        caption.textColor = WorkspaceStyle.text
        iconView.contentTintColor = WorkspaceStyle.text
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        caption.textColor = .secondaryLabelColor
        iconView.contentTintColor = .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func layout() {
        super.layout()
        button.frame = bounds
        iconView.frame = NSRect(x: 9, y: bounds.midY - 7.5, width: 15, height: 15)
        // Align the visible title with the mobile row, including the text field's 2 pt inset.
        let x = iconView.frame.maxX + 3
        let width = max(0, bounds.width - x - (dot.isHidden ? 6 : 18))
        let text = width < captionWidth ? RecapFormat.text("年度回顾", "Recap") : fullCaption
        if caption.stringValue != text { caption.stringValue = text }
        let height = ceil(caption.intrinsicContentSize.height)
        caption.frame = NSRect(x: x, y: floor(bounds.midY - height / 2), width: width, height: height)
        dot.frame = NSRect(x: bounds.width - 14, y: floor(bounds.midY - 3), width: 6, height: 6)
    }
}

final class DashboardView: TopView, NSToolbarDelegate {
    // A process handoff must never carry a report, a row collection or a visual cache.
    private struct Navigation: Codable {
        let version: Int
        let section: DashboardSection
        let scope: OverviewDeviceScope
        let filter: UsageFilter
        let dateRange: String
        let recordConversation: UsageConversation?
        let turnClient: String?
        let turnModel: String?
        let conversations: ConversationStore.Navigation
        let overview: OverviewView.Restoration?
        let records: RecordWorkspace.Restoration?
        let turns: TurnsView.Restoration?
        let conversation: ConversationsView.Restoration?
    }

    func processState() -> Data? {
        let state = Navigation(
            version: 1, section: section, scope: preferredScope, filter: store.filter, dateRange: store.dateRange.rawValue,
            recordConversation: store.recordConversation, turnClient: store.turnClient, turnModel: store.turnModel,
            conversations: store.conversations.navigation, overview: savedOverview ?? overview?.restoration(),
            records: records?.restoration(cancelRequests: false) ?? savedRecords,
            turns: turns?.restoration() ?? savedTurns, conversation: conversationPage?.restoration() ?? savedConversation)
        return try? JSONEncoder().encode(state)
    }

    private func restoreNavigation(_ data: Data) {
        guard let saved = try? JSONDecoder().decode(Navigation.self, from: data), saved.version == 1,
              saved.filter.limit > 0, saved.filter.offset >= 0,
              let range = UsageDateRange(rawValue: saved.dateRange) else { return }
        section = saved.section
        restoredScope = saved.scope
        store.recordsAreActive = section == .details
        store.selectConversation(saved.recordConversation)
        // Selecting the conversation resets pagination, so restore the filter last.
        store.filter = saved.filter
        store.dateRange = range
        store.updateDateRange()
        store.turnClient = saved.turnClient
        store.turnModel = saved.turnModel
        store.conversations.restoreNavigation(saved.conversations)
        savedOverview = saved.overview
        savedRecords = saved.records
        savedTurns = saved.turns
        savedConversation = saved.conversation
    }

    private let store: UsageStore
    private let defaults: UserDefaults
    // The app delegate verifies the selected section before acknowledging an external navigation.
    private(set) var section: DashboardSection = .overview
    private var restoredScope: OverviewDeviceScope?
    private var preferredScope: OverviewDeviceScope {
        if let restoredScope { return restoredScope }
        let fallback: OverviewDeviceScope = defaults.bool(forKey: "overviewLocalOnly") ? .local : .all
        return defaults.string(forKey: "overviewDeviceScope").flatMap(OverviewDeviceScope.init(rawValue:)) ?? fallback
    }
    private var scope: OverviewDeviceScope { store.cloud.resolvedScope(preferredScope) }
    private let background = NSVisualEffectView()
    private let detail = DashboardTint(WorkspaceStyle.detailTint, alpha: 0.86)
    private let sidebarShell = FloatingSidebarShell()
    private var sidebar: TopView { sidebarShell.content }
    private let handle = SidebarHandle()
    private var sidebarWidth: CGFloat = 204
    private var tabs = [DashboardSection: TabButton]()
    private let subscriptions = SubscriptionSidebar(frame: .zero)
    private var quota: SubscriptionsView?
    private var quotaFallback: NSScrollView?
    private var inspectedProvider: String?
    var manageSubscriptions: (String?) -> Void = { (NSApp.delegate as? AppDelegate)?.showSubscriptionSettings(provider: $0) }
    var quotaLedger: SubscriptionLedger?
    private let indicator = NativeCard()
    private let annualRecapRow: AnnualRecapSidebarRow
    private let mobileDownload: MobileDownloadRow?
    private let statusTrigger = SidebarStatusTrigger()
    private let settings = ActionButton("", action: { openSettings() })
    private let warning = ActionButton("", action: {})
    private var statusTimer: Task<Void, Never>?
    var updatesStatusTime: Bool { statusTimer != nil }
    private let spacer = NSView()
    private var spacerWidth: NSLayoutConstraint!
    private var toolbar: NSToolbar?
    private var filters: DashboardFilterButton!
    private var dates: UsageDatePicker!
    private var conversation: ConversationPicker!
    private var previous: ActionButton!
    private var next: ActionButton!
    private var today: ActionButton!
    private var previousSection: DashboardSection?
    private var previousFilter: UsageFilter?
    private var previousScope: OverviewDeviceScope?
    private var remoteTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var pending = false
    private var progressStart: ContinuousClock.Instant?
    private var observation = 0
    private var retainedOverview: UsageReport?
    private var overview: OverviewView?
    private var records: RecordWorkspace?
    private var conversationPage: ConversationsView?
    private var savedOverview: OverviewView.Restoration?
    private var savedRecords: RecordWorkspace.Restoration?
    private var savedTurns: TurnsView.Restoration?
    private var savedConversation: ConversationsView.Restoration?
    private var evictionTask: Task<Void, Never>?
    private let hiddenRetention: Duration

    func openConversation(_ id: UsageConversation.ID?) {
        store.conversations.open(id)
        if section == .conversations { refresh() } else { show(.conversations) }
    }

    private var turns: TurnsView?
    private var fallbackView: NSView?
    private var warnings: [WorkspaceWarning] = []
    private var currentPage: NSView?
    private var observing = false

    init(store: UsageStore, defaults: UserDefaults = .standard, hiddenRetention: Duration = .seconds(10),
         restoring data: Data? = nil) {
        self.store = store
        self.defaults = defaults
        self.hiddenRetention = hiddenRetention
        annualRecapRow = AnnualRecapSidebarRow(defaults: defaults)
        mobileDownload = MobileDownloadRow(defaults: defaults)
        super.init(frame: .zero)
        if let data { restoreNavigation(data) }
        let width = defaults.double(forKey: "dashboard.sidebarWidth")
        sidebarWidth = width == 0 ? 204 : min(240, max(160, width))
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        addSubview(background)
        addSubview(detail)
        addSubview(sidebarShell)
        addSubview(handle)
        handle.setAccessibilityElement(true)
        handle.setAccessibilityRole(.slider)
        handle.setAccessibilityLabel(L("nav.sidebar_width"))
        handle.setAccessibilityMinValue(160)
        handle.setAccessibilityMaxValue(240)
        handle.resize = { [weak self] width in
            guard let self else { return }
            self.sidebarWidth = min(240, max(160, width))
            self.defaults.set(self.sidebarWidth, forKey: "dashboard.sidebarWidth")
            self.needsLayout = true
        }
        indicator.fill = WorkspaceStyle.sidebarSelectionFill
        indicator.strokeColor = WorkspaceStyle.sidebarSelectionStroke
        indicator.showsShadow = false
        indicator.radius = 10
        sidebar.addSubview(indicator)
        for item in DashboardSection.allCases {
            let button = TabButton(section: item) { [weak self] in
                self?.closeQuota()
                self?.show(item)
            }
            button.active = item == section
            sidebar.addSubview(button)
            tabs[item] = button
        }
        statusTrigger.invoke = { [store] in
            guard !(store.connected && store.scanInProgress) else { return }
            store.connected ? store.scan() : store.start()
        }
        settings.image = NativeImage.asset(DesktopGlyph.globalSettings.assetName, size: 18, template: false)
        settings.isBordered = false
        settings.imagePosition = .imageOnly
        settings.hoverCornerRadius = 8
        settings.setAccessibilityLabel(L("settings.title"))
        settings.toolTip = L("settings.title")
        warning.isBordered = false
        warning.alignment = .left
        warning.font = .systemFont(ofSize: 11)
        warning.image = UI.line(.alert, size: 14)
        warning.imagePosition = .imageLeading
        warning.contentTintColor = WorkspaceStyle.warning
        warning.invoke = { [weak self] in
            guard let self else { return }
            let actions = self.warnings.map { issue in
                WorkspaceWarning(title: issue.title, detail: issue.detail, action: issue.action) { [weak self] in
                    self?.warning.popup?.performClose(nil)
                    issue.retry()
                }
            }
            self.warning.present(WorkspaceWarningDetails(actions), edge: .maxY)
        }
        subscriptions.onManage = { [weak self] in self?.manageSubscriptions(nil) }
        subscriptions.onSelect = { [weak self] id, lane in
            guard let self else { return }
            if self.inspectedProvider == id, self.quota?.isReading == true { self.closeQuota() }
            else { self.openQuota(provider: id, lane: lane) }
        }
        sidebar.addSubview(subscriptions)
        sidebar.addSubview(annualRecapRow)
        if let mobileDownload { sidebar.addSubview(mobileDownload) }
        for v in [statusTrigger, settings, warning] as [NSView] { sidebar.addSubview(v) }
        spacerWidth = spacer.widthAnchor.constraint(equalToConstant: 130)
        spacerWidth.isActive = true
        spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    func changeLanguage() {
        guard let window else { return }
        let replacement = DashboardView(store: store, defaults: defaults, hiddenRetention: hiddenRetention,
                                        restoring: processState())
        let provider = inspectedProvider
        window.contentView = replacement
        if let provider { replacement.openQuota(provider: provider, lane: quota?.laneID) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            conversationPage?.pause()
            quota?.setVisible(false)
            observing = false
            observation += 1
            remoteTask?.cancel()
            reportTask?.cancel()
            progressTask?.cancel()
            evictionTask?.cancel()
            evictionTask = nil
            statusTrigger.pause()
            setStatusTimer(active: false)
            return
        }
        if toolbar == nil {
            installToolbar(window)
        }
        store.recordsAreActive = section == .details
        observing = true
        refresh()
    }

    // Only the speculative child calls this. Mount the verified local chart
    // without activating any page query or constructing an offscreen history.
    func prepareCachedOverview() {
        guard !store.dashboardIsVisible, section == .overview, currentPage == nil,
              let report = store.report, store.reportFilter == store.reportSelection,
              (savedOverview?.offset ?? 0) == 0 else { return }
        let view = OverviewView(store: store) { [weak self] in self?.dates.performClick(nil) }
        overview = view
        retainedOverview = report
        displayPage(view)
        view.prepareFirstScreen(report: report, scope: scope, restoring: savedOverview)
    }

    func prepareForDisplay() {
        guard !store.dashboardIsVisible else { return }
        store.dashboardIsVisible = true
        // An already mounted first frame can be ordered forward immediately.
        // Observation resumes its queries without blocking the click handler.
        if currentPage == nil { refresh() }
    }

    private func pauseDashboard() {
        quota?.setVisible(false)
        statusTrigger.pause()
        setStatusTimer(active: false)
        if let report = retainedOverview { overview?.update(report: report, scope: scope, isActive: false) }
        turns?.pause()
        conversationPage?.pause()
        remoteTask?.cancel()
        remoteTask = nil
        reportTask?.cancel()
        reportTask = nil
        progressTask?.cancel()
        progressTask = nil
        pending = false
        progressStart = nil
        previousFilter = nil
        guard evictionTask == nil, currentPage != nil || store.report != nil || store.activity != nil else { return }
        evictionTask = Task { [weak self, hiddenRetention] in
            do { try await Task.sleep(for: hiddenRetention) } catch { return }
            self?.releaseHiddenPages()
        }
    }

    private func releaseHiddenPages() {
        guard !store.dashboardIsVisible, window?.attachedSheet == nil else { return }
        quotaLedger?.discardReports()
        if let overview, savedOverview == nil { savedOverview = overview.restoration() }
        if let records {
            let current = records.restoration()
            if savedRecords == nil || current.filter == store.reportSelection { savedRecords = current }
        }
        if let turns { savedTurns = turns.restoration() }
        if let conversationPage { savedConversation = conversationPage.restoration() }
        // Removing only the current page leaves the other visited tabs in the view hierarchy.
        let keepViewport = currentPage === overview && overview?.retainFirstScreen() == true
        if keepViewport {
            for page in detail.subviews where page !== overview { page.removeFromSuperview() }
        } else {
            detail.subviews = []
            currentPage = nil
            retainedOverview = nil
            overview = nil
        }
        fallbackView = nil
        records = nil
        turns = nil
        conversationPage = nil
        warnings = []
        store.releaseHiddenDashboard(keepingCalendar: keepViewport)
        // Allow AppKit's autorelease pool and layer transaction to drain first.
        DispatchQueue.main.async { [weak self] in
            guard self?.store.dashboardIsVisible == false else { return }
            DispatchQueue.global(qos: .utility).async { _ = malloc_zone_pressure_relief(nil, 0) }
        }
    }

    private func setStatusTimer(active: Bool) {
        guard active != updatesStatusTime else { return }
        guard active else {
            statusTimer?.cancel()
            statusTimer = nil
            return
        }
        statusTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                self.updateSidebarStatus()
            }
        }
    }

    private func installToolbar(_ window: NSWindow) {
        filters = DashboardFilterButton(store: store) { [weak self] scope in
            self?.restoredScope = nil
            self?.defaults.set(scope.rawValue, forKey: "overviewDeviceScope")
            self?.refresh()
        }
        conversation = ConversationPicker(store: store)
        dates = UsageDatePicker(store: store)
        previous = ActionButton("") { [weak self] in self?.store.stepDateRange(.earlier) }
        next = ActionButton("") { [weak self] in self?.store.stepDateRange(.later) }
        today = ActionButton("") { [weak self] in self?.store.stepDateRange(.latest) }
        today.setAccessibilityIdentifier("dashboard-today")
        for (b, glyph, label) in [
            (previous!, DesktopLineGlyph.chevronLeft, "calendar.previous_range"),
            (next!, .chevronRight, "calendar.next_range"), (today!, .today, "calendar.back_to_today"),
        ] {
            b.image = UI.line(glyph)
            b.imagePosition = .imageOnly
            b.setAccessibilityLabel(L(label))
            b.toolTip = L(label)
        }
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
            .init("sidebar"), .init("filters"), .init("conversation"), .flexibleSpace, .init("dates"), .init("today"),
            .init("reconnect"),
        ]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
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
        case "today":
            item.view = today
            item.label = L("calendar.back_to_today")
        case "reconnect": item.view = ActionButton(L("action.reconnect"), action: store.start)
        default: return nil
        }
        return item
    }
    // A toolbar identifier is shared by retained and replacement windows.
    // Changing visibility locally avoids inserting the same item in both.
    private func showToolbarItem(_ name: String, show: Bool) {
        guard let item = toolbar?.items.first(where: { $0.itemIdentifier.rawValue == name }),
              item.isHidden == show else { return }
        item.isHidden = !show
    }

    func show(_ value: DashboardSection) {
        guard section != value else { return }
        if value != .overview { closeQuota() }
        let old = section
        section = value
        if fallbackView != nil { displayPage(nil) }
        filters.popup?.close()
        conversation.popup?.close()
        store.recordsAreActive = section == .details
        if old == .conversations { conversationPage?.pause() }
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
            pauseDashboard()
            return
        }
        evictionTask?.cancel()
        evictionTask = nil
        if let inspectedProvider, !store.subscriptions.selected.contains(inspectedProvider) { closeQuota() }
        if quotaFallback != nil { quota?.setVisible(true) }
        let blocking = WorkspaceWarning.writer(store) ?? (
            !store.connected && store.report == nil && store.needsConnection
            ? WorkspaceWarning.global(store) : nil)
        if let conflict = blocking {
            setProgress(false)
            for item in ["filters", "conversation", "dates", "today", "reconnect"] {
                showToolbarItem(item, show: false)
            }
            warnings = []
            warning.isHidden = true
            statusTrigger.isHidden = false
            updateSidebarStatus()
            displayFallback(WorkspaceRecoveryView(conflict, glyph: store.olderApp == nil ? .cache : .hudSettings))
            return
        }
        if fallbackView is WorkspaceRecoveryView { displayPage(nil) }
        let scope = self.scope
        let threads = section == .conversations
        let inspectingThread = threads && store.conversations.threadID != nil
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
            if section != .turns, !threads, changed, !first || store.connected,
                store.dashboardNeedsRefresh || filter != store.reportFilter || store.loading ||
                (store.reportIsProvisional && !allowPreview)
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
        today.isEnabled = next.isEnabled
        conversation.refresh()
        showToolbarItem("filters", show: !inspectingThread)
        showToolbarItem("conversation", show: section == .details)
        showToolbarItem("dates", show: !inspectingThread)
        showToolbarItem("today", show: !inspectingThread)
        var report: UsageReport?
        if remote, case .remote(let id) = scope {
            report = store.cloud.remote(for: filter)[id]
        } else if (allowPreview || !store.reportIsProvisional)
            && (section == .details || store.reportFilter?.conversation == nil)
        {
            report = store.report
        }
        let error = threads || (allowPreview && store.reportIsProvisional && store.reportFilter == filter) ? nil : store.reportLoadError
        let waiting = section != .turns && !threads && error == nil && (report == nil || (!remote && store.loading))
        // A retained local viewport is a visual placeholder only. Never publish
        // its old revision to the store, or use it for a different selection.
        let keepFirstScreen = waiting && report == nil && section == .overview && !remote
            && currentPage === overview && retainedOverview != nil && savedOverview != nil
            && overview?.canKeepFirstScreen(for: filter, scope: scope) == true
        setProgress(waiting && report == nil && !keepFirstScreen)
        showToolbarItem("reconnect", show: !store.connected && !store.needsConnection && error == nil)
        var issues: [WorkspaceWarning] = []
        if threads, let error = store.conversations.error, store.conversations.report != nil {
            issues.append(.init(title: L("conversation.refresh_failed"), detail: error, action: L("action.retry"),
                                retry: { [store] in store.conversations.refreshPage() }))
        }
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
            !(store.needsConnection && section != .turns && !store.connected && error == store.error)
        {
            issues.append(issue)
        }
        warnings = issues
        warning.title = issues.first?.title ?? ""
        warning.isHidden = issues.isEmpty
        statusTrigger.isHidden = !issues.isEmpty
        updateSidebarStatus()
        if keepFirstScreen { return }
        let openDate: () -> Void = { [weak self] in self?.dates.performClick(nil) }
        if threads {
            let page = conversationPage ?? ConversationsView(store: store, restoring: savedConversation)
            savedConversation = nil
            conversationPage = page
            displayPage(page)
            page.activate(filter: filter)
        } else if section == .turns {
            let page = turns ?? TurnsView(store: store, restoring: savedTurns, openDatePicker: openDate)
            savedTurns = nil
            turns = page
            displayPage(page)
            page.update()
        } else if error == nil && (progressStart != nil || (waiting && report == nil && (store.dashboardNeedsRefresh || fallbackView != nil))) {
            if fallbackView == nil {
                let view: NSView =
                    section == .overview
                    ? OverviewSummaryCard.placeholder(
                        for: filter, availableWidth: max(420, bounds.width - sidebarWidth), store: store) : UI.spinner()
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
                // A cold process can receive the combined preview before its
                // selected Mac or the requested filter has finished loading.
                view.update(report: report, scope: scope, isActive: true, restoring: savedOverview)
                if (scope == preferredScope || savedOverview?.scope != preferredScope),
                   remote || store.reportFilter == filter {
                    savedOverview = nil
                }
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
                if let savedRecords, store.reportFilter == filter {
                    view.restore(savedRecords)
                    self.savedRecords = nil
                }
            }
        } else if let error {
            let issue = WorkspaceWarning(
                title: L(section == .details ? "recovery.records" : "usage.report_failed"), detail: error, action: L("action.retry"),
                retry: { [store] in Task { await store.retryReport() } })
            displayFallback(WorkspaceRecoveryView(issue, glyph: section == .details ? .records : .overview))
        } else {
            displayPage(nil)
        }
    }
    private func updateSidebarStatus() {
        if store.dashboardIsVisible, !DashboardConnection.isChild {
            subscriptions.update(from: store.subscriptions, now: .now)
        }
        guard store.dashboardIsVisible, !statusTrigger.isHidden else {
            statusTrigger.pause()
            setStatusTimer(active: store.dashboardIsVisible && subscriptions.hasReading)
            return
        }
        let status = CollectionStatusPresentation(
            store: store, healthy: WorkspaceStyle.outputTokens, warning: WorkspaceStyle.fastUsage, stopped: WorkspaceStyle.costColor)
        statusTrigger.configure(status)
        statusTrigger.setAccessibilityLabel(status.accessibilityLabel)
        statusTrigger.toolTip = status.toolTip
        setStatusTimer(active: status.showsRelativeTime || subscriptions.hasReading)
    }

    private func setProgress(_ value: Bool) {
        guard value != pending else { return }
        pending = value
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            if value {
                guard self?.progressStart == nil else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.progressStart = .now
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
    func openQuota(provider: String, lane: String? = nil) {
        guard store.subscriptions.selected.contains(provider) else { manageSubscriptions(nil); return }
        if section != .overview { show(.overview) }
        inspectedProvider = provider
        subscriptions.select(provider)
        let ledger = quotaLedger ?? SubscriptionLedger(usage: store)
        quotaLedger = ledger
        let panel = quota ?? SubscriptionsView(usage: store, ledger: ledger)
        quota = panel
        panel.onClose = { [weak self] in self?.closeQuota() }
        panel.onSettings = { [weak self] in self?.manageSubscriptions(self?.inspectedProvider) }
        panel.onResize = { [weak self] in self?.overview?.quotaResized() }
        panel.select(provider, lane: lane)
        placeQuota(reveal: true)
    }

    private func closeQuota() {
        guard let panel = quota else { return }
        subscriptions.select(nil)
        inspectedProvider = nil
        panel.setVisible(false)
        quota = nil
        placeQuota()
    }

    // When a ledger has no usable report, the same account card is still
    // available; restoring the overview moves it back into the chart's document.
    private func placeQuota(reveal: Bool = false) {
        if let overview, currentPage === overview {
            quotaFallback?.documentView = nil
            quotaFallback?.removeFromSuperview()
            quotaFallback = nil
            overview.presentQuota(quota, reveal: reveal)
        } else if let quota {
            overview?.presentQuota(nil)
            let scroll = quotaFallback ?? NSScrollView()
            quotaFallback = scroll
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.frame = pageFrame(for: scroll)
            if scroll.superview == nil { detail.addSubview(scroll) }
            if scroll.documentView !== quota { scroll.documentView = quota }
            if reveal { scroll.restorePosition(.zero) }
            currentPage?.isHidden = true
            quota.fit(width: scroll.contentSize.width)
            quota.setVisible(store.dashboardIsVisible)
        } else {
            overview?.presentQuota(nil)
            quotaFallback?.removeFromSuperview()
            quotaFallback = nil
            currentPage?.isHidden = false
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
            page.frame = pageFrame(for: page)
            if page.superview == nil { detail.addSubview(page) }
            page.isHidden = false
            // A retained overview may have missed a resize. Resolve its width before update rebuilds the report.
            if page === overview { page.layoutSubtreeIfNeeded() }
        }
        if quota != nil { placeQuota() }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        background.frame = bounds
        detail.frame = bounds
        let shellInset: CGFloat = 10
        let shellWidth = max(140, sidebarWidth - shellInset - 4)
        let shellHeight = max(0, bounds.height - shellInset * 2)
        sidebarShell.frame = NSRect(x: shellInset, y: shellInset, width: shellWidth, height: shellHeight)
        handle.frame = .init(x: sidebarWidth - 4, y: 0, width: 8, height: bounds.height)
        handle.current = sidebarWidth
        handle.setAccessibilityValue(sidebarWidth)
        spacerWidth.constant = max(0, sidebarWidth - 74)

        let navTop = max(48, toolbarHeight - shellInset + 8)
        let tabInset: CGFloat = 8
        for (index, item) in DashboardSection.allCases.enumerated() {
            tabs[item]?.frame = NSRect(x: tabInset, y: navTop + CGFloat(index) * 42, width: shellWidth - tabInset * 2, height: 38)
        }
        indicator.frame = tabs[section]?.frame ?? .zero

        let footerY = shellHeight - 38
        let mobileVisible = mobileDownload != nil && mobileDownload?.isHidden == false
        mobileDownload?.frame = NSRect(x: tabInset + 2, y: footerY - 36, width: shellWidth - 18, height: 32)
        let recapY = mobileVisible ? footerY - 70 : footerY - 36
        let quotaY = navTop + CGFloat(tabs.count) * 42 + 14
        subscriptions.frame = NSRect(x: tabInset, y: quotaY, width: shellWidth - tabInset * 2,
                                     height: max(0, recapY - quotaY - 12))
        annualRecapRow.frame = NSRect(x: tabInset + 2, y: recapY, width: shellWidth - 18, height: 32)
        settings.frame = NSRect(x: shellWidth - 36, y: footerY + 1, width: 28, height: 28)
        statusTrigger.frame = NSRect(x: tabInset, y: footerY + 2, width: max(40, shellWidth - 48), height: 26)
        warning.frame = NSRect(x: tabInset + 2, y: footerY + 1, width: max(40, shellWidth - 48), height: 28)

        if let fallback = quotaFallback, let quota {
            let area = pageFrame(for: fallback)
            fallback.frame = area
            quota.fit(width: fallback.contentSize.width)
        }
        if let currentPage { currentPage.frame = pageFrame(for: currentPage) }
    }

    private var toolbarHeight: CGFloat {
        max(38, window.map { $0.frame.height - $0.contentLayoutRect.height } ?? 52)
    }

    private func pageFrame(for page: NSView) -> NSRect {
        let top = toolbarHeight
        let area = NSRect(x: sidebarWidth, y: top, width: max(0, bounds.width - sidebarWidth), height: max(0, bounds.height - top))
        if page === quotaFallback { return area.insetBy(dx: 22, dy: 4) }
        if page === overview || page === turns || page is WorkspaceRecoveryView { return area }
        if page is NSProgressIndicator {
            return NSRect(x: area.midX - 8, y: area.midY - 8, width: 16, height: 16)
        }
        let insetWidth = max(0, area.width - 44)
        if page === records || page === conversationPage {
            return NSRect(x: area.minX + 22, y: top, width: insetWidth, height: max(0, area.height - 22))
        }
        return NSRect(x: area.minX + 22, y: top + 4, width: insetWidth,
                      height: max(44, page.fittingSize.height, page.intrinsicContentSize.height))
    }
}
