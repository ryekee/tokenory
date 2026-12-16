// [INPUT]: A functional icon role and size for a native control.
// [OUTPUT]: Monochrome Kubai Line controls including a single conversation bubble tinted by the surrounding foreground style.
// [POS]: Shared menu-bar, workspace and mobile download controls; brand imagery remains in BrandIcon.
// [PROTOCOL]: Update this header on change, then check AGENTS.md.
import AppKit

enum DesktopLineGlyph: String, CaseIterable {
    case airDrop = "airdrop"
    case qrCode = "qr-code"
    case copy
    case smartphone
    case close = "x"
    case arrowUpRight = "arrow-up-right"
    case filter
    case conversation = "message-circle"
    case calendar
    case today = "calendar-1"
    case info
    case chevronDown = "chevron-down"
    case hud = "app-window"
    case chevronLeft = "chevron-left"
    case chevronRight = "chevron-right"
    case refresh = "rotate-cw"
    case settings
    case power
    case check
    case partialDay = "clock-alert"
    case unpriced = "circle-dashed"
    case alert = "circle-alert"

    var assetName: String { "Line-" + rawValue }
}

final class DesktopLineSymbol: NSImageView {
    init(_ glyph: DesktopLineGlyph, size: CGFloat = 16) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        image = NativeImage.asset(glyph.assetName, size: size, template: true)
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
