// [INPUT]: Exact HUD readings, available bay width and motion policy.
// [OUTPUT]: Grouped split-flap digits with orange cents, fixed punctuation, metal pivots and landing ticks.
// [POS]: Rams odometer insert. Only the moving leaves animate, in Core Animation.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore

@MainActor
final class RamsFlapView: NSView {
    var onFlip: (() -> Void)?
    private let compact: Bool
    private var reading: HUDReading?
    private var tiles: [Tile] = []
    private var marks: [(String, CGPoint)] = []
    private var lastSize = CGSize.zero
    private var images: [Int: CGImage] = [:]
    private var digits: [Int] = []
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    override var isFlipped: Bool { true }

    init(frame: NSRect, compact: Bool) {
        self.compact = compact
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private struct Layout {
        var digits: [Int] = []
        var prefix = ""
        var cents = 0
        var marks: [Int: String] = [:]
        var prefixWidth: CGFloat = 0
        var gutter: CGFloat
        var gap: CGFloat
        var punctuation: CGFloat
        var fixed: CGFloat {
            2 * gutter + prefixWidth + CGFloat(max(0, digits.count - 1)) * gap + CGFloat(marks.count) * punctuation
        }

        init(_ reading: HUDReading, compact: Bool) {
            gutter = compact ? 3.5 : 4
            gap = compact ? 2 : 3
            punctuation = compact ? 4 : 6
            guard let value = reading.value else { return }
            let cost = reading.metric == .cost
            if cost {
                cents = 2
                prefix = reading.metric.displayPrefix
                prefixWidth = (compact ? 9 : 12) * CGFloat(prefix.count) + 2
            }
            digits = String(format: "%06lld", value).compactMap(\.wholeNumberValue)
            for i in 1..<digits.count {
                let place = digits.count - i
                if place == cents { marks[i] = "." }
                else if (place - cents).isMultiple(of: 3) { marks[i] = "," }
            }
        }
    }

    static func minimumWidth(for reading: HUDReading, compact: Bool) -> CGFloat {
        let layout = Layout(reading, compact: compact)
        return ceil(layout.fixed + CGFloat(layout.digits.count) * (compact ? 10 : 13))
    }

    static func steps(from start: Int, to end: Int) -> [Int] {
        let distance = (end - start + 10) % 10
        let count = min(3, distance)
        guard count > 0 else { return [] }
        return (1...count).map { (start + ($0 * distance + count / 2) / count) % 10 }
    }

    func update(_ next: HUDReading, animated: Bool) {
        let previous = reading
        reading = next
        let layout = Layout(next, compact: compact)
        let animate = animated && previous?.day == next.day && previous?.metric == next.metric
            && previous?.value != nil && (next.value ?? -1) >= (previous?.value ?? 0)
        let old = digits
        digits = layout.digits
        if tiles.count != digits.count || previous?.metric != next.metric
            || lastSize != bounds.size {
            rebuild(layout, initial: animate ? old : digits)
        }
        if !animate { settle(); return }
        for (i, tile) in tiles.enumerated() where tile.target != digits[i] {
            tile.target = digits[i]
            tile.pending = Self.steps(from: tile.landing, to: tile.target)
            if tile.task != nil || tile.pending.isEmpty { continue }
            let delay = min(6, digits.count - i - 1) * 26
            tile.task = Task { @MainActor [weak self, weak tile] in
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard let tile else { return }
                while !tile.pending.isEmpty, !Task.isCancelled {
                    let duration = tile.pending.count == 1 ? 135 : 110
                    tile.landing = tile.pending.removeFirst()
                    self?.flip(tile, duration: Double(duration) / 1000)
                    do { try await Task.sleep(for: .milliseconds(duration)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.snap(tile, to: tile.landing)
                    self?.onFlip?()
                }
                tile.task = nil
            }
        }
    }

    func settle() {
        for (tile, digit) in zip(tiles, digits) {
            tile.task?.cancel()
            tile.task = nil
            tile.pending = []
            tile.target = digit
            snap(tile, to: digit)
        }
    }

    override func layout() {
        super.layout()
        if lastSize != bounds.size, let reading { rebuild(Layout(reading, compact: compact), initial: digits) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let reading { rebuild(Layout(reading, compact: compact), initial: digits) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() }
    }

    private func rebuild(_ layout: Layout, initial: [Int]) {
        lastSize = bounds.size
        for tile in tiles {
            tile.task?.cancel()
            tile.base.removeFromSuperlayer()
        }
        tiles.removeAll()
        marks.removeAll()
        images.removeAll()
        needsDisplay = true
        guard !layout.digits.isEmpty else { return }
        let step = (bounds.width - layout.fixed) / CGFloat(layout.digits.count)
        let width = max(1, floor(step * scale) / scale)
        var x = layout.gutter
        if !layout.prefix.isEmpty {
            marks.append((layout.prefix, CGPoint(x: x + layout.prefixWidth / 2 - 1, y: bounds.midY)))
            x += layout.prefixWidth
        }
        let inset: CGFloat = compact ? 2.5 : 3
        for i in layout.digits.indices {
            if let mark = layout.marks[i] {
                marks.append((mark, CGPoint(x: x + (layout.punctuation - layout.gap) / 2,
                                            y: bounds.midY + (compact ? 4 : 7))))
                x += layout.punctuation
            }
            let rect = CGRect(x: (x * scale).rounded() / scale, y: inset,
                              width: width, height: max(2, bounds.height - 2 * inset))
            let isCent = i >= layout.digits.count - layout.cents
            let tile = Tile(frame: rect, isCent: isCent, compact: compact)
            layer?.addSublayer(tile.base)
            tiles.append(tile)
            let index = initial.count - layout.digits.count + i
            tile.target = initial.indices.contains(index) ? initial[index] : 0
            snap(tile, to: tile.target)
            x += step + layout.gap
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: RamsHardware.bayRadius, yRadius: RamsHardware.bayRadius)
        NSColor.hud(0.06, 0.06, 0.07).setFill()
        path.fill()
        if digits.isEmpty {
            HUDPaint.text("—", center: CGPoint(x: bounds.midX, y: bounds.midY), font: font(16), color: .lightGray)
        }
        for (text, point) in marks {
            let prefix = text.contains("$")
            HUDPaint.text(text, center: point, font: font((compact ? 11 : 14) + (prefix ? 1 : 0)),
                          color: prefix ? .hud(0.85, 0.84, 0.80) : .hud(0.62, 0.61, 0.58))
        }
    }

    private func font(_ size: CGFloat) -> NSFont {
        NSFont(name: "HelveticaNeue-Medium", size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .medium)
    }

    // Render a whole glyph at the same baseline for both leaves, then clip exactly at the axle.
    private func image(_ digit: Int, tile: Tile, upper: Bool) -> CGImage? {
        let key = digit + (tile.isCent ? 10 : 0) + (upper ? 20 : 0)
        if let image = images[key] { return image }
        let size = tile.top.bounds.size
        guard let context = CGContext(data: nil, width: Int(ceil(size.width * scale)),
            height: Int(ceil(size.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -CGFloat(context.height) / size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let colors: [NSColor]
        if tile.isCent {
            colors = upper ? [.hud(1, 0.39, 0.145), .hud(0.95, 0.34, 0.11)]
                           : [.hud(0.92, 0.31, 0.09), .hud(0.90, 0.30, 0.08)]
        } else {
            colors = upper ? [.hud(0.165, 0.165, 0.16), .hud(0.15, 0.15, 0.145)]
                           : [.hud(0.13, 0.13, 0.125), .hud(0.12, 0.12, 0.115)]
        }
        let half = CGRect(origin: .zero, size: size)
        let shape = NSBezierPath(roundedRect: half.insetBy(dx: 0, dy: -3).offsetBy(dx: 0, dy: upper ? 3 : -3),
                                 xRadius: 2.5, yRadius: 2.5)
        shape.addClip()
        NSGradient(colors: colors)?.draw(from: .zero, to: CGPoint(x: 0, y: size.height), options: [])
        if upper {
            NSColor.white.withAlphaComponent(0.07).setFill()
            NSRect(x: 0, y: 0, width: size.width, height: 0.5).fill()
        }
        let pointSize = min(compact ? 18 : 24, (size.width - (compact ? 2 : 3)) * 1.55)
        let type = font(max(compact ? 12 : 15, pointSize))
        let baseline = (upper ? size.height : 0) + type.capHeight / 2
        let attributes: [NSAttributedString.Key: Any] = [.font: type,
            .foregroundColor: tile.isCent ? NSColor.white : NSColor.hud(0.97, 0.97, 0.95)]
        let glyph = String(digit) as NSString
        glyph.draw(at: CGPoint(x: (size.width - glyph.size(withAttributes: attributes).width) / 2,
                               y: baseline - type.ascender), withAttributes: attributes)
        let result = context.makeImage()
        images[key] = result
        return result
    }

    private func snap(_ tile: Tile, to digit: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.landing = digit
        for leaf in [tile.fall, tile.land] {
            leaf.removeAllAnimations()
            leaf.sublayers?.first?.removeAllAnimations()
            leaf.isHidden = true
        }
        tile.top.contents = image(digit, tile: tile, upper: true)
        tile.bottom.contents = image(digit, tile: tile, upper: false)
        CATransaction.commit()
    }

    private func flip(_ tile: Tile, duration: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.fall.contents = tile.top.contents
        tile.top.contents = image(tile.landing, tile: tile, upper: true)
        tile.land.contents = image(tile.landing, tile: tile, upper: false)
        let start = CACurrentMediaTime()
        func swing(_ leaf: CALayer, angles: [Double], times: [NSNumber], curves: [CAMediaTimingFunction],
                   light: [Double], delay: Double) {
            leaf.isHidden = false
            let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.x")
            rotation.values = angles
            rotation.keyTimes = times
            rotation.timingFunctions = curves
            let brightness = CAKeyframeAnimation(keyPath: "opacity")
            brightness.values = light.map { 1 - $0 }
            brightness.keyTimes = times
            for effect in [rotation, brightness] {
                effect.duration = duration / 2
                effect.beginTime = start + delay
                effect.fillMode = .both
                effect.isRemovedOnCompletion = false
                let surface = effect === brightness ? leaf.sublayers?.first : leaf
                surface?.add(effect, forKey: effect.keyPath)
            }
        }
        swing(tile.fall, angles: [0, -.pi / 2], times: [0, 1],
              curves: [.init(controlPoints: 0.55, 0.055, 0.675, 0.19)], light: [1, 0.3], delay: 0)
        swing(tile.land, angles: [.pi / 2, -.pi / 90, 0], times: [0, 0.78, 1],
              curves: [.init(controlPoints: 0.215, 0.61, 0.355, 1), .init(name: .easeOut)],
              light: [0.45, 1, 1], delay: duration / 2)
        CATransaction.commit()
    }

    @MainActor private final class Tile {
        let base = CALayer(), top = CALayer(), bottom = CALayer(), fall = CALayer(), land = CALayer()
        let isCent: Bool
        var target = 0
        var landing = 0
        var pending: [Int] = []
        var task: Task<Void, Never>?

        init(frame: CGRect, isCent: Bool, compact: Bool) {
            self.isCent = isCent
            base.name = "rams.digit"
            base.frame = frame
            var perspective = CATransform3DIdentity
            perspective.m34 = -1 / 180
            base.sublayerTransform = perspective
            let center = CGPoint(x: frame.width / 2, y: frame.height / 2)
            for leaf in [top, bottom, fall, land] {
                let upper = leaf === top || leaf === fall
                leaf.bounds = CGRect(x: 0, y: 0, width: frame.width, height: center.y)
                leaf.anchorPoint = CGPoint(x: 0.5, y: upper ? 1 : 0)
                leaf.position = center
                if leaf === fall || leaf === land {
                    let shadow = CALayer()
                    shadow.frame = leaf.bounds
                    shadow.backgroundColor = NSColor.black.cgColor
                    shadow.opacity = 0
                    shadow.cornerRadius = 2.5
                    shadow.maskedCorners = upper ? [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                                                : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                    leaf.addSublayer(shadow)
                }
                base.addSublayer(leaf)
            }
            let seam = CALayer()
            seam.frame = CGRect(x: 0, y: center.y - 0.25, width: frame.width, height: 0.5)
            seam.backgroundColor = NSColor.black.withAlphaComponent(0.70).cgColor
            base.addSublayer(seam)
            let w: CGFloat = compact ? 1 : 1.5
            let h: CGFloat = compact ? 4 : 5
            for x in [0, frame.width - w] {
                let pin = CAGradientLayer()
                pin.frame = CGRect(x: x, y: center.y - h / 2, width: w, height: h)
                pin.cornerRadius = w / 2
                pin.colors = [NSColor.hud(0.42, 0.42, 0.40), .hud(0.27, 0.27, 0.26), .hud(0.19, 0.19, 0.18)].map(\.cgColor)
                base.addSublayer(pin)
            }
        }
    }
}
