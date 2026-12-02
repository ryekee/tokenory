// [INPUT]: Range-scoped usage insights, measured request coverage and work time when this Mac is included.
// [OUTPUT]: Equal-sized insight slots with activity squares, daily bars and accessible hover readings.
// [POS]: Overview panel; all readings use the selected reporting range.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI
import Charts

struct DesktopInsightsView: View {
    let wide: Bool
    let insights: OverviewQueryState<DesktopUsageInsights>?
    let work: OverviewQueryState<AgentWorkReport>?
    let deviceName: String?
    @ScaledMetric(relativeTo: .body) var tileHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: OverviewSpacing.titleToCard) {
            OverviewCardTitle(title: L("overview.insights"), symbol: .insights)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: OverviewSpacing.insightGridGap),
                                     count: wide ? 3 : 2), spacing: OverviewSpacing.insightGridGap) {
                if let insights {
                    ForEach(UsageInsightKind.allCases, id: \.self) { kind in
                        insights.tile(title: L(kind.rawValue), symbol: kind.glyph, showsStatus: kind == .streak) { value in
                            UsageInsightCard(kind: kind, insights: value)
                        }
                        .frame(height: tileHeight)
                        .accessibilityIdentifier(kind.rawValue)
                    }
                }
                if let work {
                    work.tile(title: L("work.title"), symbol: .agentWork) {
                        AgentWorkTimeView(report: $0, deviceName: deviceName)
                    }
                    .frame(height: tileHeight)
                }
            }
            // New data replaces the contents of each slot in place.
            .transaction { $0.animation = nil }
        }
    }
}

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

private struct UsageInsightCard: View {
    let kind: UsageInsightKind
    let insights: DesktopUsageInsights
    @Environment(\.colorScheme) private var scheme
    private let modelColors: [Color] = [.pink, WorkspaceStyle.localUsage, WorkspaceStyle.outputTokens]

