// [INPUT]: Today-only usage, weighted turn speed, collection state and persisted HUD visibility.
// [OUTPUT]: A compact native glass panel with matched readings, scrollable diagnostics and fixed actions.
// [POS]: Status item lifecycle and native menu content. The global store owns clock and timezone changes.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

@MainActor
final class MenuBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let store: UsageStore
    private var panel: MenuBarPanel?
    private var menu: MenuBarView?
    private var outsideClick: Any?
    private var localEvent: Any?

    init(store: UsageStore) {
        self.store = store
        super.init()
        if let button = item.button {
            button.image = NativeImage.asset("MenuBarIcon", size: 18, template: false)
            button.setAccessibilityLabel("Tokenory")
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(close),
                                                            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(close),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func toggle() {
        if panel != nil { close() } else { show() }
    }

    func show() {
        guard panel == nil, let button = item.button, let anchor = button.window,
              let screen = anchor.screen ?? NSScreen.main else { return }
        let content = MenuBarView(store: store)
        content.dismiss = { [weak self] in self?.close() }
        content.beginPresentation()
        let size = content.fittingSize
        let itemRect = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        let x = min(max(screen.frame.minX + 6, itemRect.midX - size.width / 2), screen.frame.maxX - size.width - 6)
        let origin = NSPoint(x: round(x), y: itemRect.minY - size.height - 5)
        let panel = MenuBarPanel(contentRect: NSRect(origin: origin, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = .init("menu-bar")
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        let surface = MenuBarSurface(content: content)
        panel.hasShadow = !surface.usesGlass
        panel.contentView = surface
        self.menu = content
        self.panel = panel
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            guard let self, !self.containsScreenPoint(NSEvent.mouseLocation) else { return }
            self.close()
        }
        localEvent = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard self.menu?.showingWarning != true else { return event }
                let command = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
                if event.keyCode == 53 || (command && event.charactersIgnoringModifiers == "w") {
                    self.close()
                    return nil
                }
                if command, self.menu?.performKeyEquivalent(with: event) == true { return nil }
            } else if event.window !== self.panel, event.window !== self.item.button?.window,
                      event.window !== self.menu?.warningWindow {
                self.close()
            }
            return event
        }
    }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        panel?.frame.contains(point) == true
            || item.button?.window?.frame.contains(point) == true
            || menu?.warningWindow?.frame.contains(point) == true
    }

    @objc func close() {
        guard let panel else { return }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        if let localEvent { NSEvent.removeMonitor(localEvent) }
        outsideClick = nil
        localEvent = nil
        menu?.endPresentation()
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        menu = nil
        item.button?.highlight(false)
    }
}

/// One continuous shell for the readings and controls. Keep material selection here so
/// the menu content has the same geometry and input handling on all supported releases.
final class MenuBarSurface: NSView {
    private static let radius: CGFloat = 22
    let usesGlass: Bool
    private let stroke: NSView?

