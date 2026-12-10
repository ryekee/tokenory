// [INPUT]: A card explanation, exact shape geometry and per-mark readings.
// [OUTPUT]: A single hit surface with linked legends, immediate focus and delayed readouts.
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
        let reading: InsightReading?
        let hit: CGRect
        let group: String?
    }
    private var marks: [Mark] = []
    var explanation: InsightReading?
    var focused: String? {
        didSet {
            guard focused != oldValue else { return }
            for mark in marks where mark.reading?.key == focused || mark.reading?.key == oldValue ||
                mark.group == focused || mark.group == oldValue {
                setNeedsDisplay(mark.rect.insetBy(dx: -1, dy: -1))
            }
        }
    }
    var chartTitle: String?
    var dashedAverage: CGRect?
    var averageReading: String?
    var ignore: CGRect = .null

    func addMark(_ rect: CGRect, color: NSColor, radius: CGFloat = 2, reading: InsightReading? = nil,
                 hit: CGRect? = nil, group: String? = nil) {
        marks.append(Mark(rect: rect, radius: radius, color: color, reading: reading, hit: hit ?? rect, group: group))
    }

    func resetMarks() { marks.removeAll(keepingCapacity: true) }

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
        for mark in marks where mark.rect.intersects(dirtyRect) {
            var fill = mark.color
            if let focused, mark.reading?.key == focused || mark.group == focused {
                fill = mark.color.usingColorSpace(.sRGB)?.blended(withFraction: 0.24, of: dark ? .white : .black) ?? mark.color
            }
            fill.setFill()
            NSBezierPath(roundedRect: mark.rect, xRadius: mark.radius, yRadius: mark.radius).fill()
        }
        if let line = dashedAverage {
            OVText.line(from: .init(x: line.minX, y: line.minY), to: .init(x: line.maxX, y: line.minY),
                        color: WorkspaceStyle.subtext.withAlphaComponent(0.65), width: 1, dashed: true)
        }
    }

    override func track(_ point: CGPoint) {
        guard !ignore.contains(point) else { leave(); return }
        if let mark = marks.first(where: { $0.hit.contains(point) && $0.reading != nil }), let reading = mark.reading {
            focused = reading.key
            showTip(key: reading.key, point: point, mark: mark.hit) { InsightTooltipReadout(reading: reading) }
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
            guard let reading = mark.reading, seen.insert(reading.key).inserted else { continue }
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
