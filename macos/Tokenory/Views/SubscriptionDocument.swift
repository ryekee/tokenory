// [INPUT]: A single service, its measured windows, the selected local scope and matched weekly totals.
// [OUTPUT]: Fixed-height selector, allowance dial, aligned cycle ledger and content-sized recovery actions.
// [POS]: This view has no I/O. Smart labels expose totals, calculation details and sign-in recovery on demand.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

struct SubscriptionDetailState: Equatable {
    // Empty add-ons should never displace the weekly history. Zero balances,
    // zero spend and the actual quota still belong in the primary comparison.
    var secondaryDetails: [SubscriptionMetric] {
        guard lane?.remaining != nil, let sample else { return [] }
        return sample.metrics.filter {
            ($0.label == "subscription.metric.credits" || $0.label == "subscription.metric.resets") && $0.value == "0"
        }
    }

    let service: SubscriptionProvider?
    let sample: SubscriptionReading?
    let lane: SubscriptionWindow?
    let periods: SubscriptionPeriods?
    let scope: SubscriptionScope?
    let customTool: String?
    let report: SubscriptionUsageReport?
    let ledgerFailed: Bool
    let pending: Bool
    let failed: Bool
    let loginFailed: Bool
    let loginInProgress: Bool
    let catalogFailed: Bool
    let archiveFailed: Bool
    let minute: Int
}

/// One horizontal set of choices at every width. A single pool keeps its
/// selected appearance. Only choices that do not fit need the overflow list.
final class SubscriptionLanes: TopView {
    struct Option {
        let id: String
        let title: String
        let compact: String
        let summary: String
        let detail: String
        var hint: String { [summary, detail].filter { !$0.isEmpty }.joined(separator: " · ") }
    }

    let selection: String

