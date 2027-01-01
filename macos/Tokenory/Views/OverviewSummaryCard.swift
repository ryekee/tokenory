// [INPUT]: Effective range and per-device reports. Only contributing remote Macs need an inline comparison.
// [OUTPUT]: Compact Tokens and cost headings sit above their axes. Local and Fast amounts stay with their total. The inspector retains model counts.
// [POS]: The layer-backed overview retains the animated chart layers, independently of its request lifetime.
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

final class OverviewSummaryCard: OVCardSurface {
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
        let multi = !remoteReports.isEmpty
        let comparesDevices = remoteReports.values.contains(where: \.hasOverviewUsage)
        let summary = overview.summary
        let labels = ["usage.tokens", summary.costStatus == "partial" ? "cost.known" : "cost.estimate"]
        let digits = [compactTokens(summary.tokens), usd(summary.knownEstimatedCostUsd)]
        let local = comparesDevices ? [
            compactTokens(localAtSync.summary.tokens), usd(localAtSync.summary.knownEstimatedCostUsd)
        ] : []
        let remoteRows = remoteReports.map { id, r in
            OverviewDeviceRow(id: "remote:" + id, name: store.deviceName(id), summary: r.summary, models: r.overviewModelCount)
        }
        let deviceRows = multi ? [
            OverviewDeviceRow(id: "total", name: L("cloud.overview.total"), summary: summary, models: overview.overviewModelCount),
            OverviewDeviceRow(id: "local", name: store.localDeviceName, summary: localAtSync.summary, models: localAtSync.overviewModelCount)
        ] + remoteRows : []
        animate = state.range != nil && range != nil && state.range != range && !reduceMotion
        state.range = range
        let heading = WorkspaceType.compactLabel
        let primaryWidth = (width - 28) / 2
        let largest = digits.map { OVText.width($0, font: DisplayNumberFont.native(size: 36)) }.max() ?? 1
        let headlineSize = min(36, max(12, 36 * (primaryWidth - 1) / largest))
        // Both ends share one detail baseline. Keep the plot still when a rounded subtotal or Fast disappears.
        let chartY: CGFloat = 104
        let right = bounds.width - 18
        let tokenColor: NSColor
        if case .remote = scope { tokenColor = WorkspaceStyle.otherDevices }
        else { tokenColor = WorkspaceStyle.selection }

        // The two large readings sit over their own axes. The shapes identify the series even without color.
        let font = DisplayNumberFont.native(size: headlineSize)
        for (index, key) in labels.enumerated() {
            let price = index == 1
            let title = L(key)
            let value = digits[index]
            let natural = OVText.width(value, font: font)
            let titleWidth = OVText.width(title, font: heading)
            let titleX: CGFloat = price ? right - titleWidth - 20 : 38
            let titleY: CGFloat = 18
            let valueX: CGFloat = price ? right - natural : 18
            let valueY: CGFloat = 34
            let valueHeight: CGFloat = 46
            if placeholder {
                let length = min(135, primaryWidth)
                swatch(.quaternaryLabelColor, titleX - 20, titleY + 2, titleWidth + 20, 12)
                swatch(.quaternaryLabelColor, price ? right - length : 18, valueY + 7, length, 32)
                continue
            }
            place(OVMetricKey(line: price, color: price ? WorkspaceStyle.costColor : tokenColor),
                  titleX - 20, titleY, 15, 16)
            label(title, titleX, titleY, titleWidth, 16, font: heading)
            if price {
                var lines = [L("overview.cost_help")]
                if summary.unpricedTokens > 0 { lines.append(LF("usage.unpriced", compactTokens(summary.unpricedTokens))) }
                if let partial = summary.partialDays, partial > 0 { lines.append(LF("usage.partial_days", partial)) }
                info(L("overview.cost_info"), lines.joined(separator: "\n\n"), x: right - 16, y: titleY)
            }
            let wheel = DashboardRollingValue(value: animate ? state.readings[key] ?? value : value, font: font)
            wheel.setAccessibilityLabel(price ? title + " (USD)" : title)
            if index == 0 { wheel.textColor = tokenColor }
            if price, summary.knownEstimatedCostUsd != nil { wheel.textColor = WorkspaceStyle.costColor }
            state.readings[key] = value
            place(wheel, valueX, valueY, natural, valueHeight)
            rolls.append((wheel, value))
            var fastX: CGFloat = 18
            if multi {
                var frames = [wheel.frame]
                // Compare displayed readings. Model counts and finer differences are available on hover.
                if comparesDevices, local[index] != value {
                    let detail = addDetail(icon: DesktopSymbol(.device, size: 13), title: L("cloud.overview.local"),
                                           value: local[index], accessibility: LF("cloud.overview.localValue", local[index]),
                                           edge: price ? right : 18, trailing: price)
                    frames.append(detail)
                    fastX = detail.maxX + 14
                }
                for frame in frames {
                    let hit = OVTrackingView()
                    hit.content = { OverviewDeviceReadout(rows: deviceRows) }
                    place(hit, frame.minX, frame.minY, frame.width, frame.height)
                }
            }
            if index == 0, let fast = summary.fastTokens, fast > 0 {
                let count = compactTokens(fast)
                addDetail(icon: FastMark("Tokenory.overview.fast"), title: L("fast.title"), value: count,
                          accessibility: LF("fast.value_accessibility", count), edge: fastX, help: L("fast.tokens_help"))
            }
        }

