// [INPUT]: Normalized spring position, live integer rate, root session count and Fast evidence.
// [OUTPUT]: Numeric-only sector scale, orange needle, warm white, ochre and brick shutters and a rolling Swiss counter.
// [POS]: MechanicalSpeedView retains event dispatch and the shared display link.
import AppKit
import QuartzCore

enum RamsDial {
    static func angle(_ fraction: Double) -> Double { -154 + 128 * fraction }

    static func tiers(count: Int) -> [Int] {
        let count = min(15, max(0, count))
        return (0..<5).map { (count + 4 - $0) / 5 }
    }

    static func counter(_ digits: String) -> String {
        String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }
}

@MainActor
final class RamsDialView {
    private static func ink(_ value: Int) -> NSColor {
        .hud(CGFloat(value >> 16) / 255, CGFloat((value >> 8) & 255) / 255, CGFloat(value & 255) / 255)
    }
    private let orange = ink(0xff5a1f)
    private let ivory = ink(0xf2efe9)
    private let needle = CAShapeLayer()
    private let jewel = CAGradientLayer()
    private let shutters = (0..<5).map { _ in CAGradientLayer() }
    private let counter = CALayer()
    private var lastDigits = ""
    private var previousTiers = Array(repeating: 0, count: 5)
    private var fast = false

    init(layer: CALayer) {
        let shape = CGMutablePath()
        shape.move(to: CGPoint(x: -4, y: -0.95))
        for point in [CGPoint(x: 57, y: -0.45), CGPoint(x: 58, y: 0),
                      CGPoint(x: 57, y: 0.45), CGPoint(x: -4, y: 0.95)] { shape.addLine(to: point) }
        shape.closeSubpath()
        needle.path = shape
        needle.fillColor = orange.cgColor
        needle.shadowPath = shape
        needle.shadowOffset = CGSize(width: 0, height: 1)
        needle.shadowOpacity = 0.25
        needle.shadowRadius = 1.5
        layer.addSublayer(needle)
        let hub = CALayer()
        hub.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        hub.cornerRadius = 4
        hub.backgroundColor = Self.ink(0x1b1c1a).cgColor
        hub.borderColor = ivory.withAlphaComponent(0.32).cgColor
        hub.borderWidth = 0.5
        let pin = CALayer()
        pin.frame = hub.bounds.insetBy(dx: 2.75, dy: 2.75)
        pin.cornerRadius = 1.25
        pin.backgroundColor = Self.ink(0x41413e).cgColor
        hub.addSublayer(pin)
        needle.addSublayer(hub)
        jewel.bounds = CGRect(x: 0, y: 0, width: 5.5, height: 5.5)
        jewel.cornerRadius = 2.75
        jewel.shadowColor = orange.cgColor
        jewel.shadowRadius = 2
        jewel.shadowOffset = .zero
        layer.addSublayer(jewel)
        for flag in shutters {
            let slot = CALayer()
            slot.bounds = CGRect(x: 0, y: 0, width: 5, height: 7.5)
            slot.cornerRadius = 1
            slot.backgroundColor = Self.ink(0x0e0f0d).cgColor
            slot.borderWidth = 0.5
            slot.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
            slot.masksToBounds = true
            layer.addSublayer(slot)
            flag.frame = slot.bounds.offsetBy(dx: 0, dy: -7.5)
            slot.addSublayer(flag)
        }
        counter.cornerRadius = 2
        counter.backgroundColor = Self.ink(0x0a0b0a).cgColor
        counter.borderWidth = 0.5
        counter.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        layer.addSublayer(counter)
    }

    private func aperture(_ shell: CGRect, compact: Bool) -> CGRect {
        shell.insetBy(dx: compact ? 9 : 12, dy: 10)
    }

    func layout(in shell: CGRect, compact: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let face = aperture(shell, compact: compact)
        needle.position = CGPoint(x: face.midX, y: face.maxY - 13)
        counter.position = CGPoint(x: face.maxX - 30, y: needle.position.y)
        jewel.position = CGPoint(x: face.maxX - 12, y: face.minY + 12)
        for (index, flag) in shutters.enumerated() {
            flag.superlayer?.position = CGPoint(x: face.minX + 13 + CGFloat(index) * 7, y: needle.position.y)
        }
    }

    func rotate(_ position: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let angle = RamsDial.angle(min(1, max(0, position))) * Double.pi / 180
        needle.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
    }

    func update(digits: String, count: Int, fast: Bool, warming: Bool, animated: Bool, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if !animated { stop() }
        if !warming { needle.removeAnimation(forKey: "warming") }
        else if animated && needle.animation(forKey: "warming") == nil {
            let tremor = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            tremor.values = (0...60).map { i -> Double in
                let t = Double(i) / 60 * 2 * Double.pi
                return 0.022 + 0.008 * sin(7*t) + 0.005 * sin(11*t) + 0.009 * sin(2*t)
            }
            tremor.isAdditive = true
            tremor.duration = 3
            tremor.repeatCount = .infinity
            needle.add(tremor, forKey: "warming")
        }
        if self.fast != fast || jewel.colors == nil {
            self.fast = fast
            jewel.colors = (fast ? [Self.ink(0xffc59b), orange, Self.ink(0xe63d06)]
                                 : [Self.ink(0x96482a), Self.ink(0x552010)]).map(\.cgColor)
            jewel.shadowOpacity = fast ? 0.5 : 0
        }
        let tiers = RamsDial.tiers(count: count)
        for (index, flag) in shutters.enumerated() where tiers[index] != previousTiers[index] {
            let previous = flag.presentation()?.position ?? flag.position
            let tier = tiers[index]
            if tier > 0 {
                let palette = [[0xeae7dc, 0xd6d3c8], [0xe4bb67, 0xd3a34a], [0xcc6049, 0xb84c39]]
                flag.colors = palette[tier - 1].map { Self.ink($0).cgColor }
            }
            flag.position.y = tier == 0 ? -3.75 : 3.75
            if animated {
                let slide = CABasicAnimation(keyPath: "position.y")
                slide.fromValue = previous.y == flag.position.y ? -3.75 : previous.y
                slide.toValue = flag.position.y
                slide.duration = 0.16
                slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                flag.add(slide, forKey: "shutter")
            }
        }
        previousTiers = tiers
        counter.opacity = warming ? 0.58 : 1
        setCounter(RamsDial.counter(digits), animated: animated, scale: scale)
    }

