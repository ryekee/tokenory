// [INPUT]: Prepared rates, selected scope and the ledger's used model identities.
// [OUTPUT]: Compact rate actions, a searchable workspace selector, provider disclosures and in-place preview recovery.
// [POS]: The model picker sorts once away from the main actor and reuses rows while typing.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

private func priceTitle(_ entry: PriceCatalogEntry) -> String {
    entry.provider == "devin" && entry.model == "compactor" ? L("price.compactor_reference") : entry.model
}

extension PrefSession {
    func priceCards() -> [NSView] {
        [PrefRegion { [self] in priceActions() }, PrefRegion { [self] in priceCatalog() }]
    }

    private func priceActions() -> NSView {
        let retryPreview = priceFailure.map { $0.stage != .refresh } ?? false
        let refresh = Pref.button(L(retryPreview ? "price.preview_again" : "price.refresh"),
                                  enabled: !busy && priceReview == nil,
                                  states: [L("price.refresh"), L("price.preview_again")], refreshPricesAndPreview)
        let header: [NSView] = [
            Pref.explanation(L("price.automatic"), L("price.explanation"),
                             feedback: priceFailure.map { $0.title + " · " + $0.detail } ?? priceNotice, selectable: true),
            Pref.activity(pricingBusy && priceReview == nil), refresh
        ]
        var rows: [NSView] = [Pref.row(header)]
        if let review = priceReview {
            var details: [NSView] = []
            let estimate = review.estimate
            if review.usesSavedRates { details.append(Pref.note(L("price.refresh_fallback"))) }
            details.append(Pref.text(LF("price.preview_summary", estimate.records, usd(estimate.before), usd(estimate.after)), size: 12, wrap: true))
            if estimate.unpricedTokens > 0 { details.append(Pref.note(LF("price.preview_unpriced", compactTokens(estimate.unpricedTokens)))) }
            details.append(Pref.row([
                Pref.space(), Pref.activity(pricingBusy),
                Pref.button(L("action.cancel"), enabled: !pricingBusy) { [self] in priceReview = nil },
                Pref.button(L("price.apply"), enabled: !busy, prominent: true) { [self] in applyReprice(estimate) }
            ]))
            rows.append(Pref.column(details))
        }
        return Pref.options(rows)
    }

    private func priceCatalog() -> NSView {
        let catalog = store.priceCatalog
        var rows: [NSView] = [Pref.disclosure(L("price.rates"), open: ratesExpanded) { [self] in ratesExpanded.toggle() }]
        if ratesExpanded, let catalog {
            let picker = WorkspaceMenuButton(selectionTitle(catalog), action: {})
            picker.invoke = { [weak picker, self] in
                guard let picker else { return }
                let options = PrefModelPicker(prefs: self, catalog: catalog)
                let popover = picker.present(options, size: NSSize(width: 320, height: 408))
                options.dismiss = { [weak popover] in popover?.performClose(nil) }
            }
            picker.identifier = .init("price-catalog-scope")
            picker.setAccessibilityIdentifier("price-catalog-scope")
            picker.setAccessibilityLabel(L("price.scope"))
            picker.setAccessibilityValue(selectionTitle(catalog))
            picker.alignment = .left
            picker.lineBreakMode = .byTruncatingMiddle
            picker.toolTip = picker.title
            Pref.fitControl(picker, width: selectedModel == nil ? Pref.menuWidth : Pref.wideMenuWidth)
            let units = Pref.note(L("price.rate_units"), size: 11)
            rows.append(Pref.row([units, picker]))
            let providers = filtered(catalog)
            if providers.isEmpty && !catalog.providers.isEmpty && usedOnly && selectedModel == nil {
                let showAll = Pref.button(L("price.show_all")) { [self] in usedOnly = false }
                showAll.setAccessibilityIdentifier("price-show-all")
                rows.append(Pref.row([Pref.note(L("price.no_used_models"), size: 13), showAll]))
            } else if providers.isEmpty {
                rows.append(Pref.note(L("filter.no_models"), size: 13))
            } else {
                rows.append(PrefProviderList(providers, prefs: self))
            }
        } else if ratesExpanded, catalogLoadFailed {
            rows.append(Pref.retryRow(L("price.load_failed"), action: Pref.button(L("action.retry"), enabled: !busy) { [self] in
                Task { await loadPriceCatalog() }
            }))
        } else if ratesExpanded, store.error == nil {
            rows.append(Pref.row([Pref.activity(), Pref.note(L("usage.loading")), Pref.space()]))
        }
        var cards = [Pref.options(rows)]
        if let missing = catalog?.missing, !missing.isEmpty {
            var missingRows: [NSView] = [
                Pref.disclosure(LF("price.missing_models", missing.count), open: missingExpanded) { [self] in missingExpanded.toggle() }
            ]
            if missingExpanded {
                missingRows.append(Pref.note(L("price.missing_reason"), size: 11))
                for entry in missing {
                    let tokens = Pref.text(compactTokens(entry["tokens"].int ?? 0), size: 12)
                    tokens.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                    missingRows.append(Pref.row([Pref.brand(entry["model"].string ?? "", .model), Pref.space(), tokens]))
                }
            }
            cards.append(Pref.options(missingRows))
        }
        return Pref.column(cards, gap: Pref.cardGap)
    }