    init(content: NSView, reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
         increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) {
        let bounds = content.bounds
        if #available(macOS 26, *), !reduceTransparency {
            usesGlass = true
        } else {
            usesGlass = false
        }
        let line = (!usesGlass || increaseContrast) ? Edge(increased: increaseContrast || reduceTransparency) : nil
        stroke = line
        super.init(frame: bounds)
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26, *), usesGlass {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.cornerRadius = Self.radius
            content.translatesAutoresizingMaskIntoConstraints = false
            glass.contentView = content.sized(bounds.width, bounds.height)
            glass.pin(to: self)
        } else {
            let backdrop: NSView
            if reduceTransparency {
                let solid = NSBox(frame: bounds)
                solid.boxType = .custom
                solid.borderType = .noBorder
                solid.contentViewMargins = .zero
                solid.fillColor = NSColor(light: 0xF8F8FA, dark: 0x19191B)
                backdrop = solid
            } else {
                let material = NSVisualEffectView(frame: bounds)
                material.material = .menu
                material.state = .active
                material.blendingMode = .behindWindow
                backdrop = material
            }
            backdrop.autoresizingMask = [.width, .height]
            backdrop.wantsLayer = true
            backdrop.layer?.cornerCurve = .continuous
            backdrop.layer?.cornerRadius = Self.radius
            backdrop.layer?.masksToBounds = true
            backdrop.addSubview(content)
            addSubview(backdrop)
        }
        if let line {
            line.frame = bounds
            line.autoresizingMask = [.width, .height]
            addSubview(line)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        stroke?.needsDisplay = true
    }

    private final class Edge: NSView {
        private let increased: Bool

        init(increased: Bool) {
            self.increased = increased
            super.init(frame: .zero)
            setAccessibilityElement(false)
            wantsLayer = true
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let opacity = increased ? 0.30 : (dark ? 0.24 : 0.12)
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = MenuBarSurface.radius
            layer?.borderWidth = 0.5
            layer?.borderColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(opacity).cgColor
        }
    }
}

private final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class MenuHairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let opacity = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.30 : 0.10
        NSColor.labelColor.withAlphaComponent(opacity).setFill()
        bounds.fill()
    }
}

private enum MenuInk {
    static let secondary = NSColor(light: 0x4F4F55, dark: 0xBEBEC7)
}

@MainActor
final class MenuBarView: TopView {
    private let store: UsageStore
    private let hud: HUDPreferences
    private let viewport = NSScrollView()
    private let readings = TopView(frame: .zero)
    private let heading = UI.label("", 13, .bold)
    private let brand = UI.label("Tokenory", 11, .regular, MenuInk.secondary)
    private let divider = MenuHairline()
    private let dot = NSView()
    private let status = UI.label("", 11, .regular, MenuInk.secondary)
    private let progress = UI.spinner()
    private let refreshButton = MenuAction(glyph: .refresh)
    private let warning = MenuAction(glyph: .alert)
    private let hudButton = MenuAction()
    private let stats = MenuAction()
    private let settings = MenuAction(glyph: .settings, size: 18)
    private let quit = MenuAction(glyph: .power, size: 18)
    private var observationID = 0
    private var displayedReadings: DisplayedReadings?
    private var presenting = false
    private var refreshTask: Task<Void, Never>?
    private var retrying = false
    var dismiss: () -> Void = {}
    var showingWarning: Bool { warning.popup?.isShown == true }
    var warningWindow: NSWindow? { warning.popup?.contentViewController?.view.window }
    override var fittingSize: NSSize { frame.size }
    override var intrinsicContentSize: NSSize { frame.size }

