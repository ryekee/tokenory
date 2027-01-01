// [INPUT]: Local provider catalog, tracked IDs, masked credentials and supported sign-in destinations.
// [OUTPUT]: One or two lines per provider, visible access restrictions, content-sized actions and confirmed tracking and sign-in changes.
// [POS]: Grip gestures and accessible moves reorder checked rows in the draft. Only Done applies the ordered list.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

struct SubscriptionSelection {
    private(set) var ordered: [SubscriptionProvider]
    let configured: Set<String>
    private(set) var chosen: Set<String>
    var selectedIDs: [String] { ordered.map(\.provider).filter(chosen.contains) }

    init(catalog: [SubscriptionProvider], selected: [String]) {
        let positions = Dictionary(selected.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        chosen = Set(positions.keys).intersection(catalog.map(\.provider))
        configured = Set(catalog.filter(\.enabled).map(\.provider))
        // Keep the order fixed while toggling so a click never moves the next row under the pointer.
        func rank(_ item: SubscriptionProvider) -> Int {
            positions[item.provider] ?? (item.enabled ? selected.count : selected.count + 1)
        }
        ordered = catalog.sorted {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    mutating func toggle(_ id: String) {
        guard ordered.contains(where: { $0.provider == id }) else { return }
        if !chosen.insert(id).inserted { chosen.remove(id) }
    }

    mutating func selectConfigured() { chosen.formUnion(configured) }
    mutating func clear() { chosen.removeAll() }

    /// Move among checked, visible slots. Hidden and unchecked rows keep their positions.
    mutating func move(_ id: String, to target: String, among visible: [SubscriptionProvider]) -> Bool {
        let movable = chosen.intersection(visible.map(\.provider))
        let slots = ordered.indices.filter { movable.contains(ordered[$0].provider) }
        var items = slots.map { ordered[$0] }
        guard let from = items.firstIndex(where: { $0.provider == id }),
              let to = items.firstIndex(where: { $0.provider == target }), from != to else { return false }
        let item = items.remove(at: from)
        items.insert(item, at: to)
        for (slot, item) in zip(slots, items) { ordered[slot] = item }
        return true
    }

    /// Moving down removes the source before insertion. Snap the insertion
    /// line to the last crossed service when unchecked rows separate two slots.
    static func drop(from source: Int, above row: Int, movableRows: [Int]) -> (target: Int, gap: Int)? {
        guard movableRows.contains(source) else { return nil }
        let down = row > source
        let target = down ? movableRows.last { $0 < row } : movableRows.first { $0 >= row }
        guard let target, target != source else { return nil }
        return (target, down ? target + 1 : target)
    }

    func matching(_ query: String) -> [SubscriptionProvider] {
        let key = Self.fold(query)
        guard !key.isEmpty else { return ordered }
        return ordered.filter { item in
            Self.fold(item.displayName).contains(key) || Self.fold(item.provider).contains(key)
                || Self.aliases[item.provider]?.contains(key) == true
        }
    }

    fileprivate static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    // Search terms only. Keep the upstream brand names in the list in both languages.
    private static let aliases = [
        "codex": "openai chatgpt", "claude": "anthropic", "claudeplatform": "anthropic",
        "alibaba": "阿里巴巴 阿里云 百炼", "alibabatokenplan": "阿里巴巴 阿里云 百炼",
        "qwencloud": "通义千问 阿里云", "gemini": "谷歌 google", "googleaiultra": "谷歌",
        "googledeveloper": "谷歌", "copilot": "github 微软", "zai": "智谱 清言 zhipu",
        "minimax": "稀宇科技 海螺", "kimi": "月之暗面", "moonshot": "月之暗面",
        "mimo": "小米", "doubao": "豆包 火山引擎 字节跳动", "deepseek": "深度求索",
        "stepfun": "阶跃星辰", "longcat": "美团", "workbuddy": "腾讯", "traecn": "字节跳动 中国",
        "siliconflow": "硅基流动", "bedrock": "亚马逊", "azureopenai": "微软",
    ]
}

extension SubscriptionProvider {
    var credentialKinds: [SubscriptionClient.Credential] {
        var kinds: [SubscriptionClient.Credential] = []
        if supportsAPIKey { kinds.append(.apiKey) }
        if supportsCookie { kinds.append(.cookie) }
        return kinds
    }
}

/// This state belongs to the settings session, never to the persisted tracking list.
@MainActor
final class SubscriptionSelectionDraft {
    var chosen: Set<String> = []
    var query = ""
    var selectedOnly = false

    func reset() {
        chosen.removeAll()
        query = ""
        selectedOnly = false
    }
}

@MainActor
enum SubscriptionSetup {
    static func firstUse(store: SubscriptionStore, draft: SubscriptionSelectionDraft) -> NSView {
        let picker = SubscriptionPicker(store: store, draft: draft)
        picker.content.pin(to: picker)
        return picker
    }

    static func choose(in window: NSWindow, store: SubscriptionStore) {
        guard window.attachedSheet == nil, !store.catalog.isEmpty else { return }
        let sheet = SubscriptionPicker(store: store)
        sheet.present(in: window, width: 548, focus: sheet.search)
    }

    static func credentials(in window: NSWindow, provider: SubscriptionProvider, store: SubscriptionStore) {
        guard window.attachedSheet == nil, !provider.credentialKinds.isEmpty else { return }
        let sheet = SubscriptionCredentials(provider: provider, store: store)
        sheet.present(in: window, width: 460, focus: sheet.field)
    }

    static func browser(in window: NSWindow, provider: SubscriptionProvider, store: SubscriptionStore) {
        guard window.attachedSheet == nil, provider.supportsBrowserLogin else { return }
        let sheet = BrowserLoginSheet(provider: provider, store: store)
        sheet.present(in: window, width: 472, focus: sheet.cancel)
    }
}

private class SetupSheet: NSView {
    let content = UI.column([], inset: 20)
    let cancel = Pref.action(L("action.cancel"))

    override init(frame: NSRect) {
        super.init(frame: frame)
        cancel.keyEquivalent = "\u{1b}"
        cancel.invoke = { [weak self] in self?.dismiss() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func present(in parent: NSWindow, width: CGFloat, focus: NSView) {
        let constraint = content.widthAnchor.constraint(equalToConstant: width)
        constraint.isActive = true
        frame.size = content.fittingSize
        constraint.isActive = false
        content.pin(to: self)
        let sheet = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.contentView = self
        sheet.initialFirstResponder = focus
        parent.beginSheet(sheet)
    }

    func dismiss() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}

/// The selected site is always visible before a credential or browser session is used.
@MainActor
private final class SubscriptionSites: NSObject {
    let view = UI.column([], gap: WorkspaceLayout.captionGap)
    private var choices = [SubscriptionRegion]()
    private var buttons = [NSButton]()
    private(set) var selected: SubscriptionRegion?

    func show(_ options: [SubscriptionRegion]) {
        choices = options
        selected = options.first
        for row in view.arrangedSubviews { row.removeFromSuperview() }
        buttons.removeAll()
        view.isHidden = options.isEmpty
        guard !options.isEmpty else { return }
        view.addWide(UI.label(L("subscription.site"), font: WorkspaceType.compactLabel, color: WorkspaceStyle.subtext))
        for (index, site) in options.enumerated() {
            if options.count == 1 { view.addWide(UI.label(site.title)) }
            else {
                let button = NSButton(radioButtonWithTitle: site.title, target: self, action: #selector(selectSite))
                button.state = index == 0 ? .on : .off
                button.tag = index
                button.setAccessibilityIdentifier("subscription-site-" + String(index))
                buttons.append(button)
                view.addWide(button)
            }
            let recipients = site.relatedHosts + (site.fallbackHost.map { [$0] } ?? [])
            if !recipients.isEmpty {
                view.addWide(UI.label(LF("subscription.otherHosts", recipients.joined(separator: ", ")),
                                      font: WorkspaceType.caption, color: WorkspaceStyle.subtext, wrap: true))
            }
        }
    }

    @objc private func selectSite(_ button: NSButton) {
        guard choices.indices.contains(button.tag) else { return }
        for other in buttons { other.state = other === button ? .on : .off }
        selected = choices[button.tag]
    }

    func setEnabled(_ value: Bool) { buttons.forEach { $0.isEnabled = value } }
}

private final class BrowserLoginSheet: SetupSheet {
    private let provider: SubscriptionProvider
    private let store: SubscriptionStore
    private let sites = SubscriptionSites()
    private let connect = Pref.action(L("subscription.browserContinue"), prominent: true)
    private let choose = Pref.action(L("subscription.chooseProfile"))
    private let restore = Pref.action(L("subscription.setup.restore"))
    private let status = UI.label("", font: WorkspaceType.caption, color: WorkspaceStyle.subtext, wrap: true)
    private var browser: SubscriptionBrowserProfile.Browser = .chrome
    private var profile: SubscriptionBrowserProfile?

    init(provider: SubscriptionProvider, store: SubscriptionStore) {
        self.provider = provider
        self.store = store
        super.init(frame: .zero)
        let kimi = provider.provider == "kimi"
        let question = kimi ? L("subscription.kimiConfirm") : LF("subscription.browserConfirm", provider.displayName)
        content.addWide(UI.label(question, font: WorkspaceType.sheetTitle, wrap: true))
        content.addWide(UI.label(L(kimi ? "subscription.kimiHelp" : "subscription.browserHelp"),
                                 13, .regular, WorkspaceStyle.subtext, wrap: true))
        sites.show(SubscriptionRegion.options(for: provider.provider, login: .browser))
        content.addWide(sites.view)
        if provider.provider == "langdock" {
            let control = WorkspaceSegments(["Chrome", "Edge", "Safari"], selected: 0, label: L("subscription.browser")) {
                [weak self] index in
                self?.select(SubscriptionBrowserProfile.Browser.allCases[index])
            }
            content.addWide(UI.row([control, UI.gap(), choose]))
            choose.invoke = { [weak self] in self?.chooseProfile() }
            choose.setAccessibilityIdentifier("subscription-choose-profile")
            select(.chrome)
        }
        status.isHidden = provider.provider != "langdock"
        content.addWide(status)
        connect.setAccessibilityIdentifier("subscription-connect-browser")
        connect.invoke = { [weak self] in self?.submit() }
        restore.isHidden = !provider.browserLoginSelected
        restore.invoke = { [weak self] in self?.restoreLogin() }
        content.addWide(UI.row([restore, UI.gap(), cancel, connect]))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func select(_ browser: SubscriptionBrowserProfile.Browser) {
        self.browser = browser
        profile = nil
        status.stringValue = L(browser == .safari ? "subscription.safariProfile" : "subscription.chromeProfile")
        status.toolTip = nil
        connect.isEnabled = false
    }

    private func chooseProfile() {
        guard let window, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = browser == .safari
        picker.canChooseDirectories = browser != .safari
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = false
        picker.message = L(browser == .safari ? "subscription.safariProfile" : "subscription.chromeProfile")
        picker.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = picker.url,
                  let choice = SubscriptionBrowserProfile(browser: self.browser, url: url) else { return }
            self.profile = choice
            self.status.stringValue = url.lastPathComponent
            self.status.toolTip = url.path
            self.connect.isEnabled = true
        }
    }

    private func submit() {
        guard connect.isEnabled, provider.provider != "langdock" || profile != nil else { return }
        store.importBrowserLoginAfterConfirmation(provider.provider, profile: profile, region: sites.selected)
        dismiss()
    }

    private func restoreLogin() {
        Pref.confirm(window, title: LF("subscription.setup.forgetTitle", provider.displayName),
                     detail: L("subscription.restoreBrowser"), actions: [L("subscription.setup.restore")]) { [weak self] _ in
            guard let self else { return }
            self.connect.isEnabled = false
            self.restore.isEnabled = false
            self.cancel.isEnabled = false
            Task {
                do {
                    try await self.store.client.forgetCredential(self.provider.provider, browser: true)
                    self.store.signInChanged(self.provider.provider)
                    self.dismiss()
                } catch {
                    self.status.isHidden = false
                    self.status.textColor = WorkspaceStyle.warning
                    self.status.stringValue = L("subscription.setup.removeFailed")
                    self.connect.isEnabled = self.provider.provider != "langdock" || self.profile != nil
                    self.restore.isEnabled = true
                    self.cancel.isEnabled = true
                }
            }
        }
    }
}

private final class ProviderTable: NSTableView {
    var toggle: (Int) -> Void = { _ in }
    var reorder: (Int, Int) -> Void = { _, _ in }
    var movableRows: [Int] = [] { willSet { endDrag() } }
    private var drag: (row: Int, choice: ProviderChoice)?
    private let insertion = NSView()

    // Keep the source alive for the full gesture, even if it scrolls out of view.
    func beginDrag(_ choice: ProviderChoice) {
        endDrag()
        let source = row(for: choice)
        guard movableRows.contains(source) else { return }
        window?.makeFirstResponder(self)
        drag = (source, choice)
    }

    private func drop(_ event: NSEvent, from source: Int) -> (target: Int, gap: Int)? {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.insetBy(dx: 0, dy: -10).contains(point) else { return nil }
        let index = row(at: point)
        let gap: Int
        if index < 0 { gap = point.y < 0 ? 0 : numberOfRows }
        else { gap = index > source ? index + 1 : index }
        return SubscriptionSelection.drop(from: source, above: gap, movableRows: movableRows)
    }

    func updateDrag(_ event: NSEvent) {
        guard let (source, choice) = drag else { return }
        if choice.alphaValue == 1 { choice.alphaValue = 0.45 }
        NSCursor.closedHand.set()
        autoscroll(with: event)
        guard let drop = drop(event, from: source) else {
            insertion.removeFromSuperview()
            return
        }
        let frame = rect(ofRow: drop.target)
        let edge = drop.gap == drop.target ? frame.minY : frame.maxY
        if insertion.superview == nil {
            insertion.wantsLayer = true
            insertion.layer?.backgroundColor = WorkspaceStyle.selection.cgColor
            insertion.layer?.cornerRadius = 1
            insertion.layer?.zPosition = 1
            addSubview(insertion)
        }
        insertion.frame = NSRect(x: frame.minX + 12, y: max(0, min(bounds.maxY - 2, edge - 1)),
                                 width: max(0, frame.width - 24), height: 2)
    }

    func finishDrag(_ event: NSEvent) {
        guard let source = drag?.row else { return }
        let destination = drop(event, from: source)
        endDrag()
        if let destination { reorder(source, destination.target) }
    }

    private func endDrag() {
        guard let choice = drag?.choice else { return }
        choice.alphaValue = 1
        drag = nil
        insertion.removeFromSuperview()
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: choice)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        endDrag()
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        if drag != nil {
            if event.keyCode == 53 { endDrag() }
        } else if event.charactersIgnoringModifiers == " ", selectedRow >= 0 {
            if !event.isARepeat { toggle(selectedRow) }
        } else {
            super.keyDown(with: event)
        }
    }
}

/// A single search result is a complete click target. Inline mode shows two results per
/// table row, while a sheet keeps a single column. AppKit only asks for visible rows.
private final class ProviderChoice: ActionButton {
    private let logo: BrandIcon
    private let name: NSTextField
    private let nameWidth: CGFloat
    private let detail: NSTextField?
    private let configuration: DesktopLineSymbol?
    private let check: NSButton
    private let selected: Bool
    private var move: ((Int) -> Bool)?
    private weak var orderTable: ProviderTable?
    private var grip: NSRect {
        guard move != nil else { return .zero }
        return NSRect(x: check.frame.minX - 34, y: bounds.midY - 16, width: 30, height: 32)
    }

    init(_ item: SubscriptionProvider, selected: Bool, action: @escaping () -> Void) {
        self.selected = selected
        let kind: BrandKind = Brand.toolSlugs[item.provider] == nil ? .provider : .tool
        logo = BrandIcon(name: item.provider, kind: kind, size: 20)
        let caption: String?
        switch SubscriptionAccess(item.provider) {
        case .manualCostExplorer: caption = L("subscription.setup.paid")
        case .localOnly: caption = L("subscription.setup.local")
        case .arkCLI: caption = L("subscription.setup.ark")
        case .automatic: caption = nil
        }
        name = UI.label(item.displayName, font: WorkspaceType.row, color: WorkspaceStyle.text, wrap: caption == nil)
        nameWidth = WorkspaceType.width(item.displayName, font: WorkspaceType.row) + 2 * WorkspaceLayout.fieldInset
        // The second line is for access restrictions first, then a long name in a narrow column.
        if caption == nil {
            name.maximumNumberOfLines = 2
            name.cell?.truncatesLastVisibleLine = true
        }
        // A configuration is a local hint. Only a fresh account reading earns the green status dot.
        configuration = item.enabled ? DesktopLineSymbol(.settings, size: 13) : nil
        detail = caption.map { UI.label($0, font: WorkspaceType.annotation, color: WorkspaceStyle.subtext) }
        check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        super.init("", action: action)
        if logo.image?.isTemplate == true { logo.contentTintColor = WorkspaceStyle.text }
        isBordered = false
        hoverCornerRadius = 9
        check.state = selected ? .on : .off
        check.setAccessibilityElement(false)
        check.sizeToFit()
        for view in [logo, name, check] as [NSView] { addSubview(view) }
        if let detail { addSubview(detail) }
        if let configuration {
            configuration.contentTintColor = WorkspaceStyle.subtext
            addSubview(configuration)
        }
        setAccessibilityIdentifier("subscription-choice-" + item.provider)
        setAccessibilityRole(.checkBox)
        setAccessibilityValue(selected ? 1 : 0)
        setAccessibilityLabel(item.displayName)
        let configured = item.enabled ? L("subscription.setup.configured") : nil
        let alias = SubscriptionSelection.fold(item.displayName).contains(SubscriptionSelection.fold(item.provider)) ? nil : item.provider
        toolTip = [item.displayName, alias, caption, configured].compactMap { $0 }.joined(separator: " · ")
        setAccessibilityHelp(toolTip)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    // Only the six-dot handle starts a move. Everywhere else, including the
    // checkmark, keeps the standard button tracking and click-to-toggle behavior.
    override func mouseDown(with event: NSEvent) {
        if let orderTable, grip.contains(convert(event.locationInWindow, from: nil)) {
            orderTable.beginDrag(self)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) { orderTable?.updateDrag(event) }
    override func mouseUp(with event: NSEvent) { orderTable?.finishDrag(event) }

    func allowMoves(in table: ProviderTable, up: Bool, down: Bool, move: @escaping (Int) -> Bool) {
        guard up || down else { return }
        orderTable = table
        self.move = move
        let menu = NSMenu()
        menu.autoenablesItems = false
        var actions: [NSAccessibilityCustomAction] = []
        for (offset, title, enabled) in [(-1, L("subscription.moveUp"), up), (1, L("subscription.moveDown"), down)] {
            let item = menu.addItem(withTitle: title, action: #selector(moveItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = offset
            item.isEnabled = enabled
            if enabled { actions.append(NSAccessibilityCustomAction(name: title) { move(offset) }) }
        }
        self.menu = menu
        setAccessibilityCustomActions(actions)
        toolTip = [toolTip, L("subscription.reorder")].compactMap { $0 }.joined(separator: " · ")
        setAccessibilityHelp(toolTip)
    }

    @objc private func moveItem(_ item: NSMenuItem) { _ = move?(item.tag) }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !grip.isEmpty { addCursorRect(grip, cursor: .openHand) }
    }

    override func layout() {
        super.layout()
        logo.frame = NSRect(x: 10, y: bounds.midY - 10, width: 20, height: 20)
        check.frame.origin = NSPoint(x: bounds.width - check.frame.width - 10, y: (bounds.midY - check.frame.height / 2).rounded())
        let inset = WorkspaceLayout.fieldInset
        let start: CGFloat = 40
        let end = (grip.isEmpty ? check.frame.minX : grip.minX) - WorkspaceLayout.related
        let width = max(0, end - start + 2 * inset)
        let trailing = configuration.map { $0.frame.width + WorkspaceLayout.captionGap } ?? 0
        let available = max(0, width - trailing)
        let wraps = detail == nil && nameWidth > available
        // Use the field's own line breaking to keep the gear beside the longest visible line.
        let box = NSRect(x: 0, y: 0, width: available, height: bounds.height)
        let measured = wraps && available > 2 * inset ? name.cell?.cellSize(forBounds: box) : nil
        let textWidth = min(available, ceil(measured?.width ?? nameWidth))
        let height = min(bounds.height, ceil(measured?.height ?? 18))
        let up: CGFloat = isFlipped ? -1 : 1
        let center = bounds.midY + (detail == nil ? 0 : up * 7)
        name.frame = NSRect(x: start - inset, y: center - height / 2, width: textWidth, height: height)
        if let configuration {
            configuration.frame.origin = .init(x: name.frame.maxX - inset + WorkspaceLayout.captionGap,
                                                y: (center - configuration.frame.height / 2).rounded())
        }
        detail?.frame = NSRect(x: start - inset, y: bounds.midY - 8 - up * 9, width: width, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected {
            WorkspaceStyle.selection.withAlphaComponent(0.085).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }
        super.draw(dirtyRect)
        if !grip.isEmpty {
            WorkspaceStyle.subtext.withAlphaComponent(0.72).setFill()
            for x in [-2.5, 2.5] {
                for y in [-5.0, 0, 5] {
                    NSBezierPath(ovalIn: .init(x: grip.midX + x - 1.2, y: grip.midY + y - 1.2,
                                               width: 2.4, height: 2.4)).fill()
                }
            }
        }
    }
}

private final class ProviderRow: NSView {
    var columns = 1

    override func draw(_ dirtyRect: NSRect) {
        guard columns > 1 else { return }
        WorkspaceStyle.rowHairline.setFill()
        NSRect(x: bounds.midX, y: 0, width: 1, height: bounds.height).fill()
    }

    override func layout() {
        super.layout()
        let cellWidth = floor((bounds.width - 12) / CGFloat(columns))
        for (index, item) in subviews.enumerated() {
            item.frame = NSRect(x: 6 + CGFloat(index) * cellWidth + 4, y: 2, width: max(0, cellWidth - 8),
                                height: max(0, bounds.height - 4))
        }
    }
}

private final class SubscriptionPicker: SetupSheet, NSTableViewDataSource, NSTableViewDelegate {
    private var selection: SubscriptionSelection
    private var visible: [SubscriptionProvider]
    private var movableRows: [Int] { table.movableRows }
    private let draft: SubscriptionSelectionDraft?
    private var inline: Bool { draft != nil }
    private var columns: Int { inline ? 2 : 1 }
    private let table = ProviderTable()
    private let count = UI.label("", 12, .medium, WorkspaceStyle.subtext)
    private let empty = UI.label("", 13, .regular, WorkspaceStyle.subtext)
    private let configured = Pref.action(L("subscription.setup.selectConfigured"), glyph: .settings)
    private let clear = Pref.action(L("subscription.setup.clear"))
    private let selectedOnly = NSButton(checkboxWithTitle: L("subscription.onlySelected"), target: nil, action: nil)
    private let done: ActionButton
    let search = SearchBox(L("subscription.setup.search"))

    init(store: SubscriptionStore, draft: SubscriptionSelectionDraft? = nil) {
        self.draft = draft
        let inline = draft != nil
        selection = SubscriptionSelection(catalog: store.catalog, selected: store.selected)
        if let draft { for id in draft.chosen { selection.toggle(id) } }
        visible = selection.ordered
        done = Pref.action(L(inline ? "subscription.start" : "action.done"), prominent: true)
        super.init(frame: .zero)
        if inline { content.edgeInsets = NSEdgeInsets() }
        let title = UI.label(L(inline ? "subscription.providers" : "subscription.setup.title"),
                             font: inline ? WorkspaceType.heading : WorkspaceType.sheetTitle)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let intro = UI.column([], gap: WorkspaceLayout.captionGap)
        intro.addWide(UI.row([title, UI.gap(), count]))
        let explanation = UI.label(L(inline ? "subscription.whenStarted" : "subscription.setup.explain"),
                                   font: WorkspaceType.caption, color: WorkspaceStyle.subtext, wrap: true)
        if !inline { intro.addWide(explanation) }
        content.addWide(intro)

        search.stringValue = draft?.query ?? ""
        selectedOnly.state = draft?.selectedOnly == true ? .on : .off
        search.didChange = { [weak self] in self?.filter($0) }
        search.submit = { [weak self] in
            guard let self, !visible.isEmpty else { return }
            window?.makeFirstResponder(table)
            table.selectRowIndexes([0], byExtendingSelection: false)
            if visible.count == 1 { toggle(0) }
        }
        search.setAccessibilityIdentifier("subscription-search")
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        search.controlSize = .large
        selectedOnly.target = self
        selectedOnly.action = #selector(applyFilter)
        selectedOnly.font = WorkspaceType.compactLabel
        selectedOnly.setAccessibilityIdentifier("subscription-only-selected")
        selectedOnly.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addWide(UI.row([search, selectedOnly], gap: WorkspaceLayout.group))
        content.addWide(providerList())

        configured.invoke = { [weak self] in
            self?.selection.selectConfigured()
            self?.updateSelection()
        }
        clear.invoke = { [weak self] in
            self?.selection.clear()
            self?.updateSelection()
        }
        configured.isHidden = selection.configured.isEmpty
        done.invoke = { [weak self] in self?.commit(store) }
        done.setAccessibilityIdentifier(inline ? "subscription-choose" : "subscription-done")
        if inline {
            content.addWide(UI.row([configured, clear, UI.gap(), done]))
            content.addWide(explanation)
        } else {
            done.keyEquivalent = "\r"
            content.addWide(UI.row([configured, clear, UI.gap(), cancel, done]))
        }
        updateSelection()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func commit(_ store: SubscriptionStore) {
        if inline {
            guard !selection.chosen.isEmpty, store.selected.isEmpty else { return }
            draft?.reset()
            store.track(selection.chosen)
            return
        }
        let selected = selection.selectedIDs
        let removed = store.selected.contains { !selection.chosen.contains($0) && store.history[$0] != nil }
        guard removed else {
            store.trackOrdered(selected)
            dismiss()
            return
        }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = L("subscription.setup.stopTitle")
        alert.informativeText = L("subscription.setup.stopHelp")
        alert.addButton(withTitle: L("action.cancel"))
        alert.addButton(withTitle: L("subscription.setup.stop")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn else { return }
            store.trackOrdered(selected)
            self?.dismiss()
        }
    }

    private func providerList() -> NSView {
        let column = NSTableColumn(identifier: .init("provider"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Pref.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.reorder = { [weak self] source, target in
            guard let self, visible.indices.contains(source) else { return }
            _ = move(visible[source].provider, to: target)
        }
        table.toggle = { [weak self] row in
            guard let self else { return }
            self.toggle(row * self.columns)
        }
        table.setAccessibilityLabel(L("subscription.setup.title"))
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        let area = NativeCard()
        area.sized(nil, (inline ? 6 : 7) * table.rowHeight + 12)
        area.radius = WorkspaceStyle.panelRadius
        area.showsShadow = inline
        scroll.pin(to: area, inset: 6)
        empty.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(empty)
        empty.centerXAnchor.constraint(equalTo: area.centerXAnchor).isActive = true
        empty.centerYAnchor.constraint(equalTo: area.centerYAnchor).isActive = true
        return area
    }

    @objc private func applyFilter() { filter(search.stringValue) }

    private func filter(_ query: String, resetScroll: Bool = true) {
        draft?.query = query
        draft?.selectedOnly = selectedOnly.state == .on
        visible = selection.matching(query)
        if selectedOnly.state == .on { visible.removeAll { !selection.chosen.contains($0.provider) } }
        updateMovableRows()
        table.deselectAll(nil)
        table.reloadData()
        empty.stringValue = L(selectedOnly.state == .on && selection.chosen.isEmpty
                                ? "subscription.noneSelected" : "subscription.setup.empty")
        empty.isHidden = !visible.isEmpty
        if resetScroll, !visible.isEmpty { table.scrollRowToVisible(0) }
    }

    private func updateMovableRows() {
        table.movableRows = inline ? [] : visible.indices.filter { selection.chosen.contains(visible[$0].provider) }
    }

    private func toggle(_ index: Int) {
        guard visible.indices.contains(index) else { return }
        selection.toggle(visible[index].provider)
        updateSelection(row: index / columns)
    }

    private func updateSelection(row: Int? = nil) {
        draft?.chosen = selection.chosen
        count.stringValue = LF("subscription.setup.count", Int64(selection.chosen.count), Int64(selection.ordered.count))
        configured.isEnabled = !selection.configured.isSubset(of: selection.chosen)
        clear.isEnabled = !selection.chosen.isEmpty
        done.isEnabled = !inline || !selection.chosen.isEmpty
        if let row, selectedOnly.state != .on {
            // Only the two ends can gain or lose a move action on another row's toggle.
            let previous = [movableRows.first, movableRows.last]
            updateMovableRows()
            let affected = previous + [movableRows.first, movableRows.last, row]
            table.reloadData(forRowIndexes: IndexSet(affected.compactMap { $0 }), columnIndexes: [0])
        } else {
            filter(search.stringValue, resetScroll: row == nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { (visible.count + columns - 1) / columns }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let line = ProviderRow()
        line.columns = columns
        for index in row * columns ..< min(visible.count, (row + 1) * columns) {
            let item = visible[index]
            let choice = ProviderChoice(item, selected: selection.chosen.contains(item.provider)) { [weak self] in
                self?.toggle(index)
            }
            if let slot = movableRows.firstIndex(of: index) {
                choice.allowMoves(in: table, up: slot > 0, down: slot + 1 < movableRows.count) { [weak self] offset in
                    guard let self, let current = movableRows.firstIndex(of: index),
                          movableRows.indices.contains(current + offset) else { return false }
                    return move(item.provider, to: movableRows[current + offset])
                }
            }
            line.addSubview(choice)
        }
        return line
    }

    private func move(_ id: String, to target: Int) -> Bool {
        guard let source = visible.firstIndex(where: { $0.provider == id }), movableRows.contains(target),
              selection.move(id, to: visible[target].provider, among: visible) else { return false }
        let ids = Set(visible.map(\.provider))
        visible = selection.ordered.filter { ids.contains($0.provider) }
        let range = min(source, target)...max(source, target)
        table.reloadData(forRowIndexes: IndexSet(movableRows.filter(range.contains)), columnIndexes: [0])
        table.selectRowIndexes([target], byExtendingSelection: false)
        table.scrollRowToVisible(target)
        return true
    }
}

private extension SubscriptionCredentialField {
    var title: String {
        switch self {
        case .userAgent: L("subscription.extra.agent")
        case .secret: L("subscription.extra.secret")
        case .projectID: L("subscription.extra.project")
        case .keyID: L("subscription.extra.keyID")
        case .teamID: L("subscription.extra.team")
        case .workspaceID: L("subscription.extra.workspace")
        case .baseURL: L("subscription.extra.address")
        }
    }

    var invalidMessage: String {
        switch self {
        case .secret, .userAgent: L("subscription.setup.invalid")
        case .baseURL: L("subscription.extra.addressError")
        case .workspaceID: L("subscription.extra.workspaceError")
        default: L("subscription.extra.idError")
        }
    }
}

private final class SubscriptionCredentials: SetupSheet, NSTextFieldDelegate {
    private let provider: SubscriptionProvider
    private let store: SubscriptionStore
    private let kinds: [SubscriptionClient.Credential]
    private var selected = 0
    private var segments: WorkspaceSegments?
    private let sites = SubscriptionSites()
    private let save = Pref.action(L("settings.save"), prominent: true)
    private let restore = Pref.action(L("subscription.setup.restore"))
    private let status = UI.label("", font: WorkspaceType.caption, color: WorkspaceStyle.warning)
    private let spinner = UI.spinner()
    private var supplemental: NSTextField?
    private var supplementalRow: NSStackView?
    private var primaryLabel: NSTextField?
    private var requirement: SubscriptionCredentialField? {
        .required(for: provider.provider, kind: kinds[selected])
    }
    let field = NSSecureTextField()

    init(provider: SubscriptionProvider, store: SubscriptionStore) {
        self.provider = provider
        self.store = store
        kinds = provider.credentialKinds
        super.init(frame: .zero)

        let title = LF("subscription.setup.signIn", provider.displayName)
        content.addWide(UI.label(title, font: WorkspaceType.sheetTitle, color: WorkspaceStyle.text, wrap: true))
        content.addWide(UI.label(L("subscription.setup.private"), 13, .regular, WorkspaceStyle.subtext, wrap: true))
        if kinds.count > 1 {
            let control = WorkspaceSegments(kinds.map(label), selected: 0, label: L("subscription.setup.kind")) {
                [weak self] in self?.select($0)
            }
            segments = control
            content.addArrangedSubview(control)
        }
        content.addWide(sites.view)
        prepare(field)
        if let requirement {
            let extra = requirement == .secret ? NSSecureTextField() : NSTextField()
            prepare(extra)
            extra.setAccessibilityLabel(requirement.title)
            if requirement == .baseURL {
                content.addWide(UI.label(L("subscription.extra.addressHelp"), 13, .regular, WorkspaceStyle.subtext, wrap: true))
            }
            let first = UI.label(label(kinds[0]))
            let second = UI.label(requirement.title)
            first.setContentCompressionResistancePriority(.required, for: .horizontal)
            second.setContentCompressionResistancePriority(.required, for: .horizontal)
            content.addWide(UI.row([first, field]))
            let row = UI.row([second, extra])
            content.addWide(row)
            first.widthAnchor.constraint(equalTo: second.widthAnchor).isActive = true
            primaryLabel = first
            supplemental = extra
            supplementalRow = row
        } else {
            content.addWide(field)
        }
        content.addWide(status.sized(nil, 17))
        select(0)

        restore.isHidden = !store.client.usesPrivateConfiguration(provider.provider)
        restore.invoke = { [weak self] in self?.confirmRemoval() }
        save.invoke = { [weak self] in self?.submit() }
        save.keyEquivalent = "\r"
        content.addWide(UI.row([restore, UI.gap(), spinner, cancel, save]))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func prepare(_ input: NSTextField) {
        input.delegate = self
        input.target = self
        input.action = #selector(submit)
        input.cell?.sendsActionOnEndEditing = false
        input.cell?.usesSingleLineMode = true
        input.lineBreakMode = .byClipping
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func label(_ kind: SubscriptionClient.Credential) -> String {
        if kind == .cookie, provider.provider == "deepseek" { return L("subscription.setup.platformToken") }
        if kind == .cookie, provider.provider == "lumo" { return "AUTH-<UID>=<value>" }
        if kind == .cookie { return L("subscription.setup.cookie") }
        switch provider.provider {
        case "cosmic": return L("subscription.extra.accessToken")
        case "exa": return L("subscription.extra.serviceKey")
        case "xai": return L("subscription.extra.management")
        case "litellm", "bifrost": return L("subscription.extra.virtualKey")
        default: return L("subscription.setup.apiKey")
        }
    }

    private func select(_ index: Int) {
        selected = index
        clearInputs()
        sites.show(SubscriptionRegion.options(for: provider.provider, login: kinds[index] == .apiKey ? .apiKey : .cookie))
        let title = label(kinds[index])
        primaryLabel?.stringValue = title
        supplementalRow?.isHidden = requirement == nil
        field.placeholderString = primaryLabel == nil ? title : nil
        field.setAccessibilityLabel(title)
        save.isEnabled = false
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = supplemental?.stringValue ?? ""
        status.textColor = WorkspaceStyle.warning
        status.stringValue = ""
        if let requirement {
            guard requirement.valid(value) else {
                save.isEnabled = false
                if !value.isEmpty { status.stringValue = requirement.invalidMessage }
                return
            }
            if requirement == .baseURL, let host = SubscriptionCredentialField.destination(value) {
                status.textColor = WorkspaceStyle.subtext
                status.stringValue = LF("subscription.extra.destination", host)
            }
        }
        save.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func clearInputs() {
        field.abortEditing()
        field.stringValue = ""
        supplemental?.abortEditing()
        supplemental?.stringValue = ""
        status.stringValue = ""
        status.textColor = WorkspaceStyle.warning
    }

    override func dismiss() {
        clearInputs()
        super.dismiss()
    }

    @objc private func submit() {
        guard save.isEnabled else {
            if requirement != nil, !field.stringValue.isEmpty { window?.makeFirstResponder(supplemental) }
            return
        }
        changeCredential(removing: false)
    }

    private func confirmRemoval() {
        Pref.confirm(window, title: LF("subscription.setup.forgetTitle", provider.displayName),
                     detail: L("subscription.setup.forgetDetail"), actions: [L("subscription.setup.forget")]) {
            [weak self] _ in self?.changeCredential(removing: true)
        }
    }

    private func changeCredential(removing: Bool) {
        guard field.isEnabled else { return }
        let id = provider.provider
        let kind = kinds[selected]
        let secret = removing ? "" : field.stringValue
        let extra = removing || requirement == nil ? "" : supplemental?.stringValue ?? ""
        clearInputs()
        field.isEnabled = false
        sites.setEnabled(false)
        supplemental?.isEnabled = false
        save.isEnabled = false
        segments?.isEnabled = false
        restore.isEnabled = false
        cancel.isEnabled = false
        spinner.startAnimation(nil)
        Task {
            do {
                if removing {
                    try await store.client.forgetCredential(id)
                } else {
                    try await store.client.configure(id, kind: kind, secret: secret, supplemental: extra, region: sites.selected)
                }
                store.signInChanged(id)
                dismiss()
            } catch {
                spinner.stopAnimation(nil)
                field.isEnabled = true
                sites.setEnabled(true)
                supplemental?.isEnabled = true
                segments?.isEnabled = true
                restore.isEnabled = true
                cancel.isEnabled = true
                if error as? SubscriptionClient.Failure == .invalidCredential {
                    let key: String = switch provider.provider {
                    case "lumo": "subscription.setup.lumoInvalid"
                    case "deepseek" where kinds[selected] == .cookie: "subscription.setup.tokenInvalid"
                    default: "subscription.setup.invalid"
                    }
                    status.stringValue = L(key)
                } else {
                    status.stringValue = L(removing ? "subscription.setup.removeFailed" : "subscription.setup.failed")
                }
                window?.makeFirstResponder(field)
            }
        }
    }
}
