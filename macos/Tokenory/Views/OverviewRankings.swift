// [INPUT]: Selected tool/model totals and attributed local/remote subagent metrics.
// [OUTPUT]: Aligned tool and model rankings with a persistent metric switch, proportional bars, Fast and device splits, nested drill-downs.
// [POS]: A row change resizes its own section, without reloading the overview.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

@MainActor
final class OVRankingState {
    var range: DashboardDateSpan?
    var displayed: [String: String] = [:]
    var shares = [String: [Double]]()
    var metric: UsageMetric = .tokens
    var expanded = Set<String>()
    func toggle(_ key: String) {
        if !expanded.insert(key).inserted { expanded.remove(key) }
    }
}

/// Single chevron icon drawn around its exact geometric center, rotating smoothly 0° → 90° clockwise in place.
private final class OVDisclosureChevron: TopView {
    private var progress: CGFloat = 0

    init(expanded: Bool) {
        self.progress = expanded ? 1 : 0
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setProgress(_ value: CGFloat) {
        let clamped = min(max(value, 0), 1)
        guard clamped != progress else { return }
        progress = clamped
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: progress * (.pi / 2))
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: -2.0, y: -3.8))
        arrow.line(to: NSPoint(x: 2.2, y: 0))
        arrow.line(to: NSPoint(x: -2.0, y: 3.8))
        arrow.lineWidth = 1.5
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        WorkspaceStyle.subtext.setStroke()
        arrow.stroke()
        ctx.restoreGState()
    }
}

/// Lay out the open row once, then reveal a strip of its contents while shifting the rows below it.
class OVDisclosureSection: OVSection {
    @MainActor private final class Disclosure {
        let key: String
        let initial: CGFloat
        let target: CGFloat
        var progress: CGFloat
        var region = CGRect.zero
        var first: Int?
        var end = 0
        var followingEnd: Int?
        let clip = TopView(frame: .zero)
        weak var chevron: OVDisclosureChevron?

        init(key: String, initial: CGFloat, expanded: Bool) {
            self.key = key
            self.initial = initial
            target = expanded ? 1 : 0
            progress = initial
        }
    }

    let state: OVRankingState
    var resized: (() -> Void)?
    private var disclosure: Disclosure?
    private var link: CADisplayLink?
    private var started: CFTimeInterval = 0
    private weak var card: OVBox?
    private var cardHeight: CGFloat = 0
    private var minimumHeight: CGFloat = 0
    private var following: [(NSView, CGFloat)] = []

    init(width: CGFloat, state: OVRankingState) {
        self.state = state
        super.init(frame: .init(x: 0, y: 0, width: width, height: 0))
    }
    required init?(coder: NSCoder) { nil }

    func populate() {}

    func toggleDisclosure(_ key: String) {
        let old = disclosure
        state.toggle(key)
        let expanded = state.expanded.contains(key)
        stopDisclosure()
        if window != nil, !reduceMotion {
            disclosure = Disclosure(
                key: key, initial: old?.key == key ? old?.progress ?? 0 : (expanded ? 0 : 1), expanded: expanded)
        }
        populate()
    }

    func includesDetails(_ key: String) -> Bool {
        disclosure?.key == key || state.expanded.contains(key)
    }

    fileprivate func attachChevron(_ chevron: OVDisclosureChevron, for key: String) {
        guard disclosure?.key == key else { return }
        disclosure?.chevron = chevron
        if let initial = disclosure?.initial { chevron.setProgress(initial) }
    }

    func beginDisclosure(_ key: String, in box: OVBox, x: CGFloat, y: CGFloat, width: CGFloat) {
        guard let disclosure, disclosure.key == key else { return }
        disclosure.first = box.subviews.count
        disclosure.region = .init(x: x, y: y, width: width, height: 0)
    }

    func endDisclosure(_ key: String, in box: OVBox, y: CGFloat) {
        guard let disclosure, disclosure.key == key else { return }
        disclosure.end = box.subviews.count
        disclosure.region.size.height = y - disclosure.region.minY
    }

    func endDisclosureColumn(in box: OVBox) -> Bool {
        guard let disclosure, disclosure.first != nil, disclosure.followingEnd == nil else { return false }
        disclosure.followingEnd = box.subviews.count
        return true
    }

