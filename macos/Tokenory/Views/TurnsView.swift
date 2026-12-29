// [INPUT]: Whole-range turn presentation, active query, bucket, ordering and selected ID.
// [OUTPUT]: Centered first-load recovery, compact speed estimates, timeline, compact search and sort control with a moving chevron, and turn titles with a trailing Fast symbol.
// [POS]: Restore selection and ordering by ID after relaunch. User input takes priority while the rows are sorting.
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

final class TurnPickerButton: ActionButton {
    private let label = UI.label("", 12, .regular, .labelColor)
    private let chevron = DesktopLineSymbol(.chevronDown, size: 12)

    init(action: @escaping () -> Void) {
        super.init("", action: action)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.setAccessibilityElement(false)
        addSubview(label)
        addSubview(chevron)
    }

    private let inset: CGFloat = 10
    private let gap: CGFloat = 6
    private let arrowWidth: CGFloat = 10

    private func captionWidth(_ text: String) -> CGFloat {
        // NSTextField draws with 2 pt of padding on each side, like OVBox.label.
        OVText.width(text, 12) + 4
    }

    // Keep the popover anchor steady as the user types.
    var preferredWidth: CGFloat {
        captionWidth(L("turns.search_sort")) + inset * 2 + gap + arrowWidth
    }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        let width = min(captionWidth(displayText), max(0, bounds.width - inset * 2 - gap - arrowWidth))
        let x = round((bounds.width - width - gap - arrowWidth) / 2)
        label.frame = .init(x: x, y: round(bounds.midY - height / 2), width: width, height: height)
        chevron.frame = .init(x: label.frame.maxX + gap, y: bounds.midY - 6, width: arrowWidth, height: 12)
    }

    var displayText: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            needsLayout = true
            toolTip = newValue
            setAccessibilityValue(newValue)
        }
    }
}

