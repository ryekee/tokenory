// [INPUT]: Aligned annual use for the current scope and per-device calendars.
// [OUTPUT]: Native activity calendar, per-day inspection, keyboard and VoiceOver navigation.
// [POS]: Overview annual panel. Only the weeks around changing dates are invalidated.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class UsageActivityView: OVSection {
    private let report: ActivityReport
    private let activity: UsageActivity
    private let grid: OVCalendarGrid
    private let panel = OVBox()
    private let details = OVBox()
    var selectDay: ((String) -> Void)?
    var changed: ((String?) -> Void)?

    init(width: CGFloat, report: ActivityReport, activity: UsageActivity, store: UsageStore,
         showsDeviceBreakdown: Bool, selected: String?) {
        self.report = report
        self.activity = activity
        grid = OVCalendarGrid(width: width - 36, activity: activity, store: store, devices: showsDeviceBreakdown)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 1))
        title("activity.title", glyph: .activityCalendar, note: L("activity.year"))
        label(LF("activity.days", activity.activeDays), width / 2, 0, width / 2, 20, align: .right)
        panel.surface = WorkspaceStyle.surface
        panel.canDrawSubviewsIntoLayer = true
        panel.bordered = true
        place(panel, 0, 36, width, 1)
        panel.place(grid, 18, 18, width - 36, ActivityCalendarLayout.height)
        grid.toggle = { [weak self] key in
            guard let self else { return }
            inspect(grid.inspected == key ? nil : key)
            changed?(grid.inspected)
        }
        let y = grid.frame.maxY + 18
        panel.label(Localization.dateRange(report.from, report.to), 18, y, width - 180, 14, size: 10)
        let right = width - 18 - OVText.width(L("activity.high"), 10)
        panel.label(L("activity.high"), right, y, width - 18 - right, 14, size: 10)
        for index in 0..<4 {
            panel.swatch(OVCalendarGrid.palette[index], right - CGFloat(4 - index) * 13, y + 2, 9, 9)
        }
        panel.label(L("activity.low"), right - 136, y, 80, 14, size: 10, align: .right)
        panel.place(details, 18, y + 32, width - 36, 0)
        inspect(selected)
    }
    required init?(coder: NSCoder) { nil }

    private func inspect(_ key: String?) {
        details.subviews = []
        details.frame.size.height = 0
        grid.inspected = key
        defer {
            panel.frame.size.height = details.frame.maxY
            frame.size.height = panel.frame.maxY
        }
        guard let day = activity.days.first(where: { $0.key == key }) else { return }
        let width = details.bounds.width
        details.separator(at: 0, inset: 0)
        details.label(day.label, 0, 18, width - 160, 22, size: 13, weight: .semibold, color: WorkspaceStyle.text)
            .setAccessibilityRole(.init(rawValue: "AXHeading"))
        let close = OVButton("") { [weak self] in self?.inspect(nil); self?.changed?(nil) }
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("activity.close_day"))
        close.setAccessibilityLabel(L("activity.close_day"))
        details.place(close, width - 22, 18, 22, 22)
        guard let summary = day.summary else {
            details.label(L("activity.no_day_usage"), 0, 50, width)
            details.frame.size.height = 84
            return
        }
        let open = OVButton(L("activity.open_day")) { [weak self] in self?.selectDay?(day.key) }
        open.sizeToFit()
        let openWidth = open.frame.width + 12
        details.place(open, width - openWidth - 28, 18, openWidth, 22)
        var metrics = [(L("usage.tokens"), compactTokens(day.tokens)),
                       (L(summary.costStatus == "partial" ? "cost.known" : "cost.estimate"), usd(day.cost))]
        if let requests = summary.requests { metrics.append((L("overview.requests"), requests.formatted(.number.locale(Localization.locale)))) }
        if let average = activity.averageActiveDayTokens {
            let multiple = (Double(day.tokens) / average).formatted(.number.precision(.fractionLength(0...2)).locale(Localization.locale))
            metrics.append((LF("activity.vs_average", multiple), ""))
        }
        var x: CGFloat = 0, y: CGFloat = 50
        for (name, value) in metrics {
            let w = OVText.width(name, 11), amount = OVText.width(value, 11)
            if x > 0 && x + w + amount + 4 > width { x = 0; y += 20 }
            details.label(name, x, y, w)
            details.label(value, x + w + 4, y, amount, color: WorkspaceStyle.text)
            x += w + amount + 26
        }
        let tools = report.modelDays.lazy.filter { $0.date == day.key }.reduce(into: [String: Int64]()) {
            $0[$1.client, default: 0] += $1.summary.tokens
        }.filter { $0.value > 0 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        x = 0
        if !tools.isEmpty { y += 26 }
        for tool in tools.prefix(3) {
            let text = clientName(tool.key) + " " + compactTokens(tool.value)
            let w = OVText.width(text, 11) + 18
            if x > 0 && x + w > width { x = 0; y += 20 }
            details.place(BrandIcon(name: tool.key, kind: .tool, size: 14), x, y, 14, 14)
            details.label(text, x + 18, y, w - 18)
            x += w + 18
        }
        details.frame.size.height = y + 34
    }
}

