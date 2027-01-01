// [INPUT]: One fresh, host-selected account reading. No independent timer or I/O.
// [OUTPUT]: Opt-in 78 × 34 pt menu instrument and the matching illustration in Settings.
// [POS]: A percentage gets an arc, a balance gets a plain mark. The owning button exposes the full reading.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class MenuQuotaFace: TopView {
    static let width: CGFloat = 78

    let readout: NSAttributedString
    let readoutFrame: NSRect

    init(item: SubscriptionMenuItem) {
        let tint = item.remaining == 0 ? MenuGlassTokens.coral :
            item.warning ? MenuGlassTokens.amber : MenuGlassTokens.blue
        let side: CGFloat = item.remaining == nil ? 16 : 26
        let available = Self.width - side - 14
        let ink = item.warning ? tint : MenuGlassTokens.primaryInk
        let value = item.compactValue ?? item.value
        func measure(_ text: String, _ font: NSFont) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        }
        // Measure and draw the same glyph run. NSTextFieldCell can insert an ellipsis
        // inside an otherwise correctly sized readout when hosted in a status button.
        let fonts = [13, 12, 11, 10].map { DisplayNumberFont.native(size: CGFloat($0)) } +
            [NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
             NSFont.systemFont(ofSize: 10, weight: .semibold, width: .condensed)]
        readout = fonts.lazy.map { measure(value, $0) }.first { ceil($0.size().width) <= available }
            ?? measure("…", .systemFont(ofSize: 13, weight: .bold))
        let w = ceil(readout.size().width), h = ceil(readout.size().height)
        let x = floor((Self.width - side - 4 - w) / 2)
        readoutFrame = NSRect(x: x + side + 4, y: floor((34 - h) / 2), width: w, height: h)
        super.init(frame: .init(x: 0, y: 0, width: Self.width, height: 34))
        setAccessibilityElement(false)
        if let remaining = item.remaining {
            let track = remaining == 0 ? tint.withAlphaComponent(0.65) : NSColor.white.withAlphaComponent(0.15)
            let dial = QuotaDial(remaining: remaining, tint: tint, track: track, thickness: 2.25)
            dial.frame = NSRect(x: x, y: (34 - side) / 2, width: side, height: side)
            addSubview(dial)
        }
        let size: CGFloat = item.remaining == nil ? 16 : 13
        let kind: BrandKind = Brand.toolSlugs[item.provider] == nil ? .provider : .tool
        let mark = BrandIcon(name: item.provider, kind: kind, size: size)
        if mark.image?.isTemplate == true { mark.contentTintColor = MenuGlassTokens.primaryInk }
        mark.frame.origin = NSPoint(x: x + (side - size) / 2, y: (34 - size) / 2)
        addSubview(mark)
    }

    override func draw(_ dirtyRect: NSRect) {
        readout.draw(at: readoutFrame.origin)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
