// [INPUT]: Menu icon, today’s usage and speed, subscription readings started by the host, active conversations, collection, Sparkle and HUD.
// [OUTPUT]: Today's tools and midnight-based quota comparisons, updated in place as account or ledger data arrives.
// [POS]: Status item lifecycle and native menu content. The global store owns clock and timezone changes.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Combine
import Observation
import QuartzCore

enum MenuBarIconStyle: String, CaseIterable {
    case color, monochrome, hidden

    private static let key = "menuBarIconStyle"
    static let didChange = Notification.Name("TokenoryMenuBarIconStyleChanged")
    var title: String { L("menubar.icon." + rawValue) }

    static func current(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .color
    }

    @MainActor func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: defaults)
    }

    @MainActor var image: NSImage? {
        switch self {
        case .color: NativeImage.asset("MenuBarIcon", size: 18, template: false)
        case .monochrome: NativeImage.asset("MenuBarIconTemplate", size: 18, template: true)
        case .hidden: nil
        }
    }
}

@MainActor
final class MenuBarController: NSObject {
    private(set) var item: NSStatusItem?
    private let defaults: UserDefaults
    private let store: UsageStore
    private var panel: MenuBarPanel?
    private var opening: Task<Void, Never>?
    private var menu: MenuBarView?
    private var outsideClick: Any?
    private var localEvent: Any?

    init(store: UsageStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        super.init()
        applyIconStyle()
        NotificationCenter.default.addObserver(self, selector: #selector(applyIconStyle),
                                               name: MenuBarIconStyle.didChange, object: defaults)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(close),
                                                            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(close),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func applyIconStyle() {
        guard let image = MenuBarIconStyle.current(in: defaults).image else {
            close()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        // Only tighten the layout bounds. A 14 pt button would clip the 18 pt artwork.
        image.alignmentRect = NSRect(origin: .zero, size: image.size).insetBy(dx: 2, dy: 0)
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        guard let button = item?.button else { return }
        button.imagePosition = .imageOnly
        button.image = image
        button.setAccessibilityLabel("Tokenory")
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    @objc private func toggle() {
        if panel != nil || opening != nil { close() } else { show() }
    }

    func show() {
        guard item != nil, panel == nil, opening == nil else { return }
        // Wait briefly for the initial row count. Late changes resize the open panel.
        item?.button?.highlight(true)
        opening = Task { [weak self, store] in
            guard !Task.isCancelled else { return }
            await store.conversations.prepareMenu()
            guard !Task.isCancelled else { return }
            self?.presentMenu()
        }
        Task { [weak self, opening] in
            try? await Task.sleep(for: .milliseconds(60))
            guard opening?.isCancelled == false else { return }
            self?.presentMenu()
        }
    }

    private func presentMenu() {
        opening?.cancel()
        opening = nil
        guard panel == nil, let button = item?.button, let anchor = button.window,
              let screen = anchor.screen ?? NSScreen.main else { close(); return }
        let content = MenuBarView(store: store)
        content.dismiss = { [weak self] in self?.close() }
        let itemRect = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        content.beginPresentation(maximumHeight: floor(itemRect.minY - screen.visibleFrame.minY - 11))
        let size = content.fittingSize
        let x = min(max(screen.frame.minX + 6, itemRect.midX - size.width / 2), screen.frame.maxX - size.width - 6)
        let origin = NSPoint(x: round(x), y: itemRect.minY - size.height - 5)
        let panel = MenuBarPanel(contentRect: NSRect(origin: origin, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = .init("menu-bar")
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        let surface = MenuBarSurface(content: content)
        panel.hasShadow = !surface.usesGlass
        panel.contentView = surface
        panel.invalidateShadow()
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
                if event.keyCode == 53, self.menu?.collapseWarning() == true { return nil }
                let command = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
                if event.keyCode == 53 || (command && event.charactersIgnoringModifiers == "w") {
                    self.close()
                    return nil
                }
                if command, self.menu?.performKeyEquivalent(with: event) == true { return nil }
            } else if event.window !== self.panel, event.window !== self.item?.button?.window {
                self.close()
            }
            return event
        }
    }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        panel?.frame.contains(point) == true
            || item?.button?.window?.frame.contains(point) == true
    }

    @objc func close() {
        opening?.cancel()
        opening = nil
        item?.button?.highlight(false)
        store.conversations.setMenuVisible(false)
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
        item?.button?.highlight(false)
    }
}

/// Configurable top-to-bottom dark feather curve layered over native Liquid Glass (Liquid-Glass-Design-Spec §2.4).
struct MenuBarGlassFeather: Equatable {
    var startOpacity: CGFloat
    var floorOpacity: CGFloat
    var anchorFraction: CGFloat
    var featherFraction: CGFloat
    var curveExponent: CGFloat
    var sampleCount: Int

    static let `default` = MenuBarGlassFeather(
        startOpacity: 0.74,
        floorOpacity: 0.10,
        anchorFraction: 0.08,
        featherFraction: 0.50,
        curveExponent: 1.40,
        sampleCount: 28
    )

    init(startOpacity: CGFloat = 0.74, floorOpacity: CGFloat = 0.10,
         anchorFraction: CGFloat = 0.08, featherFraction: CGFloat = 0.50,
         curveExponent: CGFloat = 1.40, sampleCount: Int = 28) {
        self.startOpacity = min(max(startOpacity, 0), 1)
        self.floorOpacity = min(max(floorOpacity, 0), 0.70)
        let clampedAnchor = min(max(anchorFraction, 0), 1)
        self.anchorFraction = clampedAnchor
        self.featherFraction = min(max(featherFraction, 0), 1 - clampedAnchor)
        self.curveExponent = max(curveExponent, 0.2)
        self.sampleCount = max(sampleCount, 4)
    }

    func opacity(at position: CGFloat) -> CGFloat {
        let t = min(max(position, 0), 1)
        if t <= anchorFraction { return startOpacity }
        let end = anchorFraction + featherFraction
        if featherFraction <= 0 || t >= end { return floorOpacity }
        let u = (t - anchorFraction) / featherFraction
        let smooth = u * u * (3 - 2 * u)
        let decay = pow(1 - smooth, curveExponent)
        return floorOpacity + (startOpacity - floorOpacity) * decay
    }

    func gradientStops() -> (colors: [CGColor], locations: [NSNumber]) {
        var points: [CGFloat] = [0]
        if anchorFraction > 0 { points.append(anchorFraction) }
        let end = anchorFraction + featherFraction
        if featherFraction > 0 {
            for step in 1...sampleCount {
                let fraction = CGFloat(step) / CGFloat(sampleCount)
                points.append(anchorFraction + featherFraction * fraction)
            }
        }
        if end < 1 { points.append(1) }
        var colors: [CGColor] = []
        var locations: [NSNumber] = []
        colors.reserveCapacity(points.count)
        locations.reserveCapacity(points.count)
        for p in points {
            colors.append(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: opacity(at: p)).cgColor)
            locations.append(NSNumber(value: Double(p)))
        }
        return (colors, locations)
    }
}

/// One continuous dark-to-frosted feathered Liquid Glass shell.
/// Uses `.regular` Liquid Glass on macOS 26+ so underlying desktop text is softly diffused while keeping glass refraction.
final class MenuBarSurface: NSView {
    static let radius: CGFloat = 22
    let usesGlass: Bool
    let feather: MenuBarGlassFeather
    private let stroke: NSView?

    init(content: NSView,
         feather: MenuBarGlassFeather = .default,
         reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
         increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) {
        let bounds = content.bounds
        self.feather = feather
        if #available(macOS 26, *), !reduceTransparency {
            usesGlass = true
        } else {
            usesGlass = false
        }
        let line = (!usesGlass || increaseContrast) ? Edge(increased: increaseContrast || reduceTransparency) : nil
        stroke = line
        super.init(frame: bounds)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Self.radius
        layer?.masksToBounds = true
        appearance = NSAppearance(named: .darkAqua)
        content.appearance = NSAppearance(named: .darkAqua)