    func finishLayout(in box: OVBox, height: CGFloat, minimum: CGFloat = 0) {
        card = box
        cardHeight = height
        minimumHeight = minimum
        if let change = disclosure, let first = change.first, first < change.end, change.region.height > 0 {
            let views = box.subviews
            following = views[change.end..<(change.followingEnd ?? views.count)].map { ($0, $0.frame.minY) }
            change.clip.clipsToBounds = true
            change.clip.wantsLayer = true
            for view in views[first..<change.end] {
                var frame = view.frame
                frame.origin.x -= change.region.minX
                frame.origin.y -= change.region.minY
                change.clip.addSubview(view)
                view.frame = frame
            }
            box.addSubview(change.clip)
            apply(change.progress)
            started = CACurrentMediaTime()
            link = displayLink(target: self, selector: #selector(advanceDisclosure))
            link?.add(to: .main, forMode: .common)
            if link == nil { finishDisclosure() }
        } else {
            stopDisclosure()
            setHeight(height)
        }
    }

    func stopDisclosure() {
        link?.invalidate()
        link = nil
        disclosure = nil
        following.removeAll()
    }

    @objc private func advanceDisclosure() {
        guard let disclosure else { return }
        let elapsed = (CACurrentMediaTime() - started) / DashboardMotion.disclosureDuration
        if elapsed >= 1 || reduceMotion { finishDisclosure(); return }
        let progress = CGFloat(1 - pow(1 - elapsed, 3))
        apply(disclosure.initial + (disclosure.target - disclosure.initial) * progress)
    }

    private func apply(_ progress: CGFloat) {
        guard let disclosure else { return }
        disclosure.progress = progress
        disclosure.chevron?.setProgress(progress)
        var clip = disclosure.region
        clip.size.height *= progress
        disclosure.clip.frame = clip
        let hidden = disclosure.region.height - clip.height
        for (view, y) in following {
            view.setFrameOrigin(.init(x: view.frame.minX, y: y - hidden))
        }
        setHeight(max(minimumHeight, cardHeight - hidden))
    }

    private func setHeight(_ height: CGFloat) {
        guard let card else { return }
        card.frame.size.height = height
        frame.size.height = card.frame.maxY
        resized?()
    }

    private func finishDisclosure() {
        guard let disclosure, let card else { return }
        if disclosure.target == 0 {
            stopDisclosure()
            populate()
        } else {
            apply(1)
            for view in disclosure.clip.subviews {
                let frame = disclosure.clip.convert(view.frame, to: card)
                card.addSubview(view, positioned: .below, relativeTo: disclosure.clip)
                view.frame = frame
            }
            disclosure.clip.removeFromSuperview()
            stopDisclosure()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finishDisclosure() }
        super.viewWillMove(toWindow: newWindow)
    }
}

private func subagentShare(_ amount: Double?, of total: Double?) -> Double? {
    guard let amount, let total, amount.isFinite, total.isFinite, total > 0 else { return nil }
    return amount / total
}

private func subagentShareText(_ share: Double?, partial: Bool = false) -> String {
    guard let share else { return "—" }
    let value = share > 0 && share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(0...1)).locale(Localization.locale))
    return partial ? "≈" + value : value
}

private func subagentCostText(_ cost: CodexSubagentCost?) -> String {
    guard let cost, let value = cost.knownEstimatedCostUsd else { return "—" }
    return (cost.unpricedTokens > 0 ? "≈" : "") + usd(value)
}

private extension UsageMetric {
    func amount(in summary: UsageSummary) -> Double? {
        self == .tokens ? Double(summary.tokens) : summary.knownEstimatedCostUsd
    }

    func fastAmount(in summary: UsageSummary) -> Double {
        self == .tokens ? Double(summary.fastTokens ?? 0) : summary.fastEstimatedCostUsd ?? 0
    }

    func fastReadout(in summary: UsageSummary) -> String? {
        guard fastAmount(in: summary) > 0 else { return nil }
        return self == .tokens
            ? LF("fast.tokens", compactTokens(summary.fastTokens ?? 0))
            : LF("fast.cost", usd(summary.fastEstimatedCostUsd))
    }
}


private struct RankingColumn {
    let groups: [UsageGroup]
    let remoteGroups: [String: [UsageGroup]]
    let kind: BrandKind
    let metric: UsageMetric
    var childModels: [String: [UsageGroup]] = [:]
    var toolReport: UsageReport? = nil
    var codexSubagents: CodexSubagentReport? = nil
    var antigravitySubagents: CodexSubagentReport? = nil
    var claudeSubagents: CodexSubagentReport? = nil
    private var sorted: [UsageGroup] {
        groups.sorted {
            let a = metric.amount(in: $0.summary) ?? -1
            let b = metric.amount(in: $1.summary) ?? -1
            return a == b ? $0.key < $1.key : a > b
        }
    }

    private struct SubagentBadgeSummary {
        let starts: Int64
        let tokens: Int64
        let cost: CodexSubagentCost?
    }

