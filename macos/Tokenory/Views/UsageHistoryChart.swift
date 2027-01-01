// [INPUT]: Daily client and model aggregates for the selected scope and annual range.
// [OUTPUT]: Native stacked model history with stable filters, paired header measurements, pinned dates, delayed readouts and lazy layout readiness.
// [POS]: Layer-backed card. Annual overview chart. Paths are built on demand and reused during inspection.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

@MainActor
final class OVHistoryState {
    var pinned: String?
    var metric: UsageMetric = .tokens
    var average = true
    var client = ""
    var expanded = false
}

final class UsageHistoryChart: OVSection {
    private let state: OVHistoryState
    private let store: UsageStore
    private let report: ActivityReport
    private let scope: OverviewDeviceScope
    private(set) var isLoaded = false
    private lazy var clients = Array(Set(report.modelDays.map(\.client))).sorted()
    private let panel = OVCardSurface()
    private let footer = OVBox()
    private lazy var metric = WorkspaceSegments(UsageMetric.allCases.map(\.title), selected: state.metric == .tokens ? 0 : 1,
                            label: L("history.metric")) { [weak self] index in
        self?.state.metric = UsageMetric.allCases[index]
        self?.switchFilter()
    }
    private lazy var average = WorkspaceSegments([L("history.average"), L("history.daily")], selected: state.average ? 0 : 1,
                             label: L("history.display")) { [weak self] index in
        self?.state.average = index == 0
        self?.switchFilter()
    }
    private lazy var tools: WorkspaceDropdown<String> = {
        let options = [""] + clients
        let title: (String) -> String = { $0.isEmpty ? L("filter.tools") : clientName($0) }
        let widest = options.map { WorkspaceMenuLabel.width(for: title($0)) }.max() ?? 0
        let button = WorkspaceDropdown(value: state.client, options: options, width: max(124, widest), title: title) { [weak self] client in
            self?.state.client = client
            self?.switchFilter()
        }
        button.icon = { $0.isEmpty ? nil : Brand.image($0, kind: .tool) }
        button.setAccessibilityLabel(L("field.tool"))
        return button
    }()
    private var plot: OVHistoryPlot?
    private var legend: [HistorySeries] = []
    var resized: (() -> Void)?

    init(width: CGFloat, report: ActivityReport, store: UsageStore, scope: OverviewDeviceScope, state: OVHistoryState) {
        self.state = state
        self.store = store
        self.report = report
        self.scope = scope
        super.init(frame: .init(x: 0, y: 0, width: width, height: report.modelDays.isEmpty ? 150 : 462))
        title("history.title", glyph: .usageHistory, note: L("activity.year"), trailing: true)
        place(panel, 0, 36, width, frame.height - 36)
    }
    required init?(coder: NSCoder) { nil }

