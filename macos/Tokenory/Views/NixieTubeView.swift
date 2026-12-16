// [INPUT]: One decimal digit or an unlit tube, backing scale and motion policy.
// [OUTPUT]: A masked round end window, fine square anode mesh, stacked wires and a brief ignition peak.
// [POS]: Both Nixie instruments reuse the same bounded bitmap cache. No frame timer.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore

@MainActor
final class NixieTubeView: NSView {
    private let envelope = CALayer()
    private let plasma = CALayer()
    private let afterglow = CALayer()
    private let glass = CALayer()
    private(set) var digit: Int?
    private var initialized = false
    private var renderedSize = CGSize.zero
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for part in [envelope, afterglow, plasma, glass] { layer?.addSublayer(part) }
        afterglow.opacity = 0
        plasma.opacity = 0.87 // Reserve headroom for the ignition peak.
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if renderedSize != bounds.size { render(animated: false) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() }
        else if renderedSize != bounds.size || envelope.contentsScale != scale { render(animated: false) }
    }

    func setDigit(_ digit: Int?, animated: Bool) {
        let next = digit.flatMap { (0...9).contains($0) ? $0 : nil }
        let motion = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if initialized && next == self.digit {
            if !motion { settle() }
            return
        }
        self.digit = next
        render(animated: initialized && motion && window != nil)
        initialized = true
    }

    func settle() {
        plasma.removeAnimation(forKey: "ignite")
        afterglow.removeAnimation(forKey: "decay")
    }

    private func render(animated: Bool) {
        settle()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = self.scale
        let resized = renderedSize != bounds.size || envelope.contentsScale != scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if resized {
            renderedSize = bounds.size
            for part in [envelope, afterglow, plasma, glass] {
                part.frame = bounds
                part.contentsScale = scale
            }
            envelope.contents = Self.image(.envelope, size: bounds.size, scale: scale)
            glass.contents = Self.image(.glass, size: bounds.size, scale: scale)
        }
        let old = plasma.contents
        plasma.contents = digit.flatMap { Self.image(.digit($0), size: bounds.size, scale: scale) }
        guard animated && !resized else { return }
        if let old {
            afterglow.contents = old
            let decay = CABasicAnimation(keyPath: "opacity")
            decay.fromValue = 0.46
            decay.toValue = 0
            decay.duration = 0.065
            decay.timingFunction = CAMediaTimingFunction(name: .easeOut)
            afterglow.add(decay, forKey: "decay")
        }
        if digit != nil {
            let ignite = CAKeyframeAnimation(keyPath: "opacity")
            ignite.values = [1, 1, plasma.opacity]
            ignite.keyTimes = [0, 0.15, 1]
            ignite.duration = 0.08
            plasma.add(ignite, forKey: "ignite")
        }
    }

    private enum Part { case envelope, glass, digit(Int) }
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 3 * 1024 * 1024
        return cache
    }()

    private static func image(_ part: Part, size: CGSize, scale: CGFloat) -> CGImage? {
        let w = max(1, Int((size.width * scale).rounded()))
        let h = max(1, Int((size.height * scale).rounded()))
        let key = "\(part)-\(w)-\(h)-\(scale)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: scale, y: -scale)
        let width = CGFloat(w) / scale, height = CGFloat(h) / scale
        let b = CGRect(x: 0, y: 0, width: width, height: height)
        // The fascia hides the sides of the round end window. Only the arcs at the
        // crown and foot remain, preserving digit height on a narrow instrument.
        let diameter = max(height, width)
        let window = CGRect(x: b.midX - diameter/2, y: b.midY - diameter/2,
                            width: diameter, height: diameter)
        c.clip(to: b)
        c.addEllipse(in: window)
        c.clip()
        let factor = min(width / 24, height / 44)
        func coordinates() {
            c.translateBy(x: b.midX - 12 * factor, y: b.midY - 22 * factor)
            c.scaleBy(x: factor, y: factor)
            c.setLineCap(.round)
            c.setLineJoin(.round)
        }
        func stroke(_ n: Int, _ rgb: Int, _ alpha: CGFloat, _ line: CGFloat) {
            c.setStrokeColor(ink(rgb, alpha))
            c.setLineWidth(line)
            c.addPath(paths[n])
            c.strokePath()
        }
        switch part {
        case .envelope:
            c.setFillColor(ink(0x181210))
            c.fill(b)
            c.setFillColor(ink(0x888078, 0.42))
            let pin = min(1.2, width * 0.05)
            for y in [pin + 0.5, height - pin - 0.5] {
                c.fillEllipse(in: CGRect(x: b.midX-pin, y: y-pin, width: 2*pin, height: 2*pin))
            }
            coordinates()
            // Low contrast, cold metal is still visible when the socket is dark.
            for wire in order.reversed() {
                stroke(wire, 0x090707, 0.48, 1.12)
                stroke(wire, 0xbbaca0, 0.24, 0.52)
            }
        case .glass:
            drawGlass(c, bounds: b, window: window)
        case let .digit(n):
            let depth = order.firstIndex(of: n)!
            let tier = depth < 3 ? 0 : depth < 7 ? 1 : 2
            c.saveGState()
            c.translateBy(x: b.midX, y: b.midY)
            c.scaleBy(x: width, y: height)
            if let glow = CGGradient(colorsSpace: nil, colors: [ink(0xf75a13, 0.32), ink(0xff7319, 0)] as CFArray, locations: nil) {
                c.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 0.64, options: [])
            }
            c.restoreGState()
            coordinates()
            // A soft sheath of gas around a narrow wire. Depth gently changes
            // warmth and contrast without making rear digits disappear.
            let halo: CGFloat = [0.50, 0.46, 0.43][tier]
            for (width, alpha): (CGFloat, CGFloat) in [(12, 0.08), (9, 0.15), (7, 0.24), (5.4, 0.43), (4, 0.74)] {
                stroke(n, 0xff5009, halo * alpha, width)
            }
            stroke(n, 0xff8a27, 0.98, 3.1)
            stroke(n, [0xffe7b3, 0xffdca1, 0xffd493][tier], 1, max(1.55, 1 / factor / scale))
            for front in order.prefix(depth) {
                stroke(front, 0x160d09, 0.13, 0.55)
            }
        }
        guard let result = c.makeImage() else { return nil }
        cache.setObject(result, forKey: key, cost: result.bytesPerRow * h)
        return result
    }

    private static func ink(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    private static func drawGlass(_ c: CGContext, bounds b: CGRect, window: CGRect) {
        let compact = b.width < 17
        let pitch: CGFloat = compact ? 2.8 : 3.3
        c.saveGState()
        c.translateBy(x: b.midX, y: b.midY)
        c.rotate(by: -0.16)
        let reach = window.width
        let grid = CGMutablePath()
        for v in stride(from: pitch/2, through: reach, by: pitch) {
            for offset in [-v, v] {
                grid.move(to: CGPoint(x: offset, y: -reach))
                grid.addLine(to: CGPoint(x: offset, y: reach))
                grid.move(to: CGPoint(x: -reach, y: offset))
                grid.addLine(to: CGPoint(x: reach, y: offset))
            }
        }
        c.setLineWidth(0.40)
        c.addPath(grid)
        c.setStrokeColor(ink(0x080708, compact ? 0.18 : 0.28))
        c.strokePath()
        c.translateBy(x: 0.28, y: 0.28)
        c.addPath(grid)
        c.setStrokeColor(ink(0xf4dcca, compact ? 0.06 : 0.10))
        c.strokePath()
        c.restoreGState()

        // Round glass edge and a short off-axis reflection under the upper bezel.
        let center = CGPoint(x: b.midX, y: b.midY)
        let radius = window.width / 2
        if let vignette = CGGradient(colorsSpace: nil, colors: [ink(0, 0), ink(0, 0.42)] as CFArray, locations: nil) {
            c.drawRadialGradient(vignette, startCenter: center, startRadius: radius * 0.74,
                                 endCenter: center, endRadius: radius, options: [])
        }
        c.setLineWidth(1.5)
        c.setStrokeColor(ink(0xffebe0, 0.19))
        c.strokeEllipse(in: window)
        c.setLineCap(.round)
        c.setLineWidth(compact ? 0.6 : 1.0)
        c.addArc(center: center, radius: radius - 2, startAngle: -.pi/2 - 0.42,
                 endAngle: -.pi/2 - 0.14, clockwise: false)
        c.setStrokeColor(ink(0xfffaf4, 0.34))
        c.strokePath()
        let colors = [0.12, 0.025, 0, 0, 0.07].map { ink(0xffffff, $0) }
        if let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.12, 0.35, 0.82, 1]) {
            c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: b.width, y: 0), options: [])
        }
    }

    // Approximate front-to-back wire order for this instrument.
    private static let order = [1, 0, 2, 9, 3, 8, 4, 7, 5, 6]
    // Redrawn for the broad bowls, straight 1 and flat-topped 3 of the end-view tube.
    private static let paths: [CGPath] = {
        var paths: [CGPath] = []
        var p = CGMutablePath()
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: CGPoint(x: x, y: y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ u: CGFloat, _ v: CGFloat) {
            p.addCurve(to: CGPoint(x: u, y: v), control1: CGPoint(x: x, y: y), control2: CGPoint(x: a, y: b))
        }
        // 0
        move(12, 5)
        curve(6.1, 5, 4.1, 11.7, 4.1, 22)
        curve(4.1, 32.3, 6.1, 39, 12, 39)
        curve(17.9, 39, 19.9, 32.3, 19.9, 22)
        curve(19.9, 11.7, 17.9, 5, 12, 5)
        p.closeSubpath()
        paths.append(p)
        // 1
        p = CGMutablePath()
        move(12, 5.2)
        line(12, 38.8)
        paths.append(p)
        // 2
        p = CGMutablePath()
        move(4.8, 13)
        curve(4.8, 8.4, 7.9, 5.2, 12.2, 5.2)
        curve(16.7, 5.2, 19.4, 8.6, 19.4, 13.2)
        curve(19.4, 17.3, 17.5, 20, 13.8, 24.9)
        line(4.5, 38.8)
        line(19.7, 38.8)
        paths.append(p)
        // 3
        p = CGMutablePath()
        move(4.7, 5.4)
        line(19.1, 5.4)
        line(10.4, 18.4)
        curve(16.4, 17.9, 19.8, 22.5, 19.8, 28.6)
        curve(19.8, 34.5, 16.5, 39, 11.8, 39)
        curve(8, 39, 5.4, 36.9, 4.4, 33.4)
        paths.append(p)
        // 4
        p = CGMutablePath()
        move(16, 38.8)
        line(16, 5.4)
        line(3.9, 27.5)
        line(20.1, 27.5)
        paths.append(p)
        // 5
        p = CGMutablePath()
        move(19, 5.4)
        line(5.3, 5.4)
        line(5.3, 19.8)
        curve(7.3, 18.7, 9.4, 18.2, 11.7, 18.2)
        curve(16.8, 18.2, 19.7, 22.7, 19.7, 28.4)
        curve(19.7, 34.4, 16.6, 39, 11.6, 39)
        curve(8, 39, 5.4, 36.8, 4.4, 33.6)
        paths.append(p)
        // 6
        p = CGMutablePath()
        move(17.7, 5.4)
        curve(9.8, 7.9, 4.5, 17.2, 4.5, 26.9)
        curve(4.5, 34.5, 7.4, 39, 12.2, 39)
        curve(17, 39, 19.6, 34.6, 19.6, 28.6)
        curve(19.6, 22.5, 16.7, 18.5, 12.1, 18.5)
        curve(8.6, 18.5, 5.5, 21.4, 4.6, 25.5)
        paths.append(p)
        // 7
        p = CGMutablePath()
        move(4.6, 5.4)
        line(19.5, 5.4)
        line(7.5, 38.8)
        paths.append(p)
        // 8
        p = CGMutablePath()
        move(12, 5.2)
        curve(7.6, 5.2, 5.4, 8.1, 5.4, 12.6)
        curve(5.4, 16.8, 8.4, 20, 12, 20)
        curve(15.6, 20, 18.6, 16.8, 18.6, 12.6)
        curve(18.6, 8.1, 16.4, 5.2, 12, 5.2)
        p.closeSubpath()
        move(12, 20)
        curve(7.1, 20, 4.4, 24.3, 4.4, 29.3)
        curve(4.4, 35.3, 7.4, 39, 12, 39)
        curve(16.6, 39, 19.6, 35.3, 19.6, 29.3)
        curve(19.6, 24.3, 16.9, 20, 12, 20)
        p.closeSubpath()
        paths.append(p)
        // 9
        p = CGMutablePath()
        move(6.3, 38.6)
        curve(14.2, 36.1, 19.5, 26.8, 19.5, 17.1)
        curve(19.5, 9.5, 16.6, 5, 11.8, 5)
        curve(7, 5, 4.4, 9.4, 4.4, 15.4)
        curve(4.4, 21.5, 7.3, 25.5, 11.9, 25.5)
        curve(15.4, 25.5, 18.5, 22.6, 19.4, 18.5)
        paths.append(p)
        return paths
    }()
}
