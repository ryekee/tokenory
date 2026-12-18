// [INPUT]: Warning lamp visibility, rounded throughput, calibrated spring position, root colors and explicit Fast evidence.
// [OUTPUT]: Rounded readings and a system-font unit for the same glass surface as the odometer.
// [POS]: MechanicalSpeedView owns input and frame scheduling. Only the arc and tip move each frame.
import AppKit
import QuartzCore

@MainActor
final class GlassHUDSpeedView: NSView {
    private let digits = GlassHUDDigits(frame: .zero)
    private let bolt = FastMark("hud.glass.fast")
    private let rail = CAShapeLayer()
    private let gradient = CAGradientLayer()
    private let arc = CAShapeLayer()
    private let tip = CALayer()
    private var fill: CGFloat = 0
    private var value = ""
    private var count = 0
    private var colors: [NSColor] = []
    private var warming = false
    private var cooling = false
    private var gauge = CGRect.zero
    private var unitX: CGFloat = 0
    var showsWarning = false {
        didSet { if showsWarning != oldValue { needsDisplay = true } }
    }
    // Side-by-side glass can be narrower than the standalone compact gauge.
    var warningX: CGFloat {
        tight ? min(127, bounds.width - 40) : 153
    }

    private var tight: Bool { bounds.width < 200 }
    private var small: Bool { tight || bounds.height < 50 }
    private var inset: CGFloat { tight ? 10 : 14 }
    private let start = CGFloat.pi * 0.75
    private let sweep = CGFloat.pi * 1.5
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        for path in [rail, arc] {
            path.fillColor = nil
            path.lineCap = .round
        }
        rail.strokeColor = NSColor.white.withAlphaComponent(0.20).cgColor
        arc.strokeColor = NSColor.white.cgColor
        gradient.colors = [MenuGlassTokens.blue.cgColor, MenuGlassTokens.emerald.cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = arc
        tip.backgroundColor = MenuGlassTokens.primaryInk.cgColor
        tip.shadowOffset = .zero
        tip.shadowOpacity = 0.65
        tip.shadowRadius = 2
        for part in [rail, gradient, tip] { layer?.addSublayer(part) }
        bolt.contentTintColor = MenuGlassTokens.amber
        bolt.isHidden = true
        bolt.setAccessibilityElement(false)
        addSubview(digits)
        addSubview(bolt)
        arrange()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    private func arrange() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let diameter: CGFloat = tight ? 28 : small ? 30 : 36
        gauge = CGRect(x: inset, y: bounds.midY - diameter/2 + 1, width: diameter, height: diameter)
        let ring = CGMutablePath()
        ring.addArc(center: CGPoint(x: diameter/2, y: diameter/2), radius: diameter/2 - 3,
                    startAngle: start, endAngle: start + sweep, clockwise: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rail.frame = gauge
        gradient.frame = gauge
        arc.frame = gradient.bounds
        for part in [rail, arc] {
            part.path = ring
            part.lineWidth = small ? 3 : 3.5
        }
        let dot: CGFloat = small ? 4.5 : 5
        tip.bounds = CGRect(x: 0, y: 0, width: dot, height: dot)
        tip.cornerRadius = dot/2
        setFill(fill)
        CATransaction.commit()
        bolt.frame = CGRect(x: gauge.midX - 6, y: gauge.midY - 7, width: 12, height: 14)
        // Reserve four digits. Keep the unit stationary even as the session count changes.
        let right = gauge.maxX + (tight ? 46 : 59)
        digits.frame = CGRect(x: gauge.maxX+2, y: 0, width: right-gauge.maxX-2, height: bounds.height)
        unitX = right + 3
        if !value.isEmpty { updateDigits(animated: false) }
        needsDisplay = true
    }

    func setFill(_ position: Double) {
        fill = max(0, min(1, position))
        let angle = start + sweep * fill
        let radius = gauge.width/2 - 3
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeEnd = fill
        tip.position = CGPoint(x: gauge.midX + cos(angle)*radius, y: gauge.midY + sin(angle)*radius)
        tip.shadowColor = fill > 0.5 ? MenuGlassTokens.emerald.cgColor : MenuGlassTokens.blue.cgColor
        CATransaction.commit()
    }

    func update(digits text: String, count: Int, colors: [NSColor], fast: Bool,
                warming: Bool, cooling: Bool, animated: Bool) {
        let first = value.isEmpty
        let startCooldown = cooling && !self.cooling
        value = text
        self.count = count
        self.colors = colors
        self.warming = warming
        self.cooling = cooling
        bolt.isHidden = !fast
        updateDigits(animated: animated && !first)
        digits.alphaValue = warming || cooling ? 0.70 : 1
        if !animated || !(warming || cooling) {
            tip.removeAnimation(forKey: "breath")
        } else if startCooldown || (warming && tip.animation(forKey: "breath") == nil) {
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 1
            breath.toValue = 0.24
            breath.duration = 0.72
            breath.autoreverses = true
            breath.repeatCount = warming ? .infinity : 2
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tip.add(breath, forKey: "breath")
        }
        needsDisplay = true
    }

    private func updateDigits(animated: Bool) {
        let pointSize: CGFloat = tight ? 17 : small ? 19 : 21
        let regular = GlassHUDDigits.font(size: pointSize)
        let width = (value as NSString).size(withAttributes: [.font: regular]).width
        let scale = min(1, (digits.bounds.width - 2) / max(1, width))
        let font = scale == 1 ? regular : GlassHUDDigits.font(size: pointSize * scale)
        digits.update(value, font: font, animated: animated)
    }

    func stop() {
        digits.settle()
        tip.removeAnimation(forKey: "breath")
        value = ""
    }

    override func draw(_ dirtyRect: NSRect) {
        let unit = "tok/s" as NSString
        let unitFont = NSFont.systemFont(ofSize: tight ? 9 : 10, weight: .medium)
        let unitSize = unit.size(withAttributes: [.font: unitFont])
        unit.draw(at: CGPoint(x: unitX, y: bounds.midY - unitSize.height/2 + 2),
                  withAttributes: [.font: unitFont, .foregroundColor: MenuGlassTokens.secondaryInk])
        guard count > 0 else { return }
        let label = String(count) as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: small ? 11 : 12, weight: .semibold)
        let labelSize = label.size(withAttributes: [.font: font])
        let x = bounds.maxX - inset - labelSize.width
        label.draw(at: CGPoint(x: x, y: bounds.midY - labelSize.height/2),
                   withAttributes: [.font: font, .foregroundColor: MenuGlassTokens.primaryInk])
        let d: CGFloat = tight ? 8 : 10
        let leading = showsWarning ? warningX + 7 : unitX + unitSize.width + 4
        let room = x - 5 - leading
        let n = min(5, count)
        guard room >= d else { return }
        let pitch = min(d * 0.64, (room - d) / CGFloat(max(1, n-1)))
        for i in (0..<n).reversed() {
            let rect = CGRect(x: x - 5 - d - CGFloat(n-i-1)*pitch, y: bounds.midY-d/2, width: d, height: d)
            let dot = NSBezierPath(ovalIn: rect)
            (i < colors.count ? colors[i] : MenuGlassTokens.blue).setFill()
            dot.fill()
            MenuGlassTokens.primaryInk.withAlphaComponent(0.75).setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }
}
