// [INPUT]: The host's selected providers, local ledger mappings, sign-in capabilities and alert preferences.
// [OUTPUT]: Ordered provider rows, aligned tool menus, compact sign-in actions and the menu bar previews.
// [POS]: First-use choices are a draft. Credentials and the browser are accessed only by a deliberate action.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

extension Pref {
    /// Keep the full names in menus and VoiceOver. The row already shows the service name.
    fileprivate static func automaticTool(id: String, name: String) -> (full: String, short: String)? {
        guard let scope = SubscriptionScope.local(for: id) else { return nil }
        let full = scope.clients.isEmpty ? name : scope.clients.map(clientName).joined(separator: " + ")
        switch scope.clients {
        case ["antigravity", "antigravity-cli"], ["trae", "trae-cli"]: return (full, "App + CLI")
        case ["devin-cli", "devin-desktop"]: return (full, "CLI + Desktop")
        default: return (full, full)
        }
    }

    static var toolMenuWidth: CGFloat {
        let names = localToolOptions.map { WorkspaceMenuLabel.width(for: clientName($0)) }
        return max(menuWidth, names.max() ?? 0, WorkspaceMenuLabel.width(for: "CLI + Desktop"))
    }

    /// A missing mapping can be filled in place on Overview or edited later in Settings.
    static func subscriptionTool(id: String, name: String, tool: String?,
                                 change: @escaping (String?) -> Void) -> WorkspaceDropdown<String?> {
        let automatic = automaticTool(id: id, name: name)
        let picker = Pref.dropdown("subscription.localScope", tool,
                                   [nil] + localToolOptions.map(Optional.some), width: toolMenuWidth,
                                   title: { value in
            value.map(clientName) ?? automatic.map { LF("subscription.autoTool", $0.full) } ?? L("subscription.pickTool")
        }, change: change)
        picker.displayTitle = { $0.map(clientName) ?? automatic?.short ?? L("subscription.pickTool") }
        picker.icon = { $0.map { Brand.image($0, kind: .tool) } }
        picker.isPlaceholder = { $0 == nil && automatic == nil }
        picker.searchPrompt = L("subscription.searchTools")
        picker.noResults = L("subscription.noTools")
        picker.toolTip = L("subscription.localScope") + " · " + (tool.map(clientName) ?? automatic?.full ?? L("subscription.unmatched"))
        return picker
    }
}

extension PrefSession {
    func subscriptionCards() -> [NSView] {
        let accounts = store.subscriptions
        // The radio group observes its own selection. Keep that read out of
        // PrefRegion so a click never replaces the button that has focus.
        let mode = SubscriptionMenuChoices(accounts)
        return [
            PrefRegion { [weak self] in
                guard let self else { return NSView() }
                if accounts.catalog.isEmpty {
                    let retry = Pref.button(L("action.retry")) { accounts.prepare() }
                    retry.setAccessibilityIdentifier("subscription-retry-catalog")
                    if accounts.catalogFailed {
                        return Pref.options([Pref.row([Pref.issueInfo(L("subscription.catalogHelp")),
                                                      Pref.text(L("subscription.catalogError")), Pref.space(), retry])])
                    }
                    let spinner = UI.spinner()
                    spinner.startAnimation(nil)
                    return Pref.options([Pref.row([Pref.space(), spinner, Pref.space()])])
                }
                if accounts.selected.isEmpty { return SubscriptionSetup.firstUse(store: accounts, draft: self.subscriptionDraft) }

                let manage = Pref.button(L("subscription.manage")) { [weak self] in
                    guard let window = self?.window else { return }
                    SubscriptionSetup.choose(in: window, store: accounts)
                }
                manage.setAccessibilityIdentifier("subscription-manage")
                var rows: [NSView] = [
                    Pref.row([Pref.text(L("subscription.providers"), weight: .semibold), Pref.space(), manage])
                ]
                let providers = Dictionary(accounts.catalog.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
                for id in accounts.selected {
                    guard let provider = providers[id] else { continue }
                    let row = SubscriptionAccountRow(provider, accounts: accounts, open: self.expandedSubscription == id) { [weak self] in
                        guard let self else { return }
                        self.showSubscriptionEditor(self.expandedSubscription == id ? nil : id)
                    }
                    self.subscriptionRows.setObject(row, forKey: id as NSString)
                    rows.append(row)
                }
                return Pref.options(rows)
            },
            PrefRegion { [weak self] in
                guard let self else { return NSView() }
                guard !accounts.selected.isEmpty else { return NSView().sized(nil, 0) }
                let toggle = Pref.toggle("subscription.alerts", value: accounts.notificationsEnabled,
                                         enabled: !accounts.selected.isEmpty && !self.requestingQuotaAlerts) { [weak self] value in
                    self?.requestingQuotaAlerts = true
                    Task { [weak self] in
                        await accounts.setWarnings(value)
                        self?.requestingQuotaAlerts = false
                    }
                }
                toggle.setAccessibilityIdentifier("subscription-alerts")
                toggle.toolTip = L("subscription.alertHelp")
                var line: [NSView] = [Pref.text(L("subscription.alerts"), weight: .medium)]
                if accounts.notificationDenied { line.append(Pref.issueInfo(L("subscription.denied"))) }
                return Pref.options([
                    Pref.column([Pref.text(L("subscription.menu.title"), weight: .semibold), mode], gap: 6),
                    Pref.row(line + [Pref.space(), toggle])
                ])
            }
        ]
    }

    func showSubscriptionEditor(_ provider: String?) {
        if let previous = expandedSubscription, previous != provider {
            subscriptionRows.object(forKey: previous as NSString)?.showEditor(false)
        }
        expandedSubscription = provider
        if let provider { subscriptionRows.object(forKey: provider as NSString)?.showEditor(true) }
    }
}

/// Normal refreshes update the dot and accessibility text without replacing a focused button or open picker.
final class SubscriptionAccountRow: PrefDisclosure {
    private let provider: SubscriptionProvider
    private let accounts: SubscriptionStore
    private let source = Pref.text("", size: 12.5, color: WorkspaceStyle.subtext)
    private let issue = Pref.text(L("subscription.unavailable"), size: 12, weight: .medium, color: WorkspaceStyle.warning)
    private let badge: PrefServiceIcon
    private var wantsEditor: Bool
    private var state: State?
    private weak var tool: WorkspaceDropdown<String?>?
    private var actions: [NSButton] = []
    private weak var recovery: NSView?
    private weak var retry: NSButton?
    private var id: String { provider.provider }

