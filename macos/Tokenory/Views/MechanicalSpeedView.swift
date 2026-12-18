// [INPUT]: Live local conversation totals, tool colors, confirmed Fast evidence, session warning level and native pointer events.
// [OUTPUT]: Second press closes details without navigating, a shared integer readout with F1 lamps, Rams dial, plasma meter or transparent glass gauge.
// [POS]: Nonactivating speed face. The panel owner handles positioning, details and the cooling deadline.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore

struct HUDShiftLights {
    private static let ticks: [Double] = [0, 20, 50, 100, 180, 300]
    static func position(for speed: Double) -> Double {
        guard speed.isFinite, speed > 0 else { return 0 }
        for i in 1..<ticks.count where speed <= ticks[i] {
            let start = ticks[i - 1]
            return (Double(i - 1) + (speed - start) / (ticks[i] - start)) / Double(ticks.count - 1)
        }
        return 1
    }

    private var target = 0.0
    private var velocity = 0.0
    private var holdUntil = 0.0
    private(set) var fill = 0.0
    private(set) var peak = 0.0
    var moving: Bool { fill != target || velocity != 0 || peak > fill }

    mutating func set(speed: Double, animated: Bool, cooling: Bool) {
        target = Self.position(for: speed)
        if !animated {
            fill = target
            velocity = 0
            peak = fill
        }
        if cooling { peak = 0 }
    }

    mutating func advance(now: Double, elapsed: Double, cooling: Bool) {
        let dt = min(0.05, max(0, elapsed))
        let previous = fill
        velocity += ((target - fill) * 148 - velocity * 18.5) * dt
        fill += velocity * dt
        if (fill <= 0 && target == 0) || (fill >= 1 && target == 1)
            || (abs(target - fill) < 0.0008 && abs(velocity) < 0.0008) {
            fill = target
            velocity = 0
        }
        guard !cooling else { return }
        if fill >= peak || (peak == previous && fill < previous) {
            peak = min(1, max(previous, fill))
            holdUntil = now + 1.1
        } else if now >= holdUntil {
            peak = max(fill, peak - 0.24 * dt)
        }
    }
}

@MainActor
final class MechanicalSpeedView: NSView {
    static let windowSize = CGSize(width: 220, height: 58)
    private var shell: NSRect { bounds.insetBy(dx: 5, dy: 5) }
    private var track: NSRect { NSRect(x: 97.5, y: 18, width: bounds.width - 114, height: 22) }
    private var hoverArea: NSTrackingArea?
    private static let ledColors: [NSColor] = [
        0x38bdf8, 0x29ccfa, 0x22d3ee, 0x1ad9d6, 0x24dca8, 0x34d399,
        0x22c55e, 0x4ade80, 0x84cc16, 0xb4e635, 0xfacc15, 0xfbbf24,
        0xf59e0b, 0xf97316, 0xfb7185, 0xf43f5e, 0xff2e63, 0xff4081
    ].map { (rgb: Int) -> NSColor in
        NSColor.hud(CGFloat(rgb >> 16) / 255, CGFloat((rgb >> 8) & 255) / 255, CGFloat(rgb & 255) / 255)
    }

    var onClick, onMultiClickBegan, onAccessibilityOpenConversations, onDragBegan, onDragChanged, onDragEnded: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    private let preferences: HUDPreferences
    private var link: CADisplayLink?
    private var lastFrame = 0.0
    private var lights = HUDShiftLights()
    private var dial: RamsDialView?
    private var neon: NixieSpeedView?
    private var glass: GlassHUDSpeedView?
    private let warning: SpeedWarningLamp
    private var lamps: [CALayer] = []
    private var speed: Double?
    private var count = 0
    private var colors: [NSColor] = []
    private var fast = false
    private var cooling = false
    private var suspended = true
    private var downAt: NSPoint?
    private var dragging = false
    private var pressed = false { didSet { needsDisplay = true } }
    private var warming: Bool { !cooling && speed == nil && count > 0 }
    private var digits: String { String(format: "%.0f", (speed ?? 0).rounded()) }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(preferences: HUDPreferences) {
        self.preferences = preferences
        warning = SpeedWarningLamp(theme: preferences.theme)
        let size: CGSize = switch preferences.theme {
        case .rams: RamsHardware.windowSize(compact: preferences.compact, speed: true)
        case .nixie: NixieHardware.windowSize(compact: preferences.compact, speed: true)
        case .liquidGlass: GlassHUDView.size(width: GlassHUDView.minimumWidth(preferences.compact),
                                              compact: preferences.compact, pair: nil)
        case .mechanical: Self.windowSize
        }
        super.init(frame: NSRect(origin: .zero, size: size))
        _ = HUDController.fontRegistered
        wantsLayer = true
        if preferences.theme == .rams, let layer {
            dial = RamsDialView(layer: layer)
        } else if preferences.theme == .nixie {
            let insert = NixieSpeedView(frame: shell)
            neon = insert
            addSubview(insert)
        }
        if preferences.theme == .liquidGlass {
            let insert = GlassHUDSpeedView(frame: shell)
            glass = insert
            addSubview(insert)
        }
        for color in Self.ledColors where preferences.theme == .mechanical {
            let lamp = CALayer()
            lamp.backgroundColor = color.cgColor
            lamp.opacity = 0
            lamp.shadowColor = color.cgColor
            lamp.shadowOpacity = 0.38
            lamp.shadowOffset = .zero
            lamp.shadowRadius = 2
            layer?.addSublayer(lamp)
            lamps.append(lamp)
        }
        addSubview(warning)
        layoutLamps()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(syncLights),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateLabel),
            name: .init("TokenoryLanguageChanged"), object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: shell, options: [.activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutLamps()
        needsDisplay = true
    }

