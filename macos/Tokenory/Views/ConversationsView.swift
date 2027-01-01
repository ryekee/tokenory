// [INPUT]: Tool-scoped lifetime and full-day totals, paged usage, completed samples and dated Codex turns.
// [OUTPUT]: Grouped conversations with shared heading styles, aligned values and the common ledger pager at each navigation depth.
// [POS]: Restore per-depth scroll positions within the bounds of the matching conversation page after a process restart.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation
import QuartzCore

private final class ConversationButton: ActionButton {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}

private final class ConversationHairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        WorkspaceStyle.rowHairline.setFill()
        bounds.fill()
    }
}

private struct ConversationColumns {
    let widths: [CGFloat]
    let start: CGFloat

    init(width: CGFloat, count: Int = 3, sessions: Bool) {
        if sessions {
            let tail = min(110, max(86, width * 0.115))
            let metric = min(140, max(77, width * 0.145))
            widths = [floor(metric), floor(metric), floor(tail)]
        } else {
            widths = width < 640 ? [70, 76, 100] : [106, 106, 120]
        }
        start = width - (sessions ? 18 : 42) - widths.prefix(count).reduce(0, +)
    }
}

final class ConversationsView: TopView {
    fileprivate struct Page: Equatable, Codable {
        let thread: UsageConversation.ID?
        let turn: ConversationTurn.Selection?
        let timings: Bool
        let offset: Int
        var depth: Int { thread == nil ? 0 : turn == nil && !timings ? 1 : 2 }
    }

    fileprivate struct ReturnPosition: Codable {
        let page: Page
        let origin: NSPoint
    }

    struct Restoration: Codable {
        fileprivate let page: Page?
        fileprivate let origin: NSPoint
        fileprivate let returns: [Int: ReturnPosition]
    }
    private var restoring: Restoration?
    func restoration() -> Restoration {
        restoring ?? Restoration(page: displayed, origin: viewport.contentView.bounds.origin, returns: returnPositions)
    }

    private let store: UsageStore
    private var state: ConversationStore { store.conversations }
    private let search = SearchBox(L("record.conversation_search"))
    private let headings = [L("usage.tokens"), L("menubar.cost"), "tok/s"].enumerated().map { index, text in
        let field = UI.label(text, 12, .medium, WorkspaceStyle.subtext)
        field.identifier = .init("conversation-column-\(index)")
        field.font = WorkspaceStyle.rounded(12, .semibold)
        if index < 2 { field.textColor = index == 0 ? WorkspaceStyle.selection : WorkspaceStyle.costColor }
        field.alignment = .right
        field.isHidden = true
        return field
    }
    private let back = ActionButton("", action: {})
    private let breadcrumb = UI.label("", 12, .regular, WorkspaceStyle.subtext)
    private lazy var footer = LedgerPagination(scope: "conversation") { [weak self] page in
        guard let self, running, state.report != nil else { return }
        state.page(to: page * ConversationQuery.pageSize)
    }
    private let viewport = NSScrollView()
    private let body = TopView(frame: .zero)
    private var running = false
    private var observation = 0
    private var contentWidth: CGFloat = 0
    private var cursor: CGFloat = 0
    private var elapsed: Task<Void, Never>?
    private var displayed: Page?
    private var returnPositions: [Int: ReturnPosition] = [:]
    private let progress = UI.spinner()
    private var pending: Task<Void, Never>?
    private var sheet: NSWindow?
    private var savedRows: (width: CGFloat, header: String, content: [Row], card: NativeCard)?

    init(store: UsageStore, restoring saved: Restoration? = nil) {
        self.store = store
        restoring = saved
        returnPositions = saved?.returns ?? [:]
        super.init(frame: .zero)
        search.stringValue = state.searchText
        search.didChange = { [weak self] in self?.state.find($0) }
        search.setAccessibilityIdentifier("conversation-search")
        back.image = UI.line(.chevronLeft, size: 14)
        back.imagePosition = .imageLeading
        back.isBordered = false
        back.contentTintColor = WorkspaceStyle.selection
        back.invoke = { [weak self] in
            guard let self else { return }
            if state.showingTimings { state.showTimings(false) }
            else if state.turnID != nil { state.selectTurn(nil) }
            else { state.open(nil) }
        }
        back.setAccessibilityIdentifier("conversation-back")
        search.toolTip = L("conversation.scope_help")
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.drawsBackground = false
        viewport.wantsLayer = true
        viewport.automaticallyAdjustsContentInsets = false
        viewport.documentView = body
        breadcrumb.lineBreakMode = .byTruncatingTail
        for view in [search, back, breadcrumb, viewport, footer, progress] as [NSView] { addSubview(view) }
        for heading in headings { addSubview(heading) }
        headings[2].toolTip = L("conversation.speed_help")
    }

    func activate(filter: UsageFilter) {
        state.showPage(filter: filter)
        if !running {
            running = true
            observe()
        }
    }

    func pause() {
        running = false
        observation += 1
        elapsed?.cancel()
        finishWaiting()
        viewport.layer?.removeAnimation(forKey: "page-slide")
        viewport.layer?.removeAnimation(forKey: "content")
        state.pause()
    }

