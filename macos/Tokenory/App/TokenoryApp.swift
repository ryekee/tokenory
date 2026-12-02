// [INPUT]: SwiftUI scenes and native window lifecycle events.
// [OUTPUT]: Present the retained dashboard and the resizable Settings scene.
import AppKit
import SwiftUI

/// macOS can post the midnight notification on a background queue.
@MainActor
final class SystemClockObserver: NSObject {
    private let onChange: @MainActor () -> Void

    init(center: NotificationCenter = .default,
         workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        super.init()
        center.addObserver(self, selector: #selector(clockChanged(_:)), name: .NSCalendarDayChanged, object: nil)
        center.addObserver(self, selector: #selector(clockChanged(_:)), name: .NSSystemTimeZoneDidChange, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(clockChanged(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private nonisolated func clockChanged(_ notification: Notification) {
        Task { @MainActor in onChange() }
    }
}

@MainActor
func openDashboard(using openWindow: OpenWindowAction) {
    if !bringDashboardForward(in: NSApp.windows, includeClosed: false) { openWindow(id: "dashboard") }
    if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
}

@MainActor
func bringDashboardForward(in windows: [NSWindow], includeClosed: Bool) -> Bool {
    guard let window = windows.first(where: { window in
        window.identifier?.rawValue == "dashboard" &&
            (includeClosed || window.isVisible || window.isMiniaturized ||
             (window.delegate as? DashboardCloseDelegate)?.hiddenWindow === window)
    }) else { return false }
    (window.delegate as? DashboardCloseDelegate)?.hiddenWindow = nil
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return true
}

/// Forward SwiftUI's existing delegate methods (toolbar, sizing, restoration and sheets).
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
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceOpened(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceClosed(_:)), name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dashboardMinimizationChanged(_:)), name: NSWindow.didMiniaturizeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dashboardMinimizationChanged(_:)), name: NSWindow.didDeminiaturizeNotification, object: nil)
        // A restored dashboard can become main before the launch notification.
        let dashboard = NSApp.windows.first { $0.identifier?.rawValue == "dashboard" }
        if let dashboard { prepareDashboard(dashboard) }
        UsageStore.shared.dashboardIsVisible = dashboard?.isVisible == true && dashboard?.isMiniaturized == false
        clockObserver = SystemClockObserver { UsageStore.shared.systemClockChanged() }
        UsageStore.shared.start()
        HUDController.shared.start()
        UpdateChecker.shared.start()
    }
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
        _ = bringDashboardForward(in: sender.windows, includeClosed: true)
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        HUDController.shared.stop()
        Task { await UsageStore.shared.engine.stop(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main
struct TokenoryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = UsageStore.shared
    @AppStorage("appLanguage") private var language = AppLanguage.system.rawValue
    var body: some Scene {
        MenuBarExtra { MenuBarView().environment(store).environment(\.locale, Localization.locale).tint(WorkspaceStyle.selection).focusEffectDisabled().id(language) } label: {
            Image("MenuBarIcon")
                .renderingMode(.original)
                .accessibilityLabel("Tokenory")
        }.menuBarExtraStyle(.window)
        Window("Tokenory", id: "dashboard") {
            DashboardView()
                .environment(store)
                .environment(\.locale, Localization.locale)
                .environment(\.timeZone, store.systemTimeZone)
                .focusEffectDisabled()
                .id(language)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1034, height: 907)
        .defaultLaunchBehavior(ProcessInfo.processInfo.arguments.contains("--show-dashboard") ? .presented : .suppressed)
        .commands { DashboardCommands() }
        Settings { SettingsView().environment(store).environment(\.locale, Localization.locale).tint(WorkspaceStyle.selection).focusEffectDisabled() }
            .defaultSize(width: 880, height: 610)
            .windowResizability(.contentMinSize)
    }
}

private struct DashboardCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var updates = UpdateChecker.shared
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L("update.check")) { updates.check() }
                .disabled(!updates.canCheckForUpdates)
        }
        CommandGroup(after: .newItem) {
            Button(L("action.open_stats")) { openDashboard(using: openWindow) }.keyboardShortcut("o")
        }
    }
}