    func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        if !state.client.isEmpty, !clients.contains(state.client) { state.client = "" }
        refresh()
    }

    private func switchFilter() {
        state.pinned = nil
        refresh()
    }

    private func refresh() {
        guard let data = store.history(metric: state.metric, average: state.average,
                                       client: state.client.isEmpty ? nil : state.client, scope: scope) else { return }
        for view in panel.subviews where view !== metric && view !== average && view !== tools {
            view.removeFromSuperview()
        }
        let width = bounds.width - 2 * WorkspaceLayout.card
        let y = layoutHeader(data, width: width)
        if data.series.isEmpty {
            plot = nil
            panel.label(L("usage.empty"), WorkspaceLayout.card, y, width, 17, size: 12)
            panel.frame.size.height = y + 35
            frame.size.height = panel.frame.maxY
            resized?()
            return
        }
        legend = data.series.sorted { ($0.total ?? -1) > ($1.total ?? -1) }
        let next = OVHistoryPlot(data: data, width: width, pinned: state.pinned)
        plot = next
        next.changed = { [weak self] key in self?.state.pinned = key; self?.layoutFooter() }
        panel.place(next, WorkspaceLayout.card, y, width, 240)
        panel.place(footer, WorkspaceLayout.card, next.frame.maxY + WorkspaceLayout.related, width, 1)
        layoutFooter()
    }

    /// Reserve both metric headings and confine their hit areas to the right of the filters.
    /// If the row is too short, the display mode and tool move together.
    private func layoutHeader(_ data: UsageHistory, width: CGFloat) -> CGFloat {
        let inset = WorkspaceLayout.card
        let gap = WorkspaceLayout.related
        let height = WorkspaceLayout.controlHeight
        let tokens = compactTokens(data.totalTokens)
        let cost = usd(data.knownCost)
        let amount = state.metric == .tokens ? tokens : cost
        let amountFont = DisplayNumberFont.native(size: 15)
        let tokenTitle = L("history.total_tokens")
        let costTitle = L(data.unpricedTokens > 0 ? "cost.known" : "cost.estimate")
        let headingWidth = [tokenTitle, costTitle].map {
            WorkspaceType.width($0, font: WorkspaceType.annotation)
        }.max() ?? 0
        let summary = max(headingWidth, WorkspaceType.width(tokens, font: amountFont),
                          WorkspaceType.width(cost, font: amountFont))
        let toolWidth = tools.intrinsicContentSize.width
        let controls = metric.frame.width + average.frame.width + toolWidth + 2 * gap
        let inline = controls + WorkspaceLayout.group + summary <= width
        let firstY = inset + 5
        let secondY = inline ? firstY : firstY + height + WorkspaceLayout.section
        panel.place(metric, inset, firstY, metric.frame.width, height)
        panel.place(average, inline ? metric.frame.maxX + gap : inset, secondY, average.frame.width, height)
        let x = average.frame.maxX + gap
        panel.place(tools, x, secondY, min(toolWidth, width + inset - x), height)

        let start = (inline ? tools.frame.maxX : metric.frame.maxX) + WorkspaceLayout.group
        let available = max(0, width + inset - start)
        panel.label(state.metric == .tokens ? tokenTitle : costTitle, start, inset, available,
                    align: .right, font: WorkspaceType.annotation)
        panel.label(amount, start, inset + 16, available, 22,
                    color: WorkspaceStyle.text, align: .right, font: amountFont)
        return max(inset + 38, tools.frame.maxY) + inset
    }

    private func layoutFooter() {
        guard let plot else { return }
        footer.subviews = []
        let width = footer.bounds.width
        var y: CGFloat = 10
        if let reading = plot.pinnedReadout() {
            footer.pinnedReading(reading, y: 0) { [weak plot] in plot?.pin(nil) }
            y += footer.frame.height + 8
        }
        let columns = max(1, Int((width + 8) / 188))
        let step = (width + 8) / CGFloat(columns)
        let visible = state.expanded ? legend.count : min(legend.count, 6)
        for (index, series) in legend.prefix(visible).enumerated() {
            let x = CGFloat(index % columns) * step
            let top = y + CGFloat(index / columns) * 24
            footer.swatch(historyColor(series), x, top + 4, 7, 7, radius: 3.5)
            footer.label(series.model, x + 13, top, step - 21)
        }
        y += CGFloat((visible + columns - 1) / columns) * 24 - 8
        if legend.count > 6 {
            let more = OVButton(L(state.expanded ? "action.show_less" : "action.show_all")) { [weak self] in
                self?.state.expanded.toggle()
                self?.layoutFooter()
            }
            more.sizeToFit()
            footer.place(more, 0, y + 18, more.frame.width + 12, 22)
            y += 40
        }
        footer.frame.size.height = y
        panel.frame.size.height = footer.frame.maxY + 18
        frame.size.height = panel.frame.maxY
        resized?()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { plot?.leave() }
        super.viewWillMove(toWindow: newWindow)
    }
}

private final class OVHistoryPlot: OVTrackingView {
    private let data: UsageHistory
    private let plot: CGRect
    private let rowCount: Int
    private let readoutWidth: CGFloat
    private var hover: Int?
    private var pinned: Int?
    var changed: ((String?) -> Void)?
    private var selected: Int? { pinned ?? hover }
    private let overlay = OVHistoryFocus()

