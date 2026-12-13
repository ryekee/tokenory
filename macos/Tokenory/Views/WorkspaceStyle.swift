// [INPUT]: The macOS appearance and the data role of each mark.
// [OUTPUT]: Neutral charcoal Liquid Glass dark and minimalist light colors, shared dashboard/Settings backgrounds, luminous pastel semantic accents and concentric layout metrics.
// [POS]: Shared card surfaces and exterior headers; OverviewSpacing defines the overview title and card gaps.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    convenience init(light: UInt32, dark: UInt32) {
        self.init(name: nil) { appearance in
            NSColor(rgb: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }
}

enum WorkspaceStyle {
    static let panelRadius: CGFloat = 16
    static let fieldRadius: CGFloat = 10

    private static let page = NSColor(light: 0xF5F5F7, dark: 0x0E0E11)
    private static let panel = NSColor(light: 0xFFFFFF, dark: 0x17171C)
    private static let coral = NSColor(light: 0xE04F5F, dark: 0xFF7A75)
    private static let emerald = NSColor(light: 0x10A37F, dark: 0x4CDB90)
    private static let amber = NSColor(light: 0xD99100, dark: 0xFABE52)

    static let sidebarTint = NSColor(light: 0xEAEAEF, dark: 0x18181D)
    static let detailTint = NSColor(light: 0xF5F5F7, dark: 0x101014)
    static let text = NSColor(light: 0x1D1D1F, dark: 0xF5F5F7)
    static let subtext = NSColor(light: 0x6E6E73, dark: 0x9898A2)
    static let warning = NSColor(light: 0xB25000, dark: 0xFABE52)
    static let warningSurface = NSColor(light: 0xFFF3DC, dark: 0x2E2212)
    static let lightFilterLabel = NSColor(srgbRed: 89 / 255, green: 99 / 255, blue: 110 / 255, alpha: 1)
    static let darkDropdownLabel = NSColor(srgbRed: 205 / 255, green: 205 / 255, blue: 212 / 255, alpha: 1)
    static let darkDropdownUnderlay = NSColor.white.withAlphaComponent(0.08)
    static let selection = NSColor(light: 0x0071E3, dark: 0x5C94FA)
    static let chartHighlight = NSColor.white.withAlphaComponent(0.16)
    static let onSelection = NSColor(light: 0xFFFFFF, dark: 0x0F0F0F)
    static let localUsage = NSColor(light: 0x0A84FF, dark: 0x5C94FA)
    static let outputTokens = emerald
    static let cacheRead = NSColor(light: 0x5856D6, dark: 0xAD8FFF)
    static let cacheWrite = NSColor(light: 0x0099B8, dark: 0x52D1EB)
    static let reasoningTokens = NSColor(light: 0x7C7C88, dark: 0x9A9AA6)
    static let toolWait = NSColor(light: 0xB86B2B, dark: 0xFFB067)
    static let otherTurnTime = NSColor(light: 0x5856D6, dark: 0x7986CB)

    static let canvas = page
    static let surface = panel
    static let costColor = coral
    static let otherDevices = emerald
    static let fastUsage = amber

    static let cardBorder = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.085)
            : NSColor.black.withAlphaComponent(0.06)
    }
    static let rowHairline = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.06)
    }
    static let sidebarSelectionFill = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return selection.withAlphaComponent(dark ? 0.16 : 0.11)
    }
    static let sidebarSelectionStroke = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.07)
            : selection.withAlphaComponent(0.08)
    }
    static func cardShadowOpacity(dark: Bool) -> Float { dark ? 0 : 0.045 }

    static func toolColor(_ key: String) -> NSColor {
        switch key {
        case "codex": localUsage
        case "claude": .systemOrange
        case "micode": outputTokens
        case "copilot": cacheRead
        case "cline": cacheWrite
        case "antigravity": .systemPurple
        case "antigravity-cli": .systemIndigo
        case "devin-cli": .systemBlue
        case "gemini": .systemCyan
        case "kilo": amber
        case "kimi": .systemTeal
        case "openclaw": .systemRed
        case "pi": .systemBrown
        case "qwen": .systemGreen
        default: reasoningTokens
        }
    }
}

enum OverviewSpacing {
    static let titleToCard: CGFloat = 12
    static let sectionGap: CGFloat = 28
    static let insightGridGap: CGFloat = 14
}