    private func selectionTitle(_ catalog: PriceCatalogPresentation) -> String {
        guard let selectedModel else { return L(usedOnly ? "price.scope_used" : "price.scope_all") }
        let provider = catalog.providers.first { $0.id == selectedModel.provider }
        let entry = provider?.groups.lazy.flatMap(\.entries).first { $0.model == selectedModel.model }
        return "\(provider?.title ?? selectedModel.provider) · \(entry.map(priceTitle) ?? selectedModel.model)"
    }

    private func filtered(_ catalog: PriceCatalogPresentation) -> [PriceProviderGroup] {
        let selected = selectedModel
        let used = usedOnly
        guard used || selected != nil else { return catalog.providers }
        return catalog.providers.compactMap { provider in
            if let selected, provider.id != selected.provider { return nil }
            let groups = provider.groups.compactMap { group -> PriceRateGroup? in
                let entries = group.entries.filter { entry in
                    let id = PriceModelIdentity(provider: entry.provider, model: entry.model)
                    return (!used || catalog.usedModels.contains(id)) && (selected == nil || selected == id)
                }
                return entries.isEmpty ? nil : PriceRateGroup(entries: entries)
            }
            return groups.isEmpty ? nil : PriceProviderGroup(id: provider.id, groups: groups)
        }
    }
}

/// Each provider keeps its native disclosure button. Expanding one provider only
/// changes that group's rows and the positions of the following providers.
private final class PrefProviderList: TopView {
    private struct Item {
        let provider: PriceProviderGroup
        let button: PrefButton
        let arrow: NSImageView
        var grid: PrefRateGrid?
    }

