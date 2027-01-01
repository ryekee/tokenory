// [INPUT]: Selected usage, trailing week, measured request sizes and work time when this Mac is included.
// [OUTPUT]: A balanced grid with fixed row heights, bottom-aligned workspace retry controls and accessible comparisons and forecasts.
// [POS]: Overview panel. The selected end date anchors the seven-day rhythm.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

private enum UsageInsightKind: String, CaseIterable {
    case streak = "insight.streak"
    case monthlyPace = "insight.monthly_pace"
    case nextMonth = "insight.next_month"
    case activeDay = "insight.active_day"
    case cache = "insight.cached_input"
    case reasoning = "insight.reasoning_share"
    case peakWindow = "insight.peak_window"
    case modelFocus = "insight.model_focus"
    case perRequest = "insight.per_request"
    case rhythm = "insight.week_rhythm"

    var glyph: DesktopGlyph {
        switch self {
        case .streak: .streak
        case .monthlyPace: .monthlyPace
        case .nextMonth: .nextMonth
        case .activeDay: .activeDay
        case .cache: .cache
        case .reasoning: .reasoning
        case .peakWindow: .peakWindow
        case .modelFocus: .modelFocus
        case .perRequest: .tokenPerRequest
        case .rhythm: .weekRhythm
        }
    }
}

final class DesktopInsightsView: OVSection {
    private static let tileHeight: CGFloat = 200
    private static let top = 22 + OverviewSpacing.titleToCard
    private static let gap = OverviewSpacing.insightGridGap

    /// Keep the leading rows in place. When ten tiles would leave one orphan
    /// under three columns, distribute the last four evenly over two rows.
    private static func rowCounts(wide: Bool, usage: Bool, work: Bool) -> [Int] {
        let count = (usage ? UsageInsightKind.allCases.count : 0) + (work ? 1 : 0)
        let columns = wide ? 3 : 2
        var rows = Array(repeating: columns, count: count / columns)
        let tail = count % columns
        if wide && tail == 1 && !rows.isEmpty {
            rows[rows.count - 1] = 2
            rows.append(2)
        } else if tail > 0 {
            rows.append(tail)
        }
        return rows
    }

    static func height(wide: Bool, usage: Bool, work: Bool) -> CGFloat {
        let rows = rowCounts(wide: wide, usage: usage, work: work).count
        return top + CGFloat(rows) * (tileHeight + gap) - gap
    }

    init(wide: Bool, insights: OverviewQueryState<DesktopUsageInsights>?, work: OverviewQueryState<AgentWorkReport>?,
         deviceName: String?, width: CGFloat? = nil) {
        let counts = Self.rowCounts(wide: wide, usage: insights != nil, work: work != nil)
        let width = width ?? (wide ? 800 : 556)
        let height = Self.top + CGFloat(counts.count) * (Self.tileHeight + Self.gap) - Self.gap
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        title("overview.insights", glyph: .insights)
        var index = 0
        let kinds = UsageInsightKind.allCases
        for (row, columns) in counts.enumerated() {
            let step = (width + Self.gap) / CGFloat(columns)
            let y = Self.top + CGFloat(row) * (Self.tileHeight + Self.gap)
            for column in 0..<columns {
                let x = (CGFloat(column) * step).rounded()
                let cell = (CGFloat(column + 1) * step).rounded() - Self.gap - x
                let tile: OVInsightTile
                if let insights, index < kinds.count {
                    let kind = kinds[index]
                    if case .loaded(let data) = insights {
                        tile = UsageInsightCard(kind: kind, insights: data, width: cell)
                    } else {
                        tile = .status(kind.rawValue, glyph: kind.glyph, width: cell, state: insights, show: kind == .streak)
                    }
                } else if let work {
                    if case .loaded(let data) = work {
                        tile = AgentWorkTimeView(report: data, deviceName: deviceName, width: cell)
                    } else {
                        tile = .status("work.title", glyph: .agentWork, width: cell, state: work, show: true)
                    }
                } else { continue }
                place(tile, x, y, cell, Self.tileHeight)
                index += 1
            }
        }
    }
    required init?(coder: NSCoder) { nil }
}

class OVInsightTile: OVInsightSurface {
    private let heading: NSAttributedString
    private let icon: NSImage

