// [INPUT]: Ledger values, device breakdowns and range selections.
// [OUTPUT]: Compact estimate prefixes, native device readouts and partitioned ranking bars.
// [POS]: AppKit presentation helpers shared by dashboard and status item.
import AppKit

extension InferenceSpeed {
    var fastHelp: String { L(source == "selected" ? "fast.selected_help" : "fast.reported_help") }
}

func compactUsageUnits(locale: Locale) -> [(divisor: Double, suffix: String)] {
    locale.identifier.hasPrefix("zh")
        ? [(1e12, "万亿"), (1e8, "亿"), (1e4, "万")]
        : [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
}

func compactTokens(_ value: Int64, locale: Locale = Localization.locale) -> String {
    let unit = compactUsageUnits(locale: locale).first { Double(value) >= $0.divisor } ?? (1, "")
    return (Double(value) / unit.divisor).formatted(
        .number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + unit.suffix
}
func usd(_ value: Double?) -> String {
    value.map { "$" + $0.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US"))) }
        ?? L("cost.unavailable")
}
private let clientNames = [
    "amp": "Amp", "antigravity": "Antigravity", "antigravity-cli": "Antigravity CLI",
    "claude": "Claude Code", "cline": "Cline", "codebuddy": "CodeBuddy", "codebuff": "Codebuff",
    "codex": "Codex", "commandcode": "Command Code", "copilot": "Copilot", "crush": "Crush", "cursor": "Cursor",
    "devin-cli": "Devin CLI", "devin-desktop": "Devin Desktop", "droid": "Droid", "fx": "Fx",
    "gemini": "Gemini CLI", "goose": "Goose", "grok": "Grok Build", "hermes": "Hermes Agent",
    "jcode": "Jcode", "junie": "Junie", "kilocode": "Kilo", "kilo": "Kilo CLI", "kimi": "Kimi", "kiro": "Kiro",
    "micode": "MiMo Code", "mux": "Mux", "openclaw": "OpenClaw", "opencode": "OpenCode", "opencodereview": "OpenCodeReview",
    "pi": "Pi", "qwen": "Qwen", "reasonix": "Reasonix", "roocode": "Roo Code", "paseo": "Paseo", "orca": "Orca",
    "trae": "Trae", "trae-cli": "TRAE CLI", "warp": "Warp", "workbuddy": "WorkBuddy", "zcode": "ZCode", "zed": "Zed Agent",
]

func clientName(_ value: String) -> String {
    clientNames[value] ?? value
}

extension UsageReport {
    var overviewModelCount: Int {
        Set(models.lazy.filter { $0.summary.tokens > 0 }.map(\.key)).count
    }
}

// IDs come from the device registry. Different Macs can share the same display name.
struct OverviewDeviceRow: Identifiable {
    let id: String
    let name: String
    let summary: UsageSummary?
    var models: Int?

    var tokens: String { (summary?.tokens ?? 0).formatted(.number.locale(Localization.locale)) }
    var cost: String {
        guard let summary, summary.tokens != 0 || summary.knownEstimatedCostUsd != nil || summary.unpricedTokens > 0 else {
            return usd(0)
        }
        return (summary.unpricedTokens > 0 && summary.knownEstimatedCostUsd != nil ? "≈" : "")
            + usd(summary.knownEstimatedCostUsd)
    }
}

struct OverviewShareSegments: Equatable {
    let localStandard: Double
    let localFast: Double
    let otherStandard: Double
    let otherFast: Double

    init(total: Double, amount: Double, other: Double, fast: Double = 0, otherFast: Double = 0) {
        let divisor = total > 0 ? total : 1
        let used = min(max(0, amount), max(0, total))
        let remote = min(max(0, other), used)
        let local = used - remote
        let allFast = min(max(0, fast), used)
        let reportedRemoteFast = min(max(0, otherFast), allFast)
        let remoteFast = min(reportedRemoteFast, remote)
        let localFast = min(allFast - reportedRemoteFast, local)
        localStandard = (local - localFast) / divisor
        self.localFast = localFast / divisor
        otherStandard = (remote - remoteFast) / divisor
        self.otherFast = remoteFast / divisor
    }
}

@MainActor func makeDeviceReadout(_ rows: [OverviewDeviceRow]) -> NSView {
    var cells = [[NSView]]()
    let showModels = rows.first?.models != nil
    cells.append(
        (["", "Tokens", "USD"] + (showModels ? [L("overview.models")] : [])).map {
            UI.label($0, 10, .regular, WorkspaceStyle.subtext)
        })
    for row in rows {
        let values = [row.name, row.tokens, row.cost] + (showModels ? [row.models?.formatted() ?? ""] : [])
        cells.append(
            values.map {
                let label = UI.label($0, 11)
                label.font = .monospacedDigitSystemFont(ofSize: 11, weight: row.id == "total" ? .semibold : .regular)
                label.lineBreakMode = .byTruncatingMiddle
                return label
            })
    }
    let grid = NSGridView(views: cells)
    grid.rowSpacing = 4
    grid.columnSpacing = 14
    for column in 1..<grid.numberOfColumns { grid.column(at: column).xPlacement = .trailing }
    grid.column(at: 0).width = min(160, cells.map { $0[0].fittingSize.width }.max() ?? 100)
    return grid
}

final class OverviewDeviceReadout: NSView {
    let rows: [OverviewDeviceRow]
    init(rows: [OverviewDeviceRow]) {
        func rank(_ id: String) -> Int { id == "total" ? 0 : id == "local" ? 1 : 2 }
        self.rows = rows.sorted { (rank($0.id), $0.name, $0.id) < (rank($1.id), $1.name, $1.id) }
        super.init(frame: .zero)
        makeDeviceReadout(self.rows).pin(to: self)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

final class OverviewShareBar: TopView {
    let values: [Double]
    private var animatedValues: [Double]?
    func interpolate(from previous: [Double], progress: CGFloat) {
        animatedValues = progress == 1 ? nil : zip(previous, values).map { $0 + ($1 - $0) * progress }
        needsDisplay = true
    }
    private let total: Double
    private let thickness: CGFloat
    private let tooltip = CursorTooltip()
    private var hover: Int?
    private var area: NSTrackingArea?
    private var pending: Task<Void, Never>?
    var formatValue: ((Double) -> String)?
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: thickness) }
    init(
        total: Double, amount: Double, other: Double, fast: Double = 0, otherFast: Double = 0,
        height: CGFloat = 4, formatValue: ((Double) -> String)? = nil
    ) {
        self.total = total
        self.formatValue = formatValue
        let shares = OverviewShareSegments(total: total, amount: amount, other: other, fast: fast, otherFast: otherFast)
        values = [shares.localStandard, shares.localFast, shares.otherStandard, shares.otherFast]
        thickness = height
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    private func rect(_ i: Int) -> CGRect {
        let values = animatedValues ?? self.values
        return NSRect(
            x: values.prefix(i).reduce(0, +) * bounds.width, y: (bounds.height - thickness) / 2,
            width: values[i] * bounds.width, height: thickness)
    }
    override func draw(_ dirtyRect: NSRect) {
        let colors = [
            WorkspaceStyle.localUsage, WorkspaceStyle.fastUsage, WorkspaceStyle.otherDevices, WorkspaceStyle.fastUsage,
        ]
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0, dy: (bounds.height - thickness) / 2), xRadius: thickness / 2,
            yRadius: thickness / 2)
        path.addClip()
        WorkspaceStyle.localUsage.withAlphaComponent(0.08).setFill()
        bounds.fill()
        for i in values.indices where (animatedValues ?? values)[i] > 0 {
            colors[i].setFill()
            rect(i).fill()
            if i == hover {
                WorkspaceStyle.chartHighlight.setFill()
                rect(i).fill()
            }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let target = bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 14) / 2))
        guard area?.rect != target else { return }
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(
            rect: target,
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseExited(with event: NSEvent) {
        pending?.cancel()
        tooltip.hide()
        hover = nil
        needsDisplay = true
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard let formatValue else { return }
        let p = convert(event.locationInWindow, from: nil)
        let target = values.indices.first { values[$0] > 0 && p.x >= rect($0).minX && p.x <= rect($0).maxX }
        guard hover != target else {
            tooltip.move(to: p, avoiding: target.map(rect))
            return
        }
        pending?.cancel()
        tooltip.hide()
        hover = target
        needsDisplay = true
        guard let target else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }
            let label = target < 2 ? L("cloud.overview.local") : L("cloud.overview.others")
            let text = label + (target.isMultiple(of: 2) ? "" : " · " + L("fast.title"))
            tooltip.show(
                UI.label(text + "  " + formatValue(total * values[target]), 11), in: self, at: p, avoiding: rect(target))
        }
    }
}