    private struct State: Equatable {
        let tool: String?
        let issueKey: String?
        let updatedAt: Date?
        let fresh: Bool
        let available: Bool
    }

    init(_ provider: SubscriptionProvider, accounts: SubscriptionStore, open: Bool, change: @escaping () -> Void) {
        self.provider = provider
        self.accounts = accounts
        wantsEditor = open
        let id = provider.provider
        badge = PrefServiceIcon(id, kind: Brand.toolSlugs[id] == nil ? .provider : .tool)
        let name = Pref.text(provider.displayName, weight: .medium)
        issue.isHidden = true
        source.alignment = .right
        source.setAccessibilityIdentifier("subscription-source-" + id)
        source.widthAnchor.constraint(lessThanOrEqualToConstant: Pref.wideMenuWidth - 60).isActive = true
        let label = Pref.row([badge, name, issue, Pref.space(), source])
        super.init(provider.displayName, label: label, open: false, change: change)
        setAccessibilityIdentifier("subscription-account-" + id)
        button.setAccessibilityIdentifier("subscription-disclosure-" + id)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        observeAccount()
        if wantsEditor { showEditor(true) }
    }

    private func observeAccount() {
        guard window != nil else { return }
        let next = withObservationTracking {
            let last = accounts.history[id]?.latest
            let failure: String?
            if accounts.loginFailed == id { failure = "subscription.loginFailed" }
            else if accounts.failed.contains(id) {
                failure = SubscriptionAccess(id) == .arkCLI ? "subscription.arkHelp" : "subscription.connectHelp"
            } else { failure = nil }
            return State(tool: accounts.localTools[id], issueKey: failure, updatedAt: last?.updatedAt,
                         fresh: last?.isFresh(at: .now) == true,
                         available: accounts.signingIn == nil && !accounts.refreshing.contains(id))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAccount() }
        }
        guard state != next else { return }
        let previous = state
        state = next
        badge.showStatus(current: next.updatedAt == nil || next.issueKey != nil ? nil : next.fresh)
        issue.isHidden = next.issueKey == nil
        let automatic = Pref.automaticTool(id: id, name: provider.displayName)
        let short = automatic?.short == provider.displayName ? "" : automatic?.short
        source.stringValue = next.tool.map(clientName) ?? short ?? L("subscription.unmatched")
        let mapping = next.tool.map(clientName) ?? automatic.map { LF("subscription.autoTool", $0.full) } ?? L("subscription.unmatched")
        let status = next.issueKey.map(L) ?? next.updatedAt.map { LF("subscription.updated", SubscriptionText.date($0)) }
        let help = [L("subscription.source") + " · " + mapping, status].compactMap { $0 }.joined(separator: "\n")
        button.toolTip = provider.displayName + "\n" + help
        button.setAccessibilityHelp(help)
        if let tool, tool.selection != next.tool { tool.setSelection(next.tool) }
        if previous?.issueKey != next.issueKey { updateRecovery() }
        for action in actions { action.isEnabled = next.available }
        retry?.isEnabled = next.available
    }

