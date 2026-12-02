// [INPUT]: Local session work time within the selected date and filters.
// [OUTPUT]: A fixed-slot insight with a tool distribution and up to three compact legend rows with hover details for remaining tools.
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

            legend
        }
    }

    private var legend: some View {
        let visibleTools = report.tools.count <= 3 ? report.tools : Array(report.tools.prefix(2))
        let remainingTools = report.tools.count <= 3 ? [] : Array(report.tools.dropFirst(2))
        let remainingMs = remainingTools.reduce(Int64(0)) { $0 + $1.workMs }
        let remainingSummary = remainingTools
            .map { "\(clientName($0.id)) \(AgentWorkReport.duration($0.workMs))" }
            .joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(visibleTools) { tool in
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
            if !remainingTools.isEmpty {
                let title = LF("work.more_tools", remainingTools.count)
                HStack(spacing: 4) {
                    Circle().fill(WorkspaceStyle.subtext.opacity(0.45)).frame(width: 6, height: 6)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(AgentWorkReport.duration(remainingMs)).monospacedDigit().fixedSize()
                }
                .font(.caption)
                .foregroundStyle(WorkspaceStyle.subtext)
                .insightReading(title, remainingSummary)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
