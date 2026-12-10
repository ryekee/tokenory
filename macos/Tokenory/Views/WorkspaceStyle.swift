// [INPUT]: The macOS appearance and the data role of each mark.
// [OUTPUT]: Tokyo Neon and Tokyo Neon Light colors, shared dashboard and Settings column backgrounds, warning and dropdown colors, chart highlights and layout metrics.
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
    static let panelRadius: CGFloat = 12
    static let fieldRadius: CGFloat = 8

    private static let page = NSColor(light: 0xF6F8FA, dark: 0x100E18)
    private static let panel = NSColor(light: 0xFFFFFF, dark: 0x20182C)
    private static let pink = NSColor(light: 0xE10067, dark: 0xFF4081)
    private static let mint = NSColor(light: 0x00A677, dark: 0x69F0AE)
    private static let yellow = NSColor(light: 0xBF8A00, dark: 0xFFEA00)

    static let sidebarTint = NSColor(light: 0xE5E7EA, dark: 0x333335)
    static let detailTint = NSColor(light: 0xF6F8FA, dark: 0x241F2A)
    static let text = NSColor(light: 0x231B32, dark: 0xFFFFFF)
    static let subtext = NSColor(light: 0x60566E, dark: 0xC5C3C8)
    static let warning = NSColor(light: 0x9D5200, dark: 0xFFAE58)
    static let warningSurface = NSColor(light: 0xFCE7CC, dark: 0x402A19)
    static let lightFilterLabel = NSColor(srgbRed: 89 / 255, green: 99 / 255, blue: 110 / 255, alpha: 1)
    static let darkDropdownLabel = NSColor(srgbRed: 197 / 255, green: 195 / 255, blue: 202 / 255, alpha: 1)
    static let darkDropdownUnderlay = NSColor.white.withAlphaComponent(0.12)
    static let selection = NSColor(light: 0x2E579E, dark: 0xFF4081)
    static let chartHighlight = NSColor.white.withAlphaComponent(0.18)
    static let onSelection = NSColor(light: 0xFFFFFF, dark: 0x20182C)
    static let localUsage = NSColor(light: 0x008CE0, dark: 0x00B0FF)
    static let outputTokens = mint
    static let cacheRead = NSColor(light: 0x5260BD, dark: 0x5C6BC0)
    static let cacheWrite = NSColor(light: 0xC31978, dark: 0xF50057)
    static let reasoningTokens = NSColor(light: 0x716B80, dark: 0xA19EA6)
    static let toolWait = NSColor(light: 0xB86B2B, dark: 0xFFB067)
    static let otherTurnTime = NSColor(light: 0x5260BD, dark: 0x7986CB)

    static let canvas = page
    static let surface = panel
    static let costColor = pink
    static let otherDevices = mint
    static let fastUsage = yellow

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
        case "kilo": yellow
        case "kimi": .systemTeal
        case "openclaw": .systemRed
        case "pi": .systemBrown
        case "qwen": .systemGreen
        default: reasoningTokens
        }
    }
}

enum OverviewSpacing {
    static let titleToCard: CGFloat = 14
    static let sectionGap: CGFloat = 32
    static let insightGridGap: CGFloat = 12
}