    init(data: UsageHistory, width: CGFloat, pinned key: String?) {
        self.data = data
        plot = CGRect(x: 0, y: 18, width: width, height: 192)
        pinned = key.flatMap { key in data.days.firstIndex { $0.key == key } }
        let limit = min(6, data.series.count)
        var count = 0
        for index in data.days.indices {
            let visible = data.series.lazy.filter { row in row.values[index].map { $0 > 0 } ?? true }
            count = max(count, visible.prefix(limit).count)
            if count == limit { break }
        }
        rowCount = count
        let name = min(155, data.series.map { CursorTooltipLayout.textWidth($0.model) }.max() ?? 0)
        let value = data.metric == .cost ? usd(data.maximum) : compactTokens(Int64(exactly: data.maximum.rounded()) ?? Int64.max)
        readoutWidth = max(130, name + CursorTooltipLayout.textWidth(value) + 24)
        super.init(frame: .init(x: 0, y: 0, width: width, height: 240))
        let areas = OVHistoryAreas(data: data, plot: plot)
        place(areas, 0, 0, width, 240)
        place(overlay, 0, 0, width, plot.maxY)
        overlay.wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(L("history.title"))
        updateFocus()
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func accessibilityPerformIncrement() -> Bool { move(1); return true }
    override func accessibilityPerformDecrement() -> Bool { move(-1); return true }
    override func accessibilityValue() -> Any? {
        guard let selected else { return value(data.total) }
        return Localization.day(data.days[selected].key) + ": " + data.series.map { $0.model + " " + value($0.values[selected]) }.joined(separator: ", ")
    }
    private func value(_ amount: Double?) -> String {
        if data.metric == .cost { return usd(amount) }
        return amount.map { compactTokens(Int64($0.rounded())) } ?? "—"
    }
    private func position(_ point: CGPoint) -> Int? {
        guard !data.days.isEmpty, point.y >= 0, point.y <= plot.maxY, point.x >= 0, point.x <= plot.width, plot.width > 0 else { return nil }
        return Int((point.x / plot.width * CGFloat(data.days.count - 1)).rounded())
    }
    private func updateFocus() {
        let center = selected.map { data.position(of: $0, width: plot.width) }
        let span = max(8, plot.width / CGFloat(max(1, data.days.count - 1)))
        overlay.plot = plot
        overlay.pinned = pinned != nil
        overlay.focus = center.map { CGRect(x: $0 - span / 2, y: plot.minY, width: span, height: plot.height).intersection(plot) }
        overlay.center = center
        overlay.needsDisplay = true
    }
    override func track(_ point: CGPoint) {
        guard pinned == nil, let index = position(point) else { leave(); return }
        if hover != index { hover = index; updateFocus() }
        showTip(key: String(index), point: point, mark: overlay.focus) { [weak self] in self?.readout(index) }
    }
    override func leave() {
        super.leave()
        if hover != nil { hover = nil; updateFocus() }
    }
    override func mouseDown(with event: NSEvent) {
        guard let index = position(convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        pin(index == pinned ? nil : index)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: move(-1)
        case 124: move(1)
        case 53 where selected != nil: pin(nil)
        default: super.keyDown(with: event)
        }
    }
    private func move(_ delta: Int) {
        guard !data.days.isEmpty else { return }
        pin(min(max(0, (selected ?? (delta > 0 ? -1 : data.days.count)) + delta), data.days.count - 1))
    }
    func pin(_ index: Int?) {
        clearTip()
        hover = nil
        pinned = index
        updateFocus()
        changed?(index.map { data.days[$0].key })
    }
    func pinnedReadout() -> HistoryDayReadout? { pinned.map(readout) }
    private func readout(_ index: Int) -> HistoryDayReadout {
        let ranked = data.series.filter { $0.values[index] == nil || ($0.values[index] ?? 0) > 0 }.sorted { ($0.values[index] ?? -1) > ($1.values[index] ?? -1) }
        let rows = ranked.prefix(rowCount).map { series in
            HistoryDayReadout.Row(model: series.model, color: historyColor(series), value: value(series.values[index]))
        }
        return HistoryDayReadout(title: Localization.day(data.days[index].key), average: data.average,
                                 rows: rows, rowCount: rowCount, width: readoutWidth)
    }
}

private final class OVHistoryFocus: OVBox {
    var plot = CGRect.zero
    var focus: CGRect?
    var center: CGFloat?
    var pinned = false
    override func draw(_ dirtyRect: NSRect) {
        guard let focus, let center else { return }
        ChartFocusShade.paint(plot: plot, focus: focus)
        OVText.line(from: CGPoint(x: center, y: plot.minY), to: CGPoint(x: center, y: plot.maxY),
                    color: WorkspaceStyle.selection.withAlphaComponent(pinned ? 0.95 : 0.7), width: 1, dashed: true)
    }
}

private final class OVHistoryAreas: OVBox {
    private let plot: CGRect
    private let axis: HistoryAxisScale
    private var paths: [(NSColor, NSBezierPath)] = []
    init(data: UsageHistory, plot: CGRect) {
        self.plot = plot
        axis = HistoryAxisScale(paddedMaximum: data.maximum, metric: data.metric)
        super.init(frame: CGRect(x: 0, y: 0, width: plot.width, height: 240))
        wantsLayer = true
        if let first = data.days.first { label(Localization.day(first.key), 0, plot.maxY + 10, plot.width / 2, 14, size: 10) }
        if let last = data.days.last { label(Localization.day(last.key), plot.width / 2, plot.maxY + 10, plot.width / 2, 14, size: 10, align: .right) }
        var base = Array(repeating: 0.0, count: data.days.count)
        for series in data.series {
            let path = NSBezierPath()
            var start = 0
            while start < data.days.count {
                while start < data.days.count && series.values[start] == nil { start += 1 }
                var end = start
                while end < data.days.count && series.values[end] != nil { end += 1 }
                if start < end {
                    for i in start..<end {
                        let point = CGPoint(x: data.position(of: i, width: plot.width), y: plot.maxY - plot.height * (base[i] + (series.values[i] ?? 0)) / axis.maximum)
                        if i == start { path.move(to: point) } else { path.line(to: point) }
                    }
                    for i in (start..<end).reversed() {
                        path.line(to: CGPoint(x: data.position(of: i, width: plot.width), y: plot.maxY - plot.height * base[i] / axis.maximum))
                    }
                    path.close()
                }
                start = end + 1
            }
            paths.append((historyColor(series), path))
            for i in base.indices { base[i] += series.values[i] ?? 0 }
        }
    }
    required init?(coder: NSCoder) { nil }
    private let bitmap = OVChartBitmap()
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        bitmap.draw(in: self) { drawMarks() }
    }
    private func drawMarks() {
        for tick in 0...axis.intervals {
            let y = plot.minY + plot.height * CGFloat(tick) / CGFloat(axis.intervals)
            OVText.line(from: CGPoint(x: 0, y: y), to: CGPoint(x: plot.maxX, y: y), color: NSColor.secondaryLabelColor.withAlphaComponent(0.15))
            if tick < axis.intervals {
                OVText.draw(axis.labels[tick], rect: CGRect(x: 0, y: y - 17, width: 140, height: 16),
                            size: 11, color: WorkspaceStyle.subtext.withAlphaComponent(dark ? 0.42 : 0.48), weight: .bold)
            }
        }
        for (color, path) in paths {
            color.withAlphaComponent(dark ? 0.48 : 0.38).setFill()
            path.fill()
            color.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 0.8
            path.stroke()
        }
    }
}

