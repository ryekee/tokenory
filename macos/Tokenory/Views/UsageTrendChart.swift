// [INPUT]: Selected device scope, its reporting time zone and daily or hourly usage buckets.
// [OUTPUT]: Dual-axis trend with full localized ticks, device legend where needed, hover and pinned readouts.
// [POS]: Under the summary readouts, which also serve as the series keys. The placeholder and pinned rows use the same base height.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
@MainActor
struct ChartInspection<Mark: Equatable & Sendable> {
    let hover = HoverDwell<Mark>()
    private(set) var pinned: Mark?
    var selection: Mark? { pinned ?? hover.target }

    mutating func togglePin(_ mark: Mark?) {
        pin(pinned == mark ? nil : mark)
    }

    mutating func pin(_ mark: Mark?) {
        hover.update(nil)
        pinned = mark
    }

    mutating func clear() { pin(nil) }
}

private extension UsageTrend {
    func point(containing date: Date) -> UsageTrendPoint? {
        guard let index = index(containing: date) else { return nil }
        return points[index]
    }
    func index(containing date: Date) -> Int? {
        // Daily data can skip inactive days. Locate the last bucket that has already begun.
        var low = 0, high = points.count
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].start <= date { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let point = points[low - 1]
        return !point.isFuture && date < point.start.addingTimeInterval(point.duration) ? low - 1 : nil
    }
}


final class UsageTrendChart: OVTrackingView {
    static let chartHeight: CGFloat = 220
    let trend: UsageTrend
    private let sources: [DeviceBuckets]
    private let timeZone: TimeZone
    private let filter: UsageFilter
    private let partial: Bool
    private lazy var readoutWidth = CursorTooltipLayout.summaryWidth(
        names: sources.isEmpty ? [] : [L("cloud.overview.total")] + sources.map(\.name),
        tokens: trend.points.compactMap(\.tokens).max() ?? 0, cost: trend.points.compactMap(\.cost).max(),
        partial: partial)
    private let marks: DashboardChartMarks.PlotView
    private let ticks: [(tokens: NSAttributedString, cost: NSAttributedString)]
    private let plot: CGRect
    private let tokenColor: NSColor
    private let active: Bool
    private var selected: Date?
    private var pinned: Date?
    private weak var details: OVBox?
    var pin: ((Date?) -> Void)?
    private var calendar: Calendar {
        var value = Localization.reportingCalendar
        value.timeZone = timeZone
        return value
    }
    override var acceptsFirstResponder: Bool { true }

    private struct DeviceBuckets {
        let id: String
        let name: String
        let values: [Date: UsageSummary]
    }
    private static func deviceBuckets(localReport: UsageReport, localName: @autoclosure () -> String, remoteReports: [String: UsageReport],
                                      deviceName: (String) -> String, hourly: Bool, timeZone: TimeZone) -> [DeviceBuckets] {
        guard !remoteReports.isEmpty else { return [] }
        let parser = ISO8601DateFormatter()
        func index(_ report: UsageReport) -> [Date: UsageSummary] {
            let groups = hourly ? report.hourly?.buckets ?? [] : report.daily
            return Dictionary(uniqueKeysWithValues: groups.compactMap { group in
                let date = hourly ? parser.date(from: group.key) : Localization.date(group.key, timeZone: timeZone)
                return date.map { ($0, group.summary) }
            })
        }
        return [DeviceBuckets(id: "local", name: localName(), values: index(localReport))]
            + remoteReports.map { id, report in
                DeviceBuckets(id: "remote:" + id, name: deviceName(id), values: index(report))
            }
    }

