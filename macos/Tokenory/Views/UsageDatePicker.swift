// [INPUT]: A localized reporting calendar and a copy of the selected date range.
// [OUTPUT]: A two-month range editor with instant presets and the shared cancel/apply actions.
// [POS]: Native toolbar presentation. Only applying writes a custom range to the store.
import AppKit

final class UsageDatePicker: ActionButton {
    private let store: UsageStore
    init(store: UsageStore) {
        self.store = store
        super.init("", action: {})
        invoke = { [weak self] in self?.showCalendar() }
        image = UI.line(.calendar)
        imagePosition = .imageLeading
        setAccessibilityLabel(L("field.date"))
        refresh()
    }
    func refresh() {
        if store.dateRange == .custom, let from = store.filter.from, let to = store.filter.to {
            title = Localization.dateRange(from, to)
        } else {
            title = store.dateRange.title
        }
        setAccessibilityValue(title)
    }
    private func showCalendar() {
        let calendar = DateRangePopover(store: store) { [weak self] in self?.popup?.close() }
        present(calendar, size: calendar.frame.size)
    }
}

private final class CalendarDayButton: ActionButton {
    enum RangeBand { case none, full, trailingHalf, leadingHalf }
    var highlight: CGFloat = 0
    var rangeBand: RangeBand = .none
    var endpoint = false
    var today = false
    var hovered = false
    var hover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?

    override init(_ label: String, action: @escaping () -> Void) {
        super.init(label, action: action)
        hoverBackground = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let next = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        hover(true)
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        hover(false)
    }
    override func draw(_ dirtyRect: NSRect) {
        if highlight > 0 {
            WorkspaceStyle.selection.withAlphaComponent(highlight).setFill()
            switch rangeBand {
            case .none: break
            case .full:
                bounds.fill()
            case .trailingHalf:
                NSRect(x: bounds.midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height).fill()
            case .leadingHalf:
                NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width / 2, height: bounds.height).fill()
            }
        }
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: (bounds.width - 30) / 2, dy: 0.5), xRadius: 6, yRadius: 6)
        if endpoint || hovered {
            (endpoint ? WorkspaceStyle.selection : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
            pill.fill()
        }
        if today && !endpoint {
            WorkspaceStyle.selection.setStroke()
            pill.stroke()
        }
        super.draw(dirtyRect)
    }
}

private final class DateRangePopover: TopView {
    private var draft: DateRangeDraft
    private let store: UsageStore
    private let close: () -> Void
    private let range = UI.label("", 12, .regular, .secondaryLabelColor)
    private var days = [Date: CalendarDayButton]()
    private var hovering: Date?
    private var presets = [UsageDateRange: ChoiceRow]()
    private let months = TopView()

