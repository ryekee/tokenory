// [INPUT]: 接收用量存储、本版更新通告、更新服务、菜单栏图标偏好及系统登录项状态。
// [OUTPUT]: 移动端分页直接展示下载面板，独立于总览入口的隐藏状态。保存采集设置时自动去重。设置侧栏显示待处理错误，切换分区时从首张卡片的顶边距开始显示。价格目录按分区加载，区分费率刷新失败和重估预览失败，已过期的重估预览自动重读，写入仍由用户确认。
// [POS]: 设置窗口按滚动区域宽度布局七个分区，订阅入口直接定位和展开目标账号。通用选项对齐预览与当前值，版本与更新集中在同一组，操作按钮按文案定宽。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Combine
import Observation
import UniformTypeIdentifiers
import ServiceManagement

enum SettingsSection: String, CaseIterable {
    case general, hud, collection, subscriptions, prices, data, mobile
    var title: String {
        switch self {
        case .mobile: L("mobile.devices")
        case .collection: L("settings.collection_and_sources")
        case .subscriptions: L("subscription.title")
        case .data: L("settings.data_and_sync")
        default: L("settings." + rawValue)
        }
    }
    var icon: DesktopGlyph {
        switch self {
        case .general: .generalSettings
        case .hud: .hudSettings
        case .prices: .pricing
        case .collection: .collection
        case .subscriptions: .subscriptions
        case .data: .dataSettings
        case .mobile: .mobileSettings
        }
    }
}

enum SettingsOperation {
    case saveCollection, backup, restore

    var section: SettingsSection { self == .saveCollection ? .collection : .data }

    var messageKeys: (pending: String, succeeded: String, failed: String) {
        switch self {
        case .saveCollection: ("settings.saving", "settings.saved", "settings.save_failed")
        case .backup: ("data.backing_up", "data.backed_up", "data.backup_failed")
        case .restore: ("data.restoring", "data.restored", "data.restore_failed")
        }
    }
}

struct SettingsOperationStatus {
    enum Phase {
        case pending, succeeded, failed(String)

        var stateKey: Int {
            switch self {
            case .pending: 1
            case .succeeded: 2
            case .failed: 3
            }
        }
    }

    let operation: SettingsOperation
    let phase: Phase

    var isPending: Bool {
        if case .pending = phase { return true }
        return false
    }

    var isSucceeded: Bool {
        if case .succeeded = phase { return true }
        return false
    }

    var message: String {
        let keys = operation.messageKeys
        switch phase {
        case .pending: return L(keys.pending)
        case .succeeded: return L(keys.succeeded)
        case .failed: return L(keys.failed)
        }
    }
}

struct PriceFailure {
    enum Stage { case refresh, preview, apply }
    let stage: Stage
    let detail: String
    var title: String {
        switch stage {
        case .refresh: L("price.refresh_failed")
        case .preview: L("price.preview_failed")
        case .apply: L("price.apply_failed")
        }
    }
}

struct PriceReview {
    let estimate: RepricePreview
    let usesSavedRates: Bool
}

struct CollectionPathCheck: Sendable {
    let draft: [String: String]
    let saved: [String: [String]]
    let defaults: [String: [String]]
    let home: String

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func expanded(_ input: [String: String], home: String) -> [String: [String]] {
        input.mapValues { lines($0).map { expand($0, home: home) } }.filter { !$0.value.isEmpty }
    }

    // Match the worker's canonical path identity without touching the filesystem while typing.
    // Keep the first spelling in the editor and leave other tools' saved settings alone.
    @concurrent func cleaned() async -> [String: String] {
        func identity(_ value: String) -> String {
            let path = Self.expand(value, home: home)
            guard path.hasPrefix("/") else { return path }
            if let resolved = realpath(path, nil) {
                defer { free(resolved) }
                return String(cString: resolved)
            }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        }
        var result = draft
        for (client, text) in draft {
            let lines = Self.lines(text)
            guard lines.map({ Self.expand($0, home: home) }) != saved[client, default: []] else { continue }
            var seen = Set(defaults[client, default: []].map(identity))
            let unique = lines.filter { seen.insert(identity($0)).inserted }
            result[client] = unique.joined(separator: "\n")
        }
        return result
    }