    var body: some View {
        switch kind {
        case .streak:
            metric(value: LF(insights.streakCurrent == 1 ? "insight.days_one" : "insight.days", insights.streakCurrent)) {
                if insights.streakCurrent > 0 { caption(L("insight.streak_active")) }
                caption(LF(insights.streakLongest == 1 ? "insight.longest_history_one" : "insight.longest_history", insights.streakLongest))
                if !insights.streakDays.isEmpty {
                    Spacer(minLength: 4)
                    streakChart
                }
            }
        case .monthlyPace:
            metric(value: money(insights.monthlyPace)) {
                if let days = insights.periodDays { caption(days == 1 ? L("insight.pace_basis_one") : LF("insight.pace_basis", days)) }
                if let change = insights.costChange {
                    caption(LF("insight.previous_change", (change >= 0 ? "↑ " : "↓ ") + percent(abs(change))))
                }
                if insights.recentPeriodDays.contains(where: { $0.cost != nil }) {
                    Spacer(minLength: 4)
                    InsightDailyBars(days: insights.recentPeriodDays, metric: .cost, color: WorkspaceStyle.costColor(scheme))
                }
            }
        case .activeDay:
            metric(value: insights.activeDayTokens.map { compactTokens(Int64($0.rounded())) + " Tokens" } ?? "—") {
                if let cost = insights.activeDayCost { caption(LF("insight.active_day_cost", usd(cost))) }
                if insights.dayCount > 0 { caption(LF(insights.dayCount == 1 ? "insight.active_days_basis_one" : "insight.active_days_basis", insights.activeDays, insights.dayCount)) }
                if !insights.recentPeriodDays.isEmpty {
                    Spacer(minLength: 4)
                    InsightDailyBars(days: insights.recentPeriodDays, metric: .tokens,
                                     color: WorkspaceStyle.localUsage, average: insights.activeDayTokens)
                }
            }
        case .cache:
            metric(value: optionalPercent(insights.cachedInputShare),
                   explanation: L("insight.cached_input_help") + (insights.cacheReadSavingsPartial ? " " + L("insight.savings_partial_help") : "")) {
                Spacer(minLength: 4)
                shareBar(insights.cachedInputShare, color: WorkspaceStyle.cacheRead,
                         first: insights.cachedInputShare.map { InsightReading(title: L("token.cache_read"), value: percent($0)) },
                         second: insights.cachedInputShare.map { InsightReading(title: L("insight.other_input"), value: percent(1 - $0)) })
                if let savings = insights.cacheReadSavingsUSD {
                    let magnitude = abs(savings)
                    let amount = magnitude > 0 && magnitude < 0.01 ? "< $0.01" : usd(magnitude)
                    let key = savings < 0 ? "insight.extra_cost" : "insight.savings"
                    caption(LF(key, amount))
                } else {
                    caption(L("insight.savings_unavailable"))
                }
            }
        case .reasoning:
            metric(value: optionalPercent(insights.reasoningShare)) {
                Spacer(minLength: 4)
                shareBar(insights.reasoningShare, color: WorkspaceStyle.reasoningTokens, remainder: WorkspaceStyle.outputTokens,
                         first: tokenReading("token.reasoning", insights.reasoningTokens),
                         second: tokenReading("token.output", insights.visibleOutputTokens))
                HStack {
                    caption(LF("insight.reasoning_amount", compactTokens(insights.reasoningTokens)))
                    Spacer(minLength: 4)
                    caption(LF("insight.output_amount", compactTokens(insights.visibleOutputTokens)))
                }
            }
        case .peakWindow:
            metric(value: peakWindow) {
                if let share = insights.peakWindowShare { caption(LF("insight.peak_share", percent(share))) }
                if let timed = insights.timedTokenShare, timed < 0.999 {
                    caption(timed > 0 ? LF("insight.timed_share", percent(timed)) : L("insight.daily_only"))
                }
                if let peakStart = insights.peakWindowStart {
                    Spacer(minLength: 4)
                    InsightHourlyChart(values: insights.hourlyTokens, peakStart: peakStart)
                }
            }
        case .modelFocus:
            metric(value: optionalPercent(insights.topModelShare)) {
                if !insights.topModels.isEmpty {
                    caption(LF(insights.activeModelCount == 1 ? "insight.model_count_one" : "insight.model_count", insights.activeModelCount))
                    Spacer(minLength: 4)
                    modelBar
                    ForEach(Array(insights.topModels.enumerated()), id: \.offset) { index, model in
                        HStack(spacing: 4) {
                            Circle().fill(modelColors[index % modelColors.count]).frame(width: 6, height: 6)
                            Text(model.model).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(percent(model.share)).monospacedDigit()
                        }.font(.caption2).foregroundStyle(WorkspaceStyle.subtext)
                        .insightReading(model.model, percent(model.share))
                    }
                }
            }
        case .perRequest:
            metric(value: insights.tokensPerRequest.map { compactTokens(Int64($0.rounded())) + " Tokens" } ?? "—") {
                caption(requestSummary).lineLimit(1).minimumScaleFactor(0.8)
                if !insights.dailyTokensPerRequest.isEmpty {
                    Spacer(minLength: 4)
                    requestChart
                }
            }
        case .rhythm:
            metric(value: insights.weekdayToWeekendRatio.map { $0.formatted(.number.precision(.fractionLength(1)).locale(Localization.locale)) + "×" } ?? "—") {
                Spacer(minLength: 4)
                comparisonRow(L("insight.weekday"), value: insights.weekdayAverageTokens, days: insights.weekdayAverageDays, color: WorkspaceStyle.localUsage)
                comparisonRow(L("insight.weekend"), value: insights.weekendAverageTokens, days: insights.weekendAverageDays, color: WorkspaceStyle.outputTokens)
            }
        }
    }

