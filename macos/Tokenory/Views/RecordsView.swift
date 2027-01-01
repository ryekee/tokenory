// [INPUT]: Paged records, filter identity, selected record and archived time zone.
// [OUTPUT]: Aligned table labels and actions, exact totals, grouped archive days, the common ledger pager and the record inspector with shared spacing and labels.
// [POS]: Reflow preserves the visible record. Scrolling moves the date anchor without reloading rows or fetching details.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

private struct RecordColumns {
    let frames: [CGRect]
    let compact: Bool
    static let regularHeight: CGFloat = 39
    static let pairedHeight: CGFloat = 50

    init(width: CGFloat, compact: Bool, height: CGFloat, header: Bool = false) {
        self.compact = compact
        let margin = WorkspaceLayout.tableInset
        let gap = WorkspaceLayout.group
        let fixed: [CGFloat] = compact ? [94, 0, 74, 86, 12] : [108, 48, 104, 0, 102, 100, 12]
        let flexible = width - margin * 2 - CGFloat(fixed.count - 1) * gap - fixed.reduce(0, +)
        var x = margin
        let slots = fixed.map { w -> CGRect in
            let w = w == 0 ? max(40, flexible) : w
            defer { x += w + gap }
            return .init(x: x, y: 0, width: w, height: height)
        }
        // Preserve the same column indices for drawing, VoiceOver and the model tooltip.
        if compact {
            func pair(_ rect: CGRect) -> [CGRect] {
                guard !header else { return [rect, rect] }
                let top = CGRect(x: rect.minX, y: rect.midY - 18, width: rect.width, height: 18)
                return [top, top.offsetBy(dx: 0, dy: 18)]
            }
            frames = pair(slots[0]) + pair(slots[1]) + Array(slots[2...])
        } else {
            frames = slots
        }
    }
    func textFrame(at column: Int, hasIcon: Bool = false, trailing: CGFloat = 0) -> CGRect {
        var box = frames[column]
        if hasIcon {
            let inset: CGFloat = compact ? 26 : 20
            box.origin.x += inset
            box.size.width -= inset
        }
        box.size.width = max(0, box.width - trailing)
        return box
    }
    func paint(_ value: String, column: Int, font: NSFont, color: NSColor, hasIcon: Bool = false,
               trailing: CGFloat = 0, centeredTime: Bool = false) {
        var box = textFrame(at: column, hasIcon: hasIcon, trailing: trailing)
        if compact && centeredTime {
            if column == 1 { box.origin.y -= box.height / 2 }
            if column == 0 { box.origin.y -= 6 }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = column == 3 ? .byTruncatingMiddle : .byTruncatingTail
        paragraph.alignment = column >= 4 ? .right : .left
        let h = ceil(font.ascender - font.descender + font.leading)
        box.origin.y = floor(box.midY - h / 2)
        box.size.height = h + 2
        (value as NSString).draw(in: box, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
}

private final class RecordRow: NSTableCellView {
    private static let numberFont = DisplayNumberFont.native(size: 13)
    private var strings: [String] = []
    private let tool = NSImageView()
    private let model = NSImageView()
    private let fast = FastMark("Tokenory.record.fast")
    private var modelTextFrame = CGRect.zero
    private var truncatedModel: String?
    private var toolName: String?
    private var modelName: String?
    override func layout() {
        super.layout()
        let layout = RecordColumns(width: bounds.width, compact: compact, height: bounds.height)
        // One tool mark identifies both lines in a paired row.
        let side: CGFloat = compact ? 18 : 14
        tool.frame = NSRect(x: layout.frames[2].minX, y: floor(bounds.midY - side / 2), width: side, height: side)
        let column = layout.frames[3]
        model.frame = NSRect(x: column.minX, y: floor(column.midY - 7), width: 14, height: 14)
        fast.frame = .init(x: column.maxX - 12, y: floor(column.midY - 6), width: 12, height: 12)
        modelTextFrame = layout.textFrame(at: 3, hasIcon: true, trailing: fast.isHidden ? 0 : 16)
        if let name = modelName, (name as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        ]).width > modelTextFrame.width {
            truncatedModel = name
        } else {
            truncatedModel = nil
        }
    }
    func truncatedName(at point: NSPoint) -> (name: String, anchor: CGRect)? {
        guard let truncatedModel, modelTextFrame.contains(point) else { return nil }
        return (truncatedModel, modelTextFrame.insetBy(dx: 0, dy: 3))
    }
    private var area: NSTrackingArea?
    private var hover = false
    var compact = false
    var showsDay = false {
        didSet { if showsDay != oldValue { needsDisplay = true } }
    }
    var endsDay = false
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(chosen ? 1 : 0)
        }
    }
    var activate: (() -> Void)?
    override var isFlipped: Bool { true }
    override func accessibilityPerformPress() -> Bool {
        activate?()
        return true
    }
    func configure(_ detail: UsageDetail, labels: RecordLabels?, zone: TimeZone, compact: Bool) {
        self.compact = compact
        let isFast = detail.inferenceSpeed?.isFast == true
        fast.isHidden = !isFast
        fast.toolTip = isFast ? detail.inferenceSpeed?.fastHelp : nil
        strings = [
            labels?.date(compact: compact) ?? Localization.day(detail.date, compact: compact),
            labels?.time ?? RecordTime.display(detail, fallbackTimeZone: zone),
            clientName(detail.client), detail.model, compactTokens(detail.total),
            usd(detail.estimatedCostUsd),
        ]
        if tool.superview == nil {
            for view in [tool, model] {
                view.setAccessibilityElement(false)
                view.imageScaling = .scaleProportionallyUpOrDown
                addSubview(view)
            }
            fast.setAccessibilityElement(false)
            addSubview(fast)
        }
        if toolName != detail.client {
            toolName = detail.client
            tool.image = Brand.image(detail.client, kind: .tool)
            tool.contentTintColor = tool.image?.isTemplate == true ? .labelColor : nil
        }
        model.isHidden = compact
        if !compact, modelName != detail.model || model.image == nil {
            model.image = Brand.image(detail.model, kind: .model)
            model.contentTintColor = model.image?.isTemplate == true ? .labelColor : nil
        } else if compact {
            model.image = nil
        }
        modelName = detail.model
        needsLayout = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        var spoken = strings
        if isFast { spoken.insert(L("fast.title"), at: 4) }
        setAccessibilityLabel(spoken.joined(separator: ", "))
        setAccessibilityHelp(L("action.record_details"))
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let next = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        area = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) {
        hover = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hover = false
        needsDisplay = true
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        hover = false
        truncatedModel = nil
    }
    override func draw(_ dirtyRect: NSRect) {
        if chosen || hover {
            let rect = bounds.insetBy(dx: 8, dy: 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            (chosen ? WorkspaceStyle.sidebarSelectionFill : NSColor.labelColor.withAlphaComponent(0.055)).setFill()
            path.fill()
            if chosen {
                WorkspaceStyle.sidebarSelectionStroke.setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
        }
        let columns = RecordColumns(width: bounds.width, compact: compact, height: bounds.height)
        let dateVisible = showsDay || hover
        for (i, value) in strings.enumerated() {
            if i == 0 && !dateVisible { continue }
            let font: NSFont = switch i {
            case 0: WorkspaceStyle.rounded(compact ? 11 : 12, .medium)
            case 1: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            case 4, 5: Self.numberFont
            case 2: WorkspaceType.compactLabel
            default: .systemFont(ofSize: 12, weight: .medium)
            }
            let muted = i == 0 || i == 2 || value == "—"
            columns.paint(value, column: i, font: font, color: muted ? WorkspaceStyle.subtext : WorkspaceStyle.text,
                          hasIcon: i == 2 || i == 3, trailing: i == 3 && !fast.isHidden ? 16 : 0,
                          centeredTime: !showsDay)
        }
        if !chosen && !hover {
            let x = endsDay ? columns.frames[0].minX : columns.frames[compact ? 2 : 1].minX
            (endsDay ? NSColor.separatorColor : WorkspaceStyle.rowHairline).setFill()
            NSRect(x: x, y: bounds.maxY - 0.5, width: max(0, bounds.width - x - 16), height: 0.5).fill()
            return
        }
        let cx = columns.frames[6].midX
        let cy = bounds.midY
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: cx - 2.2, y: cy - 3.8))
        arrow.line(to: NSPoint(x: cx + 2.0, y: cy))
        arrow.line(to: NSPoint(x: cx - 2.2, y: cy + 3.8))
        arrow.lineWidth = 1.4
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        WorkspaceStyle.selection.setStroke()
        arrow.stroke()
    }
}

