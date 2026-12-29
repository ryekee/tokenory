// [INPUT]: AppKit controls with closures, choices, native views and localized strings.
// [OUTPUT]: Click-triggered icon motion, bounded scroll restoration, shared layout, cards, selection, popovers, Fast indicator, status and error controls.
// [POS]: Stateless building blocks for workspaces. Controllers own data and tasks.
import AppKit
import Observation

extension NSScrollView {
    // Saved positions may include elastic overscroll or belong to a longer document.
    func restorePosition(_ origin: NSPoint) {
        let proposed = NSRect(origin: origin, size: contentView.bounds.size)
        contentView.scroll(to: contentView.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(contentView)
    }
}

@MainActor
enum UI {
    static func label(
        _ value: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular,
        _ color: NSColor = .labelColor, wrap: Bool = false
    ) -> NSTextField {
        let label = wrap ? NSTextField(wrappingLabelWithString: value) : NSTextField(labelWithString: value)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        label.maximumNumberOfLines = wrap ? 0 : 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func row(_ children: [NSView], gap: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: children)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = gap
        return s
    }
    static func column(_ children: [NSView], gap: CGFloat = 12, inset: CGFloat = 0) -> NSStackView {
        let s = NSStackView(views: children)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = gap
        s.edgeInsets = .init(top: inset, left: inset, bottom: inset, right: inset)
        return s
    }
    static func gap() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }
    static func rule() -> NSBox {
        let rule = NSBox()
        rule.boxType = .separator
        return rule
    }
    static func spinner() -> NSProgressIndicator {
        let spin = NSProgressIndicator()
        spin.style = .spinning
        spin.controlSize = .small
        spin.isDisplayedWhenStopped = false
        spin.sizeToFit()
        return spin
    }
    static func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton("", action: action)
        switch symbol {
        case "chevron.left": b.image = line(.chevronLeft, size: 14)
        case "chevron.right": b.image = line(.chevronRight, size: 14)
        case "xmark": b.image = line(.close, size: 14)
        case "info.circle": b.image = line(.info, size: 15)
        default: b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        }
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.setAccessibilityLabel(label)
        b.toolTip = label
        return b
    }
    static func line(_ glyph: DesktopLineGlyph, size: CGFloat = 16) -> NSImage {
        NativeImage.asset(glyph.assetName, size: size, template: true)
    }

    static func card(_ content: NSView, insets: CGFloat = 18, color: NSColor = WorkspaceStyle.surface) -> NativeCard {
        let card = NativeCard()
        card.fill = color
        content.pin(to: card, inset: insets)
        return card
    }
    static func fade(_ view: NSView, duration: TimeInterval = DashboardMotion.loadDuration) {
        guard
            let duration = DashboardMotion.duration(
                duration, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        view.wantsLayer = true
        view.layer?.add(transition, forKey: "content")
    }
    static func scroll(_ document: NSView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        let clip = FlippedClip()
        clip.drawsBackground = false
        scroll.contentView = clip
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
        ])
        return scroll
    }
    private final class FlippedClip: NSClipView { override var isFlipped: Bool { true } }
}

extension NSView {
    func pin(to parent: NSView, inset: CGFloat = 0) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }
    @discardableResult func sized(_ width: CGFloat? = nil, _ height: CGFloat? = nil) -> Self {
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
        return self
    }
}
extension NSStackView {
    func addWide(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor, constant: -edgeInsets.left - edgeInsets.right).isActive = true
    }
    func clearRows() {
        for child in arrangedSubviews {
            removeArrangedSubview(child)
            child.removeFromSuperview()
        }
    }
}

class TopView: NSView {
    override var isFlipped: Bool { true }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override init(frame: NSRect) { super.init(frame: frame) }
}

