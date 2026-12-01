// [INPUT]: App language, localized catalogs and the current reporting time zone.
// [OUTPUT]: Localized UI strings and calendar dates for ledger readouts.
// [POS]: Shared presentation formatting for the HUD, menus and statistics window.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

enum AppLanguage: String, CaseIterable {
    case system, english = "en", simplifiedChinese = "zh-Hans"
    var title: String {
        switch self {
        case .system: L("language.system")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }
}

enum Localization {
    static var language: AppLanguage { AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "system") ?? .system }
    static var identifier: String {
        let selected = language
        if selected != .system { return selected.rawValue }
        return Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages).first ?? "en"
    }
    static var reportingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }
    static var locale: Locale { Locale(identifier: identifier) }
    private static let catalogs: [String: Bundle] = {
        var bundles: [String: Bundle] = [:]
        for language in Bundle.main.localizations {
            if let url = Bundle.main.url(forResource: language, withExtension: "lproj") {
                bundles[language] = Bundle(url: url)
            }
        }
        return bundles
    }()
    static func string(_ key: String, language: String? = nil) -> String {
        let bundle = catalogs[language ?? identifier] ?? catalogs["en"]
        return bundle?.localizedString(forKey: key, value: nil, table: "Localizable") ?? key
    }
    static func format(_ key: String, _ arguments: [CVarArg], language: String? = nil) -> String {
        let selected = language ?? identifier
        return String(format: string(key, language: selected), locale: Locale(identifier: selected), arguments: arguments)
    }
    private static func dayStyle(_ zone: TimeZone) -> Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: zone).year().month().day().dateSeparator(.dash)
    }
    static func date(_ day: String) -> Date? { date(day, timeZone: .autoupdatingCurrent) }
    static func date(_ day: String, timeZone: TimeZone) -> Date? {
        try? dayStyle(timeZone).parse(day)
    }
    static func dayKey(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        dayStyle(timeZone).format(date)
    }
    static func day(_ value: String) -> String { day(value, compact: false) }

    static func day(_ value: String, compact: Bool, language: String = Localization.identifier) -> String {
        guard let date = date(value) else { return value }
        let locale = Locale(identifier: language)
        if compact && language == AppLanguage.simplifiedChinese.rawValue {
            let style = Date.VerbatimFormatStyle(
                format: "\(year: .padded(4))/\(month: .defaultDigits)/\(day: .defaultDigits)",
                locale: locale, timeZone: .autoupdatingCurrent, calendar: locale.calendar
            )
            return date.formatted(style)
        }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                              calendar: locale.calendar, timeZone: .autoupdatingCurrent))
    }
    static func month(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.timeZone = reportingCalendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("yMMMM")
        return formatter.string(from: date)
    }
    static func dateRange(_ from: String, _ to: String) -> String {
        guard let start = date(from), let end = date(to) else { return "\(from) / \(to)" }
        let formatter = DateIntervalFormatter(); formatter.locale = locale; formatter.timeZone = reportingCalendar.timeZone; formatter.dateStyle = .medium; formatter.timeStyle = .none
        return formatter.string(from: start, to: end)
    }
}
func L(_ key: String) -> String { Localization.string(key) }
func LF(_ key: String, _ arguments: CVarArg...) -> String { Localization.format(key, arguments) }