        if #available(macOS 26, *), usesGlass {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.cornerRadius = Self.radius
            glass.wantsLayer = true
            glass.layer?.cornerCurve = .continuous
            glass.layer?.cornerRadius = Self.radius
            glass.layer?.masksToBounds = true
            let stage = NSView(frame: bounds)
            stage.wantsLayer = true
            stage.layer?.cornerCurve = .continuous
            stage.layer?.cornerRadius = Self.radius
            stage.layer?.masksToBounds = true
            let overlay = FeatherLayerView(frame: bounds, feather: feather)
            overlay.pin(to: stage)
            content.pin(to: stage)
            stage.translatesAutoresizingMaskIntoConstraints = false
            glass.contentView = stage
            NSLayoutConstraint.activate([
                stage.widthAnchor.constraint(equalTo: glass.widthAnchor),
                stage.heightAnchor.constraint(equalTo: glass.heightAnchor),
            ])
            glass.pin(to: self)
        } else {
            content.autoresizingMask = [.width, .height]
            let backdrop: NSView
            if reduceTransparency {
                let solid = NSBox(frame: bounds)
                solid.boxType = .custom
                solid.borderWidth = 0
                solid.contentViewMargins = .zero
                solid.fillColor = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.09, alpha: 1.0)
                backdrop = solid
            } else {
                let material = NSVisualEffectView(frame: bounds)
                material.material = .hudWindow
                material.state = .active
                material.blendingMode = .behindWindow
                let overlay = FeatherLayerView(frame: bounds, feather: feather)
                overlay.autoresizingMask = [.width, .height]
                material.addSubview(overlay)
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

    private final class FeatherLayerView: NSView {
        private let gradient = CAGradientLayer()

        init(frame: NSRect, feather: MenuBarGlassFeather) {
            super.init(frame: frame)
            setAccessibilityElement(false)
            wantsLayer = true
            let stops = feather.gradientStops()
            gradient.colors = stops.colors
            gradient.locations = stops.locations
            // Non-flipped layer coordinates: y = 1 is top edge, y = 0 is bottom edge.
            gradient.startPoint = CGPoint(x: 0.5, y: 1.0)
            gradient.endPoint = CGPoint(x: 0.5, y: 0.0)
            layer?.addSublayer(gradient)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            CATransaction.commit()
        }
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
            let opacity: CGFloat = increased ? 0.30 : 0.24
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = MenuBarSurface.radius
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.white.withAlphaComponent(opacity).cgColor
        }
    }
}

private final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum MenuGlassTokens {
    static let primaryInk = NSColor.white.withAlphaComponent(0.96)
    static let secondaryInk = NSColor.white.withAlphaComponent(0.62)
    static let tertiaryInk = NSColor.white.withAlphaComponent(0.46)
    static let placeholderInk = NSColor.white.withAlphaComponent(0.50)
    static let onPrimaryButton = NSColor(srgbRed: 15 / 255, green: 15 / 255, blue: 15 / 255, alpha: 1)

    // Keep progress legible even when the glass is over a white window.
    static let progressInk = NSColor.white
    static let progressFill = NSColor(srgbRed: 38 / 255, green: 94 / 255, blue: 196 / 255, alpha: 1)
    static let blue = NSColor(srgbRed: 92 / 255, green: 148 / 255, blue: 250 / 255, alpha: 1)
    static let emerald = NSColor(srgbRed: 76 / 255, green: 219 / 255, blue: 144 / 255, alpha: 1)
    static let amber = NSColor(srgbRed: 250 / 255, green: 190 / 255, blue: 82 / 255, alpha: 1)
    static let coral = NSColor(srgbRed: 1.0, green: 122 / 255, blue: 117 / 255, alpha: 1)

    static var insetCardFill: NSColor {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0.45 : 0.28
        return NSColor.black.withAlphaComponent(alpha)
    }
    static var cardBorder: NSColor {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.30 : 0.08
        return NSColor.white.withAlphaComponent(alpha)
    }
    static var hairline: NSColor {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.24 : 0.08
        return NSColor.white.withAlphaComponent(alpha)
    }
    static var textShadow: NSShadow? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return nil }
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return shadow
    }
}

private final class MenuHairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        MenuGlassTokens.hairline.setFill()
        bounds.fill()
    }
}

/// Full-row horizontal fiber/band speed meter inspired by textured progress bars (Bands / Threads).
/// Left side stays softly dimmed for crisp title legibility; staggered glowing tips pulse with live tok/s.
private final class MenuSpeedFiberView: NSView {
    private static let bandCount = 16
    private static let phases: [CGFloat] = [
        0.12, 1.48, 2.74, 0.65, 3.92, 1.95, 4.61, 0.38,
        2.31, 5.14, 1.09, 3.45, 5.72, 2.08, 4.18, 0.87,
    ]
    private static let baseJitter: [CGFloat] = [
        -0.06, 0.05, -0.02, 0.08, -0.04, 0.03, 0.07, -0.05,
         0.04, -0.07, 0.06, -0.01, 0.05, -0.04, 0.02, -0.06,
    ]

    private let tint: NSColor
    private let tipColor: NSColor
    private let targetFraction: CGFloat
    private let angularVelocity: Double
    var isLive: Bool { angularVelocity > 0 }
    var phase: Double = 0
    var highlighted = false { didSet { if oldValue != highlighted { needsDisplay = true } } }

    init(frame: NSRect, client: String, speed: Double?) {
        let base = WorkspaceStyle.toolColor(client)
        let resolved: NSColor
        if base == WorkspaceStyle.reasoningTokens {
            let hue = client.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
            resolved = NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.40, brightness: 0.88, alpha: 1)
        } else {
            resolved = base.blended(withFraction: 0.22, of: .init(white: 0.82, alpha: 1)) ?? base
        }
        self.tint = resolved
        self.tipColor = resolved.blended(withFraction: 0.72, of: .white) ?? .white
        if let speed, speed.isFinite, speed > 0 {
            self.targetFraction = CGFloat(min(0.95, 0.16 + 0.79 * (1.0 - exp(-speed / 58.0))))
            self.angularVelocity = 1.45 + min(3.4, speed / 30.0)
        } else {
            self.targetFraction = 0.09
            self.angularVelocity = 0
        }
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func advance(by interval: TimeInterval) {
        phase += interval * angularVelocity
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0, bounds.height > 0 else { return }
        let live = isLive
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let boost: CGFloat = highlighted ? 1.24 : 1.0

        // Soft tinted track base so the row reads as one cohesive speed instrument.
        tint.withAlphaComponent((highlighted ? 0.10 : 0.055)).setFill()
        bounds.fill()

        let verticalInset: CGFloat = 4
        let usableHeight = max(1, bounds.height - verticalInset * 2)
        let pitch = usableHeight / CGFloat(Self.bandCount)
        let bandHeight = max(1.25, min(2.0, pitch * 0.56))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let startAlpha = min(1, (live ? 0.07 : 0.04) * boost)
        let midAlpha = min(1, (live ? 0.22 : 0.12) * boost)
        let nearTipAlpha = min(1, (live ? 0.44 : 0.22) * boost)
        let tipAlpha = min(1, (live ? 0.80 : 0.38) * boost)

        let colors = [
            tint.withAlphaComponent(startAlpha).cgColor,
            tint.withAlphaComponent(midAlpha).cgColor,
            tint.withAlphaComponent(nearTipAlpha).cgColor,
            tipColor.withAlphaComponent(tipAlpha).cgColor,
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.62, 0.89, 1.0]
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }

        for i in 0..<Self.bandCount {
            let offset = Double(Self.phases[i])
            let jitter = Self.baseJitter[i]
            let wave: CGFloat
            if reduceMotion || !live {
                wave = jitter * (live ? 1.0 : 0.45)
            } else {
                let primary = sin(phase + offset)
                let secondary = sin(phase * 0.63 + offset * 1.7) * 0.45
                wave = jitter * 0.85 + CGFloat(primary + secondary) * 0.058
            }
            let fraction = min(0.98, max(0.03, targetFraction + wave))
            let width = max(4, bounds.width * fraction)
            let y = verticalInset + CGFloat(i) * pitch + (pitch - bandHeight) / 2
            let rect = CGRect(x: 0, y: y, width: width, height: bandHeight)
            let radius = bandHeight / 2
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: rect.midY),
                end: CGPoint(x: rect.maxX, y: rect.midY),
                options: []
            )
            ctx.restoreGState()
        }

        if highlighted {
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
            tint.withAlphaComponent(0.38).setStroke()
            border.lineWidth = 0.5
            border.stroke()
        }
    }
}

