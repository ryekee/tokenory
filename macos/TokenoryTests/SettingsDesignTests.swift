// [INPUT]: Native Settings windows, a temporary ledger location and process-local language overrides.
// [OUTPUT]: Verify selection, segment alignment, content-sized actions, aligned sidebar and menu labels, expandable data sources and pricing providers in native settings windows.
// [POS]: Optional native captures live under .build/polish/windows when that folder exists.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class SettingsDesignTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func capture(_ view: NSView, named name: String) async throws {
        var folder = Bundle.main.bundleURL
        for _ in 0..<5 { folder.deleteLastPathComponent() }
        guard folder.lastPathComponent == ".build" else { return }
        folder.append(path: "polish/windows")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try await Task.sleep(for: .milliseconds(90))
        view.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try image.write(to: folder.appending(path: "settings-" + name + ".png"))
    }

    func testWorkspaceActionsReserveOnlyTheirOwnStatesAndMenusFitTheirLongestChoice() throws {
        let longest = "Antigravity Insiders"
        let choices = ["Codex", "Claude Code", longest]
        let picker = Pref.dropdown("field.tool", choices[0], choices, preview: { _ in NSImage(size: .init(width: 16, height: 16)) },
                                   title: { $0 }) { _ in }
        let action = Pref.button("Save", states: ["Saving…", "Try again"]) {}
        let (window, canvas) = mount(Pref.options([Pref.valueRow("field.tool", picker), Pref.row([Pref.space(), action])]), dark: false)
        defer { window.close() }
        let menuFrame = picker.convert(picker.bounds, to: canvas)
        let buttonFrame = action.convert(action.bounds, to: canvas)
        XCTAssertEqual(buttonFrame.maxX, menuFrame.maxX, accuracy: 0.5)
        for item in [action, picker] as [NSButton] {
            XCTAssertEqual(item.focusRingType, .exterior)
            XCTAssertEqual(item.focusRingMaskBounds, item.bounds)
        }
        XCTAssertEqual(buttonFrame.width, WorkspaceBezel.actionWidth("Try again"), accuracy: 0.5)
        XCTAssertLessThan(buttonFrame.width, menuFrame.width)
        for option in choices {
            picker.setSelection(option)
            canvas.layoutSubtreeIfNeeded()
            let caption = try XCTUnwrap(picker.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertEqual(caption.stringValue, option)
            XCTAssertEqual(caption.font, WorkspaceType.control)
            XCTAssertGreaterThanOrEqual(caption.frame.width + 0.5, caption.intrinsicContentSize.width)
            XCTAssertEqual(picker.convert(picker.bounds, to: canvas), menuFrame)
            XCTAssertEqual(picker.accessibilityValue() as? String, option)
        }
    }

    func testSegmentLabelsFollowNativePointerSelection() throws {
        var selections = [Int]()
        let control = WorkspaceSegments(["30 seconds", "60 seconds", "120 seconds"], selected: 0,
                                        label: "Scan interval") { selections.append($0) }
        let (window, canvas) = mount(Pref.options([Pref.valueRow("settings.interval", control)]), dark: true)
        defer { window.close() }
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(control.accessibilityLabel(), "Scan interval")
        XCTAssertEqual(control.trackingMode, .selectOne)
        XCTAssertEqual(control.focusRingType, .exterior)
        XCTAssertEqual(control.focusRingMaskBounds, control.bounds)
        XCTAssertEqual(control.frame.height, WorkspaceLayout.controlHeight, accuracy: 0.5)
        XCTAssertEqual(control.font, WorkspaceType.compactLabel)
        let captions = (control.layer?.sublayers ?? []).filter { $0.mask is CATextLayer }
        XCTAssertEqual(captions.count, control.segmentCount)
        for (index, caption) in captions.enumerated() {
            let text = try XCTUnwrap(caption.mask as? CATextLayer)
            let string = try XCTUnwrap(text.string as? NSAttributedString)
            XCTAssertEqual(control.label(forSegment: index), string.string)
            XCTAssertGreaterThanOrEqual(caption.frame.width, string.size().width)
            XCTAssertEqual(caption.frame.midX, control.bounds.width * (CGFloat(index) + 0.5) / 3, accuracy: 0.5)
            XCTAssertEqual(caption.frame.midY, control.bounds.midY, accuracy: 0.5)
            XCTAssertLessThanOrEqual(caption.frame.midY, control.bounds.midY)
            XCTAssertEqual(text.contentsScale, window.backingScaleFactor)
        }
        let original = control.convert(control.bounds, to: canvas)
        for index in [2, 1, 0] {
            let x = control.bounds.width * (CGFloat(index) + 0.5) / 3
            let point = NSPoint(x: x, y: control.bounds.midY)
            XCTAssertTrue(control.hitTest(control.convert(point, to: control.superview)) === control)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: control.convert(point, to: nil),
                                                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                  clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            }
            // Native segmented controls track through NSApplication's event queue.
            let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
            NSApp.postEvent(up, atStart: true)
            NSApp.postEvent(down, atStart: true)
            while let next = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .distantPast,
                                             inMode: .default, dequeue: true) {
                NSApp.sendEvent(next)
            }
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(control.selectedSegment, index)
            XCTAssertEqual(control.convert(control.bounds, to: canvas), original)
            control.effectiveAppearance.performAsCurrentDrawingAppearance {
                let ink = WorkspaceStyle.selectedText.cgColor
                XCTAssertEqual(captions.indices.filter { captions[$0].backgroundColor == ink }, [index])
            }
        }
        XCTAssertEqual(selections, [2, 1, 0])
    }

    func testWorkspaceControlTextKeepsContrastInBothAppearances() throws {
        func luminance(_ color: NSColor) throws -> CGFloat {
            let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        let pairs = [
            (WorkspaceStyle.controlText, WorkspaceStyle.controlWell),
            (WorkspaceStyle.controlSecondary, WorkspaceStyle.controlWell),
            (WorkspaceStyle.controlText, WorkspaceStyle.controlFace),
            (WorkspaceStyle.controlSecondary, WorkspaceStyle.controlFace),
            (WorkspaceStyle.selectedText, WorkspaceStyle.controlHighlight),
            (WorkspaceStyle.onSelection, WorkspaceStyle.selection)
        ]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                for (foreground, background) in pairs {
                    do {
                        let a = try luminance(foreground), b = try luminance(background)
                        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, name.rawValue)
                    } catch { XCTFail("Could not resolve workspace colors in \(name)") }
                }
            }
        }
    }

    func testWorkspaceCommandMenuKeepsItsTitleAndDispatchesOnce() throws {
        var formats: [String] = []
        let control = Pref.menu("Export", enabled: true, actions: [("JSON", { formats.append("JSON") }), ("CSV", { formats.append("CSV") })])
        let menu = try XCTUnwrap(control.menu)
        XCTAssertTrue(control.pullsDown)
        XCTAssertEqual(control.focusRingType, .exterior)
        XCTAssertEqual(control.itemTitles, ["Export", "JSON", "CSV"])
        XCTAssertEqual(control.accessibilityLabel(), "Export")
        menu.performActionForItem(at: 2)
        XCTAssertEqual(formats, ["CSV"])
        XCTAssertEqual(control.item(at: 0)?.title, "Export")
    }

    func testSharedSwitchInputAndAccessibility() throws {
        var values: [Bool] = []
        let control = Pref.toggle("settings.login", value: false) { values.append($0) }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        control.frame = .init(x: 48, y: 52, width: 40, height: 22)
        window.contentView?.addSubview(control)
        window.orderBack(nil)
        window.displayIfNeeded()
        XCTAssertEqual(control.accessibilitySubrole(), .switch)
        XCTAssertEqual(control.accessibilityLabel(), L("settings.login"))
        XCTAssertEqual((control.accessibilityValue() as? NSNumber)?.boolValue, false)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat = 11) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: control.convert(.init(x: x, y: y), to: nil),
                                              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1))
        }
        control.mouseDown(with: try event(.leftMouseDown, 9))
        control.mouseDragged(with: try event(.leftMouseDragged, 31))
        XCTAssertTrue(values.isEmpty)
        control.mouseUp(with: try event(.leftMouseUp, 31))
        XCTAssertEqual(values, [true])
        XCTAssertEqual((control.accessibilityValue() as? NSNumber)?.boolValue, true)
        control.mouseDown(with: try event(.leftMouseDown, 31))
        control.mouseDragged(with: try event(.leftMouseDragged, 7))
        control.mouseUp(with: try event(.leftMouseUp, 7, 55))
        XCTAssertEqual(values, [true], "Releasing away from the control cancels the change.")
        control.mouseDown(with: try event(.leftMouseDown, 31))
        control.mouseUp(with: try event(.leftMouseUp, 31))
        XCTAssertEqual(values, [true, false])
        control.performClick(nil)
        XCTAssertEqual(values, [true, false, true])
        control.isEnabled = false
        control.mouseDown(with: try event(.leftMouseDown, 8))
        control.mouseUp(with: try event(.leftMouseUp, 8))
        control.performClick(nil)
        XCTAssertEqual(values, [true, false, true])
        XCTAssertEqual(control.state, .on)
    }

    func testThemeChoiceChangesOnlyTheIsolatedPreference() async throws {
        let suite = "Tokenory.settings.theme." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        let original = HUDPreferences.shared.theme
        let choices = HUDThemeChoices(prefs)
        for compact in [false, true] {
            prefs.compact = compact
            await Task.yield()
            let buttons = choices.subviews.compactMap { $0 as? HUDThemeButton }
            XCTAssertEqual(buttons.map(\.theme), HUDTheme.allCases)
            let exposed = try XCTUnwrap(choices.accessibilityChildren()).compactMap { $0 as? HUDThemeButton }
            XCTAssertEqual(exposed, buttons)
            for button in buttons {
                XCTAssertTrue(button.isAccessibilityElement())
                XCTAssertEqual(button.accessibilityRole(), .radioButton)
                button.performClick(nil)
                for _ in 0..<40 where !button.selected { await Task.yield() }
                XCTAssertEqual(prefs.theme, button.theme)
                XCTAssertEqual(buttons.filter(\.selected).map(\.theme), [button.theme])
                XCTAssertEqual((button.accessibilityValue() as? NSNumber)?.boolValue, true)
                XCTAssertTrue(button.superview === choices, "Selecting a theme must retain the focused control.")
            }
        }
        XCTAssertEqual(HUDPreferences.shared.theme, original)
        XCTAssertFalse(prefs.anyEnabled)
    }

    func testLocationPresetsKeepCustomAnchorsUntilClicked() async throws {
        let suite = "Tokenory.settings.location." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        for speed in [false, true] {
            let anchor = HUDDockAnchor(edge: .left, along: 0.63)
            if speed { prefs.speedAnchor = anchor } else { prefs.anchor = anchor }
            let other = speed ? prefs.anchor : prefs.speedAnchor
            let screen = PrefPositions(prefs, speed: speed)
            let caption = try XCTUnwrap(screen.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertEqual(caption.stringValue, L("hud.position.custom"))
            XCTAssertNotEqual(caption.stringValue, "hud.position.custom")
            XCTAssertEqual(speed ? prefs.speedAnchor : prefs.anchor, anchor)
            let buttons = screen.subviews.compactMap { $0 as? PrefButton }
            XCTAssertEqual(buttons.count, HUDPlacement.allCases.count)
            for (item, button) in zip(HUDPlacement.allCases, buttons) {
                XCTAssertEqual(button.accessibilityLabel(), item.label)
                XCTAssertTrue(screen.bounds.contains(button.frame))
                XCTAssertGreaterThanOrEqual(button.frame.height, 24)
                button.performClick(nil)
                for _ in 0..<40 where caption.stringValue != item.label { await Task.yield() }
                XCTAssertEqual(caption.stringValue, item.label)
                XCTAssertEqual(speed ? prefs.speedAnchor : prefs.anchor, item.anchor)
                XCTAssertEqual(speed ? prefs.anchor : prefs.speedAnchor, other)
            }
        }
    }

    func testScanIntervalPreservesCustomChoiceUntilSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let prefs = PrefSession(store: UsageStore(directory: directory))
        prefs.collectionDraftInitialized = true
        prefs.interval = 90
        let custom = try XCTUnwrap(descendants(prefs.collectionOptions()).compactMap { $0 as? WorkspaceDropdown<Int> }.first)
        XCTAssertEqual(custom.selection, 90)
        XCTAssertEqual(custom.options, [30, 60, 120])
        XCTAssertEqual(prefs.interval, 90)
        prefs.interval = 60
        let choices = try XCTUnwrap(descendants(prefs.collectionOptions()).compactMap { $0 as? WorkspaceSegments }.first)
        XCTAssertEqual(choices.selectedSegment, 1)
        choices.selectedSegment = 2
        XCTAssertTrue(choices.sendAction(choices.action, to: choices.target))
        XCTAssertEqual(prefs.interval, 120)
        prefs.setOperationStatus(.pending, for: .saveCollection)
        let disabled = try XCTUnwrap(descendants(prefs.collectionOptions()).compactMap { $0 as? WorkspaceSegments }.first)
        XCTAssertFalse(disabled.isEnabled)
    }

    private func mount(_ body: NSView, dark: Bool) -> (NSWindow, NSView) {
        let canvas = PrefSurface(WorkspaceStyle.canvas)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 562, height: 412),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        body.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 24),
            body.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -24)
        ])
        window.orderBack(nil)
        canvas.layoutSubtreeIfNeeded()
        return (window, canvas)
    }

    func testLocalSourceSummariesKeepWarningsVisibleAndNormalStatusAccessible() async throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let sources: [SourceStatus] = [
            .init(client: "codex", status: "ok", files: 24, records: 121, errors: []),
            .init(client: "claude", status: "partial", files: 8, records: 48, errors: ["offline"]),
            .init(client: "antigravity", status: "ok", files: 2, records: 7, errors: [])
        ]
        let scan = ScanResult(startedAt: "", durationMs: 100, changed: 1, revision: 1, sources: sources)
        store.status = EngineStatus(scanning: false, lastScan: scan, dataDirectory: "", revision: 1, refreshingPrices: false)
        store.sources = .object(["coverage": .array(sources.enumerated().map { index, item in
            let count = Int64(5_000_000 / (index + 1))
            return .object(["client": .string(item.client), "source": .string(item.client),
                            "from": .string("2026-11-01"), "to": .string("2026-11-30"),
                            "tokens": .integer(count), "selectedTokens": .integer(count)])
        })])
        let prefs = PrefSession(store: store)
        let card = try XCTUnwrap(prefs.collectionCards().first { view in
            descendants(view).contains { $0.accessibilityIdentifier() == "settings-local-source-codex" }
        })
        let (window, canvas) = mount(card, dark: true)
        defer { window.close() }
        try await capture(canvas, named: "local-sources")
        let buttons = descendants(card).compactMap { $0 as? PrefButton }
        let healthy = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "settings-local-source-codex" })
        let partial = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "settings-local-source-claude" })
        XCTAssertTrue(healthy.accessibilityHelp()?.contains(L("source.ok")) == true)
        XCTAssertFalse(descendants(healthy).compactMap { $0 as? NSTextField }.contains { $0.stringValue == L("source.ok") })
        XCTAssertTrue(descendants(partial).compactMap { $0 as? NSTextField }.contains { $0.stringValue == L("status.partial_short") })
        XCTAssertEqual(healthy.frame.height, partial.frame.height, accuracy: 1)
        let column = try XCTUnwrap(descendants(card).first { $0.accessibilityIdentifier() == "settings-source-tokens" })
        for id in ["codex", "claude", "antigravity"] {
            let amount = try XCTUnwrap(descendants(card).first { $0.accessibilityIdentifier() == "settings-source-tokens-" + id })
            XCTAssertEqual(column.convert(column.bounds, to: card).maxX, amount.convert(amount.bounds, to: card).maxX, accuracy: 1)
        }
        partial.performClick(nil)
        for _ in 0..<30 where partial.isDescendant(of: card) { await Task.yield() }
        canvas.layoutSubtreeIfNeeded()
        XCTAssertTrue(prefs.expandedTools.contains("claude"))
        XCTAssertTrue(descendants(card).contains { $0.accessibilityLabel() == L("source.diagnostics") })
        try await capture(canvas, named: "local-sources-expanded")
    }

    private func checkCollectionLayout(language: String, dark: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let prefs = PrefSession(store: UsageStore(directory: directory))
        prefs.store.clients = [.init(id: "claude", name: "Claude Code", supportsExtraPaths: true, collectsAs: ["claude"])]
        prefs.store.settings = EngineSettings(homeDir: "/sample", intervalSeconds: 60, timezone: "UTC", extraScanPaths: [:])
        prefs.defaultScanPaths = ["claude": ["/sample/.claude/projects", "/sample-backup/.claude/transcripts"]]
        prefs.defaultPathsLoaded = true
        prefs.collectionDraftInitialized = true
        let body = Pref.column([prefs.collectionOptions(), prefs.pathCard()], gap: Pref.cardGap)
        let (window, canvas) = mount(body, dark: dark)
        defer { window.close() }
        try await capture(canvas, named: "interval-" + language + (dark ? "-dark" : "-light") + "-min")
        let controls = descendants(body)
        let picker = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceSegments }.first)
        let title = try XCTUnwrap(controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == L("settings.interval") })
        XCTAssertGreaterThanOrEqual(title.frame.width + 0.5, title.intrinsicContentSize.width)
        XCTAssertGreaterThanOrEqual(picker.frame.width + 0.5, picker.intrinsicContentSize.width)
        XCTAssertEqual(picker.selectedSegment, 1)
        let tool = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceDropdown<String> }.first)
        let save = try XCTUnwrap(controls.compactMap { $0 as? PrefButton }.first { $0.title == L("settings.save") })
        let paths = controls.compactMap { $0 as? NSTextField }
        let shorthand = try XCTUnwrap(paths.first { $0.toolTip == "/sample/.claude/projects" })
        XCTAssertEqual(shorthand.stringValue, "~/.claude/projects")
        XCTAssertTrue(paths.contains { $0.stringValue == "/sample-backup/.claude/transcripts" })
        let toolName = try XCTUnwrap(tool.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertGreaterThanOrEqual(toolName.frame.width + 0.5, toolName.intrinsicContentSize.width, language)
        checkControl(tool, in: body, name: language)
        checkControl(save, in: body, name: language)
        XCTAssertLessThanOrEqual(body.frame.maxY, canvas.bounds.maxY)
    }

    /// Match visible edges and type. Only selectors share a column; actions keep their content width.
    private func checkControl(_ control: NSControl, in content: NSView, name: String, trailing: Bool = true) {
        guard let parent = control.superview else { return XCTFail("Detached control: " + name) }
        let rect = parent.convert(control.alignmentRect(forFrame: control.frame), to: content)
        if let action = control as? WorkspaceButton, action.isWorkspaceAction {
            XCTAssertGreaterThanOrEqual(rect.width, WorkspaceBezel.actionWidth(action.title) - 0.5, name)
            XCTAssertEqual(action.font, WorkspaceType.control, name)
        } else {
            XCTAssertGreaterThanOrEqual(rect.width, Pref.menuWidth - 0.5, name)
        }
        XCTAssertEqual(rect.height, Pref.controlHeight, accuracy: 1, name)
        if trailing { XCTAssertEqual(rect.maxX, content.bounds.maxX - Pref.inset, accuracy: 1, name) }
    }

    private func checkCardSpacing(_ content: NSView, name: String) {
        let cards = descendants(content).compactMap { $0 as? PrefSurface }.filter {
            $0.radius == WorkspaceStyle.panelRadius && abs($0.bounds.width - content.bounds.width) < 1
        }.map { $0.convert($0.bounds, to: content) }.sorted { $0.minY < $1.minY }
        XCTAssertFalse(cards.isEmpty, name)
        for (before, after) in zip(cards, cards.dropFirst()) {
            XCTAssertEqual(after.minY - before.maxY, Pref.cardGap, accuracy: 1, name)
        }
    }

    func testPaneLayoutAtMinimumAndWideWidths() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        // An isolated IPC endpoint catches any accidental request without starting a worker.
        let engine = EngineClient(helper: directory.appending(path: "unused"), directory: directory, requestTimeout: .seconds(1))
        let (writer, socket) = try DashboardConnection.pair()
        let reader = DashboardConnection(socket: socket)
        defer { writer.disconnect() }
        await engine.useHost(writer)
        let end = Data("{}".utf8)
        let drained = expectation(description: "No ledger queries while comparing local settings")
        reader.read({ frame in
            if frame == end { drained.fulfill() }
            else { XCTFail("General, HUD and Mobile must not read the ledger.") }
        }, ended: {})
        try await checkPanes([.general, .hud, .mobile], store: UsageStore(engine: engine, directory: directory))
        writer.forward(end)
        await fulfillment(of: [drained], timeout: 2)
    }

    func testManagementPanesWithAnIsolatedBundledWorker() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let home = directory.appending(path: "empty-home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let store = UsageStore(directory: directory)
        let engine = store.engine
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: directory)
        }
        try JSONEncoder().encode(["homeDir": home.path]).write(to: directory.appending(path: "settings.json"))
        try await engine.start()
        store.connected = true
        try await checkPanes([.collection, .prices, .data], store: store)
        XCTAssertNotNil(store.settings)
        XCTAssertFalse(store.clients.isEmpty)
        let catalog = try XCTUnwrap(store.priceCatalog)
        XCTAssertFalse(catalog.providers.isEmpty)
        XCTAssertNil(store.sourcesError)
        let suite = "Tokenory.tests.prices." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "priceCatalog.usedOnly")
        let prefs = PrefSession(store: store, defaults: defaults)
        let pane = Pref.column(prefs.priceCards(), gap: Pref.cardGap)
        let all = try XCTUnwrap(descendants(pane).first { $0.accessibilityIdentifier() == "price-show-all" } as? NSButton)
        all.performClick(nil)
        XCTAssertFalse(prefs.usedOnly)
        XCTAssertFalse(defaults.bool(forKey: "priceCatalog.usedOnly"))
        for _ in 0..<20 where all.window == nil && all.isDescendant(of: pane) { await Task.yield() }
        XCTAssertFalse(all.isDescendant(of: pane))
        let (window, canvas) = mount(pane, dark: false)
        defer { window.close() }
        let provider = try XCTUnwrap(descendants(pane).compactMap { $0 as? PrefButton }.first {
            $0.accessibilityIdentifier().hasPrefix("price-provider-")
        })
        let arrow = try XCTUnwrap(provider.subviews.compactMap { $0 as? DesktopLineSymbol }.first)
        XCTAssertEqual(provider.frame.height, Pref.rowHeight, accuracy: 0.5)
        XCTAssertEqual(arrow.frame.maxX, provider.bounds.maxX, accuracy: 1)
        XCTAssertEqual(provider.accessibilityValue() as? String, L("state.collapsed"))
        try await capture(canvas, named: "rate-providers")
        provider.performClick(nil)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(provider.accessibilityValue() as? String, L("state.expanded"))
        try await capture(canvas, named: "rate-providers-expanded")
    }

    private func checkPanes(_ sections: [SettingsSection], store: UsageStore) async throws {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        let controller = SettingsView(store: store)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 880, height: 610),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "Tokenory.settings.test")
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.center()
        window.orderBack(nil)
        defer { window.close() }
        let root = controller.view
        let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let doc = try XCTUnwrap(scroll.documentView)
        for language in ["zh-Hans", "en"] {
            var local = saved
            local["appLanguage"] = language
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(local, forName: domain)
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
            for dark in [true, false] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                if sections.contains(.collection) { try await checkCollectionLayout(language: language, dark: dark) }
                for narrow in [true, false] {
                    window.setContentSize(narrow ? .init(width: 780, height: 520) : .init(width: 980, height: 720))
                    for section in sections {
                        controller.show(section, reload: true)
                        await Task.yield()
                        if section == .prices || section == .collection {
                            for _ in 0..<250 {
                                if section == .prices ? store.priceCatalog != nil : store.settings != nil { break }
                                try await Task.sleep(for: .milliseconds(10))
                            }
                        }
                        root.layoutSubtreeIfNeeded()
                        let name = [section.rawValue, language, dark ? "dark" : "light", narrow ? "min" : "wide"]
                            .joined(separator: "-")
                        try await capture(root, named: name)
                        XCTAssertEqual(doc.frame.width, scroll.contentView.bounds.width, accuracy: 0.5, name)
                        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.5, name)
                        let content = try XCTUnwrap(doc.subviews.compactMap { $0 as? NSStackView }.first)
                        checkCardSpacing(content, name: name)
                        let buttons = descendants(root).compactMap { $0 as? PrefButton }
                        for item in SettingsSection.allCases {
                            let nav = try XCTUnwrap(buttons.first { $0.identifier?.rawValue == "settings-" + item.rawValue })
                            XCTAssertEqual(nav.accessibilityLabel(), item.title, name)
                            XCTAssertGreaterThanOrEqual(nav.bounds.height, 32, name)
                            XCTAssertLessThanOrEqual(nav.convert(nav.bounds, to: root).maxX, scroll.frame.minX, name)
                        }
                        if section == .prices {
                            let picker = try XCTUnwrap(descendants(doc).first { $0.identifier?.rawValue == "price-catalog-scope" } as? NSControl)
                            checkControl(picker, in: content, name: name)
                            XCTAssertLessThanOrEqual(picker.convert(picker.bounds, to: doc).maxX, doc.bounds.maxX - 24)
                            let arrow = try XCTUnwrap(descendants(picker).compactMap { $0 as? DesktopLineSymbol }.first)
                            XCTAssertEqual(arrow.convert(arrow.bounds, to: picker).maxX, picker.bounds.maxX - 7, accuracy: 1)
                            XCTAssertLessThanOrEqual(arrow.frame.width, 14)
                        }
                        if section == .data {
                            let finder = try XCTUnwrap(descendants(doc).compactMap { $0 as? NSButton }.first { $0.title == L("data.finder") })
                            XCTAssertGreaterThanOrEqual(finder.frame.width + 1, finder.intrinsicContentSize.width)
                            let menu = try XCTUnwrap(descendants(doc).compactMap { $0 as? NSPopUpButton }.first)
                            let choose = try XCTUnwrap(descendants(doc).compactMap { $0 as? PrefButton }.first { $0.title == L("import.choose") })
                            for control in [finder, menu, choose] as [NSControl] { checkControl(control, in: content, name: name) }
                        }
                        if section == .collection, !store.cloud.availableForLedger {
                            let fields = descendants(doc).compactMap { $0 as? NSTextField }
                            XCTAssertFalse(fields.contains { $0.stringValue == L("source.sync_off") }, name)
                        }
                        if section == .mobile {
                            let fields = descendants(doc).compactMap { $0 as? NSTextField }
                            XCTAssertFalse(fields.contains { $0.stringValue == L("mobile.title") }, name)
                            let detail = try XCTUnwrap(fields.first { $0.stringValue == L("mobile.description") })
                            let panel = try XCTUnwrap(descendants(doc).compactMap { $0 as? MobileDownloadPanel }.first)
                            XCTAssertLessThan(detail.convert(detail.bounds, to: panel).maxY,
                                              panel.air.convert(panel.air.bounds, to: panel).minY, name)
                            let settings = try XCTUnwrap(descendants(doc).compactMap { $0 as? PrefButton }.first { $0.title == L("settings.data_and_sync") })
                            checkControl(settings, in: content, name: name)
                        }
                        if section == .general {
                            let controls = descendants(doc)
                            let styles = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceDropdown<MenuBarIconStyle> }.first)
                            let appearance = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceDropdown<AppAppearance> }.first)
                            let languages = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceDropdown<AppLanguage> }.first)
                            let dropdowns: [ActionButton] = [appearance, styles, languages]
                            for control in dropdowns {
                                checkControl(control, in: content, name: name)
                            }
                            let titleFrames = dropdowns.map { $0.convert($0.bounds, to: content) }
                            for (a, b) in zip(titleFrames, titleFrames.dropFirst()) {
                                XCTAssertEqual(abs(a.midY - b.midY), Pref.rowHeight + 1, accuracy: 1, name)
                            }
                            var actionRects: [NSRect] = []
                            for key in ["notice.review", "update.check"] {
                                let button = try XCTUnwrap(controls.compactMap { $0 as? PrefButton }.first { $0.title == L(key) })
                                checkControl(button, in: content, name: name, trailing: key == "update.check")
                                XCTAssertEqual(button.bounds.width, WorkspaceBezel.actionWidth(button.title), accuracy: 1, name)
                                XCTAssertLessThan(button.bounds.width, styles.bounds.width, name)
                                actionRects.append(button.convert(button.bounds, to: content))
                            }
                            XCTAssertEqual(actionRects[1].minX - actionRects[0].maxX, Pref.controlGap, accuracy: 0.5, name)
                            XCTAssertEqual(actionRects[1].midY, actionRects[0].midY, accuracy: 0.5, name)
                            let right = styles.convert(styles.bounds, to: doc).maxX
                            for control in [appearance, languages] as [ActionButton] {
                                XCTAssertNotNil(control.image)
                                XCTAssertEqual(control.convert(control.bounds, to: doc).maxX, right, accuracy: 0.5, name)
                                XCTAssertEqual(control.frame.width, styles.frame.width, accuracy: 0.5, name)
                            }
                            for toggle in controls.compactMap({ $0 as? PrefSwitch }) {
                                XCTAssertEqual(toggle.convert(toggle.bounds, to: doc).maxX, right, accuracy: 0.5, name)
                            }
                        }
                    }
                }
            }
        }
    }
}
