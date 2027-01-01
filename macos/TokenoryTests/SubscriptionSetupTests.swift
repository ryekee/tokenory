// [INPUT]: A small local provider catalog, isolated preferences and dummy text.
// [OUTPUT]: Configuration marks, single-line provider names, manual order, grip gestures, filtered moves and cancellation, search, profile and region controls and destination preview.
// [POS]: Setup sheets must not start a lookup or write credentials while the user is editing.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class SubscriptionSetupTests: XCTestCase {
    private let providers = [
        SubscriptionProvider(provider: "deepseek", displayName: "DeepSeek", enabled: false, supportsAPIKey: true),
        SubscriptionProvider(provider: "codex", displayName: "Codex", enabled: true, supportsCookie: true),
        SubscriptionProvider(provider: "cursor", displayName: "Grok Build", enabled: false),
        SubscriptionProvider(provider: "zai", displayName: "z.ai / GLM", enabled: true,
                             supportsAPIKey: true, supportsCookie: true),
    ]

    func testSelectedThenConfiguredWithStableRowsAndGlobalActions() {
        var model = SubscriptionSelection(catalog: providers, selected: ["cursor", "unavailable"])
        XCTAssertEqual(model.chosen, ["cursor"])
        let rows = model.ordered.map(\.provider)
        XCTAssertEqual(rows, ["cursor", "codex", "zai", "deepseek"])
        model.selectConfigured()
        XCTAssertEqual(model.chosen, ["cursor", "codex", "zai"])
        model.toggle("codex")
        model.toggle("deepseek")
        model.toggle("unavailable")
        XCTAssertEqual(model.chosen, ["cursor", "deepseek", "zai"])
        XCTAssertEqual(model.ordered.map(\.provider), rows)
        model.clear()
        XCTAssertTrue(model.chosen.isEmpty)
    }

    func testReorderingOnlyChangesCheckedVisibleSlotsAndPreservesOrderOnReopen() {
        let initial = ["zai", "deepseek", "cursor", "codex"]
        var model = SubscriptionSelection(catalog: providers, selected: initial + ["zai", "missing"])
        XCTAssertEqual(model.selectedIDs, initial)
        model.toggle("cursor")
        let shown = model.ordered.filter { $0.provider != "deepseek" }
        XCTAssertFalse(model.move("zai", to: "deepseek", among: shown))
        XCTAssertFalse(model.move("cursor", to: "codex", among: shown))
        XCTAssertTrue(model.move("zai", to: "codex", among: shown))
        XCTAssertEqual(model.selectedIDs, ["codex", "deepseek", "zai"])
        model.toggle("cursor")
        XCTAssertEqual(model.selectedIDs, ["codex", "deepseek", "cursor", "zai"])
        XCTAssertTrue(model.move("zai", to: "codex", among: model.ordered))
        XCTAssertEqual(model.selectedIDs, ["zai", "codex", "deepseek", "cursor"])
        let reopened = SubscriptionSelection(catalog: providers.reversed(), selected: model.selectedIDs)
        XCTAssertEqual(reopened.selectedIDs, model.selectedIDs)
    }

    func testDragFeedbackHandlesGapsBoundariesAndUnchangedPositions() {
        let rows = [0, 2, 3, 6]
        XCTAssertNil(SubscriptionSelection.drop(from: 1, above: 3, movableRows: rows))
        XCTAssertNil(SubscriptionSelection.drop(from: 0, above: 2, movableRows: rows))
        XCTAssertNil(SubscriptionSelection.drop(from: 3, above: 3, movableRows: rows))
        let down = SubscriptionSelection.drop(from: 0, above: 5, movableRows: rows)
        XCTAssertEqual(down?.target, 3)
        XCTAssertEqual(down?.gap, 4)
        let up = SubscriptionSelection.drop(from: 6, above: 1, movableRows: rows)
        XCTAssertEqual(up?.target, 2)
        XCTAssertEqual(up?.gap, 2)
        XCTAssertEqual(SubscriptionSelection.drop(from: 2, above: 0, movableRows: rows)?.target, 0)
        XCTAssertEqual(SubscriptionSelection.drop(from: 2, above: 7, movableRows: rows)?.target, 6)
    }

    func testSearchMatchesBrandsIDsAndLocalAliasesWithoutLosingHiddenChecks() {
        var model = SubscriptionSelection(catalog: providers, selected: ["cursor"])
        for (query, id) in [("深度求索", "deepseek"), ("ＧＲＯＫ-build", "cursor"), (" Cursor ", "cursor"),
                            ("智谱", "zai"), ("z.ai", "zai"), ("GLM", "zai"), ("ChatGPT", "codex")] {
            XCTAssertEqual(model.matching(query).map(\.provider), [id], query)
        }
        XCTAssertTrue(model.matching("unknown").isEmpty)
        XCTAssertEqual(model.matching("  "), model.ordered)
        model.toggle("zai")
        XCTAssertEqual(model.chosen, ["cursor", "zai"])
    }

    func testOffersOnlySupportedCredentialKinds() {
        XCTAssertEqual(providers[0].credentialKinds, [.apiKey])
        XCTAssertEqual(providers[1].credentialKinds, [.cookie])
        XCTAssertEqual(providers[2].credentialKinds, [])
        XCTAssertEqual(providers[3].credentialKinds, [.apiKey, .cookie])
    }

    private actor Catalog: SubscriptionFetching {
        let items: [SubscriptionProvider]
        private(set) var requests: [String] = []

        init(items: [SubscriptionProvider]) { self.items = items }
        func catalog() async throws -> [SubscriptionProvider] { items }
        func read(_ provider: String) async throws -> SubscriptionReading {
            requests.append(provider)
            throw CancellationError()
        }
    }

    private func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    private func capture(_ root: NSView, name: String) throws {
        var build = Bundle.main.bundleURL
        for _ in 0..<5 { build.deleteLastPathComponent() }
        let folder = build.appending(path: "subscriptions/window-captures")
        guard build.lastPathComponent == ".build", FileManager.default.fileExists(atPath: folder.path) else { return }
        // Include the native sheet backdrop. The content alone is transparent
        // behind the title, search row and buttons.
        let sheet = root.superview ?? root
        let rect = root.convert(root.bounds, to: sheet)
        let rep = try XCTUnwrap(sheet.bitmapImageRepForCachingDisplay(in: rect))
        sheet.cacheDisplay(in: rect, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: name + ".png"))
    }

    func testManageSupportsNativeDragAndAccessibleMovesWithoutCommittingUntilDone() async throws {
        let h = try SubscriptionHarness(source: TestSubscriptionSource(
            ["codex", "claude", "openai", "deepseek", "antigravity", "devin", "copilot", "doubao"]))
        let initial = ["codex", "antigravity", "openai", "claude", "deepseek", "copilot"]
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
            h.cleanup()
        }
        try await h.prepare(Set(initial))
        try await h.until { h.store.refreshing.isEmpty }
        h.store.trackOrdered(initial)
        let history = h.store.history
        for language in ["zh-Hans", "en"] {
            let cancel = language == "zh-Hans"
            var temporary = saved
            temporary["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(temporary, forName: domain)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = .init(named: cancel ? .darkAqua : .aqua)
            window.orderBack(nil)
            defer {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                window.orderOut(nil)
            }
            SubscriptionSetup.choose(in: window, store: h.store)
            let sheet = try XCTUnwrap(window.attachedSheet)
            sheet.appearance = window.appearance
            let root = try XCTUnwrap(sheet.contentView)
            let children = views(root)
            let table = try XCTUnwrap(children.compactMap { $0 as? NSTableView }.first)
            let search = try XCTUnwrap(children.compactMap { $0 as? SearchBox }.first)
            let selected = try XCTUnwrap(children.first { $0.accessibilityIdentifier() == "subscription-only-selected" } as? NSButton)
            func choice(_ row: Int) throws -> ActionButton {
                root.layoutSubtreeIfNeeded()
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                cell.layoutSubtreeIfNeeded()
                return try XCTUnwrap(views(cell).compactMap { $0 as? ActionButton }.first)
            }
            try await Task.sleep(for: .milliseconds(75))
            let first = try choice(0)
            sheet.displayIfNeeded()
            try capture(root, name: "manage-order-" + language)
            XCTAssertEqual(first.accessibilityIdentifier(), "subscription-choice-codex")
            let other = try choice(1)
            XCTAssertEqual(other.accessibilityIdentifier(), "subscription-choice-antigravity")
            let name = try XCTUnwrap(first.subviews.compactMap { $0 as? NSTextField }.first)
            let otherName = try XCTUnwrap(other.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertEqual(name.stringValue, "Codex")
            for label in [name, otherName] {
                XCTAssertGreaterThanOrEqual(label.alignmentRect(forFrame: label.frame).width,
                                            label.intrinsicContentSize.width, label.stringValue)
            }
            XCTAssertEqual(name.frame.midY, otherName.frame.midY, accuracy: 0.5)
            XCTAssertEqual(first.subviews.compactMap { $0 as? NSTextField }.count, 1)
            XCTAssertTrue(first.accessibilityHelp()?.contains(L("subscription.setup.configured")) == true)
            let mark = try XCTUnwrap(first.subviews.compactMap { $0 as? DesktopLineSymbol }.first)
            XCTAssertTrue(other.subviews.compactMap { $0 as? DesktopLineSymbol }.isEmpty)
            XCTAssertFalse(mark.isAccessibilityElement())
            XCTAssertGreaterThanOrEqual(mark.frame.minX, name.frame.maxX)
            XCTAssertEqual(mark.frame.midY, name.frame.midY, accuracy: 0.5)
            XCTAssertTrue(first.bounds.contains(mark.frame))
            XCTAssertTrue(table.hitTest(mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: table.superview)) === first)
            let bulk = try XCTUnwrap(children.compactMap { $0 as? ActionButton }.first { $0.title == L("subscription.setup.selectConfigured") })
            let symbol = try XCTUnwrap(bulk.subviews.compactMap { $0 as? DesktopLineSymbol }.first)
            XCTAssertEqual(bulk.frame.width, WorkspaceBezel.actionWidth(bulk.title) + symbol.frame.width + WorkspaceLayout.captionGap, accuracy: 0.5)
            XCTAssertEqual(bulk.frame.height, WorkspaceLayout.controlHeight, accuracy: 0.5)
            XCTAssertTrue(bulk.bounds.contains(symbol.frame))
            let check = try XCTUnwrap(first.subviews.compactMap { $0 as? NSButton }.first)
            let grip = first.convert(NSPoint(x: check.frame.minX - 19, y: first.bounds.midY), to: table.superview)
            let tick = first.convert(NSPoint(x: check.frame.midX, y: first.bounds.midY), to: table.superview)
            XCTAssertTrue(table.hitTest(grip) === first)
            XCTAssertTrue(table.hitTest(tick) === first)
            func drag(_ from: Int, _ to: Int, outside: Bool = false) throws {
                let source = try choice(from)
                let checkbox = try XCTUnwrap(source.subviews.compactMap { $0 as? NSButton }.first)
                let start = source.convert(.init(x: checkbox.frame.minX - 19, y: source.bounds.midY), to: nil)
                var end = table.convert(NSPoint(x: table.bounds.midX, y: table.rect(ofRow: to).midY), to: nil)
                if outside { end.x = -8 }
                func event(_ type: NSEvent.EventType, _ location: NSPoint) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: sheet.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
                }
                let hit = try XCTUnwrap(table.hitTest(table.superview?.convert(start, from: nil) ?? start))
                XCTAssertTrue(hit === source)
                hit.mouseDown(with: try event(.leftMouseDown, start))
                if from != to { hit.mouseDragged(with: try event(.leftMouseDragged, end)) }
                if from == 0, to == 2, !outside {
                    sheet.displayIfNeeded()
                    try capture(root, name: "manage-moving-" + language)
                }
                hit.mouseUp(with: try event(.leftMouseUp, from == to ? start : end))
            }
            try drag(0, 0)
            try drag(0, 2, outside: true)
            XCTAssertEqual(try choice(0).accessibilityIdentifier(), "subscription-choice-codex")
            XCTAssertEqual(check.state, .on)
            try drag(0, 2)
            XCTAssertEqual(try choice(0).accessibilityIdentifier(), "subscription-choice-antigravity")
            XCTAssertEqual(try choice(1).accessibilityIdentifier(), "subscription-choice-openai")
            XCTAssertEqual(try choice(2).accessibilityIdentifier(), "subscription-choice-codex")
            XCTAssertEqual(h.store.selected, initial)
            sheet.displayIfNeeded()
            try capture(root, name: "manage-moved-" + language)
            try drag(2, 0)
            XCTAssertEqual(try choice(0).accessibilityIdentifier(), "subscription-choice-codex")
            selected.performClick(nil)
            XCTAssertEqual(table.numberOfRows, initial.count)
            search.stringValue = "OpenAI"
            search.didChange(search.stringValue)
            XCTAssertEqual(table.numberOfRows, 2)
            let top = try choice(0)
            let actions = try XCTUnwrap(top.accessibilityCustomActions())
            XCTAssertEqual(actions.map(\.name), [L("subscription.moveDown")])
            if cancel {
                let menu = try XCTUnwrap(top.menu)
                XCTAssertEqual(menu.items.map(\.isEnabled), [false, true])
                menu.performActionForItem(at: 1)
            } else {
                XCTAssertEqual(actions.first?.handler?(), true)
            }
            XCTAssertEqual(try choice(0).accessibilityIdentifier(), "subscription-choice-openai")
            XCTAssertEqual(try choice(1).accessibilityIdentifier(), "subscription-choice-codex")
            search.stringValue = ""
            search.didChange("")
            try drag(0, initial.count - 1)
            XCTAssertEqual(try choice(0).accessibilityIdentifier(), "subscription-choice-antigravity")
            XCTAssertEqual(try choice(initial.count - 1).accessibilityIdentifier(), "subscription-choice-openai")
            XCTAssertEqual(h.store.selected, initial)
            let buttons = children.compactMap { $0 as? ActionButton }
            let finish = buttons.first {
                cancel ? $0.title == L("action.cancel") : $0.accessibilityIdentifier() == "subscription-done"
            }
            try XCTUnwrap(finish).invoke()
            let expected = cancel ? initial : ["antigravity", "codex", "claude", "deepseek", "copilot", "openai"]
            XCTAssertEqual(h.store.selected, expected)
            let reopened = SubscriptionStore(directory: h.directory, defaults: h.defaults, source: h.source)
            XCTAssertEqual(reopened.selected, expected)
            reopened.stop()
            XCTAssertEqual(h.store.history, history)
            try await h.until { window.attachedSheet == nil }
        }
        let calls = await h.source.calls
        XCTAssertEqual(calls.sorted(), initial.sorted())
    }

    private func withStore(expected: [String] = [], _ body: (SubscriptionStore, NSWindow) throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = "TokenorySetupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        let source = Catalog(items: providers)
        let store = SubscriptionStore(directory: root, defaults: defaults, source: source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: .titled, backing: .buffered, defer: false)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            store.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        store.prepare()
        for _ in 0..<100 where store.loadingCatalog { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.catalog, providers)
        try body(store, window)
        XCTAssertEqual(store.selected, expected)
        for _ in 0..<100 where !store.refreshing.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let requests = await source.requests
        XCTAssertEqual(requests.sorted(), expected.sorted())
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "SubscriptionAccounts").path))
    }

    func testDoneTracksOnlyTheCheckedRowAcrossSearchChanges() async throws {
        try await withStore(expected: ["zai"]) { store, window in
            SubscriptionSetup.choose(in: window, store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            root.layoutSubtreeIfNeeded()
            let children = views(root)
            let table = try XCTUnwrap(children.compactMap { $0 as? NSTableView }.first)
            let search = try XCTUnwrap(children.compactMap { $0 as? SearchBox }.first)
            search.didChange("智谱")
            let row = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
            let checkbox = try XCTUnwrap(views(row).compactMap { $0 as? NSButton }.first)
            checkbox.performClick(nil)
            search.didChange("DeepSeek")
            XCTAssertTrue(store.selected.isEmpty)
            let done = children.compactMap { $0 as? ActionButton }.first { $0.title == L("action.done") }
            try XCTUnwrap(done).invoke()
        }
    }

    func testPickerKeepsEditsPrivateUntilDone() async throws {
        try await withStore { store, window in
            SubscriptionSetup.choose(in: window, store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            root.layoutSubtreeIfNeeded()
            let children = views(root)
            let table = try XCTUnwrap(children.compactMap { $0 as? NSTableView }.first)
            let search = try XCTUnwrap(children.compactMap { $0 as? SearchBox }.first)
            let buttons = children.compactMap { $0 as? ActionButton }
            let configured = try XCTUnwrap(buttons.first { $0.title == L("subscription.setup.selectConfigured") })
            let clear = try XCTUnwrap(buttons.first { $0.title == L("subscription.setup.clear") })
            XCTAssertEqual(table.numberOfRows, providers.count)
            XCTAssertFalse(clear.isEnabled)
            search.didChange("智谱")
            XCTAssertEqual(table.numberOfRows, 1)
            configured.invoke()
            XCTAssertFalse(configured.isEnabled)
            XCTAssertTrue(clear.isEnabled)
            XCTAssertTrue(store.selected.isEmpty)
            try XCTUnwrap(buttons.first { $0.keyEquivalent == "\u{1b}" }).invoke()
        }
    }

    func testCancellingTheRemovalSheetRetainsTrackedHistory() async throws {
        let h = try SubscriptionHarness()
        defer { h.cleanup() }
        try await h.prepare(["codex"])
        try await h.until { h.store.history["codex"] != nil }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
        }
        SubscriptionSetup.choose(in: window, store: h.store)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let buttons = views(try XCTUnwrap(sheet.contentView)).compactMap { $0 as? ActionButton }
        try XCTUnwrap(buttons.first { $0.title == L("subscription.setup.clear") }).invoke()
        try XCTUnwrap(buttons.first { $0.title == L("action.done") }).invoke()
        let confirmation = try XCTUnwrap(sheet.attachedSheet)
        sheet.endSheet(confirmation, returnCode: .alertFirstButtonReturn)
        try await h.until { sheet.attachedSheet == nil }
        XCTAssertEqual(h.store.selected, ["codex"])
        XCTAssertNotNil(h.store.history["codex"])
        try XCTUnwrap(buttons.first { $0.title == L("action.done") }).invoke()
        sheet.endSheet(try XCTUnwrap(sheet.attachedSheet), returnCode: .alertSecondButtonReturn)
        try await h.until { h.store.selected.isEmpty }
        XCTAssertNil(h.store.history["codex"])
    }

    func testLangdockRequiresAnExplicitProfileBeforeBrowserConfirmation() async throws {
        try await withStore { store, window in
            let provider = SubscriptionProvider(provider: "langdock", displayName: "Langdock", enabled: false,
                                                supportsBrowserLogin: true, supportsWebSource: true)
            SubscriptionSetup.browser(in: window, provider: provider, store: store)
            let controls = views(try XCTUnwrap(window.attachedSheet?.contentView))
            let connect = try XCTUnwrap(controls.first { $0.accessibilityIdentifier() == "subscription-connect-browser" })
            XCTAssertFalse(try XCTUnwrap(connect as? NSButton).isEnabled)
            XCTAssertTrue(controls.contains { $0.accessibilityIdentifier() == "subscription-choose-profile" })
            let segments = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first)
            XCTAssertEqual(segments.segmentCount, 3)
            segments.selectedSegment = 2
            XCTAssertTrue(segments.sendAction(segments.action, to: segments.target))
            XCTAssertTrue(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue == L("subscription.safariProfile") })
            XCTAssertFalse(try XCTUnwrap(connect as? NSButton).isEnabled)
        }
    }

    func testRegionalSitesChangeWithLoginTypeWithoutReusingInput() async throws {
        try await withStore { store, window in
            let provider = SubscriptionProvider(provider: "alibaba", displayName: "Alibaba Coding Plan", enabled: false,
                                                supportsAPIKey: true, supportsCookie: true)
            SubscriptionSetup.credentials(in: window, provider: provider, store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            @MainActor func sites() -> [NSButton] {
                views(root).compactMap { $0 as? NSButton }.filter { $0.accessibilityIdentifier().hasPrefix("subscription-site-") }
            }
            XCTAssertEqual(sites().map(\.title), SubscriptionRegion.options(for: "alibaba", login: .apiKey).map(\.title))
            try XCTUnwrap(sites().last).performClick(nil)
            XCTAssertEqual(sites().map(\.state), [.off, .on])
            let field = try XCTUnwrap(views(root).compactMap { $0 as? NSSecureTextField }.first)
            field.stringValue = "fixture"
            let segments = try XCTUnwrap(views(root).compactMap { $0 as? NSSegmentedControl }.first)
            segments.selectedSegment = 1
            XCTAssertTrue(segments.sendAction(segments.action, to: segments.target))
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(field.stringValue.isEmpty)
            XCTAssertEqual(sites().map(\.title), SubscriptionRegion.options(for: "alibaba", login: .cookie).map(\.title))
            XCTAssertEqual(sites().map(\.state), [.on, .off])
            for button in sites() { XCTAssertGreaterThanOrEqual(button.bounds.height, button.intrinsicContentSize.height - 1) }
            XCTAssertGreaterThanOrEqual(field.frame.height, field.intrinsicContentSize.height - 1)
            for label in views(root).compactMap({ $0 as? NSTextField }) where label.cell?.wraps == true && !label.isHidden {
                let required = label.cell?.cellSize(forBounds: .init(x: 0, y: 0, width: label.bounds.width, height: 1000))
                XCTAssertGreaterThanOrEqual(label.bounds.height + 1, required?.height ?? 0, label.stringValue)
            }
        }
    }

    func testSwitchingKindOrCancellingDiscardsSecureText() async throws {
        try await withStore { store, window in
            SubscriptionSetup.credentials(in: window, provider: providers[2], store: store)
            XCTAssertNil(window.attachedSheet)
            SubscriptionSetup.credentials(in: window, provider: providers[3], store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            let children = views(root)
            let field = try XCTUnwrap(children.compactMap { $0 as? NSSecureTextField }.first)
            let segments = try XCTUnwrap(children.compactMap { $0 as? NSSegmentedControl }.first)
            XCTAssertEqual(segments.segmentCount, 2)
            field.stringValue = "dummy test input"
            segments.selectedSegment = 1
            XCTAssertTrue(segments.sendAction(segments.action, to: segments.target))
            XCTAssertTrue(field.stringValue.isEmpty)
            XCTAssertEqual(field.placeholderString, L("subscription.setup.cookie"))
            field.stringValue = "dummy cookie"
            let buttons = children.compactMap { $0 as? ActionButton }
            try XCTUnwrap(buttons.first { $0.keyEquivalent == "\u{1b}" }).invoke()
            XCTAssertTrue(field.stringValue.isEmpty)
        }
    }

    func testFutureAGIRequiresTwoMaskedValuesAndClearsBothOnCancel() async throws {
        try await withStore { store, window in
            let provider = SubscriptionProvider(provider: "futureagi", displayName: "Future AGI",
                                                enabled: false, supportsAPIKey: true)
            SubscriptionSetup.credentials(in: window, provider: provider, store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            let children = views(root)
            let fields = children.compactMap { $0 as? NSSecureTextField }
            let buttons = children.compactMap { $0 as? ActionButton }
            let save = try XCTUnwrap(buttons.first { $0.title == L("settings.save") })
            XCTAssertEqual(fields.count, 2)
            for (index, field) in fields.enumerated() {
                field.stringValue = "fixture-value"
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                XCTAssertEqual(save.isEnabled, index == 1)
            }
            try XCTUnwrap(buttons.first { $0.keyEquivalent == "\u{1b}" }).invoke()
            XCTAssertTrue(fields.allSatisfy { $0.stringValue.isEmpty })
        }
    }

    func testGatewayRequiresVisibleValidAddressAndShowsTheDestination() async throws {
        try await withStore { store, window in
            let provider = SubscriptionProvider(provider: "sub2api", displayName: "sub2api",
                                                enabled: false, supportsAPIKey: true)
            SubscriptionSetup.credentials(in: window, provider: provider, store: store)
            let root = try XCTUnwrap(window.attachedSheet?.contentView)
            let children = views(root)
            let fields = children.compactMap { $0 as? NSTextField }
            let primary = try XCTUnwrap(fields.first { $0 is NSSecureTextField })
            let other = try XCTUnwrap(fields.first { $0.isEditable && !($0 is NSSecureTextField) })
            let buttons = children.compactMap { $0 as? ActionButton }
            let save = try XCTUnwrap(buttons.first { $0.title == L("settings.save") })
            primary.stringValue = "fixture-key"
            other.stringValue = "http://insecure.example.org"
            other.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: other))
            XCTAssertFalse(save.isEnabled)
            other.stringValue = "https://gateway.example.org:8333/api"
            other.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: other))
            XCTAssertTrue(save.isEnabled)
            let destination = LF("subscription.extra.destination", "gateway.example.org:8333")
            XCTAssertTrue(fields.contains { !$0.isEditable && $0.stringValue == destination })
            try XCTUnwrap(buttons.first { $0.keyEquivalent == "\u{1b}" }).invoke()
            XCTAssertTrue(other.stringValue.isEmpty)
        }
    }
}
