// [INPUT]: Formatted glass HUD value, SF Pro Rounded font and motion preference.
// [OUTPUT]: Independent, interruptible digit transitions with stable place values.
// [POS]: Transparent foreground shared by the odometer and speed gauge.
import AppKit
import QuartzCore

@MainActor
final class GlassHUDDigits: NSView {
    // Keep at most two glyphs per place. A new update replaces the outgoing glyph.
    private struct Place {
        let current = CATextLayer()
        let outgoing = CATextLayer()
    }

    private var places: [Place] = []
    private(set) var value = ""
    private var type: NSFont?
    var leading = false
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    static func font(size: CGFloat) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: size) ?? base
    }

    // Measure exactly the advances used by the individual layers, including punctuation.
    private static func advances(_ text: String, font: NSFont) -> [CGFloat] {
        let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
        return text.reversed().map { ch in
            ch.isNumber ? digit : (String(ch) as NSString).size(withAttributes: [.font: font]).width
        }
    }

    static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil(advances(text, font: font).reduce(0, +)) + 2
    }

    func update(_ text: String, font: NSFont, animated: Bool, duration: TimeInterval = 0.22) {
        if !animated { settle() }
        guard text != value || font != type else { return }
        let motion = animated && !value.isEmpty && type == font && window != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let old = Array(value.reversed())
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while places.count > text.count {
            let last = places.removeLast()
            last.current.removeFromSuperlayer()
            last.outgoing.removeFromSuperlayer()
        }
        while places.count < text.count {
            let place = Place()
            place.outgoing.opacity = 0
            for glyph in [place.outgoing, place.current] {
                glyph.contentsScale = scale
                glyph.alignmentMode = .center
                layer?.addSublayer(glyph)
            }
            places.append(place)
        }
        let styleChanged = type != font
        type = font
        value = text
        for (i, ch) in text.reversed().enumerated() {
            guard styleChanged || !old.indices.contains(i) || old[i] != ch else { continue }
            let place = places[i]
            place.current.removeAllAnimations()
            place.outgoing.removeAllAnimations()
            if motion {
                place.outgoing.string = place.current.string
                if place.outgoing.string != nil { slide(place.outgoing, entering: false, duration: duration) }
                slide(place.current, entering: true, duration: duration)
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: ch == "," ? MenuGlassTokens.secondaryInk : MenuGlassTokens.primaryInk
            ]
            if let shadow = MenuGlassTokens.textShadow { attributes[.shadow] = shadow }
            place.current.string = NSAttributedString(string: String(ch), attributes: attributes)
        }
        positionDigits()
    }

    private func slide(_ glyph: CATextLayer, entering: Bool, duration: TimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = entering ? 0 : 1
        fade.toValue = entering ? 1 : 0
        let shift = CABasicAnimation(keyPath: "transform.translation.y")
        let travel = (type?.pointSize ?? 0) * 0.38
        shift.fromValue = entering ? travel : 0
        shift.toValue = entering ? 0 : -travel
        let group = CAAnimationGroup()
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        group.animations = [fade, shift]
        glyph.add(group, forKey: "digit")
    }

    override func layout() {
        super.layout()
        positionDigits()
    }

    private func positionDigits() {
        guard let type else { return }
        let widths = Self.advances(value, font: type)
        let height = ceil(type.ascender - type.descender) + 2
        var edge = leading ? 1 + widths.reduce(0, +) : bounds.width - 1
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, place) in places.enumerated() {
            let advance = widths[i]
            let center = edge - advance / 2
            edge -= advance
            let width = ceil(advance) + 2
            let rect = CGRect(x: ((center - width/2) * scale).rounded()/scale,
                              y: ((bounds.midY - height/2) * scale).rounded()/scale,
                              width: width, height: height)
            for glyph in [place.current, place.outgoing] {
                glyph.contentsScale = scale
                glyph.frame = rect
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        positionDigits()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() }
    }

    func settle() {
        for place in places {
            place.current.removeAllAnimations()
            place.outgoing.removeAllAnimations()
        }
    }
}