    init(store: UsageStore, hud: HUDPreferences = .shared) {
        self.store = store
        self.hud = hud
        super.init(frame: NSRect(origin: .zero, size: Self.size(for: store.today)))
        wantsLayer = true
        for view in [heading, brand, viewport, divider, dot, status, refreshButton, progress, warning, hudButton, stats, settings, quit] as [NSView] {
            addSubview(view)
        }
        brand.alignment = .right
        viewport.drawsBackground = false
        viewport.automaticallyAdjustsContentInsets = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.scrollerStyle = .overlay
        viewport.documentView = readings
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.setAccessibilityElement(false)
        status.lineBreakMode = .byTruncatingTail
        warning.contentTintColor = WorkspaceStyle.warning
        hudButton.invoke = { [weak self] in self?.hud.enabled.toggle() }
        refreshButton.invoke = { [store] in store.connected ? store.scan() : store.start() }
        warning.invoke = { [weak self] in self?.openWarning() }
        stats.invoke = { [weak self] in self?.dismiss(); openDashboard() }
        stats.keyEquivalent = "o"
        settings.invoke = { [weak self] in self?.dismiss(); openSettings() }
        settings.keyEquivalent = ","
        quit.invoke = { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        for button in [stats, settings, quit] { button.keyEquivalentModifierMask = .command }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .init("TokenoryLanguageChanged"), object: nil)
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // The initial report determines the viewport. Subsequent reports may scroll, but
    // cannot move Scan, Show HUD or the bottom actions while the menu is open.
    private static func size(for report: LiveUsage?) -> NSSize {
        let rows = min(6, report?.clients.count ?? 3)
        let notes = ((report?.summary.partialDays ?? 0) > 0 ? 1 : 0) + ((report?.summary.unpricedTokens ?? 0) > 0 ? 1 : 0)
        let list = rows == 0 ? 0 : 20 + 34 * rows
        return NSSize(width: 400, height: 221 + 54 + CGFloat(list + 26 * notes))
    }

    func beginPresentation() {
        presenting = true
        setFrameSize(Self.size(for: store.today))
        invalidateIntrinsicContentSize()
        viewport.contentView.scroll(to: .zero)
        refresh()
        refreshTask?.cancel()
        refreshTask = Task { [store] in await store.refreshToday() }
    }

    func endPresentation() {
        presenting = false
        observationID += 1
        refreshTask?.cancel()
        refreshTask = nil
        warning.popup?.close()
        progress.stopAnimation(nil)
    }

    @objc func refresh() {
        observationID += 1
        let id = observationID
        if presenting {
            withObservationTracking {
                render()
            } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self, self.observationID == id else { return }
                    self.refresh()
                }
            }
        } else {
            render()
        }
    }

    private func render() {
        let footerY = bounds.height - 149
        heading.stringValue = L("range.today")
        heading.frame = NSRect(x: 18, y: 20, width: 226, height: 17)
        brand.frame = NSRect(x: 275, y: 21, width: 107, height: 17)
        viewport.frame = NSRect(x: 20, y: 54, width: 360, height: footerY - 72)
        updateReadings()
        divider.frame = NSRect(x: 20, y: footerY + 0.5, width: 360, height: 0.5)
        let scanning = store.connected && store.scanInProgress
        dot.frame = NSRect(x: 20, y: footerY + 28, width: 6, height: 6)
        let color = !store.connected ? NSColor.systemRed : scanning ? .systemOrange : .systemGreen
        if dot.layer?.backgroundColor != color.cgColor {
            if dot.window != nil { UI.fade(dot, duration: 0.15) }
            dot.layer?.backgroundColor = color.cgColor
        }
        status.stringValue = LF("menu.collection_status", scanning ? L("status.scanning") : store.statusText)
        let stopped = !store.connected && store.error != nil
        warning.isHidden = store.today == nil || !(stopped || store.todayUsageError != nil)
        if warning.isHidden { warning.popup?.close() }
        warning.setAccessibilityLabel(L(stopped ? "status.stopped" : "usage.report_failed"))
        warning.setAccessibilityIdentifier("workspace-warning")
        warning.toolTip = L(stopped ? "status.stopped" : "usage.report_failed")
        warning.frame = NSRect(x: 325, y: footerY + 19, width: 24, height: 24)
        status.frame = NSRect(x: 31, y: footerY + 24, width: warning.isHidden ? 319 : 289, height: 15)
        refreshButton.frame = NSRect(x: 356, y: footerY + 19, width: 24, height: 24)
        refreshButton.setAccessibilityLabel(L(store.connected ? "action.scan" : "action.reconnect"))
        refreshButton.isHidden = scanning
        progress.frame = NSRect(x: 360, y: footerY + 23, width: 16, height: 16)
        progress.setAccessibilityLabel(L("status.scanning"))
        if scanning { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        hudButton.frame = NSRect(x: 14, y: footerY + 59, width: 372, height: 28)
        let title = L("hud.show")
        if hudButton.title != title {
            hudButton.title = title
            hudButton.needsLayout = true
        }
        hudButton.checked = hud.enabled
        stats.title = L("action.open_stats")
        stats.frame = NSRect(x: 14, y: footerY + 102, width: min(295, stats.titleWidth + 12), height: 28)
        settings.frame = NSRect(x: 322, y: footerY + 102, width: 28, height: 28)
        settings.setAccessibilityLabel(L("settings.title"))
        quit.frame = NSRect(x: 352, y: footerY + 102, width: 28, height: 28)
        quit.setAccessibilityLabel(L("action.quit"))
    }

    // A scan-status or HUD toggle should leave the report and its scroll position alone.
    private struct DisplayedReadings: Equatable {
        struct Client: Equatable {
            let key: String
            let tokens: Int64
        }
        let language = Localization.identifier
        let tokens: Int64
        let cost: Double?
        let speed: Double?
        let partialDays: Int64?
        let unpriced: Int64
        let clients: [Client]

        init(_ report: LiveUsage, _ turns: TurnPresentation?) {
            tokens = report.summary.tokens
            cost = report.summary.knownEstimatedCostUsd
            speed = turns?.averageSpeed
            partialDays = report.summary.partialDays
            unpriced = report.summary.unpricedTokens
            clients = report.clients.map { Client(key: $0.key, tokens: $0.summary.tokens) }
        }
    }

    private func updateReadings() {
        let current = store.today.map { DisplayedReadings($0, store.todayTurns) }
        if current != nil, current == displayedReadings { return }
        displayedReadings = current
        let offset = viewport.contentView.bounds.origin.y
        readings.subviews = []
        var y: CGFloat = 0
        if let report = store.today {
            let summary = MenuBarSummary(summary: report.summary, turns: store.todayTurns)
            readings.addSubview(summary)
            y = summary.frame.height
            if !report.clients.isEmpty {
                let rule = MenuHairline()
                rule.frame = NSRect(x: 0, y: y + 18.5, width: 360, height: 0.5)
                readings.addSubview(rule)
                y += 37
                for group in report.clients {
                    let icon = BrandIcon(name: group.key, kind: .tool)
                    if icon.image?.isTemplate == true { icon.contentTintColor = .labelColor }
                    icon.frame.origin = NSPoint(x: 0, y: y + 1)
                    readings.addSubview(icon)
                    let label = UI.label(clientName(group.key))
                    let value = UI.label(compactTokens(group.summary.tokens), 13, .regular, MenuInk.secondary)
                    value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                    let width = min(220, ceil(value.intrinsicContentSize.width) + 4)
                    label.frame = NSRect(x: 18, y: y, width: 336 - width, height: 17)
                    value.alignment = .right
                    value.frame = NSRect(x: 362 - width, y: y, width: width, height: 17)
                    readings.addSubview(label)
                    readings.addSubview(value)
                    y += 34
                }
                y -= 17
            }
        } else if let issue {
            let box = diagnostic(issue)
            readings.addSubview(box)
            y = box.frame.height
        } else {
            let loading = UI.spinner()
            loading.frame = NSRect(x: 0, y: 20, width: 16, height: 16)
            loading.startAnimation(nil)
            readings.addSubview(loading)
            let text = UI.label(L("usage.loading"))
            text.frame = NSRect(x: 21, y: 20, width: 335, height: 17)
            readings.addSubview(text)
            y = 54
        }
        readings.setFrameSize(NSSize(width: 360, height: max(viewport.bounds.height, y)))
        viewport.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(offset, y - viewport.bounds.height))))
        viewport.reflectScrolledClipView(viewport.contentView)
    }

    private struct Issue {
        let title: String
        let detail: String
        let button: String
        let action: () -> Void
    }

    private var issue: Issue? {
        if !store.connected, let error = store.error {
            switch store.errorAction {
            case .acknowledge:
                return Issue(title: L("error.operation"), detail: error, button: L("action.got_it"), action: store.dismissError)
            case .refresh:
                return Issue(title: L("error.refresh_failed"), detail: error, button: L("action.refresh"), action: store.scan)
            default:
                return Issue(title: L("status.stopped"), detail: error, button: L("action.reconnect"), action: store.start)
            }
        }
        guard let error = store.todayUsageError else { return nil }
        return Issue(title: L("usage.report_failed"), detail: error, button: L("action.retry")) { [weak self] in
            guard let self, !retrying else { return }
            retrying = true
            refresh()
            refreshTask?.cancel()
            refreshTask = Task { [weak self, store] in
                await store.refreshToday()
                self?.retrying = false
                self?.refresh()
            }
        }
    }

    private func diagnostic(_ issue: Issue) -> NSView {
        let box = NativeCard()
        box.fill = WorkspaceStyle.warningSurface
        let title = UI.label(issue.title, 13, .semibold, WorkspaceStyle.warning, wrap: true)
        let action = ActionButton(issue.button) { [weak self] in
            self?.warning.popup?.close()
            issue.action()
        }
        action.isEnabled = !retrying
        if retrying {
            action.setAccessibilityLabel(issue.button)
            action.title = ""
            let spinner = UI.spinner()
            spinner.frame.origin = NSPoint(x: action.bounds.midX - spinner.frame.width / 2,
                                           y: action.bounds.midY - spinner.frame.height / 2)
            action.addSubview(spinner)
            spinner.startAnimation(nil)
        }
        let detail = UI.label(issue.detail, 12, .regular, .secondaryLabelColor, wrap: true)
        detail.isSelectable = true
        let labelWidth = 320 - action.frame.width
        let titleHeight = title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 1000)).height ?? 18
        let detailHeight = detail.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 100_000)).height ?? 16
        title.frame = NSRect(x: 12, y: 12, width: labelWidth, height: titleHeight)
        detail.frame = NSRect(x: 12, y: title.frame.maxY + 4, width: labelWidth, height: detailHeight)
        action.frame.origin = NSPoint(x: 348 - action.frame.width, y: 10)
        box.addSubview(title)
        box.addSubview(detail)
        box.addSubview(action)
        box.setFrameSize(NSSize(width: 360, height: max(detail.frame.maxY, action.frame.maxY) + 12))
        return box
    }

    private func openWarning() {
        guard let issue else { return }
        let box = diagnostic(issue)
        let host = TopView(frame: NSRect(x: 0, y: 0, width: 376, height: min(320, box.frame.height) + 16))
        let scroll = NSScrollView(frame: host.bounds.insetBy(dx: 8, dy: 8))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = box
        host.addSubview(scroll)
        warning.present(host, size: host.frame.size, edge: .minX)
    }
}

