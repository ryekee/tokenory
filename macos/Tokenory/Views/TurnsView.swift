// [INPUT]: Whole-range turn presentation, active query, bucket, ordering and selected ID.
// [OUTPUT]: Speed chart with shared metric labels, aligned turn columns, stable search menu and content-sized actions.
// [POS]: Restore selection and ordering by ID after relaunch. User input takes priority while the rows are sorting.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class AgentCoveragePopover: OVBox {
    private var icons: [(rect: NSRect, name: String, supported: Bool)] = []
    private let tip = CursorTooltip()
    private var current: String?
    private var group: Bool?
    private var expiry: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?
    private var pointer: NSPoint = .zero
    private var visible = false
    init(capabilities: [TurnCapability]) {
        super.init(frame: .zero)
        var y: CGFloat = 18
        for enabled in [true, false] {
            let agents = capabilities.filter { $0.supported == enabled }
            guard !agents.isEmpty else { continue }
            label(
                L(enabled ? "turns.coverage.supported" : "turns.coverage.unsupported"), 18, y, 304, 20, size: 13,
                weight: .semibold, color: WorkspaceStyle.text)
            y += 32
            for (i, item) in agents.enumerated() {
                let icon = BrandIcon(name: item.client, kind: .tool, size: 24)
                place(icon, 22 + CGFloat(i % 7) * 44, y + CGFloat(i / 7) * 44, 24, 24)
                icon.setAccessibilityElement(true)
                icon.setAccessibilityLabel(clientName(item.client))
                icons.append((icon.frame.insetBy(dx: -4, dy: -4), item.client, enabled))
            }
            y += CGFloat((agents.count + 6) / 7) * 44 + 12
        }
        frame.size = .init(width: 340, height: y + 6)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func mouseExited(with event: NSEvent) {
        if visible { expiry = .now + .milliseconds(400) }
        pending?.cancel()
        tip.hide()
        current = nil
        visible = false
    }
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        guard let entry = icons.first(where: { $0.rect.contains(pointer) }) else {
            if !icons.contains(where: { $0.supported == group && $0.rect.insetBy(dx: -10, dy: -10).contains(pointer) }) {
                mouseExited(with: event)
            }
            return
        }
        if current == entry.name {
            tip.move(to: pointer, avoiding: entry.rect)
            return
        }
        let immediate = group == entry.supported && (visible || expiry.map { .now < $0 } == true)
        pending?.cancel()
        tip.hide()
        visible = false
        group = entry.supported
        current = entry.name
        pending = Task { [weak self] in
            if !immediate { do { try await Task.sleep(for: .milliseconds(500)) } catch { return } }
            guard let self else { return }
            visible = true
            tip.show(UI.label(clientName(entry.name), 11), in: self, at: pointer, avoiding: entry.rect)
        }
    }
}

final class TurnPickerButton: WorkspaceMenuButton {
    init(action: @escaping () -> Void) {
        super.init("", action: action)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // The current search changes the title, never the popover anchor.
    var preferredWidth: CGFloat { WorkspaceMenuLabel.width(for: L("turns.search_sort")) }
    var displayText: String {
        get { title }
        set {
            title = newValue
            needsLayout = true
            toolTip = newValue
            setAccessibilityValue(newValue)
        }
    }
}

extension TurnPresentation {
    /// An untitled turn is still identifiable without exposing project paths or session IDs.
    func readingTitle(for turn: AgentTurn) -> String {
        let name = displayName(for: turn)
        return name == L("turns.untitled") && !turn.model.isEmpty && turn.model != "unknown" ? turn.model : name
    }
}

extension OVBox {
    @discardableResult
    func turnTitle(_ title: String, speed: InferenceSpeed?, in rect: CGRect,
                   size: CGFloat, weight: NSFont.Weight) -> NSTextField {
        let fast = speed?.isFast == true
        let available = max(0, rect.width - (fast ? 16 : 0))
        let font = WorkspaceStyle.rounded(size, weight)
        let width = fast ? min(available, OVText.width(title, font: font)) : available
        let field = label(title, rect.minX, rect.minY, width, rect.height, color: WorkspaceStyle.text, font: font)
        if fast {
            let mark = FastMark("Tokenory.turn.fast")
            mark.toolTip = speed?.fastHelp
            place(mark, rect.minX + width + 4, rect.midY - 6, 12, 12)
        }
        return field
    }
}

final class TurnsView: TopView {
    struct Restoration: Codable {
        let query: TurnQuery?
        let order: TurnSort
        let search: String
        let page: Int
        let selectedID: String?
        let chartID: String?
        let bucket: Date?
        let offset: NSPoint
    }
    private var restoring: Restoration?
    func restoration() -> Restoration {
        restoring ?? Restoration(query: displayed, order: order, search: search, page: page, selectedID: selectedID,
                                 chartID: chartSelection?.id, bucket: bucketStart, offset: scroll.contentView.bounds.origin)
    }
    private let store: UsageStore
    private let openDatePicker: () -> Void
    private let scroll = NSScrollView()
    private let doc = OVBox()
    private let list = OVBox()
    private let inspector = OVBox()
    private let picker = TurnPickerButton(action: {})
    private var timeline: TurnSpeedChart?
    private weak var chartReading: NSTextField?
    private var report: TurnPresentation?
    private var requested: TurnQuery?
    private var displayed: TurnQuery?
    private var loading: Task<Void, Never>?
    private var sorting: Task<Void, Never>?
    private let ordering = TurnListOrdering()
    private var prepared: TurnListOrdering.Selection?
    private var order: TurnSort = .newest
    private var search = ""
    private var page = 0
    private var selectedID: String?
    private var chartSelection: AgentTurn?
    private var bucketStart: Date?
    private var representative: AgentTurn?
    private var renderedWidth: CGFloat = 0
    private var phase = ""
    private var range: DashboardDateSpan?
    private var values: [DashboardRollingValue] = []
    private var selectedDetail: AgentTurn?
    private var listIDs = [String]()
    private var rowViews: [OVBox] = []
    private var query: TurnQuery { Self.selectedQuery(in: store) }