private final class OVCalendarButton: NSAccessibilityElement {
    var press: (() -> Void)?
    override func accessibilityPerformPress() -> Bool { press?(); return true }
}

private final class OVCalendarGrid: OVTrackingView {
    static let palette: [NSColor] = zip([0xa1dab4, 0x41b6c4, 0x2c7fb8, 0x253494] as [UInt32],
                                       [0x5965ae, 0x2c7fb8, 0x41b6c4, 0xa1dab4] as [UInt32]).map { light, dark in
        NSColor(name: nil) { appearance in NSColor(rgb: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) }
    }
    private let activity: UsageActivity
    private let store: UsageStore
    private let devices: Bool
    private let geometry: ActivityCalendarLayout
    private let positions: Range<Int>
    private let months: [Int: ActivityMonthLabelLayout.Label]
    private let maximum: Int64
    private let readoutWidth: CGFloat
    private let partial: Bool
    private let offset = ActivityCalendarLayout.weekdayWidth + ActivityCalendarLayout.weekdayGap
    private var hover: Int?
    private var keyboard: Int? { didSet { invalidate(oldValue); invalidate(keyboard) } }
    private var elements: [OVCalendarButton]?
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var from: [Int: CGFloat] = [:]
    private var weights: [Int: CGFloat] = [:]
    var toggle: ((String) -> Void)?
    var inspected: String? {
        didSet {
            for key in [oldValue, inspected].compactMap({ $0 }) {
                if let index = activity.days.firstIndex(where: { $0.key == key }) {
                    invalidate(index + positions.lowerBound)
                    elements?[index].setAccessibilitySelected(key == inspected)
                }
            }
        }
    }
    init(width: CGFloat, activity: UsageActivity, store: UsageStore, devices: Bool) {
        self.activity = activity
        self.store = store
        self.devices = devices
        let weeks = (activity.leadingDays + activity.days.count + 6) / 7
        positions = activity.leadingDays..<(activity.leadingDays + activity.days.count)
        geometry = ActivityCalendarLayout(width: width, weeks: weeks, dayPositions: positions)
        months = ActivityMonthLabelLayout.months(activity: activity, weeks: weeks, cell: geometry.cellWidth, columnGap: geometry.columnGap)
        maximum = activity.days.lazy.map(\.tokens).max() ?? 0
        partial = activity.days.contains { ($0.summary?.unpricedTokens ?? 0) > 0 }
        let names = devices ? [L("cloud.overview.total"), store.localDeviceName] + store.remoteActivityCalendars.keys.map(store.deviceName) : []
        readoutWidth = CursorTooltipLayout.summaryWidth(names: names, tokens: maximum, cost: activity.days.compactMap(\.cost).max(), partial: partial)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: ActivityCalendarLayout.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("activity.title"))
    }
    required init?(coder: NSCoder) { nil }

    override func accessibilityChildren() -> [Any]? {
        if elements == nil {
            let style = ActivityDay.labelStyle
            elements = activity.days.enumerated().map { index, day in
                let element = OVCalendarButton()
                element.setAccessibilityParent(self)
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(day.date.formatted(style))
                element.setAccessibilityValue(day.tokens.formatted() + " tokens")
                element.setAccessibilitySelected(day.key == inspected)
                element.press = { [weak self] in self?.toggle?(day.key) }
                let frame = geometry.cellFrame(at: index + positions.lowerBound).offsetBy(dx: offset, dy: 0)
                element.setAccessibilityFrameInParentSpace(frame)
                return element
            }
        }
        return elements
    }

    private func invalidate(_ p: Int?) {
        guard let p else { return }
        let cell = geometry.cellFrame(at: p).offsetBy(dx: offset, dy: 0)
        setNeedsDisplay(cell.insetBy(dx: -(geometry.cellWidth * 1.5 + geometry.columnGap), dy: -23))
    }
    private func focus(_ p: Int?) {
        guard hover != p else { return }
        invalidate(hover)
        hover = p
        invalidate(p)
        if reduceMotion || window == nil {
            link?.invalidate(); link = nil
            weights = p.map { [$0: 1] } ?? [:]
            return
        }
        start = CACurrentMediaTime()
        from = weights
        if link == nil {
            let next = displayLink(target: self, selector: #selector(tick))
            next.add(to: .main, forMode: .common)
            link = next
        }
    }
    @objc private func tick() {
        let t = min(1, (CACurrentMediaTime() - start) / 0.23)
        let fraction = t >= 1 ? 1 : 1 - (1 + 7 * t) * exp(-7 * t)
        weights = from.mapValues { $0 * (1 - fraction) }.filter { $0.value > 0.001 }
        if let hover { weights[hover, default: 0] += fraction }
        for key in from.keys { invalidate(key) }
        invalidate(hover)
        if t >= 1 || window == nil { link?.invalidate(); link = nil; from = [:] }
    }
    override func draw(_ dirtyRect: NSRect) {
        let symbols = Localization.reportingCalendar.veryShortWeekdaySymbols
        if dirtyRect.minX < offset {
            for row in stride(from: 0, to: 7, by: 2) {
                let rect = geometry.cellFrame(at: row)
                OVText.draw(symbols[(row + 1) % 7], rect: CGRect(x: 0, y: rect.midY - 6, width: 18, height: 12), size: 9, align: .center)
            }
        }
        if dirtyRect.minY < ActivityCalendarLayout.monthHeight {
            for (week, label) in months {
                let x = geometry.cellFrame(at: week * 7).minX + offset + label.offset
                OVText.draw(label.title, rect: CGRect(x: x, y: 2, width: 65, height: 14), size: 9)
            }
        }
        let stride = max(1, geometry.cellWidth + geometry.columnGap)
        let startWeek = max(0, Int((dirtyRect.minX - offset) / stride) - 1)
        let endWeek = min(geometry.weeks, Int((dirtyRect.maxX - offset) / stride) + 2)
        guard startWeek < endWeek else { return }
        for p in positions.clamped(to: (startWeek * 7)..<(endWeek * 7)) {
            let cell = geometry.cellFrame(at: p).offsetBy(dx: offset, dy: 0)
            guard cell.insetBy(dx: -geometry.horizontalExpansion, dy: -5).intersects(dirtyRect) else { continue }
            let day = activity.days[p - positions.lowerBound]
            var edges = ActivityCalendarCellInsets.zero
            for (target, weight) in weights {
                let delta = geometry.insets(at: p, selected: target)
                edges.top += delta.top * weight
                edges.bottom += delta.bottom * weight
                edges.leading += delta.leading * weight
                edges.trailing += delta.trailing * weight
            }
            let rect = edges.frame(in: cell)
            let shape = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            let level = min(3, Int(Double(day.tokens) / Double(max(1, maximum)) * 4))
            (day.tokens > 0 ? Self.palette[level] : NSColor.labelColor.withAlphaComponent(0.045)).setFill()
            shape.fill()
            let focus = weights[p] ?? 0
            if focus > 0 {
                let color = day.tokens > 0 ? WorkspaceStyle.chartHighlight : WorkspaceStyle.selection.withAlphaComponent(0.22)
                color.withAlphaComponent(color.alphaComponent * focus).setFill()
                shape.fill()
            }
            let selected = inspected == day.key || p == keyboard
            if selected || focus > 0 {
                let width: CGFloat = selected ? 2 : 1
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), xRadius: 2, yRadius: 2)
                path.lineWidth = width
                (p == keyboard ? NSColor.keyboardFocusIndicatorColor : WorkspaceStyle.selection).withAlphaComponent(selected ? 1 : focus).setStroke()
                path.stroke()
            }
        }
    }
    private func target(at point: CGPoint) -> Int? {
        geometry.position(at: CGPoint(x: point.x - offset, y: point.y), retaining: hover)
    }
    override func track(_ point: CGPoint) {
        guard let p = target(at: point) else { leave(); return }
        focus(p)
        let index = p - positions.lowerBound, day = activity.days[index]
        let mark = geometry.focusFrame(at: p).offsetBy(dx: offset, dy: 0)
        showTip(key: day.key, point: point, mark: inspected == day.key ? nil : mark, delay: HoverDwell<Int>.calendarDelay) { [weak self] in
            guard let self else { return nil }
            return UsageBucketReadout(title: day.label, summary: day.summary, tokens: day.tokens, cost: day.cost,
                                      rows: devices ? rows(for: day, at: index) : [], width: readoutWidth, reservesPendingLine: partial)
        }
    }
    override func leave() { focus(nil); super.leave() }
    override func mouseDown(with event: NSEvent) {
        guard let p = target(at: convert(event.locationInWindow, from: nil)) else { return }
        toggle?(activity.days[p - positions.lowerBound].key)
    }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        keyboard = NSEvent.modifierFlags.contains(.shift) ? positions.last : positions.first
        return true
    }
    override func resignFirstResponder() -> Bool { keyboard = nil; return true }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let current = keyboard, let first = positions.first, let last = positions.last else { super.keyDown(with: event); return }
        let delta: Int
        switch event.keyCode {
        case 48: delta = event.modifierFlags.contains(.shift) ? -1 : 1
        case 126: delta = -1
        case 125: delta = 1
        case 123: delta = -7
        case 124: delta = 7
        case 49, 36, 76:
            if !event.isARepeat { toggle?(activity.days[current - first].key) }
            return
        default: super.keyDown(with: event); return
        }
        if event.keyCode == 48 && !positions.contains(current + delta) {
            if delta < 0 { window?.selectPreviousKeyView(self) } else { window?.selectNextKeyView(self) }
            return
        }
        keyboard = min(last, max(first, current + delta))
    }
    private func rows(for day: ActivityDay, at index: Int) -> [OverviewDeviceRow] {
        // Device calendars use the same annual window, including empty days.
        func summary(_ calendar: UsageActivity?) -> UsageSummary? {
            guard let calendar, calendar.days.indices.contains(index), calendar.days[index].key == day.key else { return nil }
            return calendar.days[index].summary
        }
        let local = summary(store.cloudLocalActivityCalendar ?? store.activityCalendar)
        return [OverviewDeviceRow(id: "total", name: L("cloud.overview.total"), summary: day.summary),
                OverviewDeviceRow(id: "local", name: store.localDeviceName, summary: local)]
            + store.remoteActivityCalendars.map { id, calendar in
                OverviewDeviceRow(id: "remote:" + id, name: store.deviceName(id), summary: summary(calendar))
            }
    }

}