private final class RecordTable: NSTableView {
    var choose: (Int) -> Void = { _ in }
    private let modelTip = CursorTooltip()
    private let modelHover = HoverDwell<Int>.groupedLabels
    private var tracking: NSTrackingArea?
    private var pointer = CGPoint.zero
    private var presentedRow: Int?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        observeModelHover()
    }
    override func mouseEntered(with event: NSEvent) { updateModelHover(event) }
    override func mouseMoved(with event: NSEvent) { updateModelHover(event) }
    override func mouseExited(with event: NSEvent) {
        modelHover.update(nil)
        hideModelTip()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            modelHover.reset()
            hideModelTip()
        }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc func resetModelHover() {
        modelHover.reset()
        hideModelTip()
    }
    private func updateModelHover(_ event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        let index = row(at: pointer)
        let hasName = modelReading(at: index) != nil
        modelHover.update(hasName ? index : nil)
        showModelTip()
    }
    private func observeModelHover() {
        withObservationTracking {
            _ = modelHover.readoutTarget
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeModelHover()
                self?.showModelTip()
            }
        }
    }
    private func modelReading(at index: Int) -> (name: String, anchor: CGRect)? {
        guard index >= 0, index < numberOfRows,
              let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? RecordRow,
              let reading = cell.truncatedName(at: cell.convert(pointer, from: self)) else { return nil }
        return (reading.name, convert(reading.anchor, from: cell))
    }
    private func showModelTip() {
        guard let index = modelHover.readoutTarget, let reading = modelReading(at: index) else {
            hideModelTip()
            return
        }
        guard index != presentedRow else { return }
        let font = NSFont.systemFont(ofSize: 11)
        let label = UI.label(reading.name, 11, .regular, .labelColor, wrap: true)
        label.lineBreakMode = .byCharWrapping
        let width = min(360, ceil((reading.name as NSString).size(withAttributes: [.font: font]).width) + 4)
        label.preferredMaxLayoutWidth = width
        label.frame.size = .init(width: width, height: ceil(label.cell?.cellSize(
            forBounds: .init(x: 0, y: 0, width: width, height: 4096)).height ?? 16))
        modelTip.show(label, in: self, at: pointer, avoiding: reading.anchor, aboveLeading: true)
        presentedRow = index
    }
    private func hideModelTip() {
        guard presentedRow != nil else { return }
        modelTip.hide()
        presentedRow = nil
    }
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode), selectedRow >= 0 { choose(selectedRow) } else { super.keyDown(with: event) }
    }
}

private final class RecordHeader: TopView {
    static let height: CGFloat = 78
    var compact = false
    private var fonts: [NSFont] = [
        WorkspaceStyle.rounded(17, .semibold),
        DisplayNumberFont.native(size: 12),
        DisplayNumberFont.native(size: 12),
    ]
    private lazy var totals = fonts.map { DashboardRollingValue(value: "", font: $0) }
    private var readings = ["", "", ""]

    func update(_ summary: UsageSummary, animated: Bool) {
        readings = [
            LF("usage.record_count", summary.recordCount),
            summary.recordCount > 0 ? summary.tokens.formatted(.number.locale(Localization.locale)) : "",
            summary.recordCount > 0 ? summary.knownEstimatedCostUsd.map { usd($0) } ?? "—" : "",
        ]
        // Both amounts keep the same size. Very long totals need room for the exact digits.
        let digits = max(readings[1].count, readings[2].count)
        let numberFont = DisplayNumberFont.native(size: digits <= 8 ? 19 : digits <= 10 ? 16 : 12)
        fonts[1] = numberFont
        fonts[2] = numberFont
        for (label, value) in zip(totals, readings) {
            if label.superview == nil { addSubview(label) }
            label.setValue(value, animated: animated)
        }
        totals[1].setAccessibilityLabel(L("usage.tokens"))
        totals[1].textColor = WorkspaceStyle.selection
        totals[2].textColor = summary.knownEstimatedCostUsd == nil ? WorkspaceStyle.subtext : WorkspaceStyle.costColor
        totals[2].setAccessibilityLabel(L(summary.costStatus == "partial" ? "cost.known" : "cost.estimate"))
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let columns = RecordColumns(width: bounds.width, compact: compact, height: 50).frames
        let leading = columns[0].minX
        let gap: CGFloat = compact ? 8 : 12
        let countWidth = min(bounds.width / 3, widthOfReading(0))

        // Totals can extend into the empty model area above the column labels.
        let tokenWidth = widthOfReading(1)
        let costRight = columns[5].maxX
        positionTotal(2, right: costRight, leftLimit: leading + countWidth + min(tokenWidth, bounds.width / 3) + gap * 2)
        let tokenRight = min(columns[4].maxX, totals[2].frame.minX - gap)
        positionTotal(1, right: tokenRight, leftLimit: leading + countWidth + gap)

        func positionTotal(_ index: Int, right: CGFloat, leftLimit: CGFloat) {
            let label = totals[index]
            let available = max(1, right - leftLimit)
            let base = fonts[index]
            let scale = min(1, available / max(1, widthOfReading(index)))
            label.font = scale == 1 ? base : DisplayNumberFont.native(size: base.pointSize * scale)
            let size = label.intrinsicContentSize
            label.frame = NSRect(x: right - size.width, y: floor((50 - size.height) / 2),
                                 width: size.width, height: size.height)
        }
        let count = totals[0]
        let size = count.intrinsicContentSize
        let end = totals[1].frame.minX - gap
        count.frame = NSRect(x: leading, y: floor((50 - size.height) / 2),
                             width: min(size.width, max(0, end - leading)), height: size.height)
    }
    private func widthOfReading(_ index: Int) -> CGFloat {
        ceil((readings[index] as NSString).size(withAttributes: [.font: fonts[index]]).width)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        CGRect(x: 16, y: bounds.height - 0.5, width: max(0, bounds.width - 32), height: 0.5).fill()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let translation = NSAffineTransform()
        translation.translateX(by: 0, yBy: 43)
        translation.concat()
        let cols = RecordColumns(width: bounds.width, compact: compact, height: 36, header: true)
        let labels = [L("field.date"), L("field.time"), L("field.tool"), L("field.model"), "Tokens", L("cost.estimate")]
        for index in compact ? [0, 2, 4, 5] : Array(labels.indices) {
            let title = compact && index < 4 ? labels[index] + " · " + labels[index + 1] : labels[index]
            cols.paint(title, column: index, font: WorkspaceType.column, color: WorkspaceStyle.subtext)
        }
    }
}

