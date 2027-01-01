// [INPUT]: Today's local usage, eligible account deltas, and the selected tool's matched ledger comparison.
// [OUTPUT]: Tools pair daily totals with quota changes. Expanded comparisons retain the estimate mark, ledger scope and average on hover.
// [POS]: Animate shared edges and content together. Keep the panel height and cell gaps fixed.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore

final class MenuToolStrip: TopView {
    static let height: CGFloat = 54
    static let gap: CGFloat = 6
    private let availableWidth: CGFloat
    private let reduceMotion: () -> Bool
    private var segments: [ToolSegment] = []
    private(set) var selection: String?
    var didSelect: () -> Void = {}
    private var quotas: [String: MenuToolQuota] = [:]

    func setQuotas(_ values: [String: MenuToolQuota]) {
        guard values != quotas else { return }
        quotas = values
        for segment in segments { segment.bind(values[segment.key]) }
        arrange(focus: transition?.focus)
    }

    func showComparison(_ comparison: MenuToolQuota.Comparison?) {
        guard let segment = segments.first(where: { $0.key == selection }), segment.comparison != comparison else { return }
        segment.setComparison(comparison)
        arrange(focus: selection)
    }

    func resetDisclosure() {
        guard selection != nil || transition != nil else { return }
        selection = nil
        arrange(focus: nil)
    }

    private var link: CADisplayLink?
    private var transition: Transition?
    private var language = Localization.identifier

    private struct Transition {
        let start = CACurrentMediaTime()
        let widths: [CGFloat]
        let reveals: [CGFloat]
        let targets: [CGFloat]
        let focus: String
    }

    init(width: CGFloat, reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        availableWidth = width
        self.reduceMotion = reduceMotion
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        setAccessibilityIdentifier("menu-tool-strip")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { finishTransition() }
    }

    func update(_ clients: [UsageGroup]) {
        let sameTools = segments.elementsEqual(clients, by: { $0.key == $1.key })
        if sameTools, language == Localization.identifier,
           segments.elementsEqual(clients, by: { $0.tokens == $1.summary.tokens }) { return }
        language = Localization.identifier
        if let selection, !clients.contains(where: { $0.key == selection }) { self.selection = nil; didSelect() }
        if !sameTools {
            stopTransition()
            let previous = Dictionary(uniqueKeysWithValues: segments.map { ($0.key, $0) })
            segments = clients.map { client in
                let key = client.key
                return previous[key] ?? ToolSegment(key: key) { [weak self] in self?.toggle(key) }
            }
            subviews = segments
        }
        let total = clients.reduce(0.0) { $0 + Double($1.summary.tokens) }
        for (segment, client) in zip(segments, clients) {
            segment.configure(tokens: client.summary.tokens, total: total)
            segment.bind(quotas[client.key])
        }
        arrange(focus: transition?.focus)
    }

    private func toggle(_ key: String) {
        selection = selection == key ? nil : key
        didSelect()
        arrange(focus: key)
    }

    // Preserve the ratio among unconstrained cells. A label's measured width is
    // its lower bound; avoid a tiny click target or a truncated numeric reading.
    private static func widths(tokens: [Int64], minimums: [CGFloat], width: CGFloat) -> [CGFloat] {
        let weights = tokens.map { CGFloat(max(0, $0)) }
        var pending = Array(tokens.indices)
        var remaining = width
        var widths = minimums
        while !pending.isEmpty {
            let total = pending.reduce(CGFloat.zero) { $0 + weights[$1] }
            let unit = remaining / (total > 0 ? total : CGFloat(pending.count))
            let small = pending.filter { unit * (total > 0 ? weights[$0] : 1) < minimums[$0] }
            if small.isEmpty {
                for i in pending { widths[i] = unit * (total > 0 ? weights[i] : 1) }
                break
            }
            for i in small { remaining -= minimums[i] }
            pending.removeAll { small.contains($0) }
        }
        return widths
    }