    init(store: UsageStore, restoring saved: Restoration? = nil, openDatePicker: @escaping () -> Void) {
        self.store = store
        restoring = saved
        self.openDatePicker = openDatePicker
        super.init(frame: .zero)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(beginScroll),
                                               name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        picker.invoke = { [weak self] in self?.openPicker() }
    }
    @objc private func beginScroll() { restoring = nil }

    static func selectedQuery(in store: UsageStore) -> TurnQuery {
        TurnQuery(from: store.filter.from, to: store.filter.to, model: store.turnModel, client: store.turnClient)
    }
    static func warning(_ detail: String, store: UsageStore, displayed: TurnQuery? = nil) -> WorkspaceWarning {
        var note = ""
        if let displayed {
            let label =
                displayed.from.flatMap { from in displayed.to.map { Localization.dateRange(from, $0) } } ?? L("range.all")
            note =
                LF(
                    "usage.previous_report",
                    [label, displayed.client.map(clientName), displayed.model].compactMap { $0 }.joined(separator: " · "))
                + "\n"
        }
        return .init(
            title: L("turns.load_failed"), detail: note + detail, action: L("turns.retry"),
            retry: {
                Task { await store.loadAgentTurns(selectedQuery(in: store), force: true) }
            })
    }
    func pause() {
        guard requested != nil else { return }
        requested = nil
        loading?.cancel()
        sorting?.cancel()
        prepared = nil
        picker.popup?.close()
        store.pauseAgentTurns()
        timeline?.clearPreview()
    }
    func update() {
        guard store.dashboardIsVisible else {
            pause()
            return
        }
        let query = query
        if query != requested {
            requested = query
            loading?.cancel()
            loading = Task { [store] in
                guard !Task.isCancelled else { return }
                await store.loadAgentTurns(query)
            }
        }
        let next = store.turnAnalytics
        let waiting = store.turnsLoading || (store.turnsQuery != query && store.turnsError == nil)
        let hasReport = next != nil && store.turnsQuery != nil
            && (store.turnsError == nil || next?.points.isEmpty == false)
        let state = hasReport ? "data" : (waiting ? "loading" : store.turnsError ?? "empty")
        if next !== report || displayed != store.turnsQuery || state != phase {
            if displayed != store.turnsQuery {
                bucketStart = nil
                chartSelection = nil
                representative = nil
                selectedID = nil
                page = 0
            }
            if let next {
                ordering.discardPreviousReport(next)
                if let saved = restoring {
                    order = saved.order
                    search = saved.search
                    if saved.query == store.turnsQuery {
                        page = saved.page
                        selectedID = saved.selectedID
                        if let id = saved.chartID { chartSelection = next.points.first { $0.id == id } }
                        if let date = saved.bucket, next.speedTimeline?.bucket(at: date) != nil { bucketStart = date }
                    } else {
                        restoring = nil
                    }
                }
                if let turn = chartSelection { chartSelection = next.points.first { $0.id == turn.id } }
            }
            if !phase.isEmpty && state != phase { UI.fade(doc) }
            displayed = store.turnsQuery
            report = next
            phase = state
            renderedWidth = 0
            prepared = nil
            needsLayout = true
        } else if prepared == nil && phase == "data" {
            sortAndRender()
        }
    }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        let w = scroll.contentSize.width
        if renderedWidth == w, let recovery = doc.subviews.first as? WorkspaceRecoveryView {
            doc.frame.size = scroll.contentSize
            recovery.frame = doc.bounds
            return
        }
        guard w >= 200, renderedWidth != w else { return }
        renderedWidth = w
        let width = w - 2 * WorkspaceLayout.page
        doc.subviews = []
        doc.frame.size = NSSize(width: w, height: scroll.contentSize.height)
        guard phase == "data", let data = report, let displayed else {
            switch phase {
            case "loading":
                let spin = UI.spinner()
                spin.startAnimation(nil)
                doc.place(spin, w / 2 - 8, bounds.midY - 8, 16, 16)
            case "empty":
                doc.place(DesktopSymbol(.speed, size: 30), w / 2 - 15, bounds.midY - 50, 30, 30)
                doc.label(
                    L("turns.empty"), 22, bounds.midY - 12, width, 24, size: 16, weight: .semibold,
                    color: WorkspaceStyle.text, align: .center)
                let filtered = query.model != nil || query.client != nil
                let b = ActionButton.command(L(filtered ? "record.clear_filters" : "record.change_dates")) { [weak self] in
                    if filtered {
                        self?.store.turnClient = nil
                        self?.store.turnModel = nil
                    } else {
                        self?.openDatePicker()
                    }
                }
                doc.place(b, (w - b.frame.width) / 2, bounds.midY + 22, b.frame.width, b.frame.height)
            case "": break
            default:
                let recovery = WorkspaceRecoveryView(Self.warning(phase, store: store), glyph: .speed)
                doc.place(recovery, 0, 0, w, doc.bounds.height)
            }
            return
        }
        let prior = range
        let range = DashboardDateSpan(from: displayed.from, to: displayed.to)
        self.range = range
        let animate = prior != nil && prior != range && !doc.reduceMotion
        let heading = doc.place(OVBox(), WorkspaceLayout.page, 0, width, 24)
        heading.title("turns.trend", glyph: .speedTrend)
        chartReading = heading.label("tok/s", width - 240, 0, 240, 24, align: .right,
                                     font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium))
        chartReading?.identifier = .init("turns-chart-reading")
        chartReading?.setAccessibilityLabel(L("turns.speed"))
        let summary = doc.card(WorkspaceLayout.page, 36, width, 300)
        let metrics: [(String, String, String)] = [
            (
                "turns.average_speed",
                data.averageSpeed.map { (data.containsEstimates ? "≈" : "") + TurnFormat.number($0) } ?? "—",
                data.averageSpeed == nil ? "" : "tok/s"
            ),
            (
                "turns.average_ttft", TurnFormat.number(data.averageTTFTSeconds),
                data.averageTTFTSeconds == nil ? "" : L("turns.seconds_unit")
            ),
            (
                "turns.average_reasoning",
                data.averageReasoning?.formatted(.number.precision(.fractionLength(0)).locale(Localization.locale)) ?? "—",
                data.averageReasoning == nil ? "" : L("turns.tokens_per_turn")
            ),
        ]
        for (i, metric) in metrics.enumerated() {
            let column = width / 3
            let x = column * CGFloat(i) + 18
            let available = column - 32
            summary.label(L(metric.0), x, 15, column - 24, 18, font: WorkspaceType.compactLabel)
            if i >= values.count { values.append(.init(value: metric.1, size: 32)) }
            let number = values[i]
            number.textColor = metric.1 == "—" ? WorkspaceStyle.subtext : (i == 0 ? WorkspaceStyle.selection : WorkspaceStyle.text)
            let unitFont = NSFont.systemFont(ofSize: 11)
            let unitWidth = metric.2.isEmpty ? 0 : ceil((metric.2 as NSString).size(withAttributes: [.font: unitFont]).width)
            let unitSpace = unitWidth > 0 ? unitWidth + 5 : 0
            let numberWidth = max(1, available - unitSpace)
            let size = stride(from: CGFloat(i == 0 ? 34 : 28), through: 18, by: -1).first {
                (metric.1 as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: $0)]).width <= numberWidth
            } ?? 18
            number.font = DisplayNumberFont.native(size: size)
            summary.addSubview(number)
            number.setValue(metric.1, animated: animate)
            let measured = min(number.intrinsicContentSize.width, numberWidth)
            summary.place(number, x, 34, measured, 46)
            let baseline = values[0].frame.minY + values[0].firstBaselineOffsetFromTop
            number.frame.origin.y = baseline - number.firstBaselineOffsetFromTop
            if unitWidth > 0 {
                let unit = summary.label(metric.2, x + measured + 5, 55, unitWidth, 18, font: unitFont)
                unit.frame.origin.y = baseline - unit.firstBaselineOffsetFromTop
            }
        }
        summary.separator(at: 84, inset: 18)
        let chart = TurnSpeedChart(
            data: data, range: range, animateRangeChanges: animate, selected: nil, selectedBucketStart: bucketStart,
            hasChartSelection: chartSelection != nil || bucketStart != nil,
            onSelect: { [weak self] turn, bucket in
                self?.selectChart(turn, bucket: bucket)
            }, onClearSelection: { [weak self] in self?.clearChart() })
        summary.place(chart, 18, 94, width - 36, 190)
        if data.points.isEmpty {
            summary.label(L("turns.empty"), 18, 177, width - 36, 24, size: 12, align: .center)
        }
        timeline = chart
        let wide = width >= 720
        let gap = WorkspaceLayout.section
        let left = wide ? floor((width - gap) / 2) : width
        doc.place(list, WorkspaceLayout.page, summary.frame.maxY + gap, left, 452)
        doc.place(inspector, wide ? list.frame.maxX + gap : WorkspaceLayout.page, wide ? list.frame.minY : list.frame.maxY + gap,
                  wide ? width - left - gap : width, 0)
        fitResultsHeight()
        listIDs = []
        selectedDetail = nil
        sortAndRender()
    }
    private func selectChart(_ turn: AgentTurn, bucket: Date?) {
        restoring = nil
        if let bucket {
            if bucket == bucketStart {
                clearChart()
                return
            }
            bucketStart = bucket
            chartSelection = nil
            representative = turn
            selectedID = turn.id
            page = 0
            sortAndRender()
        } else {
            chartSelection = chartSelection?.id == turn.id ? nil : turn
            renderRows()
        }
    }
    private func clearChart() {
        restoring = nil
        if chartSelection != nil {
            chartSelection = nil
            renderRows()
            return
        }
        bucketStart = nil
        representative = nil
        page = 0
        sortAndRender()
    }
    private func sortAndRender() {
        guard let data = report, list.frame.width > 0 else { return }
        let selection = TurnListOrdering.Selection(
            data: data, order: order, bucketStart: bucketStart, search: search.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        sorting?.cancel()
        prepared = selection
        listIDs = []
        if ordering.rows(for: selection) != nil {
            renderRows(resolve: true)
            return
        }
        renderRows()
        sorting = Task { [weak self, ordering] in
            await ordering.prepare(selection)
            guard !Task.isCancelled, self?.prepared == selection else { return }
            self?.listIDs = []
            self?.renderRows(resolve: true)
        }
    }
    private func renderRows(resolve: Bool = false) {
        guard let selection = prepared else { return }
        let data = selection.data
        let sorted = ordering.rows(for: selection) ?? ordering.previousRows(for: selection)
        if resolve {
            if let representative {
                selectedID =
                    sorted.first { $0.id == representative.id }?.id
                    ?? sorted.min { abs($0.speed - representative.speed) < abs($1.speed - representative.speed) }?.id
                self.representative = nil
            }
            if let id = selectedID, let index = sorted.firstIndex(where: { $0.id == id }) { page = index / 6 }
        }
        let pages = max(1, (sorted.count + 5) / 6)
        page = max(0, min(page, pages - 1))
        let visible = Array(sorted.dropFirst(page * 6).prefix(6))
        let chosen = chartSelection ?? visible.first { $0.id == selectedID } ?? visible.first
        timeline?.setSelection(chosen, bucket: bucketStart, pinned: chartSelection != nil || bucketStart != nil)
        let width = list.bounds.width
        guard width > 0 else { return }
        let ids = visible.map(\.id)
        if ids != listIDs || ids.isEmpty {
            listIDs = ids
            rowViews = []
            for child in list.subviews where child !== picker { child.removeFromSuperview() }
            let name = LF("turns.count", sorted.count)
            list.place(DesktopSymbol(.turnList, size: 22), 0, 1, 22, 22)
            let pickerWidth = min(picker.preferredWidth, width - 120)
            let titleWidth = width - pickerWidth - 38
            if let bucketStart, let t = data.speedTimeline, let b = t.bucket(at: bucketStart) {
                let clear = ActionButton.command(L("turns.show_all")) { [weak self] in
                    self?.chartSelection = nil
                    self?.clearChart()
                }
                let clearX = 30 + titleWidth - clear.frame.width
                list.label(
                    TurnFormat.speedBucket(b, granularity: t.granularity) + " · " + name, 30, 0,
                    max(0, clearX - 30 - WorkspaceLayout.related), 24, color: WorkspaceStyle.text, font: WorkspaceType.heading)
                list.place(clear, clearX, 0, clear.frame.width, clear.frame.height)
            } else {
                list.label(name, 30, 0, titleWidth, 24, color: WorkspaceStyle.text, font: WorkspaceType.heading)
            }
            picker.displayText = search.isEmpty ? L("turns.search_sort") : search
            picker.setAccessibilityLabel(L("turns.search_sort"))
            if picker.superview == nil { list.addSubview(picker) }
            picker.frame = .init(x: width - pickerWidth, y: 0, width: pickerWidth, height: WorkspaceLayout.controlHeight)
            let card = list.card(0, 36, width, 416)
            let inner = width - 36
            let columnX = [5, inner - 193, inner - 126, inner - 57]
            let widths = [inner - 203, 60, 61, 54]
            for (i, text) in [L("turns.turn"), L("turns.duration"), L("token.reasoning"), "tok/s"].enumerated() {
                card.label(text, 18 + columnX[i], 14, widths[i], 16, align: i == 0 ? .left : .right,
                           font: WorkspaceType.column)
            }
            card.separator(at: 43, inset: 18)
            if visible.isEmpty && !search.isEmpty {
                let clear = ActionButton.command(L("turns.clear_search")) { [weak self] in self?.updateSearch("") }
                let x = width - WorkspaceLayout.card - clear.frame.width
                card.label(L("turns.search_empty"), 20, 70, x - 20 - WorkspaceLayout.related, 22, size: 12)
                card.place(clear, x, 68, clear.frame.width, clear.frame.height)
            }
            let rowBleed: CGFloat = 8
            for (i, turn) in visible.enumerated() {
                let rowWidth = inner + rowBleed * 2
                let row = card.place(OVBox(), 18 - rowBleed, 44 + CGFloat(i) * 52, rowWidth, 52)
                rowViews.append(row)
                row.corner = 10
                let name = data.readingTitle(for: turn)
                let textX = rowBleed + 30
                let textWidth = widths[0] - 25
                row.place(BrandIcon(name: turn.client, kind: .tool, size: 19), rowBleed + 3, 16, 19, 19)
                let title = row.turnTitle(name, speed: turn.inferenceSpeed,
                                          in: .init(x: textX, y: 8, width: textWidth, height: 18),
                                          size: 13, weight: .medium)
                title.identifier = .init("turns-list-title")
                let subtitle =
                    data.matchingSubtitle(for: turn, search: selection.search)
                    ?? TurnFormat.timestamp(turn.start, timeZone: store.systemTimeZone)
                let caption = row.label(subtitle, textX, 27, textWidth, 16, size: 11)
                let prefix = turn.durationEstimated ? "≈" : ""
                let strings = [
                    prefix + TurnFormat.clockDuration(turn.durationMs), turn.reasoningTokens.map { compactTokens($0) } ?? "—",
                    prefix + TurnFormat.number(turn.speed),
                ]
                for (n, s) in strings.enumerated() {
                    let weight: NSFont.Weight = n == 2 ? .semibold : .regular
                    let width = widths[n + 1]
                    let font = n == 2 ? DisplayNumberFont.native(size: 14) :
                        NSFont.monospacedDigitSystemFont(ofSize: 12, weight: weight)
                    let fit = (s as NSString).size(withAttributes: [.font: font]).width <= width
                    let field = row.label(s, rowBleed + columnX[n + 1], 0, width, 52,
                                         color: s == "—" ? WorkspaceStyle.subtext : WorkspaceStyle.text, align: .right,
                                         font: fit ? font : .monospacedDigitSystemFont(ofSize: 10, weight: weight))
                    if n == 2 { field.identifier = .init("turns-list-rate") }
                }
                if i < visible.count - 1 {
                    row.swatch(WorkspaceStyle.rowHairline, textX, 51.5, inner - 30, 0.5, radius: 0)
                }
                let button = ActionButton("") { [weak self] in
                    self?.chartSelection = nil
                    self?.selectedID = turn.id
                    self?.renderRows()
                }
                button.isBordered = false
                button.hoverCornerRadius = 10
                button.isEnabled = ordering.rows(for: selection) != nil
                var spoken = [name]
                var help = [title, caption].filter { $0.intrinsicContentSize.width > $0.frame.width }.map(\.stringValue)
                if let inference = turn.inferenceSpeed, inference.isFast {
                    help.append(inference.fastHelp)
                    spoken.append(L("fast.title"))
                }
                button.toolTip = help.isEmpty ? nil : help.joined(separator: "\n")
                button.setAccessibilityLabel((spoken + [subtitle] + strings).joined(separator: ", "))
                row.place(button, 0, 0, rowWidth, 52)
            }
            if pages > 1 {
                for side in [-1, 1] {
                    let b = UI.icon(
                        side < 0 ? "chevron.left" : "chevron.right", L(side < 0 ? "action.previous" : "action.next")
                    ) { [weak self] in
                        guard let self else { return }
                        UI.fade(self.list, duration: DashboardMotion.paginationDuration)
                        self.page += side
                        self.chartSelection = nil
                        self.selectedID = nil
                        self.renderRows()
                    }
                    b.isEnabled = (0..<pages).contains(page + side) && ordering.rows(for: selection) != nil
                    card.place(b, side < 0 ? 18 : width - 46, 372, 28, 24)
                }
                card.label(LF("turns.page", page + 1, pages), 50, 372, width - 100, 24, align: .center)
            }
        }
        for (row, turn) in zip(rowViews, visible) {
            let selected = chosen?.id == turn.id
            row.surface = selected ? WorkspaceStyle.sidebarSelectionFill : nil
            if let rate = row.subviews.first(where: { $0.identifier?.rawValue == "turns-list-rate" }) as? NSTextField {
                rate.textColor = selected ? WorkspaceStyle.selection : WorkspaceStyle.text
            }
            row.subviews.last?.setAccessibilityValue(selected ? 1 : 0)
        }
        if selectedDetail != chosen {
            selectedDetail = chosen
            inspector.subviews = []
            inspector.frame.size.height = 0
            if let chosen {
                // In the stacked layout, chart clicks still give a result before scrolling to the inspector.
                let timestamp = TurnFormat.timestamp(chosen.start, timeZone: store.systemTimeZone)
                let speed = (chosen.durationEstimated ? "≈" : "") + TurnFormat.number(chosen.speed)
                let reading = NSMutableAttributedString(string: timestamp + "    ", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: WorkspaceStyle.subtext,
                ])
                reading.append(NSAttributedString(string: speed, attributes: [
                    .font: DisplayNumberFont.native(size: 15), .foregroundColor: WorkspaceStyle.selection,
                ]))
                reading.append(NSAttributedString(string: " tok/s", attributes: [
                    .font: WorkspaceType.column, .foregroundColor: WorkspaceStyle.subtext,
                ]))
                if let chartReading, let header = chartReading.superview {
                    // A mixed-font attributed string can override the field's alignment.
                    // Place its actual bounds against the panel's trailing edge.
                    chartReading.attributedStringValue = reading
                    let size = chartReading.intrinsicContentSize
                    let width = min(size.width, max(0, header.bounds.width - 190))
                    chartReading.frame = .init(x: header.bounds.maxX - width + 2,
                                               y: round(header.bounds.midY - size.height / 2),
                                               width: width, height: size.height)
                }
                showDetail(chosen, data: data)
            } else {
                chartReading?.stringValue = "tok/s"
            }
            fitResultsHeight()
        }
        if resolve, let saved = restoring {
            restoring = nil
            scroll.restorePosition(saved.offset)
        }
    }
    private func updateSearch(_ value: String) {
        restoring = nil
        search = value
        page = 0
        selectedID = nil
        chartSelection = nil
        representative = nil
        sortAndRender()
    }
    private func openPicker() {
        let w: CGFloat = 256
        let searchField = SearchBox(L("turns.search_prompt")).sized(w - 24)
        searchField.stringValue = search
        searchField.didChange = { [weak self] in self?.updateSearch($0) }
        searchField.submit = { [weak self] in self?.picker.popup?.close() }
        let root = UI.column([], gap: 0)
        root.addWide(UI.column([searchField], inset: 12))
        root.addWide(UI.rule())
        let rows = UI.column([], gap: 2, inset: 6)
        for option in TurnSort.allCases {
            let b = ChoiceRow(option.title, selected: option == order) { [weak self] in
                self?.restoring = nil
                self?.picker.popup?.close()
                self?.order = option
                self?.sortAndRender()
            }
            rows.addWide(b)
        }
        root.addWide(rows)
        root.sized(w)
        picker.present(root)
    }
    private func fitResultsHeight() {
        let bottom = inspector.frame.height > 0 ? max(list.frame.maxY, inspector.frame.maxY) : list.frame.maxY
        doc.frame.size.height = bottom + 16
    }

    private func showDetail(_ t: AgentTurn, data: TurnPresentation) {
        let width = inspector.bounds.width
        inspector.place(DesktopSymbol(.turnDetail, size: 22), 0, 1, 22, 22)
        let name = data.readingTitle(for: t)
        let title = inspector.turnTitle(name, speed: t.inferenceSpeed,
                                        in: .init(x: 30, y: 0, width: width - 30, height: 24),
                                        size: 14, weight: .semibold)
        title.isSelectable = true
        let sideBySide = inspector.frame.minY == list.frame.minY
        let card = TurnDetailCard(turn: t, width: width, minHeight: sideBySide ? 416 : 0,
                                  timeZone: store.systemTimeZone, modelInTitle: name == t.model)
        inspector.place(card, 0, 36, width, card.frame.height)
        inspector.frame.size.height = card.frame.maxY
    }
}

