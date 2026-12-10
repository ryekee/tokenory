// [INPUT]: Annual effective-ledger days and timestamp-qualified hour totals.
// [OUTPUT]: Native weekday and hour charts with immediate emphasis and delayed readouts.
// [POS]: Independent overview panel. Daily-only imports remain unallocated by hour.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

final class UsageHabitsView: OVSection {
    static func height(report: ActivityReport, activity: UsageActivity, horizontal: Bool) -> CGFloat {
        var result: CGFloat = 36 + 18 + 13 + 125
        if activity.topWeekday != nil { result += 70 }
        if let hourly = report.hourly, !horizontal { result += hourly.buckets.isEmpty ? 30 : 121 }
        return result
    }

    init(width: CGFloat, report: ActivityReport, activity: UsageActivity, horizontal: Bool) {
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 1))
        title("habits.title", glyph: .usageHabits, note: L("activity.year"), trailing: true)
        let panel = card(0, 36, width, 1)
        var y: CGFloat = 18
        let column = (width - 60) / 2
        let calendar = Localization.reportingCalendar
        if let peak = activity.peak, let weekday = activity.topWeekday {
            let total = activity.weekdayTokens.reduce(0, +)
            let tokens = activity.weekdayTokens[weekday]
            let share = (Double(tokens) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
            panel.label(L("activity.weekday"), 18, y, column)
            panel.label(calendar.weekdaySymbols[(weekday + 1) % 7], 18, y + 19, column, 20, size: 15, weight: .medium, color: WorkspaceStyle.text)
            panel.label(compactTokens(tokens) + " Tokens · " + LF("habits.share", share), 18, y + 42, column)
            let x = 42 + column
            panel.label(L("activity.peak"), x, y, column)
            let peakField = NSTextField(labelWithString: "")
            peakField.lineBreakMode = .byTruncatingTail
            peakField.maximumNumberOfLines = 1
            peakField.cell?.usesSingleLineMode = true
            let peakText = NSMutableAttributedString(string: compactTokens(peak.tokens), attributes: [
                .font: DisplayNumberFont.native(size: 15), .foregroundColor: WorkspaceStyle.text,
            ])
            peakText.append(NSAttributedString(string: " Tokens", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: WorkspaceStyle.subtext,
            ]))
            peakField.attributedStringValue = peakText
            let peakHeight = peakField.intrinsicContentSize.height
            panel.place(peakField, x - 2, round(y + 19 + (20 - peakHeight) / 2), column + 4, peakHeight)
            panel.label(Localization.day(peak.key) + " · " + usd(peak.cost), x, y + 42, column)
            y += 70
        }
        panel.separator(at: y)
        y += 13
        let split = horizontal && report.hourly != nil
        let w = split ? column : width - 36
        panel.place(HabitsDistribution(title: L("habits.weekdays"), values: [6, 0, 1, 2, 3, 4, 5].map { activity.weekdayTokens[$0] },
                    labels: calendar.veryShortWeekdaySymbols, fullLabels: calendar.weekdaySymbols), 18, y, w, 107)
        if let hourly = report.hourly {
            let x = split ? column + 42 : 18
            let otherY = split ? y : y + 121
            if hourly.buckets.isEmpty {
                panel.label(L("usage.no_hourly"), x, otherY, w)
                if !split { y += 30 }
            } else {
                let lookup = Dictionary(uniqueKeysWithValues: hourly.buckets.map { ($0.key, $0.summary.tokens) })
                let labels = (0..<24).map { String(format: "%02d", $0) }
                panel.place(HabitsDistribution(title: L("habits.hours"), values: labels.map { lookup[$0, default: 0] },
                           labels: labels, fullLabels: (0..<24).map { String(format: "%02d:00–%02d:00", $0, $0 + 1) }), x, otherY, w, 107)
                if !split { y += 121 }
            }
        }
        panel.frame.size.height = y + 125
        frame.size.height = panel.frame.maxY
    }
    required init?(coder: NSCoder) { nil }
}

final class HabitsDistribution: OVTrackingView {
    private let heading: String
    private let values: [Int64]
    private let labels: [String]
    private let fullLabels: [String]
    private let hover: HoverDwell<Int>
    private let peak: Int64
    private var plot: CGRect { CGRect(x: 0, y: 22, width: bounds.width, height: max(0, bounds.height - 38)) }
    private var step: CGFloat { bounds.width / CGFloat(max(1, values.count)) }

    init(title: String, values: [Int64], labels: [String], fullLabels: [String], hover: HoverDwell<Int> = .init()) {
        heading = title
        self.values = values
        self.labels = labels
        self.fullLabels = fullLabels
        self.hover = hover
        peak = values.max() ?? 0
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        setAccessibilityValue(zip(fullLabels, values).map { "\($0.0) \($0.1.formatted(.number.locale(Localization.locale))) tokens" }.joined(separator: ", "))
        observeHover()
    }
    required init?(coder: NSCoder) { nil }
    private func observeHover() {
        withObservationTracking { _ = hover.target } onChange: { [weak self] in
            Task { @MainActor in
                self?.needsDisplay = true
                self?.observeHover()
            }
        }
    }
    private let bitmap = OVChartBitmap()
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if hover.target != nil { drawMarks(); return }
        bitmap.draw(in: self) { drawMarks() }
    }
    private func drawMarks() {
        OVText.draw(heading, rect: CGRect(x: 0, y: 0, width: bounds.width, height: 16), size: 11)
        let target = hover.target
        let base = WorkspaceStyle.localUsage
        let highlight = base.blended(withFraction: 0.22, of: .white) ?? base
        for index in values.indices {
            let height = plot.height * CGFloat(values[index]) / CGFloat(max(1, peak))
            let rect = CGRect(x: step * (CGFloat(index) + 0.14), y: plot.maxY - height, width: step * 0.72, height: height)
            let opacity: CGFloat = (values[index] == peak ? 1 : 0.35) * (target == nil ? 1 : 0.6)
            (index == target ? highlight : base.withAlphaComponent(opacity)).setFill()
            if height > 0 { NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill() }
            if labels.indices.contains(index), step >= 12 || index.isMultiple(of: 2) {
                OVText.draw(labels[index], rect: CGRect(x: rect.midX - 9, y: plot.maxY + 4, width: 18, height: 12), size: 9, align: .center)
            }
        }
    }
    override func track(_ point: CGPoint) {
        guard plot.contains(point), step > 0 else { leave(); return }
        let index = Int(point.x / step)
        guard values.indices.contains(index) else { leave(); return }
        hover.update(index)
        let area = CGRect(x: CGFloat(index) * step, y: plot.minY, width: step, height: plot.height)
        showTip(key: String(index), point: point, mark: area) { [weak self] in
            guard let self else { return nil }
            let width = max(87, OVText.width(peak.formatted(.number.locale(Localization.locale)), 11) + 51)
            let box = OVBox(frame: CGRect(x: 0, y: 0, width: width, height: 36))
            box.label(fullLabels[index], 0, 0, width, weight: .medium, color: WorkspaceStyle.text)
            box.label("Tokens", 0, 20, 45)
            box.label(values[index].formatted(.number.locale(Localization.locale)), 45, 20, width - 45, color: WorkspaceStyle.text, align: .right)
            return box
        }
    }
    override func leave() { hover.reset(); super.leave() }
}