    private var modelSubagentSummaries: [String: SubagentBadgeSummary] {
        guard kind == .model else { return [:] }
        let conversations = [codexSubagents, antigravitySubagents, claudeSubagents]
            .compactMap { $0 }
            .flatMap(\.conversations)
        guard !conversations.isEmpty else { return [:] }
        var totals: [String: (starts: Int64, tokens: Int64, cost: Double, hasCost: Bool, unpriced: Int64)] = [:]
        for conversation in conversations {
            for agent in conversation.agents {
                for item in agent.models where item.tokens > 0 || (item.cost?.knownEstimatedCostUsd ?? 0) > 0 {
                    var entry = totals[item.model] ?? (0, 0, 0, false, 0)
                    entry.starts += agent.starts
                    entry.tokens += item.tokens
                    if let usd = item.cost?.knownEstimatedCostUsd {
                        entry.cost += usd
                        entry.hasCost = true
                    }
                    entry.unpriced += item.cost?.unpricedTokens ?? 0
                    totals[item.model] = entry
                }
            }
        }
        return totals.mapValues { entry in
            SubagentBadgeSummary(
                starts: entry.starts,
                tokens: entry.tokens,
                cost: entry.hasCost || entry.unpriced > 0
                    ? CodexSubagentCost(knownEstimatedCostUsd: entry.hasCost ? entry.cost : nil, unpricedTokens: entry.unpriced)
                    : nil
            )
        }
    }

    private func subagentReport(for group: UsageGroup) -> CodexSubagentReport? {
        guard kind == .tool else { return nil }
        return toolReport?.subagents(forTool: group.key)
    }

    private func subagentTitle(for group: UsageGroup) -> String {
        guard kind == .tool else { return L("subagents.card_title") }
        switch group.key {
        case "claude": return L("subagents.claude_title")
        case "antigravity", "antigravity-cli": return L("subagents.antigravity_title")
        default: return L("subagents.title")
        }
    }

    private func subagentSummary(for group: UsageGroup, modelMap: [String: SubagentBadgeSummary]) -> SubagentBadgeSummary? {
        if let report = subagentReport(for: group) {
            return SubagentBadgeSummary(starts: report.starts, tokens: report.tokens, cost: report.cost)
        }
        if kind == .model, let modelSummary = modelMap[group.key] {
            return modelSummary
        }
        return nil
    }

    private func subagentShare(_ summary: SubagentBadgeSummary, in group: UsageGroup) -> Double? {
        switch metric {
        case .tokens:
            return subagentShareValue(Double(summary.tokens), of: Double(group.summary.tokens))
        case .cost:
            return subagentShareValue(summary.cost?.knownEstimatedCostUsd, of: group.summary.knownEstimatedCostUsd)
        }
    }

    private func subagentShareValue(_ amount: Double?, of total: Double?) -> Double? {
        guard let amount, let total, amount.isFinite, total.isFinite, total > 0 else { return nil }
        return amount / total
    }

    private func subagentMetricText(_ subagents: CodexSubagentReport) -> String {
        switch metric {
        case .tokens: compactTokens(subagents.tokens)
        case .cost: subagentCostText(subagents.cost)
        }
    }

