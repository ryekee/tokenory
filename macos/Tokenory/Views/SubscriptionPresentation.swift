// [INPUT]: A provider's quota observations and the current locale.
// [OUTPUT]: Localized cycle ranges, quota budgets, risk-first ordered menu selections and natural-day comparisons.
// [POS]: Show the time reference separately from the provider reading. Exclude stale data from advice.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

enum SubscriptionText {
    static func family(_ group: SubscriptionModelGroup) -> String {
        switch group {
        case .gemini: return "Gemini"
        case .claudeGpt: return "Claude / GPT"
        case .opus: return "Opus"
        case .sonnet: return "Sonnet"
        case .fable: return "Fable"
        case .spark: return "Codex Spark"
        case .codexMain: return "Codex"
        }
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).locale(Localization.locale))
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value > 0 && value < 0.1 { return "<0.1%" }
        if value < 100 && value > 99.9 { return ">99.9%" }
        return number(value) + "%"
    }

    static func title(_ window: SubscriptionWindow) -> String {
        let title = window.title ?? ""
        if let group = window.modelGroup, [.gemini, .claudeGpt, .spark].contains(group),
           window.windowMinutes == 300 || window.isWeekly {
            let cadence = L(window.windowMinutes == 300 ? "subscription.fiveHours" : "subscription.weekly")
            return family(group) + " · " + cadence
        }
        let generic = ["", "weekly", "week", "daily", "day", "session", "monthly", "primary", "secondary", "tertiary",
                       "5-hour", "5h", "7-day", "7d", "hourly", "usage", "limit"]
        if !generic.contains(title.lowercased()) { return title }
        if title.lowercased() == "monthly" { return L("subscription.monthly") }
        if window.isWeekly { return L("subscription.weekly") }
        switch window.windowMinutes {
        case 1440: return L("subscription.daily")
        case 300: return L("subscription.fiveHours")
        case let minutes? where (1...527_040).contains(minutes):
            return LF("subscription.durationQuota", duration(Double(minutes) * 60))
        default: return title.isEmpty ? L("subscription.quota") : title
        }
    }

    static func shortTitle(_ window: SubscriptionWindow) -> String {
        if let group = window.modelGroup, group != .codexMain {
            if window.isWeekly { return family(group) + " " + L("subscription.weekShort") }
            if window.windowMinutes == 300 { return family(group) + " " + L("subscription.sessionShort") }
        }
        let full = title(window)
        if full == L("subscription.weekly") { return L("subscription.weekShort") }
        if full == L("subscription.daily") { return L("subscription.dayShort") }
        if full == L("subscription.fiveHours") { return L("subscription.sessionShort") }
        return full
    }

    static func metric(_ metric: SubscriptionMetric) -> String {
        if metric.label.hasPrefix("subscription.metric.") { return L(metric.label) }
        let keys = ["reviews": "reviews", "loaded": "loaded", "stored": "stored", "balance": "balance",
                    "requests": "requests", "tokens": "tokens", "spent": "spend", "usage": "usage"]
        return keys[metric.label.lowercased()].map { L("subscription.metric." + $0) } ?? metric.label
    }

    /// Keep the exact provider value in the card, tooltip and accessibility label.
    /// Abbreviate only plain amounts with the collector's unambiguous number format.
    static func compactBalance(_ value: String, locale: Locale = Localization.locale) -> String? {
        guard value.count > 8, let parts = value.wholeMatch(
            of: /([$¥￥€£₹]?)(-?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?)(?: (credits|points|[A-Z]{3}))?/
        ), parts.1.isEmpty || parts.3 == nil,
              let amount = Double(parts.2.replacingOccurrences(of: ",", with: "")), amount.isFinite
        else { return nil }
        var prefix = String(parts.1)
        var suffix = ""
        if let unit = parts.3 {
            switch unit {
            case "USD": prefix = "$"
            case "CNY": prefix = "¥"
            case "EUR": prefix = "€"
            case "GBP": prefix = "£"
            case "credits", "points": break
            default: suffix = " " + unit
            }
        }
        if amount > 0 && amount < 0.01 { return "<" + prefix + "0.01" + suffix }
        let scale = compactUsageUnits(locale: locale).first { abs(amount) >= $0.divisor } ?? (1, "")
        let digits = scale.divisor > 1 ? 1 : 2
        let number = (amount / scale.divisor).formatted(.number.grouping(.never)
            .rounded(rule: .down).precision(.fractionLength(0...digits)).locale(Locale(identifier: "en_US")))
        return prefix + number + scale.suffix + suffix
    }

    static func periodCaption(_ value: String) -> String {
        let keys = ["last 30 days": "last30", "past 30 days": "last30", "this month": "month",
                    "daily": "daily", "weekly": "weekly",
                    "current month": "month", "this week": "week", "today": "today", "monthly": "monthly",
                    "billing period": "billing", "billing cycle": "billing", "current billing period": "billing"]
        return keys[value.lowercased()].map { L("subscription.period." + $0) } ?? value
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar = Localization.reportingCalendar
        formatter.allowedUnits = seconds >= 86400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(60, seconds)) ?? "—"
    }

    static func date(_ date: Date, time: Bool = true) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: time ? .shortened : .omitted,
                                        locale: Localization.locale, timeZone: .autoupdatingCurrent))
    }

    static func reset(_ date: Date?) -> String {
        guard let date else { return L("subscription.unknownReset") }
        return LF("subscription.resets", Self.date(date))
    }

    static func nextChange(_ window: SubscriptionWindow) -> String {
        if !window.isRolling { return reset(window.resetsAt) }
        guard let date = window.resetsAt else { return L("subscription.rolling") }
        return LF("subscription.recovers", Self.date(date))
    }

    static func countdown(_ window: SubscriptionWindow, now: Date) -> String? {
        guard let date = window.resetsAt, date > now else { return nil }
        return LF(window.isRolling ? "subscription.recoversIn" : "subscription.resetIn",
                  duration(date.timeIntervalSince(now)))
    }

    /// Both dates use the same digit slots, including across New Year. Show the
    /// last included date in the table and the exact exclusive end on hover.
    static func period(_ row: SubscriptionPeriods.Period, narrow: Bool = false) -> String {
        let calendar = Localization.reportingCalendar
        func day(_ date: Date) -> String {
            let parts = calendar.dateComponents([.day, .month], from: date)
            let pattern = !narrow && Localization.identifier == "zh-Hans" ? "%02d月%02d日" : "%02d/%02d"
            return String(format: pattern, parts.month ?? 0, parts.day ?? 0)
        }
        let last = max(row.start, row.end.addingTimeInterval(-0.001))
        let start = day(row.start)
        let range: String
        if calendar.isDate(row.start, inSameDayAs: last) {
            // A second card can create several rows with the same calendar date.
            let parts = calendar.dateComponents([.hour, .minute], from: row.start)
            range = start + String(format: " %02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        } else {
            range = start + " – " + day(last)
        }
        return range + (row.startAfter != nil || row.endAfter != nil ? " ≈" : "")
    }

    static func rangeHelp(_ row: SubscriptionPeriods.Period) -> String {
        var lines = [date(row.start) + " – " + date(row.end)]
        for (from, to) in [(row.startAfter, row.start), (row.endAfter, row.end)] {
            if let from { lines.append(LF("subscription.inferredReset", date(from), date(to))) }
        }
        return lines.joined(separator: "\n")
    }

    static func amount(_ row: SubscriptionUsageReport.Total?) -> String {
        guard let row, row.recordCount > 0, let cost = row.knownEstimatedCostUsd else { return "—" }
        return (row.unpricedTokens > 0 ? "≥ " : "") + usd(cost)
    }

    static func shortDate(_ date: Date, clockOnly: Bool = false) -> String {
        let style = Date.FormatStyle(locale: Localization.locale, timeZone: .autoupdatingCurrent)
            .hour().minute()
        return date.formatted(clockOnly ? style : style.month(.abbreviated).day())
    }

    static func budget(_ window: SubscriptionWindow, pace: SubscriptionPace, now: Date) -> (title: String, value: String)? {
        guard let reset = window.resetsAt, let remaining = window.remaining, !pace.exhausted else { return nil }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 3600 else { return nil }
        let hourly = seconds <= 86_400
        let points = hourly ? remaining * 3600 / seconds : pace.nextDayPercent
        let limit = points < 0.1 ? "<0.1%" : "≤ " + percent((points * 10).rounded(.down) / 10)
        return (L(hourly ? "subscription.hourBudget" : "subscription.budget"), limit)
    }
}