class NativeCard: TopView {
    var fill: NSColor = WorkspaceStyle.surface { didSet { needsDisplay = true } }
    var radius: CGFloat = WorkspaceStyle.panelRadius { didSet { needsLayout = true; needsDisplay = true } }
    var strokeColor: NSColor? { didSet { needsDisplay = true } }
    var showsShadow: Bool = true { didSet { needsLayout = true; needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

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
            layer.backgroundColor = fill.cgColor
            let border = strokeColor ?? WorkspaceStyle.cardBorder
            layer.borderWidth = border.alphaComponent > 0 ? 0.5 : 0
            layer.borderColor = border.cgColor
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

final class FastMark: NSImageView {
    init(_ id: String) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        contentTintColor = WorkspaceStyle.fastUsage
        identifier = .init(id)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("fast.title"))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

class ActionButton: IconButton {
    var invoke: () -> Void
    private(set) var popup: NSPopover? {
        didSet {
            let center = NotificationCenter.default
            if let oldValue {
                center.removeObserver(self, name: NSPopover.didCloseNotification, object: oldValue)
            }
            if let popup {
                center.addObserver(self, selector: #selector(popoverClosed(_:)),
                                   name: NSPopover.didCloseNotification, object: popup)
            }
        }
    }

    @objc private func popoverClosed(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, popup === closed else { return }
        popup = nil
    }

    var hoverBackground = true
    var hoverCornerRadius: CGFloat = 6
    private var hoverTracking: NSTrackingArea?
    private var pointerInside = false

    init(_ label: String, action: @escaping () -> Void) {
        invoke = action
        super.init(frame: .zero)
        title = label
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        self.action = #selector(performAction)
        focusRingType = .none
        sizeToFit()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func performAction() { invoke() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTracking == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        if !isBordered && hoverBackground { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        if !isBordered && hoverBackground { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if !isBordered && hoverBackground && isEnabled && (pointerInside || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: hoverCornerRadius, yRadius: hoverCornerRadius).fill()
        }
        super.draw(dirtyRect)
    }

    @discardableResult
    func present(_ view: NSView, size: NSSize? = nil, edge: NSRectEdge = .minY) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        let controller = NSViewController()
        controller.view = view
        popover.contentViewController = controller
        popover.contentSize = size ?? view.fittingSize
        popup?.performClose(nil)
        popup = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: edge)
        let popoverWindow = popover.contentViewController?.view.window
        popoverWindow?.initialFirstResponder = nil
        popoverWindow?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak popoverWindow] in
            popoverWindow?.makeFirstResponder(nil)
        }
        return popover
    }
}

final class SearchBox: NSSearchField, NSSearchFieldDelegate {
    var didChange: (String) -> Void = { _ in }
    var submit: () -> Void = {}
    init(_ prompt: String) {
        super.init(frame: .zero)
        placeholderString = prompt
        setAccessibilityLabel(prompt)
        delegate = self
        target = self
        action = #selector(search)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func controlTextDidChange(_ obj: Notification) { didChange(stringValue) }
    @objc private func search() {
        if let event = NSApp.currentEvent, event.type == .keyDown, [36, 76].contains(event.keyCode) { submit() }
    }
}

final class ChoiceRow: ActionButton {
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var checkmark: NSView?
    init(_ title: String, selected: Bool, icon: NSImage? = nil, subtitle: String? = nil, action: @escaping () -> Void) {
        super.init(title, action: action)
        hoverBackground = false
        isBordered = false
        alignment = .left
        lineBreakMode = .byTruncatingTail
        let contents = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.labelColor,
            ])
        if let subtitle {
            contents.append(
                NSAttributedString(
                    string: "\n" + subtitle,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]))
        }
        attributedTitle = contents
        image = icon
        if icon != nil { imagePosition = .imageLeading }
        if selected {
            let mark = DesktopLineSymbol(.check, size: 13)
            addSubview(mark)
            checkmark = mark
            setAccessibilityValue(1)
        }
        heightAnchor.constraint(equalToConstant: subtitle == nil ? 27 : 44).isActive = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    override func layout() {
        super.layout()
        checkmark?.frame.origin = CGPoint(x: bounds.width - 23, y: round((bounds.height - 13) / 2))
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            WorkspaceStyle.selection.withAlphaComponent(0.13).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        NSGraphicsContext.saveGraphicsState()
        bounds.insetBy(dx: 10, dy: 0).divided(atDistance: max(0, bounds.width - 39), from: .minXEdge).slice.clip()
        NSGraphicsContext.current?.cgContext.translateBy(x: 10, y: 0)
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class WorkspaceDropdown<Value: Hashable>: ActionButton {
    private var current: Value
    let options: [Value]
    private let name: (Value) -> String
    private let change: (Value) -> Void
    private let preferredWidth: CGFloat
    var icon: ((Value) -> NSImage?)?
    var searchPrompt: String?
    var noResults = L("filter.no_models")
    var popoverWidth: CGFloat = 0
    var selection: Value { current }
    override var intrinsicContentSize: NSSize { .init(width: preferredWidth, height: 26) }

    init(
        value: Value, options: [Value], width: CGFloat, title: @escaping (Value) -> String,
        onChange: @escaping (Value) -> Void
    ) {
        current = value
        self.options = options
        preferredWidth = width
        name = title
        change = onChange
        super.init("", action: {})
        invoke = { [weak self] in self?.open() }
        setSelection(value)
        let chevron = DesktopLineSymbol(.chevronDown, size: 12)
        chevron.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevron)
        chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).isActive = true
        chevron.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        alignment = .left
        lineBreakMode = .byTruncatingTail
        setContentHuggingPriority(.required, for: .horizontal)
    }
    func setSelection(_ value: Value) {
        current = value
        let string = name(value)
        title = " " + string + "     "
        setAccessibilityValue(string)
        toolTip = string
    }
    private func open() {
        let rows = UI.column([], gap: 2, inset: 6)
        let root = UI.column([], gap: 0)
        let w = max(180, preferredWidth, popoverWidth, searchPrompt == nil ? 0 : 330)
        let search = searchPrompt.map { SearchBox($0) }
        if let search {
            root.addWide(UI.column([search.sized(w - 24)], inset: 12))
            root.addWide(UI.rule())
        }
        let scroll = UI.scroll(rows)
        let height = scroll.heightAnchor.constraint(equalToConstant: min(300, CGFloat(options.count) * 29 + 12))
        height.isActive = true
        root.addWide(scroll)
        root.sized(w)
        let build: (String) -> Void = { [weak self, weak rows, weak root] query in
            guard let self, let rows else { return }
            rows.clearRows()
            let matches = self.options.filter { query.isEmpty || self.name($0).localizedCaseInsensitiveContains(query) }
            for option in matches {
                rows.addWide(
                    ChoiceRow(self.name(option), selected: option == self.current, icon: self.icon?(option)) { [weak self] in
                        self?.popup?.performClose(nil)
                        self?.setSelection(option)
                        self?.change(option)
                    })
            }
            if matches.isEmpty {
                rows.addWide(UI.column([UI.label(self.noResults, 12, .regular, .secondaryLabelColor)], inset: 10))
            }
            if query.isEmpty {
                height.constant = min(300, CGFloat(max(1, matches.count)) * 29 + 12)
                if self.popup?.isShown == true, let root { self.popup?.contentSize = root.fittingSize }
            }
        }
        search?.didChange = build
        search?.submit = { [weak rows] in (rows?.arrangedSubviews.first as? NSButton)?.performClick(nil) }
        build("")
        present(root, edge: .maxY)
    }
}