    init(titleKey: String, glyph: DesktopGlyph, width: CGFloat, help: String? = nil, title: String? = nil) {
        let name = title ?? L(titleKey)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        heading = NSAttributedString(string: name, attributes: [
            .font: WorkspaceType.compactLabel, .foregroundColor: WorkspaceStyle.subtext,
            .paragraphStyle: paragraph
        ])
        icon = NativeImage.asset(glyph.assetName, size: glyph == .agentWork ? 14 : 16, template: false)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        surface = WorkspaceStyle.surface
        canDrawSubviewsIntoLayer = true
        bordered = true
        setAccessibilityIdentifier(titleKey)
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        setAccessibilityLabel(name)
        if let help {
            setAccessibilityHelp(help)
            explanation = InsightReading(title: name, value: help)
        }
    }
    required init?(coder: NSCoder) { nil }

    // The card already announces its heading. Draw it in the card's layer so a
    // range change doesn't construct a second label and image view per tile.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard dirtyRect.intersects(CGRect(x: 18, y: 18, width: bounds.width - 36, height: 17)) else { return }
        let frame = CGRect(x: 26 - icon.size.width / 2, y: 26 - icon.size.height / 2,
                           width: icon.size.width, height: icon.size.height)
        icon.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        heading.draw(in: CGRect(x: 40, y: 18, width: max(0, bounds.width - 58), height: 17))
    }

    @discardableResult func valueLabel(_ text: String) -> NSTextField {
        let natural = OVText.width(text, font: DisplayNumberFont.native(size: 17))
        let size = max(10.5, min(17, 17 * (bounds.width - 36) / natural))
        return label(text, 18, 40, bounds.width - 36, 24, color: WorkspaceStyle.text, font: DisplayNumberFont.native(size: size))
    }

    static func status<V>(_ key: String, glyph: DesktopGlyph, width: CGFloat, state: OverviewQueryState<V>, show: Bool) -> OVInsightTile {
        let tile = OVInsightTile(titleKey: key, glyph: glyph, width: width)
        guard show else { tile.valueLabel("—"); return tile }
        if case .failed(let message, let retry) = state {
            tile.valueLabel("—")
            let detail = UI.label(message, 12, .regular, WorkspaceStyle.subtext, wrap: true)
            detail.font = WorkspaceType.caption
            detail.isSelectable = true
            detail.toolTip = message
            let inset = WorkspaceLayout.card
            let available = max(1, width - 2 * inset)
            let height = ceil(detail.sizeThatFits(.init(width: available, height: 1000)).height)
            let button = ActionButton.command(L("action.retry"), action: retry)
            let size = button.intrinsicContentSize
            let y = tile.bounds.height - inset - size.height
            let start: CGFloat = 68
            tile.place(detail, inset - WorkspaceLayout.fieldInset, start, available + 2 * WorkspaceLayout.fieldInset,
                       min(y - WorkspaceLayout.related - start, height))
            tile.place(button, width - inset - size.width, y, size.width, size.height)
            tile.setAccessibilityHelp(message)
        } else {
            let spinner = NSProgressIndicator()
            spinner.controlSize = .small
            spinner.style = .spinning
            spinner.setAccessibilityLabel(L("usage.loading_stats"))
            tile.place(spinner, 18, 46, 16, 16)
            spinner.startAnimation(nil)
        }
        return tile
    }
}