final class RecordsView: NativeCard, NSTableViewDelegate, NSTableViewDataSource {
    private let content = TopView()
    private let store: UsageStore
    private var report: UsageReport
    private let table = RecordTable()
    private let column = NSTableColumn(identifier: .init("detail"))
    private let scroll = NSScrollView()
    private let horizontal = NSScrollView()
    private let body = TopView()
    private let header = RecordHeader()
    private var visibleDayRow = 0
    private lazy var footer = LedgerPagination(scope: "records") { [weak self] in self?.go(to: $0) }
    private var labels = [UsageDetail.ID: RecordLabels]()
    private var labelTask: Task<Void, Never>?
    private var filter: UsageFilter
    private var compact = false
    private var compactColumns: Bool
    private var isActive: Bool
    private var selectedID: UsageDetail.ID?
    private var openDetail: (UsageDetail) -> Void
    private let openDatePicker: () -> Void
    private var empty: NSView?
    private var currentZone: TimeZone
    private var wasLoading = false
    fileprivate var displayedFilter: UsageFilter { filter }
    private var hasDimensions: Bool {
        displayedFilter.client != nil || displayedFilter.provider != nil || displayedFilter.model != nil
            || displayedFilter.source != nil || displayedFilter.conversation != nil
    }
    private var page: LedgerPagination.Page {
        .init(offset: displayedFilter.offset, limit: displayedFilter.limit,
              total: Int(report.summary.recordCount), rows: report.details.count)
    }
    private var replacementPage: Int? {
        guard isActive, displayedFilter == store.reportSelection, !store.loading, page.index >= page.count else { return nil }
        return page.count - 1
    }

