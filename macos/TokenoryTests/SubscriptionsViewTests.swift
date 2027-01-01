// [INPUT]: A synthetic provider catalog, real AppKit windows and a bundled worker on a temporary ledger.
// [OUTPUT]: First-run restrictions at minimum width, ordered services, aligned cycles and midnight or partial menu comparisons in both languages, scoped queries and cancellation.
// [POS]: Doesn't launch provider clients, access the user's ledger, or change their language preferences.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

private actor SubscriptionTestLedger {
    private(set) var queries = [SubscriptionUsageQuery]()
    var revision: Int64 = 12
    func load(_ query: SubscriptionUsageQuery) async throws -> SubscriptionUsageReport {
        queries.append(query)
        let rows: [SubscriptionUsageReport.Total] = query.windows.enumerated().map { i, period in
            .init(fromMs: period.fromMs, toMs: period.toMs, tokens: [36_200_000, 42_750_000, 26_510_000, 31_100_000, 18_030_000][i],
                  knownEstimatedCostUsd: [82.45, 115.21, 63.52, 79.18, 41.24][i],
                  unpricedTokens: i == 4 ? 800 : 0, recordCount: 52, sourceRecordCount: 0)
        }
        return .init(ledgerRevision: revision, windows: rows)
    }
}

@MainActor
final class SubscriptionsViewTests: XCTestCase {
    private func child(_ view: NSView, id: String) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for subview in view.subviews {
            if let found = child(subview, id: id) { return found }
        }
        return nil
    }

    private func field(_ view: NSView, id: String) -> String? {
        (child(view, id: id) as? NSTextField)?.stringValue
    }

    private func show(_ root: NSView, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: .init(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.titlebarSeparatorStyle = .none
        window.contentView = root
        window.center()
        window.orderBack(nil)
        return window
    }

    private func render(_ window: NSWindow, name: String) async throws {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(75))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        var build = Bundle.main.bundleURL
        for _ in 0..<5 { build.deleteLastPathComponent() }
        guard build.lastPathComponent == ".build" else { return }
        let folder = build.appending(path: "subscriptions/window-captures")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        // Include the native sheet background behind its transparent content view.
        let surface = window.isSheet ? (view.superview ?? view) : view
        let rect = view.convert(view.bounds, to: surface)
        let rep = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: rect))
        surface.cacheDisplay(in: rect, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: name + ".png"))
    }

    private func populateHistory(_ h: SubscriptionHarness) throws {
        // Keep the same weekday and wall clock as the account sample, including across New Year.
        let now = h.source.now
        var history = SubscriptionHistory(TestSubscriptionSource.reading("codex", now: now.addingTimeInterval(-4 * 604_800), weeklyUsed: 44))
        for i in (0..<4).reversed() {
            let read = TestSubscriptionSource.reading("codex", now: now.addingTimeInterval(-Double(i) * 604_800),
                                                      weeklyUsed: [72, 93, 68, 79][i])
            _ = history.accept(read, at: read.updatedAt, canNotify: false)
        }
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(["codex": history]).write(to: h.directory.appending(path: "subscription-history.json"))
        h.defaults.set(["codex", "claude", "openai", "deepseek"], forKey: "subscriptions.tracked")
    }

    private func configuredUsage(_ h: SubscriptionHarness, store: SubscriptionStore) -> UsageStore {
        let usage = UsageStore(directory: h.directory)
        usage.subscriptions = store
        usage.connected = true
        usage.filter = UsageFilter(from: "2026-12-07", to: "2026-12-13")
        usage.dateRange = .custom
        usage.reportFilter = usage.filter
        let report = DeviceUsageSnapshot.overview(devices: ["local": OverviewDesignTests.snapshot()], filter: usage.filter)
        usage.report = report
        usage.today = LiveUsage(revision: 12, summary: report.summary, clients: report.clients)
        return usage
    }

    private func settings(_ usage: UsageStore) -> (NSWindow, SettingsView) {
        let controller = SettingsView(store: usage)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 610),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "Tokenory.subscriptions.test")
        window.contentViewController = controller
        window.center()
        window.orderBack(nil)
        controller.show(.subscriptions)
        return (window, controller)
    }

    private func locate<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
        (root as? T).map { [$0] } ?? root.subviews.flatMap { locate($0, type) }
    }

    func testQuotaExpandsInsideOverviewInBothLanguagesSizesAndAppearances() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try populateHistory(h)
        let store = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
        let usage = configuredUsage(h, store: store)
        let db = SubscriptionTestLedger()
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            store.stop()
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        store.start()
        try await h.until { store.history.count == 4 && store.refreshing.isEmpty }
        for language in ["zh-Hans", "en"] {
            var volatile = saved
            volatile["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(volatile, forName: domain)
            XCTAssertEqual(Localization.identifier, language)
            let ledger = SubscriptionLedger { try await db.load($0) }
            let dashboard = DashboardView(store: usage, defaults: h.defaults)
            dashboard.quotaLedger = ledger
            let window = show(dashboard, size: .init(width: 1034, height: 907))
            defer { window.orderOut(nil); window.contentView = nil }
            dashboard.layoutSubtreeIfNeeded()
            XCTAssertNil(child(dashboard, id: "overview-subscription"))
            XCTAssertNil(ledger.report)
            let original = try XCTUnwrap(locate(dashboard, OverviewSummaryCard.self).first)
            let header = try XCTUnwrap(child(dashboard, id: "sidebar-subscriptions") as? ActionButton)
            for decoration in header.subviews {
                let point = NSPoint(x: decoration.frame.midX, y: decoration.frame.midY)
                XCTAssertTrue(header.hitTest(header.convert(point, to: header.superview)) === header)
            }
            let provider = try XCTUnwrap(child(dashboard, id: "subscription-provider-codex") as? ActionButton)
            provider.invoke()
            dashboard.layoutSubtreeIfNeeded()
            try await h.until { ledger.report != nil }
            let view = try XCTUnwrap(child(dashboard, id: "overview-subscription") as? SubscriptionsView)
            XCTAssertEqual(dashboard.section, .overview)
            XCTAssertTrue(view.superview === original.superview)
            XCTAssertTrue(view.enclosingScrollView === original.enclosingScrollView)
            XCTAssertNil(child(dashboard, id: "subscription-menu-mode"))
            XCTAssertNil(child(dashboard, id: "subscription-alerts"))
            XCTAssertNil(window.attachedSheet)
            for dark in [true, false] {
                window.appearance = .init(named: dark ? .darkAqua : .aqua)
                for narrow in [true, false] {
                    let size = narrow ? NSSize(width: 800, height: 620) : NSSize(width: 1034, height: 907)
                    window.setContentSize(size)
                    try await render(window, name: [language, dark ? "dark" : "light", narrow ? "min" : "wide"].joined(separator: "-"))
                    for id in ["subscription-name", "subscription-remaining-title", "subscription-remaining", "subscription-countdown",
                               "subscription-budget", "subscription-forecast"] + (0..<5).flatMap({ i in (0..<4).map { "subscription-week-\(i)-\($0)" } }) {
                        let field = try XCTUnwrap(child(view, id: id) as? NSTextField, id)
                        XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, field.frame.width + 1, id)
                        XCTAssertTrue(view.bounds.contains(field.convert(field.bounds, to: view)), id)
                    }
                    let quota = try XCTUnwrap(child(view, id: "subscription-quota"))
                    let history = try XCTUnwrap(child(view, id: "subscription-history"))
                    XCTAssertFalse(history.frame.intersects(quota.frame))
                    XCTAssertGreaterThan(history.frame.minX, quota.frame.maxX)
                    XCTAssertLessThanOrEqual(view.frame.height, 256, "Keep the top of the overview in view even at minimum width.")
                    let summary = try XCTUnwrap(locate(dashboard, OverviewSummaryCard.self).first { !$0.isHidden })
                    XCTAssertEqual(summary.frame.minX, view.frame.minX)
                    XCTAssertEqual(summary.frame.maxX, view.frame.maxX)
                    XCTAssertGreaterThan(summary.frame.minY, view.frame.maxY)
                    XCTAssertEqual(locate(view, QuotaDial.self).first?.remaining, 28)
                    XCTAssertEqual(field(view, id: "subscription-remaining"), "28%")
                    XCTAssertTrue(field(view, id: "subscription-budget")?.contains("9.3") == true)
                    XCTAssertEqual(field(view, id: "subscription-week-0-1"), "72%")
                    XCTAssertEqual(field(view, id: "subscription-week-0-2"), compactTokens(36_200_000))
                    XCTAssertEqual(field(view, id: "subscription-week-0-3"), "$82.45")
                    XCTAssertEqual(field(view, id: "subscription-week-4-3"), "≥ $41.24")
                }
            }
            XCTAssertEqual(field(view, id: "subscription-period-title"), L("subscription.period"))
            let session = try XCTUnwrap(child(view, id: "subscription-lanes") as? SubscriptionLanes)
            XCTAssertEqual(session.selection, "weekly")
            try XCTUnwrap(child(session, id: "subscription-lane-session") as? ActionButton).invoke()
            XCTAssertTrue(field(view, id: "subscription-budget")?.contains("27.2") == true)
            XCTAssertEqual(field(view, id: "subscription-week-0-1"), "72%")
            XCTAssertEqual(field(view, id: "subscription-period-title"), L("subscription.weekly"))
            try await render(window, name: "short-window-" + language)
            let other = try XCTUnwrap(child(view, id: "subscription-lanes") as? SubscriptionLanes)
            XCTAssertEqual(other.frame, session.frame)
            XCTAssertEqual(other.selection, "session")
            try XCTUnwrap(child(other, id: "subscription-lane-weekly") as? ActionButton).invoke()
            let restored = try XCTUnwrap(child(view, id: "subscription-lanes") as? SubscriptionLanes)
            XCTAssertEqual(restored.selection, "weekly")
            XCTAssertEqual(field(view, id: "subscription-period-title"), L("subscription.period"))
            XCTAssertTrue(field(view, id: "subscription-budget")?.contains("9.3") == true)
            let queries = await db.queries
            XCTAssertEqual(queries.count, language == "zh-Hans" ? 1 : 2)
            XCTAssertEqual(queries.first?.clients, ["codex"])
            XCTAssertEqual(queries.first?.windows.count, 5)
            let scroll = try XCTUnwrap(view.enclosingScrollView)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: view.frame.maxY + 30))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await h.until { !view.isReading }
            XCTAssertNil(ledger.report)
            provider.invoke()
            try await h.until { view.isReading && ledger.report != nil }
            let afterReturn = await db.queries
            XCTAssertEqual(afterReturn.count, queries.count, "Scrolling back to a matching ledger revision must reuse the sample.")
            let openAI = try XCTUnwrap(child(dashboard, id: "subscription-provider-openai") as? ActionButton)
            openAI.invoke()
            XCTAssertNil(child(view, id: "subscription-quota"))
            XCTAssertNil(child(view, id: "subscription-history"))
            XCTAssertNotNil(child(view, id: "subscription-balance"))
            XCTAssertEqual(field(view, id: "subscription-balance"), "$32.18")
            let picker = try XCTUnwrap(child(view, id: "subscription-pick-tool") as? WorkspaceDropdown<String?>)
            picker.invoke()
            let options = try XCTUnwrap(picker.popup?.contentViewController?.view)
            XCTAssertNotNil(locate(options, SearchBox.self).first)
            picker.popup?.performClose(nil)
            try XCTUnwrap(child(view, id: "subscription-collapse") as? ActionButton).invoke()
            XCTAssertNil(child(dashboard, id: "overview-subscription"))
            XCTAssertNil(ledger.report)
            provider.invoke()
            try await h.until { ledger.report != nil }
            let afterReopen = await db.queries
            XCTAssertEqual(afterReopen.count, afterReturn.count, "Reopening the same period must not requery the worker.")
            provider.invoke()
            XCTAssertNil(child(dashboard, id: "overview-subscription"))
            XCTAssertEqual(usage.filter, usage.reportFilter)
        }
    }

    func testPairedLocalSourcesKeepExactMenuAndAccessibilityNames() {
        for (id, summary) in [("antigravity", "App + CLI"), ("devin", "CLI + Desktop"), ("traecn", "App + CLI")] {
            let picker = Pref.subscriptionTool(id: id, name: id, tool: nil) { _ in }
            XCTAssertEqual(picker.title.trimmingCharacters(in: .whitespaces), summary)
            let full = SubscriptionScope.local(for: id)!.clients.map(clientName).joined(separator: " + ")
            XCTAssertTrue(picker.toolTip?.contains(full) == true)
            XCTAssertEqual(picker.accessibilityValue() as? String, LF("subscription.autoTool", full))
            XCTAssertLessThanOrEqual(WorkspaceMenuLabel.width(for: summary), picker.intrinsicContentSize.width)
            XCTAssertFalse(picker.menuLabel.placeholder)
        }
    }

    func testRelatedAppAndCLINamesFitInTheSameSettingsColumn() async throws {
        let ids = ["codex", "openai", "antigravity", "copilot", "devin", "deepseek"]
        let h = try SubscriptionHarness(source: TestSubscriptionSource(ids))
        defer { h.cleanup() }
        try await h.prepare(Set(ids))
        try await h.until { h.store.history.count == ids.count }
        let (window, controller) = settings(configuredUsage(h, store: h.store))
        defer { window.close() }
        window.setContentSize(.init(width: 880, height: 610))
        window.appearance = .init(named: .darkAqua)
        try await render(window, name: "settings-combined-sources")
        let root = controller.view
        XCTAssertEqual(locate(root, SubscriptionAccountRow.self).count, ids.count)
        for id in ids {
            let source = try XCTUnwrap(child(root, id: "subscription-source-" + id) as? NSTextField)
            XCTAssertGreaterThanOrEqual(source.frame.width + 1, source.intrinsicContentSize.width, id)
            XCTAssertNil(child(root, id: "subscription-tool-" + id))
            XCTAssertNil(child(root, id: "subscription-login-" + id))
        }
        XCTAssertEqual(field(root, id: "subscription-source-antigravity"), "App + CLI")
        XCTAssertEqual(field(root, id: "subscription-source-devin"), "CLI + Desktop")
        XCTAssertEqual(field(root, id: "subscription-source-openai"), L("subscription.unmatched"))
        let antigravity = try XCTUnwrap(child(root, id: "subscription-disclosure-antigravity") as? PrefButton)
        for id in ids {
            let disclosure = try XCTUnwrap(child(root, id: "subscription-disclosure-" + id) as? PrefButton)
            disclosure.performClick(nil)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(locate(root, WorkspaceDropdown<String?>.self).count, 1)
            let tool = try XCTUnwrap(child(root, id: "subscription-tool-" + id) as? WorkspaceDropdown<String?>)
            XCTAssertLessThanOrEqual(tool.attributedTitle.size().width, tool.frame.width - 35, id)
            XCTAssertTrue(disclosure.window === window)
            XCTAssertTrue(antigravity.window === window)
            if id == "antigravity" || id == "codex" {
                try await render(window, name: "settings-expanded-" + id)
            }
        }
        controller.showSubscription(nil)
        XCTAssertTrue(locate(root, WorkspaceDropdown<String?>.self).isEmpty)
        XCTAssertNil(window.attachedSheet)
        let calls = await h.source.calls
        XCTAssertEqual(calls.count, ids.count)
    }

    func testSettingsOwnSignInScopeAlertsAndMenuMode() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex", "claude", "openai", "deepseek"])
        let usage = configuredUsage(h, store: h.store)
        let (window, controller) = settings(usage)
        let view = controller.view
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            window.close()
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        for language in ["zh-Hans", "en"] {
            var volatile = saved
            volatile["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(volatile, forName: domain)
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
            for dark in [true, false] {
                window.appearance = .init(named: dark ? .darkAqua : .aqua)
                for narrow in [true, false] {
                    window.setContentSize(narrow ? .init(width: 780, height: 520) : .init(width: 880, height: 610))
                    try await render(window, name: ["settings", language, dark ? "dark" : "light", narrow ? "min" : "wide"].joined(separator: "-"))
                    let mode = try XCTUnwrap(child(view, id: "subscription-menu-mode"))
                    XCTAssertEqual(mode.accessibilityLabel(), L("subscription.menu.title"))
                    let previews = locate(mode, PrefPreviewButton.self)
                    XCTAssertEqual(previews.count, 3)
                    for preview in previews {
                        XCTAssertEqual(preview.accessibilityRole(), .radioButton)
                        XCTAssertEqual(preview.frame.width, previews[0].frame.width, accuracy: 1)
                        let point = NSPoint(x: preview.frame.midX, y: preview.frame.midY)
                        XCTAssertTrue(preview.hitTest(point) === preview)
                    }
                    let manage = try XCTUnwrap(child(view, id: "subscription-manage"))
                    let previous = try XCTUnwrap(child(view, id: "subscription-source-codex"))
                    for id in ["codex", "claude", "openai", "deepseek"] {
                        let source = try XCTUnwrap(child(view, id: "subscription-source-" + id))
                        let disclosure = try XCTUnwrap(child(view, id: "subscription-disclosure-" + id) as? PrefButton)
                        XCTAssertEqual(disclosure.frame.height, Pref.rowHeight, accuracy: 1)
                        XCTAssertEqual(source.convert(source.bounds, to: view).maxX, previous.convert(previous.bounds, to: view).maxX, accuracy: 1)
                        XCTAssertTrue(disclosure.hitTest(.init(x: disclosure.frame.midX, y: disclosure.frame.midY)) === disclosure)
                        XCTAssertNil(child(view, id: "subscription-login-" + id))
                    }
                    let codex = try XCTUnwrap(child(view, id: "subscription-disclosure-codex") as? PrefButton)
                    codex.performClick(nil)
                    try await render(window, name: ["settings-expanded", language, dark ? "dark" : "light", narrow ? "min" : "wide"].joined(separator: "-"))
                    let tool = try XCTUnwrap(child(view, id: "subscription-tool-codex"))
                    let browser = try XCTUnwrap(child(view, id: "subscription-browser-codex"))
                    let credential = try XCTUnwrap(child(view, id: "subscription-credential-codex"))
                    XCTAssertEqual(tool.frame.width, Pref.toolMenuWidth, accuracy: 1)
                    for control in [manage, browser, credential] {
                        let button = try XCTUnwrap(control as? PrefButton)
                        XCTAssertEqual(button.frame.width, WorkspaceBezel.actionWidth(button.title), accuracy: 1)
                        XCTAssertEqual(button.frame.height, tool.frame.height, accuracy: 1)
                    }
                    XCTAssertLessThan(manage.frame.width, tool.frame.width)
                    for control in [tool, credential] {
                        XCTAssertEqual(control.convert(control.bounds, to: view).maxX, manage.convert(manage.bounds, to: view).maxX, accuracy: 1)
                    }
                    XCTAssertEqual(credential.convert(credential.bounds, to: view).minX - browser.convert(browser.bounds, to: view).maxX,
                                   Pref.controlGap, accuracy: 0.5)
                    XCTAssertNil(window.attachedSheet)
                    codex.performClick(nil)
                    XCTAssertNil(child(view, id: "subscription-tool-codex"))
                    XCTAssertTrue(codex.window === window)
                }
            }
        }
        XCTAssertNotNil(child(view, id: "subscription-alerts"))
        XCTAssertEqual(h.store.menuMode, .hidden)
        let initialNotifications = h.store.notificationsEnabled
        for mode in [SubscriptionMenuMode.risk, .always, .hidden] {
            let display = try XCTUnwrap(child(view, id: "subscription-mode-" + mode.rawValue) as? PrefPreviewButton)
            display.performClick(nil)
            XCTAssertEqual(h.store.menuMode, mode)
            try await h.until { display.selected }
            XCTAssertTrue(display.window === window)
            XCTAssertEqual(locate(view, PrefPreviewButton.self).filter(\.selected).count, 1)
            XCTAssertEqual(h.store.menuMode, mode)
            XCTAssertEqual(initialNotifications, h.store.notificationsEnabled)
            await Task.yield()
        }
        controller.showSubscription("openai")
        XCTAssertNil(child(view, id: "subscription-browser-openai"))
        XCTAssertNotNil(child(view, id: "subscription-credential-openai"))
        let popup = try XCTUnwrap(child(view, id: "subscription-tool-openai") as? WorkspaceDropdown<String?>)
        XCTAssertTrue(popup.menuLabel.placeholder)
        popup.invoke()
        let options = try XCTUnwrap(popup.popup?.contentViewController?.view)
        let search = try XCTUnwrap(locate(options, SearchBox.self).first)
        search.didChange("Pi")
        let item = try XCTUnwrap(locate(options, ChoiceRow.self).first { $0.title == clientName("pi") })
        item.invoke()
        try await h.until { h.store.scope("openai")?.clients == ["pi"] }
        XCTAssertTrue(popup.window === window)
        XCTAssertFalse(popup.menuLabel.placeholder)
        controller.showSubscription(nil)
        XCTAssertNil(child(view, id: "subscription-tool-openai"))
        try await h.until { self.field(view, id: "subscription-source-openai") == clientName("pi") }
    }

    func testLongProviderListKeepsNavigationAndBothSettingColumnsFixed() async throws {
        let ids = ["claude"] + (1...19).map { "provider-\($0)" } + ["codex"]
        func visibleHeight(_ view: NSView) throws -> CGFloat {
            let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
            let frame = view.convert(view.bounds, to: clip)
            return frame.intersection(clip.bounds).height
        }
        let h = try SubscriptionHarness(source: TestSubscriptionSource(ids))
        defer { h.cleanup() }
        await h.source.reject(["codex"])
        try await h.prepare(Set(ids))
        try await h.until { h.store.failed.contains("codex") }
        let usage = configuredUsage(h, store: h.store)
        let (window, controller) = settings(usage)
        defer { window.close() }
        window.setContentSize(.init(width: 780, height: 520))
        controller.showSubscription("codex")
        let root = controller.view
        let row = try XCTUnwrap(child(root, id: "subscription-account-codex"))
        try await render(window, name: "settings-failed-account")
        XCTAssertEqual(try visibleHeight(row), row.bounds.height, accuracy: 1)
        let first = try XCTUnwrap(child(root, id: "subscription-account-claude"))
        XCTAssertEqual(try visibleHeight(first), 0)
        for prefix in ["subscription-tool-", "subscription-login-"] {
            XCTAssertNil(child(root, id: prefix + "claude"))
            XCTAssertNotNil(child(root, id: prefix + "codex"))
        }
        let retry = try XCTUnwrap(child(root, id: "subscription-retry-codex") as? PrefButton)
        let tool = try XCTUnwrap(child(root, id: "subscription-tool-codex"))
        await h.source.reject([])
        retry.performClick(nil)
        try await h.until { self.child(root, id: "subscription-retry-codex") == nil && !h.store.failed.contains("codex") }
        XCTAssertTrue(row.window === window)
        XCTAssertTrue(child(root, id: "subscription-tool-codex") === tool)
        XCTAssertNotNil(child(root, id: "subscription-credential-codex"))
        controller.showSubscription(nil)
        XCTAssertEqual(try visibleHeight(first), first.bounds.height, accuracy: 1)
        let sidebar = SubscriptionSidebar(frame: .init(x: 0, y: 0, width: 150, height: 180))
        let holder = show(sidebar, size: sidebar.bounds.size)
        defer { holder.orderOut(nil) }
        sidebar.update(from: h.store, now: .now)
        sidebar.layoutSubtreeIfNeeded()
        let header = try XCTUnwrap(child(sidebar, id: "sidebar-subscriptions"))
        let original = header.frame
        let last = try XCTUnwrap(child(sidebar, id: "subscription-provider-codex"))
        XCTAssertEqual(try visibleHeight(last), 0)
        sidebar.select("codex")
        XCTAssertEqual(header.frame, original)
        XCTAssertEqual(try visibleHeight(last), last.bounds.height, accuracy: 1)
        let order = ["codex"] + ids.dropLast()
        let baselineCalls = await h.source.calls
        h.store.trackOrdered(order)
        sidebar.update(from: h.store, now: .now)
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertEqual(header.frame, original)
        XCTAssertEqual(last.frame.minY, 0)
        XCTAssertEqual(try visibleHeight(last), last.bounds.height, accuracy: 1)
        XCTAssertTrue(last === child(sidebar, id: "subscription-provider-codex"))
        try await h.until {
            let rows = self.locate(root, SubscriptionAccountRow.self)
            return rows.first?.accessibilityIdentifier() == "subscription-account-codex"
        }
        let updatedCalls = await h.source.calls
        XCTAssertEqual(updatedCalls, baselineCalls)
    }

    func testCatalogRetryReturnsToInlineChoicesWithoutStartingCollection() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        await h.source.catalogUnavailable(true)
        let usage = configuredUsage(h, store: h.store)
        let (window, controller) = settings(usage)
        let view = controller.view
        defer { window.close() }
        try await h.until { self.child(view, id: "subscription-retry-catalog") != nil }
        XCTAssertNil(child(view, id: "subscription-choose"))
        let retry = try XCTUnwrap(child(view, id: "subscription-retry-catalog") as? PrefButton)
        await h.source.catalogUnavailable(false)
        retry.performClick(nil)
        try await h.until { self.child(view, id: "subscription-choose") != nil }
        XCTAssertNil(child(view, id: "subscription-retry-catalog"))
        XCTAssertNil(window.attachedSheet)
        let calls = await h.source.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testExpiredShortWindowCannotWarnAlongsideTheCurrentWeek() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let now = h.source.now
        let healthy = try XCTUnwrap(TestSubscriptionSource.reading("claude", now: now).featured)
        let expired = SubscriptionWindow(id: "expired", title: nil, usedPercent: 100, windowMinutes: 300,
                                         resetsAt: now.addingTimeInterval(-3), isRolling: false)
        await h.source.use(.init(provider: "claude", accountKey: "trial", updatedAt: now, windows: [healthy, expired],
                                 metrics: [], isEstimated: false, isStale: false))
        try await h.prepare(["claude"])
        let usage = UsageStore(directory: h.directory)
        usage.connected = true
        let db = SubscriptionTestLedger()
        let ledger = SubscriptionLedger { try await db.load($0) }
        let view = SubscriptionsView(usage: usage, store: h.store, ledger: ledger)
        let window = show(view, size: NSSize(width: 740, height: 560))
        defer { view.setVisible(false); window.orderOut(nil) }
        view.setVisible(true)
        try await h.until { self.child(view, id: "subscription-lanes") != nil && ledger.report != nil }
        try await render(window, name: "quota-healthy")
        let row = try XCTUnwrap(child(view, id: "subscription-lane-expired") as? ActionButton)
        XCTAssertTrue(row.toolTip?.contains(L("subscription.stale")) == true)
        let active = try XCTUnwrap(SubscriptionMenuItem.make(store: h.store, now: .now))
        XCTAssertFalse(active.warning)
        XCTAssertNotNil(child(view, id: "subscription-budget"))
        row.invoke()
        try await h.until { self.child(view, id: "subscription-budget") == nil }
        XCTAssertNil(SubscriptionMenuItem.make(store: h.store, now: now.addingTimeInterval(2701)))
    }

    func testFirstRunNamesRestrictionsAndActionsFitTheNarrowSettingsWindow() async throws {
        let google = SubscriptionProvider(provider: "googledeveloper", displayName: "Google Developer Program",
                                          enabled: true, supportsBrowserLogin: true, supportsWebSource: true)
        let moonshot = SubscriptionProvider(provider: "moonshot", displayName: "Moonshot / Kimi Open Platform",
                                            enabled: true, supportsAPIKey: true)
        let catalog = try await TestSubscriptionSource().catalog() + [google, moonshot]
        let h = try SubscriptionHarness(source: TestSubscriptionSource(catalog: catalog))
        defer { h.cleanup() }
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        let usage = configuredUsage(h, store: h.store)
        for language in ["zh-Hans", "en"] {
            var arguments = saved
            arguments["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(arguments, forName: domain)
            let (window, controller) = settings(usage)
            defer { window.close() }
            window.setContentSize(.init(width: 780, height: 520))
            window.appearance = .init(named: language == "en" ? .aqua : .darkAqua)
            let root = controller.view
            try await h.until { self.child(root, id: "subscription-choose") != nil }
            try await render(window, name: "first-use-\(language)-min")
            for id in ["codex", "claude", "openai", "deepseek", "doubao", "azureopenai", "bedrock"] {
                let row = try XCTUnwrap(child(root, id: "subscription-choice-" + id), id)
                let labels = row.subviews.compactMap { $0 as? NSTextField }
                XCTAssertEqual(labels.count, ["doubao", "azureopenai", "bedrock"].contains(id) ? 2 : 1, id)
                for label in labels {
                    XCTAssertGreaterThanOrEqual(label.alignmentRect(forFrame: label.frame).width,
                                                label.intrinsicContentSize.width, label.stringValue)
                }
            }
            for item in [moonshot, google] {
                let row = try XCTUnwrap(child(root, id: "subscription-choice-" + item.provider))
                let label = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first)
                XCTAssertEqual(label.stringValue, item.displayName)
                XCTAssertTrue(row.bounds.contains(label.frame))
                let width = label.alignmentRect(forFrame: label.frame).width
                let height = (item.displayName as NSString).boundingRect(
                    with: .init(width: width, height: 500), options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: WorkspaceType.row]).height
                XCTAssertLessThanOrEqual(ceil(height), label.bounds.height + 1, item.displayName)
                if item == moonshot { XCTAssertGreaterThan(label.bounds.height, 18) }
                let mark = try XCTUnwrap(row.subviews.compactMap { $0 as? DesktopLineSymbol }.first)
                XCTAssertFalse(label.frame.intersects(mark.frame))
                let measured = try XCTUnwrap(label.cell?.cellSize(forBounds: label.bounds))
                XCTAssertEqual(label.frame.width, ceil(measured.width), accuracy: 1, item.displayName)
            }
            let start = try XCTUnwrap(child(root, id: "subscription-choose") as? ActionButton)
            let actions = try XCTUnwrap(start.superview).subviews.compactMap { $0 as? ActionButton }
            XCTAssertEqual(actions.count, 3)
            for button in actions {
                XCTAssertGreaterThanOrEqual(button.frame.width, button.intrinsicContentSize.width, button.title)
                XCTAssertTrue(root.bounds.contains(button.convert(button.bounds, to: root)), button.title)
            }
            SubscriptionSetup.browser(in: window, provider: google, store: h.store)
            let sheet = try XCTUnwrap(window.attachedSheet)
            defer { window.endSheet(sheet) }
            try await render(sheet, name: "browser-title-" + language)
            let confirmation = LF("subscription.browserConfirm", google.displayName)
            let title = try XCTUnwrap(locate(try XCTUnwrap(sheet.contentView), NSTextField.self).first {
                $0.stringValue == confirmation
            })
            XCTAssertEqual(title.font, WorkspaceType.sheetTitle)
            if language == "en" { XCTAssertGreaterThan(title.bounds.height, 30) }
            XCTAssertTrue(h.store.selected.isEmpty)
        }
    }

    func testEmptyFirstRunAndManualOnlyProviders() async throws {
        let collector = SubscriptionClient(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let catalog = try await collector.builtinProviders()
        XCTAssertEqual(catalog.count, 120)
        XCTAssertEqual(Set(catalog.map(\.provider)).count, catalog.count)
        let h = try SubscriptionHarness(source: TestSubscriptionSource(catalog: catalog))
        defer { h.cleanup() }
        let usage = UsageStore(directory: h.directory)
        usage.connected = true
        let db = SubscriptionTestLedger()
        let ledger = SubscriptionLedger { try await db.load($0) }
        usage.subscriptions = h.store
        let (window, controller) = settings(usage)
        let view = controller.view
        let panel = SubscriptionsView(usage: usage, store: h.store, ledger: ledger)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            panel.setVisible(false)
            window.close()
        }
        try await h.until { self.child(view, id: "subscription-choose") != nil }
        try await render(window, name: "first-use")
        var button = try XCTUnwrap(child(view, id: "subscription-choose") as? ActionButton)
        XCTAssertFalse(button.isEnabled)
        let search = try XCTUnwrap(child(view, id: "subscription-search") as? SearchBox)
        for (id, key) in [("doubao", "ark"), ("azureopenai", "local"), ("bedrock", "paid")] {
            search.stringValue = id
            search.didChange(id)
            view.layoutSubtreeIfNeeded()
            let option = try XCTUnwrap(child(view, id: "subscription-choice-" + id) as? ActionButton)
            let hint = L("subscription.setup." + key)
            XCTAssertTrue(option.toolTip?.contains(hint) == true)
            let caption = try XCTUnwrap(option.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == hint })
            XCTAssertLessThanOrEqual(caption.intrinsicContentSize.width, caption.frame.width)
            if id == "doubao" { continue }
            option.invoke()
            XCTAssertTrue(button.isEnabled)
            XCTAssertEqual(h.store.selected, [])
        }
        let selectedOnly = try XCTUnwrap(child(view, id: "subscription-only-selected") as? NSButton)
        selectedOnly.performClick(nil)
        controller.show(.hud)
        controller.show(.subscriptions)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual((child(view, id: "subscription-search") as? SearchBox)?.stringValue, "bedrock")
        XCTAssertEqual((child(view, id: "subscription-only-selected") as? NSButton)?.state, .on)
        XCTAssertTrue(h.store.selected.isEmpty)
        XCTAssertNil(child(view, id: "subscription-menu-mode"))
        window.setContentSize(NSSize(width: 780, height: 520))
        try await render(window, name: "first-use-filtered")
        button = try XCTUnwrap(child(view, id: "subscription-choose") as? ActionButton)
        XCTAssertTrue(button.isEnabled)
        button.invoke()
        try await h.until { self.child(view, id: "subscription-choose") == nil }
        XCTAssertEqual(Set(h.store.selected), ["azureopenai", "bedrock"])
        let manager = try XCTUnwrap(child(view, id: "subscription-manage") as? PrefButton)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(manager.window === window)
        manager.performClick(nil)
        try await h.until { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await render(sheet, name: "manage")
        window.endSheet(sheet)
        try await h.until { window.attachedSheet == nil }
        let host = show(panel, size: .init(width: 740, height: 520))
        defer { host.close() }
        host.contentView?.layoutSubtreeIfNeeded()
        panel.setVisible(true, provider: "azureopenai")
        try await h.until { self.field(panel, id: "subscription-week-0-3") == "$82.45" }
        XCTAssertNil(child(panel, id: "subscription-week-0-1"))
        let queries = await db.queries
        XCTAssertTrue(queries.last?.providers.contains("azure-openai") == true)
        panel.setVisible(true, provider: "bedrock")
        let manual = try XCTUnwrap(child(panel, id: "subscription-refresh") as? ActionButton)
        manual.invoke()
        let confirm = try XCTUnwrap(host.attachedSheet)
        host.endSheet(confirm, returnCode: .alertSecondButtonReturn)
        try await h.until { host.attachedSheet == nil }
        let reads = await h.source.calls
        let paid = await h.source.paidRequests
        XCTAssertTrue(reads.isEmpty)
        XCTAssertTrue(paid.isEmpty)
    }

    func testFailedRefreshSwitchesToCurrentLocalPeriodsAndSuppressesPacingUntilRecovery() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let usage = UsageStore(directory: h.directory)
        usage.connected = true
        let db = SubscriptionTestLedger()
        let view = SubscriptionsView(usage: usage, store: h.store, ledger: SubscriptionLedger { try await db.load($0) })
        let window = show(view, size: NSSize(width: 740, height: 520))
        defer { view.setVisible(false); window.orderOut(nil) }
        try await h.prepare(["codex"])
        view.setVisible(true)
        try await h.until { self.field(view, id: "subscription-week-0-1") == "72%" }
        await h.source.reject(["codex"])
        h.store.refresh("codex")
        try await h.until {
            h.store.failed.contains("codex") && self.child(view, id: "subscription-week-0-1") == nil
                && self.field(view, id: "subscription-week-0-3") == "$82.45"
        }
        XCTAssertNotNil(child(view, id: "subscription-quota"))
        XCTAssertNil(child(view, id: "subscription-budget"))
        var opened = false
        view.onSettings = { opened = true }
        try XCTUnwrap(child(view, id: "subscription-recover-login") as? PrefButton).performClick(nil)
        XCTAssertTrue(opened)
        try await render(window, name: "quota-connection")
        let query = await db.queries.last
        let range = try XCTUnwrap(query?.windows.first)
        XCTAssertEqual(range.toMs - range.fromMs, 604_800_000)
        XCTAssertLessThan(abs(Date().timeIntervalSince1970 * 1_000 - Double(range.toMs)), 65_000)
        await h.source.reject([])
        h.store.refresh("codex")
        try await h.until { self.field(view, id: "subscription-week-0-1") == "72%" }
        XCTAssertNotNil(child(view, id: "subscription-budget"))
        XCTAssertNil(child(view, id: "subscription-recover-login"))
    }

    func testSeveralCyclesOnOneDayShowDifferentStartTimesInTheSameColumn() {
        let day = Localization.reportingCalendar.startOfDay(for: Date())
        let earlier = SubscriptionPeriods.Period(start: day.addingTimeInterval(9 * 3_600),
                                                end: day.addingTimeInterval(13 * 3_600), usedPercent: 94, observedAt: nil)
        let current = SubscriptionPeriods.Period(start: earlier.end, end: day.addingTimeInterval(18 * 3_600),
                                                usedPercent: 22, observedAt: nil)
        for narrow in [true, false] {
            XCTAssertTrue(SubscriptionText.period(earlier, narrow: narrow).hasSuffix("09:00"))
            XCTAssertTrue(SubscriptionText.period(current, narrow: narrow).hasSuffix("13:00"))
        }
    }

    func testSelectorKeepsOneGeometryForDifferentProvidersAndIrregularCycles() async throws {
        let sampleTime = Date()
        let deadline = sampleTime.addingTimeInterval(3 * 86_400)
        let early = sampleTime.addingTimeInterval(-1_800)
        let db = SubscriptionTestLedger()
        func window(_ id: String, _ used: Double, _ group: SubscriptionModelGroup? = nil, short: Bool = false) -> SubscriptionWindow {
            .init(id: id, title: nil, usedPercent: used, windowMinutes: short ? 300 : 10_080,
                  resetsAt: short ? sampleTime.addingTimeInterval(3_600) : deadline, isRolling: false, modelGroup: group)
        }
        let weekly = window("week", 8)
        let families = [window("claude", 8, .claudeGpt), window("gemini", 24, .gemini)]
        let four = families + [window("claude5", 35, .claudeGpt, short: true), window("gemini5", 19, .gemini, short: true)]
        let variants = [
            ("single", "codex", "Codex", [weekly]),
            ("pair", "codex", "Codex", [weekly, window("session", 33, short: true)]),
            ("models", "antigravity", "Antigravity", families),
            ("mixed", "antigravity", "Antigravity", four)
        ]
        let defaults = UserDefaults.standard
        let oldLanguage = defaults.object(forKey: "appLanguage")
        defer { defaults.set(oldLanguage, forKey: "appLanguage") }
        for language in ["zh-Hans", "en"] {
            defaults.set(language, forKey: "appLanguage")
            for width: CGFloat in [510, 812] {
                let root = TopView(frame: .zero)
                let host = show(root, size: .init(width: width, height: 245))
                defer { host.orderOut(nil); host.contentView = nil }
                host.appearance = .init(named: language == "zh-Hans" ? .darkAqua : .aqua)
                let card = SubscriptionDocument(frame: .zero)
                root.addSubview(card)
                var reference: [NSRect]?
                for (name, id, title, options) in variants {
                    let group = options[0].modelGroup
                    func reading(_ date: Date, _ lanes: [SubscriptionWindow]) -> SubscriptionReading {
                        .init(provider: id, accountKey: "one", updatedAt: date, windows: lanes,
                              metrics: [], isEstimated: false, isStale: false)
                    }
                    var history = SubscriptionHistory(reading(early.addingTimeInterval(-3_600),
                                                               [window(options[0].id, 81, group)]))
                    var first = reading(early, [window(options[0].id, 2, group)])
                    if id == "codex" { first.redeemedResets = [early.addingTimeInterval(-1_800)] }
                    _ = history.accept(first, at: early, canNotify: false)
                    _ = history.accept(reading(sampleTime, options), at: sampleTime, canNotify: false)
                    let lane = try XCTUnwrap(history.latest.windows.first)
                    let periods = SubscriptionPeriods(history: history, window: lane)
                    let scope = try XCTUnwrap(SubscriptionScope.local(for: id))
                    let query = try XCTUnwrap(periods.query(for: scope))
                    let report = try await db.load(query)
                    let state = SubscriptionDetailState(
                        service: .init(provider: id, displayName: title, enabled: true), sample: history.latest,
                        lane: lane, periods: periods, scope: scope, customTool: nil, report: report,
                        ledgerFailed: false, pending: false, failed: false, loginFailed: false, loginInProgress: false,
                        catalogFailed: false, archiveFailed: false, minute: 0)
                    card.populate(state, width: width)
                    try await render(host, name: "cycles-\(name)-\(language)-\(Int(width))")
                    let selector = try XCTUnwrap(child(card, id: "subscription-lanes") as? SubscriptionLanes)
                    let reset = try XCTUnwrap(child(card, id: "subscription-countdown") as? NSTextField)
                    let table = try XCTUnwrap(child(card, id: "subscription-history"))
                    let frames = [selector.frame, reset.frame, table.frame]
                    if let reference { XCTAssertEqual(reference, frames) } else { reference = frames }
                    XCTAssertEqual(card.frame.height, 245)
                    XCTAssertLessThanOrEqual(reset.intrinsicContentSize.width, reset.bounds.width + 1, reset.stringValue)
                    XCTAssertFalse(selector.frame.intersects(reset.frame))
                    let active = try XCTUnwrap(child(selector, id: "subscription-lane-" + lane.id) as? ActionButton)
                    XCTAssertTrue(active.isAccessibilitySelected())
                    for button in selector.subviews.compactMap({ $0 as? ActionButton }) {
                        XCTAssertTrue(selector.bounds.contains(button.frame))
                        XCTAssertLessThanOrEqual(OVText.width(button.title, font: try XCTUnwrap(button.font)) + 4,
                                                 button.bounds.width, "\(name) \(button.title) \(language) \(width)")
                    }
                    if options.count == 2 {
                        XCTAssertNotNil(child(selector, id: "subscription-lane-" + options[1].id))
                    } else if options.count == 4 {
                        let more = try XCTUnwrap(child(selector, id: "subscription-other-lanes") as? ActionButton)
                        if width == 510 {
                            more.invoke()
                            let popup = try XCTUnwrap(more.popup?.contentViewController?.view)
                            popup.layoutSubtreeIfNeeded()
                            let choices = locate(popup, ChoiceRow.self)
                            XCTAssertEqual(choices.count, 4)
                            XCTAssertTrue(choices.allSatisfy { $0.toolTip?.isEmpty == false })
                            more.popup?.performClose(nil)
                        }
                    }
                    for i in 0..<5 {
                        let date = try XCTUnwrap(child(card, id: "subscription-week-\(i)-0") as? NSTextField)
                        XCTAssertLessThanOrEqual(date.intrinsicContentSize.width, date.bounds.width, date.stringValue)
                        XCTAssertEqual(date.stringValue.contains("≈"), i < 2 && id != "codex")
                        XCTAssertEqual(date.frame.minX, 0)
                    }
                    XCTAssertEqual(field(card, id: "subscription-week-1-1"), "81%")
                }
            }
        }
    }

    func testChangingBetweenNamedPoolsReusesOnlyMatchingRevisionsAndModels() async throws {
        let h = try SubscriptionHarness(source: TestSubscriptionSource(["antigravity"]))
        defer { h.cleanup() }
        let at = h.source.now
        let end = at.addingTimeInterval(3 * 86_400)
        let windows = [
            SubscriptionWindow(id: "first", title: "Gemini weekly", usedPercent: 33, windowMinutes: 10_080,
                               resetsAt: end, isRolling: false, modelGroup: .gemini),
            SubscriptionWindow(id: "second", title: "Claude/GPT weekly", usedPercent: 78, windowMinutes: 10_080,
                               resetsAt: end, isRolling: false, modelGroup: .claudeGpt),
        ]
        await h.source.use(.init(provider: "antigravity", accountKey: nil, updatedAt: at, windows: windows,
                                 metrics: [], isEstimated: false, isStale: false))
        try await h.prepare(["antigravity"])
        let usage = UsageStore(directory: h.directory)
        usage.connected = true
        let db = SubscriptionTestLedger()
        let summary = UsageSummary(tokens: 0, tokenBreakdown: .init(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: nil, unpricedTokens: 0, costStatus: "none", recordCount: 0,
                                   activeDays: 0, partialDays: 0, requests: 0)
        usage.today = LiveUsage(revision: 12, summary: summary, clients: [])
        let ledger = SubscriptionLedger { try await db.load($0) }
        let view = SubscriptionsView(usage: usage, store: h.store, ledger: ledger)
        let window = show(view, size: NSSize(width: 740, height: 520))
        defer { view.setVisible(false); window.orderOut(nil) }
        view.setVisible(true)
        try await h.until { ledger.report != nil }
        XCTAssertEqual(field(view, id: "subscription-week-0-1"), "78%")
        let initialMinute = Int(Date().timeIntervalSince1970 / 60)
        let original = try XCTUnwrap(child(view, id: "subscription-history"))
        try await render(window, name: "model-quotas")
        let status = try XCTUnwrap(child(view, id: "subscription-lanes") as? SubscriptionLanes)
        XCTAssertEqual(status.selection, "second")
        XCTAssertTrue((child(status, id: "subscription-lane-second") as? NSButton)?.title.contains("Claude / GPT") == true)
        view.setVisible(true, provider: "antigravity", lane: "first")
        XCTAssertNil(ledger.report)
        try await h.until { ledger.report != nil }
        XCTAssertEqual(field(view, id: "subscription-week-0-1"), "33%")
        var times = [Double]()
        for i in 0..<20 {
            let start = CFAbsoluteTimeGetCurrent()
            view.setVisible(true, provider: "antigravity", lane: i.isMultiple(of: 2) ? "second" : "first")
            view.layoutSubtreeIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            XCTAssertNotNil(ledger.report)
            XCTAssertEqual(field(view, id: "subscription-week-0-1"), i.isMultiple(of: 2) ? "78%" : "33%")
        }
        let queries = await db.queries
        XCTAssertEqual(queries.map(\.modelGroup), [.claudeGpt, .gemini])
        print("Subscription switch, 20 cached layouts, ms median/P95:", times.sorted()[9], times.sorted()[18])
        view.setVisible(true, provider: "antigravity", lane: "second")
        if Int(Date().timeIntervalSince1970 / 60) == initialMinute {
            XCTAssertTrue(original === child(view, id: "subscription-history"))
        }
        window.setContentSize(NSSize(width: 920, height: 680))
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(original === child(view, id: "subscription-history"))
        XCTAssertEqual(field(view, id: "subscription-week-0-1"), "78%")
    }

    func testBundledWorkerReturnsEveryRequestedModelWindowOnAnEmptyLedger() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let home = directory.appending(path: "empty-home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try JSONEncoder().encode(["homeDir": home.path]).write(to: directory.appending(path: "settings.json"))
        let engine = UsageStore(directory: directory).engine
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try await engine.start()
        let scope = SubscriptionScope(clients: ["codex"], providers: ["openai"], modelGroup: .spark)
        let query = try XCTUnwrap(SubscriptionPeriods(localAt: .now).query(for: scope))
        let result = try await engine.request("subscriptionUsage", payload: .encode(query), as: SubscriptionUsageReport.self)
        XCTAssertTrue(result.matches(query))
        XCTAssertEqual(result.windows.count, 5)
        XCTAssertTrue(result.windows.allSatisfy { $0.recordCount == 0 && $0.tokens == 0 && $0.knownEstimatedCostUsd == nil })
    }

    func testDifferentScopeCannotReuseLiveOrLateLedgerResults() async throws {
        let source = SubscriptionTestLedger()
        let ledger = SubscriptionLedger { query in
            if query.clients == ["codex"] { try? await Task.sleep(for: .milliseconds(100)) }
            return try await source.load(query)
        }
        let periods = SubscriptionPeriods(localAt: Date())
        let first = try XCTUnwrap(periods.query(for: XCTUnwrap(SubscriptionScope.local(for: "codex"))))
        let next = try XCTUnwrap(periods.query(for: XCTUnwrap(SubscriptionScope.local(for: "claude"))))
        ledger.show(first, revision: 12)
        await Task.yield()
        ledger.show(next, revision: 12)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(ledger.report?.windows.first?.knownEstimatedCostUsd, 82.45)
        ledger.pause()
        ledger.show(next, revision: 12)
        XCTAssertNotNil(ledger.report)
        ledger.show(first, revision: 12)
        XCTAssertNil(ledger.report)
        ledger.pause()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(ledger.report)
        XCTAssertFalse(ledger.failed)
    }

    func testDashboardReadsTheHostsQuotaWithoutStartingAnotherRequest() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex", "claude"])
        try await h.until { h.store.refreshing.isEmpty && h.store.history.count == 2 }
        let initial = await h.source.calls
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        for (language, dark, width) in [("en", true, 160), ("zh-Hans", false, 204)] {
            var temporary = saved
            temporary["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(temporary, forName: domain)
            h.defaults.set(width, forKey: "dashboard.sidebarWidth")
            let usage = UsageStore(directory: h.directory)
            usage.connected = true
            usage.subscriptions = h.store
            usage.filter = UsageFilter(from: "2026-12-07", to: "2026-12-13")
            usage.dateRange = .custom
            usage.reportFilter = usage.filter
            usage.report = DeviceUsageSnapshot.overview(devices: ["local": OverviewDesignTests.snapshot()], filter: usage.filter)
            let dashboard = DashboardView(store: usage, defaults: h.defaults)
            let window = show(dashboard, size: width == 160 ? .init(width: 800, height: 620) : .init(width: 1034, height: 907))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            defer { usage.dashboardIsVisible = false; window.orderOut(nil); window.contentView = nil }
            try await render(window, name: "dashboard-" + language)
            for id in ["sidebar-recap-text", "sidebar-status-text"] {
                let text = try XCTUnwrap(child(dashboard, id: id) as? NSTextField)
                XCTAssertFalse(text.stringValue.isEmpty, id)
                XCTAssertLessThanOrEqual(text.intrinsicContentSize.width, text.frame.width + 1, id)
            }
            let amount = try XCTUnwrap(child(dashboard, id: "subscription-status-codex") as? NSTextField)
            XCTAssertFalse(amount.isHidden)
            XCTAssertEqual(amount.stringValue, "28%")
            XCTAssertLessThanOrEqual(amount.intrinsicContentSize.width, amount.frame.width + 1)
            let button = try XCTUnwrap(child(dashboard, id: "subscription-provider-codex") as? ActionButton)
            XCTAssertTrue(button.toolTip?.contains("Codex") == true)
            XCTAssertTrue(button.toolTip?.contains("28%") == true)
            XCTAssertEqual(locate(dashboard, QuotaDial.self).count, 2)
            XCTAssertNil(child(dashboard, id: "overview-subscription"))
            if language == "zh-Hans" {
                h.store.track([])
                try await h.until { self.child(dashboard, id: "subscription-provider-codex") == nil }
                dashboard.layoutSubtreeIfNeeded()
                XCTAssertNotNil(child(dashboard, id: "sidebar-subscriptions"))
                XCTAssertTrue(locate(dashboard, QuotaDial.self).isEmpty)
            }
        }
        let after = await h.source.calls
        XCTAssertEqual(initial, after)
    }

    func testMenuDoesNotInitiateAnUnstartedAccountSession() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        h.defaults.set(["codex"], forKey: "subscriptions.tracked")
        let isolated = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
        defer { isolated.stop() }
        let usage = UsageStore(directory: h.directory)
        usage.subscriptions = isolated
        let menu = MenuBarView(store: usage)
        menu.beginPresentation()
        defer { menu.endPresentation() }
        menu.refresh()
        XCTAssertFalse(isolated.loadingCatalog)
        XCTAssertTrue(isolated.catalog.isEmpty)
        let count = await h.source.inventoryCalls
        XCTAssertEqual(count, 0)
        isolated.start()
        try await h.until { isolated.history["codex"] != nil }
        let requests = await h.source.calls
        XCTAssertEqual(requests, ["codex"])
    }

    func testBalancesSpendingAndExhaustionHaveDistinctMenuAndOverviewReadings() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let now = h.source.now
        let spend = SubscriptionMetric(label: "subscription.metric.spend", value: "$14.21")
        let balance = SubscriptionMetric(label: "subscription.metric.balance", value: "$32.18")
        await h.source.use(.init(provider: "openai", accountKey: "trial", updatedAt: now, windows: [],
                                 metrics: [spend, balance], isEstimated: false, isStale: false))
        await h.source.use(.init(provider: "deepseek", accountKey: "trial", updatedAt: now, windows: [],
                                 metrics: [spend], isEstimated: false, isStale: false))
        let exhaustedReading = TestSubscriptionSource.reading("codex", now: now, weeklyUsed: 100)
        let addOns = [SubscriptionMetric(label: "subscription.metric.credits", value: "0"),
                      SubscriptionMetric(label: "subscription.metric.resets", value: "0")]
        await h.source.use(.init(provider: "codex", accountKey: exhaustedReading.accountKey, updatedAt: now,
                                 windows: exhaustedReading.windows, metrics: addOns, isEstimated: false, isStale: false))
        try await h.prepare(["openai", "deepseek", "codex"])
        try await h.until { h.store.history.count == 3 }
        XCTAssertNil(SubscriptionMenuItem.make(store: h.store, now: now, provider: "deepseek"))
        let exhausted = try XCTUnwrap(SubscriptionMenuItem.make(store: h.store, now: now))
        XCTAssertTrue(exhausted.warning)
        XCTAssertEqual(exhausted.compactValue, "0%")
        let available = try XCTUnwrap(SubscriptionMenuItem.make(store: h.store, now: now, provider: "openai"))
        XCTAssertEqual(available.value, "$32.18")
        let face = MenuQuotaFace(item: available)
        XCTAssertEqual(face.readout.string, "$32.18")
        XCTAssertTrue(locate(face, QuotaDial.self).isEmpty)
        let usage = configuredUsage(h, store: h.store)
        let db = SubscriptionTestLedger()
        let card = SubscriptionsView(usage: usage, ledger: SubscriptionLedger { try await db.load($0) })
        let window = show(card, size: .init(width: 740, height: 520))
        defer { card.setVisible(false); window.orderOut(nil) }
        card.setVisible(true, provider: "openai")
        card.layoutSubtreeIfNeeded()
        XCTAssertEqual(field(card, id: "subscription-balance"), "$32.18")
        XCTAssertTrue(locate(card, NSTextField.self).contains { $0.stringValue == "$14.21" })
        let picker = try XCTUnwrap(child(card, id: "subscription-pick-tool") as? WorkspaceDropdown<String?>)
        picker.invoke()
        let options = try XCTUnwrap(picker.popup?.contentViewController?.view)
        try XCTUnwrap(locate(options, ChoiceRow.self).first { $0.title == clientName("pi") }).invoke()
        try await h.until { self.field(card, id: "subscription-week-0-3") == "$82.45" }
        let requests = await db.queries
        XCTAssertEqual(requests.map(\.clients), [["pi"]])
        XCTAssertNil(child(card, id: "subscription-pick-tool"))
        try await render(window, name: "quota-balance")
        card.select("codex", lane: nil)
        try await h.until { self.field(card, id: "subscription-week-0-1") == "100%" }
        XCTAssertNil(child(card, id: "subscription-budget"))
        XCTAssertNil(child(card, id: "subscription-forecast"))
        XCTAssertEqual(field(card, id: "subscription-remaining-title"), L("subscription.exhausted"))
        let dial = try XCTUnwrap(locate(card, QuotaDial.self).first)
        XCTAssertEqual(dial.frame.midY, try XCTUnwrap(dial.superview).bounds.midY, accuracy: 1)
        let info = try XCTUnwrap(child(card, id: "subscription-info"))
        for metric in addOns {
            XCTAssertTrue(info.accessibilityHelp()?.contains(SubscriptionText.metric(metric) + "  0") == true)
            XCTAssertFalse(locate(card, NSTextField.self).contains { $0.stringValue == SubscriptionText.metric(metric) })
        }
        try await render(window, name: "quota-exhausted")
    }

    func testLongBalancesKeepCurrencyAndExactValueOutsideTheCompactReadout() {
        let english = Locale(identifier: "en_US"), chinese = Locale(identifier: "zh_CN")
        let examples = [("$123,456.78", english, "$123.4K"), ("123,456.78 CNY", chinese, "¥12.3万"),
                        ("$0.000001", english, "<$0.01"), ("90,000 credits", english, "90K"),
                        ("1,000,000 points", chinese, "100万")]
        for (raw, locale, expected) in examples {
            let short = SubscriptionText.compactBalance(raw, locale: locale)
            XCTAssertEqual(short, expected)
            let item = SubscriptionMenuItem(provider: "openai", lane: nil, name: "OpenAI API", value: raw,
                                            note: "Balance", remaining: nil, warning: false, compactValue: short)
            let face = MenuQuotaFace(item: item)
            XCTAssertEqual(face.readout.string, expected)
            XCTAssertTrue(face.bounds.insetBy(dx: 4, dy: 1).contains(face.readoutFrame))
            XCTAssertTrue(item.hint.contains(raw))
        }
        for raw in ["$32.18", "¥1,058", "1.234,56 EUR", "15 / 100 credits", "3.45 per day"] {
            XCTAssertNil(SubscriptionText.compactBalance(raw, locale: english))
        }
    }

    func testMenuDeltaKeepsBoundsAndDailyChangesDistinct() {
        func badge(_ points: Double, today: Bool = true) -> String? {
            MenuToolQuota(name: "Codex", cadence: "Week",
                          consumption: .init(points: points, ranges: [], period: today ? .day : .cycle),
                          query: .init(clients: ["codex"], providers: [], windows: [])).badge
        }
        XCTAssertEqual(badge(0.02), "<0.1%")
        XCTAssertEqual(badge(99.97), ">99.9%")
        XCTAssertEqual(badge(100), "−100%")
        XCTAssertEqual(badge(108), "−108%")
        XCTAssertNil(badge(81, today: false))
    }

    func testMenuValuesFitAsWholeGlyphRuns() throws {
        for value in ["0%", "28%", "100%", "99.9%", "<0.1%", ">99.9%", "≈ 78.2%", "$32.18", "¥1,058"] {
            let remaining: Double? = value.hasSuffix("%") ? 28 : nil
            let face = MenuQuotaFace(item: .init(provider: "codex", lane: nil, name: "Codex", value: value,
                                                 note: "", remaining: remaining, warning: remaining == 28))
            XCTAssertEqual(face.readout.string, value)
            XCTAssertTrue(face.bounds.insetBy(dx: 4, dy: 1).contains(face.readoutFrame))
            XCTAssertGreaterThanOrEqual(face.readoutFrame.width, face.readout.size().width)
            for mark in face.subviews { XCTAssertLessThanOrEqual(mark.frame.maxX + 4, face.readoutFrame.minX) }
        }
    }

    func testExpandedMenuPairsOnePercentageWithItsOwnLedgerSpan() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = SubscriptionRange(from: start, to: start.addingTimeInterval(480))
        let next = SubscriptionRange(from: start.addingTimeInterval(540), to: start.addingTimeInterval(720))
        func tool(_ spans: [SubscriptionRange], today: Bool) -> MenuToolQuota {
            .init(name: "Codex", cadence: L("subscription.weekly"),
                  consumption: .init(points: 8, ranges: spans, period: today ? .partialDay : .cycle),
                  query: .init(clients: ["codex"], providers: [], windows: spans))
        }
        func row(_ range: SubscriptionRange, amount: Double?) -> SubscriptionUsageReport.Total {
            .init(fromMs: range.fromMs, toMs: range.toMs, tokens: 2_000_000, knownEstimatedCostUsd: amount,
                  unpricedTokens: amount == nil ? 2_000_000 : 0, recordCount: 5, sourceRecordCount: 0)
        }
        let cycle = tool([first], today: false)
        XCTAssertNil(cycle.badge)
        let report = SubscriptionUsageReport(ledgerRevision: 1, windows: [row(first, amount: 12)])
        let period = try XCTUnwrap(cycle.comparison(report))
        XCTAssertEqual(period.period, L("subscription.menu.cycle"))
        XCTAssertEqual(period.amount, "≈ $12.00")
        XCTAssertTrue(period.title.contains("8%"))
        XCTAssertFalse(period.title.contains("1%"))
        XCTAssertTrue(period.help.contains("$1.50"))
        XCTAssertTrue(period.help.contains(L("subscription.cost")))
        let sameDay = tool([first, next], today: true)
        XCTAssertNil(sameDay.comparison(report))
        let combined = try XCTUnwrap(sameDay.comparison(.init(ledgerRevision: 1, windows: [
            row(first, amount: 12), row(next, amount: nil)
        ])))
        XCTAssertEqual(combined.period, LF("subscription.menu.intervals", 2))
        XCTAssertEqual(combined.tokens, compactTokens(4_000_000) + " Tokens")
        XCTAssertEqual(combined.amount, "≥ $12.00")
        XCTAssertTrue(combined.help.contains("≥ $1.50"))
        let unpriced = try XCTUnwrap(cycle.comparison(.init(ledgerRevision: 2, windows: [row(first, amount: nil)])))
        XCTAssertNil(unpriced.amount)
        XCTAssertFalse(unpriced.help.contains("$"))
    }

    func testOnlyANaturalDayCanLabelTheCollapsedToolAndEstimationSurvivesExpansion() throws {
        let start = Calendar.current.startOfDay(for: Date())
        let previous = start.addingTimeInterval(-750)
        let span = SubscriptionRange(from: start, to: start.addingTimeInterval(12_345))
        func tool(_ period: SubscriptionConsumption.Period, _ points: Double, previousDay: Date? = nil) -> MenuToolQuota {
            .init(name: "Codex", cadence: L("subscription.weekly"),
                  consumption: .init(points: points, ranges: [span], period: period, previousDaySample: previousDay),
                  query: .init(clients: ["codex"], providers: [], windows: [span]))
        }
        let report = SubscriptionUsageReport(ledgerRevision: 1, windows: [
            .init(fromMs: span.fromMs, toMs: span.toMs, tokens: 10_000, knownEstimatedCostUsd: 1.2,
                  unpricedTokens: 0, recordCount: 5, sourceRecordCount: 0)
        ])
        let gap = tool(.partialDay, 3)
        XCTAssertNil(gap.badge)
        XCTAssertTrue(gap.detail.contains(L("subscription.menu.partial")))
        let carried = tool(.day, 6, previousDay: previous)
        XCTAssertEqual(carried.badge, "≈−6%")
        let expanded = try XCTUnwrap(carried.comparison(report))
        XCTAssertEqual(expanded.period, "00:00–03:25")
        XCTAssertTrue(expanded.title.contains("≈6%"))
        XCTAssertTrue(carried.detail.contains(LF("subscription.menu.previousSample", SubscriptionText.shortDate(previous, clockOnly: true))))
        let unchanged = tool(.day, 0)
        XCTAssertEqual(unchanged.badge, "0%")
        XCTAssertFalse(try XCTUnwrap(unchanged.comparison(report)).help.contains("1%"))
    }

    func testDailyMenuComparisonIsOptInAndOnlyLoadsTheMatchingSpanOnDisclosure() async throws {
        try await verifyDailyComparison(carried: false)
    }

    func testCarriedReadingIsMarkedInBothMenuStatesAndNeverCountsYesterdayTokens() async throws {
        // During the actual midnight minute, a live response is the midnight snapshot.
        let day = Calendar.current.startOfDay(for: .now)
        try XCTSkipIf(Date().timeIntervalSince(day) < 60)
        try await verifyDailyComparison(carried: true)
    }

    private func verifyDailyComparison(carried: Bool) async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let day = Calendar.current.startOfDay(for: .now)
        let now = Date()
        let early = carried ? day.addingTimeInterval(-750) : day
        let recent = now
        let reset = now.addingTimeInterval(3 * 86_400)
        func reading(_ at: Date, _ used: Double) -> SubscriptionReading {
            .init(provider: "codex", accountKey: "alpha", updatedAt: at,
                  windows: [.init(id: "weekly", title: nil, usedPercent: used, windowMinutes: 10_080,
                                  resetsAt: reset, isRolling: false)],
                  metrics: [], isEstimated: false, isStale: false)
        }
        await h.source.use(reading(early, 68))
        try await h.prepare(["codex"])
        try await h.until { h.store.refreshing.isEmpty && h.store.history["codex"] != nil }
        h.store.setMenuMode(.always)
        XCTAssertNil(MenuToolQuota.forTools(h.store, now: now)["codex"]?.badge)
        await h.source.use(reading(recent, 72))
        h.store.refresh("codex")
        try await h.until { h.store.refreshing.isEmpty && h.store.history["codex"]?.latest.updatedAt == recent }
        let readingCalls = await h.source.calls
        let usage = UsageStore(directory: h.directory)
        usage.subscriptions = h.store
        func summary(_ tokens: Int64, _ cost: Double) -> UsageSummary {
            UsageSummary(tokens: tokens, tokenBreakdown: .init(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                         knownEstimatedCostUsd: cost, unpricedTokens: 0, costStatus: "priced", recordCount: 16,
                         activeDays: 1, partialDays: 0, requests: 16)
        }
        let codex = UsageGroup(key: "codex", summary: summary(36_200_000, 82.45))
        let other = UsageGroup(key: "antigravity", summary: summary(9_150_000, 24.57))
        usage.today = LiveUsage(revision: 12, summary: summary(45_350_000, 107.02), clients: [codex, other])
        usage.todaySpeed = 78
        let db = SubscriptionTestLedger()
        let ledger = SubscriptionLedger { try await db.load($0) }
        let menu = MenuBarView(store: usage, ledger: ledger)
        let window = NSWindow(contentRect: menu.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = MenuBarSurface(content: menu, reduceTransparency: true)
        window.appearance = .init(named: .darkAqua)
        window.orderBack(nil)
        menu.beginPresentation()
        defer { menu.endPresentation(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(50))
        usage.connected = true
        menu.refresh()
        let original = window.frame
        let key = "menu-quota-delta-codex"
        let tool = try XCTUnwrap(child(menu, id: "menu-tool-codex") as? ActionButton)
        let delta = try XCTUnwrap(child(menu, id: key) as? NSTextField)
        XCTAssertEqual(delta.stringValue, carried ? "≈−4%" : "−4%")
        let prefix = carried ? "menu-carried-" : "menu-comparison-"
        XCTAssertEqual(locate(menu, MenuQuotaFace.self).first?.readout.string, "28%")
        XCTAssertNil(child(menu, id: "menu-quota-delta-antigravity"))
        let opening = await db.queries
        XCTAssertTrue(opening.isEmpty)
        let originalLanguage = UserDefaults.standard.object(forKey: "appLanguage")
        defer { UserDefaults.standard.set(originalLanguage, forKey: "appLanguage") }
        for language in ["zh-Hans", "en"] {
            UserDefaults.standard.set(language, forKey: "appLanguage")
            menu.refresh()
            if carried {
                let sample = LF("subscription.menu.previousSample", SubscriptionText.shortDate(early, clockOnly: true))
                XCTAssertTrue(tool.toolTip?.contains(sample) == true)
            }
            try await render(window, name: prefix + language)
            tool.invoke()
            try await h.until { self.child(menu, id: "menu-quota-comparison-codex") != nil }
            let strip = try XCTUnwrap(locate(menu, MenuToolStrip.self).first)
            strip.finishTransition()
            let panel = try XCTUnwrap(child(menu, id: "menu-quota-comparison-codex"))
            let labels = locate(panel, NSTextField.self)
            XCTAssertEqual(labels.filter { $0.stringValue.contains("%") }.count, 1)
            XCTAssertTrue(labels.contains { $0.stringValue.contains(carried ? "≈4%" : "4%") })
            XCTAssertTrue(locate(tool, NSTextField.self).contains { $0.stringValue.hasPrefix("00:00") })
            XCTAssertTrue(labels.contains { $0.stringValue == compactTokens(36_200_000) + " Tokens ≈ $82.45" })
            for field in labels { XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, field.frame.width) }
            XCTAssertTrue(tool.toolTip?.contains("$20.61") == true)
            XCTAssertTrue(tool.toolTip?.contains(LF("subscription.perPoint", "1%")) == true)
            XCTAssertFalse(tool.toolTip?.contains("%%") == true)
            XCTAssertTrue(tool.toolTip?.contains("36,200,000") == true)
            let spoken = try XCTUnwrap(tool.accessibilityValue() as? String)
            XCTAssertTrue(spoken.contains("4%"))
            XCTAssertTrue(spoken.contains("$82.45"))
            XCTAssertFalse(spoken.contains("1%"))
            XCTAssertTrue(tool.accessibilityHelp()?.contains(L("subscription.accountScope")) == true)
            XCTAssertTrue(tool.bounds.contains(panel.frame))
            let actualDelta = try XCTUnwrap(child(tool, id: key))
            XCTAssertTrue(actualDelta.isHidden)
            let visible = locate(tool, NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor }
            XCTAssertEqual(visible.filter { $0.stringValue.contains("%") }.count, 1)
            XCTAssertFalse(visible.contains { $0.stringValue.contains("1%") || $0.stringValue == "36,200,000" })
            XCTAssertEqual(original, window.frame)
            try await render(window, name: prefix + "expanded-" + language)
            if language == "zh-Hans" {
                tool.invoke()
                strip.finishTransition()
            } else {
                usage.connected = false
                menu.endPresentation()
                // Keep this isolated store offline until the menu has checked whether
                // to refresh today's usage. There is no worker in the fixture.
                menu.beginPresentation()
                await Task.yield()
                menu.refresh()
            }
            XCTAssertNil(strip.selection)
            XCTAssertFalse(actualDelta.isHidden)
            XCTAssertNil(child(menu, id: "menu-quota-comparison-codex"))
            XCTAssertFalse(tool.toolTip?.contains("$20.61") == true)
            XCTAssertTrue(tool.accessibilityHelp()?.contains(L("subscription.accountScope")) == true)
        }
        let requests = await db.queries
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.windows, [.init(from: day, to: recent)])
        XCTAssertEqual(requests.first?.clients, ["codex"])
        XCTAssertEqual(requests.first?.providers, SubscriptionScope.local(for: "codex")?.providers)
        let after = await h.source.calls
        XCTAssertEqual(after, readingCalls, "A disclosure does not contact the provider.")
        h.store.setLocalTool("antigravity", for: "codex")
        menu.refresh()
        XCTAssertNil(child(menu, id: key))
        XCTAssertNotNil(child(menu, id: "menu-quota-delta-antigravity"))
        h.store.setMenuMode(.hidden)
        menu.refresh()
        XCTAssertNil(child(menu, id: "menu-quota-delta-antigravity"))
        XCTAssertEqual(original, window.frame)
    }

    func testSharingAToolDoesNotAssignTheSameConsumptionTwice() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex", "claude"])
        try await h.until { h.store.history.count == 2 && h.store.refreshing.isEmpty }
        h.store.setMenuMode(.always)
        XCTAssertEqual(Set(MenuToolQuota.forTools(h.store, now: .now).keys), ["codex", "claude"])
        h.store.setLocalTool("codex", for: "claude")
        XCTAssertTrue(MenuToolQuota.forTools(h.store, now: .now).isEmpty)
        h.store.setLocalTool(nil, for: "claude")
        h.store.setMenuMode(.risk)
        XCTAssertEqual(Array(MenuToolQuota.forTools(h.store, now: .now).keys), ["codex"])
    }

    func testMenuOpensTheRiskWindowWithoutChangingHeight() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        let usage = UsageStore(directory: h.directory)
        usage.subscriptions = h.store
        let summary = UsageSummary(tokens: 2_450_000, tokenBreakdown: .init(input: 2_390_000, output: 60_000,
                                   cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 12.85,
                                   unpricedTokens: 0, costStatus: "priced", recordCount: 32,
                                   activeDays: 1, partialDays: 0, requests: 32)
        usage.today = LiveUsage(revision: 1, summary: summary, clients: [.init(key: "codex", summary: summary)])
        usage.todaySpeed = 78
        let menu = MenuBarView(store: usage)
        var opened = [String]()
        menu.openQuota = { opened = [$0, $1 ?? ""] }
        let window = NSWindow(contentRect: menu.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = MenuBarSurface(content: menu, reduceTransparency: true)
        window.appearance = .init(named: .darkAqua)
        window.orderBack(nil)
        menu.beginPresentation()
        defer { menu.endPresentation(); window.orderOut(nil) }
        let original = window.frame.height
        XCTAssertTrue(child(menu, id: "subscription-menu")?.isHidden == true)
        try await h.prepare(["codex", "claude"])
        try await h.until { h.store.history.count == 2 && h.store.refreshing.isEmpty }
        menu.refresh()
        XCTAssertEqual(h.store.menuMode, .hidden)
        XCTAssertTrue(child(menu, id: "subscription-menu")?.isHidden == true)
        XCTAssertEqual(window.frame.height, original, accuracy: 1)
        try await render(window, name: "menu-off")
        h.store.setMenuMode(.risk)
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == false }
        try await render(window, name: "menu")
        XCTAssertEqual(window.frame.height, original, accuracy: 1)
        let button = try XCTUnwrap(child(menu, id: "subscription-menu") as? ActionButton)
        XCTAssertEqual(button.frame.size, NSSize(width: MenuQuotaFace.width, height: 34))
        XCTAssertTrue(button.title.isEmpty)
        let face = try XCTUnwrap(locate(button, MenuQuotaFace.self).first)
        XCTAssertEqual(face.readout.string, "28%")
        XCTAssertTrue(face.bounds.contains(face.readoutFrame))
        let primary = try XCTUnwrap(child(menu, id: "menu-open-tokenory") as? NSButton)
        XCTAssertTrue(primary.title.isEmpty)
        XCTAssertNotNil(primary.image)
        XCTAssertEqual(primary.accessibilityLabel(), L("menubar.open_app"))
        XCTAssertNil(child(menu, id: "menu-refresh-status"))
        XCTAssertEqual(primary.frame.maxX + 6, button.frame.minX)
        XCTAssertEqual(primary.frame.height, button.frame.height)
        XCTAssertEqual(locate(button, QuotaDial.self).first?.remaining, 28)
        XCTAssertEqual(locate(button, BrandIcon.self).count, 1)
        XCTAssertTrue(button.accessibilityLabel()?.contains("28%") == true)
        XCTAssertTrue(button.toolTip?.contains("Codex") == true)
        button.invoke()
        XCTAssertEqual(opened, ["codex", "weekly"])
        for _ in 0..<20 { menu.refresh() }
        XCTAssertEqual(window.frame.height, original, accuracy: 1)
        h.store.track(["claude"])
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == true }
        XCTAssertEqual(window.frame.height, original, accuracy: 1)
        h.store.setMenuMode(.always)
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == false }
        try await render(window, name: "menu-always")
        let restored = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
        XCTAssertEqual(restored.menuMode, .always)
        XCTAssertFalse(restored.notificationsEnabled)
        restored.stop()
        await h.source.reject(["claude"])
        h.store.refresh("claude")
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == true }
        XCTAssertEqual(window.frame.height, original, accuracy: 1)
        h.store.track([])
    }

    func testQuotaOptInPreservesActiveRowAndToolPosition() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex"])
        try await h.until { h.store.history["codex"] != nil }
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        let running = ConversationSummary(client: "codex", id: "trial", title: "Review local usage", model: "gpt-5.4",
                                          lastMs: now, expiresMs: now + 90_000, turnCount: 1, durationMs: 21_000,
                                          speed: 43.7, averageSpeed: nil, tokens: 28_400, cost: 0.24,
                                          partial: false, requests: 4, records: 4)
        let streams = ConversationStore { _ in
            .init(revision: 1, total: 1, sessions: [running], turns: [], details: [], timings: [])
        }
        let usage = UsageStore(directory: h.directory, conversations: streams)
        usage.subscriptions = h.store
        let totals = UsageSummary(tokens: 28_400, tokenBreakdown: .init(input: 27_000, output: 1_400,
                                   cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 0.24, unpricedTokens: 0,
                                   costStatus: "priced", recordCount: 4, activeDays: 1, partialDays: 0, requests: 4)
        usage.today = LiveUsage(revision: 1, summary: totals, clients: [.init(key: "codex", summary: totals)])
        usage.todaySpeed = 56
        let menu = MenuBarView(store: usage)
        let window = NSWindow(contentRect: menu.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = MenuBarSurface(content: menu, reduceTransparency: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        menu.beginPresentation()
        defer { menu.endPresentation(); window.orderOut(nil) }
        let id = "menu-active-conversation-trial"
        try await h.until { self.child(menu, id: id) != nil }
        try await render(window, name: "menu-live-off")
        let row = try XCTUnwrap(child(menu, id: id))
        func strip(_ view: NSView) -> MenuToolStrip? {
            if let match = view as? MenuToolStrip { return match }
            return view.subviews.lazy.compactMap(strip).first
        }
        let tools = try XCTUnwrap(strip(menu))
        let initial = window.frame
        let rowFrame = row.convert(row.bounds, to: menu)
        let toolFrame = tools.convert(tools.bounds, to: menu)
        let requests = await h.source.calls
        let controls = menu.subviews.compactMap { $0 as? NSButton }.filter { $0.frame.width == 34 && !$0.isHidden }
        XCTAssertFalse(controls.isEmpty)
        let positions = controls.map(\.frame)
        h.store.setMenuMode(.risk)
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == false }
        try await render(window, name: "menu-live-risk")
        XCTAssertEqual(positions, controls.map(\.frame))
        XCTAssertTrue(child(menu, id: id) === row)
        XCTAssertEqual(window.frame.height, initial.height, accuracy: 0.5)
        XCTAssertEqual(window.frame.maxY, initial.maxY, accuracy: 0.5)
        XCTAssertEqual(row.convert(row.bounds, to: menu), rowFrame)
        XCTAssertEqual(tools.convert(tools.bounds, to: menu), toolFrame)
        let quota = try XCTUnwrap(child(menu, id: "subscription-menu"))
        XCTAssertGreaterThanOrEqual(quota.convert(quota.bounds, to: menu).minY, toolFrame.maxY + 8)
        menu.beginPresentation(maximumHeight: initial.height)
        XCTAssertEqual(window.frame, initial)
        h.store.setMenuMode(.hidden)
        try await h.until { self.child(menu, id: "subscription-menu")?.isHidden == true }
        let finalRequests = await h.source.calls
        XCTAssertEqual(requests, finalRequests)
    }
}