/// The title and usage share a leading edge. The speed and tool totals share a trailing edge.
private final class MenuConversationRow: ActionButton {
    let conversation: ConversationSummary
    var conversationID: UsageConversation.ID { conversation.conversationID }
    let fiber: MenuSpeedFiberView
    private var hoverArea: NSTrackingArea?
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override var isFlipped: Bool { true }

    init(conversation: ConversationSummary, width: CGFloat, action: @escaping () -> Void) {
        self.conversation = conversation
        let rowHeight: CGFloat = 56
        fiber = MenuSpeedFiberView(frame: NSRect(x: 0, y: 0, width: width, height: rowHeight),
                                   client: conversation.client, speed: conversation.speed)
        super.init("", action: action)
        frame = NSRect(x: 0, y: 0, width: width, height: rowHeight)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        isBordered = false
        hoverBackground = false
        hoverCornerRadius = 8
        setAccessibilityIdentifier("menu-active-conversation-\(conversation.rowID)")
        let count = conversation.records == 0 ? "—" : compactTokens(conversation.tokens)
        let speed = conversation.speedText
        let values = [conversation.records > 0 ? count + " toks" : "—", conversation.costText, speed]
        let spokenName = conversation.title == nil ? conversation.name : clientName(conversation.client) + ", " + conversation.name
        setAccessibilityLabel([spokenName, L("usage.tokens") + " " + count,
                               L("menubar.cost") + " " + conversation.costText,
                               L("menubar.speed") + " " + speed].joined(separator: ", "))

        addSubview(fiber)

        let icon = BrandIcon(name: conversation.client, kind: .tool)
        if icon.image?.isTemplate == true { icon.contentTintColor = MenuGlassTokens.primaryInk }
        icon.frame.origin = NSPoint(x: 10, y: 10)
        icon.setAccessibilityElement(false)
        addSubview(icon)

        let shadow = MenuGlassTokens.textShadow
        let title = UI.label("", 13, .medium, MenuGlassTokens.primaryInk)
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail
        var titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: MenuGlassTokens.primaryInk,
            .paragraphStyle: titleStyle,
        ]
        if let shadow { titleAttrs[.shadow] = shadow }
        title.attributedStringValue = NSAttributedString(string: conversation.name, attributes: titleAttrs)
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 34, y: 8, width: width - 44, height: 18)
        if title.cell?.expansionFrame(withFrame: title.bounds, in: title).isEmpty == false {
            title.toolTip = conversation.name
        }
        title.setAccessibilityElement(false)
        addSubview(title)

        let mutedInk = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? MenuGlassTokens.primaryInk.withAlphaComponent(0.84)
            : NSColor.white.withAlphaComponent(0.74)
        let toolColor = WorkspaceStyle.toolColor(conversation.client)
        let speedInk: NSColor = (conversation.speed ?? 0) > 0
            ? (toolColor.blended(withFraction: 0.48, of: .white) ?? MenuGlassTokens.emerald)
            : mutedInk
        let column = floor(title.frame.width / 3)
        let alignments: [NSTextAlignment] = [.left, .center, .right]
        for (index, value) in values.enumerated() {
            let label = UI.label("", 11, .regular, index == 2 ? speedInk : mutedInk)
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: index == 2 && (conversation.speed ?? 0) > 0 ? .medium : .regular)
            let para = NSMutableParagraphStyle()
            para.alignment = alignments[index]
            para.lineBreakMode = .byTruncatingTail
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: index == 2 ? speedInk : mutedInk,
                .paragraphStyle: para,
            ]
            if let shadow { attrs[.shadow] = shadow }
            label.attributedStringValue = NSAttributedString(string: value, attributes: attrs)
            label.alignment = alignments[index]
            label.identifier = .init("menu-metric-\(index)")
            let x = title.frame.minX + CGFloat(index) * column
            label.frame = NSRect(x: x, y: 29, width: index == 2 ? title.frame.maxX - x : column, height: 17)
            label.setAccessibilityElement(false)
            addSubview(label)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        fiber.highlighted = true
    }

    override func mouseExited(with event: NSEvent) {
        fiber.highlighted = false
    }
}

/// Single-layer dark inset container (No Glass-on-Glass, Liquid-Glass-Design-Spec §1 & components.md §4).
private final class MenuInsetCard: TopView {
    private let radius: CGFloat

    init(frame: NSRect, radius: CGFloat = 14) {
        self.radius = radius
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
        layer?.backgroundColor = MenuGlassTokens.insetCardFill.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = MenuGlassTokens.cardBorder.cgColor
    }
}

@MainActor
enum MenuRelativeTime {
    private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standardISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func finishedDate(for scan: ScanResult) -> Date? {
        guard let started = parseRFC3339(scan.startedAt) else { return nil }
        return started.addingTimeInterval(TimeInterval(max(0, scan.durationMs)) / 1000)
    }

    static func parseRFC3339(_ raw: String) -> Date? {
        if let date = try? Date(raw, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) {
            return date
        }
        if let date = fractionalISO.date(from: raw) ?? standardISO.date(from: raw) {
            return date
        }
        // Normalize >3 fractional second digits (e.g. Rust chrono micro/nanoseconds) to milliseconds for ISO8601DateFormatter.
        if let dot = raw.firstIndex(of: ".") {
            let afterDot = raw.index(after: dot)
            let digitsEnd = raw[afterDot...].firstIndex(where: { !$0.isNumber }) ?? raw.endIndex
            let prefix = raw[..<afterDot]
            let frac = raw[afterDot..<digitsEnd].prefix(3)
            let suffix = raw[digitsEnd...]
            let normalized = "\(prefix)\(frac.padding(toLength: 3, withPad: "0", startingAt: 0))\(suffix)"
            return fractionalISO.date(from: normalized)
        }
        return nil
    }

    static func label(from date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 { return L("menubar.updated_just_now") }
        let minutes = elapsed / 60
        if minutes < 60 { return LF("menubar.updated_minutes_ago", Int64(minutes)) }
        let hours = minutes / 60
        if hours < 24 { return LF("menubar.updated_hours_ago", Int64(hours)) }
        let days = hours / 24
        return LF("menubar.updated_days_ago", Int64(days))
    }
}

/// The sidebar keeps partial collection ahead of recency, with time available on hover and to VoiceOver.
@MainActor
struct CollectionStatusPresentation {
    enum Kind { case healthy, waiting, scanning, warning, stopped }
    let kind: Kind
    let text: String
    let dotColor: NSColor
    let spinning: Bool
    let showsRelativeTime: Bool
    let toolTip: String
    let accessibilityLabel: String

    init(store: UsageStore, healthy: NSColor, warning: NSColor, stopped: NSColor) {
        spinning = store.connected && store.scanInProgress
        let scan = store.connected && !spinning ? store.status?.lastScan : nil
        let updated = scan.flatMap { MenuRelativeTime.finishedDate(for: $0) }.map { MenuRelativeTime.label(from: $0) }
        showsRelativeTime = updated != nil
        let partial = scan?.sources.contains { $0.status == "partial" } == true
        if !store.connected {
            kind = .stopped
            text = L("status.stopped")
            dotColor = stopped
        } else if spinning {
            kind = .scanning
            text = L("status.scanning")
            dotColor = warning
        } else if partial {
            kind = .warning
            text = L("status.partial_short")
            dotColor = warning
        } else {
            kind = scan == nil ? .waiting : .healthy
            text = scan == nil ? L("status.waiting") : updated ?? L("status.updated")
            dotColor = healthy
        }
        let action = L(store.connected ? "action.scan" : "action.reconnect")
        let hint = partial ? [L("status.partial"), updated, action].compactMap { $0 }.joined(separator: " · ") : action
        toolTip = hint
        accessibilityLabel = "\(text), \(hint)"
    }
}

/// Pure Core Animation icon layer whose anchorPoint is permanently (0.5, 0.5) so Z-axis spins stay dead-center.
final class CenteredSpinIconLayer: CALayer {
    private let maskLayer = CALayer()
    private var sourceImage: NSImage?
    private var iconSize: CGFloat = 15