    private func setCounter(_ digits: String, animated: Bool, scale: CGFloat) {
        guard lastDigits != digits || counter.contentsScale != scale else { return }
        let width = min(12, 52 / CGFloat(digits.count))
        let rebuild = digits.count != lastDigits.count
        if rebuild {
            counter.sublayers = nil
            counter.bounds.size = CGSize(width: width * CGFloat(digits.count) + 4, height: 18)
        }
        counter.contentsScale = scale
        let font = NSFont(name: "HelveticaNeue-Medium", size: min(11, width))
            ?? .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        var leading = true
        for (index, digit) in digits.enumerated() {
            let units = index == digits.count - 1
            leading = leading && digit == "0" && !units
            let label: CATextLayer
            if !rebuild, let drum = counter.sublayers?[index].sublayers?.first as? CATextLayer {
                label = drum
            } else {
                let drum = CAGradientLayer()
                drum.frame = CGRect(x: 2.5 + CGFloat(index) * width, y: 1.5, width: width - 1, height: 15)
                drum.masksToBounds = true
                drum.cornerRadius = 1.5
                drum.colors = [0x1c1d1b, 0x2a2b28, 0x292a27, 0x191a18].map { Self.ink($0).cgColor }
                drum.locations = [0, 0.48, 0.54, 1]
                counter.addSublayer(drum)
                label = CATextLayer()
                label.frame = drum.bounds.offsetBy(dx: 0, dy: 1)
                label.alignmentMode = .center
                label.font = font
                label.fontSize = font.pointSize
                drum.addSublayer(label)
            }
            label.contentsScale = scale
            label.foregroundColor = ivory.withAlphaComponent(leading ? 0.5 : 1).cgColor
            if label.string as? String != String(digit) {
                if animated && !rebuild {
                    let roll = CATransition()
                    roll.type = .push
                    roll.subtype = .fromTop
                    roll.duration = 0.17
                    roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    label.add(roll, forKey: "roll")
                }
                label.string = String(digit)
            }
        }
        lastDigits = digits
    }

    func stop() {
        needle.removeAllAnimations()
        shutters.forEach { $0.removeAllAnimations() }
        counter.sublayers?.forEach { $0.sublayers?.first?.removeAllAnimations() }
    }

    func draw(shell: CGRect, compact: Bool, pressed: Bool) {
        let radius = RamsHardware.radius
        RamsHardware.drawCase(shell)
        let face = aperture(shell, compact: compact)
        HUDPaint.gradient(face, radius: RamsHardware.bayRadius, colors: [Self.ink(0x20211f), Self.ink(0x1d1e1c)],
                          stroke: .black.withAlphaComponent(0.55))
        let center = needle.position
        func point(_ fraction: CGFloat, _ radius: CGFloat) -> CGPoint {
            let angle = RamsDial.angle(fraction) * .pi / 180
            return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        let redline = NSBezierPath()
        redline.appendArc(withCenter: center, radius: 59, startAngle: RamsDial.angle(HUDShiftLights.position(for: 120)),
                          endAngle: RamsDial.angle(1))
        redline.lineWidth = 0.85
        orange.withAlphaComponent(0.85).setStroke()
        redline.stroke()
        let labels = ["0", "20", "50", "100", "180", "300+"]
        let type = NSFont(name: "HelveticaNeue-Medium", size: 8) ?? .systemFont(ofSize: 8)
        for i in 0...20 {
            let norm = CGFloat(i) / 20
            let major = i.isMultiple(of: 4)
            let line = NSBezierPath()
            line.move(to: point(norm, major ? 50 : 54))
            line.line(to: point(norm, 57.5))
            line.lineWidth = major ? 1.25 : 0.65
            ivory.withAlphaComponent(major ? 0.95 : 0.54).setStroke()
            line.stroke()
            if major {
                HUDPaint.text(labels[i / 4], center: point(norm, i == 20 ? 73 : (i == 16 ? 69 : 66)),
                              font: type, color: ivory.withAlphaComponent(0.93))
            }
        }
        let bezel = NSBezierPath(ovalIn: CGRect(x: jewel.position.x - 4.2, y: jewel.position.y - 4.2,
                                              width: 8.4, height: 8.4))
        Self.ink(0x111210).setFill()
        bezel.fill()
        bezel.lineWidth = 0.6
        ivory.withAlphaComponent(0.14).setStroke()
        bezel.stroke()
        if pressed {
            NSColor.black.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: shell, xRadius: radius, yRadius: radius).fill()
        }
    }
}