extension SubscriptionReading {
    // Spending and request counts are valid detail rows, never balances.
    var availableBalance: SubscriptionMetric? {
        metrics.first { ["subscription.metric.balance", "subscription.metric.keyRemaining", "subscription.metric.credits"].contains($0.label) }
    }
}

struct SubscriptionMenuItem: Equatable {
    let provider: String
    let lane: String?
    let name: String
    let value: String
    let note: String
    let remaining: Double?
    let warning: Bool
    var compactValue: String? = nil
    var hint: String { [name, value, note].joined(separator: " · ") }

    @MainActor static func make(store: SubscriptionStore, now: Date, provider: String? = nil) -> Self? {
        var winner: (score: Int, id: String, reading: SubscriptionReading, window: SubscriptionWindow?)?
        for id in provider.map({ [$0] }) ?? store.selected {
            guard let reading = store.history[id]?.latest, reading.isFresh(at: now), !store.failed.contains(id) else { continue }
            let main = reading.featured
            var window = main
            // With no warning, prefer the first usable service in the user's order.
            var score = 0
            if let urgent = reading.rankedRisks(at: now).first {
                window = urgent
                score = (urgent.isWeekly ? 10 : 6) + (urgent.remaining == 0 ? 1 : 0)
            }
            guard (window?.resetsAt ?? .distantFuture) > now else { continue }
            guard window?.remaining != nil || reading.availableBalance != nil else { continue }
            if score > (winner?.score ?? -1)
                || (score > 0 && score == winner?.score && (window?.remaining ?? 101) < (winner?.window?.remaining ?? 101)) {
                winner = (score, id, reading, window)
            }
        }
        guard let (_, id, reading, window) = winner else { return nil }
        let title = store.name(id)
        guard let window, let remaining = window.remaining else {
            guard let amount = reading.availableBalance else { return nil }
            return Self(provider: id, lane: nil, name: title, value: amount.value,
                        note: SubscriptionText.metric(amount),
                        remaining: nil, warning: false, compactValue: SubscriptionText.compactBalance(amount.value))
        }
        let pace = SubscriptionPace(window, reading: reading, now: now)
        let note: String
        if let lead = pace?.earlyBy { note = LF("subscription.early", SubscriptionText.duration(lead)) }
        else if let text = SubscriptionText.countdown(window, now: now) { note = text }
        else { note = L(window.isRolling ? "subscription.rolling" : "subscription.unknownReset") }
        let quota = (reading.isEstimated ? "≈ " : "") + SubscriptionText.percent(remaining)
        return Self(provider: id, lane: window.id, name: title, value: LF("subscription.sidebarLeft", SubscriptionText.shortTitle(window), quota),
                    note: note, remaining: remaining,
                    warning: pace?.earlyBy != nil || (!reading.isEstimated && remaining == 0),
                    compactValue: quota)
    }
}