struct ActivityCalendarLayout {
    static let weekdayWidth: CGFloat = 18
    static let weekdayGap: CGFloat = 8
    static let monthHeight: CGFloat = 16
    static let cellHeight: CGFloat = 11
    static let rowGap: CGFloat = 4
    private static let expansionRatio: CGFloat = 0.4 // Six points on the iOS 15-point cell.
    static let verticalExpansion = cellHeight * expansionRatio
    private static let rowStride = cellHeight + rowGap
    private static let dayTop = monthHeight + rowGap + verticalExpansion
    static let height = dayTop + 7 * cellHeight + 6 * rowGap + verticalExpansion

    let weeks: Int
    let columnGap: CGFloat
    let cellWidth: CGFloat
    let plot: CGRect
    private let dayPositions: Range<Int>
    var horizontalExpansion: CGFloat { cellWidth * Self.expansionRatio }

    init(width: CGFloat, weeks: Int, dayPositions: Range<Int>? = nil) {
        self.weeks = weeks
        self.dayPositions = dayPositions ?? 0..<(weeks * 7)
        let gridWidth = max(0, width - Self.weekdayWidth - Self.weekdayGap)
        let columns = CGFloat(max(1, weeks))
        columnGap = min(Self.rowGap, gridWidth / columns * 0.25)
        cellWidth = (gridWidth - CGFloat(max(0, weeks - 1)) * columnGap) / (columns + 2 * Self.expansionRatio)
        let top = Self.dayTop - Self.verticalExpansion
        plot = CGRect(x: 0, y: top, width: gridWidth, height: Self.height - top)
    }