    func showEditor(_ open: Bool) {
        wantsEditor = open
        guard open != (editor != nil) else { return }
        actions.removeAll()
        source.isHidden = open
        guard open, let state else { setEditor(nil); return }
        let picker = Pref.subscriptionTool(id: id, name: provider.displayName, tool: state.tool) { [accounts, id] in
            accounts.setLocalTool($0, for: id)
        }
        picker.setAccessibilityIdentifier("subscription-tool-" + id)
        tool = picker
        let rows = [setting("subscription.source", picker), loginRow()]
        setEditor(Pref.column(rows), indent: 21 + Pref.controlGap)
        for action in actions { action.isEnabled = state.available }
        updateRecovery()
        // The catalog may finish loading after a deep link has already selected the account.
        Task { @MainActor [weak self] in
            guard let self, self.editor != nil, let root = self.window?.contentView else { return }
            root.layoutSubtreeIfNeeded()
            self.scrollToVisible(self.bounds)
        }
    }

    private func setting(_ key: String, _ control: NSView) -> NSView {
        Pref.row([Pref.text(L(key), size: 12.5, color: WorkspaceStyle.subtext), Pref.space(), control])
    }

    /// A refresh completing while the user is choosing a tool must not tear down its popover.
    private func updateRecovery() {
        recovery?.removeFromSuperview()
        guard let stack = editor as? NSStackView, let state, let issueKey = state.issueKey else { return }
        let hint = Pref.note(L(issueKey), selectable: true)
        let line: NSView
        if SubscriptionAccess(id).scheduled && issueKey != "subscription.loginFailed" {
            let button = Pref.button(L("action.retry"), enabled: state.available) { [accounts, id] in accounts.refresh(id) }
            button.setAccessibilityIdentifier("subscription-retry-" + id)
            retry = button
            line = Pref.row([hint, button])
        } else { line = hint }
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        recovery = line
    }

    private func loginRow() -> NSView {
        let id = provider.provider
        if provider.supportsBrowserLogin {
            let title = L(id == "kimi" ? "subscription.kimiLogin" :
                              provider.browserLoginSelected ? "subscription.browserSelected" : "subscription.useBrowser")
            let browser = Pref.button(title) { [weak self] in
                guard let self, let window = self.window else { return }
                SubscriptionSetup.browser(in: window, provider: self.provider, store: self.accounts)
            }
            browser.setAccessibilityIdentifier("subscription-browser-" + id)
            actions.append(browser)
        }
        if !provider.credentialKinds.isEmpty {
            let credential = Pref.button(L("subscription.account")) { [weak self] in
                guard let self, let window = self.window else { return }
                SubscriptionSetup.credentials(in: window, provider: self.provider, store: self.accounts)
            }
            credential.setAccessibilityIdentifier("subscription-credential-" + id)
            actions.append(credential)
        }
        let row: NSView
        if !actions.isEmpty {
            row = setting("subscription.authMenu", Pref.row(actions))
        } else {
            switch SubscriptionAccess(id) {
            case .localOnly: row = Pref.note(L("subscription.azureHelp"))
            case .manualCostExplorer: row = Pref.note(L("subscription.awsHelp"))
            case .arkCLI, .automatic:
                let title = SubscriptionAccess(id) == .arkCLI ? "arkcli" : L("subscription.existingLogin")
                row = setting("subscription.authMenu", Pref.text(title, size: 12.5))
            }
        }
        row.setAccessibilityIdentifier("subscription-login-" + id)
        return row
    }
}

/// Switching the preview never starts account collection or requests notification permission.
private final class SubscriptionMenuChoices: NSView {
    private let accounts: SubscriptionStore
    private let buttons: [PrefPreviewButton]

    init(_ accounts: SubscriptionStore) {
        self.accounts = accounts
        buttons = SubscriptionMenuMode.allCases.map { mode in
            let sample = MenuBarView.quotaExample(mode)
            let button = PrefPreviewButton(title: L("subscription.menu." + mode.rawValue),
                                           id: "subscription-mode-" + mode.rawValue, preview: sample,
                                           size: sample.frame.size, maxScale: 1) { accounts.setMenuMode(mode) }
            button.toolTip = L("subscription.menu.help")
            return button
        }
        super.init(frame: .zero)
        setAccessibilityIdentifier("subscription-menu-mode")
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L("subscription.menu.title"))
        heightAnchor.constraint(equalToConstant: 84).isActive = true
        buttons.forEach(addSubview)
        updateSelection()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        Pref.layoutPreviews(buttons, in: bounds)
    }

    private func updateSelection() {
        let selected = withObservationTracking { accounts.menuMode } onChange: { [weak self] in
            Task { @MainActor in self?.updateSelection() }
        }
        for (mode, button) in zip(SubscriptionMenuMode.allCases, buttons) { button.selected = mode == selected }
    }
}