final class HistoryDayReadout: OVBox {
    struct Row { let model: String; let color: NSColor; let value: String }
    init(title: String, average: Bool, rows: [Row], rowCount: Int, width: CGFloat) {
        var y: CGFloat = average ? 36 : 20
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: y + CGFloat(rowCount) * 16 - 4))
        label(title, 0, 0, width, weight: .semibold, color: WorkspaceStyle.text)
        if average { label(L("history.average"), 0, 20, width, 12, size: 10) }
        for row in rows.prefix(rowCount) {
            let amount = OVText.width(row.value, 10) + 6
            swatch(row.color, 0, y + 3, 6, 6, radius: 3)
            label(row.model, 14, y, width - amount - 18, 12, size: 10, color: WorkspaceStyle.text)
            label(row.value, width - amount, y, amount, 12, size: 10, color: WorkspaceStyle.text, align: .right)
            y += 16
        }
    }
    required init?(coder: NSCoder) { nil }
}

private extension UsageHistory {
    func position(of index: Int, width: CGFloat) -> CGFloat {
        CGFloat(index) / CGFloat(max(1, days.count - 1)) * width
    }
}

private func historyColor(_ series: HistorySeries) -> NSColor {
    let hue: Double
    switch series.client {
    case "codex": hue = 0.46
    case "claude": hue = 0.04
    case "devin-cli", "devin-desktop": hue = 0.60
    case "openclaw": hue = 0.76
    case "micode": hue = 0.92
    default:
        let hash = series.client.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
        hue = Double(hash) / 360
    }
    return NSColor(calibratedHue: hue, saturation: max(0.18, 0.63 - Double(series.shade % 5) * 0.1), brightness: 0.74 + Double(series.shade % 4) * 0.06, alpha: 1)
}