    @MainActor
    func draw(in box: OVBox, x: CGFloat, y: CGFloat, width: CGFloat, owner: OVRankings) -> CGFloat {
        let key = kind == .tool ? "field.tool" : "field.model"
        let total = groups.reduce(0.0) { $0 + (metric.amount(in: $1.summary) ?? 0) }
        let modelMap = modelSubagentSummaries
        let expanded = owner.state.expanded.contains(key)
        let items = owner.includesDetails(key) ? sorted : Array(sorted.prefix(5))
        let heading = WorkspaceType.heading
        let header = box.label(L(key), x, y, OVText.width(L(key), font: heading), 24, color: WorkspaceStyle.text, font: heading)
        header.setAccessibilityRole(.init(rawValue: "AXHeading"))
        let titleFont = WorkspaceType.compactLabel
        let rowHeight: CGFloat = 42
        var top = y + 28
        if items.isEmpty {
            box.label(L("usage.empty"), x, top + 24, width)
            return top + 64
        }
        for (index, group) in items.enumerated() {
            if index == 5 { owner.beginDisclosure(key, in: box, x: x - 12, y: top, width: width + 24) }
            let summary = group.summary
            let children = childModels[group.key] ?? []
            let agents = subagentReport(for: group)
            let expandable = agents != nil || !children.isEmpty
            let rowID = "tool:" + group.key
            let opened = owner.state.expanded.contains(rowID)
            let amount = metric.amount(in: summary)
            let partial = metric == .cost && summary.costStatus == "partial" && amount != nil
            let value = metric == .tokens ? compactTokens(summary.tokens) : (partial ? "≈" : "") + usd(amount)
            let share = amount.map { total > 0 ? $0 / total : 0 }
            let text = OVRankings.shareText(share)
            let available = width - 26 - 45
            let title = kind == .tool ? clientName(group.key) : group.key
            let remote = remoteGroups[group.key] ?? []
            let other = remote.reduce(0.0) { $0 + (metric.amount(in: $1.summary) ?? 0) }
            let otherFast = remote.reduce(0.0) { $0 + metric.fastAmount(in: $1.summary) }
            let valueWidth = OVText.width(value, font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)) + 6
            let badge = subagentSummary(for: group, modelMap: modelMap)
            let textX = x + 26
            let line = top + 8
            box.place(BrandIcon(name: group.key, kind: kind, size: 18), x, line, 18, 18)
            let naturalWidth = OVText.width(title, font: titleFont)
            let titleSpace = available - valueWidth - (expandable ? 17 : 0)
            var textWidth = min(naturalWidth, max(1, titleSpace))
            var badgeAdvance: CGFloat = 0
            if let badge {
                let fraction = subagentShare(badge, in: group)
                let partial = metric == .cost && ((badge.cost?.unpricedTokens ?? 0) > 0 || summary.unpricedTokens > 0)
                let badgeName = fraction.map { subagentShareText($0, partial: partial) } ?? badge.starts.formatted()
                let badgeWidth = OVText.width(badgeName, 10, weight: .medium) + 16
                badgeAdvance = badgeWidth + 6
                textWidth = max(1, min(naturalWidth, titleSpace - badgeAdvance))
                let detail = OVTrackingView()
                detail.place(DesktopSymbol(.subagents, size: 12), 0, 2, 12, 12)
                detail.label(badgeName, 15, 0, badgeWidth - 15, size: 10, weight: .medium)
                let heading = subagentTitle(for: group)
                detail.content = {
                    let starts = LF("subagents.started_value", badge.starts.formatted(.number.locale(Localization.locale)))
                    let details = compactTokens(badge.tokens) + " Tokens   " + subagentCostText(badge.cost) + "   " + badgeName
                    return InsightTooltipReadout(reading: .init(title: heading + "   " + starts, value: details))
                }
                box.place(detail, textX + textWidth + 5, line, badgeWidth, 16)
            }
            let name = box.label(title, textX, line, textWidth, color: WorkspaceStyle.text, font: titleFont)
            if textWidth < naturalWidth && !expandable { name.toolTip = title }
            let keyPrefix = metric.rawValue + "." + key + "." + group.key
            owner.reading(value, key: keyPrefix, in: box, right: textX + available, y: line, size: 12)
            owner.reading(text, key: keyPrefix + ".share", in: box, right: x + width, y: line, size: 11, secondary: true)
            let bar = OverviewShareBar(total: total, amount: amount ?? 0, other: other,
                                       fast: metric.fastAmount(in: summary), otherFast: otherFast, height: 3)
            bar.showsTrack = false
            if metric == .cost && !owner.multi { bar.standardColor = WorkspaceStyle.costColor }
            owner.register(bar, key: keyPrefix)
            bar.formatValue = metric == .tokens ? { compactTokens(Int64($0.rounded())) } : { usd($0) }
            box.place(bar, textX, line + 21, width - 26, 3)
            if expandable {
                let chevron = OVDisclosureChevron(expanded: opened)
                box.place(chevron, textX + textWidth + badgeAdvance + 3, line, 12, 16)
                owner.attachChevron(chevron, for: rowID)
                let button = OVButton("") { [weak owner] in owner?.toggleDisclosure(rowID) }
                button.setAccessibilityLabel([title, value, text, metric.fastReadout(in: summary) ?? ""].joined(separator: " "))
                button.setAccessibilityExpanded(opened)
                if textWidth < naturalWidth { button.toolTip = title }
                box.place(button, x - 10, top + 1, width + 20, rowHeight - 2)
            }
            top += rowHeight
            guard expandable && owner.includesDetails(rowID) else { continue }
            owner.beginDisclosure(rowID, in: box, x: x - 12, y: top, width: width + 24)
            top += 4
            if let agents {
                let badge = SubagentBadgeSummary(starts: agents.starts, tokens: agents.tokens, cost: agents.cost)
                let share = subagentShare(badge, in: group)
                let partial = metric == .cost && ((agents.cost?.unpricedTokens ?? 0) > 0 || summary.unpricedTokens > 0)
                let starts = LF("subagents.started_value", agents.starts.formatted())
                let trailing = subagentMetricText(agents) + "  " + subagentShareText(share, partial: partial)
                box.place(DesktopSymbol(.subagents, size: 14), textX, top + 1, 14, 14)
                box.label(subagentTitle(for: group) + "  " + starts, textX + 20, top, width - 62 - OVText.width(trailing, 11))
                box.label(trailing, x, top, width, align: .right)
                top += 24
            }
            for model in children.sorted(by: {
                let a = metric.amount(in: $0.summary) ?? -1
                let b = metric.amount(in: $1.summary) ?? -1
                return a == b ? $0.key < $1.key : a > b
            }) {
                let partial = metric == .cost && model.summary.costStatus == "partial"
                let text = metric == .tokens ? compactTokens(model.summary.tokens) : (partial ? "≈" : "") + usd(metric.amount(in: model.summary))
                let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                let number = OVText.width(text, font: font)
                let space = width - 56 - number
                box.place(BrandIcon(name: model.key, kind: .model, size: 14), textX, top + 1, 14, 14)
                let label = box.label(model.key, textX + 20, top, space)
                if OVText.width(model.key, 11) > space { label.toolTip = model.key }
                box.label(text, x + width - number, top, number, align: .right, font: font)
                top += 24
            }
            top += 6
            owner.endDisclosure(rowID, in: box, y: top)
        }
        if items.count > 5 { owner.endDisclosure(key, in: box, y: top) }
        if groups.count > 5 {
            let more = OVButton(L(expanded ? "action.show_less" : "action.show_all")) { [weak owner] in owner?.toggleDisclosure(key) }
            box.place(more, x, top, more.intrinsicContentSize.width + 12, 22)
            top += 22
        }
        return top
    }
}

