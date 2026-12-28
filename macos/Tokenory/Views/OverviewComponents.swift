// [INPUT]: AppKit views in flipped document coordinates, invalidated by their owner.
// [OUTPUT]: Measured text and reusable chart labels, layer-backed cards, animated icon controls and delayed pointer readouts.
// [POS]: Shared primitives for the overview and its charts.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

class OVBox: NSView {
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { frame.size }
    override var fittingSize: NSSize { frame.size }
    var surface: NSColor? { didSet { needsDisplay = true } }
    var corner: CGFloat = WorkspaceStyle.panelRadius
    // Keep the shadow geometry independent from the contents. Scrolling a
    // previously clipped card should not rasterize a full-size blur for each strip.
    var bordered = false {
        didSet {
            guard oldValue != bordered else { return }
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            needsLayout = true
            needsDisplay = true
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if bordered { needsLayout = true; needsDisplay = true }
    }
    override func layout() {
        super.layout()
        guard bordered, let layer else { return }
        layer.cornerCurve = .continuous
        layer.shadowOpacity = dark ? 0 : 0.045
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.shadowRadius = 6
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let surface else { return }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: corner, yRadius: corner)
        surface.setFill()
        path.fill()
        if bordered {
            let stroke = dark ? NSColor.white.withAlphaComponent(0.085) : NSColor.black.withAlphaComponent(0.06)
            stroke.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }

    var dark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @discardableResult
    func place<T: NSView>(_ child: T, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> T {
        child.frame = NSRect(x: x, y: y, width: max(0, width), height: max(0, height))
        if child.superview !== self { addSubview(child) }
        return child
    }

    @discardableResult
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 16,
               size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor = WorkspaceStyle.subtext,
               align: NSTextAlignment = .left, font: NSFont? = nil) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font ?? .systemFont(ofSize: size, weight: weight)
        field.alignment = align
        field.textColor = color
        field.lineBreakMode = .byTruncatingMiddle
        field.maximumNumberOfLines = 1
        field.cell?.usesSingleLineMode = true
        let rowHeight = field.intrinsicContentSize.height
        return place(field, x - 2, round(y + (height - rowHeight) / 2), width + 4, rowHeight)
    }

    @discardableResult
    func card(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> OVBox {
        place(OVCardSurface(), x, y, width, height)
    }

    func title(_ key: String, glyph: DesktopGlyph, y: CGFloat = 0, note: String? = nil, trailing: Bool = false) {
        let title = L(key)
        place(DesktopSymbol(glyph, size: 22), 0, y, 22, 22)
        let text = label(title, 30, y, bounds.width - 30, 22, size: 13, weight: .semibold, color: WorkspaceStyle.text)
        text.setAccessibilityRole(.init(rawValue: "AXHeading"))
        if let note {
            let start = text.intrinsicContentSize.width + 36
            label(note, start, y, bounds.width - start, 22, align: trailing ? .right : .left)
        }
    }

    @discardableResult
    func swatch(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 2) -> OVBox {
        let v = OVBox()
        v.surface = color
        v.corner = radius
        return place(v, x, y, w, h)
    }

    func separator(at y: CGFloat, inset: CGFloat = 18) {
        swatch(.separatorColor, inset, y, bounds.width - inset * 2, 0.5)
    }

    func legend(_ entries: [(String, NSColor, CGFloat)], trailing: CGFloat, y: CGFloat) {
        var end = trailing
        for (name, color, height) in entries.reversed() {
            let width = OVText.width(name, 11)
            label(name, end - width, y, width)
            swatch(color, end - width - 13, y + (16 - height) / 2, 8, height)
            end -= width + 26
        }
    }

    func info(_ title: String, _ message: String, x: CGFloat, y: CGFloat) {
        let button = OVButton("", action: {})
        button.image = UI.line(.info, size: 15)
        button.contentTintColor = WorkspaceStyle.subtext
        button.setAccessibilityLabel(title)
        button.invoke = { [weak button] in
            guard let button else { return }
            let view = NSTextField(wrappingLabelWithString: message)
            view.font = .systemFont(ofSize: 12)
            view.preferredMaxLayoutWidth = 252
            let height = ceil(view.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 252, height: 1024)).height ?? 60)
            let controller = NSViewController()
            let box = OVBox(frame: NSRect(x: 0, y: 0, width: 280, height: height + 28))
            box.place(view, 14, 14, 252, height)
            controller.view = box
            let popover = NSPopover()
            popover.contentViewController = controller
            popover.behavior = .transient
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        }
        place(button, x, y, 16, 16)
    }
}

/// A flat card needs only a fill and a hairline. Keep the controls and charts
/// in their own layers so the empty card area never needs a Retina bitmap.
class OVCardSurface: OVBox {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bordered = true
        surface = WorkspaceStyle.surface
    }
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let stroke = dark ? NSColor.white.withAlphaComponent(0.085) : NSColor.black.withAlphaComponent(0.06)
            layer.cornerRadius = corner
            layer.backgroundColor = surface?.cgColor
            layer.borderColor = stroke.cgColor
            layer.borderWidth = 0.5
        }
    }
}

// Structural views place other surfaces and never draw a document-sized bitmap.
class OVSection: OVBox {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
}