    private func arrange(focus: String?) {
        stopTransition()
        let gaps = CGFloat(max(0, segments.count - 1)) * Self.gap
        let minimums = segments.map { $0.minimumWidth(expanded: $0.key == selection) }
        let width = max(availableWidth, minimums.reduce(0, +) + gaps)
        let widths = Self.widths(tokens: segments.map(\.tokens), minimums: minimums, width: width - gaps)
        for segment in segments { segment.setAccessibilitySelected(segment.key == selection) }
        guard let focus, window != nil, !reduceMotion() else {
            apply(widths, focus: focus)
            return
        }
        // A second click starts at the last displayed geometry, even if the first click
        // only moved the icon inside an already wide cell.
        transition = Transition(widths: segments.map(\.frame.width), reveals: segments.map(\.reveal),
                                targets: widths, focus: focus)
        link = displayLink(target: self, selector: #selector(advance))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func advance() {
        guard let transition else { return }
        let t = (CACurrentMediaTime() - transition.start) / DashboardMotion.disclosureDuration
        guard t < 1, !reduceMotion() else { finishTransition(); return }
        apply(transition.targets, focus: transition.focus, progress: t * t * (3 - 2 * t))
    }

    private func stopTransition() {
        link?.invalidate()
        link = nil
        transition = nil
    }

    func finishTransition() {
        guard let transition else { return }
        stopTransition()
        apply(transition.targets, focus: transition.focus)
    }

    private func apply(_ widths: [CGFloat], focus: String?, progress: CGFloat = 1) {
        let scale = transition == nil ? 1 : window?.backingScaleFactor ?? 1
        var edge: CGFloat = 0
        var focused: NSRect?
        for (i, segment) in segments.enumerated() {
            var width = widths[i]
            var reveal: CGFloat = segment.key == selection ? 1 : 0
            if let transition {
                width = transition.widths[i] + (width - transition.widths[i]) * progress
                reveal = transition.reveals[i] + (reveal - transition.reveals[i]) * progress
            }
            let x = (edge * scale).rounded() / scale
            edge += width
            segment.frame = NSRect(x: x, y: 0, width: (edge * scale).rounded() / scale - x, height: Self.height)
            if reveal == 0, segment.key != selection, segment.comparison != nil { segment.setComparison(nil) }
            segment.display(reveal: reveal)
            if segment.key == focus { focused = segment.frame }
            edge += Self.gap
        }
        frame.size.width = segments.last?.frame.maxX ?? availableWidth
        if let focused, !visibleRect.contains(focused) { scrollToVisible(focused) }
    }
}

// AppKit applies extra cell padding inside status-item buttons even when a
// field's intrinsic width fits. Measure and paint the very same glyph run.
private final class ToolReadout: NSTextField {
    static func make(_ title: String, _ font: NSFont, _ color: NSColor) -> ToolReadout {
        let field = ToolReadout(labelWithString: title)
        field.font = font
        field.textColor = color
        field.alignment = .center
        return field
    }

    private var run: NSAttributedString {
        .init(string: stringValue, attributes: [.font: font ?? NSFont.systemFont(ofSize: 10),
                                                .foregroundColor: textColor ?? NSColor.white])
    }

    override var intrinsicContentSize: NSSize { run.size() }

    override func draw(_ dirtyRect: NSRect) {
        let line = run
        let size = line.size()
        line.draw(at: NSPoint(x: round(bounds.midX - size.width / 2), y: round(bounds.midY - size.height / 2)))
    }
}

private final class ToolSegment: ActionButton {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    let key: String
    private(set) var tokens: Int64 = 0
    private let mark: BrandIcon
    private let name: NSTextField
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private let count = ToolReadout.make("", ToolSegment.countFont, .white)
    private let tint: NSColor
    private var compact = ""
    private var exact = ""
    private var nameWidth: CGFloat = 0
    private var compactWidth: CGFloat = 0
    private var exactWidth: CGFloat = 0
    private var usageHint = ""
    private var quota: MenuToolQuota?
    private(set) var comparison: MenuToolQuota.Comparison?
    private var periodWidth: CGFloat = 0
    private var badge: NSTextField?
    private var badgeWidth: CGFloat = 0
    private var comparisonColumn: TopView?
    private(set) var reveal: CGFloat = 0
    private var hovered = false
    private var area: NSTrackingArea?

    init(key: String, action: @escaping () -> Void) {
        self.key = key
        mark = BrandIcon(name: key, kind: .tool, size: 16)
        name = UI.label(clientName(key), 12, .medium, .white)
        let color = WorkspaceStyle.toolColor(key)
        if color == WorkspaceStyle.reasoningTokens {
            // Stable across launches even for tools without a chart palette entry.
            let hue = key.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
            tint = NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.52, brightness: 0.94, alpha: 1)
        } else {
            tint = color.blended(withFraction: 0.12, of: .white) ?? color
        }
        super.init("", action: action)
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 12
        isBordered = false
        hoverBackground = false
        if mark.image?.isTemplate == true { mark.contentTintColor = NSColor.white.withAlphaComponent(0.94) }
        count.textColor = NSColor.white.withAlphaComponent(0.58)
        for view in [mark, name, count] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityIdentifier("menu-tool-" + key)
        setAccessibilityLabel(clientName(key))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(tokens: Int64, total: Double) {
        self.tokens = tokens
        name.stringValue = clientName(key)
        nameWidth = ceil(name.intrinsicContentSize.width)
        setAccessibilityLabel(name.stringValue)
        compact = compactTokens(tokens)
        exact = tokens.formatted(.number.locale(Localization.locale))
        compactWidth = ceil((compact as NSString).size(withAttributes: [.font: Self.countFont]).width)
        exactWidth = ceil((exact as NSString).size(withAttributes: [.font: Self.countFont]).width)
        let share = total > 0 ? (Double(tokens) / total).formatted(.percent.precision(.fractionLength(0...2)).locale(Localization.locale)) : nil
        usageHint = [clientName(key), exact + " toks", share].compactMap { $0 }.joined(separator: " · ")
        updateHelp()
    }

