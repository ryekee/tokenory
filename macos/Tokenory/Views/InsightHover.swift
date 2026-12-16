// [INPUT]: A card explanation, exact shape geometry and per-mark readings.
// [OUTPUT]: Solid marks, dashed bars and a cached forecast area with immediate focus and on-demand date readings for hover and VoiceOver.
// [POS]: Insight cards and local work-time distribution share this renderer.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

struct InsightReading: Equatable, Sendable {
    let title: String
    let value: String
    var markID: String? = nil
    var plotX: ClosedRange<CGFloat>? = nil
    var key: String { markID ?? title }
}

final class InsightTooltipReadout: OVBox {
    init(reading: InsightReading) {
        let width = min(236, max(OVText.width(reading.title, 11, weight: .semibold), OVText.width(reading.value, 11)) + 6)
        let field = NSTextField(wrappingLabelWithString: reading.value)
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.textColor = WorkspaceStyle.text
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = width
        let height = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 2048)).height ?? 16)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height + 20))
        label(reading.title, 0, 0, width, weight: .semibold, color: WorkspaceStyle.text)
        place(field, 0, 20, width, height)
    }
    required init?(coder: NSCoder) { nil }
}

class OVInsightSurface: OVTrackingView {
    private struct Mark {
        let rect: CGRect
        let radius: CGFloat
        let color: NSColor
        let key: String?
        let reading: (() -> InsightReading)?
        let hit: CGRect
        let group: String?
        let dashed: Bool

        func matches(_ focus: String?) -> Bool {
            guard let focus else { return false }
            return key == focus || group == focus
        }
    }
    private var marks: [Mark] = []
    private var forecast: (line: NSBezierPath, area: NSBezierPath)?
    var explanation: InsightReading?
    var focused: String? {
        didSet {
            guard focused != oldValue else { return }
            for mark in marks where mark.matches(focused) || mark.matches(oldValue) {
                let margin: CGFloat = forecast == nil ? 1 : 4
                setNeedsDisplay(mark.rect.insetBy(dx: -margin, dy: -margin))
            }
        }
    }
    var chartTitle: String?
    var dashedAverage: CGRect?
    var averageReading: String?
    var ignore: CGRect = .null

    func addMark(_ rect: CGRect, color: NSColor, radius: CGFloat = 2, reading: InsightReading? = nil,
                 hit: CGRect? = nil, group: String? = nil, dashed: Bool = false) {
        marks.append(Mark(rect: rect, radius: radius, color: color, key: reading?.key,
                          reading: reading.map { value in { value } }, hit: hit ?? rect, group: group, dashed: dashed))
    }

    // Only geometry and the stable day key are needed during layout and pointer movement.
    func addDayMark(_ rect: CGRect, day: String, color: NSColor, radius: CGFloat = 2, hit: CGRect? = nil,
                    projected: Bool = false, value: @escaping () -> String) {
        marks.append(Mark(rect: rect, radius: radius, color: color, key: day, reading: {
            let date = Localization.day(day)
            let title = projected ? LF("insight.projected_cost_day", date) : date
            return InsightReading(title: title, value: value(), markID: day)
        }, hit: hit ?? rect, group: nil, dashed: projected))
    }

    func resetMarks() {
        marks.removeAll(keepingCapacity: true)
        forecast = nil
    }

    // Join the same day slots used for hover and VoiceOver, including zero days.
    func connectForecastDays() {
        guard let first = marks.first?.rect, let last = marks.last?.rect else { return }
        let line = NSBezierPath()
        line.move(to: CGPoint(x: first.minX, y: first.minY))
        for mark in marks {
            line.line(to: CGPoint(x: mark.rect.midX, y: mark.rect.minY))
        }
        line.line(to: CGPoint(x: last.maxX, y: last.minY))
        let area = NSBezierPath()
        area.append(line)
        area.line(to: CGPoint(x: last.maxX, y: last.maxY))
        area.line(to: CGPoint(x: first.minX, y: first.maxY))
        area.close()
        line.lineWidth = 1.2
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        line.setLineDash([3, 2.7], count: 2, phase: 0)
        forecast = (line, area)
    }

    private func drawForecast(line: NSBezierPath, area: NSBezierPath) {
        guard let tint = marks.first?.color else { return }
        tint.withAlphaComponent(0.15).setFill()
        area.fill()
        tint.withAlphaComponent(0.95).setStroke()
        line.stroke()
        guard let rect = marks.first(where: { $0.matches(focused) })?.rect else { return }
        let point = CGPoint(x: rect.midX, y: rect.minY)
        OVText.line(from: point, to: CGPoint(x: point.x, y: rect.maxY), color: tint, width: 1)
        let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
        tint.setFill()
        dot.fill()
        WorkspaceStyle.surface.setStroke()
        dot.stroke()
    }

