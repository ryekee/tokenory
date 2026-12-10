// [INPUT]: Range-scoped usage insights, measured request coverage and work time when this Mac is included.
// [OUTPUT]: Equal-sized insight slots with activity squares, daily bars and accessible hover readings.
// [POS]: Overview panel; all readings use the selected reporting range.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

private enum UsageInsightKind: String, CaseIterable {
    case streak = "insight.streak"
    case monthlyPace = "insight.monthly_pace"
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
    static func height(wide: Bool, usage: Bool, work: Bool) -> CGFloat {
        let count = (usage ? UsageInsightKind.allCases.count : 0) + (work ? 1 : 0)
        let columns = wide ? 3 : 2
        let rows = (count + columns - 1) / columns
        return 36 + CGFloat(rows * 212) - 12
    }

    init(wide: Bool, insights: OverviewQueryState<DesktopUsageInsights>?, work: OverviewQueryState<AgentWorkReport>?,
         deviceName: String?, width: CGFloat? = nil) {
        let columns = wide ? 3 : 2
        let height = Self.height(wide: wide, usage: insights != nil, work: work != nil)
        let width = width ?? (wide ? 800 : 556)
        let step = (width + 12) / CGFloat(columns)
        let cell = step - 12
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        title("overview.insights", glyph: .insights)
        var index = 0
        func insert(_ view: OVInsightTile) {
            place(view, CGFloat(index % columns) * step, 36 + CGFloat(index / columns) * 212, cell, 200)
            index += 1
        }
        if let insights {
            for kind in UsageInsightKind.allCases {
                if case .loaded(let data) = insights { insert(UsageInsightCard(kind: kind, insights: data, width: cell)) }
                else { insert(.status(kind.rawValue, glyph: kind.glyph, width: cell, state: insights, show: kind == .streak)) }
            }
        }
        if let work {
            if case .loaded(let data) = work { insert(AgentWorkTimeView(report: data, deviceName: deviceName, width: cell)) }
            else { insert(.status("work.title", glyph: .agentWork, width: cell, state: work, show: true)) }
        }
    }
    required init?(coder: NSCoder) { nil }
}

class OVInsightTile: OVInsightSurface {
    init(titleKey: String, glyph: DesktopGlyph, width: CGFloat, help: String? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        surface = WorkspaceStyle.surface
        canDrawSubviewsIntoLayer = true
        bordered = true
        setAccessibilityIdentifier(titleKey)
        let name = L(titleKey)
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        setAccessibilityLabel(name)
        if let help {
            setAccessibilityHelp(help)
            explanation = InsightReading(title: name, value: help)
        }
        place(DesktopSymbol(glyph, size: glyph == .agentWork ? 14 : 16), 18, 18, 16, 16)
        label(name, 40, 18, width - 58, size: 11, weight: .medium)
    }
    required init?(coder: NSCoder) { nil }

