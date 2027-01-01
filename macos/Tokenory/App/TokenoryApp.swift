// [INPUT]: AppKit window controllers, dashboard quota selection and subscription settings, confirmed reopens and tokenory:// navigation.
// URL navigation waits for the foreground destination. Third-party returns use one nonmodal, scrollable confirmation.
// [OUTPUT]: Prepare a supplied chart without fetching, receive dashboard commands during AppKit startup, restore navigation on host handoff, single-copy launch handoff, nonactivating upgrade feedback, dashboard suspension on app hide and HUD navigation.
import AppKit
import Combine
import QuartzCore
import UserNotifications

/// macOS can post the midnight notification on a background queue.
@MainActor
final class SystemClockObserver: NSObject {
    private let onChange: @MainActor () -> Void

    init(
        center: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.onChange = onChange
        super.init()
        center.addObserver(self, selector: #selector(clockChanged(_:)), name: .NSCalendarDayChanged, object: nil)
        center.addObserver(self, selector: #selector(clockChanged(_:)), name: .NSSystemTimeZoneDidChange, object: nil)
        workspaceCenter.addObserver(
            self, selector: #selector(clockChanged(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private nonisolated func clockChanged(_ notification: Notification) {
        Task { @MainActor in onChange() }
    }
}

@MainActor
func openDashboard() { (NSApp.delegate as? AppDelegate)?.showDashboard() }

@MainActor
func openConversation(_ id: UsageConversation.ID) {
    (NSApp.delegate as? AppDelegate)?.showConversation(id)
}

@MainActor
func openSettings() { (NSApp.delegate as? AppDelegate)?.showSettings() }

@MainActor
func openSubscriptions(provider: String? = nil, lane: String? = nil) {
    (NSApp.delegate as? AppDelegate)?.showSubscriptions(provider: provider, lane: lane)
}

@MainActor
func openAnnualRecap(year: Int? = nil) {
    (NSApp.delegate as? AppDelegate)?.showAnnualRecap(year: year)
}

@MainActor
func bringDashboardForward(in windows: [NSWindow], includeClosed: Bool) -> Bool {
    guard
        let window = windows.first(where: { window in
            window.identifier?.rawValue == "dashboard"
                && (includeClosed || window.isVisible || window.isMiniaturized
                    || (window.delegate as? DashboardCloseDelegate)?.hiddenWindow === window)
        })
    else { return false }
    (window.delegate as? DashboardCloseDelegate)?.hiddenWindow = nil
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return true
}

/// Forward existing delegate methods (toolbar, sizing, restoration and sheets).
/// Intercept only user-initiated closes. Programmatic close and application termination stay native.
final class DashboardCloseDelegate: NSObject, NSWindowDelegate {
    private weak var original: (any NSWindowDelegate)?
    @MainActor var hiddenWindow: NSWindow?
    @MainActor private let didHide: (NSWindow) -> Void

    @MainActor init(original: (any NSWindowDelegate)?, didHide: @escaping (NSWindow) -> Void) {
        self.original = original
        self.didHide = didHide
    }

    override nonisolated func responds(to selector: Selector!) -> Bool {
        if super.responds(to: selector) { return true }
        return original?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }

    @MainActor func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard original?.windowShouldClose?(sender) != false else { return false }
        hiddenWindow = sender
        sender.orderOut(nil)
        didHide(sender)
        return false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var dashboardCloseDelegate: DashboardCloseDelegate?
    private lazy var statistics = DashboardProcess(delegate: self)
    private var host: DashboardConnection?
    private var pendingCommands: DashboardInbox?
    private var workspaceReady = false
    private var drainingCommands = false
    private var startupActivity: NSObjectProtocol?
    private var useDashboardProcess: Bool {
        dashboard == nil && !DashboardConnection.isChild && UserDefaults.standard.bool(forKey: "separateDashboard")
    }
    private var menuBar: MenuBarController?
    private var dashboard: NSWindow?
    private var preferences: NSWindow?
    private var pendingQuota: (provider: String, lane: String?)?
    private var updateSubscription: AnyCancellable?
    private var clockObserver: SystemClockObserver?
    private var navigation = TokenoryNavigation()
    private var confirmationPanel: LinkConfirmationPanel?
    private var linkTimeout: Task<Void, Never>?
    private var windowCheck: Task<Void, Never>?
    private var childNavigationID: UUID?

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--light-appearance") {
                UserDefaults.standard.register(defaults: [AppAppearance.defaultsKey: AppAppearance.light.rawValue])
            }
        #endif
        let preference = UserDefaults.standard.string(forKey: AppAppearance.defaultsKey) ?? ""
        (AppAppearance(rawValue: preference) ?? .system).apply()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["TOKENORY_TESTING"] != "1" else { return }
        if DashboardConnection.isChild {
            guard host != nil else { NSApp.terminate(nil); return }
            installWorkspaceObservers()
            workspaceReady = true
            drainHostCommands()
            return
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reopenDashboard(_:)), name: LaunchCoordinator.reopenNotification,
            object: String(getpid()), suspensionBehavior: .deliverImmediately)
        let loginLaunch = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        Task {
            guard await LaunchCoordinator.shouldStart() else {
                NSApp.terminate(nil)
                return
            }
            finishLaunch(loginLaunch: loginLaunch)
        }
    }

