// [INPUT]: Functional icon roles used by the desktop workspace.
// [OUTPUT]: Original-color, appearance-aware Kubai Duo Tone assets at the requested size.
// [POS]: Shared workspace icon mapping; tool and provider brands use BrandIcon.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

enum DesktopGlyph: String, CaseIterable {
    case streak = "streak-flame"
    case monthlyPace = "banknote"
    case datePicker = "calendar"
    case weekRhythm = "calendar-week"
    case speed = "gauge"
    case speedTrend = "chart-candlestick"
    case turnList = "list"
    case turnDetail = "clipboard"
    case reasoning = "thinking-brain"
    case tokenPerRequest = "calculator"
    case modelFocus = "cpu"
    case peakWindow = "focus"
    case agentWork = "hourglass"
    case activeDay = "chart-bar"
    case records = "file-text"
    case globalSettings = "settings"
    case hudSettings = "app-window"
    case subagents = "workflow"
    case toolsAndModels = "layers"
    case syncSettings = "cloud"
    case dataSettings = "hard-drive"
    case aboutSettings = "book-open"
    case insights = "sparkles"
    case device = "monitor"
    case filter = "filter"
    case conversation = "messages-square"
    case search = "search"
    case scan = "sync"
    case activityCalendar = "grid"
    case usageHabits = "repeat"
    case cache = "database"
    case usageHistory = "chart-line"
    case overview = "layout-dashboard"
    case pricing = "tag"
    case collection = "inbox"
    case sources = "folders"
    case generalSettings = "sliders"

    var assetName: String { "Duo-" + rawValue }
}

struct DesktopSymbol: View {
    let glyph: DesktopGlyph
    let size: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive

    init(_ glyph: DesktopGlyph, size: CGFloat = 18) {
        self.glyph = glyph
        self.size = size
    }

    var body: some View {
        Image(glyph.assetName)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .opacity(isEnabled && appearsActive ? 1 : 0.45)
            .accessibilityHidden(true)
    }
}