    private func metric<Content: View>(value: String, explanation: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 8) {
                InsightTileTitle(title: L(kind.rawValue), symbol: kind.glyph)
                Text(value).font(DisplayNumberFont.font(for: .title3)).foregroundStyle(WorkspaceStyle.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                content()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .insightHover(title: L(kind.rawValue), explanation: explanation ?? L(kind.rawValue + "_help"))
    }

    private func caption(_ value: String) -> some View {
        Text(value).font(.caption).foregroundStyle(WorkspaceStyle.subtext)
    }

    private func tokenReading(_ title: String, _ count: Int64) -> InsightReading {
        InsightReading(title: L(title), value: count.formatted(.number.locale(Localization.locale)) + " Tokens")
    }

    private func shareBar(_ fraction: Double?, color: Color, remainder: Color = WorkspaceStyle.localUsage.opacity(0.14),
                          first: InsightReading? = nil, second: InsightReading? = nil, markID: String? = nil) -> some View {
        InsightPlot { tint in
            GeometryReader { geometry in
                let share = min(max(fraction ?? 0, 0), 1)
                HStack(spacing: 0) {
                    Rectangle().fill(tint(color, markID ?? first?.title)).frame(width: geometry.size.width * share)
                        .insightReading(first)
                    let track = fraction == nil ? WorkspaceStyle.localUsage.opacity(0.14) : remainder
                    Rectangle().fill(tint(track, second?.title)).insightReading(fraction == nil ? nil : second)
                }.clipShape(Capsule())
            }
        }.frame(height: 6).padding(.vertical, 4).accessibilityHidden(true)
    }

    private var modelBar: some View {
        InsightPlot { tint in
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(Array(insights.topModels.enumerated()), id: \.offset) { index, model in
                        Rectangle().fill(tint(modelColors[index % modelColors.count], model.model))
                            .frame(width: geometry.size.width * min(max(model.share, 0), 1))
                            .insightReading(model.model, percent(model.share))
                    }
                    let otherShare = max(0, 1 - insights.topModels.reduce(0) { $0 + $1.share })
                    let others = L("insight.other_models")
                    Rectangle().fill(tint(WorkspaceStyle.localUsage.opacity(0.14), others))
                        .insightReading(otherShare > 0 ? InsightReading(title: others, value: percent(otherShare)) : nil)
                }.clipShape(Capsule())
            }
        }.frame(height: 6).padding(.vertical, 4).accessibilityHidden(true)
    }

    private var requestSummary: String {
        guard let count = insights.requestCount, count > 0 else { return L("insight.request_count_unavailable") }
        let countText = LF(insights.requestCoveragePartial ? "insight.counted_requests" : "insight.request_count", count)
        guard let cost = insights.costPerRequest else { return countText }
        let costText = LF("insight.cost_per_request", cost > 0 && cost < 0.01 ? "< $0.01" : usd(cost))
        return countText + " · " + costText
    }

    private var streakChart: some View {
        InsightPlot { tint in
            HStack(spacing: 4) {
                let days = insights.streakDays
                ForEach(days.indices, id: \.self) { index in
                    let day = days[index]
                    let inStreak = days.count - index <= insights.streakCurrent
                    let color = day.tokens == 0 ? WorkspaceStyle.subtext.opacity(0.14)
                        : WorkspaceStyle.localUsage.opacity(inStreak ? 1 : 0.4)
                    let reading = day.tokens > 0 ? compactTokens(day.tokens) + " Tokens" : L("insight.no_usage_day")
                    RoundedRectangle(cornerRadius: 3)
                        .fill(tint(color, day.key))
                        .frame(maxWidth: 18)
                        .frame(height: 16)
                        .insightReading(InsightReading(title: Localization.day(day.key), value: reading, markID: day.key))
                        .accessibilityLabel(Localization.day(day.key))
                        .accessibilityValue(reading)
                }
            }
        }
        .accessibilityLabel(L("insight.recent_streak_days"))
    }

    private var requestChart: some View {
        var reportingCalendar = Calendar(identifier: .gregorian)
        reportingCalendar.timeZone = insights.reportingTimeZone
        let calendar = reportingCalendar
        let days = Dictionary(uniqueKeysWithValues: insights.dailyTokensPerRequest.map { ($0.date, $0) })
        return InsightPlot { tint in
            Chart(insights.dailyTokensPerRequest) { day in
                BarMark(x: .value(L("field.date"), day.date, unit: .day),
                        y: .value(L("insight.per_request"), day.averageTokens))
                    .foregroundStyle(tint(WorkspaceStyle.localUsage.opacity(0.75), day.key))
                    .accessibilityLabel(Localization.day(day.key))
                    .accessibilityValue(compactTokens(Int64(day.averageTokens.rounded())) + " Tokens")
            }
            .chartYAxis(.hidden)
            .chartXAxis(.hidden)
            .insightPlotReadout { proxy, x in
                guard let date: Date = proxy.value(atX: x),
                      let interval = calendar.dateInterval(of: .day, for: date),
                      let day = days[interval.start],
                      let left = proxy.position(forX: interval.start),
                      let right = proxy.position(forX: interval.end), left <= right else { return nil }
                let tokens = Int64(day.averageTokens.rounded()).formatted(.number.locale(Localization.locale))
                return InsightReading(title: Localization.day(day.key), value: tokens + " Tokens", markID: day.key, plotX: left...right)
            }
        }
        .frame(height: 48)
        .environment(\.calendar, calendar)
        .environment(\.timeZone, insights.reportingTimeZone)
        .environment(\.locale, Localization.locale)
        .accessibilityLabel(L("insight.daily_request_average"))
    }

    private func comparisonRow(_ title: String, value: Double?, days: Int, color: Color) -> some View {
        let maximum = max(insights.weekdayAverageTokens ?? 0, insights.weekendAverageTokens ?? 0)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 2)
                Text(value.map { LF(days == 1 ? "insight.average_days_one" : "insight.average_days", compactTokens(Int64($0.rounded())), days) } ?? "—").monospacedDigit()
            }.font(.caption).foregroundStyle(WorkspaceStyle.subtext)
            shareBar(maximum > 0 ? (value ?? 0) / maximum : nil, color: color, markID: title)
        }
        .insightReading(title, value.map { LF(days == 1 ? "insight.average_days_one" : "insight.average_days", compactTokens(Int64($0.rounded())), days) } ?? "—")
        .accessibilityLabel(title)
        .accessibilityValue(value.map { LF(days == 1 ? "insight.average_days_one" : "insight.average_days", compactTokens(Int64($0.rounded())), days) } ?? "—")
    }

    private var peakWindow: String {
        guard let start = insights.peakWindowStart else { return "—" }
        return String(format: "%02d:00–%02d:00", start, (start + 3) % 24)
    }
    private func optionalPercent(_ value: Double?) -> String { value.map(percent) ?? "—" }
    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0...1)).locale(Localization.locale)) }
    private func money(_ value: Double?) -> String { value.map { usd($0) } ?? "—" }
}