    override func layout() {
        super.layout()
        let atRoot = state.threadID == nil
        let backWidth = min(bounds.width, back.intrinsicContentSize.width + 12)
        back.frame = NSRect(x: -3, y: 0, width: backWidth, height: 26)
        let trailingEdge = bounds.width - 28
        breadcrumb.frame = NSRect(x: back.frame.maxX + 2, y: 4, width: max(0, trailingEdge - back.frame.maxX - 2), height: 18)
        layoutViewport()
        if let recovery = body.subviews.first as? WorkspaceRecoveryView {
            body.frame.size = viewport.contentSize
            recovery.frame = body.bounds
        }
        let width = viewport.contentSize.width
        if width > 0, width != contentWidth {
            contentWidth = width
            if running { render() }
        }
        let columns = ConversationColumns(width: width, sessions: true)
        let showHeadings = atRoot && (state.report?.sessions.isEmpty == false || (pending != nil && displayed?.thread == nil))
        let edge = atRoot ? columns.start : width
        search.frame = NSRect(x: 0, y: 0, width: max(0, min(310, edge - 26)), height: 28)
        progress.frame = NSRect(x: atRoot ? search.frame.maxX + 6 : bounds.width - 21, y: 6, width: 16, height: 16)
        var x = columns.start
        for (index, field) in headings.enumerated() {
            field.isHidden = !showHeadings
            field.frame = NSRect(x: x, y: 6, width: columns.widths[index], height: 18)
            x += columns.widths[index]
        }
    }