private final class UsageInsightCard: OVInsightTile {
    private let insights: DesktopUsageInsights
    init(kind: UsageInsightKind, insights i: DesktopUsageInsights, width: CGFloat) {
        insights = i
        func percent(_ value: Double) -> String {
            value.formatted(.percent.precision(.fractionLength(0...1)).locale(Localization.locale))
        }
        func costChange(_ change: Double) -> String {
            let value = percent(abs(change))
            guard abs(change) >= 0.0005 else { return value }
            return (change > 0 ? "↑ " : "↓ ") + value
        }
        var help = L(kind.rawValue + "_help")
        var title: String?
        var forecastComparison: String?
        if kind == .nextMonth, let forecast = i.nextMonthForecast {
            let style = Date.FormatStyle(locale: Localization.locale, timeZone: i.reportingTimeZone)
                .year().month(.abbreviated)
            title = L(kind.rawValue) + " · " + forecast.month.formatted(style)
            let through = forecast.cutoff.formatted(style.day())
            if forecast.historyDays == 7 {
                help = LF("insight.forecast_week_help", through)
            } else {
                let key = forecast.requests == nil ? "insight.forecast_daily_help" : "insight.forecast_request_help"
                help = LF(key, through, forecast.historyDays)
            }
            if let comparison = forecast.comparison {
                let month = comparison.month.formatted(style)
                let baseline = LF("insight.forecast_month_cost", month, usd(comparison.cost))
                if let change = comparison.change {
                    forecastComparison = LF("insight.forecast_month_change", costChange(change), month)
                    help += "\n" + baseline
                } else {
                    forecastComparison = baseline
                }
            }
        }
        if kind == .cache && i.cacheReadSavingsPartial { help += " " + L("insight.savings_partial_help") }
        super.init(titleKey: kind.rawValue, glyph: kind.glyph, width: width, help: help, title: title)
        let w = width - 36
        func caption(_ text: String, _ y: CGFloat = 68, size: CGFloat = 11) {
            let label = label(text, 18, y, w, size: size)
            if label.intrinsicContentSize.width > w + 4 {
                label.toolTip = text
                label.font = .systemFont(ofSize: max(9, size * w / label.intrinsicContentSize.width))
            }
        }
        switch kind {
        case .streak:
            valueLabel(LF(i.streakCurrent == 1 ? "insight.days_one" : "insight.days", i.streakCurrent))
            caption(LF(i.streakLongest == 1 ? "insight.longest_history_one" : "insight.longest_history", i.streakLongest))
            if !i.streakDays.isEmpty { chartTitle = L("insight.recent_streak_days") }
            let step = min(22, (w + 4) / CGFloat(max(1, i.streakDays.count)))
            for (index, day) in i.streakDays.enumerated() {
                let color = day.tokens == 0 ? WorkspaceStyle.subtext.withAlphaComponent(0.14) :
                    WorkspaceStyle.localUsage.withAlphaComponent(i.streakDays.count - index <= i.streakCurrent ? 1 : 0.4)
                addDayMark(.init(x: 18 + CGFloat(index) * step, y: 166, width: step - 4, height: 16),
                           day: day.key, color: color, radius: 3) {
                    day.tokens > 0 ? compactTokens(day.tokens) + " Tokens" : L("insight.no_usage_day")
                }
            }
        case .monthlyPace:
            valueLabel(i.monthlyPace.map { usd($0) } ?? "—")
            if let days = i.periodDays {
                switch days {
                case 1: caption(L("insight.pace_basis_one"))
                case DesktopUsageInsights.projectionDays: caption(L("insight.pace_basis_month"))
                default: caption(LF("insight.pace_basis", days))
                }
            }
            if let change = i.costChange { caption(LF("insight.previous_change", costChange(change)), 88) }
            monthlyBars(i.monthlyCostDays)
        case .nextMonth:
            guard let forecast = i.nextMonthForecast else {
                valueLabel("—")
                caption(L("insight.forecast_insufficient"))
                break
            }
            valueLabel(forecast.cost.map { usd($0) } ?? "—")
            caption(compactTokens(forecast.tokens) + " Tokens")
            if let forecastComparison { caption(forecastComparison, 88) }
            else if forecast.cost == nil { caption(L("insight.forecast_unpriced"), 88) }
            forecastArea(forecast.days)
        case .activeDay:
            valueLabel(i.activeDayTokens.map { compactTokens(Int64($0.rounded())) + " Tokens" } ?? "—")
            if let cost = i.activeDayCost { caption(LF("insight.active_day_cost", usd(cost))) }
            if i.dayCount > 0 { caption(LF(i.dayCount == 1 ? "insight.active_days_basis_one" : "insight.active_days_basis", i.activeDays, i.dayCount), i.activeDayCost == nil ? 68 : 88) }
            dailyBars(i.recentPeriodDays)
        case .cache:
            let share = i.cachedInputShare
            valueLabel(share.map(percent) ?? "—")
            shares([(share ?? 0, WorkspaceStyle.cacheRead, share.map { .init(title: L("token.cache_read"), value: percent($0)) }, nil),
                    (1 - (share ?? 0), WorkspaceStyle.localUsage.withAlphaComponent(0.14), share.map { .init(title: L("insight.other_input"), value: percent(1 - $0)) }, nil)], y: 146)
            if let savings = i.cacheReadSavingsUSD {
                let amount = abs(savings) > 0 && abs(savings) < 0.01 ? "< $0.01" : usd(abs(savings))
                caption(LF(savings < 0 ? "insight.extra_cost" : "insight.savings", amount), 166)
            } else { caption(L("insight.savings_unavailable"), 166) }
        case .reasoning:
            let share = i.reasoningShare
            valueLabel(share.map(percent) ?? "—")
            let first = InsightReading(title: L("token.reasoning"), value: i.reasoningTokens.formatted(.number.locale(Localization.locale)) + " Tokens")
            let second = InsightReading(title: L("token.output"), value: i.visibleOutputTokens.formatted(.number.locale(Localization.locale)) + " Tokens")
            shares([(share ?? 0, WorkspaceStyle.reasoningTokens, first, nil),
                    (1 - (share ?? 0), share == nil ? WorkspaceStyle.localUsage.withAlphaComponent(0.14) : WorkspaceStyle.outputTokens, share == nil ? nil : second, nil)], y: 146)
            label(LF("insight.reasoning_amount", compactTokens(i.reasoningTokens)), 18, 166, w / 2)
            label(LF("insight.output_amount", compactTokens(i.visibleOutputTokens)), 18 + w / 2, 166, w / 2, align: .right)
        case .peakWindow:
            valueLabel(i.peakWindowStart.map { String(format: "%02d:00–%02d:00", $0, ($0 + 3) % 24) } ?? "—")
            if let share = i.peakWindowShare { caption(LF("insight.peak_share", percent(share))) }
            if let timed = i.timedTokenShare, timed < 0.999 { caption(timed > 0 ? LF("insight.timed_share", percent(timed)) : L("insight.daily_only"), 88) }
            if let start = i.peakWindowStart {
                let chart = InsightHourlyChart(values: i.hourlyTokens, peakStart: start)
                place(chart, 18, 126, w, 56)
                ignore = chart.frame
            }
        case .modelFocus:
            valueLabel(i.topModelShare.map(percent) ?? "—")
            if !i.topModels.isEmpty {
                caption(LF(i.activeModelCount == 1 ? "insight.model_count_one" : "insight.model_count", i.activeModelCount))
                let colors = [NSColor.systemPink, WorkspaceStyle.localUsage, WorkspaceStyle.outputTokens]
                var segments: [(Double, NSColor, InsightReading?, String?)] = []
                let offset = 182 - CGFloat(i.topModels.count) * 21
                for (j, model) in i.topModels.enumerated() {
                    let reading = InsightReading(title: model.model, value: percent(model.share))
                    let color = colors[j % colors.count]
                    legendRow(reading, value: reading.value, color: color, y: offset + CGFloat(j) * 21, size: 10)
                    segments.append((model.share, color, reading, nil))
                }
                let other = max(0, 1 - i.topModels.reduce(0) { $0 + $1.share })
                segments.append((other, WorkspaceStyle.localUsage.withAlphaComponent(0.14), .init(title: L("insight.other_models"), value: percent(other)), nil))
                shares(segments, y: offset - 17)
            }
        case .perRequest:
            valueLabel(i.tokensPerRequest.map { compactTokens(Int64($0.rounded())) + " Tokens" } ?? "—")
            if let count = i.requestCount, count > 0 {
                var line = LF(i.requestCoveragePartial ? "insight.counted_requests" : "insight.request_count", count)
                if let cost = i.costPerRequest { line += " · " + LF("insight.cost_per_request", cost > 0 && cost < 0.01 ? "< $0.01" : usd(cost)) }
                caption(line)
            } else { caption(L("insight.request_count_unavailable")) }
            let days = i.dailyTokensPerRequest
            if !i.hourlyTokensPerRequest.isEmpty {
                hourlyRequestBars(i.hourlyTokensPerRequest)
            } else if let first = days.first, let last = days.last {
                chartTitle = L("insight.daily_request_average")
                if i.dayCount == 1 { caption(L("insight.daily_only"), 88) }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = i.reportingTimeZone
                let end = calendar.date(byAdding: .day, value: 1, to: last.date) ?? last.date
                let duration = max(1, end.timeIntervalSince(first.date))
                let maximum = max(1, days.map(\.averageTokens).max() ?? 1)
                for day in days {
                    let x = 18 + w * day.date.timeIntervalSince(first.date) / duration
                    let next = calendar.date(byAdding: .day, value: 1, to: day.date) ?? day.date
                    let step = w * next.timeIntervalSince(day.date) / duration
                    let h = 48 * day.averageTokens / maximum
                    let barWidth = days.count == 1 ? min(20, step * 0.76) : step * 0.76
                    addDayMark(.init(x: x + (step - barWidth) / 2, y: 182 - h, width: barWidth, height: h),
                               day: day.key, color: WorkspaceStyle.localUsage.withAlphaComponent(0.75),
                               hit: .init(x: x, y: 134, width: step, height: 48)) {
                        Int64(day.averageTokens.rounded()).formatted(.number.locale(Localization.locale)) + " Tokens"
                    }
                }
            }
        case .rhythm:
            valueLabel(i.weekdayToWeekendRatio.map { $0.formatted(.number.precision(.fractionLength(1)).locale(Localization.locale)) + "×" } ?? "—")
            let maximum = max(i.weekdayAverageTokens ?? 0, i.weekendAverageTokens ?? 0)
            for j in 0...1 {
                let name = L(j == 0 ? "insight.weekday" : "insight.weekend")
                let days = j == 0 ? i.weekdayAverageDays : i.weekendAverageDays
                let average = j == 0 ? i.weekdayAverageTokens : i.weekendAverageTokens
                let value = average.map { LF(days == 1 ? "insight.average_days_one" : "insight.average_days", compactTokens(Int64($0.rounded())), days) } ?? "—"
                let y = CGFloat(102 + j * 44)
                let first = OVText.width(name, 11)
                label(name, 18, y, first)
                label(value, 18 + first + 4, y, w - first - 4, align: .right)
                let fraction = maximum > 0 ? (average ?? 0) / maximum : 0
                addMark(.init(x: 18, y: y + 24, width: w, height: 6), color: WorkspaceStyle.localUsage.withAlphaComponent(0.14))
                addMark(.init(x: 18, y: y + 24, width: w * fraction, height: 6),
                        color: j == 0 ? WorkspaceStyle.localUsage : WorkspaceStyle.outputTokens,
                        reading: .init(title: name, value: value), hit: .init(x: 18, y: y, width: w, height: 34))
            }
        }
    }
    required init?(coder: NSCoder) { nil }

