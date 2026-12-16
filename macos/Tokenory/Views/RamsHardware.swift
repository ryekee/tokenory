// [INPUT]: Shared HUD readings, size mode and key state.
// [OUTPUT]: Matched matte cases, concentric metric keys and ribbed sound sliders for the Rams pair.
// [POS]: Static AppKit drawing only. Gesture and sound ownership stays with the HUD host.
import AppKit

@MainActor
enum RamsHardware {
    static func bay(compact: Bool) -> NSRect {
        compact ? NSRect(x: 14, y: 11, width: 120, height: 32) : NSRect(x: 17, y: 16, width: 200, height: 44)
    }

    static func windowSize(compact: Bool, reading: HUDReading? = nil, speed: Bool = false) -> CGSize {
        var size = compact ? CGSize(width: 208, height: 54) : CGSize(width: 234, height: 98)
        if let reading {
            let minimum = RamsFlapView.minimumWidth(for: reading, compact: compact)
            size.width += max(0, ceil(minimum - bay(compact: compact).width))
        }
        if speed { size.height = 114 }
        return size
    }

    static let radius: CGFloat = 7
    static let bayRadius: CGFloat = 3.5

    static func drawCase(_ rect: NSRect) {
        HUDPaint.gradient(rect, radius: radius, colors: [.hud(0.89, 0.88, 0.85), .hud(0.73, 0.72, 0.68)],
                          stroke: .black.withAlphaComponent(0.20))
        HUDPaint.gradient(rect.insetBy(dx: 0.6, dy: 0.85), radius: radius - 0.6,
                          colors: [.hud(0.925, 0.919, 0.90), .hud(0.88, 0.873, 0.845)],
                          stroke: .white.withAlphaComponent(0.45))
    }

    static func configure(_ keys: [HUDKey], compact: Bool) {
        let frames: [NSRect] = compact
            ? [NSRect(x: 139, y: 11, width: 24, height: 32), NSRect(x: 165, y: 11, width: 36, height: 32)]
            : [NSRect(x: 13, y: 64, width: 24, height: 24), NSRect(x: 37, y: 64, width: 24, height: 24),
               NSRect(x: 185, y: 64, width: 36, height: 24)]
        for (key, frame) in zip(keys, frames) {
            key.theme = .rams
            key.compact = compact
            key.frame = frame
            if compact || key === keys.last { key.autoresizingMask = [.minXMargin] }
        }
    }

    static func drawKey(_ icon: HUDKey.Icon, in bounds: CGRect, selected: Bool, pressed: Bool) {
        let orange = NSColor.hud(0.98, 0.33, 0.09)
        let dark = NSColor.hud(0.18, 0.18, 0.17)
        let x = bounds.midX, y = bounds.midY
        if icon == .speaker {
            let slot = CGRect(x: x-14, y: y-5, width: 28, height: 10)
            HUDPaint.gradient(slot, radius: 1.5, colors: [.hud(0.10, 0.10, 0.09), dark],
                              stroke: .white.withAlphaComponent(0.6))
            let thumb = CGRect(x: selected ? slot.maxX-16 : slot.minX, y: slot.minY, width: 16, height: slot.height)
            if selected {
                let opening = CGRect(x: slot.minX, y: slot.minY, width: thumb.minX-slot.minX, height: slot.height)
                orange.setFill()
                opening.insetBy(dx: 2, dy: 2).fill()
            }
            let highlights: [NSColor] = [.hud(0.86, 0.85, 0.82), .hud(0.74, 0.73, 0.70)]
            HUDPaint.gradient(thumb, radius: 1, colors: pressed ? highlights.reversed() : highlights,
                              stroke: .black.withAlphaComponent(0.3))
            for offset: CGFloat in [-2.5, 0, 2.5] {
                let groove = CGRect(x: thumb.midX+offset-0.5, y: thumb.minY+2, width: 0.75, height: 6)
                NSColor.black.withAlphaComponent(0.36).setFill()
                groove.fill()
                NSColor.white.withAlphaComponent(0.6).setFill()
                groove.offsetBy(dx: 0.75, dy: 0).fill()
            }
            return
        }
        let down = selected || pressed
        let socket = CGRect(x: x-8, y: y-8, width: 16, height: 16)
        // At HUD scale even a one-point offset reads as misalignment.
        let rim = down ? NSColor.hud(0.23, 0.23, 0.21) : .hud(0.72, 0.71, 0.68)
        rim.setFill()
        NSBezierPath(ovalIn: socket).fill()
        let face = socket.insetBy(dx: 1, dy: 1)
        let base = icon == .tokens ? orange : dark
        let top = icon == .tokens ? NSColor.hud(1, 0.40, 0.15) : .hud(0.24, 0.24, 0.23)
        HUDPaint.gradient(face, radius: face.width/2, colors: down ? [base, top] : [top, base],
                          stroke: .black.withAlphaComponent(down ? 0.35 : 0.12))
    }
}