    private func hour(_ date: Date) -> String {
        Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                 locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone, calendar: calendar).format(date)
    }
    private func label(_ point: UsageTrendPoint, hourly: Bool) -> String {
        if hourly { return "\(hour(point.start))–\(hour(point.start.addingTimeInterval(point.duration)))" }
        return point.start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Localization.locale,
                                                      calendar: calendar, timeZone: calendar.timeZone))
    }
    init(width: CGFloat, report: UsageReport, local: UsageReport, remote: [String: UsageReport],
         scope: OverviewDeviceScope, timeZone: TimeZone, filter: UsageFilter, store: UsageStore,
         marks: DashboardChartMarks.PlotView, transition: DashboardPlotTransition, pinned: Date?, animate: Bool) {
        self.marks = marks
        self.filter = filter
        self.timeZone = timeZone
        trend = UsageTrend(report: report, filter: filter, timeZone: timeZone)
        sources = Self.deviceBuckets(localReport: local, localName: store.localDeviceName, remoteReports: remote,
                                     deviceName: store.deviceName, hourly: trend.hourly, timeZone: timeZone)
        partial = trend.points.contains { ($0.summary?.unpricedTokens ?? 0) > 0 }
        if case .remote = scope { tokenColor = WorkspaceStyle.otherDevices }
        else { tokenColor = WorkspaceStyle.localUsage }
        let ticks = Self.makeTicks(for: trend)
        self.ticks = ticks
        let left = max(48, ceil(ticks.map { $0.tokens.size().width }.max() ?? 0) + 8)
        let right = max(52, ceil(ticks.map { $0.cost.size().width }.max() ?? 0) + 8)
        let comparesDevices = remote.values.contains(where: \.hasOverviewUsage)
        let top: CGFloat = !comparesDevices && trend.unallocatedTokens == 0 ? 8 : 32
        plot = CGRect(x: left, y: top, width: max(width - left - right, 1), height: Self.chartHeight - top - 24)
        active = report.hourly?.buckets.isEmpty != true
        self.pinned = pinned
        self.selected = pinned
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: Self.chartHeight))
        if comparesDevices {
            legend([(L("cloud.overview.local"), WorkspaceStyle.localUsage, 8),
                    (L("cloud.overview.others"), WorkspaceStyle.otherDevices, 8)], trailing: width, y: 1)
        }
        if trend.unallocatedTokens > 0 {
            let count = compactTokens(trend.unallocatedTokens)
            let note = LF("usage.hourly_unallocated", count)
            let occupied = !comparesDevices ? 0 : OVText.width(L("cloud.overview.local"), 11)
                + OVText.width(L("cloud.overview.others"), 11) + 52
            let field = label(LF("overview.chart_excludes", count), 0, 0, width - occupied, 18)
            field.toolTip = note
            field.setAccessibilityHelp(note)
        }
        let range = DashboardDateSpan(from: filter.from, to: filter.to)
        let presence = DashboardPlotPresence(range: range, hasData: report.summary.recordCount > 0 && active)
        transition.commit(presence)
        place(marks, plot.minX, plot.minY, plot.width, plot.height)
        plotData(range: range, entrance: { transition.takeEntrance(presence) }, animate: animate && !reduceMotion)
        if !active, report.summary.recordCount > 0 {
            label(L("usage.no_hourly"), 0, plot.midY - 10, width, 20, size: 12, align: .center)
        }
        if let pinned { showPinned(pinned) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L(trend.hourly ? "usage.hourly" : "usage.trend") + ", " + L("usage.combined_chart"))
    }
    required init?(coder: NSCoder) { nil }

    private func x(_ date: Date) -> CGFloat {
        let span = max(1, trend.domain.upperBound.timeIntervalSince(trend.domain.lowerBound))
        return date.timeIntervalSince(trend.domain.lowerBound) * plot.width / span
    }
    // A short time range should not turn each column into a block covering most of the plot.
    private func columnWidth(_ point: UsageTrendPoint) -> CGFloat {
        let interval = 2 * (x(point.center) - x(point.start))
        return min(42, interval * (interval > 36 ? 0.48 : 0.6))
    }

    private func plotData(range: DashboardDateSpan, entrance: @escaping () -> Bool, animate: Bool) {
        var bars: [DashboardChartMarks.Bar] = []
        var lines: [[CGPoint]] = []
        var dots: [DashboardChartMarks.Dot] = []
        var lastSegment: Int?
        for point in trend.points {
            let mid = x(point.center)
            let barWidth = columnWidth(point)
            let left = mid - barWidth / 2
            let highlighted = selected == nil || point.id == selected
            let remote = point.isFuture ? 0 : sources.dropFirst().reduce(Int64(0)) { $0 + ($1.values[point.start]?.tokens ?? 0) }
            let local = max(0, (point.tokens ?? 0) - remote)
            let split = plot.height * (1 - Double(local) / trend.tokenMaximum)
            bars.append(.init(frame: CGRect(x: left, y: split, width: barWidth, height: max(0, plot.height - split)),
                              emphasized: highlighted, continuesAbove: remote > 0))
            if !sources.isEmpty {
                let top = plot.height * (1 - Double(point.tokens ?? 0) / trend.tokenMaximum)
                bars.append(.init(frame: CGRect(x: left, y: top, width: barWidth, height: max(0, split - top)), emphasized: highlighted, otherDevice: true))
            }
            guard trend.hasPricedUsage, let cost = point.cost else { continue }
            if lastSegment != point.costSegment {
                lines.append([])
                lastSegment = point.costSegment
            }
            let center = CGPoint(x: mid, y: plot.height * (1 - cost / trend.costMaximum))
            lines[lines.count - 1].append(center)
            if (trend.hourly || trend.points.count <= 7) && (cost > 0 || (point.tokens ?? 0) > 0) {
                dots.append(.init(center: center, diameter: 5))
            }
        }
        marks.update(DashboardChartMarks(bars: bars, series: lines, dots: dots, frameSize: plot.size,
                                         range: range, animateRangeChanges: animate, takeEntrance: entrance,
                                         barColor: tokenColor, lineColor: WorkspaceStyle.costColor,
                                         otherDeviceColor: WorkspaceStyle.otherDevices))
        updateFocus()
    }

    // The data marks already have their own layers. Cache only axis text and
    // geometry so an empty plot does not require a second Retina bitmap.
    struct AxisLabel {
        let text: NSAttributedString
        let rect: CGRect
    }

    // The widest tick is not necessarily the largest value: 11.25M takes more space than 15M.
    private static func makeTicks(for trend: UsageTrend) -> [(tokens: NSAttributedString, cost: NSAttributedString)] {
        (0...4).map { tick in
            let fraction = Double(tick) * 0.25
            let tokens = compactTokens(Int64((fraction * trend.tokenMaximum).rounded()))
            let price = trend.hasPricedUsage ? usd(fraction * trend.costMaximum) : "—"
            return (OVText.label(tokens, align: .right), OVText.label(price, align: .right))
        }
    }

    private(set) lazy var axisLabels = makeAxisLabels()
    private func makeAxisLabels() -> [AxisLabel] {
        var labels: [AxisLabel] = []
        for (index, tick) in ticks.enumerated() {
            let fraction = Double(index) * 0.25
            let y = plot.maxY - fraction * plot.height
            labels.append(AxisLabel(text: tick.tokens,
                                    rect: CGRect(x: 0, y: y - 6, width: plot.minX - 5, height: 15)))
            labels.append(AxisLabel(text: tick.cost,
                                    rect: CGRect(x: plot.maxX + 5, y: y - 6, width: bounds.width - plot.maxX - 5, height: 15)))
        }
        let format = Date.FormatStyle(locale: Localization.locale, calendar: calendar, timeZone: timeZone).month(.abbreviated).day()
        var previous: CGFloat = -1
        for point in trend.axisPoints {
            let text = trend.hourly ? hour(point.start) : point.start.formatted(format)
            let label = OVText.label(text, align: .center)
            let width = ceil(label.size().width) + 2
            let left = plot.minX + x(point.center) - width / 2
            if left > previous {
                labels.append(AxisLabel(text: label,
                                        rect: CGRect(x: left, y: plot.maxY + 4, width: width, height: 16)))
                previous = left + width + 3
            }
        }
        return labels
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for tick in 0...4 {
            let y = plot.maxY - CGFloat(tick) * 0.25 * plot.height
            guard dirtyRect.minY <= y + 1, dirtyRect.maxY >= y - 1 else { continue }
            OVText.line(from: CGPoint(x: plot.minX, y: y), to: CGPoint(x: plot.maxX, y: y),
                        color: NSColor.secondaryLabelColor.withAlphaComponent(tick == 0 ? 0.32 : 0.16))
        }
        for label in axisLabels where dirtyRect.intersects(label.rect) {
            label.text.draw(in: label.rect)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        let frame = convert(plot, to: nil)
        return trend.points.filter { !$0.isFuture }.map { point in
            let desc = label(point, hourly: trend.hourly) + ", " + (point.tokens ?? 0).formatted() + " Tokens, " + usd(point.cost)
            let location = CGRect(x: frame.minX + x(point.start), y: frame.minY,
                                  width: max(1, 2 * (x(point.center) - x(point.start))), height: plot.height)
            return overviewAccessibilityText(frame: window?.convertToScreen(location) ?? .zero, label: desc, parent: self)
        }
    }
    private func readout(_ point: UsageTrendPoint) -> NSView {
        let rows = sources.isEmpty ? [] : [OverviewDeviceRow(id: "total", name: L("cloud.overview.total"), summary: point.summary)]
            + sources.map { OverviewDeviceRow(id: $0.id, name: $0.name, summary: $0.values[point.start]) }
        return UsageBucketReadout(title: label(point, hourly: trend.hourly), summary: point.summary, tokens: point.tokens ?? 0,
                                  cost: point.cost, rows: rows, width: readoutWidth, reservesPendingLine: partial)
    }

    private func at(_ location: CGPoint) -> UsageTrendPoint? {
        guard active, plot.contains(location) else { return nil }
        let date = trend.domain.lowerBound.addingTimeInterval(
            (location.x - plot.minX) / plot.width * trend.domain.upperBound.timeIntervalSince(trend.domain.lowerBound))
        return trend.point(containing: date)
    }
    private func updateFocus() {
        let index = selected.flatMap { trend.index(containing: $0) }
        let item = index.map { trend.points[$0] }
        let dot = item.flatMap { point -> CGPoint? in
            guard let cost = point.cost, trend.hasPricedUsage else { return nil }
            return CGPoint(x: x(point.center), y: plot.height * (1 - cost / trend.costMaximum))
        }
        marks.focus(index: index, columns: sources.isEmpty ? 1 : 2, x: item.map { x($0.center) }, dot: dot, pinned: pinned != nil)
    }
    override func track(_ point: CGPoint) {
        guard pinned == nil, let item = at(point) else { leave(); return }
        if item.id != selected { selected = item.id; updateFocus() }
        let width = columnWidth(item)
        let mark = CGRect(x: plot.minX + x(item.center) - width / 2, y: plot.minY, width: width, height: plot.height)
        showTip(key: String(item.id.timeIntervalSinceReferenceDate), point: point, mark: mark) { [weak self] in self?.readout(item) }
    }
    override func leave() {
        super.leave()
        if selected != pinned { selected = pinned; updateFocus() }
    }
    private func showPinned(_ id: Date?) {
        clearTip()
        details?.removeFromSuperview()
        let point = id.flatMap { trend.point(containing: $0) }
        pinned = point?.id
        selected = pinned
        updateFocus()
        if let point {
            let container = OVBox(frame: CGRect(x: 0, y: Self.chartHeight + 8, width: bounds.width, height: 0))
            container.pinnedReading(readout(point), y: 0) { [weak self] in self?.showPinned(nil) }
            details = container
            frame.size.height = container.frame.maxY
            addSubview(container)
            if window != nil { UI.fade(container, duration: DashboardMotion.disclosureDuration) }
        } else {
            frame.size.height = Self.chartHeight
        }
        pin?(pinned)
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard plot.contains(p) else { return }
        window?.makeFirstResponder(self)
        let id = at(p)?.id
        showPinned(id == pinned ? nil : id)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53 where selected != nil: showPinned(nil)
        case 123, 124:
            let points = trend.points.filter { !$0.isFuture }
            guard !points.isEmpty else { return }
            let delta = event.keyCode == 123 ? -1 : 1
            let current = points.firstIndex { $0.id == selected } ?? (delta == 1 ? -1 : points.count)
            showPinned(points[max(0, min(points.count - 1, current + delta))].id)
        default: super.keyDown(with: event)
        }
    }
}

