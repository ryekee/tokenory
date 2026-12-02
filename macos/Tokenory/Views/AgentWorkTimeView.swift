// [INPUT]: Local session work time within the selected date and filters.
// [OUTPUT]: A fixed-slot insight with a tool distribution and up to three compact legend rows with linked segment highlights and accessible per-tool details.
// [POS]: One card inside the overview insights grid.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct AgentWorkTimeView: View {
    let report: AgentWorkReport
    let deviceName: String?

    var body: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 8) {
                InsightTileTitle(title: L("work.title"), symbol: .agentWork)
                Text(report.tools.isEmpty ? "—" : AgentWorkReport.duration(report.totalMs))
                    .font(DisplayNumberFont.font(for: .title3))
                    .foregroundStyle(WorkspaceStyle.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityIdentifier("agent-work-total")
                if let deviceName {
                    Label { Text(deviceName) } icon: { DesktopSymbol(.device, size: 13) }
                        .font(.caption).foregroundStyle(WorkspaceStyle.subtext)
                        .lineLimit(1)
                }
                if report.tools.isEmpty {
                    Text(L("work.empty")).font(.caption).foregroundStyle(WorkspaceStyle.subtext)
                } else {
                    Spacer(minLength: 4)
                    distribution
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent-work-card")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .insightHover(title: L("work.title"), explanation: L("work.basis"))
    }

    private static let remainingMarkID = "work.remaining"

    private struct Segment: Identifiable {
        let id: String
        let milliseconds: Int64
        let reading: InsightReading
        let color: Color
        let grouped: Bool
    }

    private var distribution: some View {
        let visibleCount = report.tools.count > 3 ? 2 : report.tools.count
        let segments = report.tools.enumerated().map { index, tool in
            Segment(id: tool.id, milliseconds: tool.workMs,
                    reading: InsightReading(title: clientName(tool.id), value: AgentWorkReport.duration(tool.workMs),
                                            markID: "tool.\(tool.id)"),
                    color: WorkspaceStyle.toolColor(tool.id), grouped: index >= visibleCount)
        }
        let remaining = segments.dropFirst(visibleCount)

        return VStack(alignment: .leading, spacing: 4) {
            InsightPlot { tint in
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(segments) { segment in
                            let highlightGroup = segment.grouped && tint.focused == Self.remainingMarkID
                            Rectangle()
                                .fill(tint(segment.color, highlightGroup ? Self.remainingMarkID : segment.reading.markID))
                                .frame(width: report.totalMs > 0
                                       ? geometry.size.width * CGFloat(segment.milliseconds) / CGFloat(report.totalMs) : 0)
                                .insightReading(segment.reading)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)

            ForEach(segments.prefix(visibleCount)) { segment in
                legendRow(segment.reading, duration: segment.reading.value, color: segment.color)
            }
            if !remaining.isEmpty {
                let duration = AgentWorkReport.duration(remaining.reduce(0) { $0 + $1.milliseconds })
                let details = remaining.map { "\($0.reading.title) \($0.reading.value)" }.joined(separator: " · ")
                let reading = InsightReading(title: LF("work.more_tools", remaining.count), value: details,
                                             markID: Self.remainingMarkID)
                legendRow(reading, duration: duration, color: WorkspaceStyle.subtext.opacity(0.45),
                          accessibilityValue: "\(duration) · \(details)")
            }
        }
    }

    private func legendRow(_ reading: InsightReading, duration: String, color: Color,
                           accessibilityValue: String? = nil) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(reading.title).lineLimit(1)
            Spacer(minLength: 4)
            Text(duration).monospacedDigit().fixedSize()
        }
        .font(.caption)
        .foregroundStyle(WorkspaceStyle.subtext)
        .insightReading(reading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: reading.title))
        .accessibilityValue(Text(verbatim: accessibilityValue ?? duration))
    }
}
