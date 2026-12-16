// [INPUT]: Rounded speed digits, shared spring fill, active roots and confirmed Fast.
// [OUTPUT]: B-5092 speed tubes, IN-9 plasma, faceted Fast jewel and five recessed pilot lenses.
// [POS]: Passive insert. MechanicalSpeedView owns gestures, accessibility and frame scheduling.
import AppKit
import QuartzCore

@MainActor
final class NixieSpeedView: NSView {
    private var tubes: [NixieTubeView] = []
    private let column = CAGradientLayer()
    private let tip = CAGradientLayer()
    private let jewel = CAGradientLayer()
    private let pilots = (0..<5).map { _ in CAGradientLayer() }
    private var fill = 0.0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var bay: CGRect {
        let width = min(67 + CGFloat(max(0, tubes.count - 3)) * 14, max(67, bounds.width - 115))
        return CGRect(x: 11, y: bounds.midY - 23, width: width, height: 46)
    }
    private var bezel: CGRect {
        CGRect(x: bay.maxX + 9, y: bay.minY, width: bounds.width - bay.maxX - 36, height: 29)
    }
    private var wire: CGRect {
        CGRect(x: bezel.minX + 8, y: bezel.minY + 9, width: bezel.width - 16, height: 1)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        // The plasma has a bright axial core along its entire length and a short luminous meniscus.
        column.colors = [0xa83005, 0xf85a0a, 0xffb75d, 0xff771b, 0xbd3706].map(Self.color)
        column.locations = [0, 0.21, 0.48, 0.77, 1]
        column.cornerRadius = 1.75
        tip.colors = [NSColor.clear.cgColor, Self.color(0xffcc72), Self.color(0xff902c)]
        tip.startPoint = CGPoint(x: 0, y: 0.5)
        tip.endPoint = CGPoint(x: 1, y: 0.5)
        tip.cornerRadius = 1.5
        tip.opacity = 0.72
        for light in [column, tip, jewel] + pilots {
            light.shadowColor = Self.color(0xff6309)
            light.shadowOffset = .zero
            light.shadowRadius = light === tip ? 1 : 3
            light.shadowOpacity = 0.88
            layer?.addSublayer(light)
        }
        for lamp in [jewel] + pilots {
            let d: CGFloat = lamp === jewel ? 10 : 6
            lamp.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            lamp.cornerRadius = d / 2
            lamp.type = .radial
            lamp.startPoint = CGPoint(x: 0.50, y: 0.53)
            lamp.endPoint = CGPoint(x: 1.05, y: 1.08)
            lamp.borderWidth = 0.35
            lamp.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
            lamp.name = lamp === jewel ? "nixie.fast" : "nixie.channel"
            addLens(to: lamp, faceted: lamp === jewel)
        }
        update(digits: "0", count: 0, fast: false, warming: true, cooling: false, animated: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func color(_ value: Int) -> CGColor {
        NSColor.hud(CGFloat(value >> 16) / 255, CGFloat(value >> 8 & 255) / 255, CGFloat(value & 255) / 255).cgColor
    }

    private func addLens(to lamp: CALayer, faceted: Bool) {
        let r = lamp.bounds.midX
        if faceted {
            for i in 0..<10 {
                let facet = CAShapeLayer()
                let path = CGMutablePath()
                let angle = CGFloat(i) * .pi / 5
                for (offset, radius): (CGFloat, CGFloat) in [(0, r-0.3), (0.314, r*0.51), (0.628, r-0.3)] {
                    let point = CGPoint(x: r + radius*cos(angle+offset), y: r + radius*sin(angle+offset))
                    if offset == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
                facet.path = path
                facet.fillColor = (i.isMultiple(of: 2) ? NSColor.white : .black).withAlphaComponent(0.22).cgColor
                lamp.addSublayer(facet)
            }
        }
        let reflection = CALayer()
        reflection.frame = CGRect(x: 0.39*r, y: 0.34*r, width: 0.77*r, height: 0.31*r)
        reflection.cornerRadius = 0.15*r
        reflection.backgroundColor = NSColor.white.withAlphaComponent(0.59).cgColor
        reflection.setAffineTransform(CGAffineTransform(rotationAngle: -0.46))
        lamp.addSublayer(reflection)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    private func arrange() {
        guard !tubes.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pitch = (bay.width - 4) / CGFloat(tubes.count)
        for (i, tube) in tubes.enumerated() {
            tube.frame = CGRect(x: bay.minX + 3 + CGFloat(i) * pitch, y: bay.minY + 3,
                                width: max(1, pitch - 2), height: 40)
        }
        jewel.position = CGPoint(x: bezel.maxX + 11, y: bezel.midY)
        for (i, lamp) in pilots.enumerated() {
            lamp.position = CGPoint(x: wire.minX + CGFloat(i) * wire.width / 4, y: bay.maxY - 4)
        }
        setFill(fill)
        CATransaction.commit()
        needsDisplay = true
    }

    func setFill(_ value: Double) {
        fill = min(1, max(0, value))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        column.isHidden = fill == 0
        tip.isHidden = fill == 0
        column.frame = CGRect(x: wire.minX, y: wire.midY - 2.75, width: wire.width * fill, height: 5.5)
        let length = min(4, column.frame.width)
        tip.frame = CGRect(x: column.frame.maxX - length, y: wire.midY - 2, width: length, height: 4)
        CATransaction.commit()
    }

    func update(digits: String, count: Int, fast: Bool, warming: Bool, cooling: Bool, animated: Bool) {
        let values = digits.compactMap(\.wholeNumberValue)
        let length = max(3, values.count)
        let changed = length != tubes.count
        while tubes.count < length {
            let tube = NixieTubeView(frame: .zero)
            tubes.append(tube)
            addSubview(tube)
        }
        while tubes.count > length { tubes.removeLast().removeFromSuperview() }
        if changed { arrange() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, tube) in tubes.enumerated() {
            let offset = index - (length - values.count)
            tube.setDigit(offset < 0 ? 0 : values[offset], animated: animated && !changed)
            let alpha: CGFloat = cooling ? 0.35 : warming ? 0.6 : offset < 0 ? 0.4 : 1
            if tube.alphaValue != alpha {
                if animated && cooling, let layer = tube.layer {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = tube.alphaValue
                    fade.toValue = alpha
                    fade.duration = 0.6
                    layer.add(fade, forKey: "standby")
                }
                tube.alphaValue = alpha
            }
            if !cooling || !animated { tube.layer?.removeAnimation(forKey: "standby") }
            if !animated { tube.settle() }
        }
        for (index, lamp) in (pilots + [jewel]).enumerated() {
            let on = lamp === jewel ? fast : index < count
            let colors = on ? (lamp === jewel ? [0xfffad6, 0xffc142, 0xdb810b, 0x713101] : [0xfff0c6, 0xffa13b, 0xe95507, 0x6b2203])
                            : (lamp === jewel ? [0x915622, 0x542b0d, 0x2e1605] : [0x7a411c, 0x4e260e, 0x251207])
            lamp.colors = colors.map(Self.color)
            lamp.shadowOpacity = on ? (lamp === jewel ? 0.48 : 0.62) : 0
            if animated && ((index == 4 && count > 5) || (index == 0 && warming)) {
                if lamp.animation(forKey: "pulse") == nil {
                    let pulse = CABasicAnimation(keyPath: "opacity")
                    pulse.fromValue = 1
                    pulse.toValue = 0.42
                    pulse.autoreverses = true
                    pulse.duration = 0.8
                    pulse.repeatCount = .infinity
                    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    lamp.add(pulse, forKey: "pulse")
                }
            } else { lamp.removeAnimation(forKey: "pulse") }
        }
    }

    func stop() {
        for tube in tubes {
            tube.layer?.removeAnimation(forKey: "standby")
            tube.settle()
        }
        pilots.forEach { $0.removeAnimation(forKey: "pulse") }
    }

    override func draw(_ dirtyRect: NSRect) {
        for lamp in pilots + [jewel] {
            let seat = lamp.frame.insetBy(dx: -1.35, dy: -1.35)
            HUDPaint.gradient(seat, radius: seat.width/2, colors: [.hud(0.45, 0.44, 0.41), .hud(0.13, 0.13, 0.12),
                                                                   .hud(0.34, 0.33, 0.30)], stroke: .black)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: seat.insetBy(dx: 0.75, dy: 0.75)).fill()
        }
        HUDPaint.gradient(bay, radius: 5, colors: [.black, .hud(0.055, 0.046, 0.04)],
                          stroke: .white.withAlphaComponent(0.22))
        HUDPaint.gradient(bezel, radius: 4, colors: [.hud(0.245, 0.245, 0.24), .hud(0.14, 0.145, 0.14)],
                          stroke: .white.withAlphaComponent(0.24))
        let glass = CGRect(x: bezel.minX + 3, y: bezel.minY + 3, width: bezel.width - 6, height: 13)
        HUDPaint.gradient(glass, radius: 6.5, colors: [.black, .hud(0.09, 0.08, 0.07), .black],
                          stroke: .white.withAlphaComponent(0.15))
        HUDPaint.gradient(CGRect(x: wire.minX, y: glass.minY+1, width: wire.width, height: 2.5),
                          radius: 1.25, colors: [.white.withAlphaComponent(0.23), .clear])
        NSColor.white.withAlphaComponent(0.12).setFill()
        CGRect(x: wire.minX+1, y: glass.maxY-2, width: wire.width-2, height: 0.5).fill()
        wire.fill()
        for x in [bezel.minX + 3, bezel.maxX - 3] {
            let rivet = CGRect(x: x - 0.85, y: bezel.maxY - 7.25, width: 1.7, height: 1.7)
            HUDPaint.gradient(rivet, radius: 0.85, colors: [.lightGray, .darkGray], stroke: .black)
        }
        let font = NSFont(name: "Menlo", size: 6.5) ?? .monospacedDigitSystemFont(ofSize: 6.5, weight: .medium)
        for value in [0, 50, 120, 300] {
            let x = wire.minX + wire.width * HUDShiftLights.position(for: Double(value))
            HUDPaint.text(String(value), center: NSPoint(x: min(x, bezel.maxX - 11), y: bezel.maxY - 6.5), font: font,
                          color: value >= 120 ? .hud(0.91, 0.55, 0.28) : .hud(0.71, 0.69, 0.66))
        }
    }
}
