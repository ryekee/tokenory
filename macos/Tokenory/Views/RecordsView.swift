// [INPUT]: Paged records, filter identity, selected record and archived time zone.
// [OUTPUT]: Reusable AppKit rows, exact totals, footer and a revision-aware inspector.
// [POS]: Render the visible page and scope price snapshot requests to the selected record.
import AppKit
import Observation

private struct RecordColumns {
    let frames: [CGRect]
    let compact: Bool
    init(width: CGFloat, compact: Bool, height: CGFloat) {
        self.compact = compact
        let tokenWidth = max(74, min(96, width - 490))
        let fixed: [CGFloat] = compact ? [92, 48, 72, 0, tokenWidth, 84, 12] : [108, 48, 104, 0, 102, 100, 12]
        let gap: CGFloat = compact ? 8 : 12
        let margin: CGFloat = compact ? 12 : 16
        let flexible = width - margin * 2 - 6 * gap - fixed.reduce(0, +)
        var x = margin
        frames = fixed.map { w in
            let w = w == 0 ? max(40, flexible) : w
            defer { x += w + gap }
            return .init(x: x, y: 0, width: w, height: height)
        }
    }
    func textFrame(at column: Int, hasIcon: Bool = false, trailing: CGFloat = 0) -> CGRect {
        var box = frames[column]
        if hasIcon {
            box.origin.x += 20
            box.size.width -= 20
        }
        box.size.width = max(0, box.width - trailing)
        return box
    }
    func paint(_ value: String, column: Int, font: NSFont, color: NSColor, hasIcon: Bool = false, trailing: CGFloat = 0) {
        var box = textFrame(at: column, hasIcon: hasIcon, trailing: trailing)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = column == 3 ? .byTruncatingMiddle : .byTruncatingTail
        paragraph.alignment = column >= 4 ? .right : .left
        let h = ceil(font.ascender - font.descender + font.leading)
        box.origin.y = floor(box.midY - h / 2)
        box.size.height = h + 2
        (value as NSString).draw(in: box, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
}

private final class RecordFastMark: NSImageView {
    init() {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        contentTintColor = WorkspaceStyle.fastUsage
        identifier = .init("Tokenory.record.fast")
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("fast.title"))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

private final class RecordRow: NSTableCellView {
    private var strings: [String] = []
    private let tool = NSImageView()
    private let model = NSImageView()
    private let fast = RecordFastMark()
    private var modelTextFrame = CGRect.zero
    private var truncatedModel: String?
    private var toolName: String?
    private var modelName: String?
    override func layout() {
        super.layout()
        let layout = RecordColumns(width: bounds.width, compact: compact, height: bounds.height)
        for (index, icon) in [(2, tool), (3, model)] {
            icon.frame = NSRect(x: layout.frames[index].minX, y: floor(bounds.midY - 7), width: 14, height: 14)
        }
        model.isHidden = !fast.isHidden && layout.frames[3].width < 90
        let column = layout.frames[3]
        fast.frame = .init(x: column.maxX - 12, y: floor(bounds.midY - 6), width: 12, height: 12)
        modelTextFrame = layout.textFrame(at: 3, hasIcon: !model.isHidden, trailing: fast.isHidden ? 0 : 16)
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
        if modelName != detail.model {
            modelName = detail.model
            model.image = Brand.image(detail.model, kind: .model)
            model.contentTintColor = model.image?.isTemplate == true ? .labelColor : nil
        }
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
            (chosen ? WorkspaceStyle.selection.withAlphaComponent(0.12) : NSColor.labelColor.withAlphaComponent(0.05))
                .setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 7, yRadius: 7).fill()
        }
        let columns = RecordColumns(width: bounds.width, compact: compact, height: bounds.height)
        for (i, value) in strings.enumerated() {
            let font =
                [1, 4, 5].contains(i)
                ? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                : .systemFont(ofSize: 12, weight: i == 3 ? .medium : .regular)
            columns.paint(value, column: i, font: font, color: .labelColor,
                          hasIcon: i == 2 || (i == 3 && !model.isHidden), trailing: i == 3 && !fast.isHidden ? 16 : 0)
        }
        columns.paint("›", column: 6, font: .systemFont(ofSize: 14, weight: .semibold), color: .tertiaryLabelColor)
        if !chosen && !hover {
            NSColor.separatorColor.withAlphaComponent(0.12).setFill()
            NSRect(x: 16, y: bounds.maxY - 0.5, width: max(0, bounds.width - 32), height: 0.5).fill()
        }
    }
}

private final class PagePillButton: ActionButton {
    private let active: Bool
    init(_ label: String, active: Bool, action: @escaping () -> Void) {
        self.active = active
        super.init(label, action: action)
        isBordered = false
        hoverBackground = !active
        hoverCornerRadius = 7
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        attributedTitle = NSAttributedString(
            string: label,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: active ? .semibold : .regular),
                .foregroundColor: active ? WorkspaceStyle.onSelection : NSColor.labelColor,
                .paragraphStyle: style,
            ])
    }
    override func draw(_ dirtyRect: NSRect) {
        if active {
            WorkspaceStyle.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        super.draw(dirtyRect)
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
    var compact = false
    private let fonts: [NSFont] = [
        .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
        .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
    ]
    private lazy var totals = fonts.map { DashboardRollingValue(value: "", font: $0) }
    private var readings = ["", "", ""]

    func update(_ summary: UsageSummary, animated: Bool) {
        readings = [
            LF("usage.record_count", summary.recordCount),
            summary.recordCount > 0 ? summary.tokens.formatted(.number.locale(Localization.locale)) : "",
            summary.recordCount > 0 ? summary.knownEstimatedCostUsd.map { usd($0) } ?? "—" : "",
        ]
        for (label, value) in zip(totals, readings) {
            if label.superview == nil { addSubview(label) }
            label.setValue(value, animated: animated)
        }
        totals[1].setAccessibilityLabel(L("usage.tokens"))
        totals[2].setAccessibilityLabel(L(summary.costStatus == "partial" ? "cost.known" : "cost.estimate"))
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let columns = RecordColumns(width: bounds.width, compact: compact, height: 50).frames
        let leading = columns[0].minX
        let gap: CGFloat = compact ? 8 : 12
        let countWidth = min(110, widthOfReading(0))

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
            label.font = scale == 1 ? base : .monospacedDigitSystemFont(ofSize: base.pointSize * scale, weight: .medium)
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
        WorkspaceStyle.canvas.withAlphaComponent(0.65).setFill()
        CGRect(x: 0, y: 51, width: bounds.width, height: 36).fill()
        NSColor.separatorColor.setFill()
        for y in [50, 87] { CGRect(x: 0, y: CGFloat(y), width: bounds.width, height: 0.5).fill() }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let translation = NSAffineTransform()
        translation.translateX(by: 0, yBy: 51)
        translation.concat()
        let cols = RecordColumns(width: bounds.width, compact: compact, height: 36)
        for (index, value) in [
            L("field.date"), L("field.time"), L("field.tool"), L("field.model"), "Tokens", L("cost.estimate"),
        ].enumerated() {
            cols.paint(value, column: index, font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor)
        }
    }
}

final class RecordsView: NativeCard, NSTableViewDelegate, NSTableViewDataSource {
    private let store: UsageStore
    private var report: UsageReport
    private let table = RecordTable()
    private let column = NSTableColumn(identifier: .init("detail"))
    private let scroll = NSScrollView()
    private let horizontal = NSScrollView()
    private let body = TopView()
    private let header = RecordHeader()
    private let footer = TopView()
    private let line = UI.rule()
    private let label = UI.label("", 11, .regular, .secondaryLabelColor)
    private var labels = [UsageDetail.ID: RecordLabels]()
    private var labelTask: Task<Void, Never>?
    private var filter: UsageFilter
    private var compact = false
    private var compactColumns: Bool
    private var isActive: Bool
    private var selectedID: UsageDetail.ID?
    private var openDetail: (UsageDetail) -> Void
    private let openDatePicker: () -> Void
    private var pageButtons: NSStackView?
    private var pageSize: WorkspaceDropdown<Int>?
    private var empty: NSView?
    private var currentZone: TimeZone
    private var wasLoading = false
    private var displayedFilter: UsageFilter { filter }
    private var hasDimensions: Bool {
        displayedFilter.client != nil || displayedFilter.provider != nil || displayedFilter.model != nil
            || displayedFilter.source != nil || displayedFilter.conversation != nil
    }
    private var page: Int { displayedFilter.offset / displayedFilter.limit }
    private var pageCount: Int {
        max(1, (Int(report.summary.recordCount) + displayedFilter.limit - 1) / displayedFilter.limit)
    }
    private var replacementPage: Int? {
        guard isActive, displayedFilter == store.reportSelection, !store.loading, page >= pageCount else { return nil }
        return pageCount - 1
    }
    enum PageItem: Hashable {
        case page(Int)
        case leadingEllipsis
        case trailingEllipsis

        static func make(page: Int, pageCount: Int) -> [Self] {
            guard pageCount > 7 else { return (0..<max(0, pageCount)).map(Self.page) }
            let last = pageCount - 1
            if page <= 3 {
                return (0...4).map(Self.page) + [.trailingEllipsis, .page(last)]
            }
            if page >= last - 3 {
                return [.page(0), .leadingEllipsis] + ((last - 4)...last).map(Self.page)
            }
            return [
                .page(0), .leadingEllipsis, .page(page - 1), .page(page), .page(page + 1), .trailingEllipsis, .page(last),
            ]
        }
    }

    private var pageItems: [PageItem] {
        PageItem.make(page: page, pageCount: pageCount)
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
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        addSubview(horizontal)
        addSubview(footer)
        footer.addSubview(line)
        footer.addSubview(label)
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
        table.rowHeight = 39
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
        updateRows(reset: true, animate: false)
    }
    func update(_ next: UsageReport, active: Bool, selected: UsageDetail.ID?, inspector: Bool) {
        let selectedFilter = store.reportFilter ?? store.reportSelection
        let changed = filter != selectedFilter
        let rebuild =
            changed || report.revision != next.revision || next.details.count != report.details.count
            || report.details.first?.id != next.details.first?.id || currentZone != store.systemTimeZone
        let paged = filter.offset != selectedFilter.offset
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
            if active && paged { UI.fade(footer, duration: DashboardMotion.paginationDuration) }
            updateRows(reset: changed, animate: active && dateChanged)
        } else if wasLoading != store.loading || (active && replacementPage != nil) {
            updateFooter()
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { report.details.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard report.details.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("usage.record")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? RecordRow ?? RecordRow()
        cell.identifier = identifier
        let detail = report.details[row]
        cell.configure(detail, labels: labels[detail.id], zone: currentZone, compact: compact)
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
                    ActionButton(L(key)) { [weak self] in
                        guard let self else { return }
                        if pages { go(to: 0) } else if hasDimensions { store.clearRecordFilters() } else { openDatePicker() }
                    })
            }
            empty = group
            body.addSubview(group)
        }
        let count = report.summary.recordCount
        label.stringValue = LF(
            "record.range", report.details.isEmpty ? 0 : filter.offset + 1, filter.offset + report.details.count, count)
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        label.textColor = .secondaryLabelColor
        footer.isHidden = report.details.isEmpty
        pageSize?.removeFromSuperview()
        pageSize = nil
        if count > 50 {
            let selector = WorkspaceDropdown(
                value: filter.limit, options: [50, 100, 200], width: 120, title: { LF("pagination.per_page", $0) }
            ) { [weak self] limit in
                guard let self else { return }
                var f = store.filter
                f.limit = limit
                f.offset = 0
                store.filter = f
            }
            selector.setAccessibilityLabel(L("pagination.page_size"))
            selector.controlSize = .small
            selector.isEnabled = !store.loading
            footer.addSubview(selector)
            pageSize = selector
        }
        pageButtons?.removeFromSuperview()
        pageButtons = nil
        if pageCount > 1 {
            let buttons = UI.row([], gap: 3)
            let width = max(
                28,
                ceil(
                    (String(pageCount) as NSString).size(withAttributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
                    ]).width) + 4)
            func arrow(_ symbol: String, _ name: String, _ target: Int) {
                let b = UI.icon(symbol, L(name)) { [weak self] in self?.go(to: target) }
                b.isEnabled = (0..<pageCount).contains(target) && !store.loading
                buttons.addArrangedSubview(b.sized(28, 28))
            }
            arrow("chevron.left", "action.previous", page - 1)
            for item in pageItems {
                if case .page(let n) = item {
                    let b = PagePillButton(String(n + 1), active: n == page) { [weak self] in self?.go(to: n) }
                    b.setAccessibilityLabel(LF("pagination.go_to", n + 1))
                    b.isEnabled = !store.loading
                    if n == page { b.setAccessibilityValue(1) }
                    buttons.addArrangedSubview(b.sized(width, 28))
                } else {
                    let ellipsis = UI.label("…")
                    ellipsis.alignment = .center
                    buttons.addArrangedSubview(ellipsis.sized(width, 28))
                }
            }
            arrow("chevron.right", "action.next", page + 1)
            footer.addSubview(buttons)
            pageButtons = buttons
        }
        needsLayout = true
    }
    func footerHeight(width: CGFloat) -> CGFloat {
        guard !footer.isHidden else { return 0 }
        guard let buttons = pageButtons else { return 46 }
        let n = report.summary.recordCount
        let reserved = (LF("record.range", n, n, n) as NSString).size(withAttributes: [.font: label.font!]).width
        return reserved + 164 + buttons.fittingSize.width > width ? 78 : 48
    }
    override func layout() {
        super.layout()
        let height = footerHeight(width: bounds.width)
        footer.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        let wraps = height > 50
        let buttonWidth = pageButtons?.fittingSize.width ?? 0
        let buttonX = bounds.width - buttonWidth - 12
        pageButtons?.frame = .init(x: buttonX, y: height - 37, width: buttonWidth, height: 28)
        let end = wraps ? bounds.width - 12 : buttonX - (buttonWidth > 0 ? 16 : 0)
        pageSize?.frame = .init(x: end - 120, y: wraps ? 6 : (height - 26) / 2, width: 120, height: 26)
        label.frame = .init(
            x: 12, y: wraps ? 10 : (height - 17) / 2, width: max(0, end - (pageSize == nil ? 12 : 140)), height: 17)
        horizontal.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - height))
        body.frame = CGRect(
            origin: .zero, size: .init(width: max(512, horizontal.contentSize.width), height: horizontal.contentSize.height))
        scroll.frame = .init(x: 0, y: 88, width: body.bounds.width, height: max(0, body.bounds.height - 88))
        let next = compactColumns || scroll.contentSize.width < 670
        if column.width != scroll.contentSize.width { column.width = scroll.contentSize.width }
        if header.frame.width != scroll.contentSize.width {
            header.frame = .init(x: 0, y: 0, width: scroll.contentSize.width, height: 88)
            header.needsDisplay = true
        }
        if compact != next {
            compact = next
            header.compact = next
            header.needsDisplay = true
            header.needsLayout = true
            table.reloadData()
        }
        if let empty {
            let size = empty.fittingSize
            empty.frame = NSRect(
                x: (body.bounds.width - size.width) / 2, y: scroll.frame.midY - size.height / 2, width: size.width,
                height: size.height)
        }
    }
    private func go(to page: Int) {
        guard (0..<pageCount).contains(page) else { return }
        let offset = page * store.filter.limit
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
                    contentRect: .init(x: 0, y: 0, width: 600, height: 540), styleMask: [.titled], backing: .buffered,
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
        font = .systemFont(ofSize: 17, weight: .semibold)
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

private final class RecordInspector: NativeCard {
    private var snapshot: Task<Void, Never>?
    private var cachedPrice: String?
    private var expandedDisclosures = Set<String>()
    private lazy var snapshotOutput: NSScrollView = {
        let output = NSScrollView()
        output.drawsBackground = false
        output.hasVerticalScroller = true
        output.sized(nil, 180)
        output.documentView = snapshotText
        return output
    }()
    private lazy var snapshotText: NSTextView = {
        let text = NSTextView()
        text.drawsBackground = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.isEditable = false
        text.isSelectable = true
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        return text
    }()
    private let store: UsageStore
    private var detail: UsageDetail
    private let sheet: Bool
    private let close: () -> Void
    private let title = UI.row([])
    private let stack = UI.column([], gap: 14)
    init(store: UsageStore, detail: UsageDetail, sheet: Bool, close: @escaping () -> Void) {
        self.store = store
        self.detail = detail
        self.sheet = sheet
        self.close = close
        super.init(frame: .zero)
        let wrapper = UI.column([], gap: 16)
        wrapper.addWide(title)
        let scroll = UI.scroll(stack)
        wrapper.addWide(scroll)
        if sheet {
            let done = ActionButton(L("action.done"), action: close)
            done.keyEquivalent = "\r"
            wrapper.addWide(UI.row([UI.gap(), done]))
        }
        wrapper.pin(to: self, inset: sheet ? 24 : 16)
        updateTitle()
        updateBody()
    }
    func update(_ next: UsageDetail) {
        guard detail != next else { return }
        let titleChanged = detail.model != next.model || detail.inferenceSpeed != next.inferenceSpeed
        if detail.priceSnapshotId != next.priceSnapshotId {
            cancelSnapshot()
            cachedPrice = nil
            snapshotText.string = ""
            if next.priceSnapshotId == nil { expandedDisclosures.remove("price.snapshot") }
        }
        detail = next
        if titleChanged { updateTitle() }
        updateBody()
    }
    private func updateTitle() {
        title.clearRows()
        title.addArrangedSubview(BrandIcon(name: detail.model, kind: .model, size: 22))
        title.addArrangedSubview(RecordModelTitle(detail.model))
        if let mode = detail.inferenceSpeed, mode.isFast {
            let fast = RecordFastMark()
            fast.toolTip = mode.fastHelp
            title.addArrangedSubview(fast.sized(14, 14))
        }
        title.addArrangedSubview(UI.gap())
        if !sheet {
            let b = UI.icon("xmark", L("record.close_details"), close)
            b.keyEquivalent = "\u{1b}"
            title.addArrangedSubview(b.sized(24, 24))
        }
    }
    private func updateBody() {
        stack.clearRows()
        func row(_ name: String, _ value: String, mono: Bool = false) {
            let field = UI.label(value, 13, .regular, .labelColor, wrap: true)
            if mono { field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular) }
            field.isSelectable = true
            field.preferredMaxLayoutWidth = sheet ? 365 : 156
            let label = UI.label(L(name), 12, .regular, .secondaryLabelColor)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addWide(UI.row([label, UI.gap(), field], gap: 5))
        }
        row("field.date", Localization.day(detail.date))
        let tool = UI.row([BrandIcon(name: detail.client, kind: .tool), UI.label(clientName(detail.client))])
        let provider = UI.row([BrandIcon(name: detail.provider, kind: .provider), UI.label(detail.provider)])
        stack.addWide(
            UI.row([
                UI.label(L("field.tool_provider"), 12, .regular, .secondaryLabelColor), UI.gap(),
                sheet ? UI.row([tool, UI.label("/"), provider]) : UI.column([tool, provider], gap: 4),
            ]))
        row("field.source", detail.source)
        stack.addWide(UI.rule())
        let t = detail.tokens
        for (key, n) in [
            ("input", t.input), ("output", t.output), ("cache_read", t.cacheRead), ("cache_write", t.cacheWrite),
            ("reasoning", t.reasoning),
        ] {
            row("token." + key, n.formatted(.number.locale(Localization.locale)), mono: true)
        }
        stack.addWide(UI.rule())
        row("cost.estimate", usd(detail.estimatedCostUsd), mono: true)
        row("field.source_cost", detail.sourceCostUsd.map { usd($0) } ?? L("value.unavailable"), mono: true)
        stack.addWide(UI.rule())
        if let id = detail.sessionId { row("field.session", id) }
        row("field.date_basis", detail.timezone ?? L("value.unknown_timezone"))
        if let basis = detail.costBasis {
            let text = UI.label(basis, 11, .regular, .secondaryLabelColor, wrap: true)
            text.isSelectable = true
            text.preferredMaxLayoutWidth = sheet ? 535 : 250
            disclosure("cost.calculation", content: text) { _ in }
        }
        if detail.priceSnapshotId != nil {
            disclosure("price.snapshot", content: snapshotOutput) { [weak self] expanded in
                if expanded { self?.loadSnapshot() } else { self?.cancelSnapshot() }
            }
            if expandedDisclosures.contains("price.snapshot") { loadSnapshot() }
        }
    }
    private func disclosure(_ key: String, content: NSView, change: @escaping (Bool) -> Void) {
        let button = ActionButton(L(key), action: {})
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
        func show(_ expanded: Bool, _ button: ActionButton?) {
            content.isHidden = !expanded
            button?.image = NSImage(
                systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
            button?.setAccessibilityExpanded(expanded)
        }
        show(expandedDisclosures.contains(key), button)
        button.invoke = { [weak self, weak button] in
            guard let self else { return }
            let expand = content.isHidden
            if expand { expandedDisclosures.insert(key) } else { expandedDisclosures.remove(key) }
            show(expand, button)
            change(expand)
        }
        stack.addWide(button)
        stack.addWide(content)
    }
    private func loadSnapshot() {
        guard let id = detail.priceSnapshotId, cachedPrice == nil, snapshot == nil else { return }
        snapshotText.string = L("usage.loading")
        snapshot = Task { [weak self, store] in
            do {
                let value = try await store.perform("priceSnapshot", payload: .object(["id": .string(id)]))
                let result = try await Self.format(value)
                guard let self, !Task.isCancelled, self.detail.priceSnapshotId == id else { return }
                snapshot = nil
                cachedPrice = result
                snapshotText.string = result
            } catch {
                guard let self, !Task.isCancelled, self.detail.priceSnapshotId == id else { return }
                snapshot = nil
                snapshotText.string = L("record.snapshot_failed") + "\n" + error.localizedDescription
            }
        }
    }
    private func cancelSnapshot() {
        snapshot?.cancel()
        snapshot = nil
    }
    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { cancelSnapshot() }
        super.viewWillMove(toWindow: window)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, expandedDisclosures.contains("price.snapshot") { loadSnapshot() }
    }
    @concurrent private static func format(_ value: JSONValue) async throws -> String {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