private final class MenuAction: ActionButton {
    private var area: NSTrackingArea?
    private var hovered = false
    private let checkmark = DesktopLineSymbol(.check, size: 14)
    var checked: Bool = false {
        didSet {
            guard checked != oldValue else { return }
            setAccessibilitySelected(checked)
            checkmark.alphaValue = checked ? 1 : 0
            UI.fade(checkmark, duration: 0.15)
        }
    }
    var titleWidth: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)
    }

    init(glyph: DesktopLineGlyph? = nil, size: CGFloat = 16) {
        super.init("", action: {})
        isBordered = false
        focusRingType = .none
        font = .systemFont(ofSize: 13)
        contentTintColor = .labelColor
        checkmark.contentTintColor = .labelColor
        if let glyph {
            image = NativeImage.asset(glyph.assetName, size: size, template: true)
            imagePosition = .imageOnly
        } else {
            checkmark.alphaValue = 0
            addSubview(checkmark)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func layout() {
        super.layout()
        if image == nil { checkmark.frame.origin = NSPoint(x: 12 + titleWidth, y: (bounds.height - 14) / 2) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.1 : 0.045).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        if image != nil {
            super.draw(dirtyRect)
        } else {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: 6, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
    }
}

/// Pick one font for the three columns. Keep both the title and the unit at the
/// supporting text size even when a long, localized reading needs to scroll.
@MainActor
final class MenuBarSummary: TopView {
    private(set) var readingSize: CGFloat = 15
    private static let available: CGFloat = 360
    private static let gap: CGFloat = 14

    init(summary: UsageSummary, turns: TurnPresentation?) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.available, height: 54))
        let titles = [L("usage.tokens"), L("menubar.cost"), L("menubar.speed")]
        let values = [compactTokens(summary.tokens), usd(summary.knownEstimatedCostUsd), TurnFormat.number(turns?.averageSpeed)]
        let support = NSFont.systemFont(ofSize: 11)
        let unit = NSAttributedString(string: turns?.averageSpeed == nil ? "" : " tokens/s",
                                      attributes: [.font: support, .foregroundColor: MenuInk.secondary])
        var widths: [CGFloat] = []
        let space = Self.available - 2 * Self.gap
        for size: CGFloat in [25, 21, 18, 15] {
            let font = DisplayNumberFont.native(size: size)
            readingSize = size
            widths = values.indices.map { index in
                let title = (titles[index] as NSString).size(withAttributes: [.font: support]).width
                let number = (values[index] as NSString).size(withAttributes: [.font: font]).width
                return ceil(max(title, number + (index == 2 ? unit.size().width : 0)))
            }
            if widths.reduce(0, +) <= space { break }
        }
        // Fit long metrics first, distributing the remaining space evenly.
        var remaining = space
        let order = widths.indices.sorted { widths[$0] > widths[$1] }
        for (rank, i) in order.enumerated() {
            widths[i] = max(widths[i], remaining / CGFloat(order.count - rank))
            remaining -= widths[i]
        }
        let total = widths.reduce(0, +) + 2 * Self.gap
        let font = DisplayNumberFont.native(size: readingSize)
        let valueHeight = ceil(("0" as NSString).size(withAttributes: [.font: font]).height)
        let columns = TopView(frame: NSRect(x: 0, y: 0, width: total, height: 20 + valueHeight))
        var x: CGFloat = 0
        for i in titles.indices {
            let title = UI.label(titles[i], 11, .regular, MenuInk.secondary)
            title.frame = NSRect(x: x - 2, y: 0, width: widths[i] + 4, height: 15)
            title.setAccessibilityElement(false)
            let value = UI.label("")
            let text = NSMutableAttributedString(string: values[i], attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            if i == 2 { text.append(unit) }
            value.attributedStringValue = text
            value.setAccessibilityLabel(titles[i])
            value.lineBreakMode = .byClipping
            value.frame = NSRect(x: x - 2, y: 20, width: widths[i] + 4, height: valueHeight)
            columns.addSubview(title)
            columns.addSubview(value)
            x += widths[i] + Self.gap
        }
        setFrameSize(NSSize(width: Self.available, height: columns.frame.height))
        if total > Self.available + 0.1 {
            let scroll = NSScrollView(frame: bounds)
            scroll.drawsBackground = false
            scroll.horizontalScrollElasticity = .automatic
            scroll.documentView = columns
            addSubview(scroll)
        } else { addSubview(columns) }
        if let count = summary.partialDays, count > 0 { note(.partialDay, LF("usage.partial_days", count)) }
        if summary.unpricedTokens > 0 { note(.unpriced, LF("usage.unpriced", compactTokens(summary.unpricedTokens))) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func note(_ glyph: DesktopLineGlyph, _ text: String) {
        let icon = DesktopLineSymbol(glyph, size: 12)
        icon.contentTintColor = MenuInk.secondary
        icon.frame.origin = NSPoint(x: 0, y: bounds.height + 13)
        let label = UI.label(text, 11, .regular, MenuInk.secondary)
        label.frame = NSRect(x: 16, y: bounds.height + 12, width: bounds.width - 14, height: 15)
        setFrameSize(NSSize(width: bounds.width, height: bounds.height + 26))
        addSubview(icon)
        addSubview(label)
    }
}