extension OVBox {
    func pinnedReading(_ view: NSView, y: CGFloat, clear: @escaping () -> Void) {
        separator(at: y, inset: 0)
        let pin = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil) ?? NSImage())
        pin.contentTintColor = WorkspaceStyle.selection
        place(pin, 0, y + 10, 16, 16)
        place(view, 24, y + 10, min(view.frame.width, bounds.width - 56), view.frame.height)
        let close = OVButton("×", action: clear)
        close.setAccessibilityLabel(L("overview.clear_chart_selection"))
        close.font = .systemFont(ofSize: 16)
        place(close, bounds.width - 22, y + 8, 22, 22)
        frame.size.height = y + 10 + view.frame.height
    }
}

final class UsageBucketReadout: OVBox {
    init(title: String, summary: UsageSummary?, tokens: Int64, cost: Double?, rows: [OverviewDeviceRow], width: CGFloat, reservesPendingLine: Bool) {
        let count = rows.isEmpty ? 2 : rows.count + 1
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: CGFloat(1 + count + (reservesPendingLine ? 1 : 0)) * 18 - 2))
        label(title, 0, 0, width, weight: .semibold, color: WorkspaceStyle.text)
        if rows.isEmpty {
            for (index, row) in [("Tokens", tokens.formatted(.number.locale(Localization.locale))),
                                  (L(summary?.costStatus == "partial" ? "cost.known" : "cost.estimate"), usd(cost))].enumerated() {
                let y = CGFloat(index + 1) * 18
                label(row.0, 0, y, OVText.width(row.0, 11))
                label(row.1, 0, y, width, color: WorkspaceStyle.text, align: .right)
            }
        } else {
            let sorted = OverviewDeviceReadout(rows: rows).rows
            let tokenWidth = max(42, sorted.map { CursorTooltipLayout.textWidth($0.tokens) }.max() ?? 0)
            let costWidth = max(32, sorted.map { CursorTooltipLayout.textWidth($0.cost) }.max() ?? 0)
            for i in 0...sorted.count {
                let row = i == 0 ? nil : sorted[i - 1]
                let y = CGFloat(i + 1) * 18
                let weight: NSFont.Weight = i == 1 ? .semibold : .regular
                label(row?.name ?? "", 0, y, width - tokenWidth - costWidth - 18, weight: weight)
                label(row?.tokens ?? "Tokens", width - tokenWidth - costWidth - 9, y, tokenWidth, weight: weight, align: .right)
                label(row?.cost ?? "USD", width - costWidth, y, costWidth, weight: weight, align: .right)
            }
        }
        if reservesPendingLine, let pending = summary?.unpricedTokens, pending > 0 {
            label(LF("usage.unpriced", compactTokens(pending)), 0, frame.height - 16, width)
        }
    }
    required init?(coder: NSCoder) { nil }
}