    private let prefs: PrefSession
    private var entries: [Item] = []
    private var contentHeight: CGFloat = 0
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: contentHeight) }

    init(_ providers: [PriceProviderGroup], prefs: PrefSession) {
        self.prefs = prefs
        super.init(frame: .zero)
        for (index, provider) in providers.enumerated() {
            let button = PrefButton(provider.title) { [weak self] _ in self?.toggle(index) }
            button.isBordered = false
            button.hover = true
            button.alignment = .left
            button.font = WorkspaceType.row
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.setAccessibilityIdentifier("price-provider-" + provider.id)
            button.setAccessibilityLabel(provider.title)
            let arrow = Pref.symbol("chevron.right", size: 10)
            button.addSubview(arrow)
            addSubview(button)
            entries.append(Item(provider: provider, button: button, arrow: arrow))
            update(index)
        }
        contentHeight = CGFloat(entries.count) * Pref.rowHeight
        setContentCompressionResistancePriority(.required, for: .vertical)
        setContentHuggingPriority(.required, for: .vertical)
    }

    private func toggle(_ index: Int) {
        let id = entries[index].provider.id
        if !prefs.expandedProviders.insert(id).inserted { prefs.expandedProviders.remove(id) }
        update(index)
        needsLayout = true
        if let scroll = enclosingScrollView { Pref.reveal(scroll) }
    }

    private func update(_ index: Int) {
        let provider = entries[index].provider
        let open = prefs.expandedProviders.contains(provider.id)
        entries[index].arrow.image = UI.line(open ? .chevronDown : .chevronRight, size: 12)
        entries[index].button.setAccessibilityExpanded(open)
        entries[index].button.setAccessibilityValue(L(open ? "state.expanded" : "state.collapsed"))
        entries[index].grid?.removeFromSuperview()
        let grid = open ? PrefRateGrid(provider) : nil
        if let grid { addSubview(grid) }
        entries[index].grid = grid
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for item in entries {
            item.button.frame = CGRect(x: 0, y: y, width: bounds.width, height: Pref.rowHeight)
            item.arrow.frame = NSRect(x: max(0, bounds.width - 12), y: (Pref.rowHeight - 12) / 2, width: 12, height: 12)
            y += Pref.rowHeight
            if let grid = item.grid {
                let width = max(1, bounds.width - 16)
                let height = grid.height(for: width)
                grid.frame = .init(x: 16, y: y, width: width, height: height)
                y += height + 10
            }
        }
        if contentHeight != y {
            contentHeight = y
            invalidateIntrinsicContentSize()
        }
        updateVisibleRows()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if let clip = enclosingScrollView?.contentView, window != nil {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateVisibleRows),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
            updateVisibleRows()
        }
    }

    @objc private func updateVisibleRows() {
        let viewport = visibleRect.insetBy(dx: 0, dy: -100)
        for item in entries {
            if item.button.image == nil, viewport.intersects(item.button.frame) {
                let image = Brand.image(item.provider.id, kind: .provider)
                image.size = .init(width: 18, height: 18)
                item.button.image = image
            }
            item.grid?.updateVisibleRows()
        }
    }
}

/// Rates share the pane's scroller. Measure names when the column width changes,
/// then mount only the native, selectable controls in and around the viewport.
private final class PrefRateGrid: TopView {
    private enum Row {
        case note(String), headings, group(PriceRateGroup), link
    }
    private static let tier = "deepseek-cn-2026-v1"
    private static let fields = [
        ("token.input", "input_cost_per_token"),
        ("token.cache_read", "cache_read_input_token_cost"),
        ("token.output", "output_cost_per_token")
    ]
    private let hasSchedule: Bool
    private var rows: [Row] = []
    private var frames: [NSRect] = []
    private var mounted: [Int: NSView] = [:]

    init(_ provider: PriceProviderGroup) {
        hasSchedule = provider.groups.contains { $0.entries.first?.schedule == Self.tier }
        super.init(frame: .zero)
        setAccessibilityLabel(provider.title)
        if ProviderBrand.all[provider.id]?.subscription == true { rows.append(.note(L("price.subscription_rates"))) }
        rows.append(.headings)
        rows.append(contentsOf: provider.groups.map(Row.group))
        if provider.id == "deepseek", hasSchedule {
            rows.append(.note(L("price.deepseek_schedule")))
            rows.append(.link)
        }
    }