    init(
        store: UsageStore, report: UsageReport, isActive: Bool, selectedID: UsageDetail.ID?, compactColumns: Bool,
        openDetail: @escaping (UsageDetail) -> Void, openDatePicker: @escaping () -> Void
    ) {
        self.store = store
        self.report = report
        self.isActive = isActive
        self.selectedID = selectedID
        self.compactColumns = compactColumns
        self.openDetail = openDetail
        self.openDatePicker = openDatePicker
        self.filter = store.reportFilter ?? store.reportSelection
        self.currentZone = store.systemTimeZone
        super.init(frame: .zero)
        // Clip the scrolling content without clipping the NativeCard's own shadow.
        content.wantsLayer = true
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        addSubview(content)
        content.addSubview(horizontal)
        content.addSubview(footer)
        horizontal.drawsBackground = false
        horizontal.hasHorizontalScroller = true
        horizontal.autohidesScrollers = true
        horizontal.automaticallyAdjustsContentInsets = false
        horizontal.documentView = body
        body.addSubview(header)
        body.addSubview(scroll)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        table.addTableColumn(column)
        column.resizingMask = .autoresizingMask
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.rowHeight = RecordColumns.regularHeight
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(click)
        table.choose = { [weak self] row in self?.choose(row) }
        table.setAccessibilityLabel(L("nav.details"))
        scroll.documentView = table
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(table, selector: #selector(RecordTable.resetModelHover),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisibleDay),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        updateRows(reset: true, animate: false)
    }
    fileprivate var position: NSPoint {
        get { NSPoint(x: horizontal.contentView.bounds.minX, y: scroll.contentView.bounds.minY) }
        set {
            horizontal.restorePosition(.init(x: newValue.x, y: 0))
            scroll.restorePosition(.init(x: 0, y: newValue.y))
        }
    }
    func update(_ next: UsageReport, active: Bool, selected: UsageDetail.ID?, inspector: Bool) {
        let selectedFilter = store.reportFilter ?? store.reportSelection
        let changed = filter != selectedFilter
        let rebuild =
            changed || report.revision != next.revision || next.details.count != report.details.count
            || report.details.first?.id != next.details.first?.id || currentZone != store.systemTimeZone
        let dateChanged = filter.from != selectedFilter.from || filter.to != selectedFilter.to
        filter = selectedFilter
        report = next
        currentZone = store.systemTimeZone
        isActive = active
        if !active { table.resetModelHover() }
        if compactColumns != inspector {
            compactColumns = inspector
            needsLayout = true
        }
        if selectedID != selected {
            let old = selectedID
            selectedID = selected
            for id in [old, selected].compactMap({ $0 }) {
                if let index = report.details.firstIndex(where: { $0.id == id }),
                    let row = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RecordRow
                {
                    row.chosen = id == selected
                }
            }
        }
        if rebuild {
            updateRows(reset: changed, animate: active && dateChanged)
        } else if wasLoading != store.loading || (active && replacementPage != nil) {
            updateFooter()
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { report.details.count }
    func isDateAnchor(_ row: Int) -> Bool {
        guard report.details.indices.contains(row) else { return false }
        return row == visibleDayRow || row == 0 || report.details[row - 1].date != report.details[row].date
    }
    @objc private func updateVisibleDay() {
        // Keep the first readable date in view. Full labels remain on every row for VoiceOver.
        let offset = max(0, scroll.contentView.bounds.minY - 6)
        let index = min(max(0, report.details.count - 1), Int(ceil(offset / table.rowHeight)))
        guard index != visibleDayRow else { return }
        let old = visibleDayRow
        visibleDayRow = index
        for row in [old, index] where row < table.numberOfRows {
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RecordRow
            cell?.showsDay = isDateAnchor(row)
        }
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard report.details.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("usage.record")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? RecordRow ?? RecordRow()
        cell.identifier = identifier
        let detail = report.details[row]
        cell.configure(detail, labels: labels[detail.id], zone: currentZone, compact: compact)
        cell.showsDay = isDateAnchor(row)
        cell.endsDay = row + 1 == report.details.count || report.details[row + 1].date != detail.date
        cell.chosen = selectedID == detail.id
        cell.activate = { [weak self] in self?.openDetail(detail) }
        return cell
    }
    @objc private func click() { choose(table.clickedRow) }
    private func choose(_ index: Int) {
        guard report.details.indices.contains(index) else { return }
        openDetail(report.details[index])
    }
    private func updateRows(reset: Bool, animate: Bool) {
        table.resetModelHover()
        labels = [:]
        labelTask?.cancel()
        let details = report.details
        let zone = currentZone
        labelTask = Task { [weak self] in
            let result = await RecordLabels.prepare(details, language: Localization.identifier, timeZone: zone)
            guard !Task.isCancelled else { return }
            self?.labels = result
        }
        header.update(report.summary, animated: animate)
        table.reloadData()
        if reset && !details.isEmpty { table.scrollRowToVisible(0) }
        updateVisibleDay()
        updateFooter()
    }
    private func updateFooter() {
        wasLoading = store.loading
        if let replacementPage {
            Task { [weak self] in
                if self?.replacementPage == replacementPage { self?.go(to: replacementPage) }
            }
        }
        empty?.removeFromSuperview()
        empty = nil
        if report.details.isEmpty {
            let pages = report.summary.recordCount > 0
            let message = L(pages ? "record.empty_page" : hasDimensions ? "record.no_matches" : "usage.empty")
            let group = UI.column([
                DesktopSymbol(hasDimensions ? .filter : .records, size: 30), UI.label(message, 16, .semibold),
            ])
            group.alignment = .centerX
            if displayedFilter == store.reportSelection && !store.loading {
                let key = pages ? "record.first_page" : hasDimensions ? "record.clear_filters" : "record.change_dates"
                group.addArrangedSubview(
                    ActionButton.command(L(key)) { [weak self] in
                        guard let self else { return }
                        if pages { go(to: 0) } else if hasDimensions { store.clearRecordFilters() } else { openDatePicker() }
                    })
            }
            empty = group
            body.addSubview(group)
        }
        footer.update(page, enabled: !store.loading && displayedFilter == store.reportSelection)
        needsLayout = true
    }
    func footerHeight(width: CGFloat) -> CGFloat { footer.height(for: width) }
    override func layout() {
        super.layout()
        content.frame = bounds
        content.layer?.cornerRadius = radius
        let height = footerHeight(width: bounds.width)
        footer.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        horizontal.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - height))
        body.frame = CGRect(
            origin: .zero, size: .init(width: max(512, horizontal.contentSize.width), height: horizontal.contentSize.height))
        scroll.frame = .init(x: 0, y: RecordHeader.height, width: body.bounds.width,
                             height: max(0, body.bounds.height - RecordHeader.height))
        let next = scroll.contentSize.width < (compactColumns ? 760 : 710)
        if column.width != scroll.contentSize.width { column.width = scroll.contentSize.width }
        if header.frame.width != scroll.contentSize.width {
            header.frame = .init(x: 0, y: 0, width: scroll.contentSize.width, height: RecordHeader.height)
            header.needsDisplay = true
        }
        if compact != next {
            let first = scroll.contentView.bounds.minY / table.rowHeight
            let visible = table.rows(in: scroll.contentView.bounds)
            let selected = selectedID.flatMap { id in report.details.firstIndex { $0.id == id } }
            compact = next
            table.resetModelHover()
            table.rowHeight = next ? RecordColumns.pairedHeight : RecordColumns.regularHeight
            header.compact = next
            header.needsDisplay = true
            header.needsLayout = true
            table.reloadData()
            scroll.restorePosition(.init(x: 0, y: first * table.rowHeight))
            if let selected, visible.contains(selected) { table.scrollRowToVisible(selected) }
            updateVisibleDay()
        }
        if let empty {
            let size = empty.fittingSize
            empty.frame = NSRect(
                x: (body.bounds.width - size.width) / 2, y: scroll.frame.midY - size.height / 2, width: size.width,
                height: size.height)
        }
    }
    private func go(to index: Int) {
        guard (0..<page.count).contains(index), !store.loading, displayedFilter == store.reportSelection else { return }
        let offset = index * displayedFilter.limit
        if store.filter.offset != offset { store.filter.offset = offset }
    }
}

enum RecordTime {
    static func display(_ detail: UsageDetail, fallbackTimeZone: TimeZone) -> String {
        let granularity = detail.metadata["granularity"].string
        guard let timestamp = detail.timestampMs, granularity != "day", granularity != "sourceRecord" else { return "—" }
        let zone = detail.timezone.flatMap(TimeZone.init(identifier:)) ?? fallbackTimeZone
        let instant = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
        guard Localization.dayKey(instant, timeZone: zone) == detail.date else { return "—" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = calendar.dateComponents([.hour, .minute], from: instant)
        guard let hour = components.hour, let minute = components.minute else { return "—" }
        return String(format: "%02d:%02d", hour, minute)
    }
}

private struct RecordLabels: Sendable {
    let standardDate: String
    let compactDate: String
    let time: String

    func date(compact: Bool) -> String { compact ? compactDate : standardDate }

    @concurrent static func prepare(_ details: [UsageDetail], language: String, timeZone: TimeZone) async -> [UsageDetail.ID:
        Self]
    {
        var dates: [String: (standard: String, compact: String)] = [:]
        var result: [UsageDetail.ID: Self] = [:]
        for detail in details {
            guard !Task.isCancelled else { return [:] }
            let date: (standard: String, compact: String)
            if let cached = dates[detail.date] {
                date = cached
            } else {
                let standard = Localization.day(detail.date, compact: false, language: language)
                let compact =
                    language == "zh-Hans" ? Localization.day(detail.date, compact: true, language: language) : standard
                date = (standard, compact)
                dates[detail.date] = date
            }
            result[detail.id] = Self(
                standardDate: date.standard, compactDate: date.compact,
                time: RecordTime.display(detail, fallbackTimeZone: timeZone))
        }
        return result
    }
}

final class RecordWorkspace: TopView {
    struct Restoration: Codable {
        let filter: UsageFilter
        let position: NSPoint
        let selectedID: UsageDetail.ID?
    }

    func restoration(cancelRequests: Bool = true) -> Restoration {
        if cancelRequests { inspector?.cancelRequests() }
        return Restoration(filter: list.displayedFilter, position: list.position, selectedID: selected?.id)
    }

