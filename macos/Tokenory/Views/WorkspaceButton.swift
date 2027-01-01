// [INPUT]: Native AppKit button states, localized titles and the workspace palette.
// [OUTPUT]: Compact action faces with optional leading symbols, menu wells, trailing indicators and native keyboard focus outlines.
// [POS]: AppKit owns activation, accessibility and menus. Only opted-in workspace controls draw a face.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

@MainActor
enum WorkspaceBezel {
    static func actionWidth(_ title: String) -> CGFloat {
        max(56, WorkspaceType.width(title, font: WorkspaceType.control) + 2 * WorkspaceLayout.controlInset)
    }

    /// A narrow inset for the rim keeps the outside of the control on its layout edge.
    static func surface(_ frame: NSRect, radius: CGFloat = WorkspaceLayout.controlRadius,
                        fill: NSColor, stroke: NSColor, raised: Bool = false) {
        guard frame.width > 2, frame.height > 2 else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let width: CGFloat = contrast ? 1 : 0.5
        let rect = frame.insetBy(dx: width / 2, dy: width / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if raised {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let top = NSGraphicsContext.current?.isFlipped == true ? rect.minY : rect.maxY
            let bottom = NSGraphicsContext.current?.isFlipped == true ? rect.maxY : rect.minY
            NSGradient(starting: NSColor.white.withAlphaComponent(0.055),
                       ending: NSColor.black.withAlphaComponent(0.025))?
                .draw(from: .init(x: rect.midX, y: top), to: .init(x: rect.midX, y: bottom), options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        (contrast ? WorkspaceStyle.controlSecondary : stroke).setStroke()
        path.lineWidth = width
        path.stroke()
    }

    static func focusMask(_ bounds: CGRect) {
        let radius = WorkspaceLayout.controlRadius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    static func centered(_ title: String, font: NSFont, color: NSColor, in frame: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attrs)
        let origin = NSPoint(x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded())
        (title as NSString).draw(at: origin, withAttributes: attrs)
    }
}

/// Non-action buttons (sidebar rows, checkboxes, disclosures and icon buttons) keep their own drawing.
class WorkspaceButton: IconButton {
    var hoverBackground = true
    var hoverCornerRadius: CGFloat = 6
    private var hoverTracking: NSTrackingArea?
    private(set) var pointerInside = false
    private(set) var isWorkspaceAction = false
    private var actionSymbol: DesktopLineSymbol?
    private var symbolSpace: CGFloat {
        guard let actionSymbol else { return 0 }
        return actionSymbol.frame.width + WorkspaceLayout.captionGap
    }

    func setActionSymbol(_ glyph: DesktopLineGlyph) {
        actionSymbol?.removeFromSuperview()
        let symbol = DesktopLineSymbol(glyph, size: 14)
        addSubview(symbol)
        actionSymbol = symbol
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let actionSymbol else { return }
        let left = (bounds.width - symbolSpace - WorkspaceType.width(title, font: WorkspaceType.control)) / 2
        actionSymbol.frame.origin = .init(x: left.rounded(), y: (bounds.midY - actionSymbol.frame.height / 2).rounded())
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === actionSymbol ? self : hit
    }

    func styleAction(prominent: Bool = false) {
        isWorkspaceAction = true
        bezelColor = prominent ? WorkspaceStyle.selection : nil
        isBordered = false
        focusRingType = .exterior
        font = WorkspaceType.control
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect { focusRingType == .exterior ? bounds : super.focusRingMaskBounds }
    override func drawFocusRingMask() {
        guard focusRingType == .exterior else { super.drawFocusRingMask(); return }
        WorkspaceBezel.focusMask(bounds)
    }

    override var intrinsicContentSize: NSSize {
        guard isWorkspaceAction else { return super.intrinsicContentSize }
        return .init(width: WorkspaceBezel.actionWidth(title) + symbolSpace, height: WorkspaceLayout.controlHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTracking == nil, hoverBackground || isWorkspaceAction else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        if !isBordered { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        if !isBordered { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isWorkspaceAction else {
            if !isBordered && hoverBackground && isEnabled && (pointerInside || isHighlighted) {
                NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.05).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: hoverCornerRadius, yRadius: hoverCornerRadius).fill()
            }
            super.draw(dirtyRect)
            return
        }
        let active = window?.isKeyWindow == true
        let pressed = isEnabled && isHighlighted
        let accent = isEnabled && bezelColor != nil && active
        let hover = isEnabled && pointerInside && active
        let fill = accent ? WorkspaceStyle.selection :
            !isEnabled || pressed ? WorkspaceStyle.controlWell : WorkspaceStyle.controlFace
        let edge = accent ? WorkspaceStyle.selection : hover ? WorkspaceStyle.selection.withAlphaComponent(0.55) : WorkspaceStyle.controlRim
        let face = bounds.insetBy(dx: 0, dy: 0.5)
        let step: CGFloat = isFlipped ? 0.5 : -0.5
        if isEnabled && !pressed {
            let shadow = NSColor.black.withAlphaComponent(0.14)
            WorkspaceBezel.surface(face.offsetBy(dx: 0, dy: step), fill: shadow, stroke: shadow)
        }
        let position = face.offsetBy(dx: 0, dy: pressed ? step : -step)
        WorkspaceBezel.surface(position, fill: fill, stroke: isEnabled ? edge : WorkspaceStyle.controlEdge,
                               raised: isEnabled && !pressed)
        let ink = !isEnabled ? NSColor.disabledControlTextColor : accent ? WorkspaceStyle.onSelection :
            !active ? WorkspaceStyle.controlSecondary : hover || pressed ? WorkspaceStyle.selectedText : WorkspaceStyle.controlText
        if let actionSymbol, actionSymbol.contentTintColor != ink { actionSymbol.contentTintColor = ink }
        WorkspaceBezel.centered(title, font: WorkspaceType.control, color: ink,
                               in: position.offsetBy(dx: symbolSpace / 2, dy: 0))
    }
}

/// The caption, preview and arrow belong to a single native action, with no extra focus stops.
@MainActor
final class WorkspaceMenuLabel {
    static let leading: CGFloat = 10
    static let previewWidth: CGFloat = 22
    static let trailing: CGFloat = 30
    private let caption = UI.label("")
    private let arrow = DesktopLineSymbol(.chevronDown, size: 12)
    private let preview = NSImageView()
    var placeholder = false

    static func width(for title: String, preview: Bool = false) -> CGFloat {
        WorkspaceType.width(title, font: WorkspaceType.control) + leading + trailing + (preview ? previewWidth : 0)
    }

    func attach(to button: NSButton) {
        button.isBordered = false
        button.focusRingType = .exterior
        button.font = WorkspaceType.control
        caption.font = WorkspaceType.control
        preview.imageScaling = .scaleProportionallyDown
        for view in [arrow, caption, preview] as [NSView] {
            view.setAccessibilityElement(false)
            button.addSubview(view)
        }
    }

    func layout(in button: NSButton, title: String, image: NSImage? = nil) {
        let bounds = button.bounds
        let mid = floor(bounds.midY)
        arrow.frame = .init(x: bounds.maxX - 19, y: mid - 6, width: 12, height: 12)
        if preview.image !== image { preview.image = image }
        if preview.isHidden != (image == nil) { preview.isHidden = image == nil }
        preview.frame = .init(x: Self.leading - 1, y: mid - 9, width: 18, height: 18)
        if caption.stringValue != title { caption.stringValue = title }
        if caption.lineBreakMode != button.lineBreakMode { caption.lineBreakMode = button.lineBreakMode }
        let start = Self.leading + (image == nil ? 0 : Self.previewWidth)
        let height = ceil(caption.intrinsicContentSize.height)
        let inset = WorkspaceLayout.fieldInset
        caption.frame = .init(x: start - inset, y: (mid - height / 2).rounded(),
                              width: max(0, bounds.width - start - Self.trailing + 2 * inset), height: height)
    }

    func draw(_ button: NSButton, hovered: Bool, open: Bool = false) {
        let enabled = button.isEnabled
        let active = button.window?.isKeyWindow == true
        let down = enabled && (button.isHighlighted || open)
        let hot = down || (enabled && active && hovered)
        let tint = WorkspaceStyle.selection
        let ink = enabled ? (active && !placeholder ? WorkspaceStyle.controlText : WorkspaceStyle.controlSecondary)
                          : NSColor.disabledControlTextColor
        if caption.textColor != ink { caption.textColor = ink }
        if preview.contentTintColor != ink { preview.contentTintColor = ink }
        let opacity: CGFloat = enabled ? 1 : 0.45
        if preview.alphaValue != opacity { preview.alphaValue = opacity }
        let arrowInk = !enabled ? ink : hot ? WorkspaceStyle.selectedText : WorkspaceStyle.controlSecondary
        if arrow.contentTintColor != arrowInk { arrow.contentTintColor = arrowInk }
        WorkspaceBezel.surface(button.bounds, fill: WorkspaceStyle.controlWell,
                               stroke: hot ? tint.withAlphaComponent(0.55) : WorkspaceStyle.controlEdge)
        let pad = arrow.frame.insetBy(dx: -3, dy: -3)
        WorkspaceBezel.surface(pad, radius: 5, fill: hot ? WorkspaceStyle.controlHighlight : WorkspaceStyle.controlFace,
                               stroke: down ? tint.withAlphaComponent(0.5) : WorkspaceStyle.controlRim, raised: enabled && !down)
    }
}

class WorkspaceMenuButton: ActionButton {
    let menuLabel = WorkspaceMenuLabel()

    override init(_ label: String, action: @escaping () -> Void) {
        super.init(label, action: action)
        menuLabel.attach(to: self)
        lineBreakMode = .byTruncatingTail
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func layout() {
        super.layout()
        menuLabel.layout(in: self, title: title, image: image)
    }
    override func draw(_ dirtyRect: NSRect) {
        menuLabel.draw(self, hovered: pointerInside, open: popup?.isShown == true)
    }
}

/// Backup and export remain AppKit pull-down command menus, including their keyboard and VoiceOver behavior.
final class WorkspaceCommandMenu: NSPopUpButton {
    private let menuLabel = WorkspaceMenuLabel()
    private var tracking: NSTrackingArea?
    private var hovered = false

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { WorkspaceBezel.focusMask(bounds) }

    init(title: String) {
        super.init(frame: .zero, pullsDown: true)
        addItem(withTitle: title)
        menuLabel.attach(to: self)
        lineBreakMode = .byTruncatingTail
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func layout() {
        super.layout()
        menuLabel.layout(in: self, title: item(at: 0)?.title ?? "")
    }
    override func draw(_ dirtyRect: NSRect) { menuLabel.draw(self, hovered: hovered) }
}
