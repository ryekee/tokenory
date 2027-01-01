// [INPUT]: Native controls and the current workspace palette.
// [OUTPUT]: Shared text styles, content-sized text and symbol actions, stable menu groups, aligned rows, draggable switches with native focus rings, previews and disclosures.
// [POS]: Presentation helpers for preferences and the subscription reminder switch.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

/// Limits observation to the affected card. Deferred updates use the committed value,
/// and release the old controls and their callbacks when switching panes.
@MainActor
final class PrefRegion: NSView {
    private let build: () -> NSView

    init(_ build: @escaping () -> NSView) {
        self.build = build
        super.init(frame: .zero)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let next = withObservationTracking {
            build()
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        subviews.forEach { $0.removeFromSuperview() }
        Pref.pin(next, in: self)
    }
}

@MainActor
final class PrefSurface: NSView {
    let color: NSColor
    let radius: CGFloat
    private let outline: Bool
    private let strokeColor: NSColor?
    private let showsShadow: Bool

    init(_ color: NSColor, radius: CGFloat = 0, outline: Bool = false, strokeColor: NSColor? = nil, shadow: Bool = false) {
        self.color = color
        self.radius = radius
        self.outline = outline
        self.strokeColor = strokeColor
        self.showsShadow = shadow
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        updateShadowPath()
    }

    override func updateLayer() {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.cornerCurve = .continuous
            layer.cornerRadius = radius
            layer.backgroundColor = color.cgColor
            if outline || strokeColor != nil {
                let border = strokeColor ?? WorkspaceStyle.cardBorder
                layer.borderWidth = border.alphaComponent > 0 ? 0.5 : 0
                layer.borderColor = border.cgColor
            } else {
                layer.borderWidth = 0
                layer.borderColor = nil
            }
            layer.shadowOpacity = (showsShadow && radius > 0) ? WorkspaceStyle.cardShadowOpacity(dark: dark) : 0
            if showsShadow { layer.masksToBounds = false }
            layer.shadowOffset = CGSize(width: 0, height: 2)
            layer.shadowRadius = 6
        }
        updateShadowPath()
    }

    private func updateShadowPath() {
        guard let layer else { return }
        if showsShadow, radius > 0, bounds.width > 0, bounds.height > 0 {
            let clamped = min(radius, min(bounds.width, bounds.height) / 2)
            layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
        } else {
            layer.shadowPath = nil
        }
    }
}

@MainActor
class PrefButton: WorkspaceButton {
    var callback: (PrefButton) -> Void
    var hover: Bool {
        get { hoverBackground }
        set { hoverBackground = newValue }
    }