    func bind(_ value: MenuToolQuota?) {
        guard value != quota else { return }
        quota = value
        setComparison(nil)
        badge?.removeFromSuperview()
        badge = nil
        badgeWidth = 0
        if let text = value?.badge {
            let field = ToolReadout.make(text, .monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                                         NSColor(srgbRed: 0.65, green: 0.8, blue: 1, alpha: 1))
            field.setAccessibilityElement(false)
            field.setAccessibilityIdentifier("menu-quota-delta-" + key)
            badgeWidth = ceil(field.intrinsicContentSize.width) + 8
            badge = field
            addSubview(field)
        }
        updateHelp()
    }

    private func updateHelp() {
        let observation = quota?.consumption.isToday == true || comparison != nil ? quota?.detail : nil
        let scope = observation == nil ? nil : L("subscription.accountScope")
        let today = comparison == nil ? usageHint : L("subscription.period.today") + " · " + exact + " Tokens"
        toolTip = [today, observation, comparison?.help, scope].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityValue(comparison.map { [$0.period, $0.title, $0.tokens, $0.amount].compactMap { $0 }.joined(separator: ", ") }
            ?? exact + " toks")
        setAccessibilityHelp(toolTip)
    }

    func setComparison(_ value: MenuToolQuota.Comparison?) {
        guard comparison != value else { return }
        comparisonColumn?.removeFromSuperview()
        comparisonColumn = nil
        periodWidth = 0
        comparison = value
        updateHelp()
        guard let value else { return }
        periodWidth = ceil((value.period as NSString).size(withAttributes: [.font: Self.countFont]).width)
        let title = ToolReadout.make(value.title, .systemFont(ofSize: 11, weight: .medium), MenuGlassTokens.primaryInk)
        let quantity = ToolReadout.make(value.tokens, .monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                                        MenuGlassTokens.secondaryInk)
        // Preserve the measured percentage even when the provider names a long allowance.
        if title.intrinsicContentSize.width > 152, let quota {
            title.stringValue = LF("subscription.observedUse", quota.percentage)
        }
        if let amount = value.amount {
            quantity.stringValue = value.tokens + " " + amount
            if quantity.intrinsicContentSize.width > 176 { quantity.stringValue = value.tokens }
        }
        let width = ceil(max(title.intrinsicContentSize.width, quantity.intrinsicContentSize.width)) + 4
        let panel = TopView(frame: .init(x: 0, y: 0, width: width + 24, height: MenuToolStrip.height))
        let divider = PrefSurface(NSColor.white.withAlphaComponent(0.15))
        divider.frame = .init(x: 12, y: 12, width: 1, height: 30)
        panel.addSubview(divider)
        for (i, text) in [title, quantity].enumerated() {
            text.setAccessibilityElement(false)
            text.frame = .init(x: 24, y: i == 0 ? 10 : 30, width: width, height: 15)
            panel.addSubview(text)
        }
        panel.setAccessibilityIdentifier("menu-quota-comparison-" + key)
        addSubview(panel)
        comparisonColumn = panel
    }

    private var mainWidth: CGFloat {
        let value = comparison == nil ? exactWidth + badgeWidth : periodWidth
        return max(nameWidth + 24, max(compactWidth + badgeWidth, value) + 4)
    }

    func minimumWidth(expanded: Bool) -> CGFloat {
        expanded ? mainWidth + (comparisonColumn?.frame.width ?? 0) + 16 : max(40, compactWidth + badgeWidth + 16)
    }

