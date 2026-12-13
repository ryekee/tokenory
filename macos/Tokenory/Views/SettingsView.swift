// [INPUT]: 接收用量存储、更新服务、菜单栏图标偏好及系统登录项状态。
// [OUTPUT]: 设置侧栏显示待处理错误，切换分区时从首张卡片的顶边距开始显示。价格目录按分区加载，区分费率刷新失败和重估预览失败。
// [POS]: 设置窗口按就绪的滚动区域宽度布局卡片，价格目录交给 PriceCatalogView 展示。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Combine
import Observation
import UniformTypeIdentifiers
import ServiceManagement

enum SettingsSection: String, CaseIterable {
    case general, hud, collection, prices, data
    var title: String {
        switch self {
        case .collection: L("settings.collection_and_sources")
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
        case .data: .dataSettings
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

struct PriceReview {
    let estimate: RepricePreview
    let usesSavedRates: Bool
}

struct CollectionPathCheck: Equatable, Sendable {
    let draft: [String: [String]]
    let saved: [String: [String]]
    let defaults: [String: [String]]
    let home: String

    @concurrent func duplicateClient() async -> String? {
        func identity(_ value: String) -> String {
            let path = Self.expand(value, home: home)
            guard path.hasPrefix("/") else { return path }
            return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        func counts(_ paths: [String]) -> [String: Int] {
            paths.reduce(into: [:]) { $0[identity($1), default: 0] += 1 }
        }
        for client in draft.keys.sorted() {
            if Task.isCancelled { return nil }
            let paths = draft[client, default: []]
            let old = saved[client, default: []]
            guard paths != old else { continue }
            let oldCounts = counts(old)
            let added = counts(paths).filter { $0.value > oldCounts[$0.key, default: 0] }
            guard !added.isEmpty else { continue }
            let builtIn = Set(defaults[client, default: []].map(identity))
            if added.contains(where: { $0.value > 1 || builtIn.contains($0.key) }) { return client }
        }
        return nil
    }

    static func expand(_ path: String, home: String) -> String {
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
    var usedOnly = UserDefaults.standard.bool(forKey: "priceCatalog.usedOnly") {
        didSet { UserDefaults.standard.set(usedOnly, forKey: "priceCatalog.usedOnly") }
    }
    var expandedTools: Set<String> = []
    var showSupportedClients = false
    var showBatches = false
    var sourceLoading = false
    @ObservationIgnored private var validation: Task<Void, Never>?

    init(store: UsageStore) {
        self.store = store
    }
    var interval = 60
    var scanPaths: [String: String] = [:]
    var defaultScanPaths: [String: [String]] = [:]
    var defaultPathsLoaded = false
    var defaultPathsFailed = false
    var pathCheckResult: (input: CollectionPathCheck, conflict: String?)?
    var collectionDraftInitialized = false
    var selectedClient = "claude"
    var pricingBusy = false
    var priceNotice: String?
    var priceFailure: (title: String, detail: String)?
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
        guard await store.loadManagement(.collection) else {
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
            validatePaths()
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

    private func normalizedScanPaths(home: String) -> [String: [String]] {
        scanPaths.mapValues { text in
            text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .map { CollectionPathCheck.expand($0, home: home) }
        }.filter { !$0.value.isEmpty }
    }

    var hasCollectionEdits: Bool {
        guard collectionDraftInitialized, let settings = store.settings else { return false }
        return interval != settings.intervalSeconds || normalizedScanPaths(home: settings.homeDir) != settings.extraScanPaths
    }

    var pathCheck: CollectionPathCheck? {
        guard let settings = store.settings, defaultPathsLoaded else { return nil }
        let draft = normalizedScanPaths(home: settings.homeDir)
        guard draft != settings.extraScanPaths else { return nil }
        return CollectionPathCheck(draft: draft, saved: settings.extraScanPaths, defaults: defaultScanPaths, home: settings.homeDir)
    }

    func validatePaths() {
        clearSavedCollectionStatus()
        validation?.cancel()
        guard let check = pathCheck else { pathCheckResult = nil; return }
        validation = Task { [weak self] in
            let conflict = await check.duplicateClient()
            guard !Task.isCancelled, self?.pathCheck == check else { return }
            self?.pathCheckResult = (check, conflict)
        }
    }
    func retry(_ operation: SettingsOperation) {
        switch operation {
        case .saveCollection: saveSettings()
        case .backup: backup()
        case .restore: chooseRestore()
        }
    }

    func clearSavedCollectionStatus() {
        if collectionStatus?.isSucceeded == true { collectionStatus = nil }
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
                setOperationStatus(.failed(error.localizedDescription), for: operation)
            }
        }
    }

    func refreshPricesAndPreview() {
        guard !busy, priceReview == nil else { return }
        pricingBusy = true
        priceNotice = nil
        priceFailure = nil
        Task {
            defer { pricingBusy = false }
            var ratesUpdated = false
            do {
                struct RefreshedPrice: Decodable { let id: String }
                let snapshotId: String
                var refreshError: Error?
                do {
                    snapshotId = try await store.perform("refreshPrices").decode(RefreshedPrice.self).id
                    ratesUpdated = true
                    await store.loadManagement(.prices, notifyOnFailure: false)
                } catch {
                    guard let savedId = store.priceCatalog?.snapshotID else { throw error }
                    snapshotId = savedId
                    refreshError = error
                }
                let payload: JSONValue = .object(["snapshotId": .string(snapshotId), "filter": .object([:])])
                let estimate = try await store.perform("repricePreview", payload: payload).decode(RepricePreview.self)
                if estimate.records > 0 {
                    priceReview = PriceReview(estimate: estimate, usesSavedRates: refreshError != nil)
                } else if let refreshError {
                    priceFailure = (L("price.refresh_failed"), refreshError.localizedDescription)
                } else {
                    priceNotice = L("price.refreshed")
                }
            } catch {
                let title = ratesUpdated ? L("price.preview_failed") : L("price.refresh_failed")
                priceFailure = (title, error.localizedDescription)
            }
        }
    }
    func applyReprice(_ p: RepricePreview) {
        guard !busy else { return }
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
                priceFailure = (L("price.apply_failed"), error.localizedDescription)
            }
        }
    }
    func saveSettings() {
        guard hasCollectionEdits, var settings = store.settings else { return }
        settings.intervalSeconds = interval
        settings.extraScanPaths = normalizedScanPaths(home: settings.homeDir)
        runOperation(.saveCollection) { [self] in
            _ = try await store.perform("updateSettings", payload: try .encode(settings))
            await store.loadManagement(.collection)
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
            collectionDraftInitialized = false
            defaultPathsLoaded = false
            pathCheckResult = nil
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
            case .general, .hud: break
            case .prices: await prefs.store.loadManagement(.prices)
            case .data: await prefs.store.loadManagement(.data)
            case .collection:
                prefs.sourceLoading = true
                await prefs.loadCollectionPage()
                if !Task.isCancelled { prefs.sourceLoading = false }
            }
        }
    }

    private func renderPage() {
        guard let document = scroll.documentView else { return }
        page?.removeFromSuperview()
        let cards: [NSView]
        switch prefs.tab {
        case .general: cards = prefs.generalCards()
        case .hud: cards = prefs.hudCards()
        case .collection: cards = prefs.collectionCards()
        case .prices: cards = prefs.priceCards()
        case .data: cards = prefs.dataCards()
        }
        let content = Pref.column(cards)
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
    private let pill = PrefSurface(WorkspaceStyle.selection.withAlphaComponent(0.15), radius: 10,
                                   strokeColor: WorkspaceStyle.selection.withAlphaComponent(0.24))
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
            let label = Pref.text(section.title)
            labels.append(label)
            Pref.pin(Pref.row([DesktopSymbol(section.icon, size: 18).sized(18, 18), label], gap: 10), in: button, x: 12)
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
            let full = NSFont.systemFont(ofSize: 13, weight: weight)
            let width = (tab.title as NSString).size(withAttributes: [.font: full]).width
            label.font = width > 132 ? .systemFont(ofSize: 12, weight: weight) : full
            label.textColor = tab == section ? WorkspaceStyle.selection : WorkspaceStyle.text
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
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let version = Pref.text(LF("update.current", updates.currentVersion), color: .secondaryLabelColor)
        version.setContentCompressionResistancePriority(.required, for: .horizontal)
        let about = Pref.row([
            icon, Pref.column([Pref.text("Tokenory", size: 17, weight: .semibold), version], gap: 4),
            Pref.button(L("update.check"), enabled: updates.canCheckForUpdates, updates.check)
        ], gap: 14)
        var settings = [Pref.toggleRow("update.automatic", value: updates.automaticallyChecksForUpdates, change: updates.setAutomaticChecks)]
        if updates.automaticallyChecksForUpdates {
            let frequency = Pref.dropdown("update.frequency", updates.checkIntervalHours, UpdateChecker.intervalHours,
                                          title: { L("update.interval_\($0)") }, change: updates.setIntervalHours)
            settings += [Pref.divider(), Pref.row([Pref.text(L("update.frequency")), Pref.space(), frequency])]
        }
        if let error = updates.startupError { settings.append(Pref.warning(error)) }
        return [PrefRegion { [self] in generalOptions() }, Pref.card([about]), Pref.card(settings)]
    }

    private func generalOptions() -> NSView {
        let width = Pref.dropdownWidth(AppLanguage.allCases.map(\.title) + AppAppearance.allCases.map(\.title)
                                       + MenuBarIconStyle.allCases.map(\.title))
        let current = AppAppearance(rawValue: UserDefaults.standard.string(forKey: AppAppearance.defaultsKey) ?? "") ?? .system
        let appearance = Pref.dropdown("appearance.title", current, AppAppearance.allCases, width: width, title: { $0.title }) {
            UserDefaults.standard.set($0.rawValue, forKey: AppAppearance.defaultsKey)
            $0.apply()
        }
        let menuIcon = Pref.dropdown("menubar.icon.title", MenuBarIconStyle.current(), MenuBarIconStyle.allCases,
                                     width: width, title: { $0.title }) { $0.save() }
        // Reserve the preview column for Hidden as well, so the three titles line up.
        menuIcon.icon = { $0.image ?? NSImage(size: NSSize(width: 18, height: 18)) }
        menuIcon.setAccessibilityIdentifier("settings-menu-bar-icon")
        let language = Pref.dropdown("language.title", Localization.language, AppLanguage.allCases, width: width, title: { $0.title }) {
            UserDefaults.standard.set($0.rawValue, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
        }
        var rows: [NSView] = [
            Pref.row([Pref.text(L("appearance.title")), Pref.space(), appearance]), Pref.divider(),
            Pref.row([Pref.text(L("menubar.icon.title")), Pref.space(), menuIcon]), Pref.divider(),
            Pref.row([Pref.text(L("language.title")), Pref.space(), language]), Pref.divider(),
            Pref.row([Pref.text(L("currency.title")), Pref.space(), Pref.note(L("currency.usd"), size: 13)]), Pref.divider(),
            Pref.toggleRow("settings.login", value: login.enabled) { [self] value in
                do { try login.setEnabled(value) } catch { login.refresh(); store.fail(error) }
            }
        ]
        if login.status == .requiresApproval {
            rows.append(Pref.row([Pref.note(login.statusText), Pref.space(), Pref.button(L("settings.open_login")) {
                SMAppService.openSystemSettingsLoginItems()
            }]))
        }
        return Pref.card(rows, gap: 16)
    }
}