    func restore(_ saved: Restoration) {
        guard saved.filter == list.displayedFilter else { return }
        if let id = saved.selectedID, let item = report.details.first(where: { $0.id == id }) { select(item) }
        layoutSubtreeIfNeeded()
        list.position = saved.position
    }

    private let store: UsageStore
    private var list: RecordsView!
    private var report: UsageReport
    private var inspector: RecordInspector?
    private var inspectorWidth: CGFloat { min(352, bounds.width - 632) }
    private var sheet: NSWindow?
    private var wide: Bool { bounds.width >= 936 }
    private var active = true
    private var selected: UsageDetail?
    init(store: UsageStore, report: UsageReport, openDatePicker: @escaping () -> Void) {
        self.store = store
        self.report = report
        super.init(frame: .zero)
        list = RecordsView(
            store: store, report: report, isActive: true, selectedID: nil, compactColumns: false,
            openDetail: { [weak self] in self?.select($0) }, openDatePicker: openDatePicker)
        addSubview(list)
    }
    func update(report: UsageReport, active: Bool) {
        self.active = active
        self.report = report
        if let selected {
            guard active, let latest = report.details.first(where: { $0.id == selected.id }) else {
                select(nil)
                return
            }
            self.selected = latest
            inspector?.update(latest)
        }
        list.update(report, active: active, selected: selected?.id, inspector: wide && selected != nil)
    }
    func select(_ item: UsageDetail?) {
        let next = wide && selected?.id == item?.id ? nil : item
        let expanded = selected != nil
        selected = next
        if let sheet {
            sheet.sheetParent?.endSheet(sheet)
            self.sheet = nil
        }
        inspector?.cancelRequests()
        inspector?.removeFromSuperview()
        inspector = nil
        list.update(report, active: active, selected: next?.id, inspector: wide && next != nil)
        if expanded != (next != nil), wide { UI.fade(self, duration: DashboardMotion.panelDuration) }
        if let next {
            let detail = RecordInspector(store: store, detail: next, sheet: !wide) { [weak self] in self?.select(nil) }
            inspector = detail
            if wide {
                detail.frame = NSRect(x: bounds.width - inspectorWidth, y: 0, width: inspectorWidth, height: bounds.height)
                addSubview(detail)
            } else if let window {
                let sheet = NSWindow(
                    contentRect: .init(x: 0, y: 0, width: 600, height: 620), styleMask: [.titled], backing: .buffered,
                    defer: false)
                sheet.isReleasedWhenClosed = false
                detail.frame.size = sheet.contentLayoutRect.size
                sheet.contentView = detail
                self.sheet = sheet
                window.beginSheet(sheet)
            }
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        if let selected, wide && sheet != nil || !wide && sheet == nil && window != nil {
            self.selected = nil
            select(selected)
        }
        let width = wide && inspector != nil ? inspectorWidth : 0
        list.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - width - (width > 0 ? 16 : 0)), height: bounds.height)
        if width > 0 { inspector?.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height) }
    }
}

private final class RecordModelTitle: NSTextField {
    init(_ model: String) {
        super.init(frame: .zero)
        stringValue = model
        font = WorkspaceStyle.rounded(16, .semibold)
        isBordered = false
        drawsBackground = false
        isEditable = false
        isSelectable = true
        lineBreakMode = .byTruncatingMiddle
        maximumNumberOfLines = 1
        cell?.usesSingleLineMode = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        toolTip = intrinsicContentSize.width > newSize.width ? stringValue : nil
    }
}

/// Single-layer inset card matching the menubar tool list (14pt outer radius, 6pt uniform padding).
private final class RecordInsetGroup: NSView {
    private let contentStack = UI.column([], gap: 2)

    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let hairline = NSView()
                hairline.wantsLayer = true
                hairline.layer?.backgroundColor = WorkspaceStyle.rowHairline.cgColor
                hairline.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let wrapper = UI.row([hairline])
                contentStack.addWide(wrapper)
            }
            contentStack.addWide(row)
        }
        contentStack.edgeInsets = .init(top: 9, left: 0, bottom: 0, right: 0)
        contentStack.pin(to: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 0.5, width: bounds.width, height: 0.5).fill()
    }
}

/// Values are selectable. Keep hover treatment for the rows that open something.
private final class RecordInsetRow: NSView {
    init(label labelText: String, dotColor: NSColor?, valueField: NSTextField, numeric: Bool) {
        super.init(frame: .zero)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        var leading: [NSView] = []
        if let dotColor {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            dot.layer?.backgroundColor = dotColor.cgColor
            dot.setAccessibilityElement(false)
            dot.sized(6, 6)
            leading.append(dot)
        }
        // Keep the value and its unit together. Longer localized labels can wrap.
        let title = UI.label(labelText, 12.5, .regular, WorkspaceStyle.subtext, wrap: numeric)
        if numeric {
            valueField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        } else {
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        leading.append(title)
        let leftGroup = UI.row(leading)
        let row = UI.row([leftGroup, UI.gap(), valueField], gap: numeric ? 6 : 12)
        row.edgeInsets = .init(top: 7, left: 0, bottom: 7, right: 0)
        row.pin(to: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// The strip shares the breakdown's color order, including reasoning and cached tokens.
private final class RecordTokenStrip: NSView {
    private let segments: [(CGFloat, NSColor)]

    init(tokens: TokenBreakdown) {
        let parts: [(Int64, NSColor)] = [
            (tokens.input, WorkspaceStyle.localUsage),
            (tokens.output, WorkspaceStyle.outputTokens),
            (tokens.cacheRead, WorkspaceStyle.cacheRead),
            (tokens.cacheWrite, WorkspaceStyle.cacheWrite),
            (tokens.reasoning, WorkspaceStyle.reasoningTokens),
        ]
        let total = max(1.0, parts.reduce(0.0) { $0 + Double($1.0) })
        self.segments = parts.map { (CGFloat(Double($0.0) / total), $0.1) }
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 7).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.midY, yRadius: bounds.midY)
        WorkspaceStyle.localUsage.withAlphaComponent(0.08).setFill()
        path.fill()
        path.addClip()
        var x: CGFloat = 0
        for (fraction, color) in segments {
            let width = bounds.width * fraction
            if width > 0 {
                color.withAlphaComponent(0.85).setFill()
                CGRect(x: x, y: 0, width: width + 0.5, height: bounds.height).fill()
            }
            x += width
        }
    }
}

struct ParsedCostBasis: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case structured(
            source: String,
            period: String,
            assumption: String?,
            speedFactor: Double,
            longContext: Bool,
            aggregate: Bool
        )
        case note(String)
    }

    let kind: Kind