private struct InsightDailyBars: View {
    enum Metric {
        case tokens, cost

        var title: String { L(self == .tokens ? "usage.tokens" : "insight.daily_cost") }
        func value(for day: InsightDay) -> Double? { self == .tokens ? Double(day.tokens) : day.cost }
        func label(_ value: Double?) -> String {
            guard let value else { return L("insight.unavailable_day_cost") }
            return self == .tokens ? compactTokens(Int64(value.rounded())) + " Tokens" : usd(value)
        }
    }

    let days: [InsightDay]
    let metric: Metric
    let color: Color
    var average: Double? = nil
    private let halfBar = 0.36

    var body: some View {
        let domain = days.count == 1 ? -4.0...4.0 : -0.5...(Double(days.count) - 0.5)
        InsightPlot { tint in
            Chart {
                ForEach(days.indices, id: \.self) { index in
                    let day = days[index]
                    if let value = metric.value(for: day) {
                        let x = Double(index)
                        RectangleMark(xStart: .value(L("field.date"), x - halfBar),
                                      xEnd: .value(L("field.date"), x + halfBar),
                                      yStart: .value(metric.title, 0),
                                      yEnd: .value(metric.title, value))
                            .foregroundStyle(tint(color.opacity(0.8), day.key))
                            .cornerRadius(2)
                            .accessibilityLabel(Localization.day(day.key))
                            .accessibilityValue(metric.label(value))
                    }
                }
                if let average, average > 0 {
                    RuleMark(y: .value(L("insight.active_day"), average))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(WorkspaceStyle.subtext.opacity(0.65))
                        .accessibilityLabel(L("insight.active_day"))
                        .accessibilityValue(metric.label(average))
                }
            }
            .chartXScale(domain: domain, range: .plotDimension(padding: 0))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .insightPlotReadout { proxy, x in
                guard let position: Double = proxy.value(atX: x) else { return nil }
                let index = Int(position.rounded())
                guard days.indices.contains(index),
                      let left = proxy.position(forX: Double(index) - halfBar),
                      let right = proxy.position(forX: Double(index) + halfBar), left <= right else { return nil }
                let day = days[index]
                return InsightReading(title: Localization.day(day.key), value: metric.label(metric.value(for: day)),
                                      markID: day.key, plotX: left...right)
            }
        }
        .frame(height: 48)
        .accessibilityLabel(metric.title)
    }
}

