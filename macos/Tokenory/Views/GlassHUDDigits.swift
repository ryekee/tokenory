// [INPUT]: Formatted glass HUD value, SF Mono font and motion preference.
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
    private var value = ""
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

    static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2
    }

    func update(_ text: String, font: NSFont, animated: Bool) {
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
                if place.outgoing.string != nil { slide(place.outgoing, entering: false) }
                slide(place.current, entering: true)
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: ch == "," ? MenuGlassTokens.secondaryInk : MenuGlassTokens.primaryInk
            ]
            if let shadow = MenuGlassTokens.textShadow { attributes[.shadow] = shadow }
            place.current.string = NSAttributedString(string: String(ch), attributes: attributes)
        }
        if old.count != places.count || styleChanged { positionDigits() }
    }

    private func slide(_ glyph: CATextLayer, entering: Bool) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = entering ? 0 : 1
        fade.toValue = entering ? 1 : 0
        let shift = CABasicAnimation(keyPath: "transform.translation.y")
        let travel = (type?.pointSize ?? 0) * 0.38
        shift.fromValue = entering ? travel : 0
        shift.toValue = entering ? 0 : -travel
        let group = CAAnimationGroup()
        group.duration = 0.22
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
        let advance = ("0" as NSString).size(withAttributes: [.font: type]).width
        let height = ceil(type.ascender - type.descender) + 2
        let edge = leading ? 1 + CGFloat(places.count) * advance : bounds.width - 1
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, place) in places.enumerated() {
            let center = edge - (CGFloat(i) + 0.5) * advance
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