    init(store: UsageStore, close: @escaping () -> Void) {
        self.store = store
        self.close = close
        draft = DateRangeDraft(filter: store.filter, selectedRange: store.dateRange)
        super.init(frame: NSRect(x: 0, y: 0, width: 660, height: 370))
        for (index, preset) in UsageDateRange.allCases.filter({ $0 != .custom }).enumerated() {
            let button = ChoiceRow(preset.title, selected: draft.selectedRange == preset) { [weak self] in
                self?.close()
                store.selectDateRange(preset)
            }
            button.frame = NSRect(x: 18, y: 54 + index * 35, width: 115, height: 32)
            presets[preset] = button
            addSubview(button)
        }
        let divider = UI.rule()
        divider.frame = NSRect(x: 148, y: 18, width: 1, height: 275)
        addSubview(divider)
        let previous = UI.icon("chevron.left", L("calendar.previous_month")) { [weak self] in self?.shift(-1) }
        let next = UI.icon("chevron.right", L("calendar.next_month")) { [weak self] in self?.shift(1) }
        let heading = UI.label(L("range.custom"), 13, .semibold)
        heading.alignment = .center
        for (v, x, w) in [(previous as NSView, 166, 26), (heading, 198, 408), (next, 616, 26)] {
            v.frame = NSRect(x: x, y: 16, width: w, height: 26)
            addSubview(v)
        }
        months.frame = NSRect(x: 166, y: 48, width: 476, height: 250)
        addSubview(months)
        let line = UI.rule()
        line.frame = NSRect(x: 18, y: 313, width: 624, height: 1)
        addSubview(line)
        let cancel = ActionButton.command(L("action.cancel"), action: close)
        cancel.keyEquivalent = "\u{1b}"
        let apply = ActionButton.command(L("action.apply"), prominent: true) { [weak self] in
            guard let self else { return }
            self.close()
            store.selectCustomDateRange(self.draft.start...self.draft.end)
        }
        apply.keyEquivalent = "\r"
        let footer = UI.row([range, UI.gap(), cancel, apply], gap: WorkspaceLayout.related)
        footer.frame = NSRect(x: 18, y: 326, width: 624, height: 28)
        addSubview(footer)
        shift(0)
    }
    private func shift(_ step: Int) {
        if step != 0 { draft.moveMonth(step) }
        days.removeAll()
        months.subviews = []
        hovering = nil
        for (offset, month) in [draft.firstMonth, draft.secondMonth].enumerated() {
            let x = CGFloat(offset) * 247
            let title = UI.label(month.label, 12, .medium)
            title.alignment = .center
            title.frame = NSRect(x: x, y: 0, width: 229, height: 24)
            months.addSubview(title)
            for (i, label) in draft.weekdays.enumerated() {
                let day = UI.label(label, 11, .regular, .secondaryLabelColor)
                day.alignment = .center
                day.frame = NSRect(x: x + CGFloat(i) * 32.7, y: 29, width: 32.7, height: 18)
                months.addSubview(day)
            }
            for (index, cell) in month.cells.enumerated() {
                guard let cell else { continue }
                let button = CalendarDayButton(String(cell.number)) { [weak self] in
                    self?.draft.selectDay(cell.date)
                    self?.refresh()
                }
                button.today = draft.calendar.isDateInToday(cell.date)
                button.isBordered = false
                button.font = .monospacedDigitSystemFont(ofSize: 12, weight: button.today ? .bold : .regular)
                button.frame = NSRect(
                    x: x + CGFloat(index % 7) * 32.7, y: 53 + CGFloat(index / 7) * 33, width: 32.7, height: 30)
                button.setAccessibilityLabel(cell.label)
                button.hover = { [weak self] active in
                    self?.hovering = active ? cell.date : nil
                    self?.refresh()
                }
                months.addSubview(button)
                days[cell.date] = button
            }
        }
        refresh()
    }
    private func refresh() {
        range.stringValue = draft.rangeLabel
        for (key, preset) in presets {
            preset.subviews.compactMap { $0 as? DesktopLineSymbol }.forEach { $0.isHidden = key != draft.selectedRange }
        }
        for (date, view) in days {
            let previewRange: ClosedRange<Date>? =
                draft.isChoosingSecondDay ? hovering.map { min(draft.start, $0)...max(draft.start, $0) } : nil
            let included = (draft.start...draft.end).contains(date)
            let preview = previewRange?.contains(date) == true
            view.highlight = included ? 0.12 : preview ? 0.07 : 0
            let activeRange = included ? (draft.start...draft.end) : previewRange
            if let activeRange, activeRange.lowerBound < activeRange.upperBound, activeRange.contains(date) {
                if date == activeRange.lowerBound {
                    view.rangeBand = .trailingHalf
                } else if date == activeRange.upperBound {
                    view.rangeBand = .leadingHalf
                } else {
                    view.rangeBand = .full
                }
            } else {
                view.rangeBand = .none
            }
            view.endpoint = date == draft.start || date == draft.end
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let weight: NSFont.Weight = (view.today || view.endpoint) ? .semibold : .regular
            let color: NSColor = view.endpoint ? WorkspaceStyle.onSelection : .labelColor
            view.attributedTitle = NSAttributedString(
                string: view.title,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: weight),
                    .foregroundColor: color,
                    .paragraphStyle: style,
                ])
            view.setAccessibilityValue(included ? 1 : 0)
            view.needsDisplay = true
        }
    }
}