    init(_ title: String, _ action: @escaping (PrefButton) -> Void) {
        callback = action
        super.init(frame: .zero)
        self.title = title
        hoverBackground = false
        hoverCornerRadius = WorkspaceStyle.fieldRadius
        font = WorkspaceType.control
        bezelStyle = .rounded
        target = self
        self.action = #selector(invoke)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func invoke() { callback(self) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

/// One accessible choice per illustration. The sample cannot initiate actions.
class PrefPreviewButton: PrefButton {
    let label: NSTextField
    private let preview: NSView
    private let previewSize: CGSize
    private let maxScale: CGFloat
    var selected = false {
        didSet {
            label.textColor = selected ? WorkspaceStyle.selection : WorkspaceStyle.text
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }
    override var isFlipped: Bool { true }
    override func accessibilityValue() -> Any? { NSNumber(value: selected) }

    init(title: String, id: String, preview: NSView, size: CGSize, maxScale: CGFloat, action: @escaping () -> Void) {
        label = Pref.text(title, size: 12, weight: .semibold)
        self.preview = preview
        previewSize = size
        self.maxScale = maxScale
        super.init("") { _ in action() }
        hover = true
        isBordered = false
        focusRingType = .none
        identifier = .init(id)
        setAccessibilityIdentifier(id)
        label.alignment = .center
        label.setAccessibilityElement(false)
        addSubview(preview)
        addSubview(label)
        // The preview and caption are decoration. AppKit otherwise exposes only the container.
        setAccessibilityElement(true)
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
        setAccessibilityChildren([])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let scale = min(maxScale, max(0, bounds.width - 14) / previewSize.width)
        let width = previewSize.width * scale, height = previewSize.height * scale
        preview.frame = .init(x: (bounds.midX - width / 2).rounded(), y: (32 - height / 2).rounded(),
                              width: width, height: height)
        preview.bounds = .init(origin: .zero, size: previewSize)
        label.frame = .init(x: 4, y: 58, width: max(0, bounds.width - 8), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        WorkspaceStyle.surface.setFill()
        shape.fill()
        if selected {
            WorkspaceStyle.sidebarSelectionFill.setFill()
            shape.fill()
        }
        (selected ? WorkspaceStyle.selection : WorkspaceStyle.cardBorder).setStroke()
        shape.lineWidth = selected ? 1.5 : 0.5
        shape.stroke()
        super.draw(dirtyRect)
    }
}

/// The native switch button owns keyboard activation, target/action and accessibility.
/// A caption, when present, shares the same hit area and accessibility element.
final class PrefSwitch: NSButton {
    var change: ((Bool) -> Void)?
    private var press: NSPoint?
    private var drag: CGFloat?
    private let grip = CALayer()
    private let ridges = CAShapeLayer()
    private var active: Bool { state == .on }
    private var track: CGRect {
        let width = min(40, bounds.width), height = min(21, bounds.height)
        return .init(x: bounds.maxX - width, y: (bounds.midY - height / 2).rounded(.down), width: width, height: height)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        setButtonType(.switch)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        isBordered = false
        focusRingType = .exterior
        font = WorkspaceType.row
        wantsLayer = true
        grip.cornerCurve = .continuous
        grip.cornerRadius = 5
        grip.shadowOpacity = 0.15
        grip.shadowOffset = .init(width: 0, height: -0.5)
        grip.shadowRadius = 1
        ridges.lineWidth = 1
        ridges.lineCap = .round
        grip.addSublayer(ridges)
        layer?.addSublayer(grip)
        target = self
        action = #selector(invoke)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var focusRingMaskBounds: NSRect { track }
    override func drawFocusRingMask() { WorkspaceBezel.focusMask(track) }
    @objc private func invoke() { change?(active) }
    override func accessibilityValue() -> Any? { NSNumber(value: active) }
    override var intrinsicContentSize: NSSize {
        .init(width: title.isEmpty ? 40 : super.intrinsicContentSize.width + 34, height: 22)
    }
    override var state: NSControl.StateValue {
        didSet { if oldValue != state { positionGrip(animated: true) } }
    }
    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled {
                press = nil
                drag = nil
                grip.removeAnimation(forKey: "travel")
            }
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        positionGrip(animated: false)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    private func positionGrip(animated: Bool) {
        guard track.height >= 10, track.width >= 10 else { return }
        let face = track.insetBy(dx: 2, dy: 2)
        let width = min(19, face.width * 0.55)
        let progress = drag ?? (active ? CGFloat(1) : 0)
        let x = face.minX + (face.width - width) * progress
        let oldX = grip.presentation()?.position.x ?? grip.position.x
        let moved = grip.frame.minX != x
        let move = moved && animated && isEnabled && !grip.bounds.isEmpty && window != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        grip.frame = .init(x: x, y: face.minY, width: width, height: face.height)
        grip.opacity = isEnabled ? 1 : 0.55
        let path = CGMutablePath()
        for offset: CGFloat in [-3, 0, 3] {
            let mid = grip.bounds.midX + offset
            path.move(to: .init(x: mid, y: grip.bounds.midY - 3.5))
            path.addLine(to: .init(x: mid, y: grip.bounds.midY + 3.5))
        }
        ridges.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance {
            grip.backgroundColor = WorkspaceStyle.surface.cgColor
            ridges.strokeColor = WorkspaceStyle.text.withAlphaComponent(0.30).cgColor
        }
        if move {
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.fromValue = oldX
            slide.toValue = grip.position.x
            slide.duration = 0.14
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            grip.add(slide, forKey: "travel")
        } else if drag != nil { grip.removeAnimation(forKey: "travel") }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let on = drag.map { $0 >= 0.5 } ?? active
        let color = on ? WorkspaceStyle.selection : WorkspaceStyle.text.withAlphaComponent(contrast ? 0.39 : 0.16)
        let shape = NSBezierPath(roundedRect: track, xRadius: 7, yRadius: 7)
        color.withAlphaComponent(color.alphaComponent * (isEnabled ? 1 : 0.42)).setFill()
        shape.fill()
        if contrast || isHighlighted || press != nil {
            WorkspaceStyle.text.withAlphaComponent(contrast ? 0.65 : 0.25).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
        guard !title.isEmpty, let font else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: isEnabled ? WorkspaceStyle.text : NSColor.disabledControlTextColor,
            .paragraphStyle: style
        ]
        let height = (title as NSString).size(withAttributes: attributes).height
        (title as NSString).draw(in: .init(x: 0, y: floor(bounds.midY - height / 2),
                                         width: max(0, track.minX - 8), height: ceil(height)), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard track.contains(point) else { return super.mouseDown(with: event) }
        press = point
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press, isEnabled else { return }
        let x = convert(event.locationInWindow, from: nil).x
        guard drag != nil || abs(x - press.x) > 2 else { return }
        drag = min(1, max(0, (active ? 1 : 0) + (x - press.x) / max(1, track.width - grip.bounds.width - 4)))
        positionGrip(animated: false)
    }
    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        let end = convert(event.locationInWindow, from: nil)
        let inside = drag == nil ? track.insetBy(dx: -4, dy: -4).contains(end) : abs(end.y - track.midY) <= 24
        let next = drag.map { $0 >= 0.5 } ?? !active
        press = nil
        drag = nil
        guard isEnabled, inside, next != active else {
            positionGrip(animated: true)
            return
        }
        state = next ? .on : .off
        _ = sendAction(action, to: target)
    }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        // AppKit may toggle its cell directly on Space and VoiceOver activation.
        positionGrip(animated: true)
        return super.sendAction(action, to: target)
    }
}

private final class PrefMenuItem: NSMenuItem {
    var change: (() -> Void)?
    @objc func invoke() { change?() }
}

/// A small availability dot keeps the service name and disclosure aligned even when no status is known.
final class PrefServiceIcon: TopView {
    private let ring = PrefSurface(WorkspaceStyle.surface, radius: 4.5)
    private var current: Bool?

    init(_ id: String, kind: BrandKind) {
        super.init(frame: NSRect(x: 0, y: 0, width: 21, height: 21))
        sized(21, 21)
        let logo = BrandIcon(name: id, kind: kind, size: 18)
        logo.frame.origin.y = 1
        addSubview(logo)
        ring.frame = .init(x: 12, y: 12, width: 9, height: 9)
        ring.isHidden = true
        addSubview(ring)
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func showStatus(current next: Bool?) {
        guard current != next else { return }
        current = next
        ring.isHidden = next == nil
        ring.subviews.forEach { $0.removeFromSuperview() }
        guard let next else { return }
        let dot = PrefSurface(next ? WorkspaceStyle.otherDevices : .tertiaryLabelColor, radius: 3)
        dot.frame = .init(x: 1.5, y: 1.5, width: 6, height: 6)
        ring.addSubview(dot)
    }
}

/// Keep the button and its focus in place while showing an inline editor below it.
class PrefDisclosure: NSView {
    let button: PrefButton
    private let arrow = Pref.symbol("chevron.right", size: 10)
    private var closedEdge: NSLayoutConstraint!
    private(set) var editor: NSView?

    init(_ title: String, label: NSView?, open: Bool, change: @escaping () -> Void) {
        button = PrefButton("") { _ in change() }
        super.init(frame: .zero)
        button.hover = true
        button.isBordered = false
        button.setAccessibilityLabel(title)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.init(1), for: .horizontal)
        var elements: [NSView] = [label ?? Pref.text(title, weight: .semibold)]
        if label == nil { elements.append(Pref.space()) }
        elements.append(arrow)
        Pref.pin(Pref.row(elements), in: button, x: 10, y: 4)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        // Extend the hover area into the padding without moving the visible edges.
        closedEdge = button.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -10),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 10),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: Pref.controlHeight),
            closedEdge
        ])
        showExpanded(open)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func showExpanded(_ open: Bool) {
        arrow.image = UI.line(open ? .chevronDown : .chevronRight, size: 12)
        button.setAccessibilityExpanded(open)
        button.setAccessibilityValue(L(open ? "state.expanded" : "state.collapsed"))
    }