    private func forecastArea(_ days: [InsightDay]) {
        guard let maximum = days.map(\.tokens).max(), maximum > 0 else { return }
        chartTitle = L("insight.forecast_tokens")
        let step = (bounds.width - 36) / CGFloat(days.count)
        for (index, day) in days.enumerated() {
            let x = 18 + CGFloat(index) * step
            let height = 47.2 * CGFloat(day.tokens) / CGFloat(maximum)
            addDayMark(.init(x: x, y: 182 - height, width: step, height: height),
                       day: day.key, color: WorkspaceStyle.localUsage,
                       hit: .init(x: x, y: 134, width: step, height: 48), projected: true) {
                (day.cost.map { usd($0) + " · " } ?? "") + compactTokens(day.tokens) + " Tokens"
            }
        }
        connectForecastDays()
    }

    private func monthlyBars(_ days: [InsightCostDay]) {
        guard !days.isEmpty else { return }
        chartTitle = L("insight.daily_cost")
        let step = (bounds.width - 36) / CGFloat(DesktopUsageInsights.projectionDays)
        let maximum = max(1e-8, days.compactMap(\.cost).max() ?? 0)
        for (index, day) in days.enumerated() {
            let x = 18 + CGFloat(index) * step
            let height = day.cost.map { max(2, 48 * $0 / maximum) } ?? 0
            addDayMark(.init(x: x + step * 0.14, y: 182 - height, width: step * 0.72, height: height),
                       day: day.key, color: WorkspaceStyle.costColor.withAlphaComponent(day.projected ? 0.54 : 0.85),
                       radius: 1.5, hit: .init(x: x, y: 134, width: step, height: 48), projected: day.projected) {
                day.cost.map { usd($0) } ?? L("insight.unavailable_day_cost")
            }
        }
    }