    private func layoutLamps() {
        glass?.frame = shell
        neon?.frame = shell
        dial?.layout(in: shell, compact: preferences.compact)
        let center: CGPoint
        if let glass {
            center = CGPoint(x: shell.minX + glass.warningX, y: bounds.midY)
        } else if neon != nil {
            center = CGPoint(x: shell.maxX - 16, y: shell.midY + 19)
        } else if dial != nil {
            center = CGPoint(x: preferences.compact ? 26 : 29, y: 27)
        } else {
            center = CGPoint(x: 79, y: 38)
        }
        warning.setFrameOrigin(CGPoint(x: center.x - warning.bounds.midX, y: center.y - warning.bounds.midY))
        guard !lamps.isEmpty else { return }
        // Keep the readout fixed. Distribute all 18 segments inside the remaining recess.
        let step = (track.width - 7) / CGFloat(lamps.count)
        let width = min(4, step * 3.5 / 5.5)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, lamp) in lamps.enumerated() {
            let center = track.minX + 3.5 + (CGFloat(index) + 0.5) * step
            lamp.frame = NSRect(x: center - width / 2, y: 22, width: width, height: 14)
            lamp.cornerRadius = width / 2
            lamp.shadowPath = CGPath(roundedRect: lamp.bounds, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            suspend()
            // AppKit may remove a hovered face without sending mouseExited.
            onHoverChanged?(false)
        } else {
            syncLights()
        }
    }