    func cellFrame(at position: Int) -> CGRect {
        CGRect(x: horizontalExpansion + CGFloat(position / 7) * (cellWidth + columnGap),
               y: Self.dayTop + CGFloat(position % 7) * Self.rowStride,
               width: cellWidth, height: Self.cellHeight)
    }

    func position(at point: CGPoint, retaining hovered: Int? = nil) -> Int? {
        guard cellWidth > 0, plot.contains(point) else { return nil }
        let hovered = hovered.flatMap { dayPositions.contains($0) ? $0 : nil }
        // Once expanded, the painted cell owns its new bounds. Crossing the original
        // edge must not make it shrink back beneath a pointer that is still over it.
        if let hovered, focusFrame(at: hovered).contains(point) { return hovered }
        let column = Int(floor((point.x - horizontalExpansion) / (cellWidth + columnGap)))
        let row = Int(floor((point.y - Self.dayTop) / Self.rowStride))
        guard (0..<weeks).contains(column), (0..<7).contains(row) else { return nil }
        let position = 7 * column + row
        guard dayPositions.contains(position) else { return nil }
        return insets(at: position, selected: hovered).frame(in: cellFrame(at: position)).contains(point) ? position : nil
    }

    func focusFrame(at position: Int) -> CGRect {
        insets(at: position, selected: position).frame(in: cellFrame(at: position))
    }