    private func hourlyRequestBars(_ hours: [InsightRequestHour]) {
        chartTitle = L("insight.hourly_request_average")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = insights.reportingTimeZone
        let maximum = max(1, hours.compactMap(\.averageTokens).max() ?? 0)
        let step = (bounds.width - 36) / CGFloat(hours.count)
        for (index, point) in hours.enumerated() {
            let hour = calendar.component(.hour, from: point.start)
            let x = 18 + CGFloat(index) * step
            if hour.isMultiple(of: 6) || index == hours.count - 1 {
                let edge = bounds.width - 18
                let tick = String(format: "%02d", hour)
                let align: NSTextAlignment = index == 0 ? .left : (index == hours.count - 1 ? .right : .center)
                label(tick, min(edge - 24, max(18, x + step / 2 - 12)), 168, 24, 14, size: 10, align: align)
            }
            guard let average = point.averageTokens else { continue }
            let height = max(1, 48 * average / maximum)
            let title = String(format: "%02d:%02d", hour, calendar.component(.minute, from: point.start))
            let value = Int64(average.rounded()).formatted(.number.locale(Localization.locale)) + " Tokens"
            addMark(.init(x: x + step * 0.12, y: 165 - height, width: step * 0.76, height: height),
                    color: WorkspaceStyle.localUsage.withAlphaComponent(0.75),
                    reading: .init(title: title, value: value, markID: String(index)),
                    hit: .init(x: x, y: 117, width: step, height: 48))
        }
    }