    static func parse(_ raw: String) -> ParsedCostBasis {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let speedRange = trimmed.range(of: "; speed factor "),
            let contextRange = trimmed.range(of: "; long context ", range: speedRange.upperBound..<trimmed.endIndex)
        else {
            return ParsedCostBasis(kind: .note(trimmed))
        }

        let prefix = String(trimmed[..<speedRange.lowerBound])
        let speedString = String(trimmed[speedRange.upperBound..<contextRange.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        guard let speedFactor = Double(speedString), speedFactor.isFinite else {
            return ParsedCostBasis(kind: .note(trimmed))
        }

        let suffix = String(trimmed[contextRange.upperBound...])
        let longContext: Bool
        let modePart: String
        if suffix.hasPrefix("true; ") {
            longContext = true
            modePart = String(suffix.dropFirst("true; ".count))
        } else if suffix.hasPrefix("false; ") {
            longContext = false
            modePart = String(suffix.dropFirst("false; ".count))
        } else {
            longContext = suffix.hasPrefix("true")
            modePart = suffix
        }
        let aggregate = modePart.hasPrefix("aggregate")

        // Split prefix into "{source}; {period}; {assumption}" while preserving semicolons inside known periods.
        let source: String
        let afterSource: String
        if let firstSep = prefix.range(of: "; ") {
            source = String(prefix[..<firstSep.lowerBound]).trimmingCharacters(in: .whitespaces)
            afterSource = String(prefix[firstSep.upperBound...])
        } else {
            source = prefix
            afterSource = ""
        }

        let knownPeriods = [
            "off-peak (50%); Asia/Shanghai",
            "peak; Asia/Shanghai",
            "fixed rate",
        ]
        var period = ""
        var assumption: String?
        if let matchedPeriod = knownPeriods.first(where: { afterSource == $0 || afterSource.hasPrefix($0 + "; ") }) {
            period = matchedPeriod
            if afterSource.count > matchedPeriod.count + 2 {
                let tail = String(afterSource.dropFirst(matchedPeriod.count + 2)).trimmingCharacters(in: .whitespaces)
                assumption = tail.isEmpty ? nil : tail
            }
        } else if let sep = afterSource.range(of: "; ") {
            period = String(afterSource[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = String(afterSource[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            assumption = tail.isEmpty ? nil : tail
        } else {
            period = afterSource.trimmingCharacters(in: .whitespaces)
        }

        return ParsedCostBasis(
            kind: .structured(
                source: source,
                period: period,
                assumption: assumption,
                speedFactor: speedFactor,
                longContext: longContext,
                aggregate: aggregate
            )
        )
    }

    static func friendlySource(_ source: String) -> (label: String, tooltip: String?) {
        let lower = source.lowercased()
        let tooltip = lower.hasPrefix("http://") || lower.hasPrefix("https://") ? source : nil
        if lower.contains("openai.com") {
            return (LF("record.basis_source_official", "OpenAI"), tooltip)
        }
        if lower.contains("claude.com") || lower.contains("anthropic.com") {
            return (LF("record.basis_source_official", "Anthropic"), tooltip)
        }
        if lower.contains("ai.google.dev") || lower.contains("cloud.google.com") || lower.contains("gemini") {
            return (LF("record.basis_source_official", "Google"), tooltip)
        }
        if lower.contains("deepseek.com") {
            return (LF("record.basis_source_official", "DeepSeek"), tooltip)
        }
        if lower.contains("mimo.xiaomi.com") || lower.contains("mimo.mi.com") {
            return (LF("record.basis_source_official", "Xiaomi MiMo"), tooltip)
        }
        if lower.contains("devin.ai") {
            return (LF("record.basis_source_official", "Devin"), tooltip)
        }
        if lower.contains("openrouter.ai") {
            return ("OpenRouter", tooltip)
        }
        if lower == "litellm" {
            return (L("record.basis_source_litellm"), nil)
        }
        if lower.contains("tokens.ci") {
            return (L("record.basis_source_tokens_ci"), tooltip)
        }
        if let url = URL(string: source), let host = url.host, !host.isEmpty {
            return (host, source)
        }
        return (source, nil)
    }

    static func friendlyRule(period: String, speedFactor: Double, longContext: Bool, aggregate: Bool) -> String {
        var tags: [String] = []
        if period.hasPrefix("off-peak") {
            tags.append(L("record.basis_period_offpeak"))
        } else if period.hasPrefix("peak") {
            tags.append(L("record.basis_period_peak"))
        } else if period == "fixed rate" {
            tags.append(L("record.basis_period_fixed"))
        } else if !period.isEmpty {
            tags.append(period)
        }

        if speedFactor != 1 {
            let factorText = speedFactor.formatted(.number.grouping(.never).precision(.significantDigits(1...10)).locale(Localization.locale))
            tags.append(LF("record.basis_speed", factorText))
        }
        if longContext {
            tags.append(L("record.basis_long_context"))
        }
        tags.append(L(aggregate ? "record.basis_mode_aggregate" : "record.basis_mode_request"))
        return tags.joined(separator: " · ")
    }

    static func friendlyNote(_ note: String) -> String {
        switch note {
        case "estimated": return L("cost.estimate")
        case "source": return L("field.source_cost")
        case "no verified price for this provider/model": return L("record.basis_unverified")
        case "conflicting model identity": return L("record.basis_conflict")
        case "speed-specific rate not verified": return L("record.basis_speed_unverified")
        case "a populated token category has no rate": return L("record.basis_missing_category")
        case "tokens.ci exported model estimate (USD); not an OpenAI charge": return L("record.basis_tokens_ci_export")
        default: return note
        }
    }
}

final class RecordInspector: NativeCard {
    private var pricingTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?
    private var pricing: RecordPricing?
    private var pricingError: String?
    private let pricingContainer = UI.column([], gap: 2)
    private let store: UsageStore
    private var detail: UsageDetail
    private let sheet: Bool
    private let close: () -> Void
    private let header = UI.column([], gap: 6)
    private let stack = UI.column([], gap: WorkspaceLayout.headingGap)

    init(store: UsageStore, detail: UsageDetail, sheet: Bool, close: @escaping () -> Void) {
        self.store = store
        self.detail = detail
        self.sheet = sheet
        self.close = close
        super.init(frame: .zero)
        let wrapper = UI.column([], gap: WorkspaceLayout.section)
        wrapper.addWide(header)
        let scroll = UI.scroll(stack)
        wrapper.addWide(scroll)
        if sheet {
            let done = ActionButton.command(L("action.done"), prominent: true, action: close)
            done.keyEquivalent = "\r"
            wrapper.addWide(UI.row([UI.gap(), done]))
        }
        wrapper.pin(to: self, inset: sheet ? 22 : 16)
        updateHeader()
        updateBody()
        loadPricing()
    }

    func update(_ next: UsageDetail) {
        guard detail != next else { return }
        // The same catalog can yield different rates as usage, time or speed changes.
        cancelRequests()
        pricing = nil
        pricingError = nil
        detail = next
        updateHeader()
        updateBody()
        loadPricing()
    }

    private func updateHeader() {
        header.clearRows()
        let titleRow = UI.row([])
        titleRow.addArrangedSubview(BrandIcon(name: detail.model, kind: .model, size: 22))
        titleRow.addArrangedSubview(RecordModelTitle(detail.model))
        if let mode = detail.inferenceSpeed, mode.isFast {
            let fast = FastMark("Tokenory.record.fast")
            fast.toolTip = mode.fastHelp
            titleRow.addArrangedSubview(fast.sized(14, 14))
        }
        titleRow.addArrangedSubview(UI.gap())
        if !sheet {
            let b = UI.icon("xmark", L("record.close_details"), close)
            b.keyEquivalent = "\u{1b}"
            b.hoverCornerRadius = 8
            titleRow.addArrangedSubview(b.sized(24, 24))
        }
        header.addWide(titleRow)

        let timeText = RecordTime.display(detail, fallbackTimeZone: store.systemTimeZone)
        let dateStamp = timeText == "—" ? Localization.day(detail.date) : "\(Localization.day(detail.date)) \(timeText)"
        let stamp = UI.label(dateStamp, 12, .regular, WorkspaceStyle.subtext)
        stamp.setContentCompressionResistancePriority(.required, for: .horizontal)
        let meta = UI.row([
            stamp,
            UI.label("·", 12, .regular, WorkspaceStyle.subtext.withAlphaComponent(0.6)),
            BrandIcon(name: detail.client, kind: .tool, size: 12),
            UI.label(clientName(detail.client), 12, .medium, WorkspaceStyle.subtext),
            UI.gap(),
        ], gap: 5)
        header.addWide(meta)
    }

    private func makeRow(_ nameKey: String, _ value: String, dotColor: NSColor? = nil, numeric: Bool = false, tooltip: String? = nil) -> NSView {
        let field = UI.label(value, numeric ? 13 : 12.5, .regular, WorkspaceStyle.text.withAlphaComponent(0.90), wrap: !numeric)
        if numeric {
            field.font = DisplayNumberFont.native(size: 13)
            field.alignment = .right
        }
        field.isSelectable = true
        field.preferredMaxLayoutWidth = sheet ? 350 : 150
        let row = RecordInsetRow(label: L(nameKey), dotColor: dotColor, valueField: field, numeric: numeric)
        if let tooltip { row.toolTip = tooltip }
        return row
    }

    private func recordTotals() -> NSView {
        func heroColumn(_ titleKey: String, value: String, color: NSColor, subtitle: String? = nil) -> NSView {
            let title = UI.label(L(titleKey), font: WorkspaceType.compactLabel, color: WorkspaceStyle.subtext)
            let number = UI.label(value, 22, .semibold, color)
            let isCost = titleKey == "cost.estimate"
            number.identifier = .init(isCost ? "record-inspector-cost" : "record-inspector-tokens")
            let width: CGFloat = sheet ? 212 : 126
            let size = stride(from: CGFloat(sheet ? 26 : 23), through: 12, by: -1).first {
                (value as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: $0)]).width <= width
            } ?? 12
            number.font = DisplayNumberFont.native(size: size)
            number.isSelectable = true
            var items: [NSView] = [title, number]
            if let subtitle {
                let note = UI.label(subtitle, 11, .regular, WorkspaceStyle.subtext, wrap: true)
                note.alignment = .right
                items.append(note)
            }
            let col = UI.column(items, gap: WorkspaceLayout.captionGap)
            col.alignment = isCost ? .trailing : .leading
            col.edgeInsets = .init(top: 8, left: 0, bottom: 4, right: 0)
            return col
        }
        let tokensCol = heroColumn("usage.tokens", value: detail.total.formatted(.number.locale(Localization.locale)),
                                   color: WorkspaceStyle.selection)
        let sourceNote = detail.sourceCostUsd.map { "\(L("field.source_cost")) \(usd($0))" }
        let costCol = heroColumn("cost.estimate", value: usd(detail.estimatedCostUsd),
                                 color: detail.estimatedCostUsd == nil ? WorkspaceStyle.subtext : WorkspaceStyle.costColor,
                                 subtitle: sourceNote)

        let row = UI.row([tokensCol, costCol], gap: 14)
        row.alignment = .top
        row.distribution = .fillEqually
        return row
    }

    private func updateBody() {
        stack.clearRows()

        stack.addWide(recordTotals())

        let t = detail.tokens
        let stripWrap = UI.row([RecordTokenStrip(tokens: t)])
        stripWrap.edgeInsets = .init(top: 0, left: 0, bottom: 6, right: 0)
        let tokenRows: [NSView] = [
            ("input", t.input, WorkspaceStyle.localUsage),
            ("output", t.output, WorkspaceStyle.outputTokens),
            ("cache_read", t.cacheRead, WorkspaceStyle.cacheRead),
            ("cache_write", t.cacheWrite, WorkspaceStyle.cacheWrite),
            ("reasoning", t.reasoning, WorkspaceStyle.reasoningTokens),
        ].map { key, n, color in
            makeRow("token." + key, n.formatted(.number.locale(Localization.locale)), dotColor: color, numeric: true)
        }
        stack.addWide(UI.column([stripWrap] + tokenRows, gap: 2))

        if detail.costBasis != nil || detail.priceSnapshotId != nil {
            renderPricingSection()
            stack.addWide(RecordInsetGroup([pricingContainer]))
        }

        var provenanceRows: [NSView] = [makeRow("field.provider", detail.provider)]
        if let id = detail.sessionId { provenanceRows.append(makeRow("field.session", id)) }
        provenanceRows.append(makeRow("field.source", detail.source))
        provenanceRows.append(makeRow("field.date_basis", detail.timezone ?? L("value.unknown_timezone")))
        stack.addWide(RecordInsetGroup(provenanceRows))
    }

    private func renderPricingSection() {
        pricingContainer.clearRows()
        var rows: [NSView] = []
        var basisAssumption: String?

        if let basis = detail.costBasis, !basis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsedBasis = ParsedCostBasis.parse(basis)
            switch parsedBasis.kind {
            case let .structured(source, period, assumption, speedFactor, longContext, aggregate):
                let friendly = ParsedCostBasis.friendlySource(source)
                rows.append(makeRow("record.basis_source", friendly.label, tooltip: friendly.tooltip))
                let rule = ParsedCostBasis.friendlyRule(
                    period: period, speedFactor: speedFactor, longContext: longContext, aggregate: aggregate)
                rows.append(makeRow("record.basis_rule", rule))
                basisAssumption = assumption
            case .note(let note):
                rows.append(makeRow("cost.calculation", ParsedCostBasis.friendlyNote(note)))
            }
        }

        if detail.priceSnapshotId != nil {
            if let pricing {
                let captured = MenuRelativeTime.parseRFC3339(pricing.createdAt).map { TurnFormat.timestamp($0) }
                rows.append(makeRow("record.snapshot_time", captured ?? pricing.createdAt))
                if let rates = pricing.rates {
                    rows.append(makeRow("record.snapshot_matched_model", rates.matchedModel))
                    func rateRow(_ key: String, _ value: Double?, _ color: NSColor) {
                        guard let value else { return }
                        let formatted = value.formatted(.number.precision(.fractionLength(2...4)).locale(Locale(identifier: "en_US")))
                        rows.append(makeRow(key, LF("record.rate_per_million", formatted), dotColor: color, numeric: true))
                    }
                    rateRow("token.input", rates.input, WorkspaceStyle.localUsage)
                    let outputKey = detail.tokens.reasoning > 0 ? "record.output_reasoning" : "token.output"
                    rateRow(outputKey, rates.output, WorkspaceStyle.outputTokens)
                    rateRow("token.cache_read", rates.cacheRead, WorkspaceStyle.cacheRead)
                    rateRow("token.cache_write", rates.cacheWrite, WorkspaceStyle.cacheWrite)
                } else if detail.estimatedCostUsd != nil {
                    let note = UI.label(L("record.snapshot_no_match"), 12, .regular, WorkspaceStyle.subtext, wrap: true)
                    note.preferredMaxLayoutWidth = sheet ? 490 : 230
                    let wrap = UI.row([note])
                    wrap.edgeInsets = .init(top: 8, left: 12, bottom: 8, right: 12)
                    rows.append(wrap)
                }
                if let basisAssumption { rows.append(pricingNote(basisAssumption)) }
                let copyButton = ActionButton(L("record.snapshot_copy_json"), action: {})
                copyButton.isBordered = false
                copyButton.font = WorkspaceType.annotation
                copyButton.contentTintColor = WorkspaceStyle.selection
                copyButton.hoverCornerRadius = 6
                copyButton.setAccessibilityIdentifier("record-copy-snapshot-json")
                copyButton.invoke = { [weak self, weak copyButton] in
                    guard let copyButton else { return }
                    self?.copySnapshot(using: copyButton)
                }
                let footerRow = UI.row([
                    UI.label("\(L("record.snapshot_entries")) \(pricing.entryCount.formatted(.number.locale(Localization.locale)))",
                             11, .regular, WorkspaceStyle.subtext.withAlphaComponent(0.7)),
                    UI.gap(),
                    copyButton,
                ])
                footerRow.edgeInsets = .init(top: 6, left: 12, bottom: 6, right: 8)
                rows.append(footerRow)
            } else if let err = pricingError {
                let recovery = connectionRecovery()
                let title = UI.label(recovery?.title ?? L("record.snapshot_failed"), 12.5, .regular,
                                     WorkspaceStyle.subtext, wrap: true)
                let retry = ActionButton.command(recovery?.action ?? L("action.retry"), action: recovery?.retry ?? { [weak self] in
                    self?.loadPricing()
                })
                retry.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = UI.row([title, UI.gap(), retry])
                row.edgeInsets = .init(top: 6, left: 12, bottom: 6, right: 12)
                row.toolTip = recovery?.detail ?? err
                retry.setAccessibilityHelp(row.toolTip)
                rows.append(row)
            } else {
                let spin = UI.spinner()
                spin.startAnimation(nil)
                let loadingRow = UI.row([spin, UI.label(L("usage.loading"), font: WorkspaceType.caption, color: WorkspaceStyle.subtext)])
                loadingRow.edgeInsets = .init(top: 6, left: 12, bottom: 6, right: 12)
                loadingRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
                rows.append(loadingRow)
            }
        } else if let basisAssumption {
            rows.append(pricingNote(basisAssumption))
        }

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let hairline = NSView()
                hairline.wantsLayer = true
                hairline.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                hairline.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let wrapper = UI.row([hairline])
                wrapper.edgeInsets = .init(top: 0, left: 10, bottom: 0, right: 10)
                pricingContainer.addWide(wrapper)
            }
            pricingContainer.addWide(row)
        }
    }

    private func pricingNote(_ text: String) -> NSView {
        let label = UI.label(text, 11, .regular, WorkspaceStyle.subtext.withAlphaComponent(0.78), wrap: true)
        label.isSelectable = true
        label.preferredMaxLayoutWidth = sheet ? 490 : 230
        let wrap = UI.row([label])
        wrap.edgeInsets = .init(top: 6, left: 12, bottom: 4, right: 12)
        return wrap
    }

    // A record can stay open while the worker restarts. Retry only the visible record.
    private func connectionRecovery() -> WorkspaceWarning? {
        withObservationTracking {
            guard !store.connected, store.needsConnection || store.writerBlocked else { return nil }
            return WorkspaceWarning.global(store)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.window != nil, self.pricingError != nil else { return }
                if self.store.connected { self.loadPricing() } else { self.renderPricingSection() }
            }
        }
    }

