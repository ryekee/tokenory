// [INPUT]: Today's local usage in display order and a selected tool.
// [OUTPUT]: A single row of tinted, separated cells. Each icon sits above its tabular token count.
// [POS]: Preserve the panel height when a tool expands or a dense row scrolls horizontally.
import AppKit

final class MenuToolStrip: TopView {
    static let height: CGFloat = 54
    static let gap: CGFloat = 6
    private let availableWidth: CGFloat
    private var segments: [ToolSegment] = []
    private(set) var selection: String?

    init(width: CGFloat) {
        availableWidth = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        setAccessibilityIdentifier("menu-tool-strip")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ clients: [UsageGroup]) {
        if let selection, !clients.contains(where: { $0.key == selection }) { self.selection = nil }
        if !segments.elementsEqual(clients, by: { $0.key == $1.key }) {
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
        }
        arrange()
    }

    private func toggle(_ key: String) {
        selection = selection == key ? nil : key
        arrange()
        if let focused = segments.first(where: { $0.key == key }) { scrollToVisible(focused.frame) }
        UI.fade(self, duration: DashboardMotion.stateDuration)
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

    private func arrange() {
        let gaps = CGFloat(max(0, segments.count - 1)) * Self.gap
        let minimums = segments.map { $0.minimumWidth(expanded: $0.key == selection) }
        let width = max(availableWidth, minimums.reduce(0, +) + gaps)
        let widths = Self.widths(tokens: segments.map(\.tokens), minimums: minimums, width: width - gaps)
        frame.size.width = width
        var edge: CGFloat = 0
        for (i, segment) in segments.enumerated() {
            let x = edge.rounded()
            edge += widths[i]
            segment.frame = NSRect(x: x, y: 0, width: edge.rounded() - x, height: Self.height)
            segment.display(expanded: segment.key == selection)
            edge += Self.gap
        }
    }
}

private final class ToolSegment: ActionButton {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    let key: String
    private(set) var tokens: Int64 = 0
    private let mark: BrandIcon
    private let name: NSTextField
    private let count = UI.label("", 11, .medium, .white)
    private let tint: NSColor
    private var compact = ""
    private var exact = ""
    private var expanded = false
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
            tint = NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.34, brightness: 0.86, alpha: 1)
        } else {
            tint = color.blended(withFraction: 0.28, of: .init(white: 0.78, alpha: 1)) ?? color
        }
        super.init("", action: action)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 12
        isBordered = false
        hoverBackground = false
        if mark.image?.isTemplate == true { mark.contentTintColor = NSColor.white.withAlphaComponent(0.94) }
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        count.textColor = NSColor.white.withAlphaComponent(0.86)
        count.alignment = .center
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
        compact = compactTokens(tokens)
        exact = tokens.formatted(.number.locale(Localization.locale))
        let share = total > 0 ? (Double(tokens) / total).formatted(.percent.precision(.fractionLength(0...2)).locale(Localization.locale)) : nil
        toolTip = [clientName(key), exact + " toks", share].compactMap { $0 }.joined(separator: " · ")
        setAccessibilityValue(exact + " toks")
    }

    func minimumWidth(expanded: Bool) -> CGFloat {
        count.stringValue = expanded ? exact : compact
        let header = expanded ? ceil(name.intrinsicContentSize.width) + 24 : 16
        return max(40, max(ceil(count.intrinsicContentSize.width), header) + 16)
    }

    func display(expanded: Bool) {
        self.expanded = expanded
        setAccessibilitySelected(expanded)
        name.isHidden = !expanded
        let labelWidth = expanded ? ceil(name.intrinsicContentSize.width) + 6 : 0
        let center = bounds.midX
        mark.frame.origin = NSPoint(x: floor(center - (16 + labelWidth) / 2), y: 9)
        name.frame = NSRect(x: mark.frame.maxX + 6, y: 8, width: labelWidth, height: 18)
        count.frame = NSRect(x: 4, y: 29, width: bounds.width - 8, height: 17)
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
        count.textColor = NSColor.white.withAlphaComponent(expanded || hovered ? 0.98 : 0.86)
        name.textColor = NSColor.white.withAlphaComponent(0.96)
    }

    override func draw(_ dirtyRect: NSRect) {
        let insetRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: 12, yRadius: 12)
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        NSColor.black.withAlphaComponent(reduceTransparency ? 0.45 : 0.30).setFill()
        path.fill()

        let tintAlpha: CGFloat = expanded ? 0.24 : isHighlighted ? 0.22 : hovered ? 0.18 : 0.11
        tint.withAlphaComponent(tintAlpha).setFill()
        path.fill()

        // Subtle semantic bottom accent bar so proportional tool colors remain legible without looking loud.
        let barInset: CGFloat = min(10, max(6, bounds.width * 0.16))
        let barWidth = max(8, bounds.width - barInset * 2)
        let barRect = NSRect(x: (bounds.width - barWidth) / 2, y: bounds.height - 3.5, width: barWidth, height: 2)
        let barAlpha: CGFloat = expanded ? 0.88 : hovered ? 0.70 : 0.48
        tint.withAlphaComponent(barAlpha).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 1, yRadius: 1).fill()

        path.lineWidth = 0.5
        if expanded {
            tint.withAlphaComponent(0.45).setStroke()
        } else {
            let strokeAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                ? 0.30 : (hovered ? 0.18 : 0.08)
            NSColor.white.withAlphaComponent(strokeAlpha).setStroke()
        }
        path.stroke()
    }
}
