// [INPUT]: Effective range, local-at-sync and per-device reports.
// [OUTPUT]: Stable totals, composition and dual-axis chart layout, including the first loading state.
// [POS]: The overview retains the animated chart layers, independently of its request lifetime.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

@MainActor
final class OVSummaryState {
    var range: DashboardDateSpan?
    var readings: [String: String] = [:]
    var pinned: Date?
    let marks = DashboardChartMarks.PlotView()
    let transition = DashboardPlotTransition()
    var segments: [CGFloat] = []
}

final class OverviewSummaryCard: OVBox {
    private(set) var chart: UsageTrendChart?
    private var rolls: [(DashboardRollingValue, String)] = []
    private var mix: OVTokenMix?
    private var animate = false

    static func placeholder(for filter: UsageFilter, availableWidth: CGFloat, store: UsageStore = .shared) -> OverviewSummaryCard {
        let summary = UsageSummary(tokens: 0, tokenBreakdown: .init(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 0, unpricedTokens: 0, costStatus: "complete", recordCount: 0,
                                   activeDays: 0, partialDays: 0, requests: 0)
        let isHourly = filter.from != nil && filter.from == filter.to
        let report = UsageReport(revision: 0, summary: summary, daily: [], clients: [], providers: [], models: [],
                                 details: [], hourly: isHourly ? HourlyUsage(buckets: [], unallocated: summary) : nil)
        return OverviewSummaryCard(overview: report, localAtSync: report, remoteReports: [:], scope: .local,
                                   timeZone: Localization.reportingCalendar.timeZone, reportFilter: filter, range: nil,
                                   availableWidth: availableWidth, openDatePicker: {}, store: store, placeholder: true)
    }

    init(overview: UsageReport, localAtSync: UsageReport, remoteReports: [String: UsageReport], scope: OverviewDeviceScope,
         timeZone: TimeZone, reportFilter: UsageFilter, range: DashboardDateSpan?, availableWidth: CGFloat,
         openDatePicker: @escaping () -> Void, store: UsageStore = .shared, state: OVSummaryState = OVSummaryState(),
         placeholder: Bool = false, pin: ((Date?) -> Void)? = nil) {
        let width = max(1, availableWidth - 80)
        super.init(frame: NSRect(x: 0, y: 0, width: width + 36, height: 0))
        canDrawSubviewsIntoLayer = true
        surface = WorkspaceStyle.surface
        bordered = true
        let wide = availableWidth >= 660
        let multi = !remoteReports.isEmpty
        let localRow = !store.cloud.sources.isEmpty || multi
        let summary = overview.summary
        let moreThanDay = reportFilter.from == nil || reportFilter.from != reportFilter.to
        let total = overview.overviewModelCount
        let labels = ["usage.tokens", summary.costStatus == "partial" ? "cost.known" : "cost.estimate",
                      "overview.active_days", "overview.models"]
        let digits = [compactTokens(summary.tokens), usd(summary.knownEstimatedCostUsd),
                      summary.activeDays.formatted(), total.formatted()]
        let local = [compactTokens(localAtSync.summary.tokens), usd(localAtSync.summary.knownEstimatedCostUsd),
                     "", localAtSync.overviewModelCount.formatted()]
        let remoteRows = remoteReports.map { id, r in
            OverviewDeviceRow(id: "remote:" + id, name: store.deviceName(id), summary: r.summary, models: r.overviewModelCount)
        }
        let deviceRows = [
            OverviewDeviceRow(id: "total", name: L("cloud.overview.total"), summary: summary, models: total),
            OverviewDeviceRow(id: "local", name: store.localDeviceName, summary: localAtSync.summary, models: localAtSync.overviewModelCount)
        ] + remoteRows
        animate = state.range != nil && range != nil && state.range != range && !reduceMotion
        state.range = range
        let extra: CGFloat = localRow ? 18 : 0
        let primaryRow: CGFloat = 82 + extra
        let secondaryRow: CGFloat = wide ? 0 : 65 + extra
        let dayWidth = max(OVText.width(L(labels[2]), 11), OVText.width(digits[2], 23))
        let modelWidth = max(OVText.width(L(labels[3]), 11), OVText.width(digits[3], 23))
        let secondaryWidth = wide ? modelWidth + (moreThanDay ? dayWidth + 24 : 0) : -24
        let primaryWidth = (width - secondaryWidth) / 2
        let detailAdvance = max(OVText.width(L("cloud.overview.local"), 11), OVText.width(L("fast.title"), 11)) + 4
        var x: CGFloat = 18
        var primaryBaseline: CGFloat?
        for index in 0..<4 where moreThanDay || index != 2 {
            let primary = index < 2
            let cellWidth = primary ? primaryWidth : (index == 2 ? dayWidth : modelWidth) + 24
            let y: CGFloat = 21 + (wide || primary ? 0 : primaryRow + 14)
            if index == 2 || index == 3 && !moreThanDay { x = wide ? 18 + 2 * primaryWidth : 18 }
            let key = labels[index]
            let title = L(key)
            if placeholder {
                swatch(.quaternaryLabelColor, x, y, min(cellWidth - 14, OVText.width(title, 11)), 14)
                swatch(.quaternaryLabelColor, x, y + 23, min(cellWidth - 14, primary ? 135 : 35), primary ? 32 : 21)
            } else {
                label(title, x, y, cellWidth - 10, 16, size: 11)
                if index == 1 {
                    var lines = [L("overview.cost_help")]
                    if summary.unpricedTokens > 0 { lines.append(LF("usage.unpriced", compactTokens(summary.unpricedTokens))) }
                    if let partial = summary.partialDays, partial > 0 { lines.append(LF("usage.partial_days", partial)) }
                    info(L("overview.cost_info"), lines.joined(separator: "\n\n"), x: x + OVText.width(title, 11) + 4, y: y)
                }
                let value = digits[index]
                let fontSize: CGFloat = primary ? 32 : 23
                let natural = (value as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: fontSize)]).width
                let size = min(fontSize, max(14, fontSize * (cellWidth - 12) / max(1, natural)))
                let wheel = DashboardRollingValue(value: animate ? state.readings[key] ?? value : value, size: size)
                wheel.setAccessibilityLabel(title)
                state.readings[key] = value
                let h: CGFloat = primary ? 41 : 31
                var top: CGFloat = primary ? y + 23 : y + 22
                place(wheel, x, top, cellWidth - 10, h)
                if primary {
                    if primaryBaseline == nil { primaryBaseline = top + wheel.firstBaselineOffsetFromTop }
                } else if wide, let baseline = primaryBaseline {
                    top = round(baseline - wheel.firstBaselineOffsetFromTop)
                    wheel.frame.origin.y = top
                }
                rolls.append((wheel, value))
                if multi && index != 2 {
                    let localY = top + h + 2
                    if primary {
                        place(DesktopSymbol(.device, size: 13), x, localY + 1, 13, 13)
                        label(L("cloud.overview.local"), x + 17, localY, detailAdvance, weight: .medium)
                    }
                    let localX = x + (primary ? 17 + detailAdvance : 0)
                    let localWidth = min(OVText.width(local[index], 11, weight: .medium) + 1, cellWidth - (localX - x))
                    label(local[index], localX, localY, localWidth, weight: .medium)
                        .setAccessibilityLabel(LF("cloud.overview.localValue", local[index]))
                    for frame in [CGRect(x: x, y: top, width: min(cellWidth - 6, natural), height: h),
                                  CGRect(x: localX, y: localY, width: localWidth, height: 16)] {
                        let hit = OVTrackingView()
                        hit.content = { OverviewDeviceReadout(rows: deviceRows) }
                        place(hit, frame.minX, frame.minY, frame.width, frame.height)
                    }
                }
                if index == 0, let fast = summary.fastTokens, fast > 0 {
                    let fastY = top + h + 2 + extra
                    let icon = NSImageView(image: NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil) ?? NSImage())
                    icon.contentTintColor = WorkspaceStyle.subtext
                    place(icon, x, fastY + 1, 13, 13)
                    label(L("fast.title"), x + 17, fastY, detailAdvance, weight: .medium)
                    let line = label(compactTokens(fast), x + 17 + detailAdvance, fastY, cellWidth - 20 - detailAdvance, weight: .medium)
                    line.toolTip = L("fast.tokens_help")
                    line.setAccessibilityLabel(LF("fast.value_accessibility", compactTokens(fast)))
                }
            }
            x += cellWidth
        }
        let start = 18 + primaryRow + secondaryRow + 22
        let t = summary.tokenBreakdown
        let parts: [(String, Int64, NSColor)] = [
            ("token.input", t.input, WorkspaceStyle.localUsage), ("token.output", t.output, WorkspaceStyle.outputTokens),
            ("token.cache_read", t.cacheRead, WorkspaceStyle.cacheRead), ("token.cache_write", t.cacheWrite, WorkspaceStyle.cacheWrite),
            ("token.reasoning", t.reasoning, WorkspaceStyle.reasoningTokens)]
        let sum = max(1, parts.reduce(0.0) { $0 + Double($1.1) })
        let fractions = parts.map { CGFloat($0.1) / CGFloat(sum) }
        let bar = OVTokenMix()
        bar.values = fractions
        bar.colors = parts.map(\.2)
        bar.previous = state.segments
        state.segments = fractions
        place(bar, 18, start, width, 5)
        mix = bar
        let columns = max(1, min(5, Int((width + 8) / 150)))
        let span = (width + 8) / CGFloat(columns)
        for (i, part) in parts.enumerated() {
            let px = 18 + CGFloat(i % columns) * span
            let py = start + 15 + CGFloat(i / columns) * 21
            if placeholder {
                swatch(.quaternaryLabelColor, px, py, span * 0.68, 11)
                continue
            }
            let title = L(part.0)
            let tw = OVText.width(title, 10)
            swatch(part.2, px, py + 4, 5, 5, radius: 2.5)
            label(title, px + 9, py, tw, 13, size: 10)
            let value = compactTokens(part.1)
            let wheel = DashboardRollingValue(value: animate ? state.readings[part.0] ?? value : value,
                                              font: .monospacedDigitSystemFont(ofSize: 10, weight: .regular))
            state.readings[part.0] = value
            rolls.append((wheel, value))
            place(wheel, px + tw + 13, py - 1, span - tw - 18, 15)
        }
        let chartY = start + 15 + CGFloat(4 / columns) * 21 + 12 + 34
        if placeholder {
            swatch(.quaternaryLabelColor, 18, chartY, 100, 15)
            swatch(.quaternaryLabelColor, 18, chartY + 54, width, 210, radius: 5)
            setAccessibilityElement(true)
            setAccessibilityLabel(L("usage.loading_stats"))
            frame.size.height = chartY + 265 + 18
        } else {
            let view = UsageTrendChart(width: width, report: overview, local: localAtSync, remote: remoteReports,
                                       scope: scope, timeZone: timeZone, filter: reportFilter, store: store, marks: state.marks,
                                       transition: state.transition, pinned: state.pinned, animate: range != nil)
            view.pin = { [weak self, weak view] date in
                guard let self, let view else { return }
                frame.size.height = chartY + view.frame.height + 18
                pin?(date)
            }
            chart = view
            place(view, 18, chartY, width, view.frame.height)
            frame.size.height = chartY + view.frame.height + 18
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        for (view, next) in rolls { view.setValue(next, animated: animate) }
        rolls.removeAll()
        if animate { mix?.start() }
    }
    required init?(coder: NSCoder) { nil }
}