    func update(speed: Double?, count: Int, colors: [NSColor], fast: Bool, cooling: Bool) {
        let valid = speed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let beginCooldown = cooling && !self.cooling
        self.speed = cooling ? 0 : valid
        self.count = cooling ? 0 : max(0, count)
        self.colors = Array(colors.prefix(min(5, self.count)))
        self.fast = fast && !cooling
        self.cooling = cooling
        suspended = false
        updateLabel()
        syncLights()
        if !lamps.isEmpty && beginCooldown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let decay = CABasicAnimation(keyPath: "opacity")
            decay.fromValue = 0.45
            decay.toValue = 0
            decay.duration = 3
            decay.isAdditive = true
            lamps[0].add(decay, forKey: "standby")
        }
        needsDisplay = true
    }

    func setWarning(_ level: Int) {
        guard level != warning.level else { return }
        glass?.showsWarning = level != 0
        warning.display(level, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        updateLabel()
    }

    @objc private func updateLabel() {
        setAccessibilityLabel(L("conversation.throughput"))
        var value = warming ? L("conversation.waiting") : digits + " tok/s"
        if warning.level > 0 { value += ", " + L(warning.level == 1 ? "hud.stall.amber" : "hud.stall.red") }
        setAccessibilityValue(value)
        let actions = [NSAccessibilityCustomAction(name: L("nav.conversations")) { [weak self] in
            self?.onAccessibilityOpenConversations?()
            return true
        }]
        setAccessibilityCustomActions(actions)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    @objc private func syncLights() {
        guard !suspended, window != nil else { return }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !animated { warning.stop() }
        lights.set(speed: speed ?? 0, animated: animated && !(lamps.isEmpty && warming),
                   cooling: cooling || warming || lamps.isEmpty)
        renderLights()
        if let dial {
            dial.update(digits: digits, count: count, fast: fast, warming: warming, animated: animated,
                        scale: window?.backingScaleFactor ?? 2)
        } else if let neon {
            neon.update(digits: digits, count: count, fast: fast, warming: warming, cooling: cooling, animated: animated)
        } else if let glass {
            glass.update(digits: digits, count: count, colors: colors, fast: fast, warming: warming,
                         cooling: cooling, animated: animated)
        } else {
            updatePilot(animated: animated)
        }
        guard lights.moving else { stopFrames(); return }
        guard link == nil else { return }
        lastFrame = CACurrentMediaTime()
        let display = displayLink(target: self, selector: #selector(advance))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        display.add(to: .main, forMode: .common)
        link = display
    }

    private func updatePilot(animated: Bool) {
        if !cooling || !animated { lamps[0].removeAnimation(forKey: "standby") }
        // Only the pilot lamp breathes. No CPU frame callback is needed while awaiting evidence.
        if warming && animated {
            if lamps[0].animation(forKey: "pilot") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.22
                pulse.toValue = 0.9
                pulse.duration = 0.74
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                lamps[0].add(pulse, forKey: "pilot")
            }
        } else {
            lamps[0].removeAnimation(forKey: "pilot")
        }
    }

    @objc private func advance() {
        let now = CACurrentMediaTime()
        lights.advance(now: now, elapsed: now - lastFrame, cooling: cooling || warming || lamps.isEmpty)
        lastFrame = now
        renderLights()
        if !lights.moving { stopFrames() }
    }

    private func renderLights() {
        if let glass { glass.setFill(lights.fill); return }
        if let neon { neon.setFill(lights.fill); return }
        if let dial { dial.rotate(lights.fill); return }
        let fill = lights.fill * Double(lamps.count)
        let peak = min(lamps.count - 1, Int(lights.peak * Double(lamps.count)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, lamp) in lamps.enumerated() {
            var intensity = max(0, min(1, fill - Double(i)))
            if i == peak && i > 0 && Double(i) > fill && lights.peak > lights.fill { intensity = 0.94 }
            if i == 0 && warming { intensity = 0.5 }
            lamp.opacity = Float(intensity)
        }
        CATransaction.commit()
    }

    private func stopFrames() {
        link?.invalidate()
        link = nil
    }

    func suspend() {
        suspended = true
        setWarning(0)
        cooling = false
        stopFrames()
        lamps.first?.removeAllAnimations()
        dial?.stop()
        glass?.stop()
        neon?.stop()
        lights = HUDShiftLights()
        pressed = false
        downAt = nil
        dragging = false
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    override func mouseDown(with event: NSEvent) {
        guard shell.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount == 2 { onMultiClickBegan?() }
        dragging = false
        downAt = event.locationInWindow
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt else { return }
        if !dragging {
            let p = event.locationInWindow
            guard hypot(p.x - downAt.x, p.y - downAt.y) >= 5 else { return }
            pressed = false
            dragging = true
            onDragBegan?()
        }
        onDragChanged?()
    }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil else { return }
        downAt = nil
        pressed = false
        if dragging {
            dragging = false
            onDragEnded?()
            return
        }
        guard shell.contains(convert(event.locationInWindow, from: nil)) else { return }
        // The second press already closed the details. Its release must not navigate.
        if event.clickCount == 1 { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        if glass != nil {
            if pressed {
                NSColor.white.withAlphaComponent(0.09).setFill()
                NSBezierPath(roundedRect: shell.insetBy(dx: 3, dy: 3), xRadius: 16, yRadius: 16).fill()
            }
            return
        }
        if neon != nil {
            NixieHardware.drawCase(shell)
            if pressed {
                NSColor.black.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: shell, xRadius: NixieHardware.radius, yRadius: NixieHardware.radius).fill()
            }
            return
        }
        if let dial {
            dial.draw(shell: shell, compact: preferences.compact, pressed: pressed)
            return
        }
        HUDPaint.gradient(shell, radius: 11, colors: [.hud(1, 0.71, 0.35), .hud(0.97, 0.57, 0.2), .hud(0.82, 0.36, 0.08)],
                          diagonal: true, stroke: .hud(0.66, 0.33, 0.12))
        let lip = NSBezierPath(roundedRect: shell.insetBy(dx: 0.5, dy: 0.5), xRadius: 10.5, yRadius: 10.5)
        lip.append(NSBezierPath(roundedRect: shell.insetBy(dx: 1.5, dy: 1.5), xRadius: 9.5, yRadius: 9.5))
        lip.windingRule = .evenOdd
        NSGraphicsContext.saveGraphicsState()
        lip.addClip()
        HUDPaint.gradient(shell, radius: 0, colors: [.white.withAlphaComponent(0.68), .clear, .black.withAlphaComponent(0.29)])
        NSGraphicsContext.restoreGraphicsState()
        let cavity = shell.insetBy(dx: 4.5, dy: 4.5)
        HUDPaint.gradient(cavity.offsetBy(dx: 0, dy: 0.5), radius: 7, colors: [.black, .hud(1, 0.85, 0.64)])
        HUDPaint.gradient(cavity, radius: 7, colors: [.hud(0.016, 0.03, 0.05), .hud(0.05, 0.09, 0.14),
            .hud(0.07, 0.12, 0.18), .hud(0.03, 0.06, 0.1), .hud(0.01, 0.02, 0.04)], stroke: .black)
        HUDPaint.gradient(track, radius: 5,
                          colors: [.black, .hud(0.025, 0.04, 0.07)], stroke: .white.withAlphaComponent(0.12))
        NSColor.hud(0.71, 0.8, 0.93).withAlphaComponent(0.1).setFill()
        for lamp in lamps {
            NSBezierPath(roundedRect: lamp.frame, xRadius: lamp.cornerRadius, yRadius: lamp.cornerRadius).fill()
        }
        drawReading()
        drawSessions()
        if pressed {
            NSColor.black.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: shell, xRadius: 11, yRadius: 11).fill()
        }
    }

    private func drawReading() {
        let ivory = NSColor.hud(0.95, 0.94, 0.88)
        let blue = NSColor.hud(0.56, 0.74, 1)
        let number = digits as NSString
        var font = HUDPaint.font(19)
        let width = number.size(withAttributes: [.font: font]).width
        if width > 30 { font = HUDPaint.font(19 * 30 / width) }
        let fittedWidth = number.size(withAttributes: [.font: font]).width
        number.draw(at: NSPoint(x: 45 - fittedWidth, y: 29 - font.ascender),
                    withAttributes: [.font: font, .foregroundColor: warming ? blue : ivory])
        let unitFont = NSFont(name: "Menlo-Bold", size: 8) ?? .monospacedSystemFont(ofSize: 8, weight: .semibold)
        ("tok/s" as NSString).draw(at: NSPoint(x: 48, y: 29 - unitFont.ascender),
            withAttributes: [.font: unitFont, .foregroundColor: NSColor.hud(0.63, 0.7, 0.79)])
        let bolt = NSBezierPath()
        bolt.move(to: NSPoint(x: 80.5, y: 19))
        for p in [NSPoint(x: 76, y: 25), NSPoint(x: 79, y: 25), NSPoint(x: 78, y: 29),
                  NSPoint(x: 82.5, y: 23), NSPoint(x: 79.5, y: 23)] { bolt.line(to: p) }
        bolt.close()
        NSColor.hud(1, 0.75, 0.18).withAlphaComponent(fast ? 1 : 0.16).setFill()
        bolt.fill()
    }

    private func drawSessions() {
        let displayed = min(5, count)
        for i in (0..<displayed).reversed() {
            let dot = NSRect(x: 20 + CGFloat(i) * 5, y: 34.5, width: 8, height: 8)
            NSColor.hud(0.05, 0.09, 0.14).setFill()
            NSBezierPath(ovalIn: dot).fill()
            (i < colors.count ? colors[i] : NSColor.hud(0.56, 0.74, 1)).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: 1.25, dy: 1.25)).fill()
        }
        if count >= 2 {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            (String(count) as NSString).draw(at: NSPoint(x: 26 + CGFloat(displayed) * 5, y: 42 - font.ascender),
                withAttributes: [.font: font, .foregroundColor: NSColor.hud(0.72, 0.84, 1)])
        }
    }
}