    func setEditor(_ next: NSView?, indent: CGFloat = 0) {
        editor?.removeFromSuperview()
        editor = next
        showExpanded(next != nil)
        closedEdge.isActive = next == nil
        guard let next else { return }
        next.translatesAutoresizingMaskIntoConstraints = false
        addSubview(next)
        NSLayoutConstraint.activate([
            next.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent),
            next.trailingAnchor.constraint(equalTo: trailingAnchor),
            next.topAnchor.constraint(equalTo: button.bottomAnchor, constant: 2),
            next.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }
}

@MainActor
enum Pref {
    static let inset = WorkspaceLayout.card
    static let cardGap = WorkspaceLayout.section
    static let controlGap = WorkspaceLayout.related
    static let controlHeight = WorkspaceLayout.controlHeight
    static let rowHeight = WorkspaceLayout.row
    // The General selectors share one leading edge even when their current choices are short.
    static var menuWidth: CGFloat {
        let titles = AppAppearance.allCases.map(\.title) + MenuBarIconStyle.allCases.map(\.title) + AppLanguage.allCases.map(\.title)
        return max(120, titles.map { WorkspaceMenuLabel.width(for: $0, preview: true) }.max() ?? 0)
    }
    static var wideMenuWidth: CGFloat { 2 * menuWidth + controlGap }