private final class OVTokenMix: OVBox {
    var colors: [NSColor] = []
    var values: [CGFloat] = []
    var previous: [CGFloat] = []
    private var progress: CGFloat = 1
    private var timer: CADisplayLink?
    private var started: CFTimeInterval = 0

    func start() {
        guard previous.count == values.count, previous != values, !reduceMotion else { return }
        progress = 0
        started = CACurrentMediaTime()
        timer = displayLink(target: self, selector: #selector(step))
        timer?.add(to: .main, forMode: .common)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { timer?.invalidate(); timer = nil }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc private func step() {
        let t = min(1, (CACurrentMediaTime() - started) / DashboardMotion.growDuration)
        progress = 1 - pow(1 - t, 3)
        needsDisplay = true
        if t >= 1 { timer?.invalidate(); timer = nil }
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5)
        WorkspaceStyle.localUsage.withAlphaComponent(0.08).setFill()
        path.fill()
        path.addClip()
        var x: CGFloat = 0
        for (i, f) in values.enumerated() {
            let width = bounds.width * (progress == 1 ? f : previous[i] + (f - previous[i]) * progress)
            if width > 0 {
                colors[i].withAlphaComponent(0.8).setFill()
                CGRect(x: x, y: 0, width: width + 0.5, height: bounds.height).fill()
            }
            x += width
        }
    }
}