/// A tool cell and an account can be paired only where the mapping is
/// unambiguous. The account may include other machines. Never apportion a
/// shared pool across multiple tools or use its weekly total as today's delta.
struct MenuToolQuota: Equatable {
    let name: String
    let cadence: String
    let consumption: SubscriptionConsumption
    let query: SubscriptionUsageQuery

    var percentage: String {
        let value = SubscriptionText.percent(consumption.points)
        return consumption.previousDaySample == nil ? value : "≈" + value
    }

    var badge: String? {
        // A first-day fragment or a gap across a reset must not label today's full token total.
        guard consumption.period == .day else { return nil }
        let magnitude = SubscriptionText.percent(consumption.points)
        let bounded = magnitude.hasPrefix("<") || magnitude.hasPrefix(">")
        let change = bounded || consumption.points == 0 ? magnitude : "−" + magnitude
        return consumption.previousDaySample == nil ? change : "≈" + change
    }

    var detail: String {
        let spans = consumption.ranges.map { row in
            let start = Date(timeIntervalSince1970: Double(row.fromMs) / 1000)
            let end = Date(timeIntervalSince1970: Double(row.toMs) / 1000)
            return SubscriptionText.shortDate(start, clockOnly: consumption.isToday)
                + " – " + SubscriptionText.shortDate(end, clockOnly: consumption.isToday)
        }.joined(separator: ", ")
        var lines = [[name + " · " + cadence, LF("subscription.observedUse", percentage), spans].joined(separator: " · ")]
        if let sample = consumption.previousDaySample {
            lines.append(LF("subscription.menu.previousSample", SubscriptionText.shortDate(sample, clockOnly: true)))
        }
        if consumption.period == .partialDay { lines.append(L("subscription.menu.partial")) }
        return lines.joined(separator: "\n")
    }

    @MainActor static func forTools(_ store: SubscriptionStore, now: Date) -> [String: Self] {
        guard store.menuMode != .hidden else { return [:] }
        var unique: [String: String] = [:]
        var ambiguous = Set<String>()
        for id in store.selected {
            guard let scope = store.scope(id) else { continue }
            for client in scope.clients {
                if scope.clients.count > 1 || unique[client] != nil { ambiguous.insert(client) }
                else { unique[client] = id }
            }
        }
        var result: [String: Self] = [:]
        for (tool, id) in unique where !ambiguous.contains(tool) && !store.failed.contains(id) {
            guard let history = store.history[id], let scope = store.scope(id) else { continue }
            let reading = history.latest
            guard let lane = reading.comparisonAllowance,
                  store.menuMode == .always || reading.rankedRisks(at: now).contains(lane),
                  let movement = history.consumption(for: lane, now: now) else { continue }
            let query = SubscriptionUsageQuery(clients: scope.clients, providers: scope.providers, windows: movement.ranges)
            result[tool] = Self(name: store.name(id), cadence: SubscriptionText.shortTitle(lane),
                                consumption: movement, query: query)
        }
        return result
    }