    private static func expand(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst()) }
        return path
    }
}

@MainActor @Observable
final class PrefSession {
    let store: UsageStore
    weak var window: NSWindow?
    var tab: SettingsSection = .general
    let login = LoginItemService()
    var ratesExpanded = true
    var missingExpanded = false
    @ObservationIgnored var expandedProviders: Set<String> = []
    var selectedModel: PriceModelIdentity?
    private let defaults: UserDefaults
    var usedOnly: Bool {
        didSet { defaults.set(usedOnly, forKey: "priceCatalog.usedOnly") }
    }
    var expandedTools: Set<String> = []
    var expandedDiagnostics: Set<String> = []
    var showSupportedClients = false
    var showBatches = false
    var sourceLoading = false
    var requestingQuotaAlerts = false
    let subscriptionDraft = SubscriptionSelectionDraft()
    let subscriptionRows = NSMapTable<NSString, SubscriptionAccountRow>.strongToWeakObjects()
    @ObservationIgnored var expandedSubscription: String?

    init(store: UsageStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        usedOnly = defaults.bool(forKey: "priceCatalog.usedOnly")
    }
    var interval = 60
    var scanPaths: [String: String] = [:]
    var defaultScanPaths: [String: [String]] = [:]
    var defaultPathsLoaded = false
    var defaultPathsFailed = false
    var collectionDraftInitialized = false
    var selectedClient = "claude"
    var pricingBusy = false
    var catalogLoadFailed = false
    var priceNotice: String?
    var priceFailure: PriceFailure?
    var collectionStatus: SettingsOperationStatus?
    var ledgerStatus: SettingsOperationStatus?
    var importDraft = ImportDraft()
    var exportState = SourceExportState()
    var priceReview: PriceReview?
    var busy: Bool {
        importDraft.busy || exportState.inProgress || pricingBusy
            || collectionStatus?.isPending == true || ledgerStatus?.isPending == true
    }

    func loadCollectionPage() async {
        if defaultPathsLoaded {
            await store.loadSources()
        } else {
            // The first collection settings read also returns the source catalog.
            await loadDefaultScanPaths()
        }
    }

    func loadDefaultScanPaths() async {
        defaultPathsFailed = false
        guard await store.loadManagement(.collection, notifyOnFailure: false) else {
            if Task.isCancelled { return }
            defaultPathsFailed = true
            return
        }
        guard !Task.isCancelled else { return }
        initializeCollectionDraft()
        do {
            let paths = try await store.perform("defaultScanPaths").decode([String: [String]].self)
            guard !Task.isCancelled else { return }
            defaultScanPaths = paths
            defaultPathsLoaded = true
        } catch {
            guard !Task.isCancelled else { return }
            defaultPathsLoaded = false
            defaultPathsFailed = true
        }
    }

    private func initializeCollectionDraft() {
        guard !collectionDraftInitialized, let settings = store.settings else { return }
        interval = settings.intervalSeconds
        scanPaths = settings.extraScanPaths.mapValues { $0.joined(separator: "\n") }
        collectionDraftInitialized = true
    }

    var hasCollectionEdits: Bool {
        guard collectionDraftInitialized, let settings = store.settings else { return false }
        return interval != settings.intervalSeconds || CollectionPathCheck.expanded(scanPaths, home: settings.homeDir) != settings.extraScanPaths
    }

    func clearSavedCollectionStatus() {
        if collectionStatus?.isPending != true { collectionStatus = nil }
    }

