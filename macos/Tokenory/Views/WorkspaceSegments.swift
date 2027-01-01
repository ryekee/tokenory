// [INPUT]: Localized mutually exclusive options, current choice and the workspace control palette.
// [OUTPUT]: A native selector with equal hit targets, optically centered captions and a sliding selection.
// [POS]: Shared by settings, provider setup and overview. AppKit retains keyboard, pointer and accessibility behavior.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class WorkspaceSegments: NSSegmentedControl {
    private let select: (Int) -> Void
    private let captions: [CALayer]
    private let preferredWidth: CGFloat
    private let thumb = CALayer()
    private var tracking: NSTrackingArea?
    private var hovered: Int? { didSet { if oldValue != hovered { refreshInk() } } }

    init(_ titles: [String], selected: Int, label: String, select: @escaping (Int) -> Void) {
        self.select = select
        // Cache the glyphs at the screen scale. Changing selection tints their backing layers
        // without redrawing text or creating extra accessibility elements.
        captions = titles.map { title in
            let text = CATextLayer()
            text.string = NSAttributedString(string: title, attributes: [.font: WorkspaceType.compactLabel, .foregroundColor: NSColor.white])
            text.alignmentMode = .center
            let tint = CALayer()
            tint.mask = text
            return tint
        }
        let longest = titles.map { WorkspaceType.width($0, font: WorkspaceType.compactLabel) }.max() ?? 0
        preferredWidth = max(48, longest + 20) * CGFloat(titles.count)
        super.init(frame: .zero)
        wantsLayer = true
        thumb.cornerRadius = WorkspaceLayout.controlRadius - 2
        thumb.cornerCurve = .continuous
        layer?.addSublayer(thumb)
        segmentCount = titles.count
        segmentDistribution = .fillEqually
        focusRingType = .exterior
        trackingMode = .selectOne
        font = WorkspaceType.compactLabel
        for (index, caption) in captions.enumerated() {
            setLabel(titles[index], forSegment: index)
            layer?.addSublayer(caption)
        }
        selectedSegment = selected
        setAccessibilityLabel(label)
        target = self
        action = #selector(change)
        setFrameSize(intrinsicContentSize)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        .init(width: preferredWidth, height: WorkspaceLayout.controlHeight)
    }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { WorkspaceBezel.focusMask(bounds) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved,
                                                        .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hovered = captions.indices.first { slot($0).contains(point) }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    private func slot(_ index: Int) -> NSRect {
        let unit = bounds.width / CGFloat(max(1, captions.count))
        let x = (CGFloat(index) * unit).rounded()
        return NSRect(x: x, y: 0, width: (CGFloat(index + 1) * unit).rounded() - x, height: bounds.height)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let font = WorkspaceType.compactLabel
        let h = ceil(font.ascender - font.descender)
        // CATextLayer places the baseline low in its line box. Give the odd point to the bottom.
        let top = floor(bounds.midY - h / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, caption) in captions.enumerated() {
            let rect = slot(index)
            caption.frame = .init(x: rect.minX, y: top, width: rect.width, height: h)
            caption.mask?.contentsScale = window?.backingScaleFactor ?? 2
            caption.mask?.frame = caption.bounds
        }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        thumb.borderWidth = contrast ? 1 : 0.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            thumb.backgroundColor = WorkspaceStyle.controlHighlight.cgColor
            thumb.borderColor = WorkspaceStyle.selection.withAlphaComponent(contrast ? 1 : 0.34).cgColor
        }
        CATransaction.commit()
        positionThumb(animated: false)
    }

    override func setSelected(_ selected: Bool, forSegment segment: Int) {
        super.setSelected(selected, forSegment: segment)
        needsLayout = true
    }
    override var selectedSegment: Int {
        didSet { if oldValue != selectedSegment { needsLayout = true } }
    }
    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { needsLayout = true; needsDisplay = true } }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    private func refreshInk() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (index, caption) in captions.enumerated() {
                let ink = !isEnabled ? NSColor.disabledControlTextColor : index == selectedSegment ? WorkspaceStyle.selectedText :
                    hovered == index ? WorkspaceStyle.controlText : WorkspaceStyle.controlSecondary
                let color = ink.cgColor
                if caption.backgroundColor != color { caption.backgroundColor = color }
            }
        }
    }

    private func positionThumb(animated: Bool) {
        refreshInk()
        let valid = captions.indices.contains(selectedSegment) && bounds.width > 4 && bounds.height > 4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        thumb.isHidden = !valid
        guard valid else { return }
        let destination = slot(selectedSegment).insetBy(dx: 2, dy: 2)
        let old = thumb.presentation()?.position.x ?? thumb.position.x
        let slide = animated && isEnabled && window?.isVisible == true && !thumb.bounds.isEmpty
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !isEnabled || thumb.frame.size != destination.size { thumb.removeAnimation(forKey: "travel") }
        thumb.frame = destination
        thumb.opacity = isEnabled ? 1 : 0.5
        if slide, abs(old - destination.midX) > 0.5 {
            let travel = CABasicAnimation(keyPath: "position.x")
            travel.fromValue = old
            travel.toValue = destination.midX
            travel.timingFunction = DashboardMotion.rangeTimingFunction
            travel.duration = DashboardMotion.stateDuration
            thumb.add(travel, forKey: "travel")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        WorkspaceBezel.surface(bounds, fill: WorkspaceStyle.controlWell, stroke: WorkspaceStyle.controlEdge)
    }

    @objc private func change() {
        guard isEnabled, captions.indices.contains(selectedSegment) else { return }
        positionThumb(animated: true)
        select(selectedSegment)
    }
}