    private func installWorkspaceObservers() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(workspaceOpened(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(workspaceClosed(_:)), name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(dashboardMinimizationChanged(_:)), name: NSWindow.didMiniaturizeNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(dashboardMinimizationChanged(_:)), name: NSWindow.didDeminiaturizeNotification,
            object: nil)
        installMenus()
        NotificationCenter.default.addObserver(
            self, selector: #selector(languageChanged), name: .init("TokenoryLanguageChanged"), object: nil)
        clockObserver = SystemClockObserver {
            UsageStore.shared.systemClockChanged()
            if !DashboardConnection.isChild { UsageStore.shared.subscriptions.start() }
        }
    }

    private func finishLaunch(loginLaunch: Bool) {
        installWorkspaceObservers()
        menuBar = MenuBarController(store: .shared)
        // A restored dashboard can become main before the launch notification.
        let dashboard = NSApp.windows.first { $0.identifier?.rawValue == "dashboard" }
        if let dashboard { prepareDashboard(dashboard) }
        UsageStore.shared.dashboardIsVisible = dashboard?.isVisible == true && dashboard?.isMiniaturized == false
        UsageStore.shared.start()
        UNUserNotificationCenter.current().delegate = self
        UsageStore.shared.subscriptions.start()
        HUDController.shared.start()
        let arguments = ProcessInfo.processInfo.arguments
        let previewOffer = arguments.contains("--preview-update-offer")
        let outcome = UpdateChecker.shared.startForApplication(preview: arguments.contains("--preview-update")) {
            UpdateNoticeController.shared.present($0)
        }
        if previewOffer {
            UpdateChecker.shared.previewOffer()
        } else if let outcome {
            UpdateNoticeController.shared.present(outcome)
        }
        if navigation.pending != nil {
            startLink()
        } else if arguments.contains("--show-dashboard")
            || (!previewOffer && outcome == nil && MenuBarIconStyle.current() == .hidden && !loginLaunch) {
            showDashboard()
        }
    }
    @objc private func reopenDashboard(_ notification: Notification) { showDashboard() }

    @objc private func workspaceOpened(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.canBecomeMain, !(window is NSPanel) else { return }
        if window.identifier?.rawValue == "dashboard" {
            prepareDashboard(window)
            UsageStore.shared.dashboardIsVisible = true
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    private func prepareDashboard(_ window: NSWindow) {
        guard !(window.delegate is DashboardCloseDelegate) else { return }
        let delegate = DashboardCloseDelegate(original: window.delegate) { [weak self] window in
            UsageStore.shared.dashboardIsVisible = false
            self?.updateActivationPolicy(excluding: window)
            // Send cancellation before the close snapshot can trigger a host handoff.
            if let id = self?.childNavigationID { self?.finishLink(id, .cancelled) }
            self?.host?.send(.closed((window.contentView as? DashboardView)?.processState()))
        }
        dashboardCloseDelegate = delegate
        window.delegate = delegate
    }
    func applicationDidHide(_ notification: Notification) {
        if dashboard != nil { UsageStore.shared.dashboardIsVisible = false }
    }

    func applicationDidUnhide(_ notification: Notification) {
        guard let dashboard, dashboard.isVisible, !dashboard.isMiniaturized,
              dashboardCloseDelegate?.hiddenWindow !== dashboard else { return }
        (dashboard.contentView as? DashboardView)?.prepareForDisplay()
    }

    @objc private func dashboardMinimizationChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.identifier?.rawValue == "dashboard" else { return }
        UsageStore.shared.dashboardIsVisible = notification.name == NSWindow.didDeminiaturizeNotification
    }
    @objc private func workspaceClosed(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing.canBecomeMain, !(closing is NSPanel) else { return }
        if closing.identifier?.rawValue == "dashboard" { UsageStore.shared.dashboardIsVisible = false }
        if dashboardCloseDelegate?.hiddenWindow === closing { dashboardCloseDelegate?.hiddenWindow = nil }
        updateActivationPolicy(excluding: closing)
    }
    private func updateActivationPolicy(excluding closing: NSWindow) {
        let anotherWorkspace = NSApp.windows.contains {
            $0 !== closing && !($0 is NSPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized)
        }
        if !anotherWorkspace { NSApp.setActivationPolicy(.accessory) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard menuBar != nil else { return .terminateNow }
        if useDashboardProcess { statistics.stop() }
        UsageStore.shared.cancelStartup()
        UsageStore.shared.subscriptions.stop()
        HUDController.shared.stop()
        Task {
            await UsageStore.shared.engine.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Start the socket before NSApplication.shared. No AppKit calls are made
    // from the reader. The first press and the open can arrive during launch.
    fileprivate func startDashboardChild() {
        guard DashboardConnection.inheritedSocketIsValid else { return }
        let link = DashboardConnection(socket: .standardInput)
        let inbox = DashboardInbox()
        host = link
        pendingCommands = inbox
        startupActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Prepare statistics window")
        let engine = UsageStore.shared.engine
        Task.detached(priority: .userInitiated) { [weak self] in
            await engine.useHost(link)
            link.read({ [weak self] frame in
                if frame.first == 33 {
                    guard let message = try? JSONDecoder().decode(DashboardCommand.self, from: frame.dropFirst()) else {
                        link.disconnect()
                        return
                    }
                    if inbox.append(message) {
                        DispatchQueue.main.async { [weak self] in self?.drainHostCommands() }
                    }
                } else {
                    await engine.receiveFromHost(frame)
                }
            }, ended: { [weak self] in
                await MainActor.run {
                    self?.host = nil
                    if self?.workspaceReady == true { NSApp.terminate(nil) }
                }
            })
        }
    }

    private func drainHostCommands() {
        guard workspaceReady, !drainingCommands, let pendingCommands else { return }
        // A nested AppKit run loop must not present a partly constructed window.
        drainingCommands = true
        defer { drainingCommands = false }
        // A second press received while the view is being created is handled
        // before returning to the run loop for any background report updates.
        while let command = pendingCommands.next() { handleHost(command) }
    }

    private func handleHost(_ command: DashboardCommand) {
        switch command {
        case .prepare(let navigation, let page) where dashboard == nil:
            createDashboard(navigation: navigation, page: page)
            // Only a speculative press can benefit from drawing a hidden window.
            guard pendingCommands?.hasPresentation == false else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.dashboard, !window.isVisible,
                      self.startupActivity != nil, self.pendingCommands?.hasPresentation == false else { return }
                window.contentView?.layoutSubtreeIfNeeded()
                (window.contentView as? DashboardView)?.prepareCachedOverview()
                window.displayIfNeeded()
            }
        case .languageChanged:
            languageChanged()
        case .requestHandoff:
            let state = (dashboard?.contentView as? DashboardView)?.processState()
            let visible = dashboard?.isVisible == true && dashboard?.isMiniaturized == false && !NSApp.isHidden
            host?.send(.handoff(navigation: state, visible: visible))
        case .show, .conversation, .navigate:
            presentLocally(command)
        default: host?.disconnect()
        }
    }

    private func createDashboard(navigation: Data? = nil, page: DashboardPage? = nil) {
        let window = makeWindow(
            title: "Tokenory", identifier: "dashboard", size: .init(width: 1034, height: 907),
            minimum: .init(width: 800, height: 560))
        dashboard = window
        let view = DashboardView(store: .shared, restoring: navigation)
        if host != nil { UsageStore.shared.startDashboard(page: page) }
        window.contentView = view
        prepareDashboard(window)
    }

    func dashboardHoverChanged(_ inside: Bool) {
        if useDashboardProcess { statistics.hoverChanged(inside) }
    }

    func prepareDashboardForClick() {
        if useDashboardProcess { _ = statistics.open(nil) }
    }

    func presentLocally(_ command: DashboardCommand, activate: Bool = true) {
        if dashboard == nil {
            createDashboard(navigation: useDashboardProcess ? statistics.takeNavigation() : nil)
        }
        if let dashboard {
            if activate {
                bringForward(dashboard)
            } else {
                (dashboard.contentView as? DashboardView)?.prepareForDisplay()
                if let key = NSApp.keyWindow {
                    dashboard.order(.below, relativeTo: key.windowNumber)
                } else {
                    dashboard.orderFront(nil)
                }
            }
        }
        let view = dashboard?.contentView as? DashboardView
        if let pendingQuota {
            self.pendingQuota = nil
            if case .show = command {
                view?.openQuota(provider: pendingQuota.provider, lane: pendingQuota.lane)
            }
        }
        if case .conversation(let id) = command {
            view?.openConversation(id)
        } else if case .navigate(let id, let overview) = command {
            // Local activation now owns the deadline, including after a broken socket.
            linkTimeout?.cancel()
            linkTimeout = nil
            if overview && dashboard?.attachedSheet == nil { view?.show(.overview) }
            confirmWindow(dashboard, for: id, overview: overview)
        }
        if let startupActivity {
            // Commit the new process's first window before queued report updates
            // can delay its presentation. bringForward handles retained windows.
            CATransaction.flush()
            ProcessInfo.processInfo.endActivity(startupActivity)
            self.startupActivity = nil
        }
        host?.send(.visible)
    }

    @objc func showDashboard() {
        if useDashboardProcess && statistics.open(.show) { return }
        presentLocally(.show)
    }

    func showConversation(_ id: UsageConversation.ID?) {
        if useDashboardProcess && statistics.open(.conversation(id)) { return }
        presentLocally(.conversation(id))
    }

    func showHUDSettings() {
        showSettings()
        (preferences?.contentViewController as? SettingsView)?.show(.hud)
    }

    func showAnnualRecap(year: Int? = nil) {
        if let host { host.send(.recap(year)); return }
        AnnualRecapWindowController.shared.present(year: year)
    }

    @objc private func showAnnualRecapMenu() {
        showAnnualRecap(year: nil)
    }

    @objc private func showSubscriptionMenu() { showSubscriptions() }

    func showSubscriptions(provider: String? = nil, lane: String? = nil) {
        if let host { host.send(.subscriptions); return }
        let store = UsageStore.shared.subscriptions
        guard let id = [provider, SubscriptionMenuItem.make(store: store, now: .now)?.provider, store.selected.first]
            .compactMap({ $0 }).first(where: store.selected.contains) else {
            showSubscriptionSettings()
            return
        }
        // An experimental child can be handing its existing window back. Only
        // the host retains the selection, and no account data crosses the link.
        pendingQuota = (id, id == provider ? lane : nil)
        showDashboard()
    }

    func showSubscriptionSettings(provider: String? = nil) {
        if let host { host.send(.subscriptions); return }
        showSettings()
        (preferences?.contentViewController as? SettingsView)?.showSubscription(provider)
    }

    @objc func showSettings() {
        if let host { host.send(.settings); return }
        if preferences == nil {
            let window = makeWindow(
                title: L("settings.window"), identifier: "settings", size: .init(width: 880, height: 610),
                minimum: .init(width: 780, height: 520))
            let size = window.frame.size
            // The unified toolbar gives the system window buttons the same inset as the dashboard.
            let toolbar = NSToolbar(identifier: "Tokenory.settings")
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            window.toolbar = toolbar
            window.contentViewController = SettingsView(store: .shared)
            window.setFrame(.init(origin: window.frame.origin, size: size), display: false)
            preferences = window
        }
        if let preferences { bringForward(preferences) }
    }

    private func makeWindow(title: String, identifier: String, size: NSSize, minimum: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = title
        window.identifier = .init(identifier)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = minimum
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.center()
        window.setFrameAutosaveName("Tokenory." + identifier)
        return window
    }

    private func bringForward(_ window: NSWindow) {
        let reopening = window === dashboard && dashboardCloseDelegate?.hiddenWindow === window
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        // A confirmed reopen can request focus while the retained window resumes.
        // Single presses and drags never change application activation.
        if reopening { NSApp.activate(ignoringOtherApps: true) }
        if window === dashboard {
            (window.contentView as? DashboardView)?.prepareForDisplay()
            _ = bringDashboardForward(in: [window], includeClosed: true)
        } else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        if reopening {
            CATransaction.flush()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func languageChanged() {
        if useDashboardProcess { statistics.languageChanged() }
        installMenus()
        (dashboard?.contentView as? DashboardView)?.changeLanguage()
    }

    @objc private func update() {
        if let host { host.send(.update) } else { UpdateChecker.shared.check() }
    }

    @objc private func quitFromDashboard() { host?.send(.quit) }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let m = NSMenu(title: title)
            let item = NSMenuItem()
            item.submenu = m
            bar.addItem(item)
            return m
        }
        let main = menu("Tokenory")
        main.addItem(
            withTitle: L("appMenu.about"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        let check = main.addItem(withTitle: L("update.check"), action: #selector(update), keyEquivalent: "")
        check.target = self
        main.autoenablesItems = false
        if host == nil {
            updateSubscription = UpdateChecker.shared.$canCheckForUpdates.sink { [weak check] in check?.isEnabled = $0 }
        }
        main.addItem(.separator())
        main.addItem(withTitle: L("settings.title") + "…", action: #selector(showSettings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: L("appMenu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(
            withTitle: L("appMenu.hideOthers"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h"
        ).keyEquivalentModifierMask = [.command, .option]
        main.addItem(
            withTitle: L("appMenu.show"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        main.addItem(.separator())
        let quit = main.addItem(withTitle: L("appMenu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        if host != nil {
            quit.action = #selector(quitFromDashboard)
            quit.target = self
        }
        let file = menu(L("appMenu.file"))
        file.addItem(withTitle: L("action.open_stats"), action: #selector(showDashboard), keyEquivalent: "o").target = self
        file.addItem(withTitle: L("subscription.title"), action: #selector(showSubscriptionMenu), keyEquivalent: "").target = self
        file.addItem(
            withTitle: RecapFormat.text("年度回顾", "Annual Recap"),
            action: #selector(showAnnualRecapMenu),
            keyEquivalent: ""
        ).target = self
        file.addItem(withTitle: L("appMenu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu(L("appMenu.edit"))
        for (name, key, action) in [
            ("appMenu.undo", "z", "undo:"), ("appMenu.redo", "Z", "redo:"), ("appMenu.cut", "x", "cut:"),
            ("appMenu.copy", "c", "copy:"), ("appMenu.paste", "v", "paste:"), ("appMenu.select", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: L(name), action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let view = menu(L("appMenu.view"))
        view.addItem(withTitle: L("appMenu.enter"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.control, .command]
        let windows = menu(L("appMenu.window"))
        windows.addItem(
            withTitle: L("appMenu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: L("appMenu.zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}

@main
struct TokenoryApp {
    @MainActor static func main() {
        let delegate = AppDelegate()
        if DashboardConnection.isChild { delegate.startDashboardChild() }
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

// MARK: - External navigation

extension AppDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !DashboardConnection.isChild, navigation.confirmation == nil, urls.count == 1,
              let url = urls.first, let link = TokenoryLink(url) else { return }
        if useDashboardProcess, let previous = navigation.pending { statistics.finishedNavigation(previous.id) }
        reply(navigation.begin(link))
        startLink()
    }

    private func startLink() {
        guard let link = navigation.startIfReady(menuBar != nil) else { return }
        linkTimeout?.cancel()
        windowCheck?.cancel()
        guard let action = link.action else {
            finishLink(link.id, .unsupported)
            return
        }
        guard NSApp.modalWindow == nil else {
            finishLink(link.id, .unavailable)
            return
        }
        if action == .settings {
            showSettings()
            confirmWindow(preferences, for: link.id, overview: false)
            return
        }

        let command = DashboardCommand.navigate(link.id, overview: action == .overview)
        if useDashboardProcess && statistics.open(command) {
            // A successful socket write alone does not mean the child showed the window.
            linkTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.finishLink(link.id, .unavailable)
            }
        } else {
            presentLocally(command)
        }
    }

    private func confirmWindow(_ window: NSWindow?, for id: UUID, overview: Bool) {
        windowCheck?.cancel()
        if host != nil { childNavigationID = id }
        windowCheck = Task { [weak self, weak window] in
            // Activation and deminiaturization can finish after makeKeyAndOrderFront.
            // No observers or polling remain once the window is ready.
            for _ in 0..<50 {
                guard !Task.isCancelled, let window, window.attachedSheet == nil else { break }
                if (window.delegate as? DashboardCloseDelegate)?.hiddenWindow === window {
                    // Only windowShouldClose sets hiddenWindow. A delay is not a cancellation.
                    self?.finishLink(id, .cancelled)
                    return
                }
                if window.isVisible && window.isKeyWindow && !window.isMiniaturized && NSApp.isActive {
                    let selected = (window.contentView as? DashboardView)?.section == .overview
                    self?.finishLink(id, !overview || selected ? .shown : .unavailable)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
            if !Task.isCancelled { self?.finishLink(id, .unavailable) }
        }
    }

    func finishLink(_ id: UUID, _ result: TokenoryLink.Result) {
        if let host {
            guard childNavigationID == id else { return }
            childNavigationID = nil
            windowCheck?.cancel()
            host.send(.navigationResult(id, result))
            return
        }
        guard navigation.pending?.id == id else { return }
        if useDashboardProcess { statistics.finishedNavigation(id) }
        linkTimeout?.cancel()
        linkTimeout = nil
        reply(navigation.finish(id, result, allowConfirmation: NSApp.modalWindow == nil))
    }

    private func reply(_ url: URL?) {
        if let url {
            NSWorkspace.shared.open(url)
            return
        }
        guard let prompt = navigation.confirmation, confirmationPanel == nil else { return }
        let panel = LinkConfirmationPanel(prompt) { [weak self] accepted in
            guard let self else { return }
            confirmationPanel = nil
            if let destination = navigation.answer(prompt.id, open: accepted) {
                NSWorkspace.shared.open(destination)
            }
        }
        confirmationPanel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The menu app may have no document window to host a sheet. Keep controls
/// reachable even if the caller uses the entire URL budget for a single field.
@MainActor
final class LinkConfirmationPanel: NSPanel {
    private var decision: ((Bool) -> Void)?
    private var accepted = false

    init(_ prompt: TokenoryNavigation.Confirmation, decision: @escaping (Bool) -> Void) {
        self.decision = decision
        super.init(contentRect: NSRect(x: 0, y: 0, width: 448, height: 214),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        title = LF("link.confirm.title", prompt.scheme)

        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 16, y: 58, width: 416, height: 140)
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = false
            text.isAutomaticLinkDetectionEnabled = false
            text.textContainerInset = NSSize(width: 6, height: 8)
            text.textContainer?.lineBreakMode = .byCharWrapping
            text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            text.string = prompt.address
            text.scrollToBeginningOfDocument(nil)
        }
        contentView?.addSubview(scroll)

        let cancel = NSButton(title: L("action.cancel"), target: self, action: #selector(performClose(_:)))
        let open = NSButton(title: L("link.confirm.open"), target: self, action: #selector(accept))
        cancel.keyEquivalent = "\r"
        for (button, x) in [(cancel, 240), (open, 340)] {
            button.frame = NSRect(x: CGFloat(x), y: 12, width: 96, height: 32)
            contentView?.addSubview(button)
        }
        defaultButtonCell = cancel.cell as? NSButtonCell
        initialFirstResponder = cancel
    }

    override func cancelOperation(_ sender: Any?) { close() }

    @objc private func accept() {
        accepted = true
        close()
    }

    override func close() {
        let completion = decision
        decision = nil
        super.close()
        completion?(accepted)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.identifier.hasPrefix("subscription."),
              let provider = response.notification.request.content.userInfo["provider"] as? String else { return }
        let lane = response.notification.request.content.userInfo["lane"] as? String
        await MainActor.run { openSubscriptions(provider: provider, lane: lane) }
    }
}