    init(frame: NSRect, options: [Option], selection: String, change: @escaping (String) -> Void) {
        self.selection = selection
        super.init(frame: frame)
        setAccessibilityIdentifier("subscription-lanes")
        setAccessibilityLabel(L("subscription.quota"))
        setAccessibilityHelp(options.map(\.hint).joined(separator: "\n"))
        guard let current = options.firstIndex(where: { $0.id == selection }) else { return }
        let font = WorkspaceType.compactLabel
        let gap: CGFloat = 3
        let gaps = CGFloat(options.count - 1) * gap
        var titles = options.map(\.title)
        var widths = titles.map { max(48, ceil(OVText.width($0, font: font)) + 20) }
        if widths.reduce(0, +) + gaps > bounds.width,
           options.count <= 2 || (widths.max() ?? 0) + 30 > bounds.width {
            // Reserve two directly clickable choices on compact windows. Tighten
            // padding and cadence before ever shortening a model family.
            titles = options.map(\.compact)
            widths = titles.map { max(38, ceil(OVText.width($0, font: font)) + 12) }
        }
        let fits = widths.reduce(0, +) + gaps <= bounds.width
        let overflow = !fits && options.count > 2
        let room = max(0, bounds.width - (overflow ? 30 : 0))
        var visible = Array(options.indices)
        if overflow {
            // Keep the selected pool visible even after choosing a long model name.
            visible = [current]
            var space = room - widths[current]
            for i in options.indices where i != current && widths[i] + gap <= space {
                visible.append(i)
                space -= widths[i] + gap
            }
            visible.sort()
        }
        var x: CGFloat = 0
        for index in visible {
            let entry = options[index]
            let isActive = index == current
            var w = min(widths[index], room)
            if options.count == 2 && !fits {
                let other = widths[1 - index]
                let half = (room - gap) / 2
                w = min(widths[index], max(half, room - gap - other))
            }
            let rect = NSRect(x: x, y: 0, width: w, height: bounds.height)
            let button = ActionButton("") { if !isActive { change(entry.id) } }
            button.isBordered = false
            button.hoverBackground = !isActive
            button.frame = rect
            if isActive {
                let bg = PrefSurface(WorkspaceStyle.selection.withAlphaComponent(0.12), radius: 7)
                bg.frame = rect
                addSubview(bg)
            }
            button.title = titles[index]
            button.font = font
            button.lineBreakMode = .byTruncatingTail
            button.contentTintColor = isActive ? WorkspaceStyle.selectedText : WorkspaceStyle.controlSecondary
            button.toolTip = entry.hint
            button.setAccessibilityIdentifier("subscription-lane-" + entry.id)
            button.setAccessibilityLabel(entry.title)
            button.setAccessibilityHelp(entry.hint)
            button.setAccessibilitySelected(isActive)
            if options.count == 1 { button.setAccessibilityRole(.staticText) }
            addSubview(button)
            x += w + gap
        }
        if overflow {
            let more = ActionButton("…") {}
            more.frame = .init(x: x, y: 0, width: 27, height: bounds.height)
            more.isBordered = false
            more.toolTip = L("subscription.quota")
            more.setAccessibilityIdentifier("subscription-other-lanes")
            more.setAccessibilityLabel(L("subscription.quota"))
            more.invoke = { [weak more] in
                let rows = UI.column([], gap: 2, inset: 6)
                for entry in options {
                    let row = ChoiceRow(entry.summary, selected: entry.id == selection, subtitle: entry.detail) { [weak more] in
                        more?.popup?.performClose(nil)
                        if entry.id != selection { change(entry.id) }
                    }
                    row.toolTip = entry.hint
                    row.setAccessibilityLabel(entry.hint)
                    row.setAccessibilityIdentifier("subscription-lane-choice-" + entry.id)
                    rows.addWide(row)
                }
                let scroll = UI.scroll(rows)
                scroll.sized(316)
                scroll.heightAnchor.constraint(equalToConstant: min(300, CGFloat(options.count) * 46 + 10)).isActive = true
                more?.present(scroll, edge: .maxY)
            }
            addSubview(more)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// A disclosure in the overview's existing scroll document. The dial describes
/// the selected provider window; only dated weekly windows get a "Used" column.
final class SubscriptionDocument: NativeCard {
    var onRetryCatalog: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onSettings: () -> Void = {}
    var onSelectTool: (String, String?) -> Void = { _, _ in }
    var onClose: () -> Void = {}
    var onLane: (String) -> Void = { _ in }
    private let inset: CGFloat = 18
    private var full: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = WorkspaceStyle.accountSurface
        strokeColor = WorkspaceStyle.localUsage.withAlphaComponent(0.14)
        showsShadow = false
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func populate(_ state: SubscriptionDetailState, width: CGFloat) {
        subviews.forEach { $0.removeFromSuperview() }
        full = width
        frame.size = .init(width: width, height: 120)
        let now = Date()
        let fresh = !state.failed && state.sample?.isFresh(at: now) == true
        let current = fresh && (state.lane?.resetsAt ?? .distantFuture) > now
        let inner = full - 2 * inset
        let wide = inner >= 472
        let gutter: CGFloat = inner < 580 ? 22 : 32
        let summaryWidth = wide ? min(210, max(130, (inner * 0.256).rounded())) : inner
        let tableX = wide ? inset + summaryWidth + gutter : inset
        let start = heading(state, now: now, fresh: fresh, tableStart: wide ? tableX : inset + 140)
        guard let service = state.service else {
            placeholder(state, y: start)
            return
        }
        let access = SubscriptionAccess(service.provider)
        let tableWidth = full - tableX - inset
        let tableHeight: CGFloat = 179
        let hasDial = state.lane?.remaining != nil
        let metrics = state.sample?.metrics ?? []
        let primary = hasDial ? nil : state.sample?.availableBalance ?? metrics.first
        let secondary = state.secondaryDetails
        let extra = metrics.filter { $0 != primary && !secondary.contains($0) }
        let hasLeft = hasDial || primary != nil
        let hasTable = state.periods != nil && state.scope != nil
        let sideBySide = wide && hasLeft && hasTable
        let chartHeight: CGFloat = sideBySide ? tableHeight : (hasDial ? 112 : 66)
        let reading = NSRect(x: inset, y: start, width: sideBySide ? summaryWidth : inner, height: chartHeight)
        if hasDial, let lane = state.lane, let sample = state.sample {
            dial(lane, sample, now: now, current: current, frame: reading, vertical: sideBySide)
        } else if let primary {
            balance(primary, in: reading, vertical: sideBySide, fresh: fresh)
        }
        var y = start + (hasLeft ? chartHeight : 0)
        if let periods = state.periods, hasTable {
            if sideBySide {
                rule(.init(x: tableX - gutter / 2, y: start + 4, width: 1, height: tableHeight - 8))
            } else if hasLeft { y += 14 }
            let rect = NSRect(x: sideBySide ? tableX : inset, y: sideBySide ? start : y,
                              width: sideBySide ? tableWidth : inner, height: tableHeight)
            weeklyHistory(state, periods: periods, frame: rect)
            y = rect.maxY
        }
        if !extra.isEmpty {
            for metric in extra {
                y += 8
                rule(.init(x: inset, y: y, width: inner, height: 1))
                label(metricTitle(metric), x: inset, y: y + 9, w: inner * 0.58, size: 12, color: WorkspaceStyle.subtext)
                label(metric.value, x: inset + inner * 0.58, y: y + 9, w: inner * 0.42, weight: .medium, align: .right, digits: true)
                y += 27
            }
        }
        if state.pending && !hasLeft && !hasTable {
            loading(at: y)
            y += 56
        }
        // The quiet path has no footer. Surface the specific recovery only when it applies.
        if state.failed || state.loginFailed {
            let key = state.loginFailed ? "subscription.loginFailed" :
                (access == .arkCLI ? "subscription.arkHelp" : "subscription.connectHelp")
            if access == .automatic, service.supportsBrowserLogin || !service.credentialKinds.isEmpty {
                let login = Pref.button(L("subscription.authMenu"), onSettings)
                login.setAccessibilityIdentifier("subscription-recover-login")
                login.toolTip = L(key)
                y += message(L("subscription.connectionIssue"), at: y, warning: true, action: login)
            } else {
                y += message(L(key), at: y, warning: true)
            }
        } else if access == .manualCostExplorer && state.sample == nil {
            y += message(L("subscription.awsHelp"), at: y)
        } else if let sample = state.sample, let blocking = sample.blockingMonthlyQuota(at: now),
                  current && blocking.id != state.lane?.id {
            y += message(L("subscription.monthlyBlockedHelp"), at: y, warning: true)
        } else if state.lane != nil && !hasDial && metrics.isEmpty {
            y += message(L("subscription.noPercentage"), at: y)
        } else if state.sample != nil && !hasLeft && metrics.isEmpty {
            y += message(L("subscription.noQuota"), at: y)
        }
        if state.periods != nil && state.scope == nil {
            let pick = Pref.subscriptionTool(id: service.provider, name: service.displayName, tool: nil) { [onSelectTool] in
                onSelectTool(service.provider, $0)
            }
            pick.setAccessibilityIdentifier("subscription-pick-tool")
            pick.toolTip = L("subscription.noScope")
            let size = pick.intrinsicContentSize
            pick.frame = .init(x: ((full - size.width) / 2).rounded(), y: y + 10, width: size.width, height: size.height)
            addSubview(pick)
            y = pick.frame.maxY + 4
        }
        if state.archiveFailed { y += message(L("subscription.noArchive"), at: y, warning: true) }
        if state.ledgerFailed { y += message(L("subscription.ledgerFailed"), at: y, warning: true) }
        frame.size.height = y + 14
    }

    @discardableResult private func label(
        _ text: String, parent: NSView? = nil, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat = 19,
        size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = WorkspaceStyle.text,
        align: NSTextAlignment = .left, digits: Bool = false
    ) -> NSTextField {
        let field = UI.label(text, size, weight, color)
        field.font = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : WorkspaceStyle.rounded(size, weight)
        field.alignment = align
        field.frame = NSRect(x: x, y: y, width: max(0, w), height: h)
        if field.intrinsicContentSize.width > w { field.toolTip = text }
        (parent ?? self).addSubview(field)
        return field
    }

    private func rule(_ rect: NSRect, parent: NSView? = nil) {
        let line = PrefSurface(WorkspaceStyle.rowHairline)
        line.frame = rect
        (parent ?? self).addSubview(line)
    }

    private func message(_ text: String, at y: CGFloat, warning: Bool = false, action: NSView? = nil) -> CGFloat {
        let field = UI.label(text, 12, .regular, warning ? WorkspaceStyle.warning : WorkspaceStyle.subtext, wrap: true)
        let actionWidth = action?.intrinsicContentSize.width ?? 0
        let width = full - 2 * inset - (action == nil ? 0 : actionWidth + Pref.controlGap)
        let height = ceil(field.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude)).height) + 1
        let row = max(height, action == nil ? 0 : Pref.controlHeight)
        field.frame = NSRect(x: inset, y: y + 8 + (row - height) / 2, width: width, height: height)
        addSubview(field)
        if let action {
            action.frame = .init(x: full - inset - actionWidth, y: y + 8 + (row - Pref.controlHeight) / 2,
                                 width: actionWidth, height: Pref.controlHeight)
            addSubview(action)
        }
        return row + 8
    }

    private func loading(at y: CGFloat) {
        let spinner = UI.spinner()
        spinner.frame = NSRect(x: full / 2 - 8, y: y + 18, width: 16, height: 16)
        addSubview(spinner)
        spinner.startAnimation(nil)
    }

    private func placeholder(_ state: SubscriptionDetailState, y: CGFloat) {
        if state.catalogFailed {
            let retry = ActionButton.command(L("action.retry"), action: onRetryCatalog)
            retry.setAccessibilityIdentifier("subscription-retry-catalog")
            retry.frame.origin = NSPoint(x: full - inset - retry.frame.width, y: y + 6)
            addSubview(retry)
            label(L("subscription.catalogError"), x: inset, y: y + 9,
                  w: retry.frame.minX - inset - 10, weight: .medium).toolTip = L("subscription.catalogHelp")
        } else { loading(at: y) }
        frame.size.height = y + 62
    }

    private func icon(_ glyph: DesktopLineGlyph, _ title: String, id: String, end: CGFloat, action: @escaping () -> Void) -> ActionButton {
        let button = ActionButton("", action: action)
        button.image = UI.line(glyph, size: 14)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = WorkspaceStyle.subtext
        button.setAccessibilityIdentifier(id)
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.frame = .init(x: end - 28, y: 11, width: 28, height: 28)
        addSubview(button)
        return button
    }

    private func heading(_ state: SubscriptionDetailState, now: Date, fresh: Bool, tableStart: CGFloat) -> CGFloat {
        let close = icon(.close, L("subscription.collapse"), id: "subscription-collapse", end: full - 10, action: onClose)
        guard let service = state.service else { return 40 }
        let refresh = icon(.refresh, L("subscription.refresh"), id: "subscription-refresh",
                           end: close.frame.minX - 2, action: onRefresh)
        if let sample = state.sample {
            refresh.toolTip = [L("subscription.refresh"), LF("subscription.updated", SubscriptionText.date(sample.updatedAt))]
                .joined(separator: " · ")
            refresh.setAccessibilityHelp(refresh.toolTip)
        }
        if SubscriptionAccess(service.provider) == .manualCostExplorer {
            refresh.title = L("subscription.checkOnce")
            refresh.setAccessibilityLabel(refresh.title)
            refresh.toolTip = L("subscription.awsHelp")
            refresh.image = nil
            refresh.imagePosition = .noImage
            refresh.isBordered = true
            let end = refresh.frame.maxX
            let width = ceil(refresh.intrinsicContentSize.width) + 4
            refresh.frame = .init(x: end - width, y: 11, width: width, height: 28)
        }
        if state.pending {
            refresh.isEnabled = false
            refresh.isHidden = true
            let spinner = UI.spinner()
            spinner.frame = .init(x: refresh.frame.midX - 8, y: refresh.frame.midY - 8, width: 16, height: 16)
            addSubview(spinner)
            spinner.startAnimation(nil)
        }
        let info = icon(.info, L("subscription.basis"), id: "subscription-info", end: refresh.frame.minX - 2, action: {})
        let note = explanation(state)
        info.setAccessibilityHelp(note)
        info.invoke = { [weak info] in
            let text = Pref.note(note, selectable: true)
            text.preferredMaxLayoutWidth = 272
            let content = NSView()
            Pref.pin(text.sized(272), in: content, x: 15, y: 13)
            info?.present(content, edge: .maxY)
        }
        let logo = BrandIcon(name: service.provider, kind: Brand.toolSlugs[service.provider] == nil ? .provider : .tool, size: 20)
        logo.frame.origin = .init(x: inset, y: 15)
        addSubview(logo)
        // Keep brand and selector on the same two-column grid as the dial and ledger.
        // Reserve the clock's width before sizing the controls, even when it says "today".
        let x = logo.frame.maxX + 8
        let end = info.frame.minX - 10
        let compact = full < 625
        let selectorX = min(tableStart - 8, max(x + 96, end - (compact ? 256 : 280)))
        let nameEnd = state.lane == nil ? end : selectorX - 8
        let name = label(service.displayName, x: x, y: 14, w: nameEnd - x, h: 23, size: 16, weight: .semibold)
        name.setAccessibilityIdentifier("subscription-name")
        guard let sample = state.sample, let active = state.lane else { return 52 }
        let current = fresh && (active.resetsAt ?? .distantFuture) > now
        let reset: String
        if current, let date = active.resetsAt {
            let style = active.isRolling ? "subscription.nextRefillShort" : "subscription.resetShort"
            reset = LF(style, SubscriptionText.shortDate(date, clockOnly: Localization.reportingCalendar.isDateInToday(date)))
        } else if !current {
            reset = LF("subscription.updated", SubscriptionText.shortDate(sample.updatedAt))
        } else {
            reset = SubscriptionText.nextChange(active)
        }
        let clockWidth = min(compact ? 144 : 166, max(0, end - selectorX - 154))
        let time = label(reset, x: end - clockWidth, y: 16, w: clockWidth, h: 19, size: compact ? 11 : 12,
                         weight: .medium, color: WorkspaceStyle.subtext, align: .right, digits: true)
        if time.intrinsicContentSize.width > clockWidth, let date = active.resetsAt, current {
            let key = active.isRolling ? "subscription.nextRefillShort" : "subscription.resetShort"
            let concise = Date.FormatStyle(locale: Localization.locale, timeZone: .autoupdatingCurrent)
                .month(.defaultDigits).day().hour().minute()
            let stamp = date.formatted(concise)
            time.stringValue = LF(key, stamp)
            if time.intrinsicContentSize.width > clockWidth { time.stringValue = stamp }
        }
        time.setAccessibilityIdentifier("subscription-countdown")
        time.setAccessibilityLabel(reset)
        time.toolTip = current ? [SubscriptionText.nextChange(active), SubscriptionText.countdown(active, now: now)]
            .compactMap { $0 }.joined(separator: " · ") : L("subscription.lastReading")
        time.setAccessibilityHelp(time.toolTip)
        let room = max(0, time.frame.minX - 8 - selectorX)
        let windows = sample.windows.sorted { a, b in a.isWeekly && !b.isWeekly }
        let sharedCadence = Set(windows.map(\.windowMinutes)).count == 1 && windows.count > 1
        let choices = windows.map { window -> SubscriptionLanes.Option in
            let expired = !fresh || (window.resetsAt ?? .distantFuture) <= now
            let full = SubscriptionText.title(window)
            let amount = !expired ? window.remaining.map(SubscriptionText.percent) : nil
            let hint = amount.map { LF("subscription.sidebarLeft", full, $0) }
                ?? [full, expired ? L("subscription.stale") : nil].compactMap { $0 }.joined(separator: " · ")
            let title = sharedCadence ? window.modelGroup.map(SubscriptionText.family) ?? SubscriptionText.shortTitle(window)
                                      : SubscriptionText.shortTitle(window)
            var compact = title.replacingOccurrences(of: " / ", with: "/")
            if let group = window.modelGroup, group != .codexMain, !sharedCadence,
               window.isWeekly || window.windowMinutes == 300 {
                let family = SubscriptionText.family(group).replacingOccurrences(of: " / ", with: "/")
                compact = family + " " + L(window.windowMinutes == 300 ? "subscription.hoursCompact" : "subscription.weekCompact")
            }
            return .init(id: window.id, title: title, compact: compact, summary: hint, detail: SubscriptionText.nextChange(window))
        }
        let picker = SubscriptionLanes(frame: .init(x: selectorX, y: 13, width: room, height: 24),
                                       options: choices, selection: active.id, change: onLane)
        addSubview(picker)
        return 52
    }

    private func dial(_ lane: SubscriptionWindow, _ reading: SubscriptionReading, now: Date,
                      current: Bool, frame rect: NSRect, vertical: Bool) {
        guard let remaining = lane.remaining else { return }
        let pace = current ? SubscriptionPace(lane, reading: reading, now: now) : nil
        let depleted = current && !reading.isEstimated && remaining == 0
        let lead = pace?.earlyBy
        let tint = !current ? WorkspaceStyle.subtext : lead != nil ? WorkspaceStyle.fastUsage : WorkspaceStyle.localUsage
        let panel = TopView(frame: rect)
        panel.setAccessibilityIdentifier("subscription-quota")
        addSubview(panel)
        let side: CGFloat = vertical ? 116 : 106
        let budget = pace.flatMap { SubscriptionText.budget(lane, pace: $0, now: now) }
        let count = (budget == nil ? 0 : 1) + (lead == nil ? 0 : 1)
        let centerX = vertical || count == 0 ? rect.width / 2 : side / 2 + 6
        let centerY = vertical && count > 0 ? side / 2 + (count == 2 ? 2 : 12) : rect.height / 2
        let dial = QuotaDial(remaining: remaining, reference: pace.map { 100 - $0.elapsedPercent }, tint: tint,
                             track: WorkspaceStyle.text.withAlphaComponent(0.10), thickness: 8)
        dial.frame = .init(x: centerX - side / 2, y: centerY - side / 2, width: side, height: side)
        panel.addSubview(dial)
        let basis = pace.map { LF("subscription.target", SubscriptionText.percent(100 - $0.elapsedPercent)) }
        dial.toolTip = basis.map { $0 + "\n" + L("subscription.paceHelp") }
        let amount = (reading.isEstimated ? "≈" : "") + SubscriptionText.percent(remaining)
        let primary = label(amount, parent: panel, x: centerX - 42, y: centerY - 25, w: 84, h: 35,
                            size: 24, weight: .semibold, color: current ? WorkspaceStyle.text : WorkspaceStyle.subtext,
                            align: .center)
        for size: CGFloat in [25, 22, 19, 16, 14] {
            primary.font = DisplayNumberFont.native(size: size)
            if primary.intrinsicContentSize.width <= primary.frame.width { break }
        }
        primary.setAccessibilityIdentifier("subscription-remaining")
        primary.setAccessibilityLabel(LF("subscription.leftCaption", SubscriptionText.title(lane)))
        primary.setAccessibilityHelp(dial.toolTip)
        primary.toolTip = dial.toolTip
        let caption = !current ? "subscription.stale" : depleted ? "subscription.exhausted" : "subscription.remainingShort"
        let title = label(L(caption), parent: panel,
                          x: centerX - 41, y: centerY + 8, w: 82, h: 17, size: 11, weight: .medium,
                          color: depleted ? WorkspaceStyle.warning : WorkspaceStyle.subtext, align: .center)
        title.setAccessibilityIdentifier("subscription-remaining-title")
        title.toolTip = current ? dial.toolTip : L("subscription.lastReading")
        guard count > 0 else { return }
        let x: CGFloat = vertical ? 0 : dial.frame.maxX + 26
        let width = rect.width - x
        let align: NSTextAlignment = vertical ? .center : .left
        let step: CGFloat = vertical ? 23 : 26
        let origin = vertical ? (side + rect.height) / 2 : centerY
        var y = (origin - (CGFloat(count - 1) * step + 19) / 2).rounded()
        if let budget {
            let daily = (lane.resetsAt ?? now).timeIntervalSince(now) > 86_400
            let text = LF(daily ? "subscription.perDay" : "subscription.perHour", budget.value)
            let figure = label(text, parent: panel, x: x, y: y, w: width, h: 21, size: 13, weight: .semibold, align: align)
            figure.font = DisplayNumberFont.native(size: 13)
            if figure.intrinsicContentSize.width > width { figure.font = DisplayNumberFont.native(size: 11) }
            figure.setAccessibilityIdentifier("subscription-budget")
            figure.setAccessibilityLabel(budget.title)
            figure.setAccessibilityValue(budget.value)
            figure.setAccessibilityHelp(L("subscription.budgetHelp"))
            figure.toolTip = L("subscription.budgetHelp")
            y += step
        }
        if let lead {
            let text = LF("subscription.lead", SubscriptionText.duration(lead))
            let caution = label(text, parent: panel, x: x, y: y, w: width, size: 12, weight: .medium,
                                color: WorkspaceStyle.warning, align: align)
            caution.setAccessibilityIdentifier("subscription-forecast")
            if let date = pace?.projectedEnd { caution.toolTip = LF("subscription.forecastAt", SubscriptionText.shortDate(date)) }
        }
    }

    private func weeklyHistory(_ state: SubscriptionDetailState, periods: SubscriptionPeriods, frame rect: NSRect) {
        let panel = TopView(frame: rect)
        panel.setAccessibilityIdentifier("subscription-history")
        panel.setAccessibilityLabel(L(periods.resetAligned ? "subscription.localWeek" : "subscription.localRolling"))
        addSubview(panel)
        let width = rect.width
        let starts = periods.resetAligned ? [0, width * 0.326, width * 0.495, width * 0.735, width]
                                          : [0, width * 0.40, width * 0.40, width * 0.68, width]
        let period = periods.resetAligned && state.lane?.isWeekly != true
            ? "subscription.weekly" : "subscription.period"
        let headers = [period, "subscription.usedShort", "subscription.localTokens", "subscription.cost"]
        let indices = headers.indices.filter { $0 != 1 || periods.resetAligned }
        for index in indices {
            let name = L(headers[index])
            let header = label(name, parent: panel, x: starts[index], y: 2,
                               w: starts[index + 1] - starts[index], size: 11, weight: .medium,
                               color: WorkspaceStyle.subtext, align: index == 0 ? .left : .right)
            if index == 1 { header.toolTip = L("subscription.lastHelp") }
            if index == 0 {
                header.setAccessibilityIdentifier("subscription-period-title")
                header.toolTip = panel.accessibilityLabel()
            }
            if index == 3 { header.toolTip = L("subscription.localHelp") }
        }
        for (i, row) in periods.periods.enumerated() {
            let range = SubscriptionRange(from: row.start, to: row.end)
            let total = state.report?.windows.first { $0.fromMs == range.fromMs && $0.toMs == range.toMs }
            let top = 24 + CGFloat(i) * 31
            rule(NSRect(x: 0, y: top, width: width, height: 1), parent: panel)
            let hasUsage = (total?.recordCount ?? 0) > 0
            let waiting = state.report == nil && !state.ledgerFailed
            let values = [
                SubscriptionText.period(row, narrow: starts[1] < 164), SubscriptionText.percent(row.usedPercent),
                hasUsage ? compactTokens(total?.tokens ?? 0) : waiting ? "…" : "—",
                waiting ? "…" : SubscriptionText.amount(total)
            ]
            for index in indices {
                let live = i == 0 && index >= 2 && hasUsage
                let field = label(values[index], parent: panel, x: starts[index], y: top + 6,
                                  w: starts[index + 1] - starts[index], h: 20,
                                  size: width < 455 ? 12 : 13, weight: i == 0 ? .semibold : .regular,
                                  color: live ? (index == 2 ? WorkspaceStyle.selection : WorkspaceStyle.costColor) : (i == 0 ? WorkspaceStyle.text : WorkspaceStyle.subtext),
                                  align: index == 0 ? .left : .right, digits: true)
                if i == 0, index >= 1 {
                    field.font = DisplayNumberFont.native(size: width < 420 ? 12 : 13)
                    if field.intrinsicContentSize.width > field.frame.width { field.font = DisplayNumberFont.native(size: 11) }
                }
                field.setAccessibilityIdentifier("subscription-week-\(i)-\(index)")
                field.setAccessibilityLabel(L(headers[index]))
                field.setAccessibilityValue(values[index])
                switch index {
                case 0: field.toolTip = SubscriptionText.rangeHelp(row)
                case 1: field.toolTip = row.observedAt.map { LF("subscription.updated", SubscriptionText.date($0)) }
                        ?? L("subscription.notObserved")
                case 2:
                    if let total, hasUsage { field.toolTip = total.tokens.formatted(.number.locale(Localization.locale)) }
                    else if !waiting { field.toolTip = L("subscription.noRecords") }
                default:
                    if let total, total.unpricedTokens > 0 { field.toolTip = LF("usage.unpriced", compactTokens(total.unpricedTokens)) }
                }
                field.setAccessibilityHelp(field.toolTip)
            }
        }
    }

    private func metricTitle(_ metric: SubscriptionMetric) -> String {
        SubscriptionText.metric(metric) + (metric.period.map { " · " + SubscriptionText.periodCaption($0) } ?? "")
    }

    private func balance(_ metric: SubscriptionMetric, in rect: NSRect, vertical: Bool, fresh: Bool) {
        let align: NSTextAlignment = vertical ? .center : .left
        let top = rect.midY - 29
        let title = label(metricTitle(metric), x: rect.minX, y: top, w: rect.width, size: 12,
                          weight: .medium, color: WorkspaceStyle.subtext, align: align)
        let value = label(metric.value, x: rect.minX, y: top + 21, w: rect.width, h: 36, size: 24, weight: .semibold,
                          color: fresh ? WorkspaceStyle.text : WorkspaceStyle.subtext, align: align, digits: true)
        value.setAccessibilityLabel(title.stringValue)
        value.setAccessibilityIdentifier("subscription-balance")
        if !fresh {
            label(L("subscription.stale"), x: rect.minX, y: top + 54, w: rect.width, size: 11,
                  color: WorkspaceStyle.warning, align: align).toolTip = L("subscription.lastReading")
        }
    }

    private func explanation(_ state: SubscriptionDetailState) -> String {
        var notes: [String] = []
        if let sample = state.sample {
            notes.append(LF("subscription.updated", SubscriptionText.date(sample.updatedAt)))
            if !state.secondaryDetails.isEmpty {
                notes.append(state.secondaryDetails.map { metricTitle($0) + "  " + $0.value }.joined(separator: "     "))
            }
            if sample.isEstimated { notes.append(L("subscription.estimate")) }
            if state.lane != nil { notes.append(L("subscription.paceHelp")) }
        }
        if let periods = state.periods {
            if periods.resetAligned { notes.append(L("subscription.lastHelp")) }
            else { notes.append(L("subscription.localRolling")) }
        }
        if let scope = state.scope {
            let names = scope.clients.map(clientName).joined(separator: " + ")
            if !names.isEmpty { notes.append(L("subscription.localScope") + " · " + names) }
            notes.append(L("subscription.localHelp"))
            if let group = scope.modelGroup {
                notes.append(group == .codexMain ? L("subscription.excludesSpark")
                             : LF("subscription.familyOnly", SubscriptionText.family(group)))
            } else if let sample = state.sample, let lane = state.lane,
                      sample.windows.contains(where: { $0.id != lane.id && $0.windowMinutes == lane.windowMinutes })
                        || lane.id.hasPrefix("extra:") {
                notes.append(L("subscription.allModels"))
            }
        }
        if let report = state.report {
            if report.windows.contains(where: { $0.unpricedTokens > 0 }) { notes.append(L("subscription.partial")) }
            if report.windows.contains(where: { $0.sourceRecordCount > 0 }) { notes.append(L("subscription.approximate")) }
        }
        if state.service?.provider == "azureopenai" { notes.append(L("subscription.azureHelp")) }
        return notes.joined(separator: "\n\n")
    }
}