    @discardableResult func valueLabel(_ text: String) -> NSTextField {
        let natural = (text as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: 15)]).width
        let size = max(10.5, min(15, 15 * (bounds.width - 36) / max(1, natural)))
        return label(text, 18, 40, bounds.width - 36, 22, color: WorkspaceStyle.text, font: DisplayNumberFont.native(size: size))
    }

    static func status<V>(_ key: String, glyph: DesktopGlyph, width: CGFloat, state: OverviewQueryState<V>, show: Bool) -> OVInsightTile {
        let tile = OVInsightTile(titleKey: key, glyph: glyph, width: width)
        guard show else { tile.valueLabel("—"); return tile }
        if case .failed(let message, let retry) = state {
            tile.surface = WorkspaceStyle.warningSurface
            let detail = NSTextField(wrappingLabelWithString: message)
            detail.maximumNumberOfLines = 4
            detail.isSelectable = true
            detail.toolTip = message
            tile.place(detail, 18, 46, width - 36, 78)
            let button = OVButton(L("action.retry"), action: retry)
            button.isBordered = true
            button.bezelStyle = .rounded
            tile.place(button, 18, 138, button.intrinsicContentSize.width + 8, 24)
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
        var help = L(kind.rawValue + "_help")
        if kind == .cache && i.cacheReadSavingsPartial { help += " " + L("insight.savings_partial_help") }
        super.init(titleKey: kind.rawValue, glyph: kind.glyph, width: width, help: help)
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
            if i.streakCurrent > 0 { caption(L("insight.streak_active")) }
            caption(LF(i.streakLongest == 1 ? "insight.longest_history_one" : "insight.longest_history", i.streakLongest), i.streakCurrent > 0 ? 88 : 68)
            if !i.streakDays.isEmpty { chartTitle = L("insight.recent_streak_days") }
            let step = min(22, (w + 4) / CGFloat(max(1, i.streakDays.count)))
            for (index, day) in i.streakDays.enumerated() {
                let color = day.tokens == 0 ? WorkspaceStyle.subtext.withAlphaComponent(0.14) :
                    WorkspaceStyle.localUsage.withAlphaComponent(i.streakDays.count - index <= i.streakCurrent ? 1 : 0.4)
                let value = day.tokens > 0 ? compactTokens(day.tokens) + " Tokens" : L("insight.no_usage_day")
                addMark(.init(x: 18 + CGFloat(index) * step, y: 166, width: step - 4, height: 16), color: color, radius: 3,
                        reading: .init(title: Localization.day(day.key), value: value, markID: day.key))
            }
        case .monthlyPace:
            valueLabel(i.monthlyPace.map { usd($0) } ?? "—")
            if let days = i.periodDays { caption(days == 1 ? L("insight.pace_basis_one") : LF("insight.pace_basis", days)) }
            if let change = i.costChange { caption(LF("insight.previous_change", (change >= 0 ? "↑ " : "↓ ") + percent(abs(change))), 88) }
            if i.recentPeriodDays.contains(where: { $0.cost != nil }) { dailyBars(i.recentPeriodDays, cost: true) }
        case .activeDay:
            valueLabel(i.activeDayTokens.map { compactTokens(Int64($0.rounded())) + " Tokens" } ?? "—")
            if let cost = i.activeDayCost { caption(LF("insight.active_day_cost", usd(cost))) }
            if i.dayCount > 0 { caption(LF(i.dayCount == 1 ? "insight.active_days_basis_one" : "insight.active_days_basis", i.activeDays, i.dayCount), i.activeDayCost == nil ? 68 : 88) }
            dailyBars(i.recentPeriodDays, cost: false)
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
            if let first = days.first, let last = days.last {
                chartTitle = L("insight.daily_request_average")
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
                    let text = Int64(day.averageTokens.rounded()).formatted(.number.locale(Localization.locale)) + " Tokens"
                    addMark(.init(x: x + step * 0.12, y: 182 - h, width: step * 0.76, height: h),
                            color: WorkspaceStyle.localUsage.withAlphaComponent(0.75),
                            reading: .init(title: Localization.day(day.key), value: text, markID: day.key),
                            hit: .init(x: x, y: 134, width: step, height: 48))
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

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)).locale(Localization.locale))
    }
    private func dailyBars(_ data: [InsightDay], cost: Bool) {
        guard !data.isEmpty else { return }
        chartTitle = L(cost ? "insight.daily_cost" : "usage.tokens")
        let width = bounds.width - 36
        let values = data.map { cost ? $0.cost : Double($0.tokens) }
        let maximum = max(1e-8, values.compactMap { $0 }.max() ?? 0, cost ? 0 : insights.activeDayTokens ?? 0)
        let step = width / CGFloat(data.count == 1 ? 8 : max(1, data.count))
        let color = cost ? WorkspaceStyle.costColor : WorkspaceStyle.localUsage
        for (index, day) in data.enumerated() {
            let h = 48 * (values[index] ?? 0) / maximum
            let x = 18 + (data.count == 1 ? width / 2 - step / 2 : step * CGFloat(index))
            let reading = cost ? (day.cost.map { usd($0) } ?? L("insight.unavailable_day_cost")) : compactTokens(day.tokens) + " Tokens"
            addMark(.init(x: x + step * 0.14, y: 182 - h, width: step * 0.72, height: h), color: color.withAlphaComponent(0.8),
                    reading: .init(title: Localization.day(day.key), value: reading, markID: day.key),
                    hit: .init(x: x, y: 134, width: step, height: 48))
        }
        if !cost, let average = insights.activeDayTokens, average > 0 {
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