extension OVBox {
    @discardableResult
    func turnTitle(_ title: String, speed: InferenceSpeed?, in rect: CGRect,
                   size: CGFloat, weight: NSFont.Weight) -> NSTextField {
        let fast = speed?.isFast == true
        let available = max(0, rect.width - (fast ? 16 : 0))
        let width = fast ? min(available, OVText.width(title, size, weight: weight)) : available
        let field = label(title, rect.minX, rect.minY, width, rect.height, size: size,
                          weight: weight, color: WorkspaceStyle.text)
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
        let width = w - 44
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
                let b = ActionButton(L(filtered ? "record.clear_filters" : "record.change_dates")) { [weak self] in
                    if filtered {
                        self?.store.turnClient = nil
                        self?.store.turnModel = nil
                    } else {
                        self?.openDatePicker()
                    }
                }
                doc.place(b, (w - b.fittingSize.width) / 2, bounds.midY + 22, b.fittingSize.width, 30)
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
        let summary = doc.card(22, 4, width, 100)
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
            if i > 0 { summary.swatch(.separatorColor.withAlphaComponent(0.65), x - 18, 18, 0.5, 62, radius: 0) }
            summary.label(L(metric.0), x, 16, column - 26, 18, size: 12)
            if i >= values.count { values.append(.init(value: metric.1, size: 32)) }
            let number = values[i]
            let unitFont = NSFont.systemFont(ofSize: 11)
            let unitWidth = metric.2.isEmpty ? 0 : ceil((metric.2 as NSString).size(withAttributes: [.font: unitFont]).width)
            let unitSpace = unitWidth > 0 ? unitWidth + 5 : 0
            let numberWidth = max(1, available - unitSpace)
            let size = stride(from: CGFloat(32), through: 20, by: -1).first {
                (metric.1 as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: $0)]).width <= numberWidth
            } ?? 20
            number.font = DisplayNumberFont.native(size: size)
            summary.addSubview(number)
            number.setValue(metric.1, animated: animate)
            let measured = min(number.intrinsicContentSize.width, numberWidth)
            summary.place(number, x, 40, measured, 46)
            if unitWidth > 0 {
                let unit = summary.label(metric.2, x + measured + 5, 55, unitWidth, 18, font: unitFont)
                let baseline = number.frame.minY + number.firstBaselineOffsetFromTop
                unit.frame.origin.y = baseline - unit.firstBaselineOffsetFromTop
            }
        }
        let heading = doc.place(OVBox(), 22, 122, width, 22)
        heading.title("turns.trend", glyph: .speedTrend)
        heading.label("tok/s", width - 95, 0, 95, 20, align: .right)
        let chartCard = doc.card(22, 156, width, 226)
        let chart = TurnSpeedChart(
            data: data, range: range, animateRangeChanges: animate, selected: nil, selectedBucketStart: bucketStart,
            hasChartSelection: chartSelection != nil || bucketStart != nil,
            onSelect: { [weak self] turn, bucket in
                self?.selectChart(turn, bucket: bucket)
            }, onClearSelection: { [weak self] in self?.clearChart() })
        chartCard.place(chart, 18, 18, width - 36, 190)
        if data.points.isEmpty {
            chartCard.label(L("turns.empty"), 18, 101, width - 36, 24, size: 12, align: .center)
        }
        timeline = chart
        let wide = width >= 720
        let left = wide ? floor((width - 18) / 2) : width
        doc.place(list, 22, 400, left, 460)
        doc.place(inspector, wide ? 40 + left : 22, wide ? 400 : 880, wide ? width - left - 18 : width, 0)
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
                list.label(
                    TurnFormat.speedBucket(b, granularity: t.granularity) + " · " + name, 30, 0, titleWidth - 72, 24,
                    size: 13, weight: .semibold, color: WorkspaceStyle.text)
                let clear = ActionButton(L("turns.show_all")) { [weak self] in
                    self?.chartSelection = nil
                    self?.clearChart()
                }
                clear.controlSize = .small
                list.place(clear, 30 + titleWidth - 72, 0, 70, 24)
            } else {
                list.label(name, 30, 0, titleWidth, 24, size: 13, weight: .semibold, color: WorkspaceStyle.text)
            }
            picker.displayText = search.isEmpty ? L("turns.search_sort") : search
            picker.setAccessibilityLabel(L("turns.search_sort"))
            if picker.superview == nil { list.addSubview(picker) }
            picker.frame = .init(x: width - pickerWidth, y: 0, width: pickerWidth, height: 24)
            let card = list.card(0, 36, width, 416)
            let inner = width - 36
            let columnX = [5, inner - 185, inner - 117, inner - 51]
            let widths = [inner - 195, 60, 58, 48]
            for (i, text) in [L("turns.turn"), L("turns.duration"), L("token.reasoning"), "tok/s"].enumerated() {
                card.label(text, 18 + columnX[i], 17, widths[i], 16, size: 10, align: i == 0 ? .left : .right)
            }
            card.separator(at: 43, inset: 18)
            if visible.isEmpty && !search.isEmpty {
                card.label(L("turns.search_empty"), 20, 70, inner - 126, 22, size: 12)
                card.place(
                    ActionButton(L("turns.clear_search")) { [weak self] in self?.updateSearch("") }, width - 138, 68, 120, 26)
            }
            let rowBleed: CGFloat = 8
            for (i, turn) in visible.enumerated() {
                let rowWidth = inner + rowBleed * 2
                let row = card.place(OVBox(), 18 - rowBleed, 44 + CGFloat(i) * 52, rowWidth, 52)
                rowViews.append(row)
                row.corner = 10
                let name = data.displayName(for: turn)
                row.place(BrandIcon(name: turn.client, kind: .tool), rowBleed + 5, 10, 14, 14)
                row.turnTitle(name, speed: turn.inferenceSpeed,
                              in: .init(x: rowBleed + 24, y: 9, width: widths[0] - 19, height: 16),
                              size: 12, weight: .medium)
                let subtitle =
                    data.matchingSubtitle(for: turn, search: selection.search)
                    ?? TurnFormat.timestamp(turn.start, timeZone: store.systemTimeZone)
                row.label(subtitle, rowBleed + 5, 28, widths[0], 14, size: 10)
                let prefix = turn.durationEstimated ? "≈" : ""
                let strings = [
                    prefix + TurnFormat.clockDuration(turn.durationMs), turn.reasoningTokens.map { compactTokens($0) } ?? "—",
                    prefix + TurnFormat.number(turn.speed),
                ]
                for (n, s) in strings.enumerated() {
                    row.label(s, rowBleed + columnX[n + 1], 0, widths[n + 1], 52, size: 11, color: WorkspaceStyle.text, align: .right)
                }
                if i < visible.count - 1 {
                    row.swatch(.separatorColor.withAlphaComponent(0.18), rowBleed, 51.5, inner, 0.5, radius: 0)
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
                if let inference = turn.inferenceSpeed, inference.isFast {
                    button.toolTip = inference.fastHelp
                    spoken.append(L("fast.title"))
                }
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
            row.surface = chosen?.id == turn.id ? WorkspaceStyle.selection.withAlphaComponent(0.12) : nil
            row.subviews.last?.setAccessibilityValue(chosen?.id == turn.id ? 1 : 0)
        }
        if selectedDetail != chosen {
            selectedDetail = chosen
            inspector.subviews = []
            inspector.frame.size.height = 0
            if let chosen { showDetail(chosen, data: data) }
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
        let title = inspector.turnTitle(data.displayName(for: t), speed: t.inferenceSpeed,
                                        in: .init(x: 30, y: 0, width: width - 30, height: 24),
                                        size: 14, weight: .semibold)
        title.isSelectable = true
        let sideBySide = inspector.frame.minY == list.frame.minY
        let card = TurnDetailCard(turn: t, width: width, minHeight: sideBySide ? 416 : 0)
        inspector.place(card, 0, 36, width, card.frame.height)
        inspector.frame.size.height = card.frame.maxY
    }
}