    func setOperationStatus(_ phase: SettingsOperationStatus.Phase, for operation: SettingsOperation) {
        let status = SettingsOperationStatus(operation: operation, phase: phase)
        if operation == .saveCollection { collectionStatus = status }
        else { ledgerStatus = status }
        if !status.isPending, tab == operation.section, NSApp.isActive {
            if let window {
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: status.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
    }

    func runOperation(_ operation: SettingsOperation, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        setOperationStatus(.pending, for: operation)
        Task {
            do {
                try await action()
                setOperationStatus(.succeeded, for: operation)
            } catch {
                setOperationStatus(.failed(UserFacingError.message(error)), for: operation)
            }
        }
    }

    func loadPriceCatalog() async {
        catalogLoadFailed = false
        let loaded = await store.loadManagement(.prices, notifyOnFailure: store.priceCatalog != nil)
        guard !Task.isCancelled else { return }
        catalogLoadFailed = !loaded && store.priceCatalog == nil
    }

    func refreshPricesAndPreview() {
        guard !busy, priceReview == nil else { return }
        let previewOnly = priceFailure.map { $0.stage != .refresh } ?? false
        pricingBusy = true
        Task {
            defer { pricingBusy = false }
            await loadPricePreview(previewOnly: previewOnly)
        }
    }

    private func loadPricePreview(previewOnly: Bool) async {
        priceNotice = nil
        priceFailure = nil
        var stage = PriceFailure.Stage.refresh
        do {
            struct RefreshedPrice: Decodable { let id: String }
            let snapshotId: String
            var refreshError: Error?
            if previewOnly {
                // A failed write may already have reached the ledger. Always preview current data.
                guard await store.loadManagement(.prices, notifyOnFailure: false),
                      let current = store.priceCatalog?.snapshotID else {
                    priceFailure = .init(stage: .refresh, detail: L("price.load_failed"))
                    return
                }
                snapshotId = current
                stage = .preview
            } else {
                do {
                    snapshotId = try await store.perform("refreshPrices").decode(RefreshedPrice.self).id
                    stage = .preview
                    await store.loadManagement(.prices, notifyOnFailure: false)
                } catch {
                    guard let savedId = store.priceCatalog?.snapshotID else { throw error }
                    snapshotId = savedId
                    refreshError = error
                }
            }
            let payload: JSONValue = .object(["snapshotId": .string(snapshotId), "filter": .object([:])])
            let estimate = try await store.perform("repricePreview", payload: payload).decode(RepricePreview.self)
            if estimate.records > 0 {
                priceReview = PriceReview(estimate: estimate, usesSavedRates: refreshError != nil)
            } else if let refreshError {
                priceFailure = .init(stage: .refresh, detail: UserFacingError.message(refreshError))
            } else {
                priceNotice = L(previewOnly ? "price.no_changes" : "price.refreshed")
            }
        } catch {
            priceFailure = .init(stage: stage, detail: UserFacingError.message(error))
        }
    }
    func applyReprice(_ p: RepricePreview) {
        guard !busy, priceReview?.estimate.id == p.id else { return }
        pricingBusy = true
        priceFailure = nil
        Task {
            defer { pricingBusy = false }
            do {
                _ = try await store.perform("repriceApply", payload: .object(["id": .string(p.id)]))
                await store.refresh()
                await store.loadManagement(.prices, notifyOnFailure: false)
                priceReview = nil
                priceNotice = L("price.applied")
            } catch {
                priceReview = nil
                if UserFacingError.previewChanged(error) {
                    await loadPricePreview(previewOnly: true)
                    if priceReview != nil { priceNotice = L("preview.updated") }
                } else {
                    priceFailure = .init(stage: .apply, detail: UserFacingError.message(error))
                }
            }
        }
    }
    func saveSettings() {
        guard defaultPathsLoaded, hasCollectionEdits, var settings = store.settings else { return }
        let paths = CollectionPathCheck(draft: scanPaths, saved: settings.extraScanPaths,
                                        defaults: defaultScanPaths, home: settings.homeDir)
        let seconds = interval
        runOperation(.saveCollection) { [self] in
            let cleaned = await paths.cleaned()
            let expanded = CollectionPathCheck.expanded(cleaned, home: settings.homeDir)
            if seconds != settings.intervalSeconds || expanded != settings.extraScanPaths {
                settings.intervalSeconds = seconds
                settings.extraScanPaths = expanded
                _ = try await store.perform("updateSettings", payload: try .encode(settings))
                await store.loadManagement(.collection)
            }
            if scanPaths == paths.draft { scanPaths = cleaned }
        }
    }
    func backup() {
        guard !busy, let file = FilePanels.save(name: "Tokenory-\(UsageStore.day(Date())).sqlite3") else { return }
        runOperation(.backup) { [self] in
            _ = try await store.perform("backup", payload: .object(["path": .string(file.path)]))
        }
    }
    func chooseRestore() {
        guard !busy else { return }
        guard let backup = FilePanels.open(types: [.data]) else { return }
        Pref.confirm(window, title: L("data.restore_confirm_title"), detail: LF("data.restore_confirm_message", backup.lastPathComponent),
                     actions: [L("data.restore_confirm_action")]) { [weak self] _ in self?.restore(from: backup) }
    }
    func restore(from file: URL) {
        runOperation(.restore) { [self] in
            try await store.restore(from: file)
            importDraft = ImportDraft()
            priceReview = nil
            priceFailure = nil
            priceNotice = nil
            catalogLoadFailed = false
            collectionDraftInitialized = false
            defaultPathsLoaded = false
            collectionStatus = nil
        }
    }
}


/// The window owns the width. Changes to the intrinsic size of a checkbox or
/// a long model name must never resize the window while the user is working.
private final class PrefScrollView: NSScrollView {
    private var documentWidth: NSLayoutConstraint?

    func install(_ document: NSView) {
        document.translatesAutoresizingMaskIntoConstraints = false
        documentView = document
        documentWidth = document.widthAnchor.constraint(equalToConstant: contentView.bounds.width)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor)
        ])
        updateDocumentWidth()
    }

    override func tile() {
        super.tile()
        updateDocumentWidth()
    }

    private func updateDocumentWidth() {
        // The clip view starts at zero before the first tile. Cards already have required insets.
        guard let documentWidth, contentView.bounds.width > 0 else { return }
        if documentWidth.constant != contentView.bounds.width {
            documentWidth.constant = contentView.bounds.width
        }
        if !documentWidth.isActive { documentWidth.isActive = true }
    }
}