struct InsightHourlyChart: View {
    let values: [Int64]
    let peakStart: Int?
    private let halfBar = 0.4

    var body: some View {
        VStack(spacing: 4) {
            InsightPlot { tint in
                Chart(Array(values.enumerated()), id: \.offset) { hour, tokens in
                    let isPeak = peakStart.map { (hour - $0 + 24) % 24 < 3 } ?? false
                    let color = isPeak ? WorkspaceStyle.localUsage : WorkspaceStyle.localUsage.opacity(0.25)
                    RectangleMark(xStart: .value("Hour", Double(hour) - halfBar),
                                  xEnd: .value("Hour", Double(hour) + halfBar),
                                  yStart: .value("Tokens", 0), yEnd: .value("Tokens", tokens))
                        .foregroundStyle(tint(color, String(hour)))
                        .cornerRadius(2)
                        .accessibilityLabel(String(format: "%02d:00", hour))
                        .accessibilityValue(compactTokens(tokens) + " Tokens")
                }
                .chartXScale(domain: -halfBar...(23 + halfBar), range: .plotDimension(padding: 0))
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .insightPlotReadout { proxy, x in
                    guard let position: Double = proxy.value(atX: x) else { return nil }
                    let hour = Int(position.rounded())
                    guard values.indices.contains(hour),
                          let left = proxy.position(forX: Double(hour) - halfBar),
                          let right = proxy.position(forX: Double(hour) + halfBar), left <= right else { return nil }
                    return InsightReading(title: String(format: "%02d:00–%02d:00", hour, (hour + 1) % 24),
                                          value: values[hour].formatted(.number.locale(Localization.locale)) + " Tokens",
                                          markID: String(hour), plotX: left...right)
                }
            }
            GeometryReader { geometry in
                ZStack {
                    HStack {
                        Text(verbatim: "00")
                        Spacer(minLength: 0)
                        Text(verbatim: "23")
                    }
                    ForEach([6, 12, 18], id: \.self) { hour in
                        Text(verbatim: String(format: "%02d", hour))
                            .position(x: geometry.size.width * (Double(hour) + halfBar) / (23 + 2 * halfBar),
                                      y: geometry.size.height / 2)
                    }
                }
            }
            .frame(height: 14)
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .frame(height: 56)
    }
}

struct InsightTileTitle: View {
    let title: String
    let symbol: DesktopGlyph

    var body: some View {
        HStack(spacing: 6) {
            DesktopSymbol(symbol, size: symbol == .agentWork ? 14 : 16)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(WorkspaceStyle.subtext)
        }
    }
}
