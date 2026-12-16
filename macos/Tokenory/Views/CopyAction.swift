// [INPUT]: Kubai copy and check geometry, localized labels and copy success.
// [OUTPUT]: A reversible line morph shared by conversation ID and mobile link actions.
// [POS]: Uses a display link only while the shape changes. The caller writes the pasteboard.
import AppKit

extension ActionButton {
    func drawActionBackground(primary: Bool) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill = primary ? NSColor.systemBlue : NSColor.labelColor.withAlphaComponent(0.09)
        fill.setFill()
        path.fill()
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.16).setFill()
            path.fill()
        }
        NSColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// The front page opens into the check. Only moving frames need vector drawing.
final class CopyAction: ActionButton {
    private let side: CGFloat
    private let circular: Bool
    private var restore: Task<Void, Never>?

    init(label: String, size: CGFloat, circular: Bool = false) {
        side = size
        self.circular = circular
        super.init("", action: {})
        playsIconMotion = false
        isBordered = false
        hoverBackground = !circular
        contentTintColor = circular ? .labelColor : WorkspaceStyle.subtext
        image = UI.line(.copy, size: size)
        imagePosition = .imageOnly
        toolTip = label
        setAccessibilityLabel(label)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func confirmCopy() {
        restore?.cancel()
        setCopied(true)
        restore = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.setCopied(false)
        }
    }

    private var link: CADisplayLink?
    private var started: CFTimeInterval = 0
    private var from: CGFloat = 0
    private var progress: CGFloat = 0
    private var destination: CGFloat = 0

    func setCopied(_ copied: Bool, animated: Bool = true) {
        let next: CGFloat = copied ? 1 : 0
        guard animated, window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            destination = next
            finish()
            return
        }
        // A second copy extends the confirmation without restarting its stroke.
        guard destination != next else { return }
        from = progress
        destination = next
        started = CACurrentMediaTime()
        guard link == nil else { return }
        imagePosition = .noImage
        link = displayLink(target: self, selector: #selector(advance))
        link?.add(to: .main, forMode: .common)
    }

    private func finish() {
        link?.invalidate()
        link = nil
        progress = destination
        image = UI.line(destination == 1 ? .check : .copy, size: side)
        imagePosition = .imageOnly
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, link != nil { finish() }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func advance() {
        let elapsed = CGFloat((CACurrentMediaTime() - started) / 0.26)
        guard elapsed < 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !isHiddenOrHasHiddenAncestor else { finish(); return }
        progress = from + (destination - from) * elapsed * elapsed * (3 - 2 * elapsed)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if circular { drawActionBackground(primary: false) }
        super.draw(dirtyRect)
        guard link != nil, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // Same 24-unit grid, endpoints and stroke as assets/line/{copy,check}.svg.
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: side / 24, y: (isFlipped ? side : -side) / 24)
        context.translateBy(x: -12, y: -12)
        context.setStrokeColor((contentTintColor ?? .labelColor).cgColor)
        context.setLineWidth(2)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let t = progress
        func point(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) -> CGPoint {
            CGPoint(x: x + (endX - x) * t, y: y + (endY - y) * t)
        }
        let start = point(9, 12, 4, 11.785)
        let end = point(20, 12, 20, 5.998)
        context.setAlpha(max(0, 1 - 2 * t))
        context.move(to: CGPoint(x: 6.2, y: 15))
        context.addQuadCurve(to: CGPoint(x: 4, y: 12), control: CGPoint(x: 4, y: 15))
        context.addLine(to: CGPoint(x: 4, y: 7))
        context.addQuadCurve(to: CGPoint(x: 7, y: 4), control: CGPoint(x: 4, y: 4))
        context.addLine(to: CGPoint(x: 12, y: 4))
        context.addQuadCurve(to: CGPoint(x: 15, y: 6.2), control: CGPoint(x: 15, y: 4))
        context.move(to: start)
        context.addQuadCurve(to: CGPoint(x: 12, y: 9), control: CGPoint(x: 9, y: 9))
        context.addLine(to: CGPoint(x: 17, y: 9))
        context.addQuadCurve(to: end, control: CGPoint(x: 20, y: 9))
        context.strokePath()
        context.setAlpha(1)
        context.move(to: start)
        context.addLine(to: point(9, 17, 9.617, 17.402))
        context.addQuadCurve(to: point(12, 20, 9.617, 17.402), control: point(9, 20, 9.617, 17.402))
        context.addLine(to: point(17, 20, 20, 5.998))
        context.addQuadCurve(to: point(20, 17, 20, 5.998), control: point(20, 20, 20, 5.998))
        context.addLine(to: end)
        context.strokePath()
    }
}