final class OVRankings: OVDisclosureSection {
    static func shareText(_ share: Double?) -> String {
        guard let share, share.isFinite else { return "—" }
        if share > 0 && share < 0.01 { return "<1%" }
        if share > 0.99 && share < 1 { return ">99%" }
        return share.formatted(.percent.precision(.fractionLength(0)).locale(Localization.locale))
    }

    let report: UsageReport
    let local: UsageReport?
    let remote: [String: UsageReport]
    let multi: Bool
    let sideBySide: Bool
    private let panel = OVCardSurface()
    private lazy var segment = WorkspaceSegments(UsageMetric.allCases.map(\.title), selected: state.metric == .tokens ? 0 : 1, label: L("overview.sort")) { [weak self] index in
        self?.stopDisclosure()
        self?.state.metric = UsageMetric.allCases[index]
        self?.populate()
    }
    private var animate = false
    private var pending: [(DashboardRollingValue, String)] = []
    private var readings: [String: String] = [:]
    private var shares = [String: [Double]]()
    private var transitions: [(OverviewShareBar, [Double])] = []
    private var shareLink: CADisplayLink?
    private var started: CFTimeInterval = 0
    fileprivate func register(_ bar: OverviewShareBar, key: String) {
        shares[key] = bar.values
        if animate, !reduceMotion, let old = state.shares[key], old != bar.values {
            bar.interpolate(from: old, progress: 0)
            transitions.append((bar, old))
        }
    }