    func legendRow(_ reading: InsightReading, value: String, color: NSColor, y: CGFloat, size: CGFloat = 11) {
        let x: CGFloat = 18
        let width = bounds.width - 36
        let right = OVText.width(value, size) + 4
        let left = label(reading.title, x + 11, y, width - right - 16, size: size)
        left.setAccessibilityValue(reading.value)
        label(value, x + width - right, y, right, size: size, align: .right)
        addMark(.init(x: x, y: y + 5, width: 6, height: 6), color: color, radius: 3, reading: reading,
                hit: .init(x: x, y: y, width: width, height: 16))
    }

    func shares(_ values: [(fraction: Double, color: NSColor, reading: InsightReading?, group: String?)], y: CGFloat) {
        let w = bounds.width - 36
        var x: CGFloat = 18
        for part in values where part.fraction > 0 {
            let width = min(w - x + 18, w * min(part.fraction, 1))
            let frame = CGRect(x: x, y: y, width: width, height: 6)
            addMark(frame, color: part.color, radius: 1, reading: part.reading, hit: frame.insetBy(dx: 0, dy: -4), group: part.group)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let forecast {
            drawForecast(line: forecast.line, area: forecast.area)
            return
        }
        for mark in marks where mark.rect.intersects(dirtyRect) {
            var fill = mark.color
            if mark.matches(focused) {
                fill = mark.color.usingColorSpace(.sRGB)?.blended(withFraction: 0.24, of: dark ? .white : .black) ?? mark.color
            }
            let rect = mark.dashed ? mark.rect.insetBy(dx: 0.5, dy: 0.5) : mark.rect
            let path = NSBezierPath(roundedRect: rect, xRadius: mark.radius, yRadius: mark.radius)
            if mark.dashed {
                fill.withAlphaComponent(mark.matches(focused) ? 0.28 : 0.10).setFill()
                path.fill()
                fill.setStroke()
                path.lineWidth = 1
                path.setLineDash([2, 2], count: 2, phase: 0)
                path.stroke()
            } else {
                fill.setFill()
                path.fill()
            }
        }
        if let line = dashedAverage {
            OVText.line(from: .init(x: line.minX, y: line.minY), to: .init(x: line.maxX, y: line.minY),
                        color: WorkspaceStyle.subtext.withAlphaComponent(0.65), width: 1, dashed: true)
        }
    }

    override func track(_ point: CGPoint) {
        guard !ignore.contains(point) else { leave(); return }
        if let mark = marks.first(where: { $0.hit.contains(point) && $0.key != nil }),
           let key = mark.key, let reading = mark.reading {
            focused = key
            showTip(key: key, point: point, mark: mark.hit) { InsightTooltipReadout(reading: reading()) }
        } else if let explanation {
            focused = nil
            showTip(key: "explanation", point: point, mark: nil, delay: .milliseconds(500)) {
                InsightTooltipReadout(reading: explanation)
            }
        } else { leave() }
    }
    override func leave() {
        super.leave()
        focused = nil
    }

    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        var items: [NSAccessibilityElement] = []
        var seen = Set<String>()
        let group = chartTitle.map { title in
            let section = NSAccessibilityElement()
            section.setAccessibilityRole(.group)
            section.setAccessibilityParent(self)
            section.setAccessibilityLabel(title)
            return section
        }
        var region = CGRect.null
        func append(_ title: String, _ value: String, _ area: CGRect) {
            let item = NSAccessibilityElement()
            item.setAccessibilityRole(.staticText)
            if let group { item.setAccessibilityParent(group) }
            else { item.setAccessibilityParent(self) }
            item.setAccessibilityLabel(title)
            item.setAccessibilityValue(value)
            let rect = window?.convertToScreen(convert(area, to: nil)) ?? .zero
            item.setAccessibilityFrame(rect)
            region = region.union(rect)
            items.append(item)
        }
        for mark in marks {
            guard let key = mark.key, seen.insert(key).inserted, let reading = mark.reading?() else { continue }
            append(reading.title, reading.value, mark.hit)
        }
        if let dashedAverage, let averageReading {
            append(L("insight.active_day"), averageReading, dashedAverage)
        }
        if let group, !items.isEmpty {
            group.setAccessibilityFrame(region)
            group.setAccessibilityChildren(items)
            children.append(group)
        } else {
            children.append(contentsOf: items)
        }
        return children
    }
}
