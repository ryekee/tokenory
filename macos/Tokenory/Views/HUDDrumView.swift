// [INPUT]: Drum positions, metric selection, light/dark-independent enamel palette, screen scale.
// [OUTPUT]: Glass, Rams and Nixie controls and rebounding enamel keycaps with full-size hit areas, resizable digit strips with a fixed currency prefix, recessed counter, separators and mechanical switches with interruptible key release.
// [POS]: Native HUD artwork. Frames change only the vertical offsets of moving digit strips.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore
import Symbols

extension NSColor {
    static func hud(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

@MainActor
enum HUDPaint {
    static func gradient(_ rect: NSRect, radius: CGFloat, colors: [NSColor],
                         diagonal: Bool = false, stroke: NSColor? = nil) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(colors: colors)?.draw(from: rect.origin, to: NSPoint(x: diagonal ? rect.maxX : rect.minX, y: rect.maxY), options: [])
        NSGraphicsContext.restoreGraphicsState()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }

    static func font(_ size: CGFloat) -> NSFont {
        NSFont(name: "SairaExtraCondensed-SemiBold", size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    static func text(_ value: String, center: NSPoint, font: NSFont, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (value as NSString).size(withAttributes: attributes)
        (value as NSString).draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
    }
}

@MainActor
final class HUDDrumView: NSView {
    override var isFlipped: Bool { true }
    private let compact: Bool
    private let step: CGFloat
    private var positions: [Double] = []
    private let shade = CAGradientLayer()
    private var reels: [CALayer] = []
    private var separators: [(x: CGFloat, mark: String)] = []
    private var prefix = ""
    private var prefixWidth: CGFloat = 0
    private var metric: HUDMetric = .tokens

    init(frame frameRect: NSRect, compact: Bool = false) {
        self.compact = compact
        step = compact ? 22 : 29
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.hud(0.05, 0.09, 0.14).cgColor
        shade.frame = bounds
        shade.colors = [NSColor.black.withAlphaComponent(0.75), .clear, .white.withAlphaComponent(0.025),
                        .clear, .black.withAlphaComponent(0.8)].map(\.cgColor)
        shade.locations = [0, 0.27, 0.48, 0.72, 1]
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(shade)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func render(_ animator: HUDAnimator, rebuild: Bool = false) {
        let symbol = animator.reading?.metric ?? .tokens
        let nextPrefix = symbol.displayPrefix
        positions = animator.positions
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if rebuild || shade.frame != bounds || positions.count != reels.count || nextPrefix != prefix {
            metric = symbol
            prefix = nextPrefix
            shade.frame = bounds
            setupReels(count: positions.count)
            needsDisplay = true
        }
        updatePositions()
    }

    override func layout() {
        super.layout()
        guard compact, shade.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        setupReels(count: positions.count)
        updatePositions()
        CATransaction.commit()
        needsDisplay = true
    }

    private func updatePositions() {
        for (reel, position) in zip(reels, positions) {
            let offset = bounds.midY - (1.5 + position.truncatingRemainder(dividingBy: 10)) * step
            if reel.position.y != offset { reel.position.y = offset }
        }
    }

    private static func widthOfPrefix(_ prefix: String) -> CGFloat {
        prefix.isEmpty ? 0 : (prefix as NSString).size(withAttributes: [.font: HUDPaint.font(12)]).width + 4
    }

    static func minimumCompactWidth(digits: Int, reading: HUDReading) -> CGFloat {
        let cost = reading.metric == .cost
        let prefix = widthOfPrefix(reading.metric.displayPrefix)
        let marks = cost ? 1 + (digits - 3) / 3 : (digits - 1) / 3
        // A 10 pt drum fits 14 pt Saira. Leave one point between adjacent strips.
        return 4 + prefix + CGFloat(marks) * 3.5 + CGFloat(digits) * 11
    }

    private func setupReels(count: Int) {
        for reel in reels { reel.superlayer?.removeFromSuperlayer() }
        reels.removeAll(keepingCapacity: true)
        separators.removeAll(keepingCapacity: true)
        prefixWidth = Self.widthOfPrefix(prefix)
        guard count > 0 else { return }
        let separatorCount = metric == .cost ? 1 + (compact ? (count - 3) / 3 : 0) : (count - 1) / 3
        let available = bounds.width - 5 - prefixWidth - CGFloat(separatorCount) * 3.5 - CGFloat(count - 1)
        let width = available / CGFloat(count)
        let scale = window?.backingScaleFactor ?? 2
        let ivory = tape(width: width, scale: scale, color: .hud(0.95, 0.94, 0.88))
        let blue = tape(width: width, scale: scale, color: .hud(0.56, 0.74, 1))
        var x = 2.5 + prefixWidth
        for index in 0..<count {
            let remaining = count - index - 1
            let slot = CALayer()
            slot.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            slot.cornerRadius = 4.5
            slot.cornerCurve = .continuous
            slot.masksToBounds = true
            layer?.insertSublayer(slot, below: shade)
            let reel = CALayer()
            reel.anchorPoint = .zero
            reel.frame = NSRect(x: 0, y: 0, width: width, height: step * 13)
            reel.contentsScale = scale
            reel.contents = remaining == 0 ? blue : ivory
            slot.addSublayer(reel)
            reels.append(reel)
            x += width + 1
            let decimal = metric == .cost && remaining == 2
            let whole = metric == .cost ? remaining - 2 : remaining
            if decimal || ((compact || metric == .tokens) && whole > 0 && whole.isMultiple(of: 3)) {
                separators.append((x + 1.25, decimal ? "." : ","))
                x += 3.5
            }
        }
    }

    // One extra digit above zero and two below nine cover the wrap while a drum is rolling.
    // Draw once per layout and reuse the ivory strip for every non-unit digit.
    private func tape(width: CGFloat, scale: CGFloat, color: NSColor) -> CGImage? {
        let height = step * 13
        let pixels = Int(ceil(width * scale))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: Int(height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.cgContext.scaleBy(x: CGFloat(pixels) / width, y: scale)
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        NSGradient(colors: [.hud(0.10, 0.16, 0.24), .hud(0.20, 0.27, 0.36), .hud(0.12, 0.19, 0.28)])?.draw(in: rect, angle: 0)
        let font = HUDPaint.font(min(compact ? 21 : 31, width * 1.4))
        context.cgContext.setShadow(offset: .init(width: 0, height: -0.5), blur: 0.25, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        for row in 0..<13 {
            HUDPaint.text(String((row + 9) % 10), center: NSPoint(x: width / 2, y: height - (CGFloat(row) + 0.5) * step),
                          font: font, color: color)
        }
        return bitmap.cgImage
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.hud(0.05, 0.09, 0.14).setFill()
        bounds.fill()
        if !prefix.isEmpty {
            HUDPaint.text(prefix, center: NSPoint(x: 2 + prefixWidth / 2, y: bounds.midY), font: HUDPaint.font(12), color: .hud(0.72, 0.79, 0.86))
        }
        if reels.isEmpty {
            HUDPaint.text("—", center: NSPoint(x: (prefixWidth + bounds.width) / 2, y: bounds.midY), font: HUDPaint.font(24), color: .hud(0.94, 0.94, 0.87))
        }
        for (x, mark) in separators {
            HUDPaint.text(mark, center: NSPoint(x: x, y: bounds.midY + (compact ? 4.5 : 7.5)),
                          font: HUDPaint.font(12.5), color: .white.withAlphaComponent(0.8))
        }
    }
}

@MainActor
final class HUDKey: NSButton {
    enum Icon { case tokens, cost, speaker }
    var theme: HUDTheme = .mechanical
    var compact = false
    var cap: NSRect { compact ? bounds.insetBy(dx: 2.5, dy: 1) : bounds }
    private var radius: CGFloat { compact ? 4 : (icon == .speaker ? 7 : 3.5) }
    private var icon: Icon = .tokens
    private var speakerGlyph: NSImageView?
    private var glassTracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private var lastLabel: String?
    private var lastSelection: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        setButtonType(.toggle)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ icon: Icon, selected: Bool, label: String) {
        let next: NSControl.StateValue = selected ? .on : .off
        guard self.icon != icon || lastLabel != label || lastSelection != selected || state != next else { return }
        self.icon = icon
        lastLabel = label
        lastSelection = selected
        setAccessibilityLabel(label)
        setAccessibilitySelected(selected)
        layer?.masksToBounds = false
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        layer?.shadowOpacity = selected || theme != .mechanical ? 0 : 0.3
        layer?.shadowRadius = 0.5
        layer?.shadowPath = CGPath(roundedRect: cap, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if next != state {
            state = next
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.08
                layer?.add(fade, forKey: "press")
            }
        }
        if theme != .mechanical { toolTip = label }
        if theme == .mechanical && icon == .speaker { updateSpeaker(selected: selected) }
        needsDisplay = true
    }

    private func updateSpeaker(selected: Bool) {
        guard let symbol = NSImage(systemSymbolName: selected ? "speaker.wave.2" : "speaker.slash",
                                   accessibilityDescription: nil) else { return }
        if let speakerGlyph {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                speakerGlyph.image = symbol
            } else {
                speakerGlyph.setSymbolImage(symbol, contentTransition: .replace)
            }
        } else {
            let glyph = NSImageView(frame: bounds)
            glyph.symbolConfiguration = .init(pointSize: compact ? 9 : 6.5, weight: .regular)
            glyph.setAccessibilityElement(false)
            glyph.image = symbol
            addSubview(glyph)
            speakerGlyph = glyph
        }
        positionSpeaker()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard theme == .liquidGlass, glassTracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        glassTracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        positionSpeaker()
    }

    // Let the enamel cap rebound after the physical press, independently of digit rolls.
    func releaseKey() {
        guard theme == .mechanical, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let release = CAKeyframeAnimation(keyPath: "transform.translation.y")
        release.values = [0.75, -0.45, 0.16, 0]
        release.keyTimes = [0, 0.4, 0.72, 1]
        release.duration = 0.19
        layer?.add(release, forKey: "hud.key.release")
    }

    private func positionSpeaker() {
        let down = state == .on || isHighlighted
        speakerGlyph?.frame = bounds.offsetBy(dx: 0, dy: down ? 0.5 : 0)
        speakerGlyph?.contentTintColor = down ? .hud(0.97, 0.86, 0.66) : .hud(0.46, 0.23, 0.10)
    }

    override func draw(_ dirtyRect: NSRect) {
        let down = state == .on || isHighlighted
        if theme == .liquidGlass {
            drawGlassControl()
            return
        }
        if theme == .nixie {
            NixieHardware.drawKey(icon, in: bounds, compact: compact, selected: state == .on, pressed: isHighlighted)
            return
        }
        if theme == .rams {
            RamsHardware.drawKey(icon, in: bounds, selected: state == .on, pressed: isHighlighted)
            return
        }
        let rect = cap.offsetBy(dx: 0, dy: down ? 0.5 : 0)
        let colors: [NSColor] = down ? [.hud(0.57, 0.29, 0.11), .hud(0.72, 0.41, 0.17)] : [.hud(1, 0.83, 0.55), .hud(0.94, 0.64, 0.29)]
        HUDPaint.gradient(rect, radius: radius, colors: colors, diagonal: true,
                          stroke: down ? .black.withAlphaComponent(0.3) : .white.withAlphaComponent(0.45))
        let ink = down ? NSColor.hud(0.97, 0.86, 0.66) : .hud(0.46, 0.23, 0.10)
        if icon == .tokens {
            let path = NSBezierPath()
            let scale: CGFloat = compact ? 0.5 : 0.375
            let segments: [[(CGFloat, CGFloat)]] = [[(7, 4), (4, 4), (4, 20), (7, 20)], [(17, 4), (20, 4), (20, 20), (17, 20)],
                                                     [(9, 8), (15, 8)], [(9, 12), (13, 12)], [(9, 16), (15, 16)]]
            for line in segments {
                for (index, pair) in line.enumerated() {
                    let p = NSPoint(x: rect.midX + (pair.0 - 12) * scale, y: rect.midY + (pair.1 - 12) * scale)
                    if index == 0 { path.move(to: p) } else { path.line(to: p) }
                }
            }
            path.lineWidth = compact ? 0.9 : 0.7
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            ink.setStroke()
            path.stroke()
        } else if icon == .cost {
            let config = NSImage.SymbolConfiguration(pointSize: compact ? 10.5 : 8.5, weight: .regular)
                .applying(.init(paletteColors: [ink]))
            if let symbol = NSImage(systemSymbolName: "dollarsign.circle", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let imageRect = NSRect(x: rect.midX - symbol.size.width / 2, y: rect.midY - symbol.size.height / 2,
                                       width: symbol.size.width, height: symbol.size.height)
                symbol.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }
}

private extension HUDKey {
    // Match the menu's secondary icon treatment without stacking a second glass material.
    func drawGlassControl() {
        let active = icon == .speaker && state == .on
        let fill = isHighlighted ? 0.20 : hovered ? 0.14 : active ? 0.11 : 0.065
        NSColor.white.withAlphaComponent(fill).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX, yBy: bounds.midY)
        transform.scaleX(by: 1, yBy: isFlipped ? 1 : -1)
        transform.concat()
        let path = NSBezierPath()
        path.lineWidth = 1.45
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        func line(_ points: [(CGFloat, CGFloat)]) {
            for (i, pair) in points.enumerated() {
                let point = CGPoint(x: pair.0, y: pair.1)
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
        }
        switch icon {
        case .tokens:
            line([(-3.5,-6),(-6,-6),(-6,6),(-3.5,6)])
            line([(3.5,-6),(6,-6),(6,6),(3.5,6)])
            for y: CGFloat in [-3, 0, 3] { line([(-2.5,y),(y == 3 ? 1 : 2.5,y)]) }
        case .cost:
            line([(0,-6.5),(0,6.5)])
            path.move(to: CGPoint(x: 3.7, y: -3.6))
            path.curve(to: CGPoint(x: -3.8, y: -2.6), controlPoint1: CGPoint(x: 2, y: -5.9),
                       controlPoint2: CGPoint(x: -3.8, y: -5.4))
            path.curve(to: CGPoint(x: 3.8, y: 2.6), controlPoint1: CGPoint(x: -3.8, y: 1.1),
                       controlPoint2: CGPoint(x: 3.8, y: -1.1))
            path.curve(to: CGPoint(x: -3.7, y: 3.6), controlPoint1: CGPoint(x: 3.8, y: 5.4),
                       controlPoint2: CGPoint(x: -2, y: 5.9))
        case .speaker:
            line([(-6.5,-2.2),(-4,-2.2),(-0.5,-5.2),(-0.5,5.2),(-4,2.2),(-6.5,2.2)])
            path.close()
            if active {
                for radius: CGFloat in [2.5, 5] {
                    path.move(to: CGPoint(x: radius, y: -radius*0.8))
                    path.curve(to: CGPoint(x: radius, y: radius*0.8),
                               controlPoint1: CGPoint(x: radius*1.42, y: -radius*0.4),
                               controlPoint2: CGPoint(x: radius*1.42, y: radius*0.4))
                }
            } else {
                line([(2.5,-1.9),(6.3,1.9)])
                line([(2.5,1.9),(6.3,-1.9)])
            }
        }
        (icon == .speaker && !active && !hovered ? MenuGlassTokens.secondaryInk : MenuGlassTokens.primaryInk).setStroke()
        path.stroke()
    }
}