    private func layoutViewport() {
        let top: CGFloat = state.threadID == nil ? 42 : 40
        let height = footer.height(for: bounds.width)
        footer.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        viewport.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, footer.frame.minY - top))
    }

    private func observe() {
        observation += 1
        let ticket = observation
        withObservationTracking {
            _ = state.report
            _ = state.error
            _ = state.threadID
            _ = state.turnID
            _ = state.showingTimings
            _ = state.offset
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running, ticket == self.observation else { return }
                self.observe()
            }
        }
        render()
    }

    // Keep the last page on screen while the worker reads its destination. Only
    // the back/search controls remain interactive, including on a slow read.
    private func waitForPage() {
        guard pending == nil else { return }
        viewport.setAccessibilityHidden(true)
        for case let row as ConversationButton in body.subviews.flatMap(\.subviews) { row.isEnabled = false }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            self?.viewport.alphaValue = 0.5
            self?.progress.startAnimation(nil)
        }
    }

    private func finishWaiting() {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        progress.stopAnimation(nil)
        viewport.alphaValue = 1
        viewport.setAccessibilityHidden(false)
        for case let row as ConversationButton in body.subviews.flatMap(\.subviews) { row.isEnabled = true }
    }

    private func enter(_ page: Page) -> NSPoint {
        let origin = viewport.contentView.bounds.origin
        defer { displayed = page }
        guard let old = displayed else {
            defer { restoring = nil }
            return restoring?.page == page ? restoring?.origin ?? .zero : .zero
        }
        guard page != old else { return origin }
        let direction = page.depth - old.depth
        if direction > 0 { returnPositions[old.depth] = ReturnPosition(page: old, origin: origin) }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            UI.fade(viewport, duration: DashboardMotion.paginationDuration)
            if direction != 0 {
                let slide = CABasicAnimation(keyPath: "transform.translation.x")
                slide.fromValue = direction > 0 ? 16 : -16
                slide.toValue = 0
                slide.duration = DashboardMotion.panelDuration
                slide.timingFunction = DashboardMotion.rangeTimingFunction
                viewport.layer?.add(slide, forKey: "page-slide")
            }
        }
        if direction < 0, let saved = returnPositions[page.depth], saved.page == page { return saved.origin }
        return .zero
    }

    private func render() {
        guard contentWidth > 0 else { needsLayout = true; return }
        back.isHidden = state.threadID == nil
        back.title = L(state.turnID == nil && !state.showingTimings ? "conversation.list" : "record.conversation")
        if let thread = state.report?.sessions.first, state.threadID != nil,
           state.turnID != nil || state.showingTimings {
            let tail = state.showingTimings ? L("conversation.timings") : L("conversation.request_list")
            breadcrumb.stringValue = "›  \(thread.name)  ›  \(tail)"
            breadcrumb.isHidden = false
        } else {
            breadcrumb.stringValue = ""
            breadcrumb.isHidden = true
        }
        search.isHidden = !back.isHidden
        needsLayout = true
        elapsed?.cancel()
        if state.report == nil, state.error == nil, displayed != nil {
            footer.setEnabled(false)
            waitForPage()
            return
        }
        finishWaiting()
        if state.report?.sessions.isEmpty != false { footer.update(nil) }
        let page = Page(thread: state.threadID, turn: state.selectedTurn, timings: state.showingTimings, offset: state.offset)
        let origin = state.report == nil && state.error == nil ? .zero : enter(page)
        let focused = (window?.firstResponder as? ConversationButton)?.identifier
        body.subviews = []
        cursor = 0
        if let error = state.error, state.report == nil {
            let issue = WorkspaceWarning(title: L("record.conversations_failed"), detail: error, action: L("action.retry"),
                                         retry: { [weak self] in self?.state.refreshPage() })
            add(WorkspaceRecoveryView(issue, glyph: .conversation), height: viewport.contentSize.height)
        }
        if let report = state.report {
            if report.sessions.isEmpty {
                message(L(state.threadID == nil ? "conversation.empty" : "conversation.unavailable"))
            } else if let thread = report.sessions.first, state.threadID != nil {
                if state.showingTimings {
                    timingPage(thread, report: report)
                } else if let selection = state.selectedTurn {
                    if let turn = report.turns.first(where: { $0.selection == selection }) {
                        requestPage(thread, turn: turn, report: report)
                    } else {
                        footer.update(nil)
                        message(L("conversation.unavailable"))
                    }
                } else {
                    history(thread, report: report)
                }
            } else { list(report) }
        } else if state.error == nil {
            let spinner = UI.spinner()
            spinner.frame.origin = NSPoint(x: (contentWidth - 16) / 2, y: 36)
            spinner.startAnimation(nil)
            body.addSubview(spinner)
            cursor = 80
        }
        body.frame.size = NSSize(width: contentWidth, height: max(0, cursor - 12))
        // The parent's scroll limit includes its footer, even when returning from a single-page child.
        layoutViewport()
        viewport.restorePosition(NSPoint(x: 0, y: origin.y))
        if let focused, let row = body.subviews.lazy.flatMap(\.subviews).first(where: { $0.identifier == focused }) {
            window?.makeFirstResponder(row)
        }
    }

    private func add(_ view: NSView, height: CGFloat, spacing: CGFloat = WorkspaceLayout.group) {
        view.frame = NSRect(x: 0, y: cursor, width: contentWidth, height: height)
        body.addSubview(view)
        cursor += height + spacing
    }

    private func message(_ text: String) {
        let label = UI.label(text, 13, .regular, WorkspaceStyle.subtext)
        label.alignment = .center
        add(label, height: 80)
    }

    private func inspect(_ detail: UsageDetail) {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600), styleMask: [.titled],
                             backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let inspector = RecordInspector(store: store, detail: detail, sheet: true) { [weak sheet] in
            if let sheet { sheet.sheetParent?.endSheet(sheet) }
        }
        inspector.frame.size = sheet.contentLayoutRect.size
        sheet.contentView = inspector
        self.sheet = sheet
        window.beginSheet(sheet) { [weak self] _ in self?.sheet = nil }
    }

    private func list(_ report: ConversationReport) {
        for active in [true, false] {
            let items = report.sessions.filter { $0.active == active }.map { thread in
                let time = thread.lastMs > 0 ? ConversationText.moment(thread.lastMs) : "—"
                let metadata = Metadata(model: thread.model, requests: thread.requests,
                                        detail: .conversation(client: thread.client, time: time))
                return Row(id: thread.rowID, title: thread.name, metadata: metadata,
                           values: [amount(thread), thread.costText, thread.speedText], active: active,
                           action: { [weak self] in self?.state.open(thread.conversationID) })
            }
            if !items.isEmpty {
                rows(items, heading: L(active ? "conversation.active" : "conversation.recent"),
                     columns: [L("usage.tokens"), L("menubar.cost"), L(active ? "conversation.throughput" : "turns.average_speed")],
                     reusable: !active, liveHeading: active, sessions: true)
            }
        }
        pagination(report.total, rows: report.sessions.count)
    }

    private func amount(_ thread: ConversationSummary) -> String {
        thread.records > 0 ? compactTokens(thread.tokens) : "—"
    }

    private func history(_ thread: ConversationSummary, report: ConversationReport) {
        let codex = thread.client == "codex"
        let subtitle = [thread.title == nil ? nil : clientName(thread.client),
                        codex ? LF("conversation.turns", Int64(thread.turnCount)) : nil,
                        thread.requests.map { LF("conversation.requests", $0) }].compactMap { $0 }.joined(separator: "  ·  ")
        let work = summary(thread, subtitle: subtitle, tokens: thread.records > 0 ? thread.tokens : nil,
                           cost: thread.costText, speed: thread.averageSpeedText,
                           canShowTimings: !codex && thread.turnCount > 0)
        if thread.durationMs > 0 {
            work.stringValue = LF("conversation.work", TurnFormat.clockDuration(thread.durationMs))
        }
        guard codex else {
            if thread.active && thread.records == 0 {
                message(L("conversation.waiting"))
            } else {
                records(report.details, heading: L("conversation.usage_rows"), days: report.days)
            }
            pagination(thread.records, rows: report.details.count)
            return
        }
        let page = report.turns.dropFirst(state.offset).prefix(ConversationQuery.pageSize)
        let items = page.map { turn in
            let live = turn.status == .active
            let title = live ? L("conversation.current") : turnTitle(turn, grouped: report.days?.isEmpty == false)
            let status: String? = switch turn.status {
            case .active: updated(turn)
            case .aborted, .unknown: L("conversation." + turn.status.rawValue)
            case .completed, .unassigned: nil
            }
            let duration = live ? nil : (turn.durationMs.map(TurnFormat.clockDuration) ?? "—")
            let metadata = Metadata(model: turn.model, requests: turn.requests,
                                    detail: .turn(fixedDuration: duration, status: status))
            return Row(id: turn.id, date: turn.date, title: title, metadata: metadata,
                       values: [turn.records == 0 ? "—" : compactTokens(turn.tokens), turn.costText, turn.speedText],
                       active: live, action: { [weak self] in self?.state.selectTurn(turn.selection) })
        }
        let clock = historyRows(items, days: report.days, heading: L("conversation.turn_list"),
                                columns: [L("usage.tokens"), L("menubar.cost"), L("menubar.speed")])
        if let current = report.turns.first(where: { $0.status == .active }) {
            tick(current, clock: clock, work: work, completed: thread.durationMs - (current.durationMs ?? 0))
        }
        pagination(report.turns.count, rows: page.count)
    }

    private func turnTitle(_ turn: ConversationTurn, grouped: Bool = false) -> String {
        guard turn.startMs > 0 else { return L("conversation.unassigned") }
        let start = Date(timeIntervalSince1970: Double(turn.startMs) / 1000)
        if grouped, turn.date != Localization.dayKey(start) {
            return LF("conversation.started_at", ConversationText.moment(turn.startMs))
        }
        return ConversationText.moment(turn.startMs, date: !grouped)
    }

    private func updated(_ turn: ConversationTurn) -> String {
        turn.reportedMs.map { LF("conversation.updated", ConversationText.moment($0, date: false)) }
            ?? L("conversation.waiting")
    }

    private func tick(_ turn: ConversationTurn, clock: NSTextField?, work: NSTextField? = nil, completed: Int64 = 0) {
        elapsed = Task { [weak clock, weak work] in
            while !Task.isCancelled, clock != nil || work != nil {
                let ms = max(0, Int64(Date.now.timeIntervalSince1970 * 1000) - turn.startMs)
                let reading = TurnFormat.clockDuration(ms)
                clock?.stringValue = reading
                (clock?.superview as? ConversationButton)?.setAccessibilityValue(reading)
                work?.stringValue = LF("conversation.work", TurnFormat.clockDuration(completed + ms))
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }

    private func requestPage(_ thread: ConversationSummary, turn: ConversationTurn, report: ConversationReport) {
        let active = turn.status == .active
        let subtitle = [active ? L("conversation.current") : turnTitle(turn), turn.model,
                        turn.requests.map { LF("conversation.requests", $0) }, active ? updated(turn) : nil]
            .compactMap { $0 }.joined(separator: "  ·  ")
        let clock = summary(thread, subtitle: subtitle, tokens: turn.records == 0 ? nil : turn.tokens,
                            cost: turn.costText, speed: turn.speedText, turn: true)
        if active { tick(turn, clock: clock) }
        else { clock.stringValue = turn.durationMs.map(TurnFormat.clockDuration) ?? "" }
        let heading = [turn.date.map { Localization.day($0) }, L("conversation.request_list")].compactMap { $0 }
        records(report.details, heading: heading.joined(separator: "  ·  "))
        pagination(turn.records, rows: report.details.count)
    }

    private func records(_ details: [UsageDetail], heading: String, days: [ConversationDay]? = nil) {
        if details.isEmpty { message(L("conversation.no_requests")); return }
        let grouped = days?.isEmpty == false || state.selectedTurn?.date != nil
        let items = details.map { detail in
            let zone = detail.timezone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
            let time = (detail.metadata["codexReportedMs"].int ?? detail.timestampMs).map {
                let instant = Date(timeIntervalSince1970: Double($0) / 1000)
                let showDate = !grouped || Localization.dayKey(instant, timeZone: zone) != detail.date
                return ConversationText.moment($0, date: showDate, timeZone: zone)
            }
            return Row(id: detail.id, date: detail.date, title: detail.model, subtitle: time ?? detail.date,
                       values: [compactTokens(detail.total), ConversationText.price(detail.estimatedCostUsd, partial: false)],
                       hint: detail.total.formatted() + " Tokens", action: { [weak self] in self?.inspect(detail) })
        }
        historyRows(items, days: days, heading: heading, columns: [L("usage.tokens"), L("menubar.cost")])
    }

    // Only group the visible page. The worker totals include the rest of the day on adjacent pages.
    @discardableResult
    private func historyRows(_ items: [Row], days: [ConversationDay]?, heading: String, columns: [String]) -> NSTextField? {
        guard let days, !days.isEmpty else { return rows(items, heading: heading, columns: columns) }
        var groups = Dictionary(grouping: items, by: \.date)
        var clock: NSTextField?
        for day in days {
            if let group = groups.removeValue(forKey: day.date) {
                clock = rows(group, heading: heading, columns: columns, day: day) ?? clock
                if groups.isEmpty { break }
            }
        }
        if !groups.isEmpty {
            clock = rows(items.filter { groups[$0.date] != nil }, heading: heading, columns: columns) ?? clock
        }
        return clock
    }

    private func timingPage(_ thread: ConversationSummary, report: ConversationReport) {
        let subtitle = [thread.title == nil ? nil : clientName(thread.client), LF("conversation.turns", Int64(thread.turnCount))]
            .compactMap { $0 }.joined(separator: "  ·  ")
        let clock = summary(thread, subtitle: subtitle, tokens: thread.records > 0 ? thread.tokens : nil,
                            cost: thread.costText, speed: thread.averageSpeedText)
        clock.stringValue = LF("conversation.work", TurnFormat.clockDuration(thread.durationMs))
        let items = report.timings.map { timing in
            let metadata = Metadata(model: timing.model, requests: timing.requests, detail: .timing)
            return Row(id: timing.id, title: ConversationText.moment(timing.startMs), metadata: metadata,
                       values: [TurnFormat.clockDuration(timing.durationMs), compactTokens(timing.generatedTokens),
                                ConversationText.speed(timing.speed)], action: nil)
        }
        rows(items, heading: L("conversation.timings"),
             columns: [L("turns.duration"), L("conversation.generated"), L("menubar.speed")])
        pagination(thread.turnCount, rows: report.timings.count)
    }

    private func summary(_ thread: ConversationSummary, subtitle: String, tokens: Int64?, cost: String,
                         speed: String, turn: Bool = false, canShowTimings: Bool = false) -> NSTextField {
        let card = NativeCard()
        add(card, height: 138)
        let icon = BrandIcon(name: thread.client, kind: .tool, size: 18)
        icon.frame.origin = NSPoint(x: 18, y: 16)
        icon.setAccessibilityLabel(clientName(thread.client))
        card.addSubview(icon)
        let title = UI.label(thread.name, font: WorkspaceStyle.rounded(15, .semibold), color: WorkspaceStyle.text)
        // NSTextField's intrinsic width omits the cell's horizontal drawing insets.
        let titleWidth = ceil(title.cell?.cellSize.width ?? title.intrinsicContentSize.width)
        title.frame = NSRect(x: 42, y: 14, width: min(titleWidth, max(0, contentWidth - 86)), height: 21)
        title.toolTip = titleWidth > title.bounds.width ? thread.name : nil
        card.addSubview(title)
        let copy = Self.copyIDButton(thread.id)
        copy.frame = NSRect(x: title.frame.maxX + 4, y: 13, width: 22, height: 22)
        card.addSubview(copy)
        let clock = UI.label("", 11, .regular, WorkspaceStyle.subtext)
        clock.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        clock.alignment = .right
        let showsWork = thread.durationMs > 0 || (thread.client == "codex" && thread.active)
        let clockWidth: CGFloat = turn ? 72 : (showsWork ? 126 : 0)
        clock.frame = NSRect(x: contentWidth - 18 - clockWidth, y: 37, width: clockWidth, height: 17)
        card.addSubview(clock)
        let context = UI.label(subtitle, 11, .regular, WorkspaceStyle.subtext)
        context.frame = NSRect(x: 42, y: 37, width: max(0, clock.frame.minX - 50), height: 17)
        context.setAccessibilityLabel(subtitle)
        fitCaption(context, width: context.frame.width)
        if context.stringValue != subtitle || context.cell?.expansionFrame(withFrame: context.bounds, in: context).isEmpty == false {
            context.toolTip = subtitle
        }
        card.addSubview(context)

        let rule = ConversationHairline()
        rule.frame = NSRect(x: 18, y: 64, width: max(0, contentWidth - 36), height: 0.5)
        card.addSubview(rule)

        let metrics = [(L("usage.tokens"), tokens.map { compactTokens($0) } ?? "—", tokens?.formatted()),
                       (L("menubar.cost"), cost, cost.hasPrefix("≈") ? L("conversation.partial") : nil),
                       (L(turn ? "conversation.turn_speed" : "turns.average_speed"), speed,
                        L(turn ? "conversation.speed_help" : "conversation.average_help"))]
        let w = floor((contentWidth - 36) / 3)
        for (index, metric) in metrics.enumerated() {
            let x = 18 + CGFloat(index) * w
            let link = canShowTimings && index == 2
            let label = UI.label(metric.0, 11, .medium, WorkspaceStyle.subtext)
            label.frame = NSRect(x: x, y: 76, width: w, height: 16)
            label.toolTip = metric.2
            let ink = [WorkspaceStyle.selection, WorkspaceStyle.costColor, WorkspaceStyle.text][index]
            let value = UI.label(metric.1, 22, .semibold, metric.1 == "—" ? WorkspaceStyle.subtext : ink)
            var size: CGFloat = contentWidth < 630 ? 19 : 22
            let available = w - (link ? 24 : 8)
            repeat {
                value.font = DisplayNumberFont.native(size: size)
                size -= 1
            } while value.intrinsicContentSize.width > available && size >= 12
            if index == 2, metric.1.hasSuffix(" tok/s"), let font = value.font {
                let reading = NSMutableAttributedString(string: metric.1, attributes: [
                    .font: font, .foregroundColor: WorkspaceStyle.text,
                ])
                reading.addAttributes([.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                       .foregroundColor: WorkspaceStyle.subtext],
                                      range: (metric.1 as NSString).range(of: " tok/s"))
                value.attributedStringValue = reading
            }
            value.frame = NSRect(x: x, y: 95, width: available, height: 29)
            value.toolTip = metric.2
            card.addSubview(label)
            card.addSubview(value)
            if link {
                let button = ConversationButton("") { [weak self] in self?.state.showTimings(true) }
                button.isBordered = false
                button.hoverCornerRadius = 10
                button.frame = NSRect(x: x - 8, y: 71, width: w + 8, height: 56)
                button.setAccessibilityIdentifier("conversation-timings")
                button.setAccessibilityLabel(L("conversation.timings") + ", " + metric.1)
                button.toolTip = L("conversation.timings") + "\n" + L("conversation.measured_help")
                let arrow = DesktopLineSymbol(.chevronRight, size: 14)
                arrow.frame.origin = NSPoint(x: min(w - 9, value.intrinsicContentSize.width + 14), y: 31)
                button.addSubview(arrow)
                card.addSubview(button)
            }
        }
        return clock
    }

    static func copyIDButton(_ id: String, pasteboard: NSPasteboard = .general) -> ActionButton {
        let button = CopyAction(label: L("conversation.copy_id"), size: 14)
        button.setAccessibilityIdentifier("conversation-copy-id")
        button.invoke = { [weak button] in
            pasteboard.clearContents()
            guard pasteboard.setString(id, forType: .string) else { NSSound.beep(); return }
            button?.confirmCopy()
        }
        return button
    }

    // Keep timestamps and counts intact in detail captions. VoiceOver retains the full text.
    private func fitCaption(_ label: NSTextField, width: CGFloat) {
        while (label.cell?.cellSize.width ?? label.intrinsicContentSize.width) > width,
              let separator = label.stringValue.range(of: "  ·  ", options: .backwards) {
            label.stringValue = String(label.stringValue[..<separator.lowerBound])
        }
    }

    private struct Metadata: Equatable {
        enum Detail: Equatable {
            case conversation(client: String, time: String)
            // A live clock supplies its own value. A finished turn with no measurement keeps "—".
            case turn(fixedDuration: String?, status: String?)
            case timing
        }

        let model: String
        let requests: String
        let detail: Detail

        init(model: String?, requests: Int64?, detail: Detail) {
            self.model = model ?? "—"
            self.requests = requests.map { LF("conversation.requests", $0) } ?? "—"
            self.detail = detail
        }

        var spoken: [String] {
            switch detail {
            case let .conversation(client, time): [clientName(client), model, time, requests]
            case let .turn(duration, status): [model, duration, requests, status].compactMap { $0 }
            case .timing: [model, requests]
            }
        }
    }

    private struct Row {
        let id: String
        var date: String? = nil
        let title: String
        var subtitle = ""
        var metadata: Metadata?
        let values: [String]
        var active = false
        var hint: String? = nil
        let action: (() -> Void)?
    }

    // Column edges depend only on the table, never on a particular row or the live clock.
    private struct MetadataColumns {
        let model: NSRect
        let time: NSRect
        let requests: NSRect
        let status: NSRect

        var trailing: CGFloat { status.isEmpty ? requests.maxX : status.maxX }
        var separateActivity: Bool { time.minY < model.minY }

        init(_ detail: Metadata.Detail, availableLeadingWidth: CGFloat, lineWidth: CGFloat) {
            let chinese = Localization.identifier == "zh-Hans"
            let leading, timeWidth, requestWidth, statusWidth: CGFloat
            switch detail {
            case .conversation:
                (leading, timeWidth, requestWidth, statusWidth) = (46, chinese ? 112 : 134, 90, 0)
                // Pair the last activity with its request count when there's enough room
                // for a useful title. Narrow windows keep the entire second line for metadata.
                if availableLeadingWidth >= 446 {
                    let activity = availableLeadingWidth - 162
                    model = NSRect(x: leading, y: 29, width: activity - leading - 16, height: 16)
                    time = NSRect(x: activity, y: 8, width: 162, height: 18)
                    requests = NSRect(x: activity, y: 29, width: 162, height: 16)
                    status = .zero
                    return
                }
            case .turn:
                (leading, timeWidth, requestWidth, statusWidth) = (12, 64, chinese ? 84 : 100, chinese ? 100 : 132)
            case .timing:
                (leading, timeWidth, requestWidth, statusWidth) = (12, 0, 100, 0)
            }
            let fixedOther = leading
                + (timeWidth > 0 ? timeWidth + 12 : 0)
                + requestWidth + 12
                + (statusWidth > 0 ? statusWidth + 12 : 0)
            // When numeric columns move up, their entire second line is available for metadata.
            let available = availableLeadingWidth >= fixedOther + 104 ? availableLeadingWidth : lineWidth
            let modelWidth: CGFloat
            if case .conversation = detail {
                modelWidth = min(130, max(104, floor(available - fixedOther)))
            } else {
                modelWidth = min(176, max(104, floor(available - fixedOther)))
            }
            model = NSRect(x: leading, y: 29, width: modelWidth, height: 16)
            time = NSRect(x: model.maxX + 12, y: 29, width: timeWidth, height: 16)
            requests = NSRect(x: (time.isEmpty ? model : time).maxX + 12, y: 29, width: requestWidth, height: 16)
            status = NSRect(x: requests.maxX + 12, y: 29, width: statusWidth, height: 16)
        }

        @MainActor func add(_ metadata: Metadata, to row: NSView) -> NSTextField? {
            func field(_ name: String, _ text: String, _ frame: NSRect) -> NSTextField {
                let label = UI.label(text, 11, .regular, WorkspaceStyle.subtext)
                label.identifier = .init("conversation-" + name)
                label.frame = frame
                row.addSubview(label)
                return label
            }
            field("model", metadata.model, model).lineBreakMode = .byTruncatingMiddle
            let digits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field("requests", metadata.requests, requests).font = digits
            switch metadata.detail {
            case let .conversation(client, timestamp):
                let icon = BrandIcon(name: client, kind: .tool, size: 22)
                icon.frame.origin = NSPoint(x: 12, y: 16)
                icon.setAccessibilityLabel(clientName(client))
                row.addSubview(icon)
                let moment = field("time", timestamp, time)
                moment.font = separateActivity ? .monospacedDigitSystemFont(ofSize: 12, weight: .medium) : digits
                if separateActivity { moment.textColor = WorkspaceStyle.text }
            case let .turn(duration, note):
                if let note { field("status", note, status).font = digits }
                let timer = field("duration", duration ?? "", time)
                timer.font = digits
                if duration == nil {
                    timer.textColor = WorkspaceStyle.outputTokens
                    return timer
                }
            case .timing: break
            }
            return nil
        }
    }

    private func sectionHeader(_ heading: String, columns: [String], start: CGFloat, widths: [CGFloat]) -> NSView {
        var edge = start
        let header = TopView(frame: .zero)
        let name = UI.label(heading, font: WorkspaceType.heading, color: WorkspaceStyle.text)
        name.setAccessibilityRole(.init(rawValue: "AXHeading"))
        name.frame = NSRect(x: -WorkspaceLayout.fieldInset, y: 6, width: max(0, start), height: 18)
        header.addSubview(name)
        for (index, column) in columns.enumerated() {
            let width = widths[index]
            let label = UI.label(column, font: WorkspaceType.column, color: WorkspaceStyle.subtext)
            label.alignment = .right
            label.frame = NSRect(x: edge, y: 8, width: width, height: 16)
            label.toolTip = index == 2 ? L("conversation.speed_help") : nil
            header.addSubview(label)
            edge += width
        }
        return header
    }

    private func sessionHeader(_ title: String, active: Bool, mode: String, in card: NativeCard) {
        let heading = UI.label(title, font: WorkspaceType.heading, color: WorkspaceStyle.text)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        heading.frame = .init(x: active ? 32 : 16, y: 12, width: contentWidth - 210, height: 20)
        card.addSubview(heading)
        if active {
            let dot = OVBox(frame: .init(x: 18, y: 18, width: 7, height: 7))
            dot.surface = WorkspaceStyle.outputTokens
            dot.corner = 3.5
            dot.setAccessibilityElement(false)
            card.addSubview(dot)
        }
        let kind = UI.label(mode, 11, .medium, active ? WorkspaceStyle.outputTokens : WorkspaceStyle.subtext)
        kind.alignment = .right
        kind.frame = .init(x: contentWidth - 190, y: 13, width: 172, height: 18)
        kind.toolTip = L("conversation.speed_help")
        card.addSubview(kind)
        let line = ConversationHairline()
        line.frame = .init(x: 18, y: 40, width: max(0, contentWidth - 36), height: 0.5)
        card.addSubview(line)
    }

    private func dayHeader(_ day: ConversationDay, widths: [CGFloat], turnRows: Bool) -> NSView {
        let header = TopView(frame: .zero)
        header.identifier = .init("conversation-day-" + day.date)
        let left = contentWidth - 42 - widths.reduce(0, +)
        let date = Localization.day(day.date)
        let today = day.date == Localization.dayKey(.now)
        let title = UI.label(today ? L("range.today") + "  ·  " + date : date, font: WorkspaceType.heading, color: WorkspaceStyle.text)
        title.frame = NSRect(x: 0, y: 3, width: max(0, left - 6), height: 20)
        if title.intrinsicContentSize.width > title.frame.width && today { title.stringValue = L("range.today") }
        title.toolTip = date
        header.addSubview(title)
        let count = day.requests.map { LF("conversation.requests", $0) } ?? L("overview.requests") + " —"
        let requests = UI.label(count, 12, .regular, WorkspaceStyle.subtext)
        requests.frame = NSRect(x: 0, y: 24, width: title.frame.width, height: 17)
        header.addSubview(requests)

        let values = [day.records == 0 ? "—" : compactTokens(day.tokens),
                      ConversationText.price(day.cost, partial: day.partial), ConversationText.speed(day.averageSpeed)]
        let labels = [L("usage.tokens"), L("menubar.cost"), L("turns.average_speed")]
        let tips = [day.records > 0 ? day.tokens.formatted() + " Tokens" : nil,
                    day.partial ? L("conversation.partial") : nil, L("conversation.day_speed_help")]
        // Request rows have no speed column. Keep their tokens and cost aligned at the right edge.
        var x = left
        for i in turnRows ? [0, 1, 2] : [2, 0, 1] {
            let label = UI.label(labels[i], 11, .medium, WorkspaceStyle.subtext)
            label.frame = NSRect(x: x, y: 3, width: widths[i], height: 16)
            let reading = UI.label(values[i], 14, .semibold, values[i] == "—" ? WorkspaceStyle.subtext : WorkspaceStyle.text)
            reading.frame = NSRect(x: x, y: 20, width: widths[i], height: 21)
            var size: CGFloat = 14
            repeat {
                reading.font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
                size -= 1
            } while reading.intrinsicContentSize.width > widths[i] - 3 && size >= 11
            for field in [label, reading] {
                field.alignment = .right
                field.toolTip = tips[i]
                header.addSubview(field)
            }
            reading.setAccessibilityLabel(labels[i] + " " + values[i])
            x += widths[i]
        }
        return header
    }

    // One set of column edges for section headings, active readings and history.
    @discardableResult
    private func rows(_ items: [Row], heading: String, columns: [String], reusable: Bool = false,
                      liveHeading: Bool = false, day: ConversationDay? = nil, sessions: Bool = false) -> NSTextField? {
        guard !items.isEmpty else { return nil }
        let height: CGFloat = 54
        let rowTop: CGFloat = sessions ? 42 : 6
        let cardHeight = CGFloat(items.count) * height + rowTop + 6
        let geometry = ConversationColumns(width: contentWidth, count: columns.count, sessions: sessions)
        let (widths, start) = (geometry.widths, geometry.start)
        let metadataColumns = items.first?.metadata.map {
            MetadataColumns($0.detail, availableLeadingWidth: start - 12, lineWidth: contentWidth - 42)
        }
        let leading = metadataColumns?.model.minX ?? 12
        // In a narrow window, give the caption the whole second line under the readings.
        let stackReadings = (metadataColumns?.trailing ?? 0) > start - 12
        if let day {
            add(dayHeader(day, widths: widths, turnRows: columns.count == 3), height: 44, spacing: 6)
        } else if !sessions {
            if cursor > 0 { cursor += 4 }
            add(sectionHeader(heading, columns: columns, start: start, widths: widths), height: 24, spacing: 9)
        }
        var edge = start
        let frames = widths.prefix(columns.count).map { width in
            defer { edge += width }
            return NSRect(x: edge - 6, y: stackReadings ? 8 : 17, width: width, height: 20)
        }
        if reusable, let old = savedRows, old.width == contentWidth, old.header == heading,
           items.elementsEqual(old.content, by: {
               $0.id == $1.id && $0.metadata == $1.metadata && $0.title == $1.title && $0.subtitle == $1.subtitle
                   && $0.values == $1.values && $0.hint == $1.hint
           }) {
            add(old.card, height: cardHeight)
            return nil
        }
        let card = NativeCard()
        if sessions { sessionHeader(heading, active: liveHeading, mode: columns[2], in: card) }
        if reusable { savedRows = (contentWidth, heading, items, card) }
        add(card, height: cardHeight)
        var clock: NSTextField?
        for (index, item) in items.enumerated() {
            if index > 0 {
                let sep = ConversationHairline()
                let sepX = 6 + leading
                sep.frame = NSRect(x: sepX, y: rowTop + CGFloat(index) * height, width: max(0, contentWidth - sepX - 18), height: 0.5)
                card.addSubview(sep)
            }
            let row: NSView
            if let action = item.action {
                let button = ConversationButton("", action: action)
                button.isBordered = false
                button.hoverCornerRadius = 10
                button.setAccessibilityIdentifier((item.active ? "conversation-open-" : "conversation-row-") + item.id)
                let context = item.metadata?.spoken ?? [item.subtitle]
                let readings = zip(columns, item.values).map { $0 + " " + $1 }
                let titles = [item.date, item.title].compactMap { $0 }
                button.setAccessibilityLabel((titles + context + readings + [item.hint].compactMap { $0 }).joined(separator: ", "))
                if !sessions {
                    let arrow = DesktopLineSymbol(.chevronRight, size: 13)
                    arrow.frame.origin = NSPoint(x: contentWidth - 34, y: 21)
                    button.addSubview(arrow)
                }
                row = button
            } else {
                row = TopView(frame: .zero)
            }
            row.identifier = .init((item.date.map { $0 + ":" } ?? "") + item.id)
            row.frame = NSRect(x: 6, y: rowTop + CGFloat(index) * height, width: contentWidth - 12, height: height)
            card.addSubview(row)
            let textWidth = metadataColumns.flatMap { $0.separateActivity ? $0.model.width : nil }
                ?? max(0, start - leading - 12)
            if let metadata = item.metadata, let metadataColumns {
                if let timer = metadataColumns.add(metadata, to: row) { clock = timer }
            } else {
                let caption = UI.label(item.subtitle, 11, .regular, WorkspaceStyle.subtext)
                fitCaption(caption, width: textWidth)
                caption.frame = NSRect(x: leading, y: 29, width: textWidth, height: 16)
                row.addSubview(caption)
            }
            let title = UI.label(item.title, 13, .medium, WorkspaceStyle.text)
            title.font = WorkspaceStyle.rounded(sessions && contentWidth >= 680 ? 14 : 13, .medium)
            title.identifier = .init("conversation-title")
            title.frame = NSRect(x: leading, y: 8, width: textWidth, height: 18)
            row.addSubview(title)
            if title.cell?.expansionFrame(withFrame: title.bounds, in: title).isEmpty == false {
                title.toolTip = item.title
            }
            for (i, text) in item.values.enumerated() {
                let color = item.active && i == 2 ? WorkspaceStyle.outputTokens : WorkspaceStyle.text
                let display = sessions && text.hasSuffix(" tok/s") ? String(text.dropLast(6)) : text
                let value = UI.label(display, 12, .medium, text == "—" ? WorkspaceStyle.subtext : color)
                value.font = sessions ? DisplayNumberFont.native(size: contentWidth < 680 ? 13 : 15)
                                      : .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                if sessions, value.intrinsicContentSize.width > frames[i].width - 3 {
                    value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                }
                value.alignment = .right
                if sessions {
                    value.setAccessibilityValue(text)
                    value.identifier = .init("conversation-metric-\(i)")
                } else if text.hasSuffix(" tok/s") {
                    let reading = NSMutableAttributedString(attributedString: value.attributedStringValue)
                    reading.addAttributes([.font: NSFont.systemFont(ofSize: 11),
                                           .foregroundColor: WorkspaceStyle.subtext],
                                          range: (text as NSString).range(of: " tok/s"))
                    value.attributedStringValue = reading
                }
                value.frame = frames[i]
                row.addSubview(value)
            }
        }
        return clock
    }

    private func pagination(_ count: Int, rows: Int) {
        footer.update(.init(offset: state.offset, limit: ConversationQuery.pageSize, total: count, rows: rows))
    }
}