    @objc private func advanceShares() {
        let t = min(1, (CACurrentMediaTime() - started) / DashboardMotion.growDuration)
        if t >= 1 || reduceMotion { finishShares(); return }
        for (bar, old) in transitions { bar.interpolate(from: old, progress: 1 - pow(1 - t, 3)) }
    }
    private func finishShares() {
        shareLink?.invalidate()
        shareLink = nil
        for (bar, old) in transitions { bar.interpolate(from: old, progress: 1) }
        transitions.removeAll()
    }
    init(width: CGFloat, report: UsageReport, local: UsageReport?, remote: [String: UsageReport], multi: Bool,
         state: OVRankingState, sideBySide: Bool, range: DashboardDateSpan?) {
        self.report = report
        self.local = local
        self.remote = remote
        self.multi = multi
        self.sideBySide = sideBySide
        animate = state.range != nil && range != nil && state.range != range
        state.range = range
        super.init(width: width, state: state)
        populate()
    }
    required init?(coder: NSCoder) { nil }
    fileprivate func reading(_ value: String, key: String, in box: OVBox, right: CGFloat, y: CGFloat, size: CGFloat, secondary: Bool = false) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: secondary ? .regular : .medium)
        let width = ceil((value as NSString).size(withAttributes: [.font: font]).width) + 1
        let initial = animate && !reduceMotion ? state.displayed[key] ?? value : value
        readings[key] = value
        let color = secondary ? WorkspaceStyle.subtext : WorkspaceStyle.text
        if initial == value {
            box.label(value, right - width, y, width, 16, color: color, align: .right, font: font)
        } else {
            let wheel = DashboardRollingValue(value: initial, font: font)
            wheel.textColor = color
            pending.append((wheel, value))
            box.place(wheel, right - width, y, width, 16)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { finishShares(); return }
        if !transitions.isEmpty && shareLink == nil {
            started = CACurrentMediaTime()
            shareLink = displayLink(target: self, selector: #selector(advanceShares))
            shareLink?.add(to: .main, forMode: .common)
        }
        for (view, value) in pending { view.setValue(value, animated: true) }
        pending.removeAll()
        animate = false
    }
    override func populate() {
        finishShares()
        shares.removeAll(keepingCapacity: true)
        readings.removeAll(keepingCapacity: true)
        setAccessibilityLabel(L("overview.tools_models"))
        let box = place(panel, 0, 0, bounds.width, panel.frame.height)
        for view in box.subviews where view !== segment { view.removeFromSuperview() }
        let headingY: CGFloat = 13
        let w = sideBySide ? (bounds.width - 64) / 2 : bounds.width - 36
        box.place(segment, bounds.width - WorkspaceLayout.card - segment.frame.width, round(headingY + 12 - segment.frame.height / 2),
                  segment.frame.width, segment.frame.height)
        let comparesDevices = multi && remote.values.contains(where: \.hasOverviewUsage)
        var trailing = sideBySide && comparesDevices ? 18 + w : segment.frame.minX - WorkspaceLayout.headingGap
        if state.metric.fastAmount(in: report.summary) > 0 {
            let name = L("fast.title")
            let width = OVText.width(name, 11)
            box.label(name, trailing - width, headingY + 4, width)
            let bolt = FastMark("Tokenory.ranking.fast")
            bolt.setAccessibilityElement(false)
            box.place(bolt, trailing - width - 15, headingY + 6, 12, 12)
            trailing -= width + 28
        }
        if comparesDevices {
            box.legend([(L("cloud.overview.local"), WorkspaceStyle.localUsage, 8),
                        (L("cloud.overview.others"), WorkspaceStyle.otherDevices, 8)],
                       trailing: trailing, y: headingY + 4)
        }
        let tools = RankingColumn(groups: report.clients, remoteGroups: Dictionary(grouping: remote.values.flatMap(\.clients), by: \.key),
                                  kind: .tool, metric: state.metric, childModels: report.clientModels ?? [:], toolReport: report)
        let models = RankingColumn(groups: report.models, remoteGroups: Dictionary(grouping: remote.values.flatMap(\.models), by: \.key),
                                   kind: .model, metric: state.metric, codexSubagents: local?.codexSubagents,
                                   antigravitySubagents: multi ? local?.sharedAntigravitySubagents : local?.antigravitySubagents,
                                   claudeSubagents: multi ? local?.sharedClaudeSubagents : local?.claudeSubagents)
        let end = tools.draw(in: box, x: 18, y: headingY, width: w, owner: self)
        let toolsAnimating = sideBySide && endDisclosureColumn(in: box)
        if !sideBySide { box.separator(at: end + 9) }
        let end2 = models.draw(in: box, x: sideBySide ? 46 + w : 18, y: sideBySide ? headingY : end + 18,
                               width: w, owner: self)
        state.displayed = readings
        state.shares = shares
        finishLayout(in: box, height: max(end, end2) + 12, minimum: sideBySide ? (toolsAnimating ? end2 : end) + 12 : 0)
    }
}

final class OVSubagents: OVDisclosureSection {
    struct ToolEntry: Identifiable {
        let id: String
        let name: String
        let report: CodexSubagentReport
        let local: CodexSubagentReport?
        let awaitingLocalDetails: Bool
        let remote: [CodexSubagentReport]
        let toolTokens: Int64
    }

    let entries: [ToolEntry]
    let hasRemote: Bool
    let remoteOnly: Bool
    let overallSummary: UsageSummary
    private var totalStarts: Int64 { entries.reduce(0) { $0 + $1.report.starts } }
    private var totalTokens: Int64 { entries.reduce(0) { $0 + $1.report.tokens } }
    private var totalCost: CodexSubagentCost? {
        var known = 0.0, hasKnown = false
        var unpriced: Int64 = 0
        for entry in entries {
            if let usd = entry.report.cost?.knownEstimatedCostUsd {
                known += usd
                hasKnown = true
            }
            unpriced += entry.report.cost?.unpricedTokens ?? 0
        }
        guard hasKnown || unpriced > 0 else { return nil }
        return CodexSubagentCost(knownEstimatedCostUsd: hasKnown ? known : nil, unpricedTokens: unpriced)
    }
    private var remoteTokens: Double {
        entries.reduce(0) { sum, entry in sum + entry.remote.reduce(0) { $0 + Double($1.tokens) } }
    }
    private var remoteCost: Double {
        entries.reduce(0) { sum, entry in sum + entry.remote.compactMap { $0.cost?.knownEstimatedCostUsd }.reduce(0, +) }
    }
    private var tokensShare: Double? {
        subagentShare(Double(totalTokens), of: Double(overallSummary.tokens))
    }
    private var costShare: Double? {
        subagentShare(totalCost?.knownEstimatedCostUsd, of: overallSummary.knownEstimatedCostUsd)
    }
    private var partialCost: Bool {
        (totalCost?.unpricedTokens ?? 0) > 0 || overallSummary.unpricedTokens > 0
    }