    func display(reveal: CGFloat) {
        self.reveal = reveal
        let labelWidth = nameWidth + 6
        let slide = reveal * (2 - reveal)
        let comparisonWidth = comparisonColumn?.frame.width ?? 0
        let fits = bounds.width >= mainWidth + comparisonWidth + 8
        let center = (bounds.width - (fits ? comparisonWidth * slide : 0)) / 2
        let showingPeriod = comparison != nil && fits && reveal >= 0.5
        if let comparisonColumn {
            comparisonColumn.frame.origin.x = floor(center + mainWidth / 2)
            comparisonColumn.isHidden = !showingPeriod
            comparisonColumn.alphaValue = max(0, reveal * 2 - 1)
        }
        // Give the icon a head start, then fade in the whole name once it fits.
        mark.frame.origin = NSPoint(x: max(6, center - (16 + labelWidth * slide) / 2), y: 10)
        name.frame = NSRect(x: mark.frame.maxX + 6, y: 9, width: labelWidth, height: 18)
        let room = bounds.maxX - name.frame.maxX
        name.alphaValue = min(reveal, max(0, room / 3))
        name.isHidden = name.alphaValue == 0
        let expanded = reveal >= 0.5 && bounds.width >= exactWidth + badgeWidth + 8
        let reading = showingPeriod ? comparison?.period ?? compact : (expanded ? exact : compact)
        if count.stringValue != reading { count.stringValue = reading }
        count.alphaValue = comparison == nil && compact == exact ? 1 : 0.5 + abs(reveal - 0.5)
        let textWidth = (showingPeriod ? periodWidth : expanded ? exactWidth : compactWidth) + 2
        let extra = showingPeriod ? 0 : badgeWidth
        count.frame = NSRect(x: floor(center - (textWidth + extra) / 2), y: 30, width: textWidth, height: 15)
        badge?.isHidden = showingPeriod
        badge?.frame = NSRect(x: count.frame.maxX + 6, y: 30, width: badgeWidth - 6, height: 15)
        updateInk()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let region = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(region)
        area = region
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateInk(); needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; updateInk(); needsDisplay = true }

    private func updateInk() {
        count.textColor = NSColor.white.withAlphaComponent(hovered ? 0.78 : 0.58 + reveal * 0.2)
        name.textColor = NSColor.white.withAlphaComponent(0.94)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0, bounds.height > 0 else { return }
        let insetRect = bounds.insetBy(dx: 0.375, dy: 0.375)
        let radius = min(12, min(insetRect.width, insetRect.height) / 2)
        let cgPath = CGPath(roundedRect: insetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        ctx.saveGState()
        ctx.addPath(cgPath)
        ctx.clip()

        // 1. Ultra-light translucent glass base (no heavy black fill blocking Liquid Glass).
        if reduceTransparency {
            NSColor.black.withAlphaComponent(0.42).setFill()
            ctx.fill(bounds)
        } else {
            let baseAlpha: CGFloat = isHighlighted ? 0.11 : max(hovered ? 0.075 : 0, 0.045 + reveal * 0.05)
            NSColor.white.withAlphaComponent(baseAlpha).setFill()
            ctx.fill(bounds)
        }

        // 2. Luminous radial glow localized behind the tool icon, fading cleanly to transparent.
        let center = CGPoint(x: mark.frame.midX, y: mark.frame.midY)
        let glowRadius = min(max(bounds.width * 0.52, 38), 88)
        let coreAlpha: CGFloat = max(isHighlighted ? 0.46 : hovered ? 0.42 : 0, 0.30 + reveal * 0.22)
        let midAlpha: CGFloat = max(hovered ? 0.18 : 0, 0.12 + reveal * 0.12)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let glowColors = [
            tint.withAlphaComponent(coreAlpha).cgColor,
            tint.withAlphaComponent(midAlpha).cgColor,
            tint.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        let glowLocations: [CGFloat] = [0.0, 0.50, 1.0]
        if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: glowLocations) {
            ctx.drawRadialGradient(
                glow,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: glowRadius,
                options: []
            )
        }
        ctx.restoreGState()

        // 3. Specular top-to-bottom glass rim stroke.
        ctx.saveGState()
        ctx.addPath(cgPath)
        ctx.setLineWidth(increaseContrast ? 1.0 : 0.75)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let rimBase = NSColor.white.withAlphaComponent(increaseContrast ? 0.42 : hovered ? 0.34 : 0.24)
        let rimSelected = (tint.blended(withFraction: 0.45, of: .white) ?? tint).withAlphaComponent(0.55)
        let topColor = rimBase.blended(withFraction: reveal, of: rimSelected) ?? rimBase
        let midRim = NSColor.white.withAlphaComponent(increaseContrast ? 0.22 : hovered ? 0.13 : 0.08)
        let bottomRim = NSColor.white.withAlphaComponent(increaseContrast ? 0.16 : hovered ? 0.07 : 0.035)
        if let rim = CGGradient(colorsSpace: colorSpace,
                                colors: [topColor.cgColor, midRim.cgColor, bottomRim.cgColor] as CFArray,
                                locations: [0.0, 0.45, 1.0]) {
            ctx.drawLinearGradient(
                rim,
                start: CGPoint(x: bounds.midX, y: 0),
                end: CGPoint(x: bounds.midX, y: bounds.height),
                options: []
            )
        }
        ctx.restoreGState()
    }
}