    private func loadPricing() {
        guard detail.priceSnapshotId != nil, pricing == nil, pricingTask == nil else { return }
        if pricingError != nil {
            pricingError = nil
            renderPricingSection()
        }
        pricingTask = Task { [weak self, engine = store.engine, detail] in
            do {
                let result = try await engine.recordPricing(for: detail)
                guard let self, !Task.isCancelled, self.detail == detail else { return }
                pricingTask = nil
                pricing = result
                renderPricingSection()
            } catch {
                guard let self, !Task.isCancelled, self.detail == detail else { return }
                pricingTask = nil
                pricingError = UserFacingError.message(error)
                renderPricingSection()
            }
        }
    }

    private func copySnapshot(using button: ActionButton) {
        guard let id = detail.priceSnapshotId else { return }
        copyTask?.cancel()
        button.isEnabled = false
        button.toolTip = nil
        button.title = L("usage.loading")
        copyTask = Task { [weak self, weak button, engine = store.engine] in
            do {
                try Task.checkCancellation()
                let value = try await engine.request("priceSnapshot", payload: .object(["id": .string(id)]))
                let raw = try await Self.format(value)
                guard !Task.isCancelled, self?.detail.priceSnapshotId == id, let button else { return }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let copied = pasteboard.setString(raw, forType: .string)
                button.title = L(copied ? "record.snapshot_copied" : "record.snapshot_retry_copy")
                button.isEnabled = true
                guard copied else { return }
                try await Task.sleep(for: .seconds(1.8))
                button.title = L("record.snapshot_copy_json")
            } catch {
                guard !Task.isCancelled else { return }
                button?.isEnabled = true
                button?.title = L("record.snapshot_retry_copy")
                button?.toolTip = UserFacingError.message(error)
            }
        }
    }

    func cancelRequests() {
        pricingTask?.cancel()
        pricingTask = nil
        copyTask?.cancel()
        copyTask = nil
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { cancelRequests() }
        super.viewWillMove(toWindow: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { loadPricing() }
    }

    @concurrent private static func format(_ value: JSONValue) async throws -> String {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