    func insets(at position: Int, selected: Int?) -> ActivityCalendarCellInsets {
        guard let selected else { return .zero }
        let column = position / 7 - selected / 7
        let row = position % 7 - selected % 7
        guard abs(column) <= 1, abs(row) <= 1 else { return .zero }
        if column == 0, row == 0 {
            return .init(top: -Self.verticalExpansion, leading: -horizontalExpansion,
                         bottom: -Self.verticalExpansion, trailing: -horizontalExpansion)
        }
        return .init(top: row == 1 ? Self.verticalExpansion : 0,
                     leading: column == 1 ? horizontalExpansion : 0,
                     bottom: row == -1 ? Self.verticalExpansion : 0,
                     trailing: column == -1 ? horizontalExpansion : 0)
    }
}

struct ActivityCalendarCellInsets: Equatable {
    var top: CGFloat
    var leading: CGFloat
    var bottom: CGFloat
    var trailing: CGFloat

    static let zero = Self(top: 0, leading: 0, bottom: 0, trailing: 0)

    func frame(in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + leading, y: rect.minY + top,
               width: rect.width - leading - trailing, height: rect.height - top - bottom)
    }
}

enum ActivityMonthLabelLayout {
    struct Candidate {
        let week: Int
        let title: String
        let width: CGFloat
        let partial: Bool
    }

    struct Label {
        let title: String
        let offset: CGFloat
    }

    static func months(activity: UsageActivity, weeks: Int, cell: CGFloat, columnGap: CGFloat) -> [Int: Label] {
        let calendar = Localization.reportingCalendar
        let formatter = DateFormatter()
        formatter.locale = Localization.locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        let font = NSFont.systemFont(ofSize: 9)
        let candidates = (0..<weeks).compactMap { week -> Candidate? in
            let index = week * 7 - activity.leadingDays
            guard let date = activity.days.indices.contains(index) ? activity.days[index].date : (week == 0 ? activity.days.first?.date : nil) else { return nil }
            let firstWeek = calendar.component(.day, from: date) <= 7
            guard week == 0 || firstWeek else { return nil }
            let title = formatter.string(from: date)
            let width = ceil((title as NSString).size(withAttributes: [.font: font]).width)
            return Candidate(week: week, title: title, width: width, partial: week == 0 && !firstWeek)
        }
        return resolve(candidates, weeks: weeks, cell: cell, columnGap: columnGap)
    }

    static func resolve(_ candidates: [Candidate], weeks: Int, cell: CGFloat, columnGap: CGFloat = ActivityCalendarLayout.rowGap) -> [Int: Label] {
        let stride = cell + columnGap
        let availableWidth = CGFloat(weeks) * stride - columnGap
        let gap: CGFloat = 4
        var placed: [(candidate: Candidate, x: CGFloat)] = []
        for candidate in candidates.filter({ !$0.partial }) {
            let x = max(0, min(CGFloat(candidate.week) * stride, availableWidth - candidate.width))
            guard x + candidate.width <= availableWidth,
                  placed.last.map({ x >= $0.x + $0.candidate.width + gap }) ?? true else { continue }
            placed.append((candidate, x))
        }
        if let partial = candidates.first(where: \.partial),
           partial.width <= availableWidth,
           placed.first.map({ partial.width + gap <= $0.x }) ?? true {
            placed.insert((partial, 0), at: 0)
        }
        return Dictionary(uniqueKeysWithValues: placed.map {
            ($0.candidate.week, Label(title: $0.candidate.title, offset: $0.x - CGFloat($0.candidate.week) * stride))
        })
    }
}