@MainActor
final class SettingsView: NSViewController {
    private let prefs: PrefSession
    private let scroll = PrefScrollView()
    private let sidebar = NSView()
    private var navigation: PrefNavigation?
    private var entry: Task<Void, Never>?
    private var updater: AnyCancellable?
    private var page: NSView?
    private var language = Localization.identifier

    init(store: UsageStore) {
        prefs = PrefSession(store: store)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 880, height: 610))
        root.blendingMode = .behindWindow
        root.material = .windowBackground
        view = root
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let right = PrefSurface(WorkspaceStyle.detailTint.withAlphaComponent(opaque ? 1 : 0.86))
        let sidebarHost: NSView
        if #available(macOS 26, *), !opaque {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = .regular
            glass.cornerRadius = 18
            sidebarHost = glass
        } else if opaque {
            let solid = PrefSurface(WorkspaceStyle.sidebarTint, radius: 18, outline: true)
            sidebarHost = solid
        } else {
            let material = NSVisualEffectView(frame: .zero)
            material.material = .sidebar
            material.blendingMode = .behindWindow
            material.state = .followsWindowActiveState
            material.wantsLayer = true
            material.layer?.cornerCurve = .continuous
            material.layer?.cornerRadius = 18
            material.layer?.masksToBounds = true
            sidebarHost = material
        }
        for child in [right, sidebarHost, sidebar, scroll] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.install(PrefSurface(.clear))
        NSLayoutConstraint.activate([
            right.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            right.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            right.topAnchor.constraint(equalTo: root.topAnchor),
            right.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarHost.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            sidebarHost.widthAnchor.constraint(equalToConstant: 202),
            sidebarHost.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            sidebarHost.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            sidebar.leadingAnchor.constraint(equalTo: sidebarHost.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: sidebarHost.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: sidebarHost.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: sidebarHost.trailingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: sidebar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        setupNavigation()
        NotificationCenter.default.addObserver(self, selector: #selector(active), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(localize), name: .init("TokenoryLanguageChanged"), object: nil)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        prefs.window = view.window
        view.window?.title = L("settings.window")
        show(prefs.tab, reload: true)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        entry?.cancel()
        updater = nil
        page?.removeFromSuperview()
        page = nil
        prefs.window = nil
    }

    @objc private func active() {
        if view.window?.isVisible == true, prefs.tab == .general { prefs.login.refresh() }
    }

    @objc private func localize() {
        guard language != Localization.identifier else { return }
        language = Localization.identifier
        view.window?.title = L("settings.window")
        setupNavigation()
        if page != nil { renderPage() }
    }

    private func setupNavigation() {
        sidebar.subviews.forEach { $0.removeFromSuperview() }
        let nav = PrefNavigation(selected: prefs.tab) { [weak self] in self?.show($0) }
        navigation = nav
        let error = PrefRegion { [prefs] in prefs.sidebarWarning() }
        for child in [nav, error] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 8),
            nav.heightAnchor.constraint(equalToConstant: CGFloat(SettingsSection.allCases.count * 42 - 4)),
            error.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            error.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            error.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12)
        ])
    }

    func showSubscription(_ provider: String?) {
        show(.subscriptions)
        prefs.showSubscriptionEditor(provider)
        view.layoutSubtreeIfNeeded()
        guard let provider, let row = prefs.subscriptionRows.object(forKey: provider as NSString), row.window != nil else {
            scroll.restorePosition(.zero)
            return
        }
        guard let document = scroll.documentView else { return }
        let target = row.convert(row.bounds, to: document)
        guard !scroll.documentVisibleRect.contains(target) else { return }
        scroll.restorePosition(.init(x: 0, y: (target.midY - scroll.contentSize.height / 2).rounded()))
    }

    func show(_ section: SettingsSection, reload: Bool = false) {
        guard reload || prefs.tab != section || page == nil else { return }
        entry?.cancel()
        updater = nil
        prefs.tab = section
        navigation?.select(section)
        if section == .general {
            prefs.login.refresh()
            updater = UpdateChecker.shared.objectWillChange.sink { [weak self] in
                Task { @MainActor in
                    guard let self, self.page != nil, self.prefs.tab == .general else { return }
                    self.renderPage()
                }
            }
        }
        renderPage()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        if !reload { Pref.reveal(scroll) }
        entry = Task { [prefs] in
            guard !Task.isCancelled else { return }
            switch section {
            case .general, .hud, .mobile: break
            case .subscriptions: prefs.store.subscriptions.prepare()
            case .prices: await prefs.loadPriceCatalog()
            case .data: await prefs.store.loadManagement(.data, notifyOnFailure: false)
            case .collection:
                prefs.sourceLoading = true
                await prefs.loadCollectionPage()
                if !Task.isCancelled { prefs.sourceLoading = false }
            }
        }
    }

    private func mobileCards() -> [NSView] {
        let panel = MobileDownloadPanel(inline: true)
        let left = Pref.space(), right = Pref.space()
        let preview = Pref.row([left, panel.sized(panel.frame.width, panel.frame.height), right], gap: 0)
        left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true

        let sync = Pref.note(L(prefs.store.cloud.availableForLedger ? "mobile.sync_setup" : "cloud.default_ledger_only"))
        let settings = Pref.button(L("settings.data_and_sync")) { [weak self] in self?.show(.data) }
        return [Pref.options([preview, Pref.row([sync, settings])])]
    }

    private func renderPage() {
        guard let document = scroll.documentView else { return }
        page?.removeFromSuperview()
        let cards: [NSView]
        switch prefs.tab {
        case .general: cards = prefs.generalCards()
        case .hud: cards = prefs.hudCards()
        case .collection: cards = prefs.collectionCards()
        case .subscriptions: cards = prefs.subscriptionCards()
        case .prices: cards = prefs.priceCards()
        case .data: cards = prefs.dataCards()
        case .mobile: cards = mobileCards()
        }
        let content = Pref.column(cards, gap: Pref.cardGap)
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
        ])
        page = content
    }
}