struct WorkspaceWarning {
    let title: String
    let detail: String
    let action: String
    let retry: () -> Void
    @MainActor static func global(_ store: UsageStore) -> WorkspaceWarning? {
        guard let detail = store.error, let action = store.errorAction else { return nil }
        switch action {
        case .refresh:
            return Self(title: L("error.refresh_failed"), detail: detail, action: L("action.refresh"), retry: store.scan)
        case .reconnect:
            return Self(title: L("status.stopped"), detail: detail, action: L("action.reconnect"), retry: store.start)
        case .acknowledge:
            return Self(title: L("error.operation"), detail: detail, action: L("action.got_it"), retry: store.dismissError)
        }
    }
    @MainActor func card(width: CGFloat) -> NSView {
        let text = UI.label(detail, 12, .regular, .secondaryLabelColor, wrap: true)
        text.isSelectable = true
        let retryButton = ActionButton(action, action: retry)
        let innerWidth = max(96, width - retryButton.fittingSize.width - 46)
        text.preferredMaxLayoutWidth = innerWidth
        let contents = UI.column([UI.label(title, 13, .semibold), text.sized(innerWidth)], gap: 4)
        return UI.card(UI.row([contents, UI.gap(), retryButton], gap: 5), color: WorkspaceStyle.warningSurface)
    }
}

final class WorkspaceWarningDetails: NSView {
    init(_ errors: [WorkspaceWarning]) {
        super.init(frame: .zero)
        let contents = UI.column([], gap: 8)
        contents.sized(360)
        for error in errors { contents.addWide(error.card(width: 360)) }
        let size = contents.fittingSize
        let scroll = UI.scroll(contents)
        scroll.sized(360, min(320, size.height)).pin(to: self, inset: 8)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