struct DateRangeDraft: Identifiable {
    let id = UUID()
    private(set) var selectedRange: UsageDateRange
    let calendar: Calendar
    let weekdays: [String]
    private(set) var start: Date
    private(set) var end: Date
    private(set) var isChoosingSecondDay = false
    fileprivate var firstMonth: CalendarMonth
    fileprivate var secondMonth: CalendarMonth
    private let dayFormatter: DateFormatter
    private let monthFormatter: DateFormatter
    private let rangeFormatter: DateIntervalFormatter

    init(filter: UsageFilter, selectedRange: UsageDateRange) {
        let calendar = Localization.reportingCalendar
        self.calendar = calendar
        self.selectedRange = selectedRange
        let weekdaySymbols = calendar.veryShortStandaloneWeekdaySymbols
        weekdays = weekdaySymbols.indices.map { weekdaySymbols[(calendar.firstWeekday - 1 + $0) % 7] }

        let finish = filter.to.flatMap(Localization.date) ?? calendar.startOfDay(for: .now)
        let start = filter.from.flatMap(Localization.date) ?? calendar.date(byAdding: .day, value: -29, to: finish)!
        self.start = calendar.startOfDay(for: start)
        end = calendar.startOfDay(for: finish)

        let dayFormatter = DateFormatter()
        dayFormatter.locale = calendar.locale
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateStyle = .medium
        self.dayFormatter = dayFormatter

        let monthFormatter = DateFormatter()
        monthFormatter.locale = calendar.locale
        monthFormatter.timeZone = calendar.timeZone
        monthFormatter.setLocalizedDateFormatFromTemplate("yMMMM")
        self.monthFormatter = monthFormatter

        rangeFormatter = DateIntervalFormatter()
        rangeFormatter.locale = calendar.locale
        rangeFormatter.timeZone = calendar.timeZone
        rangeFormatter.dateStyle = .medium
        rangeFormatter.timeStyle = .none

        let first = calendar.dateInterval(of: .month, for: start)!.start
        firstMonth = CalendarMonth(
            first: first, calendar: calendar, monthFormatter: monthFormatter, dayFormatter: dayFormatter)
        let next = calendar.date(byAdding: .month, value: 1, to: first)!
        secondMonth = CalendarMonth(
            first: next, calendar: calendar, monthFormatter: monthFormatter, dayFormatter: dayFormatter)
    }

    var rangeLabel: String { rangeFormatter.string(from: start, to: end) }

    mutating func moveMonth(_ delta: Int) {
        if delta < 0 {
            let date = calendar.date(byAdding: .month, value: -1, to: firstMonth.first)!
            secondMonth = firstMonth
            firstMonth = CalendarMonth(
                first: date, calendar: calendar, monthFormatter: monthFormatter, dayFormatter: dayFormatter)
        } else {
            let date = calendar.date(byAdding: .month, value: 1, to: secondMonth.first)!
            firstMonth = secondMonth
            secondMonth = CalendarMonth(
                first: date, calendar: calendar, monthFormatter: monthFormatter, dayFormatter: dayFormatter)
        }
    }

    mutating func selectDay(_ date: Date) {
        selectedRange = .custom
        if isChoosingSecondDay {
            end = max(start, date)
            start = min(start, date)
        } else {
            start = date
            end = date
        }
        isChoosingSecondDay.toggle()
    }
}

private struct CalendarMonth {
    struct Day {
        let date: Date
        let number: Int
        let label: String
    }

    let first: Date
    let label: String
    let cells: [Day?]

    init(first: Date, calendar: Calendar, monthFormatter: DateFormatter, dayFormatter: DateFormatter) {
        self.first = calendar.dateInterval(of: .month, for: first)!.start
        label = monthFormatter.string(from: first)
        let leading = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first)!.count
        cells = (0..<42).map { cell in
            let offset = cell - leading
            guard (0..<count).contains(offset) else { return nil }
            let date = calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: first)!)
            return Day(date: date, number: offset + 1, label: dayFormatter.string(from: date))
        }
    }
}
