// [INPUT]: Native controls and the current workspace palette.
// [OUTPUT]: Click-animated setting controls, cards with exterior shadows, edge-aligned disclosure headers, contextual help and stable captions, value rows and cancellable native alerts.
// [POS]: Shared presentation helpers for the five preference panes.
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
        if window != nil, let scroll = enclosingScrollView { Pref.reveal(scroll) }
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
class PrefButton: IconButton {
    var callback: (PrefButton) -> Void
    var hover = false
    var isHovered = false
    private var tracking: NSTrackingArea?

    init(_ title: String, _ action: @escaping (PrefButton) -> Void) {
        callback = action
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        self.action = #selector(invoke)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func invoke() { callback(self) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hover else { return }
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if hover, isEnabled, isHovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.10 : 0.055).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
        super.draw(dirtyRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

private final class PrefSwitch: NSSwitch {
    var change: ((Bool) -> Void)?
    @objc func invoke() { change?(state == .on) }
}

private final class PrefMenuItem: NSMenuItem {
    var change: (() -> Void)?
    @objc func invoke() { change?() }
}

@MainActor
enum Pref {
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

    static func column(_ items: [NSView], gap: CGFloat = 14) -> NSStackView {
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

    static func row(_ items: [NSView], gap: CGFloat = 8, top: Bool = false) -> NSStackView {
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

    static func card(_ items: [NSView], gap: CGFloat = 14) -> NSView {
        let container = PrefSurface(WorkspaceStyle.surface, radius: WorkspaceStyle.panelRadius, outline: true, shadow: true)
        pin(column(items, gap: gap), in: container, x: 18, y: 18)
        return container
    }

    static func divider() -> NSBox {
        let view = NSBox()
        view.boxType = .separator
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }

    static func text(_ value: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                     color: NSColor = .labelColor, wrap: Bool = false, selectable: Bool = false) -> NSTextField {
        let field = wrap ? NSTextField(wrappingLabelWithString: value) : NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.isSelectable = selectable
        if !wrap { field.lineBreakMode = .byTruncatingMiddle }
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func note(_ value: String, size: CGFloat = 12, selectable: Bool = false) -> NSTextField {
        text(value, size: size, color: .secondaryLabelColor, wrap: true, selectable: selectable)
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
        return column([text(title, size: 12, weight: .semibold), message], gap: 6)
    }

    static func symbol(_ name: String, size: CGFloat = 14) -> NSImageView {
        if name == "chevron.down" || name == "chevron.right" {
            let glyph = DesktopLineSymbol(name == "chevron.down" ? .chevronDown : .chevronRight, size: size + 2)
            glyph.contentTintColor = .secondaryLabelColor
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
        let button = ActionButton(L("action.cancel"), action: cancel)
        button.bezelStyle = .rounded
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    static func retryRow(_ title: String, action: NSView) -> NSView {
        row([note(title), space(), action])
    }

    static func button(_ title: String, enabled: Bool = true, prominent: Bool = false,
                       _ handler: @escaping () -> Void) -> PrefButton {
        let button = PrefButton(title) { _ in handler() }
        button.isEnabled = enabled
        if prominent, enabled { button.bezelColor = WorkspaceStyle.selection }
        else { button.contentTintColor = WorkspaceStyle.selection }
        return button
    }

    static func toggle(_ key: String, value: Bool, enabled: Bool = true, change: @escaping (Bool) -> Void) -> NSSwitch {
        let control = PrefSwitch()
        control.controlSize = .small
        control.state = value ? .on : .off
        control.isEnabled = enabled
        control.setAccessibilityLabel(L(key))
        control.target = control
        control.action = #selector(PrefSwitch.invoke)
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
        var items: [NSView] = [text(L(key))]
        if let issue { items.append(issueInfo(issue)) }
        return row(items + [space(), toggle(key, value: value, change: change)])
    }

    static func dropdown<T: Hashable>(_ key: String, _ value: T, _ options: [T], width: CGFloat? = nil,
                                      title: @escaping (T) -> String, change: @escaping (T) -> Void) -> WorkspaceDropdown<T> {
        let button = WorkspaceDropdown(value: value, options: options,
                                       width: (width ?? dropdownWidth((options + [value]).map(title))) + 24,
                                       title: title, onChange: change)
        button.setAccessibilityLabel(L(key))
        return button
    }

    static func dropdownWidth(_ titles: [String]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return ceil(titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 18
    }

    static func menu(_ title: String, enabled: Bool, actions: [(String, () -> Void)]) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: true)
        menu.addItem(withTitle: title)
        for (name, callback) in actions {
            let item = PrefMenuItem(title: name, action: #selector(PrefMenuItem.invoke), keyEquivalent: "")
            item.target = item
            item.change = callback
            menu.menu?.addItem(item)
        }
        menu.isEnabled = enabled
        menu.contentTintColor = WorkspaceStyle.selection
        menu.setAccessibilityLabel(title)
        menu.setContentCompressionResistancePriority(.required, for: .horizontal)
        menu.setContentHuggingPriority(.required, for: .horizontal)
        return menu
    }

    static func disclosure(_ title: String, label: NSView? = nil, open: Bool, chevron: Bool = true,
                           change: @escaping () -> Void) -> NSView {
        let button = PrefButton("") { _ in change() }
        button.hover = true
        button.isBordered = false
        button.setAccessibilityLabel(title)
        button.setAccessibilityValue(L(open ? "state.expanded" : "state.collapsed"))
        var elements: [NSView] = [label ?? text(title, size: 12, weight: .semibold)]
        if chevron { elements += [space(), symbol(open ? "chevron.down" : "chevron.right", size: 10)] }
        pin(row(elements), in: button, x: 10, y: chevron ? 4 : 10)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: chevron ? 28 : 40).isActive = true
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.init(1), for: .horizontal)
        guard chevron else { return button }
        // Extend the hover and hit area into the card padding, keeping the text on the card grid.
        let header = NSView()
        pin(button, in: header, x: -10)
        return header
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
