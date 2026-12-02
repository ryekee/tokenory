// [INPUT]: Local session work time within the selected date and filters.
// [OUTPUT]: A fixed-slot insight with a tool distribution and a scrollable legend when the full list exceeds the available height.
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

    private var distribution: some View {
        VStack(alignment: .leading, spacing: 4) {
            InsightPlot { tint in
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(report.tools) { tool in
                            Rectangle()
                                .fill(tint(WorkspaceStyle.toolColor(tool.id), clientName(tool.id)))
                                .frame(width: report.totalMs > 0
                                       ? geometry.size.width * CGFloat(tool.workMs) / CGFloat(report.totalMs) : 0)
                                .insightReading(clientName(tool.id), AgentWorkReport.duration(tool.workMs))
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)

            ViewThatFits(in: .vertical) {
                legend.fixedSize(horizontal: false, vertical: true)
                ScrollView { legend }
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(report.tools) { tool in
                HStack(spacing: 4) {
                    Circle().fill(WorkspaceStyle.toolColor(tool.id)).frame(width: 6, height: 6)
                    Text(clientName(tool.id)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(AgentWorkReport.duration(tool.workMs)).monospacedDigit().fixedSize()
                }
                .font(.caption)
                .foregroundStyle(WorkspaceStyle.subtext)
                .insightReading(clientName(tool.id), AgentWorkReport.duration(tool.workMs))
                .accessibilityElement(children: .combine)
            }
        }
    }
}