private final class PrefNavigation: NSView {
    private let pill = PrefSurface(WorkspaceStyle.sidebarSelectionFill, radius: 10,
                                   strokeColor: WorkspaceStyle.sidebarSelectionStroke)
    private var selected: SettingsSection
    private var labels: [NSTextField] = []
    private let change: (SettingsSection) -> Void
    override var isFlipped: Bool { true }

    init(selected: SettingsSection, change: @escaping (SettingsSection) -> Void) {
        self.selected = selected
        self.change = change
        super.init(frame: .zero)
        addSubview(pill)
        for (index, section) in SettingsSection.allCases.enumerated() {
            let button = PrefButton("") { _ in change(section) }
            button.identifier = .init("settings-" + section.rawValue)
            button.hover = true
            button.isBordered = false
            button.setAccessibilityLabel(section.title)
            let label = Pref.text(section.title, weight: .medium)
            labels.append(label)
            let icon = DesktopSymbol(section.icon, size: 19)
            Pref.pin(Pref.row([icon.sized(19, 19), label], gap: 10), in: button, x: 11)
            button.frame = NSRect(x: 0, y: index * 42, width: 186, height: 38)
            addSubview(button)
        }
        select(selected)
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ section: SettingsSection) {
        let animate = selected != section && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        selected = section
        for (index, tab) in SettingsSection.allCases.enumerated() {
            let label = labels[index]
            let weight: NSFont.Weight = tab == section ? .semibold : .medium
            let full = WorkspaceStyle.rounded(13, weight)
            let width = (tab.title as NSString).size(withAttributes: [.font: full]).width
            label.font = width > 132 ? WorkspaceStyle.rounded(12, weight) : full
            label.textColor = tab == section ? WorkspaceStyle.selectedText : WorkspaceStyle.text
            subviews[index + 1].setAccessibilitySelected(tab == section)
            if tab == section {
                let target = NSRect(x: 0, y: index * 42, width: 186, height: 38)
                if animate {
                    NSAnimationContext.runAnimationGroup {
                        $0.duration = DashboardMotion.tabDuration
                        pill.animator().frame = target
                    }
                } else { pill.frame = target }
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let index = SettingsSection.allCases.firstIndex(of: selected),
              event.keyCode == 125 || event.keyCode == 126 else { return super.keyDown(with: event) }
        let next = min(SettingsSection.allCases.count - 1, max(0, index + (event.keyCode == 125 ? 1 : -1)))
        change(SettingsSection.allCases[next])
        window?.makeFirstResponder(subviews[next + 1])
    }
}

extension PrefSession {
    func sidebarWarning() -> NSView {
        guard let error = WorkspaceWarning.global(store) else { return Pref.space() }
        let button = ActionButton(error.title, action: {})
        button.invoke = { [weak button] in
            let details = WorkspaceWarning(title: error.title, detail: error.detail, action: error.action) { [weak button] in
                button?.popup?.performClose(nil)
                error.retry()
            }
            button?.present(WorkspaceWarningDetails([details]), edge: .maxY)
        }
        button.isBordered = false
        button.image = UI.line(.alert)
        button.toolTip = error.title
        button.setAccessibilityIdentifier("workspace-warning")
        button.alignment = .left
        button.font = .systemFont(ofSize: 11, weight: .medium)
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        button.imagePosition = .imageLeading
        button.contentTintColor = WorkspaceStyle.warning
        button.setAccessibilityLabel(error.title)
        return button
    }

    func generalCards() -> [NSView] {
        let updates = UpdateChecker.shared
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 50).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 50).isActive = true
        let version = Pref.text(LF("update.current", updates.currentVersion), size: 12, color: WorkspaceStyle.subtext)
        version.setContentCompressionResistancePriority(.required, for: .horizontal)
        let about = Pref.row([
            icon, Pref.column([Pref.text("Tokenory", size: 16, weight: .semibold), version], gap: WorkspaceLayout.captionGap),
            Pref.button(L("notice.review")) { UpdateNoticeController.shared.review() },
            Pref.button(L("update.check"), enabled: updates.canCheckForUpdates, updates.check)
        ])
        var settings: [NSView] = [
            about, Pref.toggleRow("update.automatic", value: updates.automaticallyChecksForUpdates,
                                  issue: updates.startupError, change: updates.setAutomaticChecks)
        ]
        if updates.automaticallyChecksForUpdates {
            let frequency = Pref.dropdown("update.frequency", updates.checkIntervalHours, UpdateChecker.intervalHours,
                                          title: { L("update.interval_\($0)") }, change: updates.setIntervalHours)
            settings.append(Pref.valueRow("update.frequency", frequency))
        }
        return [PrefRegion { [self] in generalOptions() }, Pref.options(settings)]
    }

