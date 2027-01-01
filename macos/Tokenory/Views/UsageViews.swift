// [INPUT]: Ledger values, local tool choices, device breakdowns and range selections.
// [OUTPUT]: Centered recovery and content-sized actions in sidebar details, compact estimate prefixes, native device readouts and partitioned ranking bars.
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

let localToolOptions = clientNames.keys.sorted { clientName($0) < clientName($1) }

extension UsageReport {
    // A synced Mac may have a valid, empty snapshot for this date. It still
    // belongs in the device inspector but adds no series to the visible chart.
    var hasOverviewUsage: Bool {
        summary.tokens > 0 || (summary.knownEstimatedCostUsd ?? 0) != 0 || summary.unpricedTokens > 0
    }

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
    var standardColor = WorkspaceStyle.localUsage { didSet { needsDisplay = true } }
    var showsTrack = true { didSet { needsDisplay = true } }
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
            standardColor, WorkspaceStyle.fastUsage, WorkspaceStyle.otherDevices, WorkspaceStyle.fastUsage,
        ]
        var rail = bounds.insetBy(dx: 0, dy: (bounds.height - thickness) / 2)
        if !showsTrack { rail.size.width *= min(1, (animatedValues ?? values).reduce(0, +)) }
        guard rail.width > 0 else { return }
        let radius = min(rail.width, thickness) / 2
        NSBezierPath(roundedRect: rail, xRadius: radius, yRadius: radius).addClip()
        if showsTrack {
            WorkspaceStyle.localUsage.withAlphaComponent(0.08).setFill()
            bounds.fill()
        }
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
    var secondary: (title: String, perform: () -> Void)?

    @MainActor static func writer(_ store: UsageStore) -> WorkspaceWarning? {
        guard store.writerBlocked else { return nil }
        if let app = store.olderApp {
            return Self(title: L("ledger.older.title"), detail: LF("ledger.older.detail", app.version),
                        action: L("ledger.quit"), retry: store.retryWriter,
                        secondary: (L("data.finder"), { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }))
        }
        return Self(title: L("ledger.busy.title"), detail: L("ledger.busy.detail"),
                    action: L("action.retry"), retry: store.start,
                    secondary: (L("ledger.help"), {
                        let alert = NSAlert()
                        alert.messageText = L("ledger.busy.title")
                        alert.informativeText = L("ledger.steps")
                        alert.addButton(withTitle: L("action.got_it"))
                        alert.runModal()
                    }))
    }

    @MainActor static func global(_ store: UsageStore) -> WorkspaceWarning? {
        if let warning = writer(store) { return warning }
        guard let detail = store.error, let action = store.errorAction else { return nil }
        switch action {
        case .refresh:
            return Self(title: L("error.refresh_failed"), detail: detail, action: L("action.refresh"), retry: store.scan)
        case .reinstall:
            return Self(title: L("recovery.install_title"), detail: detail, action: L("recovery.download")) {
                if let url = URL(string: "https://github.com/ryekee/tokenory/releases/latest") {
                    NSWorkspace.shared.open(url)
                }
            }
        case .reconnect:
            return Self(title: L("status.stopped"), detail: detail, action: L("action.reconnect"), retry: store.start)
        case .acknowledge:
            return Self(title: L("error.operation"), detail: detail, action: L("action.got_it"), retry: store.dismissError)
        }
    }
    @MainActor func inlineView(inset: CGFloat = 0) -> NSView {
        let icon = DesktopLineSymbol(.alert, size: 14)
        icon.contentTintColor = WorkspaceStyle.warning
        let heading = UI.label(title, 12.5, .medium, WorkspaceStyle.text, wrap: true)
        let button = ActionButton.command(action, action: retry)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = UI.row([icon.sized(14, 14), heading, UI.gap(), button], gap: 7)
        let text = UI.label(detail, 12, .regular, .secondaryLabelColor, wrap: true)
        text.isSelectable = true
        let body = UI.column([], gap: 2)
        body.edgeInsets = .init(top: 6, left: inset, bottom: 6, right: inset)
        body.addWide(header)
        if !detail.isEmpty, detail != title {
            body.addWide(UI.row([NSView().sized(14, 1), text], gap: 7))
        }
        return body
    }
}

// Full-page failures share a quiet, centered layout. Only long diagnostics need scrolling.
final class WorkspaceRecoveryView: TopView {
    private let icon: DesktopSymbol
    private let heading: NSTextField
    private let message: NSTextField
    private let primary: ActionButton
    private let secondary: ActionButton?
    private let scroll = NSScrollView()
    private let content = TopView(frame: .zero)

    init(_ issue: WorkspaceWarning, glyph: DesktopGlyph) {
        icon = DesktopSymbol(glyph, size: 48)
        heading = UI.label(issue.title, 20, .semibold, WorkspaceStyle.text, wrap: true)
        message = UI.label(issue.detail, 13, .regular, .secondaryLabelColor, wrap: true)
        primary = ActionButton.command(issue.action, prominent: true, action: issue.retry)
        secondary = issue.secondary.map { ActionButton.command($0.title, action: $0.perform) }
        super.init(frame: .zero)
        heading.alignment = .center
        message.alignment = .center
        message.isSelectable = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        addSubview(scroll)
        for view in [icon, heading, message, primary] as [NSView] { content.addSubview(view) }
        if let secondary {
            content.addSubview(secondary)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = scroll.contentSize.width
        let textWidth = min(360, max(1, width - 48))
        var y: CGFloat = 0
        func place(_ view: NSView, _ size: NSSize, gap: CGFloat) {
            y += gap
            view.frame = NSRect(x: floor((width - size.width) / 2), y: y, width: size.width, height: size.height)
            y += size.height
        }
        place(icon, .init(width: 48, height: 48), gap: 0)
        for label in [heading, message] {
            let height = label.sizeThatFits(.init(width: textWidth, height: .greatestFiniteMagnitude)).height
            place(label, .init(width: textWidth, height: ceil(height)), gap: label === heading ? 16 : 7)
        }
        place(primary, primary.intrinsicContentSize, gap: WorkspaceLayout.section)
        if let secondary {
            place(secondary, secondary.intrinsicContentSize, gap: WorkspaceLayout.related)
        }
        let top = max(20, floor((bounds.height - y) * 0.42))
        for view in content.subviews { view.frame.origin.y += top }
        content.frame.size = NSSize(width: width, height: max(bounds.height, top + y + 20))
    }
}

final class WorkspaceWarningDetails: NSView {
    init(_ errors: [WorkspaceWarning]) {
        super.init(frame: .zero)
        let contents = UI.column([], gap: 6)
        contents.sized(360)
        for (index, error) in errors.enumerated() {
            if index > 0 { contents.addWide(UI.rule().sized(nil, 1)) }
            contents.addWide(error.inlineView(inset: 8))
        }
        contents.layoutSubtreeIfNeeded()
        let size = contents.fittingSize
        let scroll = UI.scroll(contents)
        scroll.sized(360, min(320, size.height)).pin(to: self, inset: 8)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
