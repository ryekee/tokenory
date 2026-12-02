// [INPUT]: A functional icon role and size for a native control.
// [OUTPUT]: A monochrome Kubai Line image tinted by the surrounding foreground style.
// [POS]: Shared menu-bar and workspace controls; brand imagery remains in BrandIcon.
// [PROTOCOL]: Update this header on change, then check AGENTS.md.
import SwiftUI

enum DesktopLineGlyph: String, CaseIterable {
    case filter
    case conversation = "messages-square"
    case calendar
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

struct DesktopLineSymbol: View {
    let glyph: DesktopLineGlyph
    let size: CGFloat

    init(_ glyph: DesktopLineGlyph, size: CGFloat = 16) {
        self.glyph = glyph
        self.size = size
    }

    var body: some View {
        Image(glyph.assetName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