final class TurnDetailCard: OVBox {
    private let inset: CGFloat = 18

    init(turn t: AgentTurn, width: CGFloat, minHeight: CGFloat = 0) {
        super.init(frame: .init(x: 0, y: 0, width: width, height: 0))
        canDrawSubviewsIntoLayer = true
        bordered = true
        surface = WorkspaceStyle.surface
        let w = width - inset * 2

        // Meta row: timestamp + basis popover trigger
        label(TurnFormat.timestamp(t.start), inset, 16, w - 28, 18,
              color: WorkspaceStyle.subtext, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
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

        // Agent & model context row
        let contextY: CGFloat = 44
        place(BrandIcon(name: t.client, kind: .tool), inset, contextY + 2, 14, 14)
        let toolName = clientName(t.client)
        let toolMaxW = min(w * 0.30, OVText.width(toolName, 12, weight: .medium))
        label(toolName, inset + 20, contextY, toolMaxW, 18, size: 12, weight: .medium, color: WorkspaceStyle.text)
        let dotX = inset + 20 + toolMaxW + 6
        label("·", dotX, contextY, 8, 18, size: 12, color: WorkspaceStyle.subtext, align: .center)
        let modelIconX = dotX + 14
        place(BrandIcon(name: t.model, kind: .model), modelIconX, contextY + 2, 14, 14)
        let model = [t.model, t.effort].compactMap { $0 }.joined(
            separator: " · ")
        label(model, modelIconX + 20, contextY, max(20, width - inset - (modelIconX + 20)), 18, size: 12, color: WorkspaceStyle.subtext)

        // Hero duration with clear separation below the tool/model identity row
        let prefix = t.durationEstimated ? "≈" : ""
        let durationText = (prefix + TurnFormat.duration(t.durationMs), "")
        let durationSize = fittingMetricSize([durationText], preferred: 30, width: w)
        let duration = metricValue(durationText, size: durationSize)
        let durationY: CGFloat = 82
        place(duration, inset - 2, durationY, w + 4, duration.intrinsicContentSize.height)
        duration.setAccessibilityLabel(L("turns.duration"))
        duration.setAccessibilityValue(duration.stringValue)

        // Trim Maple Mono's tall line-box bottom padding using its baseline so section spacing stays crisp.
        var y = visualBottom(of: duration) + 18
        if let wait = t.toolWaitMs {
            y = breakdown(
                fraction: Double(wait) / Double(max(1, t.durationMs)), height: 6, y: y,
                left: (LF("turns.wait_value", TurnFormat.duration(wait)), WorkspaceStyle.toolWait),
                right: (LF("turns.remaining_value", TurnFormat.duration(t.durationMs - wait)), WorkspaceStyle.otherTurnTime))
            y += 18
        }

        // Section 2: 3-column performance metrics
        separator(at: y, inset: inset)
        y += 18

        let metrics = [
            (L("turns.speed"), prefix + TurnFormat.number(t.speed), "tok/s"),
            (L("token.reasoning"), t.reasoningTokens?.formatted(.number.locale(Localization.locale)) ?? "—", ""),
            (L("turns.ttft"), TurnFormat.number(t.ttftMs.map { Double($0) / 1000 }), t.ttftMs == nil ? "" : L("turns.seconds_unit")),
        ]
        let gap: CGFloat = 14
        let column = (w - gap * 2) / 3
        let headings = metrics.map { metric in
            UI.label(metric.0, 11, .regular, WorkspaceStyle.subtext, wrap: true)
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
        let ruleHeight = max(28, metricsBottom - y - 2)
        for i in 1..<metrics.count {
            let ruleX = inset + CGFloat(i) * (column + gap) - gap / 2
            swatch(.separatorColor.withAlphaComponent(0.65), ruleX, y + 2, 0.5, ruleHeight, radius: 0)
        }
        y = metricsBottom + 20

        // Section 3: Generated tokens breakdown + responses/tool calls footer
        separator(at: y, inset: inset)
        y += 18

        func count(_ value: Int64?) -> String {
            value?.formatted(.number.locale(Localization.locale)) ?? "—"
        }
        label(L("turns.generated"), inset, y, w * 0.6, 18, size: 11, color: WorkspaceStyle.subtext)
        label(count(t.generatedTokens), inset + w * 0.6, y, w * 0.4, 18,
              color: WorkspaceStyle.text, align: .right,
              font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold))
        y += 24
        if let reasoning = t.reasoningTokens {
            y = breakdown(
                fraction: t.reasoningShare ?? 0, height: 6, y: y + 4,
                left: (L("token.reasoning") + " " + count(reasoning), WorkspaceStyle.reasoningTokens),
                right: (L("turns.other_output") + " " + count(t.generatedTokens - reasoning), WorkspaceStyle.outputTokens))
            y += 16
        } else {
            y += 8
        }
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
            .font: DisplayNumberFont.native(size: size), .foregroundColor: WorkspaceStyle.text,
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

        let leftWidth = OVText.width(left.0, 10) + 12
        let rightWidth = OVText.width(right.0, 10) + 12
        let stacked = leftWidth + rightWidth + 12 > width
        var legendY = y + height + 8
        for (index, legend) in [left, right].enumerated() {
            let x = index == 0 || stacked ? inset : bounds.width - inset - rightWidth
            if index == 1, stacked { legendY += 18 }
            swatch(legend.1, x, legendY + 5.5, 5, 5, radius: 2.5)
            let available = stacked ? width - 12 : (index == 0 ? leftWidth : rightWidth) - 12
            label(legend.0, x + 10, legendY, available, size: 10)
        }
        return legendY + 16
    }
}