    private func dailyBars(_ data: [InsightDay]) {
        guard !data.isEmpty else { return }
        chartTitle = L("usage.tokens")
        let width = bounds.width - 36
        let maximum = max(1, Double(data.map(\.tokens).max() ?? 0), insights.activeDayTokens ?? 0)
        let step = width / CGFloat(data.count == 1 ? 8 : max(1, data.count))
        for (index, day) in data.enumerated() {
            let h = 48 * Double(day.tokens) / maximum
            let x = 18 + (data.count == 1 ? width / 2 - step / 2 : step * CGFloat(index))
            addDayMark(.init(x: x + step * 0.14, y: 182 - h, width: step * 0.72, height: h),
                       day: day.key, color: WorkspaceStyle.localUsage.withAlphaComponent(0.8),
                       hit: .init(x: x, y: 134, width: step, height: 48)) {
                compactTokens(day.tokens) + " Tokens"
            }
        }
        if let average = insights.activeDayTokens, average > 0 {
            dashedAverage = CGRect(x: 18, y: 182 - 48 * average / maximum, width: width, height: 1)
            averageReading = compactTokens(Int64(average.rounded())) + " Tokens"
        }
    }
}

final class InsightHourlyChart: OVInsightSurface {
    private let values: [Int64]
    private let peakStart: Int?
    init(values: [Int64], peakStart: Int?) {
        self.values = values
        self.peakStart = peakStart
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        setAccessibilityLabel(L("insight.peak_window"))
    }
    required init?(coder: NSCoder) { nil }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resetMarks()
        let peak = Double(max(1, values.max() ?? 1))
        let step = newSize.width / 23.8
        for (hour, count) in values.enumerated() {
            let peakHour = peakStart.map { (hour - $0 + 24) % 24 < 3 } ?? false
            let color = WorkspaceStyle.localUsage.withAlphaComponent(peakHour ? 1 : 0.25)
            let h = (newSize.height - 18) * Double(count) / peak
            let x = CGFloat(hour) * step
            let r = InsightReading(title: String(format: "%02d:00–%02d:00", hour, (hour + 1) % 24),
                                   value: count.formatted(.number.locale(Localization.locale)) + " Tokens", markID: String(hour))
            addMark(.init(x: x, y: newSize.height - 18 - h, width: step * 0.8, height: h), color: color,
                    reading: r, hit: .init(x: x - step * 0.1, y: 0, width: step, height: max(1, newSize.height - 18)))
        }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for hour in [0, 6, 12, 18, 23] {
            let x = min(bounds.width - 20, max(0, (CGFloat(hour) + 0.4) * bounds.width / 23.8 - 10))
            OVText.draw(String(format: "%02d", hour), rect: CGRect(x: x, y: bounds.height - 14, width: 20, height: 14),
                        size: 10, color: .secondaryLabelColor, align: .center)
        }
    }
}