    override init() {
        super.init()
        isGeometryFlipped = false
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        maskLayer.contentsGravity = .resizeAspect
        mask = maskLayer
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setIcon(_ image: NSImage?, size: CGFloat, scale: CGFloat) {
        sourceImage = image
        iconSize = size
        updateContents(scale: scale)
    }

    func updateContents(scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let s = max(1, scale)
        contentsScale = s
        maskLayer.contentsScale = s
        guard let sourceImage else {
            maskLayer.contents = nil
            return
        }
        var rect = NSRect(origin: .zero, size: NSSize(width: iconSize, height: iconSize))
        if let cg = sourceImage.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: s)]) {
            maskLayer.contents = cg
        }
        bounds = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        maskLayer.frame = bounds
    }

    func setTint(_ color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = color.cgColor
        CATransaction.commit()
    }

    func setSpinning(_ spinning: Bool, key: String, reduceMotion: Bool) {
        if spinning, !reduceMotion {
            if animation(forKey: key) == nil {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                // Both AppKit buttons use a flipped host. Positive Z moves the right edge down.
                spin.toValue = CGFloat.pi * 2
                spin.timingFunction = CAMediaTimingFunction(name: .linear)
                spin.duration = 0.9
                spin.repeatCount = .infinity
                spin.isRemovedOnCompletion = false
                add(spin, forKey: key)
            }
        } else {
            removeAnimation(forKey: key)
        }
    }
}

@MainActor
final class MenuBarView: TopView {
    private static let panelWidth: CGFloat = 400
    private static let horizontalInset: CGFloat = 20
    private static let contentWidth: CGFloat = 360
    private static let topInset: CGFloat = 20
    private static let sectionGap: CGFloat = 18
    private static let actionRowHeight: CGFloat = 34
    private static let actionGap: CGFloat = 6
    private static let bottomInset: CGFloat = 16
    private static let footerHeight: CGFloat = sectionGap + actionRowHeight + bottomInset

    private let store: UsageStore
    private let hud: HUDPreferences
    private let updater: UpdateChecker
    private let warning = MenuAction(glyph: .alert, size: 13, style: .iconGhost)
    private let viewport = NSScrollView()
    private let readings = TopView(frame: .zero)
    private let stats = MenuAction(style: .appIcon)
    private let hudButton = MenuAction(glyph: .hud, size: 17, style: .toggleIcon)
    private let updateButton = MenuUpdateButton()
    private let settings = MenuAction(glyph: .settings, size: 15, style: .secondaryIcon)
    private let quit = MenuAction(glyph: .power, size: 15, style: .destructiveIcon)
    private var observationID = 0
    private var displayedReadings: DisplayedReadings?
    private let quota = MenuAction(style: .quota)
    private var quotaLanguage = ""
    private var subscription: SubscriptionMenuItem?
    private var subscriptionRevision = -1
    private var subscriptionMinute = -1
    private var displayedConversations: [ConversationSummary] = []
    private var rows: [UsageConversation.ID: MenuConversationRow] = [:]
    private var visibleMeters: [MenuSpeedFiberView] = []
    private var meterLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private let tools = MenuToolStrip(width: MenuBarView.contentWidth)
    private let toolViewport = NSScrollView()
    private let ledger: SubscriptionLedger
    private var comparisons: [String: MenuToolQuota] = [:]
    private var comparing: MenuToolQuota?
    private var maximumHeight: CGFloat = .greatestFiniteMagnitude
    private var presenting = false
    private var refreshTask: Task<Void, Never>?
    private var relativeTimeTask: Task<Void, Never>?
    private var updateSubscriptions: Set<AnyCancellable> = []
    private var retrying = false
    var dismiss: () -> Void = {}
    var openThread: (UsageConversation.ID) -> Void = { openConversation($0) }
    var openQuota: (String, String?) -> Void = { openSubscriptions(provider: $0, lane: $1) }
    private var expandedWarning = false
    private var footerRecovery: NSView?
    private var footerNoticeKey: NoticeKey?
    private struct NoticeKey: Equatable {
        let title, detail, action: String
        let retrying: Bool
    }
    private var displayedNotice: NoticeKey?
    override var fittingSize: NSSize { frame.size }
    override var intrinsicContentSize: NSSize { frame.size }

    init(store: UsageStore, hud: HUDPreferences = .shared, updater: UpdateChecker = .shared,
         ledger: SubscriptionLedger? = nil) {
        self.ledger = ledger ?? SubscriptionLedger(usage: store)
        self.store = store
        self.hud = hud
        self.updater = updater
        super.init(frame: NSRect(origin: .zero, size: Self.size(for: store.today, activeCount: store.conversations.live.count)))
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        for view in [viewport, warning, stats, quota, hudButton, updateButton, settings, quit] as [NSView] {
            addSubview(view)
        }
        viewport.drawsBackground = false
        viewport.automaticallyAdjustsContentInsets = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.scrollerStyle = .overlay
        viewport.documentView = readings
        toolViewport.drawsBackground = false
        toolViewport.automaticallyAdjustsContentInsets = false
        toolViewport.hasHorizontalScroller = true
        toolViewport.autohidesScrollers = true
        toolViewport.scrollerStyle = .overlay
        toolViewport.usesPredominantAxisScrolling = true
        toolViewport.documentView = tools
        tools.didSelect = { [weak self] in self?.compareTool() }
        self.ledger.changed = { [weak self] in self?.showToolComparison() }

        warning.contentTintColor = MenuGlassTokens.amber
        warning.invoke = { [weak self] in
            guard let self else { return }
            expandedWarning.toggle()
            refresh()
        }
        hudButton.invoke = { [weak self] in self?.hud.toggleGroup() }
        hudButton.setAccessibilityIdentifier("menu-hud-toggle")
        updateButton.invoke = { [weak self, updater] in
            if updater.checkInline() { self?.dismiss() }
        }
        updateButton.setAccessibilityIdentifier("menu-check-updates")
        stats.invoke = { [weak self] in self?.dismiss(); openDashboard() }
        stats.setAccessibilityIdentifier("menu-open-tokenory")
        stats.keyEquivalent = "o"
        quota.setAccessibilityIdentifier("subscription-menu")
        quota.isHidden = true
        quota.invoke = { [weak self] in
            guard let self, let item = self.subscription else { return }
            self.dismiss()
            self.openQuota(item.provider, item.lane)
        }
        settings.invoke = { [weak self] in self?.dismiss(); openSettings() }
        settings.keyEquivalent = ","
        quit.invoke = { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        for button in [stats, settings, quit] { button.keyEquivalentModifierMask = .command }

        updater.$inlineStatus.combineLatest(updater.$canCheckInline).sink { [weak self] status, enabled in
            self?.syncUpdateButton(status: status, enabled: enabled)
        }.store(in: &updateSubscriptions)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .init("TokenoryLanguageChanged"), object: nil)
        viewport.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(syncMeters),
                                               name: NSView.boundsDidChangeNotification, object: viewport.contentView)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var reduceMotion: Bool { !presenting || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncMeters()
    }

    @objc private func motionChanged() {
        if reduceMotion { tools.finishTransition() }
        renderStatusStrip()
        syncUpdateButton(status: updater.inlineStatus, enabled: updater.canCheckInline)
        syncMeters()
        for row in rows.values { row.fiber.needsDisplay = true }
    }