struct HistoryAxisScale {
    static let maxLabels = 4
    let intervals: Int
    let maximum: Double
    let labels: [String]

    init(paddedMaximum: Double, metric: UsageMetric, locale: Locale = Localization.locale) {
        let minimumStep: Double = metric == .tokens ? 1 : 0.01
        let niceMultipliers = [1.0, 2, 2.5, 5, 10]

        func niceStep(for target: Double) -> Double {
            let clamped = max(minimumStep, target)
            let magnitude = pow(10, floor(log10(clamped)))
            let multiplier = niceMultipliers.first { $0 * magnitude >= clamped } ?? 10
            return multiplier * magnitude
        }

        // Dynamically choose 2 or 3 intervals (3 or 4 labels total, including 0)
        // for the tightest nice ceiling above `paddedMaximum`.
        var bestIntervals = 3
        var bestStep = niceStep(for: paddedMaximum / 3.0)
        var bestMax = bestStep * Double(bestIntervals)
        if paddedMaximum > 0 {
            for candidateIntervals in [3, 2] {
                let step = niceStep(for: paddedMaximum / Double(candidateIntervals))
                let ceiling = step * Double(candidateIntervals)
                if ceiling < bestMax - 1e-12 {
                    bestIntervals = candidateIntervals
                    bestStep = step
                    bestMax = ceiling
                }
            }
        }
        intervals = bestIntervals
        maximum = bestMax

        // Keep one unit for the entire axis. Choose it only if each tick can
        // be shown exactly as an integer or half in that unit.
        let units = compactUsageUnits(locale: locale) + [(1, "")]
        let regularUnit = units.first { unit in
            let halves = 2 * bestStep / unit.divisor
            let rounded = halves.rounded()
            return rounded >= 1 && abs(halves - rounded) < 1e-9
        }
        let unit = regularUnit ?? (divisor: 0.01, suffix: "¢")
        let prefix = metric == .cost && regularUnit != nil ? "$" : ""
        let zero = prefix + "0" + (regularUnit == nil ? unit.suffix : "")
        let format = FloatingPointFormatStyle<Double>.number
            .precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))
        labels = (0...intervals).reversed().map { tick in
            guard tick > 0 else { return zero }
            return prefix + (Double(tick) * bestStep / unit.divisor).formatted(format) + unit.suffix
        }
    }
}