    func height(for width: CGFloat) -> CGFloat {
        if let last = frames.last, last.width == width { return last.maxY }
        let nameWidth = max(1, width - (hasSchedule ? 4 : 3) * 88 - 20 - 2 * WorkspaceLayout.fieldInset)
        func measure(_ string: String, width: CGFloat, size: CGFloat) -> CGFloat {
            let rect = (string as NSString).boundingRect(with: .init(width: width, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                         attributes: [.font: WorkspaceStyle.rounded(size)])
            return max(16, ceil(rect.height))
        }
        var y: CGFloat = 0
        frames = rows.map { row in
            let height: CGFloat
            switch row {
            case .note(let text): height = measure(text, width: width, size: 11) + 12
            case .headings: height = 32
            case .link: height = 24
            case .group(let group):
                let names = group.entries.reduce(CGFloat(-6)) { $0 + measure(priceTitle($1), width: nameWidth, size: 12) + 6 }
                height = max(names, group.entries.first?.schedule == Self.tier ? 38 : 16) + 24
            }
            defer { y += height }
            return NSRect(x: 0, y: y, width: width, height: height)
        }
        return y
    }

    func updateVisibleRows() {
        let region = visibleRect.insetBy(dx: 0, dy: -100)
        for (index, row) in mounted where !region.intersects(frames[index]) {
            row.removeFromSuperview()
            mounted[index] = nil
        }
        guard !region.isEmpty else { return }
        for (index, frame) in frames.enumerated() where region.intersects(frame) {
            if mounted[index] == nil {
                let row = makeRow(rows[index])
                addSubview(row)
                mounted[index] = row
            }
            mounted[index]?.frame = frame
        }
    }

    private func makeRow(_ row: Row) -> NSView {
        switch row {
        case .note(let text):
            let view = NSView()
            Pref.pin(Pref.note(text, size: 11), in: view, y: 6)
            return view
        case .link:
            let link = PrefButton(L("price.official_page")) { _ in
                if let url = URL(string: "https://api-docs.deepseek.com/quick_start/pricing/") { NSWorkspace.shared.open(url) }
            }
            link.isBordered = false
            link.alignment = .left
            link.font = WorkspaceType.annotation
            link.contentTintColor = .linkColor
            return link
        case .headings:
            var headings: [NSView] = [Pref.text(L("field.model"), size: 11, color: .secondaryLabelColor)]
            if hasSchedule { headings.append(fixed(L("price.period"), secondary: true)) }
            headings += Self.fields.map { fixed(L($0.0), secondary: true) }
            return line(headings, inset: 8)
        case .group(let group):
            let scheduled = group.entries.first?.schedule == Self.tier
            let names = group.entries.map { Pref.brand($0.model, .model, title: priceTitle($0), selectable: true) }
            var values: [NSView] = [Pref.column(names, gap: 6)]
            if hasSchedule {
                values.append(Pref.column((scheduled ? [L("price.peak"), L("price.off_peak")] : ["—"]).map {
                    fixed($0, secondary: true)
                }, gap: 6))
            }
            for (label, key) in Self.fields {
                func price(_ factor: Double) -> String {
                    guard let value = group.price(key) else { return L("value.unavailable") }
                    return (value * 1_000_000 * factor).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(2...4)))
                }
                let prices = scheduled ? [price(1), price(0.5)] : [price(1)]
                let rates = prices.enumerated().map { index, string in
                    let value = fixed(string)
                    let period = scheduled ? L(index == 0 ? "price.peak" : "price.off_peak") + " " : ""
                    value.setAccessibilityLabel(L(label) + " " + period + string)
                    return value
                }
                values.append(Pref.column(rates, gap: 6))
            }
            return line(values, inset: 12)
        }
    }

    private func line(_ values: [NSView], inset: CGFloat) -> NSView {
        let container = NSView()
        let row = Pref.row(values, gap: 16, top: true)
        let separator = Pref.divider()
        for child in [row, separator] as [NSView] {
            container.addSubview(child)
            child.translatesAutoresizingMaskIntoConstraints = false
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor).isActive = true
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor).isActive = true
        }
        row.topAnchor.constraint(equalTo: container.topAnchor, constant: inset).isActive = true
        separator.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
        return container
    }

    private func fixed(_ text: String, secondary: Bool = false) -> NSTextField {
        let field = Pref.text(text, size: secondary ? 11 : 12, color: secondary ? .secondaryLabelColor : .labelColor, selectable: !secondary)
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 72).isActive = true
        if !secondary { field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }
        return field
    }
}

