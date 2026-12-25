// [INPUT]: AppKit window controllers and native window lifecycle events.
// [OUTPUT]: Single-copy launch handoff, nonactivating upgrade feedback, dashboard access, HUD navigation to Conversations or a single thread and direct access to HUD settings.
import AppKit
import Combine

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
    private var menuBar: MenuBarController?
    private var dashboard: NSWindow?
    private var preferences: NSWindow?
    private var updateSubscription: AnyCancellable?
    private var clockObserver: SystemClockObserver?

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

    private func finishLaunch(loginLaunch: Bool) {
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
        menuBar = MenuBarController(store: .shared)
        NotificationCenter.default.addObserver(
            self, selector: #selector(languageChanged), name: .init("TokenoryLanguageChanged"), object: nil)
        // A restored dashboard can become main before the launch notification.
        let dashboard = NSApp.windows.first { $0.identifier?.rawValue == "dashboard" }
        if let dashboard { prepareDashboard(dashboard) }
        UsageStore.shared.dashboardIsVisible = dashboard?.isVisible == true && dashboard?.isMiniaturized == false
        clockObserver = SystemClockObserver { UsageStore.shared.systemClockChanged() }
        UsageStore.shared.start()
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
        if arguments.contains("--show-dashboard")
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
        }
        dashboardCloseDelegate = delegate
        window.delegate = delegate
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
        UsageStore.shared.cancelStartup()
        HUDController.shared.stop()
        Task {
            await UsageStore.shared.engine.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func showDashboard() {
        if dashboard == nil {
            let window = makeWindow(
                title: "Tokenory", identifier: "dashboard", size: .init(width: 1034, height: 907),
                minimum: .init(width: 800, height: 560))
            dashboard = window
            window.contentView = DashboardView(store: .shared)
            prepareDashboard(window)
        }
        if let dashboard { bringForward(dashboard) }
    }

    func showConversation(_ id: UsageConversation.ID?) {
        showDashboard()
        (dashboard?.contentView as? DashboardView)?.openConversation(id)
    }

    func showHUDSettings() {
        showSettings()
        (preferences?.contentViewController as? SettingsView)?.show(.hud)
    }

    func showAnnualRecap(year: Int? = nil) {
        AnnualRecapWindowController.shared.present(year: year)
    }

    @objc private func showAnnualRecapMenu() {
        showAnnualRecap(year: nil)
    }

    @objc func showSettings() {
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
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if window === dashboard {
            _ = bringDashboardForward(in: [window], includeClosed: true)
            UsageStore.shared.dashboardIsVisible = true
        } else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func languageChanged() {
        installMenus()
        (dashboard?.contentView as? DashboardView)?.changeLanguage()
    }

    @objc private func update() { UpdateChecker.shared.check() }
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
        updateSubscription = UpdateChecker.shared.$canCheckForUpdates.sink { [weak check] in check?.isEnabled = $0 }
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
        main.addItem(withTitle: L("appMenu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu(L("appMenu.file"))
        file.addItem(withTitle: L("action.open_stats"), action: #selector(showDashboard), keyEquivalent: "o").target = self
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
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