final class TurnDetailCard: OVBox {
    private let inset = WorkspaceLayout.card

    init(turn t: AgentTurn, width: CGFloat, minHeight: CGFloat = 0,
         timeZone: TimeZone = .autoupdatingCurrent, modelInTitle: Bool = false) {
        super.init(frame: .init(x: 0, y: 0, width: width, height: 0))
        canDrawSubviewsIntoLayer = true
        bordered = true
        surface = WorkspaceStyle.surface
        let w = width - inset * 2

        // Pair the exact time with the source. The title already names the model for untitled turns.
        let timestamp = TurnFormat.timestamp(t.start, timeZone: timeZone)
        let stampFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let stampWidth = ceil((timestamp as NSString).size(withAttributes: [.font: stampFont]).width)
        let stampX = width - inset - 30 - stampWidth
        let stamp = label(timestamp, stampX, 17, stampWidth, 18, color: WorkspaceStyle.subtext, align: .right, font: stampFont)
        stamp.identifier = .init("turns-detail-time")
        place(BrandIcon(name: t.client, kind: .tool, size: 18), inset, 17, 18, 18)
        let source = [clientName(t.client), modelInTitle ? t.effort : nil].compactMap { $0 }.joined(separator: " · ")
        let client = label(source, inset + 25, 17, stampX - inset - 34, 18, color: WorkspaceStyle.text,
                           font: WorkspaceType.row)
        if client.intrinsicContentSize.width > client.frame.width { client.toolTip = source }
        let info = UI.icon("info.circle", L("turns.basis"), {})
        info.invoke = { [weak info] in
            var lines = [L("turns.basis_summary") + (t.durationEstimated ? " " + L("turns.basis_estimate") : "")]
            if !t.project.isEmpty { lines.append(L("turns.project_folder") + "  " + t.project) }
            lines += [L("turns.session") + "  " + t.sessionId, L("turns.turn") + "  " + t.turnId]
            let message = UI.label(lines.joined(separator: "\n\n"), 12, .regular, .labelColor, wrap: true)
            message.isSelectable = true
            message.preferredMaxLayoutWidth = 320
            info?.present(UI.column([message.sized(320)], inset: 16))
        }
        place(info, width - 40, 13, 24, 24)

        var y: CGFloat = 55
        if !modelInTitle && !t.model.isEmpty {
            let model = [t.model, t.effort].compactMap { $0 }.joined(separator: " · ")
            place(BrandIcon(name: t.model, kind: .model, size: 16), inset + 1, 43, 16, 16)
            let field = label(model, inset + 25, 42, w - 25, 18, size: 12.5, color: WorkspaceStyle.subtext)
            if field.intrinsicContentSize.width > field.frame.width { field.toolTip = model }
            y += 25
        }

        // Keep each reading in the same position as the corresponding average above the plot.
        let prefix = t.durationEstimated ? "≈" : ""
        let metrics = [
            (L("turns.speed"), prefix + TurnFormat.number(t.speed), "tok/s"),
            (L("turns.ttft"), TurnFormat.number(t.ttftMs.map { Double($0) / 1000 }), t.ttftMs == nil ? "" : L("turns.seconds_unit")),
            (L("token.reasoning"), t.reasoningTokens?.formatted(.number.locale(Localization.locale)) ?? "—", ""),
        ]
        let gap: CGFloat = 14
        let column = (w - gap * 2) / 3
        let headings = metrics.map { metric in
            let heading = UI.label(metric.0, font: WorkspaceType.compactLabel, color: WorkspaceStyle.subtext, wrap: true)
            return heading
        }
        let headingHeight = headings.map { heading in
            ceil(heading.cell?.cellSize(forBounds: .init(x: 0, y: 0, width: column + 4, height: 200)).height ?? 16)
        }.max() ?? 16
        let readings = metrics.map { ($0.1, $0.2) }
        let numberSize = fittingMetricSize(readings, preferred: 22, width: column)
        let values = readings.map { metricValue($0, size: numberSize) }
        let valueHeight = values.map { $0.intrinsicContentSize.height }.max() ?? 30
        let labelGap: CGFloat = 10
        for i in metrics.indices {
            let x = inset + CGFloat(i) * (column + gap)
            place(headings[i], x - 2, y, column + 4, headingHeight)
            place(values[i], x - 2, y + headingHeight + labelGap, column + 4, valueHeight)
        }
        let metricsBottom = values.map { visualBottom(of: $0) }.max() ?? (y + headingHeight + labelGap + valueHeight)
        y = metricsBottom + 23

        func count(_ value: Int64?) -> String {
            value?.formatted(.number.locale(Localization.locale)) ?? "—"
        }
        func breakdownHeading(_ title: String, _ value: String, at top: CGFloat) -> CGFloat {
            separator(at: top, inset: inset)
            let total = metricValue((value, ""), size: fittingMetricSize([(value, "")], preferred: 18, width: w * 0.5))
            let valueWidth = min(w * 0.5, total.intrinsicContentSize.width)
            let valueHeight = total.intrinsicContentSize.height
            let middle = top + 27
            place(total, width - inset - valueWidth + 2, round(middle - valueHeight / 2), valueWidth, valueHeight)
            total.alignment = .right
            total.setAccessibilityLabel(title)
            total.setAccessibilityValue(value)
            let heading = label(title, inset, middle - 9, w - valueWidth - 10, 18,
                                color: WorkspaceStyle.text, font: WorkspaceType.row)
            return max(heading.frame.maxY, visualBottom(of: total)) + 12
        }
        y = breakdownHeading(L("turns.duration"), prefix + TurnFormat.duration(t.durationMs), at: y)
        if let wait = t.toolWaitMs {
            y = breakdown(
                fraction: Double(wait) / Double(max(1, t.durationMs)), height: 7, y: y,
                left: (LF("turns.wait_value", TurnFormat.duration(wait)), WorkspaceStyle.toolWait),
                right: (LF("turns.remaining_value", TurnFormat.duration(t.durationMs - wait)), WorkspaceStyle.otherTurnTime))
        }
        y = breakdownHeading(L("turns.generated"), count(t.generatedTokens), at: y + 16)
        if let reasoning = t.reasoningTokens {
            y = breakdown(
                fraction: t.reasoningShare ?? 0, height: 7, y: y,
                left: (L("token.reasoning") + " " + count(reasoning), WorkspaceStyle.reasoningTokens),
                right: (L("turns.other_output") + " " + count(t.generatedTokens - reasoning), WorkspaceStyle.outputTokens))
        }
        y += 18
        let footer = label(LF("turns.responses_tools", count(t.requests), count(t.toolCalls)), inset, y, w, 16,
                           size: 11, color: WorkspaceStyle.subtext)
        y += 16
        let contentBottom = subviews.map(\.frame.maxY).max() ?? y
        let finalHeight = max(minHeight, max(y + inset, contentBottom + 10))
        if finalHeight > y + inset {
            footer.frame.origin.y = finalHeight - inset - footer.frame.height
        }
        frame.size.height = finalHeight
    }

