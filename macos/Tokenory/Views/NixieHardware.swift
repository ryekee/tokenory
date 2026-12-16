// [INPUT]: Odometer reading, shared size mode, metric and sound controls.
// [OUTPUT]: Graphite enamel instrument housings, chrome bat switch and Bakelite audio key.
// [POS]: Static AppKit artwork for both Nixie panels. The host owns input and animation.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

@MainActor
enum NixieHardware {
    static let radius: CGFloat = 9

    static func bay(compact: Bool) -> NSRect {
        compact ? NSRect(x: 16, y: 11, width: 156, height: 34) : NSRect(x: 17, y: 13, width: 207, height: 48)
    }

    // Compact moves the switches to the right. Both cases retain the same width.
    static let minimumSlots = 9
    static func windowSize(compact: Bool, slots: Int = minimumSlots, speed: Bool = false) -> CGSize {
        let extra = CGFloat(max(0, slots - minimumSlots)) * 21
        return CGSize(width: 241 + extra, height: speed ? 80 : (compact ? 56 : 98))
    }

    static func configure(_ keys: [HUDKey], compact: Bool) {
        let frames = compact
            ? [NSRect(x: 175, y: 11, width: 28, height: 34), NSRect(x: 203, y: 11, width: 26, height: 34)]
            : [NSRect(x: 14, y: 63, width: 76, height: 26), NSRect(x: 161, y: 63, width: 66, height: 26)]
        for (key, frame) in zip(keys, frames) {
            key.theme = .nixie
            key.compact = compact
            key.frame = frame
            if compact || key === keys.last { key.autoresizingMask = [.minXMargin] }
        }
    }

    private static func ink(_ rgb: Int) -> NSColor {
        .hud(CGFloat(rgb >> 16) / 255, CGFloat((rgb >> 8) & 255) / 255, CGFloat(rgb & 255) / 255)
    }

    // A single tile of fine, non-directional baked enamel reused at all case widths.
    private static let grain: NSColor = {
        let side = 128
        var seed: UInt32 = 0x5092
        var pixels = [UInt8](repeating: 0, count: side * side * 2)
        for i in stride(from: 0, to: pixels.count, by: 2) {
            seed = seed &* 1664525 &+ 1013904223
            pixels[i] = UInt8(seed >> 24)
            pixels[i+1] = 11
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 16,
                                  bytesPerRow: side*2, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return .clear }
        return NSColor(patternImage: NSImage(cgImage: image, size: CGSize(width: 64, height: 64)))
    }()

