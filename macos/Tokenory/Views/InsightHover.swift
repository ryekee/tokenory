// [INPUT]: One insight card, its explanation, and optional chart or legend hit regions.
// [OUTPUT]: Dashboard hover readouts with the same dwell, pointer tracking and placement as other charts.
// [POS]: Overview insight tiles share this modifier, including the local Agent work-time tile.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Charts
import SwiftUI

struct InsightReading: Equatable, Sendable {
    let title: String
    let value: String
    var markID: String? = nil
    var plotX: ClosedRange<CGFloat>? = nil
}

extension EnvironmentValues {
    @Entry var insightFocusedMark: String? = nil
}

/// Resolve the highlight inside the original chart mark, preserving its footprint.
struct InsightMarkTint {
    let focused: String?
    let scheme: ColorScheme

    func callAsFunction(_ base: Color, _ id: String?) -> Color {
        guard let id, id == focused else { return base }
        return base.mix(with: scheme == .dark ? .white : .black, by: 0.24)
    }
}

struct InsightPlot<Content: View>: View {
    @Environment(\.insightFocusedMark) private var focused
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: (InsightMarkTint) -> Content

    var body: some View { content(InsightMarkTint(focused: focused, scheme: scheme)) }
}

private struct InsightMark: Equatable, Sendable {
    let reading: InsightReading
    let bounds: CGRect
}

private struct InsightRegion {
    let bounds: Anchor<CGRect>
    let reading: (CGFloat) -> InsightReading?
}

private struct InsightRegions: PreferenceKey {
    static var defaultValue: [InsightRegion] { [] }
    static func reduce(value: inout [InsightRegion], nextValue: () -> [InsightRegion]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func insightHover(title: String, explanation: String) -> some View {
        modifier(InsightHover(title: title, explanation: explanation))
    }

    func insightReading(_ title: String, _ value: String) -> some View {
        insightReading(InsightReading(title: title, value: value))
    }

    func insightReading(_ reading: InsightReading?) -> some View {
        anchorPreference(key: InsightRegions.self, value: .bounds) { bounds in
            reading.map { item in [InsightRegion(bounds: bounds, reading: { _ in item })] } ?? []
        }
    }

    func insightPlotReadout(_ reading: @escaping (ChartProxy, CGFloat) -> InsightReading?) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let frame = geometry[anchor]
                    Color.clear.frame(width: frame.width, height: frame.height)
                        .anchorPreference(key: InsightRegions.self, value: .bounds) {
                            [InsightRegion(bounds: $0, reading: { x in reading(proxy, x) })]
                        }
                        .position(x: frame.midX, y: frame.midY)
                }
            }.allowsHitTesting(false)
        }
    }
}

private struct InsightHover: ViewModifier {
    let title: String
    let explanation: String
    @State private var chart = HoverDwell<InsightMark>()
    @State private var card = HoverDwell<Bool>(delay: HoverDwell<Bool>.labelDelay)
    @State private var pointer = TooltipPointer()

    func body(content: Content) -> some View {
        content.environment(\.insightFocusedMark, chart.target.map { $0.reading.markID ?? $0.reading.title })
            .overlayPreferenceValue(InsightRegions.self) { regions in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(.rect)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            pointer.move(to: point)
                            for region in regions {
                                let frame = geometry[region.bounds]
                                if frame.contains(point), let reading = region.reading(point.x - frame.minX) {
                                    let bounds = reading.plotX.map { x in
                                        CGRect(x: frame.minX + x.lowerBound, y: frame.minY,
                                               width: x.upperBound - x.lowerBound, height: frame.height).intersection(frame)
                                    } ?? frame
                                    card.update(nil)
                                    chart.update(InsightMark(reading: reading, bounds: bounds))
                                    return
                                }
                            }
                            chart.update(nil)
                            card.update(true)
                        case .ended:
                            chart.reset()
                            card.reset()
                        }
                    }
                    .pointerTooltip(visible: chart.readoutTarget != nil || card.readoutTarget != nil,
                                    avoiding: chart.readoutTarget?.bounds, pointer: pointer) {
                        InsightTooltipReadout(reading: chart.readoutTarget?.reading ?? InsightReading(title: title, value: explanation))
                    }
            }.accessibilityHidden(true)
        }
        .onDisappear { chart.reset(); card.reset() }
        .accessibilityHint(explanation)
    }
}

struct InsightTooltipReadout: View {
    let reading: InsightReading

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reading.title).fontWeight(.semibold)
            Text(reading.value).monospacedDigit()
        }
        .font(.caption)
        .frame(maxWidth: 236, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