        if placeholder {
            swatch(.quaternaryLabelColor, 18, chartY + 8, width, UsageTrendChart.chartHeight - 28, radius: 5)
            setAccessibilityElement(true)
            setAccessibilityLabel(L("usage.loading_stats"))
        } else {
            let view = UsageTrendChart(width: width, report: overview, local: localAtSync, remote: remoteReports,
                                       scope: scope, timeZone: timeZone, filter: reportFilter, store: store, marks: state.marks,
                                       transition: state.transition, pinned: state.pinned, animate: range != nil)
            view.pin = { [weak self] date in
                guard let self, let chart, let mix else { return }
                mix.frame.origin.y = chart.frame.maxY + 16
                frame.size.height = mix.frame.maxY + 16
                pin?(date)
            }
            chart = view
            place(view, 18, chartY, width, view.frame.height)
        }
        let start = chartY + (chart?.frame.height ?? UsageTrendChart.chartHeight) + 16
        let t = summary.tokenBreakdown
        let parts: [(String, Int64, NSColor)] = [
            ("token.input", t.input, WorkspaceStyle.localUsage), ("token.output", t.output, WorkspaceStyle.outputTokens),
            ("token.cache_read", t.cacheRead, WorkspaceStyle.cacheRead), ("token.cache_write", t.cacheWrite, WorkspaceStyle.cacheWrite),
            ("token.reasoning", t.reasoning, WorkspaceStyle.reasoningTokens)]
        let mixHeight: CGFloat = 46
        let span = width / CGFloat(parts.count)
        let footer: OVBox
        if placeholder {
            footer = OVBox()
            footer.swatch(.quaternaryLabelColor, 0, 0, width, 4)
        } else {
            let bar = OVTokenMix(parts: parts, previous: state.segments)
            state.segments = bar.values
            footer = bar
            mix = bar
        }
        place(footer, 18, start, width, mixHeight)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let partFont = WorkspaceType.annotation
        for (i, part) in parts.enumerated() {
            let name = L(part.0)
            let value = compactTokens(part.1)
            let natural = OVText.width(value, font: valueFont)
            let groupWidth = min(span - 3, max(OVText.width(name, font: partFont) + 10, natural))
            // Distribute the spare room inside each hit area, flush with the strip at its two ends.
            let px = round((width - groupWidth) * CGFloat(i) / CGFloat(parts.count - 1))
            if placeholder {
                footer.swatch(.quaternaryLabelColor, px, 13, groupWidth, 11)
                footer.swatch(.quaternaryLabelColor, px, 30, groupWidth * 0.85, 13)
                continue
            }
            footer.swatch(part.2, px, 16, 6, 6, radius: 3)
            footer.label(name, px + 10, 12, groupWidth - 10, 14, font: partFont).setAccessibilityElement(false)
            let font = natural <= span - 3 ? valueFont :
                NSFont.monospacedDigitSystemFont(ofSize: max(10, 12 * (span - 3) / natural), weight: .medium)
            let wheel = DashboardRollingValue(value: animate ? state.readings[part.0] ?? value : value, font: font)
            wheel.setAccessibilityElement(false)
            state.readings[part.0] = value
            rolls.append((wheel, value))
            footer.place(wheel, px, 28, groupWidth, 18)
        }
        frame.size.height = footer.frame.maxY + 16
    }

    // Return only the amount, so labels and blank space never trigger the device inspector.
    @discardableResult
    private func addDetail(icon: NSView, title: String, value: String, accessibility: String,
                           edge: CGFloat, trailing: Bool = false, help: String? = nil) -> CGRect {
        let y: CGFloat = 80
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let titleWidth = OVText.width(title, 11)
        let valueWidth = OVText.width(value, font: font)
        let inset = 17 + titleWidth + 5
        let x = trailing ? edge - inset - valueWidth : edge
        place(icon, x, y + 1, 13, 13)
        icon.setAccessibilityElement(false)
        let caption = label(title, x + 17, y, titleWidth)
        caption.setAccessibilityElement(false)
        let amount = label(value, x + inset, y, valueWidth, color: WorkspaceStyle.text, font: font)
        amount.setAccessibilityLabel(accessibility)
        if let help {
            icon.toolTip = help
            caption.toolTip = help
            amount.toolTip = help
        }
        return amount.frame.insetBy(dx: 2, dy: 0)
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

private final class OVMetricKey: NSView {
    let line: Bool
    let color: NSColor
    init(line: Bool, color: NSColor) {
        self.line = line
        self.color = color
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        if line {
            color.setStroke()
            let path = NSBezierPath()
            path.move(to: .init(x: 1, y: 4))
            path.line(to: .init(x: 6, y: 9))
            path.line(to: .init(x: 9, y: 7))
            path.line(to: .init(x: 13, y: 12))
            path.lineWidth = 2
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
            NSBezierPath(ovalIn: CGRect(x: 11, y: 10, width: 4, height: 4)).fill()
        } else {
            for (i, height) in [6, 12, 9].enumerated() {
                let rect = CGRect(x: 1 + 5 * i, y: 2, width: 3, height: height)
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
        }
    }
}

private final class OVTokenMix: OVTrackingView {
    private let parts: [(key: String, tokens: Int64, color: NSColor)]
    let values: [CGFloat]
    private let previous: [CGFloat]
    private let barHeight: CGFloat = 4
    private var highlighted: Int? {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }
    private var progress: CGFloat = 1
    private var timer: CADisplayLink?
    private var started: CFTimeInterval = 0

    init(parts: [(String, Int64, NSColor)], previous: [CGFloat]) {
        self.parts = parts
        self.previous = previous
        let total = max(1, parts.reduce(0.0) { $0 + Double($1.1) })
        values = parts.map { CGFloat($0.1) / CGFloat(total) }
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        setAccessibilityLabel(L("overview.token_mix"))
        setAccessibilityIdentifier("overview-token-mix")
    }
    required init?(coder: NSCoder) { nil }

    private func reading(_ index: Int) -> InsightReading {
        let part = parts[index]
        let count = part.tokens.formatted(.number.locale(Localization.locale))
        let fraction = Double(values[index]).formatted(.percent.precision(.fractionLength(0...1)).locale(Localization.locale))
        return InsightReading(title: L(part.key) + " · " + fraction, value: count + " Tokens")
    }

    private func cell(_ index: Int) -> CGRect {
        let span = bounds.width / CGFloat(parts.count)
        return CGRect(x: CGFloat(index) * span, y: barHeight, width: span, height: bounds.height - barHeight)
    }

    override func accessibilityChildren() -> [Any]? {
        parts.indices.map { index in
            let item = reading(index)
            let frame = convert(cell(index), to: nil)
            return overviewAccessibilityText(frame: window?.convertToScreen(frame) ?? .zero,
                                             label: item.title + ", " + item.value, parent: self)
        }
    }

    private func segmentWidth(_ index: Int) -> CGFloat {
        let target = values[index]
        let fraction = progress == 1 ? target : previous[index] + (target - previous[index]) * progress
        return bounds.width * fraction
    }

    // The labels are evenly spaced. The bar above them follows the live proportions during a transition.
    private func item(at point: CGPoint) -> (Int, CGRect)? {
        guard bounds.contains(point), bounds.width > 0 else { return nil }
        if point.y >= barHeight + 4 {
            let index = min(parts.count - 1, Int(point.x / bounds.width * CGFloat(parts.count)))
            return (index, cell(index))
        }
        var x: CGFloat = 0
        for index in values.indices {
            let segment = CGRect(x: x, y: 0, width: segmentWidth(index), height: barHeight)
            if point.x < segment.maxX { return (index, segment) }
            x = segment.maxX
        }
        return nil
    }

    override func track(_ point: CGPoint) {
        guard let (index, mark) = item(at: point) else { leave(); return }
        highlighted = values[index] > 0 ? index : nil
        showTip(key: parts[index].key, point: point, mark: mark) { [weak self] in
            guard let self else { return nil }
            return InsightTooltipReadout(reading: reading(index))
        }
    }

    override func leave() {
        super.leave()
        highlighted = nil
    }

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
        let track = CGRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        let path = NSBezierPath(roundedRect: track, xRadius: barHeight / 2, yRadius: barHeight / 2)
        WorkspaceStyle.localUsage.withAlphaComponent(0.08).setFill()
        path.fill()
        path.addClip()
        var x: CGFloat = 0
        for i in values.indices {
            let width = segmentWidth(i)
            if width > 0 {
                let active = highlighted == nil || highlighted == i
                parts[i].color.withAlphaComponent(active ? 0.92 : 0.32).setFill()
                CGRect(x: x, y: 0, width: width + 0.5, height: barHeight).fill()
            }
            x += width
        }
    }
}