    private func generalOptions() -> NSView {
        let current = AppAppearance(rawValue: UserDefaults.standard.string(forKey: AppAppearance.defaultsKey) ?? "") ?? .system
        let appearance = Pref.dropdown("appearance.title", current, AppAppearance.allCases, preview: { mode in
            let name = switch mode {
            case .system: "circle.lefthalf.filled"
            case .light: "sun.max"
            case .dark: "moon.fill"
            }
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }, title: { $0.title }) {
            UserDefaults.standard.set($0.rawValue, forKey: AppAppearance.defaultsKey)
            $0.apply()
        }
        // Reserve the preview column for Hidden as well, so the three titles line up.
        let menuIcon = Pref.dropdown("menubar.icon.title", MenuBarIconStyle.current(), MenuBarIconStyle.allCases,
                                     preview: { $0.image ?? NSImage(size: NSSize(width: 18, height: 18)) },
                                     title: { $0.title }) { $0.save() }
        menuIcon.setAccessibilityIdentifier("settings-menu-bar-icon")
        let language = Pref.dropdown("language.title", Localization.language, AppLanguage.allCases,
                                     preview: { _ in NSImage(systemSymbolName: "globe", accessibilityDescription: nil) },
                                     title: { $0.title }) {
            UserDefaults.standard.set($0.rawValue, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
        }
        var rows: [NSView] = [
            Pref.valueRow("appearance.title", appearance),
            Pref.valueRow("menubar.icon.title", menuIcon),
            Pref.valueRow("language.title", language),
            Pref.valueRow("currency.title", Pref.note(L("currency.usd"), size: 13)),
            Pref.toggleRow("settings.login", value: login.enabled) { [self] value in
                do { try login.setEnabled(value) } catch { login.refresh(); store.fail(error) }
            }
        ]
        if login.status == .requiresApproval {
            rows.append(Pref.row([Pref.note(login.statusText), Pref.space(), Pref.button(L("settings.open_login")) {
                SMAppService.openSystemSettingsLoginItems()
            }]))
        }
        return Pref.options(rows)
    }
}