    required init?(coder: NSCoder) { nil }

    private func visualBottom(of field: NSTextField) -> CGFloat {
        field.frame.minY + ceil(field.firstBaselineOffsetFromTop) + 4
    }

    private func fittingMetricSize(_ readings: [(String, String)], preferred: CGFloat, width: CGFloat) -> CGFloat {
        let minimum = ceil(preferred * 0.72)
        return stride(from: preferred, through: minimum, by: -1).first { size in
            readings.allSatisfy { metricText($0, size: size).size().width <= width }
        } ?? minimum
    }

    private func metricText(_ reading: (number: String, unit: String), size: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString(string: reading.number, attributes: [
            .font: DisplayNumberFont.native(size: size),
            .foregroundColor: reading.unit == "tok/s" ? WorkspaceStyle.selection : WorkspaceStyle.text,
        ])
        if !reading.unit.isEmpty {
            text.append(NSAttributedString(string: " " + reading.unit, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: WorkspaceStyle.subtext,
            ]))
        }
        return text
    }

    private func metricValue(_ reading: (String, String), size: CGFloat) -> NSTextField {
        let value = NSTextField(labelWithString: "")
        value.font = DisplayNumberFont.native(size: size)
        value.lineBreakMode = .byTruncatingMiddle
        value.maximumNumberOfLines = 1
        value.cell?.usesSingleLineMode = true
        value.isSelectable = true
        value.attributedStringValue = metricText(reading, size: size)
        value.toolTip = value.stringValue
        return value
    }

    private func breakdown(fraction: Double, height: CGFloat, y: CGFloat,
                           left: (String, NSColor), right: (String, NSColor)) -> CGFloat {
        let width = bounds.width - inset * 2
        let first = width * min(1, max(0, fraction))
        let strip = place(OVSection(), inset, y, width, height)
        strip.wantsLayer = true
        strip.layer?.cornerRadius = height / 2
        strip.layer?.masksToBounds = true
        strip.swatch(left.1.withAlphaComponent(0.85), 0, 0, first, height, radius: 0)
        strip.swatch(right.1.withAlphaComponent(0.85), first, 0, width - first, height, radius: 0)

        let leftWidth = OVText.width(left.0, 11.5) + 12
        let rightWidth = OVText.width(right.0, 11.5) + 12
        let stacked = leftWidth + rightWidth + 12 > width
        var legendY = y + height + 8
        for (index, legend) in [left, right].enumerated() {
            let x = index == 0 || stacked ? inset : bounds.width - inset - rightWidth
            if index == 1, stacked { legendY += 18 }
            swatch(legend.1, x, legendY + 5.5, 5, 5, radius: 2.5)
            let available = stacked ? width - 12 : (index == 0 ? leftWidth : rightWidth) - 12
            label(legend.0, x + 10, legendY, available, size: 11.5)
        }
        return legendY + 16
    }
}