    static func drawCase(_ rect: NSRect) {
        HUDPaint.gradient(rect, radius: radius, colors: [ink(0x666766), ink(0x323332), ink(0x090a09)],
                          stroke: ink(0x444645))
        let plate = rect.insetBy(dx: 1, dy: 1)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: plate, xRadius: radius-1, yRadius: radius-1).addClip()
        NSGradient(colors: [ink(0x2b2c2c), ink(0x1d1e1e), ink(0x121313)])?.draw(
            from: plate.origin, to: CGPoint(x: plate.minX + 10, y: plate.maxY), options: [.drawsAfterEndingLocation])
        grain.setFill()
        plate.fill()
        NSGraphicsContext.restoreGraphicsState()
        let r: CGFloat = rect.height < 50 ? 2.2 : 2.8
        let inset: CGFloat = rect.height < 50 ? 5.5 : 7
        screw(rect.minX+inset, rect.minY+inset, radius: r, angle: -32)
        screw(rect.maxX-inset, rect.minY+inset, radius: r, angle: 24)
        screw(rect.minX+inset, rect.maxY-inset, radius: r, angle: 52)
        screw(rect.maxX-inset, rect.maxY-inset, radius: r, angle: -14)
    }

    private static func roundPart(_ center: CGPoint, radius: CGFloat, shades: [NSColor]) {
        let rect = CGRect(x: center.x-radius, y: center.y-radius, width: 2*radius, height: 2*radius)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(ovalIn: rect).addClip()
        let highlight = CGPoint(x: center.x-radius*0.3, y: center.y-radius*0.4)
        NSGradient(colors: shades)?.draw(fromCenter: highlight, radius: 0, toCenter: center,
                                        radius: radius, options: [.drawsAfterEndingLocation])
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func screw(_ x: CGFloat, _ y: CGFloat, radius r: CGFloat, angle: CGFloat) {
        let center = CGPoint(x: x, y: y)
        roundPart(center, radius: r+0.5, shades: [ink(0x242629), ink(0x08090c)])
        roundPart(center, radius: r, shades: [ink(0x858a92), ink(0x464b54), ink(0x24272c)])
        let radians = angle * .pi / 180
        let dx = r * 0.76 * cos(radians), dy = r * 0.76 * sin(radians)
        let slot = NSBezierPath()
        slot.move(to: CGPoint(x: x-dx, y: y-dy))
        slot.line(to: CGPoint(x: x+dx, y: y+dy))
        slot.lineWidth = 0.9
        ink(0x0d0e11).setStroke()
        slot.stroke()
    }

    static func drawKey(_ icon: HUDKey.Icon, in bounds: CGRect, compact: Bool, selected: Bool, pressed: Bool) {
        let x = bounds.midX, y = bounds.midY
        if icon == .speaker {
            let center = CGPoint(x: compact ? x : bounds.maxX-12, y: compact ? y-4 : y)
            let jewel = compact ? CGPoint(x: x, y: y+9) : CGPoint(x: center.x-16, y: y)
            if !compact { legend("AUDIO", x: bounds.minX+15, y: y, lit: false) }
            audioButton(center, radius: compact ? 7 : 7.5, pressed: pressed || selected)
            if selected {
                roundPart(jewel, radius: 7, shades: [ink(0xff7810).withAlphaComponent(0.66), .clear])
            }
            roundPart(jewel, radius: 3, shades: [ink(0x14100c), ink(0x645044)])
            roundPart(jewel, radius: 2.35, shades: selected
                      ? [ink(0xfff2c9), ink(0xff891d), ink(0xc34105)]
                      : [ink(0x573826), ink(0x2a1c16)])
        } else {
            let cost = icon == .cost
            if compact {
                legend(cost ? "USD" : "TOK", x: x, y: y+9, lit: true)
            } else {
                legend("TOK", x: x-25, y: y, lit: !cost)
                legend("USD", x: x+25, y: y, lit: cost)
            }
            toggle(CGPoint(x: x, y: compact ? y-4 : y), compact: compact, cost: cost, pressed: pressed)
        }
    }

    private static func legend(_ text: String, x: CGFloat, y: CGFloat, lit: Bool) {
        let font = NSFont(name: "HelveticaNeue-Medium", size: 7) ?? .systemFont(ofSize: 7, weight: .medium)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: 0.75, .foregroundColor: NSColor.black]
        let label = text as NSString
        let size = label.size(withAttributes: attrs)
        let origin = CGPoint(x: x-size.width/2, y: y-size.height/2)
        label.draw(at: CGPoint(x: origin.x, y: origin.y+0.75), withAttributes: attrs)
        attrs[.foregroundColor] = ink(lit ? 0xffe2ac : 0xc2b9a9)
        label.draw(at: origin, withAttributes: attrs)
    }

    private static func audioButton(_ center: CGPoint, radius: CGFloat, pressed: Bool) {
        roundPart(center, radius: radius+0.8, shades: [ink(0x393c42), ink(0x060608)])
        let rim = CGRect(x: center.x-radius, y: center.y-radius, width: 2*radius, height: 2*radius)
        HUDPaint.gradient(rim, radius: radius, colors: [ink(0xa0a3a7), ink(0x50545b), ink(0x6e737b)], diagonal: true)
        roundPart(center, radius: radius-1, shades: [ink(0x2d2927), ink(0x080708)])
        roundPart(center, radius: radius-1.8, shades: pressed
                  ? [ink(0x393532), ink(0x1f1b19), ink(0x151312)]
                  : [ink(0x605954), ink(0x37322e), ink(0x191615)])
    }

    private static func toggle(_ center: CGPoint, compact: Bool, cost: Bool, pressed: Bool) {
        let r: CGFloat = compact ? 5.8 : 7
        let nut = NSBezierPath()
        for i in 0..<6 {
            let angle = CGFloat(i) * .pi / 3
            let point = CGPoint(x: center.x+r*cos(angle), y: center.y+r*sin(angle))
            if i == 0 { nut.move(to: point) } else { nut.line(to: point) }
        }
        nut.close()
        NSGraphicsContext.saveGraphicsState()
        nut.addClip()
        NSGradient(colors: [ink(0xd6dbe1), ink(0x767c86), ink(0x363b45)])?.draw(in: nut.bounds, angle: 55)
        NSGraphicsContext.restoreGraphicsState()
        roundPart(center, radius: r*0.56, shades: [.black, ink(0x24262c)])
        let length: CGFloat = compact ? 10 : 12
        let width: CGFloat = compact ? 4 : 4.5
        let direction: CGFloat = cost ? 1 : -1
        let lever = CGRect(x: direction*(length/2-1.5)-length/2, y: -width/2, width: length, height: width)
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: center.x, yBy: center.y)
        transform.rotate(byDegrees: -direction*8)
        transform.concat()
        HUDPaint.gradient(lever.offsetBy(dx: 0, dy: 1), radius: width/2, colors: [.black, .black.withAlphaComponent(0.6)])
        HUDPaint.gradient(lever, radius: width/2,
                          colors: [ink(0x878c90), pressed ? ink(0xc8cacc) : .white, ink(0xcfd1d1),
                                   ink(0x555957), ink(0x333538), ink(0x939796)],
                          stroke: .black.withAlphaComponent(0.45))
        let tip = CGPoint(x: direction*(length-1.5-width/2), y: 0)
        roundPart(tip, radius: width/2-0.25, shades: [ink(0xf0f0eb), ink(0xb1b3b4), ink(0x585b5c)])
        NSGraphicsContext.restoreGraphicsState()
    }
}