    // All visible rows share one clock. Loading rows and rows outside the viewport stay idle.
    @objc private func syncMeters() {
        visibleMeters = window != nil && !reduceMotion
            ? rows.values.map(\.fiber).filter { $0.isLive && !$0.visibleRect.isEmpty } : []
        if visibleMeters.isEmpty {
            meterLink?.invalidate()
            meterLink = nil
        } else if meterLink == nil {
            let link = displayLink(target: self, selector: #selector(advanceMeters))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            lastFrame = CACurrentMediaTime()
            link.add(to: .main, forMode: .common)
            meterLink = link
        }
    }

    @objc private func advanceMeters() {
        let now = CACurrentMediaTime()
        let interval = min(now - lastFrame, 0.1)
        lastFrame = now
        for meter in visibleMeters { meter.advance(by: interval) }
    }

    private static func size(for report: LiveUsage?, activeCount: Int) -> NSSize {
        let notes = ((report?.summary.partialDays ?? 0) > 0 ? 1 : 0) + ((report?.summary.unpricedTokens ?? 0) > 0 ? 1 : 0)
        let strip = report?.clients.isEmpty == true ? 0 : sectionGap + MenuToolStrip.height
        let live = activeCount == 0 ? 0 : sectionGap + 21 + 12 + 56 * CGFloat(activeCount) + 4 * CGFloat(max(0, activeCount - 1))
        return NSSize(width: panelWidth, height: topInset + 54 + CGFloat(notes * 24) + live + strip + footerHeight)
    }

    func beginPresentation(maximumHeight: CGFloat = .greatestFiniteMagnitude) {
        self.maximumHeight = max(210, maximumHeight)
        presenting = true
        // The host schedules provider reads. Opening the menu only consumes its snapshot.
        subscriptionRevision = -1
        store.conversations.setMenuVisible(true)
        fitContent()
        viewport.contentView.scroll(to: .zero)
        refresh()
        syncMeters()
        refreshTask?.cancel()
        refreshTask = Task { [store] in if store.connected { await store.refreshToday() } }
        relativeTimeTask?.cancel()
        relativeTimeTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard let self else { return }
                if self.subscription != nil || !self.comparisons.isEmpty || !self.warning.isHidden { self.refresh() }
            }
        }
    }

    func endPresentation() {
        presenting = false
        comparing = nil
        ledger.pause()
        tools.resetDisclosure()
        motionChanged()
        store.conversations.setMenuVisible(false)
        observationID += 1
        refreshTask?.cancel()
        refreshTask = nil
        relativeTimeTask?.cancel()
        relativeTimeTask = nil
        expandedWarning = false
    }

    // The collapsed tool strip never asks the worker or provider for data.
    // A deliberate disclosure reads only the spans behind the observed percentage.
    private func compareTool() {
        guard presenting, store.connected, let key = tools.selection,
              let selected = comparisons[key] else {
            comparing = nil
            ledger.pause()
            tools.showComparison(nil)
            return
        }
        comparing = selected
        let revision = max(store.today?.revision ?? 0, store.status?.revision ?? 0)
        ledger.show(selected.query, revision: revision)
        showToolComparison()
    }

    private func showToolComparison() {
        let report = ledger.failed ? nil : ledger.report
        tools.showComparison(comparing?.comparison(report))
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

    private func renderStatusStrip() {
        let title = expandedWarning ? L("menu.hide_issue") : (store.today == nil ? nil : issue?.title)
        warning.isHidden = title == nil
        warning.contentTintColor = expandedWarning ? MenuGlassTokens.secondaryInk : MenuGlassTokens.amber
        warning.checked = expandedWarning
        warning.setAccessibilityValue(expandedWarning ? 1 : 0)
        warning.setAccessibilityLabel(title ?? "")
        warning.setAccessibilityIdentifier("workspace-warning")
        warning.toolTip = title
    }

    private func fitContent(diagnosticHeight: CGFloat = 0) {
        let size = Self.size(for: store.today, activeCount: store.conversations.live.count)
        let extra = store.today == nil
            ? max(0, diagnosticHeight - (54 + Self.sectionGap + MenuToolStrip.height))
            : max(0, diagnosticHeight - Self.actionRowHeight)
        let height = min(maximumHeight, size.height + extra)
        guard height != bounds.height else { return }
        if let panel = window, panel.contentView is MenuBarSurface {
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            panel.setFrame(frame, display: false)
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.invalidateShadow()
        }
        if bounds.height != height { setFrameSize(NSSize(width: size.width, height: height)) }
        invalidateIntrinsicContentSize()
    }

    private func render() {
        // Numeric refreshes keep the footer still. Changes to the number of live
        // conversations change the document itself and need a new viewport.
        let problem = issue
        if store.today == nil || problem == nil { expandedWarning = false }
        let visibleIssue = store.today == nil || expandedWarning ? problem : nil
        let waiting = retrying || (store.errorAction == .refresh && store.scanInProgress)
        let noticeKey = visibleIssue.map { NoticeKey(title: $0.title, detail: $0.detail, action: $0.button,
                                                     retrying: waiting) }
        // Live speed updates must not detach a focused retry button or reset text selection.
        let notice = visibleIssue.map { issue in
            if expandedWarning, footerNoticeKey == noticeKey, let footerRecovery {
                return footerRecovery
            }
            return diagnostic(issue, retrying: waiting)
        }
        let subscriptions = store.subscriptions
        let now = Date()
        let minute = Int(now.timeIntervalSince1970 / 60)
        let previous = subscription
        let mode = subscriptions.menuMode
        if mode == .hidden || store.today == nil {
            subscription = nil
            subscriptionRevision = -1
            if !comparisons.isEmpty { comparisons.removeAll() }
        } else if subscriptionRevision != subscriptions.menuRevision || subscriptionMinute != minute || quotaLanguage != Localization.identifier {
            subscriptionRevision = subscriptions.menuRevision
            subscriptionMinute = minute
            let reading = SubscriptionMenuItem.make(store: subscriptions, now: now)
            subscription = mode == .always || reading?.warning == true ? reading : nil
            comparisons = MenuToolQuota.forTools(subscriptions, now: now)
        }
        tools.setQuotas(comparisons)
        let available = store.connected ? tools.selection.flatMap { comparisons[$0] } : nil
        if comparing != available { compareTool() }
        if previous != subscription || quotaLanguage != Localization.identifier {
            quotaLanguage = Localization.identifier
            updateQuota()
        }
        if store.today != nil || displayedReadings == nil || footerRecovery != nil || displayedConversations.count != store.conversations.live.count {
            fitContent(diagnosticHeight: notice?.frame.height ?? 0)
        }
        let footerY = bounds.height - Self.footerHeight

        renderStatusStrip()

        viewport.frame = NSRect(x: Self.horizontalInset, y: Self.topInset,
                                width: Self.contentWidth, height: max(0, footerY - Self.topInset))
        // The expanded recovery replaces the footer actions. Keep the report and scroll offset intact.
        if expandedWarning, let notice {
            let extra = max(0, notice.frame.height - Self.actionRowHeight)
            viewport.frame.size.height = max(0, viewport.frame.height - extra)
            notice.frame.origin = NSPoint(x: Self.horizontalInset, y: footerY - extra + Self.sectionGap)
            if footerRecovery !== notice {
                footerRecovery?.removeFromSuperview()
                footerRecovery = notice
                footerNoticeKey = noticeKey
                addSubview(notice)
            }
        } else {
            footerRecovery?.removeFromSuperview()
            footerRecovery = nil
            footerNoticeKey = nil
        }
        updateReadings(notice: expandedWarning ? nil : notice, key: expandedWarning ? nil : noticeKey)

        // Account changes and partial scans never move the utility controls.
        let actionRowY = footerY + Self.sectionGap
        let iconSize = Self.actionRowHeight
        let gap = Self.actionGap
        let utilitiesX = Self.horizontalInset + Self.contentWidth - 4 * iconSize - 3 * gap
        quota.isHidden = expandedWarning || subscription == nil
        stats.setAccessibilityLabel(L("menubar.open_app"))
        stats.toolTip = L("menubar.open_app")
        stats.frame = NSRect(x: Self.horizontalInset, y: actionRowY, width: iconSize, height: iconSize)
        quota.frame = NSRect(x: stats.frame.maxX + gap, y: actionRowY, width: MenuQuotaFace.width, height: iconSize)
        for button in [stats, hudButton, updateButton, settings, quit] as [NSView] {
            button.isHidden = expandedWarning
        }
        warning.frame = expandedWarning
            ? NSRect(x: Self.horizontalInset + Self.contentWidth - 28, y: actionRowY - max(0, (notice?.frame.height ?? 0) - iconSize) / 2, width: 28, height: iconSize)
            : NSRect(x: utilitiesX - gap - iconSize, y: actionRowY, width: iconSize, height: iconSize)
        warning.image = UI.line(expandedWarning ? .close : .alert, size: expandedWarning ? 13 : 15)

        hudButton.frame = NSRect(x: utilitiesX, y: actionRowY, width: iconSize, height: iconSize)
        hudButton.checked = hud.anyEnabled
        hudButton.toolTip = L(hud.anyEnabled ? "hud.hide" : "hud.show")
        hudButton.setAccessibilityLabel(hudButton.toolTip)

        updateButton.frame = NSRect(x: hudButton.frame.maxX + gap, y: actionRowY, width: iconSize, height: iconSize)
        syncUpdateButton(status: updater.inlineStatus, enabled: updater.canCheckInline)

        settings.frame = NSRect(x: updateButton.frame.maxX + gap, y: actionRowY, width: iconSize, height: iconSize)
        settings.setAccessibilityLabel(L("settings.title"))
        settings.toolTip = L("settings.title")

        quit.frame = NSRect(x: settings.frame.maxX + gap, y: actionRowY, width: iconSize, height: iconSize)
        quit.setAccessibilityLabel(L("action.quit"))
        quit.toolTip = L("action.quit")
    }

    private func syncUpdateButton(status: UpdateChecker.InlineStatus, enabled: Bool) {
        updateButton.isEnabled = enabled
        updateButton.apply(status: status, reduceMotion: reduceMotion)
        let tip: String
        switch status {
        case .idle: tip = L("update.check")
        case .checking: tip = L("menubar.update_checking")
        case .upToDate: tip = L("menubar.update_up_to_date")
        case .available(let version): tip = LF("menubar.update_available", version)
        case .failed(let message): tip = message
        }
        updateButton.setAccessibilityLabel(tip)
        updateButton.toolTip = tip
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

        init(_ report: LiveUsage, _ averageSpeed: Double?) {
            tokens = report.summary.tokens
            cost = report.summary.knownEstimatedCostUsd
            speed = averageSpeed
            partialDays = report.summary.partialDays
            unpriced = report.summary.unpricedTokens
            clients = report.clients.map { Client(key: $0.key, tokens: $0.summary.tokens) }
        }
    }

    /// Reuse the action faces for Settings without creating a live menu, observer or data source.
    static func quotaExample(_ mode: SubscriptionMenuMode) -> NSView {
        let sample = PrefSurface(NSColor(srgbRed: 0.077, green: 0.077, blue: 0.089, alpha: 1), radius: 16)
        sample.appearance = .init(named: .darkAqua)
        let reserved = mode == .hidden ? 0 : MenuQuotaFace.width + actionGap
        let width = actionRowHeight + reserved + 14
        sample.frame.size = .init(width: width, height: actionRowHeight + 14)
        let primary = MenuAction(style: .appIcon)
        primary.frame = NSRect(x: 7, y: 7, width: actionRowHeight, height: actionRowHeight)
        sample.addSubview(primary)
        if mode != .hidden {
            let risk = mode == .risk
            let item = SubscriptionMenuItem(provider: "codex", lane: nil, name: "Codex", value: risk ? "28%" : "68%",
                                            note: "", remaining: risk ? 28 : 68, warning: risk)
            let button = MenuAction(style: .quota)
            button.frame = NSRect(x: primary.frame.maxX + actionGap, y: 7,
                                  width: MenuQuotaFace.width, height: actionRowHeight)
            button.addSubview(MenuQuotaFace(item: item))
            sample.addSubview(button)
        }
        return sample
    }

    private func updateQuota() {
        quota.subviews.forEach { $0.removeFromSuperview() }
        quota.toolTip = subscription?.hint
        quota.setAccessibilityLabel(subscription?.hint)
        guard let item = subscription else { return }
        quota.addSubview(MenuQuotaFace(item: item))
    }

    private func updateReadings(notice: NSView?, key: NoticeKey?) {
        let current = store.today.map { DisplayedReadings($0, store.todaySpeed) }
        let conversations = store.conversations.live
        if current != nil, current == displayedReadings, conversations == displayedConversations,
           key == displayedNotice { return }
        displayedNotice = key
        let oldRows = displayedReadings?.language == current?.language ? rows : [:]
        rows.removeAll(keepingCapacity: true)
        displayedReadings = current
        displayedConversations = conversations
        let offset = viewport.contentView.bounds.origin.y
        let focusedConversation = (window?.firstResponder as? MenuConversationRow)?.conversationID
        var replacementFocus: MenuConversationRow?
        // Keep an in-flight tool disclosure attached while other readings change.
        let hasTools = store.today?.clients.isEmpty == false
        for view in readings.subviews where view !== toolViewport || !hasTools { view.removeFromSuperview() }
        var y: CGFloat = 0

        if store.today == nil, let notice {
            readings.addSubview(notice)
            y = notice.frame.height
        } else {
            let summary = MenuBarSummary(summary: store.today?.summary, averageSpeed: store.today != nil ? store.todaySpeed : nil)
            readings.addSubview(summary)
            y = summary.frame.height
        }

        if !conversations.isEmpty {
            y += Self.sectionGap
            let dot = NSView(frame: NSRect(x: 0, y: y + 5, width: 6, height: 6))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            dot.layer?.backgroundColor = MenuGlassTokens.emerald.cgColor
            dot.layer?.shadowColor = MenuGlassTokens.emerald.cgColor
            dot.layer?.shadowRadius = 3
            dot.layer?.shadowOpacity = 0.65
            dot.layer?.shadowOffset = .zero
            dot.setAccessibilityElement(false)
            readings.addSubview(dot)
            let heading = UI.label(L("conversation.active"), 11, .medium, MenuGlassTokens.secondaryInk)
            heading.frame = NSRect(x: 11, y: y, width: Self.contentWidth - 11, height: 16)
            readings.addSubview(heading)
            y += 21
            let inset: CGFloat = 6
            let rowHeight: CGFloat = 56
            let rowGap: CGFloat = 4
            let count = CGFloat(conversations.count)
            let cardHeight = inset * 2 + rowHeight * count + rowGap * max(0, count - 1)
            let card = MenuInsetCard(frame: NSRect(x: 0, y: y, width: Self.contentWidth, height: cardHeight))
            var rowY = inset
            for (index, conversation) in conversations.enumerated() {
                if index > 0 {
                    let divider = MenuHairline()
                    divider.frame = NSRect(x: inset + 10, y: rowY - rowGap / 2, width: Self.contentWidth - (inset + 10) * 2, height: 0.5)
                    card.addSubview(divider)
                }
                let id = conversation.conversationID
                let row: MenuConversationRow
                if let previous = oldRows[id], previous.conversation == conversation {
                    row = previous
                } else {
                    row = MenuConversationRow(conversation: conversation, width: Self.contentWidth - inset * 2) { [weak self] in
                        guard let self else { return }
                        self.dismiss()
                        self.openThread(id)
                    }
                    row.fiber.phase = oldRows[id]?.fiber.phase ?? 0
                }
                rows[id] = row
                row.frame.origin = NSPoint(x: inset, y: rowY)
                card.addSubview(row)
                if focusedConversation == id { replacementFocus = row }
                rowY += rowHeight + rowGap
            }
            readings.addSubview(card)
            y += cardHeight
        }

        if let report = store.today {
            tools.update(report.clients)
            if !report.clients.isEmpty {
                y += Self.sectionGap
                toolViewport.frame = NSRect(x: 0, y: y, width: Self.contentWidth, height: MenuToolStrip.height)
                if toolViewport.superview == nil { readings.addSubview(toolViewport) }
                y += tools.frame.height
            }
        } else if notice == nil {
            y += 18
            let card = MenuInsetCard(frame: NSRect(x: 0, y: y, width: Self.contentWidth, height: MenuToolStrip.height))
            let loading = UI.spinner()
            loading.frame = NSRect(x: 16, y: 18, width: 16, height: 16)
            loading.startAnimation(nil)
            card.addSubview(loading)
            let text = UI.label(L("usage.loading"), 12.5, .regular, MenuGlassTokens.secondaryInk)
            text.frame = NSRect(x: 38, y: 17, width: Self.contentWidth - 54, height: 18)
            card.addSubview(text)
            readings.addSubview(card)
            y += card.frame.height
        }

        readings.setFrameSize(NSSize(width: Self.contentWidth, height: max(viewport.bounds.height, y)))
        viewport.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(offset, y - viewport.bounds.height))))
        viewport.reflectScrolledClipView(viewport.contentView)
        syncMeters()
        if let replacementFocus { window?.makeFirstResponder(replacementFocus) }
    }

    private struct Issue {
        let title: String
        let detail: String
        let button: String
        let action: () -> Void
    }

    private var issue: Issue? {
        if !store.connected || store.errorAction == .refresh, let warning = WorkspaceWarning.global(store) {
            return Issue(title: warning.title, detail: warning.detail, button: warning.action, action: warning.retry)
        }
        guard let error = store.todayUsageError else {
            guard store.connected, !store.scanInProgress, let scan = store.status?.lastScan,
                  scan.sources.contains(where: { $0.status == "partial" }) else { return nil }
            let age = MenuRelativeTime.finishedDate(for: scan).map { MenuRelativeTime.label(from: $0) }
            let detail = [L("status.partial"), age].compactMap { $0 }.joined(separator: " · ")
            return Issue(title: L("status.partial_short"), detail: detail, button: L("action.retry")) { [weak store] in
                store?.scan()
            }
        }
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

    private func diagnostic(_ issue: Issue, retrying: Bool) -> NSView {
        let width = Self.contentWidth
        let box = TopView(frame: .zero)
        box.setAccessibilityIdentifier("menu-recovery")
        let title = UI.label(issue.title, expandedWarning ? 13 : 15, .semibold, MenuGlassTokens.primaryInk, wrap: true)
        let detail = UI.label(issue.detail, 12, .regular, MenuGlassTokens.secondaryInk, wrap: true)
        detail.isSelectable = true
        let action = MenuAction(style: expandedWarning ? .primaryCTA : .recoveryCTA)
        action.title = issue.button
        action.invoke = { [weak self] in self?.issue?.action() }
        action.setAccessibilityIdentifier("menu-recovery-action")
        action.isEnabled = !retrying
        let actionWidth = max(76, ceil(action.intrinsicContentSize.width) + 28)
        func position(_ label: NSTextField, y: CGFloat, width: CGFloat) {
            let h = ceil(label.sizeThatFits(.init(width: width, height: 1000)).height)
            label.frame = NSRect(x: 0, y: y, width: width, height: h)
            box.addSubview(label)
        }
        if expandedWarning {
            let space = width - actionWidth - 40
            position(title, y: 0, width: space)
            position(detail, y: title.frame.maxY + 3, width: space)
            let height = max(Self.actionRowHeight, detail.frame.maxY)
            action.frame = NSRect(x: space + 6, y: (height - Self.actionRowHeight) / 2,
                                  width: actionWidth, height: Self.actionRowHeight)
            box.setFrameSize(.init(width: width - 32, height: height))
        } else {
            let icon = DesktopLineSymbol(.alert, size: 22)
            icon.contentTintColor = MenuGlassTokens.amber
            icon.frame.origin = NSPoint(x: width / 2 - 11, y: 0)
            box.addSubview(icon)
            title.alignment = .center
            detail.alignment = .center
            position(title, y: 31, width: width)
            position(detail, y: title.frame.maxY + 6, width: width)
            action.frame = NSRect(x: (width - actionWidth) / 2, y: detail.frame.maxY + 10, width: actionWidth, height: 32)
            box.setFrameSize(.init(width: width, height: max(126, action.frame.maxY)))
        }
        if retrying {
            action.setAccessibilityLabel(issue.button)
            action.title = ""
            let spinner = UI.spinner()
            spinner.frame.origin = NSPoint(x: action.bounds.midX - 8, y: action.bounds.midY - 8)
            action.addSubview(spinner)
            spinner.startAnimation(nil)
        }
        box.addSubview(action)
        return box
    }

    func collapseWarning() -> Bool {
        guard expandedWarning else { return false }
        expandedWarning = false
        refresh()
        return true
    }
}