// The bezel remains visible on the two physical instruments when the lamp is off.
@MainActor
private final class SpeedWarningLamp: NSView {
    private let light = CALayer()
    private let ring = CAShapeLayer()
    private let theme: HUDTheme
    private let amber, red: CGColor
    private(set) var level = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func ink(_ rgb: Int) -> CGColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor
    }

    init(theme: HUDTheme) {
        self.theme = theme
        let diameter: CGFloat
        switch theme {
        case .mechanical: (diameter, amber, red) = (11, Self.ink(0xffbe38), Self.ink(0xff4733))
        case .rams: (diameter, amber, red) = (7, Self.ink(0xffa615), Self.ink(0xff3818))
        case .nixie: (diameter, amber, red) = (8, Self.ink(0xffb31f), Self.ink(0xff2713))
        case .liquidGlass: (diameter, amber, red) = (8, Self.ink(0xffb527), Self.ink(0xff5349))
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        wantsLayer = true
        let inset = (bounds.width - diameter) / 2
        let lens = bounds.insetBy(dx: inset, dy: inset)
        if theme == .rams || theme == .nixie {
            let bezel = CAGradientLayer()
            bezel.frame = lens.insetBy(dx: -1.6, dy: -1.6)
            bezel.cornerRadius = bezel.frame.width / 2
            bezel.colors = [Self.ink(0x161613), Self.ink(0x353331), Self.ink(theme == .rams ? 0xb3afa6 : 0x777775)]
            layer?.addSublayer(bezel)
        }
        light.frame = lens
        light.opacity = 0
        light.shadowOffset = .zero
        light.shadowOpacity = 0.95
        light.shadowRadius = theme == .rams ? 2 : 4
        layer?.addSublayer(light)
        if theme == .mechanical {
            configureTriangle()
        } else {
            configureLens()
        }
        if theme == .liquidGlass {
            ring.frame = bounds
            ring.fillColor = nil
            ring.lineWidth = 1
            ring.path = CGPath(ellipseIn: lens.insetBy(dx: -1, dy: -1), transform: nil)
            ring.opacity = 0
            layer?.addSublayer(ring)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func configureTriangle() {
        light.setAffineTransform(CGAffineTransform(scaleX: 0.8, y: 0.8))
        let face = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 5.5, y: 0.8))
        path.addLine(to: CGPoint(x: 10.5, y: 10))
        path.addLine(to: CGPoint(x: 0.5, y: 10))
        path.closeSubpath()
        face.frame = light.bounds
        face.path = path
        face.lineJoin = .round
        face.strokeColor = NSColor.white.cgColor
        face.lineWidth = 1.2
        light.mask = face
        for (y, height) in [(3.5, 3.8), (8.2, 1.35)] {
            let mark = CALayer()
            mark.frame = CGRect(x: 4.8, y: y, width: 1.4, height: height)
            mark.backgroundColor = Self.ink(0x31180e)
            mark.cornerRadius = 0.55
            light.addSublayer(mark)
        }
    }

    private func configureLens() {
        let glass = theme == .liquidGlass
        light.cornerRadius = light.bounds.width / 2
        let optic = CAGradientLayer()
        optic.frame = light.bounds
        optic.cornerRadius = light.cornerRadius
        optic.type = .radial
        optic.startPoint = CGPoint(x: 0.4, y: 0.36)
        optic.endPoint = CGPoint(x: 0.98, y: 0.98)
        optic.colors = [NSColor.white.withAlphaComponent(glass ? 0.22 : 0.72).cgColor, NSColor.clear.cgColor,
                        NSColor.black.withAlphaComponent(glass ? 0 : 0.44).cgColor]
        light.addSublayer(optic)
        if theme == .nixie {
            let filament = CALayer()
            filament.frame = CGRect(x: 2, y: 3, width: 4, height: 2)
            filament.cornerRadius = 1
            filament.backgroundColor = Self.ink(0xffeed0)
            light.addSublayer(filament)
        } else if glass {
            light.borderColor = NSColor.white.withAlphaComponent(0.87).cgColor
            light.borderWidth = 0.75
        }
    }

    func stop() {
        light.removeAllAnimations()
        ring.removeAllAnimations()
    }

    func display(_ level: Int, animated: Bool) {
        self.level = level
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stop()
        let color = level == 1 ? amber : red
        light.backgroundColor = color
        light.shadowColor = color
        ring.strokeColor = color
        light.opacity = level == 0 ? 0 : 1
        guard level > 0, animated else { return }
        let signal = CAKeyframeAnimation(keyPath: "opacity")
        if level == 1 {
            signal.values = [0.42, 1, 0.42]
            signal.duration = 2.5
            signal.repeatCount = .infinity
            signal.calculationMode = .cubic
        } else if theme == .liquidGlass {
            let size = CABasicAnimation(keyPath: "transform.scale")
            size.fromValue = 1
            size.toValue = 2.65
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.95
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [size, fade]
            group.duration = 0.7
            group.repeatCount = 2
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(group, forKey: "wave")
            return
        } else if theme == .nixie {
            signal.values = [0.15, 1, 0.4, 1, 0.12, 0.15, 1, 0.88, 1]
            signal.keyTimes = [0, 0.06, 0.1, 0.14, 0.32, 0.49, 0.54, 0.77, 1]
            signal.duration = 0.72
        } else {
            signal.values = [0.16, 1, 1, 0.12, 0.12, 1, 1]
            signal.keyTimes = [0, 0.1, 0.28, 0.39, 0.56, 0.68, 1]
            signal.duration = 0.62
        }
        light.add(signal, forKey: "signal")
    }
}