private final class PrefModelPicker: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private struct Option: Sendable {
        let id: PriceModelIdentity
        let provider: String
        let title: String
    }

    private let search = SearchBox(L("filter.search_models"))
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let prefs: PrefSession
    private let empty = Pref.note(L("filter.no_models"), size: 11)
    private var options: [Option] = []
    private var matches: [Option] = []
    private var preparation: Task<Void, Never>?
    private var filtering: Task<Void, Never>?
    private var submitAfterFilter = false
    var dismiss: () -> Void = {}

    init(prefs: PrefSession, catalog: PriceCatalogPresentation) {
        self.prefs = prefs
        super.init(frame: .init(x: 0, y: 0, width: 320, height: 408))
        widthAnchor.constraint(equalToConstant: 320).isActive = true
        heightAnchor.constraint(equalToConstant: 408).isActive = true
        let used = prefs.usedOnly
        let scopes = [false, true].map { only in
            ChoiceRow(L(only ? "price.scope_used" : "price.scope_all"), selected: used == only) { [weak self] in
                self?.dismiss()
                prefs.usedOnly = only
                prefs.selectedModel = nil
            }
        }
        search.didChange = { [weak self] in self?.filter($0) }
        search.submit = { [weak self] in
            guard let self else { return }
            if filtering != nil || preparation != nil { submitAfterFilter = true }
            else if let first = matches.first { select(first.id) }
        }
        let column = NSTableColumn(identifier: .init("models"))
        column.resizingMask = .autoresizingMask
        column.width = 304
        table.addTableColumn(column)
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.rowHeight = 44
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        scroll.automaticallyAdjustsContentInsets = false
        let top = Pref.column([search, Pref.divider(), Pref.column(scopes, gap: 2), Pref.divider(), scroll], gap: 6)
        Pref.pin(top, in: self, x: 8, y: 8)
        empty.isHidden = true
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor).isActive = true
        empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 12).isActive = true
        preparation = Task { [weak self] in
            let list = await Self.prepare(catalog, onlyUsed: used)
            guard !Task.isCancelled, let self else { return }
            options = list
            preparation = nil
            filter(search.stringValue)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preparation?.cancel(); filtering?.cancel() }
    }

    func focus() { window?.makeFirstResponder(search) }

    @concurrent private static func prepare(_ catalog: PriceCatalogPresentation, onlyUsed: Bool) async -> [Option] {
        var seen: Set<PriceModelIdentity> = []
        var result: [Option] = []
        for provider in catalog.providers {
            guard !Task.isCancelled else { return [] }
            let title = provider.title
            let available = provider.groups.flatMap(\.entries).compactMap { entry -> Option? in
                let id = PriceModelIdentity(provider: entry.provider, model: entry.model)
                guard (!onlyUsed || catalog.usedModels.contains(id)), seen.insert(id).inserted else { return nil }
                return Option(id: id, provider: title, title: priceTitle(entry))
            }
            result.append(contentsOf: available.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
        }
        return result
    }

    private func filter(_ query: String) {
        filtering?.cancel()
        guard preparation == nil else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { display(options); return }
        filtering = Task { [weak self, options] in
            let result = await Self.matching(options, query: text)
            guard !Task.isCancelled else { return }
            self?.display(result)
        }
    }

    @concurrent private static func matching(_ options: [Option], query: String) async -> [Option] {
        var result: [Option] = []
        for option in options {
            guard !Task.isCancelled else { break }
            if option.provider.localizedCaseInsensitiveContains(query) || option.id.model.localizedCaseInsensitiveContains(query) {
                result.append(option)
            }
        }
        return result
    }

    private func display(_ results: [Option]) {
        filtering = nil
        matches = results
        empty.isHidden = !matches.isEmpty
        table.reloadData()
        if !matches.isEmpty { table.scrollRowToVisible(0) }
        if submitAfterFilter {
            submitAfterFilter = false
            if let first = matches.first { select(first.id) }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let option = matches[row]
        let item = ChoiceRow(option.title, selected: option.id == prefs.selectedModel,
                             icon: Brand.image(option.id.model, kind: .model), subtitle: option.provider) { [weak self] in
            self?.select(option.id)
        }
        item.setAccessibilityLabel(option.title + " · " + option.provider)
        return item
    }

    @objc private func clicked() {
        guard matches.indices.contains(table.clickedRow) else { return }
        select(matches[table.clickedRow].id)
    }

    private func select(_ id: PriceModelIdentity) {
        dismiss()
        prefs.expandedProviders.insert(id.provider)
        if prefs.selectedModel == id { prefs.selectedModel = nil }
        prefs.selectedModel = id
    }
}