    init?(width: CGFloat, report: UsageReport, local: UsageReport?, localAtSync: UsageReport,
          remote: [String: UsageReport], multi: Bool, remoteOnly: Bool, state: OVRankingState) {
        var list: [ToolEntry] = []
        func add(_ id: String, _ source: CodexSubagentReport?, _ localSource: CodexSubagentReport?,
                 _ atSync: CodexSubagentReport?, _ remoteSource: [CodexSubagentReport]) {
            guard let source, source.hasActivity else { return }
            let total = report.clients.reduce(Int64(0)) { sum, item in
                sum + (item.key == id || (id == "antigravity" && item.key == "antigravity-cli") ? item.summary.tokens : 0)
            }
            list.append(ToolEntry(id: id, name: clientName(id), report: source, local: localSource,
                                  awaitingLocalDetails: multi && local == nil && atSync?.hasActivity == true,
                                  remote: remoteSource, toolTokens: total))
        }
        add("codex", report.codexSubagents, local?.codexSubagents, localAtSync.codexSubagents, remote.values.compactMap(\.codexSubagents))
        add("antigravity", report.antigravitySubagents, multi ? local?.sharedAntigravitySubagents : local?.antigravitySubagents,
            localAtSync.antigravitySubagents, remote.values.compactMap(\.antigravitySubagents))
        add("claude", report.claudeSubagents, multi ? local?.sharedClaudeSubagents : local?.claudeSubagents,
            localAtSync.claudeSubagents, remote.values.compactMap(\.claudeSubagents))
        guard !list.isEmpty else { return nil }
        entries = list
        self.remoteOnly = remoteOnly
        hasRemote = multi && list.contains { !$0.remote.isEmpty }
        overallSummary = report.summary
        super.init(width: width, state: state)
        populate()
    }
    required init?(coder: NSCoder) { nil }
    override func populate() {
        subviews = []
        let width = bounds.width
        title("subagents.card_title", glyph: .subagents, note: LF("subagents.started_value", totalStarts.formatted(.number.locale(Localization.locale))))
        info(L("subagents.basis"), L("subagents.supported_only_help"), x: width - 18, y: 2)
        if hasRemote {
            legend([(L("cloud.overview.local"), WorkspaceStyle.localUsage, 8), (L("cloud.overview.others"), WorkspaceStyle.otherDevices, 8)],
                   trailing: width - 30, y: 2)
        }
        let box = card(0, 36, width, 0)
        let third = (width - 60) / 2
        for index in 0..<2 {
            let x = 18 + CGFloat(index) * (third + 24)
            let value = index == 0 ? totalTokens.formatted(.number.locale(Localization.locale)) : subagentCostText(totalCost)
            let fraction = index == 0 ? tokensShare : costShare
            let other = index == 0 ? subagentShare(remoteTokens, of: Double(overallSummary.tokens)) :
                subagentShare(remoteCost, of: overallSummary.knownEstimatedCostUsd)
            let color = index == 0 ? (remoteOnly ? WorkspaceStyle.otherDevices : WorkspaceStyle.localUsage) : WorkspaceStyle.costColor
            box.label(L(index == 0 ? "usage.tokens" : "cost.estimate"), x, 18, third)
            box.label(value, x, 37, third - 55, 22, color: WorkspaceStyle.text, font: DisplayNumberFont.native(size: 15))
            box.label(subagentShareText(fraction, partial: index == 1 && partialCost), x, 40, third, align: .right)
            if hasRemote {
                box.place(OverviewShareBar(total: 1, amount: fraction ?? 0, other: other ?? 0), x, 64, third, 4)
            } else {
                box.swatch(color.withAlphaComponent(0.08), x, 64, third, 4)
                box.swatch(color.withAlphaComponent(0.7), x, 64, third * min(1, fraction ?? 0), 4)
            }
        }
        box.separator(at: 82)
        var y: CGFloat = 90
        let hoverInsetX: CGFloat = 12
        for entry in entries {
            let key = "sub:" + entry.id
            let expanded = state.expanded.contains(key)
            let canOpen = entry.awaitingLocalDetails || entry.local?.conversations.isEmpty == false
            let cost = entry.report.tokens == 0 && (entry.report.cost?.unpricedTokens ?? 0) == 0 ? usd(0) : subagentCostText(entry.report.cost)
            let percent = subagentShare(Double(entry.report.tokens), of: Double(entry.toolTokens)).map { subagentShareText($0) } ?? "0%"
            let starts = LF("subagents.started_value", entry.report.starts.formatted())
            let rowHeight: CGFloat = 44
            let contentY = y + (rowHeight - 16) / 2
            box.place(BrandIcon(name: entry.id, kind: .tool, size: 16), 18, contentY, 16, 16)
            box.label(entry.name + "   " + starts, 44, contentY, width - 308, size: 12, weight: .medium, color: WorkspaceStyle.text)
            box.label(compactTokens(entry.report.tokens), width - 251, contentY, 80, size: 12, color: WorkspaceStyle.text, align: .right)
            box.label(cost, width - 163, contentY, 66, size: 12, align: .right)
            box.label(percent, width - 89, contentY, 45, align: .right)
            if canOpen {
                let chevron = OVDisclosureChevron(expanded: expanded)
                box.place(chevron, width - 32, y + (rowHeight - 16) / 2, 16, 16)
                attachChevron(chevron, for: key)
                let button = OVButton("") { [weak self] in self?.toggleDisclosure(key) }
                button.setAccessibilityLabel(entry.name)
                button.setAccessibilityExpanded(expanded)
                box.place(button, 18 - hoverInsetX, y, width - 36 + hoverInsetX * 2, rowHeight)
            }
            y += rowHeight + 4
            guard canOpen && includesDetails(key) else { continue }
            beginDisclosure(key, in: box, x: 0, y: y, width: width)
            guard let local = entry.local else {
                let wait = NSProgressIndicator()
                wait.style = .spinning
                wait.controlSize = .small
                box.place(wait, 34, y + 4, 16, 16)
                wait.startAnimation(nil)
                y += 28
                endDisclosure(key, in: box, y: y)
                continue
            }
            for conversation in local.conversations {
                let id = key + ":" + conversation.id
                let title = conversation.title.flatMap { $0.isEmpty ? nil : $0 } ?? LF("subagents.untitled", String(conversation.id.prefix(8)))
                let opened = state.expanded.contains(id)
                let content = [conversation.mainTokens.map { compactTokens($0) }, conversation.mainTurns.map { LF("subagents.main_turns", $0.formatted()) }].compactMap { $0 }
                let details = content.isEmpty ? "" : "   " + L("subagents.main") + " " + content.joined(separator: " · ")
                let conversationLeading: CGFloat = 34
                let padY: CGFloat = 10
                let lineY = y + padY
                box.label(title + details, conversationLeading, lineY, width - conversationLeading - 138, size: 12, color: WorkspaceStyle.text)
                box.label(LF("subagents.started_value", conversation.starts.formatted()), width - 133, lineY, 115, align: .right)
                for m in 0..<2 {
                    let span = (width - conversationLeading - 18 - 18) / 2
                    let x = conversationLeading + CGFloat(m) * (span + 18)
                    let zero = conversation.tokens == 0 && (conversation.cost?.unpricedTokens ?? 0) == 0
                    let val = m == 0 ? conversation.tokens.formatted() : (zero ? usd(0) : subagentCostText(conversation.cost))
                    let f: Double? = m == 0 ? (subagentShare(Double(conversation.tokens), of: Double(local.tokens)) ?? 0)
                        : (subagentShare(conversation.cost?.knownEstimatedCostUsd, of: local.cost?.knownEstimatedCostUsd) ?? (zero ? 0 : nil))
                    let part = m == 1 && ((conversation.cost?.unpricedTokens ?? 0) > 0 || (local.cost?.unpricedTokens ?? 0) > 0)
                    let shade = m == 0 ? WorkspaceStyle.localUsage : WorkspaceStyle.costColor
                    box.label(L(m == 0 ? "usage.tokens" : "cost.estimate") + "  " + val, x, lineY + 22, span - 60)
                    box.label(subagentShareText(f, partial: part), x + span - 60, lineY + 22, 60, align: .right)
                    box.swatch(shade.withAlphaComponent(0.08), x, lineY + 42, span, 4)
                    box.swatch(shade.withAlphaComponent(0.7), x, lineY + 42, span * min(1, f ?? 0), 4)
                }
                let convHeight: CGFloat = 46 + padY * 2
                let button = OVButton("") { [weak self] in self?.toggleDisclosure(id) }
                button.setAccessibilityLabel(title)
                button.setAccessibilityExpanded(opened)
                box.place(button, conversationLeading - hoverInsetX, y, width - conversationLeading - 18 + hoverInsetX * 2, convHeight)
                y += convHeight + 4
                if includesDetails(id) {
                    beginDisclosure(id, in: box, x: 0, y: y, width: width)
                    for agent in conversation.agents {
                        let cleaned = agent.name?.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t\n"))
                        let name = cleaned.flatMap { $0.isEmpty ? nil : $0 } ?? LF("subagents.unnamed", String(agent.id.prefix(8)))
                        func line(_ model: String, _ tokens: Int64, _ cost: String) {
                            box.label(name + "   " + model, 50, y, width - 246, weight: .medium)
                            box.label(tokens.formatted(), width - 190, y, 90, color: WorkspaceStyle.text, align: .right)
                            box.label(cost, width - 96, y, 76, align: .right)
                            y += 23
                        }
                        if agent.models.isEmpty { line("", 0, usd(0)) }
                        for model in agent.models { line(model.model, model.tokens, subagentCostText(model.cost)) }
                    }
                    y += 8
                    endDisclosure(id, in: box, y: y)
                }
            }
            endDisclosure(key, in: box, y: y)
        }
        finishLayout(in: box, height: y + 14)
    }
}
