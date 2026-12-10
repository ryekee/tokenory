// [INPUT]: Local work time by tool and optional local device name.
// [OUTPUT]: A compact distribution and up to three legends with grouped and individual hover readings.
// [POS]: The final overview tile is present only when the local Mac is included.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class AgentWorkTimeView: OVInsightTile {
    init(report: AgentWorkReport, deviceName: String?, width: CGFloat) {
        super.init(titleKey: "work.title", glyph: .agentWork, width: width, help: L("work.basis"))
        setAccessibilityIdentifier("agent-work-card")
        let text = report.tools.isEmpty ? "—" : AgentWorkReport.duration(report.totalMs)
        valueLabel(text).setAccessibilityIdentifier("agent-work-total")
        if let deviceName {
            place(DesktopSymbol(.device, size: 13), 18, 70, 13, 13)
            label(deviceName, 35, 68, width - 53)
        }
        guard !report.tools.isEmpty else {
            label(L("work.empty"), 18, deviceName == nil ? 68 : 90, width - 36)
            return
        }
        let visible = report.tools.count > 3 ? 2 : report.tools.count
        let number = min(3, report.tools.count)
        var y = CGFloat(182 - number * 20)
        let rest = "work.remaining"
        let segments = report.tools.enumerated().map { i, tool in
            let reading = InsightReading(title: clientName(tool.id), value: AgentWorkReport.duration(tool.workMs), markID: "tool." + tool.id)
            if i < visible {
                legendRow(reading, value: reading.value, color: WorkspaceStyle.toolColor(tool.id), y: y)
                y += 20
            }
            return (Double(tool.workMs) / Double(max(1, report.totalMs)), WorkspaceStyle.toolColor(tool.id), Optional(reading), i >= visible ? rest : nil)
        }
        shares(segments, y: CGFloat(166 - number * 20))
        if visible < report.tools.count {
            let remaining = report.tools.dropFirst(visible)
            let duration = AgentWorkReport.duration(remaining.reduce(0) { $0 + $1.workMs })
            let details = remaining.map { clientName($0.id) + " " + AgentWorkReport.duration($0.workMs) }.joined(separator: " · ")
            let reading = InsightReading(title: LF("work.more_tools", remaining.count), value: details, markID: rest)
            legendRow(reading, value: duration, color: WorkspaceStyle.subtext.withAlphaComponent(0.45), y: y)
        }
    }
    required init?(coder: NSCoder) { nil }
}