/// AppKit can expose the same plot in small strips while scrolling. Reuse the
/// static marks within one view, keeping pointer, pin and accessibility state live.
@MainActor
final class OVChartBitmap {
    private var image: NSImage?
    private var appearance: NSAppearance.Name?
    private var scale: CGFloat = 0

    func draw(in view: NSView, paint: () -> Void) {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let currentScale = view.window?.backingScaleFactor ?? 2
        if image?.size != size || appearance != view.effectiveAppearance.name || scale != currentScale {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(size.width * currentScale)), pixelsHigh: Int(ceil(size.height * currentScale)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0) else { paint(); return }
            rep.size = size
            guard let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { paint(); return }
            NSGraphicsContext.saveGraphicsState()
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            paint()
            NSGraphicsContext.restoreGraphicsState()
            let result = NSImage(size: size)
            result.addRepresentation(rep)
            image = result
            appearance = view.effectiveAppearance.name
            scale = currentScale
        }
        image?.draw(in: view.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

enum OVText {
    static func width(_ text: String, _ size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width) + 1
    }

    static func draw(_ text: String, rect: CGRect, size: CGFloat = 10, color: NSColor = WorkspaceStyle.subtext,
                     align: NSTextAlignment = .left, weight: NSFont.Weight = .regular) {
        (text as NSString).draw(in: rect, withAttributes: attributes(size: size, color: color, align: align, weight: weight))
    }

    static func label(_ text: String, align: NSTextAlignment) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(size: 10, color: WorkspaceStyle.subtext, align: align, weight: .regular))
    }

    private static func attributes(size: CGFloat, color: NSColor, align: NSTextAlignment,
                                   weight: NSFont.Weight) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingMiddle
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return [.font: font, .foregroundColor: color, .paragraphStyle: style]
    }

    static func line(from: CGPoint, to: CGPoint, color: NSColor, width: CGFloat = 0.5, dashed: Bool = false) {
        let line = NSBezierPath()
        line.move(to: from)
        line.line(to: to)
        if dashed { line.setLineDash([3, 3], count: 2, phase: 0) }
        line.lineWidth = width
        color.setStroke()
        line.stroke()
    }
}

final class OVButton: IconButton {
    var invoke: () -> Void
    private var area: NSTrackingArea?
    private var hovered = false
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let next = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited], owner: self)
        area = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if !isBordered && (hovered || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
    init(_ text: String, action: @escaping () -> Void) {
        invoke = action
        super.init(frame: .zero)
        title = text
        focusRingType = .none
        isBordered = false
        setButtonType(.momentaryChange)
        font = .systemFont(ofSize: 11)
        contentTintColor = WorkspaceStyle.selection
        target = self
        self.action = #selector(activateButton)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activateButton() { invoke() }
}

final class OVSegments: NSSegmentedControl {
    private let select: (Int) -> Void
    init(_ titles: [String], selected: Int, label: String, select: @escaping (Int) -> Void) {
        self.select = select
        super.init(frame: .zero)
        segmentCount = titles.count
        focusRingType = .none
        selectedSegmentBezelColor = WorkspaceStyle.selection
        let segmentWidth = titles.map { OVText.width($0, 13) + 24 }.max() ?? 66
        for (index, title) in titles.enumerated() {
            setLabel(title, forSegment: index)
            setWidth(segmentWidth, forSegment: index)
        }
        selectedSegment = selected
        setAccessibilityLabel(label)
        target = self
        action = #selector(change)
        sizeToFit()
    }
    required init?(coder: NSCoder) { nil }
    @objc private func change() { if selectedSegment >= 0 { select(selectedSegment) } }
}

/// All coordinates, including the chart mark to avoid, are local to the tracking view.
class OVTrackingView: OVBox {
    private var area: NSTrackingArea?
    private let tip = CursorTooltip()
    private var pending: Task<Void, Never>?
    private var tipKey: String?
    private var point: CGPoint = .zero
    private var mark: CGRect?
    var content: (() -> NSView)?
    var delay = Duration.milliseconds(500)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let next = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        area = next
        addTrackingArea(next)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { leave() }
        super.viewWillMove(toWindow: newWindow)
    }
    override func mouseEntered(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { leave() }
    func track(_ point: CGPoint) {
        if let content { showTip(key: "reading", point: point, mark: bounds, delay: delay, make: content) }
    }
    func leave() { clearTip() }
    func clearTip() {
        pending?.cancel()
        pending = nil
        tipKey = nil
        tip.hide()
    }
    func showTip(key: String, point: CGPoint, mark: CGRect?, delay: Duration = .milliseconds(150), make: @escaping () -> NSView?) {
        self.point = point
        self.mark = mark
        if key == tipKey {
            tip.move(to: point, avoiding: mark)
            return
        }
        clearTip()
        tipKey = key
        pending = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, tipKey == key, window != nil, !isHiddenOrHasHiddenAncestor,
                  visibleRect.contains(self.point), let view = make() else { return }
            tip.show(view, in: self, at: self.point, avoiding: self.mark)
        }
    }
}

@MainActor
func overviewAccessibilityText(frame: CGRect, label: String, parent: NSView) -> NSAccessibilityElement {
    let element = NSAccessibilityElement()
    element.setAccessibilityParent(parent)
    element.setAccessibilityRole(.staticText)
    element.setAccessibilityFrame(frame)
    element.setAccessibilityLabel(label)
    return element
}
