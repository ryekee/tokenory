// [INPUT]: Desktop workspace roles, including the subscription quota ring and the next-month outlook.
// [OUTPUT]: Original-color, appearance-aware Kubai Duo Tone assets at the requested size.
// [POS]: Shared workspace icon mapping; tool and provider brands use BrandIcon.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

enum DesktopGlyph: String, CaseIterable {
    case streak = "streak-flame"
    case monthlyPace = "banknote"
    case nextMonth = "telescope"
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
    case mobileSettings = "smartphone"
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
    case subscriptions = "chart-donut"
    case collection = "inbox"
    case sources = "folders"
    case generalSettings = "sliders"

    var assetName: String { "Duo-" + rawValue }
}

final class DesktopSymbol: NSImageView {
    init(_ glyph: DesktopGlyph, size: CGFloat = 18) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        image = NativeImage.asset(glyph.assetName, size: size, template: false)
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
