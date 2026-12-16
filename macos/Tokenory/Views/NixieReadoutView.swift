// [INPUT]: Today's two totals, active metric, motion policy and available chassis width.
// [OUTPUT]: Nine sockets in both modes with leftward expansion and right-aligned cathodes with independent punctuation and currency lamps.
// [POS]: Only a change of capacity or window size can move tubes. Dark positions keep their glass.
import AppKit

@MainActor
final class NixieReadoutView: NSView {
    private struct Geometry {
        let compact: Bool
        var inset: CGFloat { compact ? 3 : 5 }
        var currency: CGFloat { compact ? 9 : 12 }
    }

    private let geometry: Geometry
    private var reading: HUDReading?
    private var tubes: [NixieTubeView] = []
    private var laidOutSize = CGSize.zero
    private var leading = 0
    private let unavailable = NSTextField(labelWithString: "—")
    override var isFlipped: Bool { true }

    init(frame: NSRect, compact: Bool) {
        geometry = Geometry(compact: compact)
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        unavailable.font = .systemFont(ofSize: 14)
        unavailable.alignment = .center
        unavailable.textColor = .hud(1, 0.65, 0.28)
        unavailable.setAccessibilityElement(false)
        addSubview(unavailable)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    static func capacity(for summary: UsageSummary?) -> Int {
        let cents = HUDReading(day: "", metric: .cost, summary: summary).value
        return max(NixieHardware.minimumSlots, String(summary?.tokens ?? 0).count, String(cents ?? 0).count)
    }

    // A single reading can change several cathodes but triggers only one relay impulse.
    func update(_ next: HUDReading, slots: Int, animated: Bool) -> Bool {
        guard next != reading || slots != tubes.count else { return false }
        let old = reading
        reading = next
        let digits = next.value.map { String($0).compactMap(\.wholeNumberValue) } ?? []
        let cost = next.metric == .cost
        let count = max(slots, digits.count, NixieHardware.minimumSlots)
        let previousLeading = leading
        leading = digits.isEmpty ? count : count - max(cost ? 3 : 1, digits.count)
        unavailable.isHidden = next.value != nil
        if count != tubes.count {
            while tubes.count > count { tubes.removeFirst().removeFromSuperview() }
            while tubes.count < count {
                let tube = NixieTubeView(frame: .zero)
                tubes.insert(tube, at: 0)
                addSubview(tube, positioned: .below, relativeTo: unavailable)
            }
            arrange()
        }
        if previousLeading != leading || old?.metric != next.metric { needsDisplay = true }
        let increased = animated && old?.metric == next.metric && old?.day == next.day
            && old?.value != nil && (next.value ?? -1) > (old?.value ?? 0)
        for (index, tube) in tubes.enumerated() {
            let source = digits.count - count + index
            let digit: Int? = index < leading ? nil : (source < 0 ? 0 : digits[source])
            tube.setDigit(digit, animated: increased)
        }
        return increased
    }

    func settle() { tubes.forEach { $0.settle() } }

    override func layout() {
        super.layout()
        if laidOutSize != bounds.size { arrange() }
    }

    private func arrange() {
        guard !tubes.isEmpty else { return }
        laidOutSize = bounds.size
        let width: CGFloat = geometry.compact ? 13 : 17
        let pad: CGFloat = geometry.compact ? 2.5 : 3
        let start = geometry.inset + geometry.currency
        let span = bounds.width - start - geometry.inset - width
        let pitch = span / CGFloat(tubes.count - 1)
        for (i, tube) in tubes.enumerated() {
            let x = start + CGFloat(i) * pitch
            tube.frame = CGRect(x: (x * 2).rounded() / 2, y: pad, width: width, height: bounds.height - 2 * pad)
        }
        unavailable.frame = CGRect(x: 0, y: bounds.midY - 9, width: bounds.width, height: 18)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        HUDPaint.gradient(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 5,
                          colors: [.hud(0.018, 0.018, 0.023), .hud(0.056, 0.046, 0.047)],
                          stroke: .white.withAlphaComponent(0.14))
        guard let reading, reading.value != nil else { return }
        let cents = reading.metric == .cost ? 2 : 0
        if cents > 0 {
            HUDPaint.text(reading.metric.displayPrefix,
                          center: CGPoint(x: geometry.inset + geometry.currency / 2 - 0.5, y: bounds.midY),
                          font: .monospacedSystemFont(ofSize: geometry.compact ? 11 : 14, weight: .medium),
                          color: .hud(1, 0.85, 0.61))
        }
        for i in tubes.indices where i > leading {
            let place = tubes.count - i
            let decimal = place == cents
            guard decimal || (place > cents && (place-cents).isMultiple(of: 3)) else { continue }
            let x = (tubes[i].frame.minX + tubes[i-1].frame.maxX) / 2
            let y = bounds.maxY - (geometry.compact ? 9 : 12)
            let radius: CGFloat = geometry.compact ? 1 : 1.3
            let dot = CGRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius)
            NSColor.hud(1, 0.34, 0.05).withAlphaComponent(0.25).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            let amber = NSColor.hud(1, 0.65, 0.24)
            amber.setFill()
            NSBezierPath(ovalIn: dot).fill()
            if !decimal {
                let tail = NSBezierPath()
                tail.move(to: CGPoint(x: x, y: y))
                tail.line(to: CGPoint(x: x-radius*0.65, y: y+radius*2.3))
                tail.lineWidth = radius
                tail.lineCapStyle = .round
                amber.setStroke()
                tail.stroke()
            }
        }
    }
}
