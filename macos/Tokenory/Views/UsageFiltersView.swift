// [INPUT]: Scope, available dimensions, agent capabilities and conversation lookup results.
// [OUTPUT]: Content-sized retry actions, a fixed filter trigger, in-place catalog loading and retry, searchable popovers and conversation selection.
// [POS]: No report work runs during typing except a cancellable debounced conversation lookup.
import AppKit

enum UsageFiltersView {
    static func rankedFilterKeys(_ groups: [UsageGroup]) -> [String] {
        var tokensByKey: [String: Int64] = [:]
        for group in groups {
            tokensByKey[group.key, default: 0] += group.summary.tokens
        }
        return tokensByKey.sorted { left, right in
            if left.value != right.value { return left.value > right.value }
            return left.key < right.key
        }.map(\.key)
    }
}

final class DashboardFilterButton: ActionButton {
    private let store: UsageStore
    private let scopeChange: (OverviewDeviceScope) -> Void
    private var scope: OverviewDeviceScope?
    private var speed = false
    private let spinner = UI.spinner()
    override var intrinsicContentSize: NSSize {
        .init(
            width: ceil((L("filter.title") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)
                + 60, height: 28)
    }
    init(store: UsageStore, scopeChange: @escaping (OverviewDeviceScope) -> Void) {
        self.store = store
        self.scopeChange = scopeChange
        super.init("", action: {})
        identifier = .init("dashboard-filters")
        setAccessibilityIdentifier("dashboard-filters")
        setAccessibilityLabel(L("filter.title"))
        invoke = { [weak self] in self?.showChoices() }
        imagePosition = .imageLeading
        addSubview(spinner)
        refresh(speed: false, scope: nil)
    }
    override func layout() {
        super.layout()
        spinner.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }
    func refresh(speed: Bool, scope: OverviewDeviceScope?) {
        self.speed = speed
        self.scope = scope
        let count =
            speed
            ? [store.turnClient, store.turnModel].compactMap { $0 }.count
            : [store.filter.client, store.filter.provider, store.filter.model].compactMap { $0 }.count
                + ((scope ?? .all) == .all ? 0 : 1)
        let busy = speed && store.turnsLoading && store.turnAnalytics != nil
        image = busy ? NSImage(size: NSSize(width: 16, height: 16)) : UI.line(.filter)
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        title = L("filter.title") + " " + (count > 0 ? String(count) : "\u{2007}")
        setAccessibilityValue(String(count))
    }
    private func showChoices() {
        let root = UI.column([], gap: 12, inset: 16).sized(328)
        populate(root)
        present(root)
    }
    private func populate(_ root: NSStackView, retry: Bool = false) {
        root.clearRows()
        let store = store
        func add(_ label: String, _ dropdown: NSView, extra: NSView? = nil) {
            dropdown.setAccessibilityLabel(L(label))
            let caption = UI.label(L(label))
            caption.font = WorkspaceType.row
            var controls: [NSView] = [caption]
            if let extra { controls.append(extra) }
            root.addWide(UI.row(controls + [UI.gap(), dropdown], gap: WorkspaceLayout.related))
        }
        // Keep the device selector usable if the local worker is unavailable.
        defer {
            if let scope {
                add(
                    "filter.device_source",
                    WorkspaceDropdown(
                        value: scope, options: store.cloud.deviceScopes, width: 180,
                        title: store.cloud.scopeTitle
                    ) { [weak self, weak root] selected in
                        self?.scopeChange(selected)
                        self?.scope = selected
                        if let root { self?.populate(root) }
                    })
            }
            if popup?.contentViewController?.view === root { popup?.contentSize = root.fittingSize }
        }
        if !speed, store.catalog == nil, scope == nil || scope == .all || scope == .local {
            if retry {
                root.addWide(UI.row([UI.label(L("error.refresh_failed")), UI.gap(),
                    ActionButton.command(L("action.retry")) { [weak self, weak root] in
                        if let root { self?.populate(root) }
                    }]))
            } else {
                let progress = UI.spinner()
                root.addWide(UI.row([progress, UI.label(L("usage.loading")), UI.gap()]))
                progress.startAnimation(nil)
                Task { [weak self, weak root, weak progress] in
                    await store.ensureCatalog()
                    guard let self, let root, progress?.isDescendant(of: root) == true,
                          self.popup?.contentViewController?.view === root, store.dashboardIsVisible else { return }
                    self.populate(root, retry: store.catalog == nil)
                }
            }
            return
        }
        let catalogs = store.cloud.filterCatalogs(for: scope ?? .local, local: store.catalog)
        func choices(
            _ values: [String], _ key: WritableKeyPath<UsageFilter, String?>,
            _ selected: String?, _ kind: BrandKind, _ all: String
        ) -> WorkspaceDropdown<String> {
            let dropdown = WorkspaceDropdown(
                value: selected ?? "", options: [""] + values, width: 180,
                title: {
                    $0.isEmpty ? L(all) : kind == .tool ? clientName($0) : $0
                }
            ) { [weak self, weak root] value in
                guard let self else { return }
                let option = value.isEmpty ? nil : value
                if self.speed {
                    if kind == .tool {
                        store.turnClient = option
                        store.turnModel = nil
                    } else {
                        store.turnModel = option
                    }
                } else {
                    var f = store.filter
                    f[keyPath: key] = option
                    f.offset = 0
                    store.filter = f
                }
                if let root, self.speed && kind == .tool { self.populate(root) }
            }
            dropdown.icon = { $0.isEmpty ? nil : Brand.image($0, kind: kind) }
            if kind == .model { dropdown.searchPrompt = L("filter.search_models") }
            return dropdown
        }
        let tools =
            speed
            ? store.turnAnalytics?.capabilities.filter(\.supported).map(\.client) ?? ["codex"]
            : UsageFiltersView.rankedFilterKeys(catalogs.flatMap(\.clients))
        let help = UI.icon("info.circle", L("turns.support"), {})
        let capabilities = store.turnAnalytics?.capabilities ?? []
        help.invoke = { [weak help] in help?.present(AgentCoveragePopover(capabilities: capabilities)) }
        add(
            "field.tool", choices(tools, \.client, speed ? store.turnClient : store.filter.client, .tool, "filter.tools"),
            extra: speed && !capabilities.isEmpty ? help : nil)
        if !speed {
            add(
                "field.provider",
                choices(
                    UsageFiltersView.rankedFilterKeys(catalogs.flatMap(\.providers)),
                    \.provider, store.filter.provider, .provider, "filter.providers"))
        }
        let models =
            speed
            ? (store.turnAnalytics?.models ?? []) + [store.turnModel].compactMap { $0 }
            : catalogs.flatMap(\.models).map(\.key)
        add(
            "field.model",
            choices(
                Set(models).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                \.model, speed ? store.turnModel : store.filter.model, .model, "filter.models"))
    }
}

final class ConversationPicker: ActionButton {
    private let store: UsageStore
    private var request: Task<Void, Never>?
    private var lastListHeight: CGFloat = 320
    init(store: UsageStore) {
        self.store = store
        super.init("", action: {})
        image = UI.line(.conversation)
        imagePosition = .imageLeading
        setAccessibilityIdentifier("dashboard-conversation")
        setAccessibilityLabel(L("record.conversation"))
        lineBreakMode = .byTruncatingTail
        invoke = { [weak self] in self?.open() }
        refresh()
    }
    func refresh() {
        title = store.recordConversation.map(conversationName) ?? L("record.conversation")
        setAccessibilityValue(title)
    }
    private func open() {
        let root = UI.column([], gap: 0).sized(376)
        let search = SearchBox(L("record.conversation_search"))
        let rows = UI.column([], gap: 2, inset: 6)
        let progress = UI.spinner()
        root.addWide(UI.column([UI.row([search, progress])], inset: 12))
        root.addWide(UI.rule())
        let allRow = ChoiceRow(L("record.conversations_all"), selected: store.recordConversation == nil) { [weak self] in
            self?.select(nil)
        }
        let allWrap = UI.column([], inset: 6)
        allWrap.addWide(allRow)
        root.addWide(allWrap)
        root.addWide(UI.rule())
        let list = UI.scroll(rows)
        let height = list.heightAnchor.constraint(equalToConstant: lastListHeight)
        height.isActive = true
        root.addWide(list)
        let popover = present(root, edge: .maxY)
        search.didChange = { [weak self, weak popover, weak rows, weak root, weak progress] term in
            guard let self else { return }
            self.request?.cancel()
            progress?.startAnimation(nil)
            rows?.alphaValue = 0.65
            var filter = self.store.filter
            filter.offset = 0
            let lookup = ConversationLookup(filter: filter, search: term.trimmingCharacters(in: .whitespacesAndNewlines))
            let store = self.store
            self.request = Task { [weak self, weak rows, weak root, weak progress, weak popover] in
                do {
                    if !lookup.search.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
                    let results = try await store.findConversations(lookup)
                    guard let self, let rows, !Task.isCancelled, popover?.isShown == true else { return }
                    rows.clearRows()
                    if results.isEmpty {
                        let empty = UI.label(L("record.conversations_empty"), 12, .regular, .secondaryLabelColor)
                        rows.addWide(UI.column([empty], inset: 10))
                    }
                    for item in results {
                        rows.addWide(
                            ChoiceRow(
                                self.conversationName(item), selected: store.recordConversation?.id == item.id,
                                icon: Brand.image(item.id.client, kind: .tool), subtitle: self.conversationContext(item)
                            ) { [weak self] in
                                self?.select(item)
                            })
                    }
                    if lookup.search.isEmpty {
                        let targetHeight = min(320, max(54, CGFloat(results.count) * 46 + 12))
                        self.lastListHeight = targetHeight
                        if abs(height.constant - targetHeight) > 0.5 {
                            height.constant = targetHeight
                            if let root { popover?.contentSize = root.fittingSize }
                        }
                    }
                } catch {
                    guard !Task.isCancelled, let rows else { return }
                    rows.clearRows()
                    rows.addWide(
                        UI.row([
                            UI.label(L("record.conversations_failed")),
                            ActionButton.command(L("action.retry")) { [weak self] in
                                self?.popup?.close()
                                self?.open()
                            },
                        ]))
                }
                progress?.stopAnimation(nil)
                rows?.alphaValue = 1
            }
        }
        search.submit = { [weak rows] in
            if rows?.alphaValue == 1 { (rows?.arrangedSubviews.first as? NSButton)?.performClick(nil) }
        }
        search.didChange("")
    }
    private func select(_ conversation: UsageConversation?) {
        request?.cancel()
        popup?.close()
        store.selectConversation(conversation)
        refresh()
    }
    private func conversationName(_ conversation: UsageConversation) -> String {
        conversation.title ?? "\(clientName(conversation.id.client)) · \(lastActivity(conversation))"
    }

    private func conversationContext(_ conversation: UsageConversation) -> String {
        let context: [String?]
        if conversation.title != nil {
            context = [clientName(conversation.id.client), conversation.model, lastActivity(conversation)]
        } else {
            let id = conversation.id.sessionId
            let shortID = id.count > 8 ? "…\(id.suffix(8))" : id
            context = [conversation.model, shortID]
        }
        return context.compactMap { $0 }.joined(separator: " · ")
    }

    private func lastActivity(_ conversation: UsageConversation) -> String {
        if let timestamp = conversation.lastTimestampMs {
            return TurnFormat.timestamp(Date(timeIntervalSince1970: Double(timestamp) / 1000))
        }
        return Localization.day(conversation.lastDate)
    }

}