    struct Comparison: Equatable {
        let period: String
        let title: String
        let tokens: String
        let amount: String?
        let help: String
    }

    /// Both sides of an expanded tool refer to the very same observations.
    /// Never present a per-point average beside an actual change as a second reading.
    private var period: String {
        guard consumption.isToday, let range = consumption.ranges.first else { return L("subscription.menu.cycle") }
        guard consumption.ranges.count == 1 else { return LF("subscription.menu.intervals", consumption.ranges.count) }
        func clock(_ ms: Int64) -> String {
            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        let from = clock(range.fromMs)
        let to = clock(range.toMs)
        return from == to ? from : from + "–" + to
    }

    func comparison(_ report: SubscriptionUsageReport?) -> Comparison? {
        guard let report, report.matches(query), consumption.points.isFinite, consumption.points >= 0 else { return nil }
        let total = report.windows.reduce(0.0) { $0 + Double($1.tokens) }
        guard total > 0, let tokens = Int64(exactly: total) else { return nil }
        let amounts = report.windows.compactMap(\.knownEstimatedCostUsd)
        let cost = amounts.reduce(0, +)
        let partial = report.windows.contains { $0.unpricedTokens > 0 || ($0.tokens > 0 && $0.knownEstimatedCostUsd == nil) }
        func estimate(_ value: Double) -> String? {
            guard !amounts.isEmpty, value.isFinite, value >= 0, !partial || value > 0 else { return nil }
            return (partial ? "≥ " : "≈ ") + usd(value)
        }
        let amount = estimate(cost)
        let local = LF("subscription.localMatched", tokens.formatted(.number.locale(Localization.locale)))
        var help = [local, amount.map { L("subscription.cost") + " " + $0 }].compactMap { $0 }.joined(separator: " · ")
        if consumption.points > 0, let perPoint = Int64(exactly: (total / consumption.points).rounded()), perPoint > 0 {
            let unit = LF("subscription.perPoint", "1%") + " ≈ " + perPoint.formatted(.number.locale(Localization.locale)) + " Tokens"
            help += "\n" + [unit, estimate(cost / consumption.points)].compactMap { $0 }.joined(separator: " ")
        }
        return Comparison(period: period,
                          title: LF("subscription.menu.consumed", cadence, percentage),
                          tokens: compactTokens(tokens) + " Tokens", amount: amount, help: help)
    }
}

/// The arc always measures the remaining allowance. On larger dials the notch
/// marks what would remain at a uniform rate. A balance never gets a false arc.
final class QuotaDial: TopView {
    let remaining: Double
    let reference: Double?
    let tint: NSColor
    let track: NSColor
    let thickness: CGFloat

    init(remaining: Double, reference: Double? = nil, tint: NSColor, track: NSColor, thickness: CGFloat) {
        self.remaining = min(100, max(0, remaining))
        self.reference = reference
        self.tint = tint
        self.track = track
        self.thickness = thickness
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = reference == nil ? 0 : 4
        let radius = (min(bounds.width, bounds.height) - thickness) / 2 - inset
        guard radius > 0 else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                 width: radius * 2, height: radius * 2))
        circle.lineWidth = thickness
        track.setStroke()
        circle.stroke()
        if remaining > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + remaining * 3.6)
            arc.lineWidth = thickness
            arc.lineCapStyle = .round
            tint.setStroke()
            arc.stroke()
        }
        if let reference {
            // A fine dashed span marks only the gap to steady use. It must not
            // look like more available quota or like a second solid reading.
            if reference - remaining >= 5, remaining > 0 {
                let gap = NSBezierPath()
                gap.appendArc(withCenter: center, radius: radius, startAngle: -90 + remaining * 3.6 + 4,
                              endAngle: -90 + reference * 3.6)
                gap.lineWidth = min(2, thickness * 0.32)
                gap.lineCapStyle = .round
                gap.setLineDash([1, 4], count: 2, phase: 0)
                tint.withAlphaComponent(0.75).setStroke()
                gap.stroke()
            }
            let theta = (min(100, max(0, reference)) / 50 - 0.5) * .pi
            func point(_ r: CGFloat) -> NSPoint {
                NSPoint(x: center.x + r * cos(theta), y: center.y + r * sin(theta))
            }
            let pin = NSBezierPath()
            let overhang: CGFloat = 2
            pin.move(to: point(radius - thickness / 2 - overhang))
            pin.line(to: point(radius + thickness / 2 + overhang))
            pin.lineCapStyle = .round
            pin.lineWidth = 4
            WorkspaceStyle.surface.setStroke()
            pin.stroke()
            pin.lineWidth = 2
            WorkspaceStyle.text.setStroke()
            pin.stroke()
        }
    }
}