private final class MenuAction: ActionButton {
    enum Style {
        case appIcon, primaryCTA, recoveryCTA
        case secondaryIcon, quota
        case toggleIcon
        case destructiveIcon
        case iconGhost
    }

    private let style: Style
    private let inactiveImage: NSImage?
    private let activeImage: NSImage?
    private var area: NSTrackingArea?
    private var hovered = false
    var checked: Bool = false {
        didSet {
            guard checked != oldValue else { return }
            setAccessibilitySelected(checked)
            updateVisualState()
        }
    }

    init(glyph: DesktopLineGlyph? = nil, size: CGFloat = 16, style: Style) {
        self.style = style
        let asset = style == .appIcon ? NSApp.applicationIconImage : glyph.flatMap { NativeImage.asset($0.assetName, size: size, template: true) }
        self.inactiveImage = asset
        self.activeImage = asset
        super.init("", action: {})
        configureCommon(image: asset)
    }

    private func configureCommon(image: NSImage?) {
        isBordered = false
        focusRingType = .none
        font = .systemFont(ofSize: 13, weight: style == .primaryCTA ? .semibold : .medium)
        if let image {
            self.image = image
            imagePosition = .imageOnly
        }
        updateVisualState()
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

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateVisualState()
    }

    private func updateVisualState() {
        switch style {
        case .toggleIcon:
            image = checked ? activeImage : inactiveImage
            contentTintColor = checked ? MenuGlassTokens.emerald : NSColor.white.withAlphaComponent(hovered ? 0.94 : 0.65)
        case .destructiveIcon:
            contentTintColor = hovered ? MenuGlassTokens.coral : NSColor.white.withAlphaComponent(0.84)
        case .secondaryIcon, .quota:
            contentTintColor = NSColor.white.withAlphaComponent(isEnabled ? (hovered ? 1.0 : 0.86) : 0.36)
        case .appIcon, .iconGhost, .primaryCTA, .recoveryCTA:
            break
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = style == .iconGhost ? 7 : 11
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

        switch style {
        case .appIcon:
            // The system app icon includes its own rounded edges and optical inset.
            let inset: CGFloat = isHighlighted ? 0 : hovered ? -3 : -2
            image?.draw(in: bounds.insetBy(dx: inset, dy: inset), from: .zero,
                        operation: .sourceOver, fraction: isHighlighted ? 0.78 : 1, respectFlipped: true, hints: nil)

        case .primaryCTA, .recoveryCTA:
            let alpha: CGFloat = isHighlighted ? 0.30 : hovered ? 0.24 : 0.16
            if style == .recoveryCTA {
                NSColor.systemBlue.withAlphaComponent(isHighlighted ? 0.75 : hovered ? 0.9 : 1).setFill()
            } else {
                NSColor.white.withAlphaComponent(alpha).setFill()
            }
            path.fill()
            NSColor.white.withAlphaComponent(hovered ? 0.28 : 0.18).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: MenuGlassTokens.primaryInk,
            ]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                     withAttributes: attributes)

        case .secondaryIcon, .quota:
            let fillAlpha: CGFloat = !isEnabled ? 0.03 : isHighlighted ? 0.18 : hovered ? 0.12 : 0.06
            NSColor.white.withAlphaComponent(fillAlpha).setFill()
            path.fill()
            if style == .quota || hovered || isHighlighted {
                let stroke: CGFloat = style == .quota ? (hovered || isHighlighted ? 0.20 : 0.12) : 0.16
                NSColor.white.withAlphaComponent(stroke).setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
            super.draw(dirtyRect)

        case .toggleIcon:
            if checked {
                let fillAlpha: CGFloat = isHighlighted ? 0.30 : hovered ? 0.24 : 0.18
                MenuGlassTokens.emerald.withAlphaComponent(fillAlpha).setFill()
                path.fill()
                MenuGlassTokens.emerald.withAlphaComponent(hovered ? 0.60 : 0.45).setStroke()
                path.lineWidth = 0.75
                path.stroke()
            } else {
                let fillAlpha: CGFloat = isHighlighted ? 0.18 : hovered ? 0.12 : 0.06
                NSColor.white.withAlphaComponent(fillAlpha).setFill()
                path.fill()
                if hovered || isHighlighted {
                    NSColor.white.withAlphaComponent(0.16).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
            }
            super.draw(dirtyRect)

        case .destructiveIcon:
            if hovered || isHighlighted {
                MenuGlassTokens.coral.withAlphaComponent(isHighlighted ? 0.24 : 0.16).setFill()
                path.fill()
                MenuGlassTokens.coral.withAlphaComponent(0.34).setStroke()
                path.lineWidth = 0.5
                path.stroke()
            } else {
                NSColor.white.withAlphaComponent(0.06).setFill()
                path.fill()
            }
            super.draw(dirtyRect)

        case .iconGhost:
            if hovered || isHighlighted {
                NSColor.white.withAlphaComponent(isHighlighted ? 0.16 : 0.09).setFill()
                path.fill()
            }
            super.draw(dirtyRect)
        }
    }
}

/// Inline Sparkle update button that animates checking, up-to-date, available and failed states inside the menubar panel.
private final class MenuUpdateButton: ActionButton {
    private let iconLayer = CenteredSpinIconLayer()
    private let badge = NSView()
    private var area: NSTrackingArea?
    private var hovered = false
    private var currentStatus: UpdateChecker.InlineStatus = .idle

