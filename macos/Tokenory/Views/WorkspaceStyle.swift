// [INPUT]: The macOS appearance and the data role of each mark.
// [OUTPUT]: The workspace palette, spacing, type roles and shared geometry for sheets, cards, controls and tables.
// [POS]: Shared desktop workspace. DisplayNumberFont owns instrument readouts and system digits align table values.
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

    static func rounded(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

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
    static let lightFilterLabel = NSColor(srgbRed: 89 / 255, green: 99 / 255, blue: 110 / 255, alpha: 1)
    static let selection = NSColor(light: 0x0071E3, dark: 0x5C94FA)
    // Controls use a deeper ink on pale surfaces than a chart mark needs.
    static let selectedText = NSColor(light: 0x064FA7, dark: 0xB9D5FF)
    static let controlText = NSColor(light: 0x282A30, dark: 0xE5E5EB)
    static let controlSecondary = NSColor(light: 0x565963, dark: 0xB7B8C3)
    static let controlWell = NSColor(light: 0xF1F2F5, dark: 0x202126)
    static let controlEdge = NSColor(light: 0xD8DAE0, dark: 0x383940)
    static let controlFace = NSColor(light: 0xFCFCFD, dark: 0x34353D)
    static let controlRim = NSColor(light: 0xCED0D7, dark: 0x484A54)
    static let controlHighlight = NSColor(light: 0xE9F1FE, dark: 0x303F59)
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
    static let accountSurface = NSColor(light: 0xF6F9FE, dark: 0x191D25)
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

enum WorkspaceLayout {
    static let page: CGFloat = 22
    static let card: CGFloat = 18
    static let section: CGFloat = 16
    static let headingGap: CGFloat = 14
    static let group: CGFloat = 12
    static let related: CGFloat = 8
    static let captionGap: CGFloat = 4
    static let row: CGFloat = 44
    static let controlHeight: CGFloat = 26
    static let controlRadius: CGFloat = 8
    static let controlInset: CGFloat = 12
    static let tableInset: CGFloat = 16
    static let fieldInset: CGFloat = 2  // NSTextField's unbordered text inset

    static func sidebarLabelX(width: CGFloat) -> CGFloat { width < 136 ? 36 : 40 }
}

/// Rounded labels define structure. Logs, paths and changing digits keep their own faces.
@MainActor
enum WorkspaceType {
    static let sheetTitle = WorkspaceStyle.rounded(17, .semibold)
    static let heading = WorkspaceStyle.rounded(14, .semibold)
    static let row = WorkspaceStyle.rounded(13, .medium)
    static let control = WorkspaceStyle.rounded(12.5, .medium)
    static let compactLabel = WorkspaceStyle.rounded(12, .medium)
    static let caption = WorkspaceStyle.rounded(12)
    static let column = WorkspaceStyle.rounded(11.5, .medium)
    static let annotation = WorkspaceStyle.rounded(11, .medium)

    static func width(_ title: String, font: NSFont) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }
}

enum OverviewSpacing {
    static let titleToCard = WorkspaceLayout.headingGap
    static let sectionGap = WorkspaceLayout.section
    static let insightGridGap = WorkspaceLayout.group
}