    /// Related selectors share a width. Commands reserve space for their own title and state changes.
    @discardableResult
    static func fitControl<C: NSControl>(_ control: C, width: CGFloat? = nil) -> C {
        control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            control.widthAnchor.constraint(equalToConstant: width ?? ceil(control.intrinsicContentSize.width)),
            control.heightAnchor.constraint(equalToConstant: controlHeight)
        ])
        return control
    }

    static func pin(_ child: NSView, in parent: NSView, x: CGFloat = 0, y: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: x),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -x),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: y),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -y)
        ])
    }

    static func layoutPreviews(_ buttons: [PrefPreviewButton], in bounds: NSRect) {
        guard !buttons.isEmpty else { return }
        let space = controlGap
        let stride = (bounds.width + space) / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            let left = (stride * CGFloat(index)).rounded()
            let right = (stride * CGFloat(index + 1)).rounded() - space
            button.frame = NSRect(x: left, y: 0, width: max(0, right - left), height: bounds.height)
        }
    }

    static func column(_ items: [NSView], gap: CGFloat = WorkspaceLayout.group) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.distribution = .fill
        stack.alignment = .leading
        stack.spacing = gap
        stack.detachesHiddenViews = false
        stack.setHuggingPriority(.init(1), for: .horizontal)
        for item in items {
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    static func row(_ items: [NSView], gap: CGFloat = controlGap, top: Bool = false) -> NSStackView {
        let stack = NSStackView(views: items)
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = top ? .top : .centerY
        stack.spacing = gap
        stack.setHuggingPriority(.init(1), for: .horizontal)
        return stack
    }

    static func space() -> NSView {
        let view = NSView()
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        return view
    }

    static func card(_ items: [NSView], gap: CGFloat = WorkspaceLayout.group) -> NSView {
        let container = PrefSurface(WorkspaceStyle.surface, radius: WorkspaceStyle.panelRadius, outline: true, shadow: true)
        pin(column(items, gap: gap), in: container, x: inset, y: WorkspaceLayout.group)
        return container
    }

    /// Simple options share a row rhythm. Longer descriptions and previews can grow.
    static func options(_ rows: [NSView], height: CGFloat = rowHeight) -> NSView {
        let card = PrefSurface(WorkspaceStyle.surface, radius: WorkspaceStyle.panelRadius, outline: true, shadow: true)
        var lines: [NSView] = []
        for item in rows {
            if !lines.isEmpty {
                let line = PrefSurface(WorkspaceStyle.rowHairline)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                lines.append(line)
            }
            if item is PrefSwitch || item is PrefDisclosure {
                let header: NSView = (item as? PrefDisclosure)?.button ?? item
                header.heightAnchor.constraint(equalToConstant: height).isActive = true
                lines.append(item)
                continue
            }
            let row = NSView()
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            item.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(item)
            NSLayoutConstraint.activate([
                item.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                item.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                item.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                item.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: (height - controlHeight) / 2)
            ])
            lines.append(row)
        }
        pin(column(lines, gap: 0), in: card, x: inset, y: 2)
        return card
    }

    static func divider() -> NSBox {
        let view = NSBox()
        view.boxType = .separator
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }

    static func text(_ value: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                     color: NSColor = .labelColor, wrap: Bool = false, selectable: Bool = false) -> NSTextField {
        text(value, font: WorkspaceStyle.rounded(size, weight), color: color, wrap: wrap, selectable: selectable)
    }

    static func text(_ value: String, font: NSFont, color: NSColor = .labelColor,
                     wrap: Bool = false, selectable: Bool = false) -> NSTextField {
        let field = UI.label(value, font: font, color: color, wrap: wrap)
        field.isSelectable = selectable
        if !wrap { field.lineBreakMode = .byTruncatingMiddle }
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }

    static func note(_ value: String, size: CGFloat = WorkspaceType.caption.pointSize, selectable: Bool = false) -> NSTextField {
        text(value, size: size, color: WorkspaceStyle.subtext, wrap: true, selectable: selectable)
    }

    static func explanation(_ title: String, _ detail: String, feedback: String? = nil, selectable: Bool = false) -> NSStackView {
        let message = note(feedback ?? detail, selectable: selectable)
        if feedback != nil {
            // Reserve the original caption's wrapped height at the current width.
            let original = note(detail)
            original.isHidden = true
            original.translatesAutoresizingMaskIntoConstraints = false
            message.addSubview(original)
            NSLayoutConstraint.activate([
                original.leadingAnchor.constraint(equalTo: message.leadingAnchor),
                original.topAnchor.constraint(equalTo: message.topAnchor),
                original.widthAnchor.constraint(equalTo: message.widthAnchor),
                message.heightAnchor.constraint(greaterThanOrEqualTo: original.heightAnchor)
            ])
        }
        return column([text(title, size: 13, weight: .semibold), message], gap: WorkspaceLayout.captionGap)
    }

    static func symbol(_ name: String, size: CGFloat = 14) -> NSImageView {
        if name == "chevron.down" || name == "chevron.right" {
            let glyph = DesktopLineSymbol(name == "chevron.down" ? .chevronDown : .chevronRight, size: size + 2)
            glyph.contentTintColor = .secondaryLabelColor
            glyph.setContentHuggingPriority(.required, for: .horizontal)
            glyph.setContentCompressionResistancePriority(.required, for: .horizontal)
            return glyph
        }
        let view = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
        view.symbolConfiguration = .init(pointSize: size, weight: .regular)
        view.contentTintColor = .secondaryLabelColor
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setAccessibilityElement(false)
        return view
    }

    static func brand(_ name: String, _ kind: BrandKind, title: String? = nil, size: CGFloat = 14,
                      selectable: Bool = false) -> NSStackView {
        let label = text(title ?? name, size: size == 18 ? 13 : 12, weight: size == 18 ? .semibold : .regular,
                         wrap: selectable, selectable: selectable)
        return row([BrandIcon(name: name, kind: kind, size: size).sized(size, size), label], gap: 6)
    }

    static func activity(_ active: Bool = true) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        indicator.isDisplayedWhenStopped = false
        indicator.widthAnchor.constraint(equalToConstant: 16).isActive = true
        indicator.heightAnchor.constraint(equalToConstant: 16).isActive = true
        if active { indicator.startAnimation(nil) }
        return indicator
    }

    static func success(_ message: String) -> NSView {
        row([symbol("checkmark.circle"), note(message), space()])
    }

    static func cancelRecovery(_ cancel: @escaping () -> Void) -> ActionButton {
        action(L("action.cancel"), cancel)
    }

    static func retryRow(_ title: String, action: NSView) -> NSView {
        row([note(title), space(), action])
    }

    static func action(_ title: String, prominent: Bool = false, glyph: DesktopLineGlyph? = nil,
                       _ handler: @escaping () -> Void = {}) -> ActionButton {
        let button = ActionButton.command(title, prominent: prominent, action: handler)
        if let glyph { button.setActionSymbol(glyph) }
        return fitControl(button)
    }

    static func button(_ title: String, enabled: Bool = true, prominent: Bool = false, states: [String] = [],
                       _ handler: @escaping () -> Void) -> PrefButton {
        let button = PrefButton(title) { _ in handler() }
        button.styleAction(prominent: prominent)
        button.isEnabled = enabled
        let reserved = ([title] + states).map(WorkspaceBezel.actionWidth).max()
        return fitControl(button, width: reserved)
    }

    static func toggle(_ key: String, value: Bool, enabled: Bool = true, change: @escaping (Bool) -> Void) -> PrefSwitch {
        let control = PrefSwitch()
        control.controlSize = .small
        control.state = value ? .on : .off
        control.isEnabled = enabled
        control.setAccessibilityLabel(L(key))
        control.change = change
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    // Non-blocking failures share the existing control row. Show details on demand.
    static func issueInfo(_ message: String) -> ActionButton {
        let button = ActionButton("", action: {})
        button.image = UI.line(.alert, size: 14)
        button.imagePosition = .imageOnly
        button.contentTintColor = WorkspaceStyle.warning
        button.isBordered = false
        button.toolTip = message
        button.setAccessibilityLabel(message)
        button.sized(22, 20)
        button.invoke = { [weak button] in
            let label = note(message, selectable: true)
            label.preferredMaxLayoutWidth = 240
            let content = NSView()
            pin(label.sized(240), in: content, x: 14, y: 12)
            _ = button?.present(content)
        }
        return button
    }

    static func toggleRow(_ key: String, value: Bool, issue: String? = nil, change: @escaping (Bool) -> Void) -> NSView {
        let control = toggle(key, value: value, change: change)
        if let issue { return row([text(L(key)), issueInfo(issue), space(), control]) }
        control.title = L(key)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return control
    }

    static func valueRow(_ key: String, _ control: NSView) -> NSStackView {
        let label = text(L(key), font: WorkspaceType.row, color: WorkspaceStyle.text)
        return row([label, space(), control])
    }

    static func dropdown<T: Hashable>(_ key: String, _ value: T, _ options: [T], width: CGFloat? = nil,
                                      preview: ((T) -> NSImage?)? = nil, title: @escaping (T) -> String,
                                      change: @escaping (T) -> Void) -> WorkspaceDropdown<T> {
        weak var trigger: WorkspaceDropdown<T>?
        let preferred = width ?? max(menuWidth, ([value] + options).map {
            WorkspaceMenuLabel.width(for: title($0), preview: preview != nil)
        }.max() ?? 0)
        let button = WorkspaceDropdown(value: value, options: options, width: preferred, title: title) { selected in
            if let preview { trigger?.image = preview(selected) }
            change(selected)
        }
        if let preview {
            trigger = button
            button.icon = preview
            button.image = preview(value)
            button.imagePosition = .imageLeading
        }
        button.setAccessibilityLabel(L(key))
        return fitControl(button)
    }

    static func menu(_ title: String, enabled: Bool, actions: [(String, () -> Void)]) -> NSPopUpButton {
        let menu = WorkspaceCommandMenu(title: title)
        for (name, callback) in actions {
            let item = PrefMenuItem(title: name, action: #selector(PrefMenuItem.invoke), keyEquivalent: "")
            item.target = item
            item.change = callback
            menu.menu?.addItem(item)
        }
        menu.isEnabled = enabled
        menu.setAccessibilityLabel(title)
        return fitControl(menu, width: max(menuWidth, WorkspaceMenuLabel.width(for: title)))
    }

    static func disclosure(_ title: String, label: NSView? = nil, open: Bool,
                           change: @escaping () -> Void) -> NSView {
        PrefDisclosure(title, label: label, open: open, change: change)
    }

    static func reveal(_ view: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        UI.fade(view)
    }

    /// Keyboard Return always cancels a destructive step, including the scope chooser.
    static func confirm(_ window: NSWindow?, title: String, detail: String, actions: [String],
                        choose: @escaping (Int) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let cancel = alert.addButton(withTitle: L("action.cancel"))
        cancel.keyEquivalent = "\r"
        for action in actions { alert.addButton(withTitle: action).hasDestructiveAction = true }
        alert.beginSheetModal(for: window) { response in
            let choice = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue - 1
            if actions.indices.contains(choice) { choose(choice) }
        }
    }
}