    init() {
        super.init("", action: {})
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        layer?.addSublayer(iconLayer)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        badge.layer?.backgroundColor = MenuGlassTokens.emerald.cgColor
        badge.layer?.shadowColor = MenuGlassTokens.emerald.cgColor
        badge.layer?.shadowRadius = 3
        badge.layer?.shadowOpacity = 0.75
        badge.layer?.shadowOffset = .zero
        badge.isHidden = true
        badge.setAccessibilityElement(false)
        addSubview(badge)
        apply(status: .idle, reduceMotion: true)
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

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateIconTint()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateIconTint()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        iconLayer.updateContents(scale: window?.backingScaleFactor ?? 2)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        badge.frame = NSRect(x: bounds.width - 9, y: 5, width: 6, height: 6)
    }

    func apply(status: UpdateChecker.InlineStatus, reduceMotion: Bool) {
        let changed = status != currentStatus
        currentStatus = status
        updateIconTint()
        iconLayer.setSpinning(status == .checking, key: "tokenory.spin", reduceMotion: reduceMotion)
        needsDisplay = true
        guard changed || iconLayer.mask?.contents == nil else { return }
        let symbolName: String
        switch status {
        case .idle: symbolName = "arrow.down.circle"
        case .checking: symbolName = "arrow.triangle.2.circlepath"
        case .upToDate: symbolName = "checkmark.circle.fill"
        case .available: symbolName = "arrow.down.circle.fill"
        case .failed: symbolName = "exclamationmark.circle"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        if changed, !reduceMotion, window != nil {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.16
            iconLayer.add(fade, forKey: "icon-fade")
        }
        iconLayer.setIcon(img, size: 17, scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        if case .available = status {
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }
    }

    private func updateIconTint() {
        switch currentStatus {
        case .idle:
            iconLayer.setTint(NSColor.white.withAlphaComponent(isEnabled ? (hovered ? 1.0 : 0.86) : 0.36))
        case .checking:
            iconLayer.setTint(MenuGlassTokens.progressInk)
        case .available:
            iconLayer.setTint(MenuGlassTokens.blue)
        case .upToDate:
            iconLayer.setTint(MenuGlassTokens.emerald)
        case .failed:
            iconLayer.setTint(MenuGlassTokens.amber)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11)
        switch currentStatus {
        case .idle:
            let fillAlpha: CGFloat = !isEnabled ? 0.03 : isHighlighted ? 0.18 : hovered ? 0.12 : 0.06
            NSColor.white.withAlphaComponent(fillAlpha).setFill()
            path.fill()
            if hovered || isHighlighted {
                NSColor.white.withAlphaComponent(0.16).setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
        case .checking:
            MenuGlassTokens.progressFill.setFill()
            path.fill()
        case .upToDate:
            MenuGlassTokens.emerald.withAlphaComponent(0.20).setFill()
            path.fill()
            MenuGlassTokens.emerald.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 0.75
            path.stroke()
        case .available:
            let fillAlpha: CGFloat = isHighlighted ? 0.34 : hovered ? 0.28 : 0.22
            MenuGlassTokens.blue.withAlphaComponent(fillAlpha).setFill()
            path.fill()
            MenuGlassTokens.blue.withAlphaComponent(hovered ? 0.72 : 0.58).setStroke()
            path.lineWidth = 0.75
            path.stroke()
        case .failed:
            MenuGlassTokens.amber.withAlphaComponent(0.18).setFill()
            path.fill()
            MenuGlassTokens.amber.withAlphaComponent(0.45).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }
}

/// Three equal-width columns rendered in Maple Mono at one unified font size across all normal and abnormal states.
@MainActor
final class MenuBarSummary: TopView {
    private(set) var readingSize: CGFloat = 21
    private(set) var columnWidths: [CGFloat] = []
    private static let available: CGFloat = 360
    private static let gap: CGFloat = 12
    private static let columnsHeight: CGFloat = 54
    private static let valueSlotY: CGFloat = 18
    private static let valueSlotHeight: CGFloat = 36
    private static let candidates: [CGFloat] = [21, 20, 19, 18, 17, 16, 15, 14, 13, 12, 11]

    init(summary: UsageSummary?, averageSpeed: Double?) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.available, height: Self.columnsHeight))
        let titles = [L("usage.tokens"), L("menubar.cost"), L("menubar.speed")]
        let values: [String]
        let isPlaceholder: [Bool]
        if let summary {
            values = [
                compactTokens(summary.tokens),
                usd(summary.knownEstimatedCostUsd),
                TurnFormat.number(averageSpeed),
            ]
            isPlaceholder = [false, summary.knownEstimatedCostUsd == nil, averageSpeed == nil]
        } else {
            values = ["—", "—", "—"]
            isPlaceholder = [true, true, true]
        }

        let equalWidth = floor((Self.available - 2 * Self.gap) / 3)
        columnWidths = [equalWidth, equalWidth, Self.available - 2 * Self.gap - 2 * equalWidth]

        // Pick one unified Maple Mono font size so all three values fit within their equal-width columns
        // with room for NSTextField's horizontal cell padding (4pt) and glass text shadow.
        var chosenSize = Self.candidates.last ?? 11
        for candidate in Self.candidates {
            let font = DisplayNumberFont.native(size: candidate)
            let fitsAll = values.indices.allSatisfy { index in
                let needed = ceil((values[index] as NSString).size(withAttributes: [.font: font]).width)
                return needed <= columnWidths[index] - 8
            }
            if fitsAll {
                chosenSize = candidate
                break
            }
        }
        readingSize = chosenSize

        let font = DisplayNumberFont.native(size: readingSize)
        let valueHeight = ceil(("0" as NSString).size(withAttributes: [.font: font]).height)
        let valueY = Self.valueSlotY + floor((Self.valueSlotHeight - valueHeight) / 2)
        let columns = TopView(frame: NSRect(x: 0, y: 0, width: Self.available, height: Self.columnsHeight))
        let shadow = MenuGlassTokens.textShadow
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byTruncatingTail

        var x: CGFloat = 0
        for i in titles.indices {
            let colWidth = columnWidths[i]
            if i > 0 {
                let sep = MenuHairline()
                sep.frame = NSRect(x: x - Self.gap / 2, y: 8, width: 0.5, height: Self.columnsHeight - 16)
                columns.addSubview(sep)
            }

            let title = UI.label(titles[i], 11, .medium, MenuGlassTokens.secondaryInk)
            title.alignment = .center
            title.lineBreakMode = .byTruncatingTail
            title.frame = NSRect(x: x, y: 0, width: colWidth, height: 15)
            title.setAccessibilityElement(false)

            let value = UI.label("")
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isPlaceholder[i] ? MenuGlassTokens.placeholderInk : MenuGlassTokens.primaryInk,
                .paragraphStyle: centered,
            ]
            if let shadow { attrs[.shadow] = shadow }
            value.attributedStringValue = NSAttributedString(string: values[i], attributes: attrs)
            value.alignment = .center
            value.lineBreakMode = .byTruncatingTail
            value.setAccessibilityLabel(titles[i])
            value.frame = NSRect(x: x, y: valueY, width: colWidth, height: valueHeight)

            columns.addSubview(title)
            columns.addSubview(value)
            x += colWidth + Self.gap
        }

        setFrameSize(NSSize(width: Self.available, height: Self.columnsHeight))
        addSubview(columns)

        if let summary {
            if let count = summary.partialDays, count > 0 { note(.partialDay, LF("usage.partial_days", count)) }
            if summary.unpricedTokens > 0 { note(.unpriced, LF("usage.unpriced", compactTokens(summary.unpricedTokens))) }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func note(_ glyph: DesktopLineGlyph, _ text: String) {
        let icon = DesktopLineSymbol(glyph, size: 12)
        icon.contentTintColor = MenuGlassTokens.secondaryInk
        icon.frame.origin = NSPoint(x: 0, y: bounds.height + 11)
        let label = UI.label(text, 11, .regular, MenuGlassTokens.secondaryInk)
        label.frame = NSRect(x: 16, y: bounds.height + 10, width: bounds.width - 16, height: 15)
        setFrameSize(NSSize(width: bounds.width, height: bounds.height + 24))
        addSubview(icon)
        addSubview(label)
    }
}
