// [INPUT]: AppKit windows, fixture reports, collection states and native assets.
// [OUTPUT]: Verify hover-only dismissal and sidebar spacing, mobile sharing, copy layout, QR and version dismissal, menu rotation and disclosure in native windows, status item sizing, labels, layout, theme colors and interaction state.
// [POS]: Native presentation, trend redraw, bounded record restoration and window lifecycle regressions.
import AppKit
import CoreImage
import CoreText
import XCTest
@testable import Tokenory

final class PresentationDataTests: XCTestCase {
    @MainActor func testMobileDownloadUsesAppStoreURLForBothActions() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var shared: URL?
        let panel = MobileDownloadPanel(pasteboard: board) { shared = $0; return true }
        let buttons = panel.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        try XCTUnwrap(buttons.first { $0.toolTip == L("mobile.share") }).performClick(nil)
        XCTAssertEqual(shared, MobileDownloadRow.url)
        try XCTUnwrap(buttons.first { $0.toolTip == L("mobile.copy") }).performClick(nil)
        XCTAssertEqual(board.string(forType: .string), MobileDownloadRow.url.absoluteString)
        XCTAssertNil(panel.qr)
    }

    @MainActor func testMobileDownloadStaysUntilDismissedForThisVersion() throws {
        let suite = "Tokenory.Mobile.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let language = UserDefaults.standard.object(forKey: "appLanguage")
        defer {
            UserDefaults.standard.set(language, forKey: "appLanguage")
            defaults.removePersistentDomain(forName: suite)
        }
        for (lang, mode, width) in [("en", NSAppearance.Name.aqua, 128), ("zh-Hans", .darkAqua, 208),
                                   ("zh-Hans", .aqua, 128), ("en", .darkAqua, 208)] {
            UserDefaults.standard.set(lang, forKey: "appLanguage")
            let row = try XCTUnwrap(MobileDownloadRow(defaults: defaults, version: "1.0"))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 32),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: mode)
            window.contentView = row
            window.orderBack(nil)
            row.layoutSubtreeIfNeeded()
            XCTAssertEqual(row.phone.frame.minX, 10)
            XCTAssertEqual(row.caption.frame.minX + 2 - row.phone.frame.maxX, 8)
            XCTAssertLessThanOrEqual(row.caption.intrinsicContentSize.width + 2, row.caption.bounds.width)
            XCTAssertTrue(row.hitTest(NSPoint(x: 5, y: 16)) === row.download)
            XCTAssertTrue(row.hitTest(NSPoint(x: 36, y: 16)) === row.download)
            let hover = try XCTUnwrap(NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
            XCTAssertTrue(row.dismiss.isHidden)
            let originalFrame = row.caption.frame
            row.mouseEntered(with: hover)
            XCTAssertFalse(row.dismiss.isHidden)
            XCTAssertEqual(row.caption.frame, originalFrame)
            XCTAssertEqual(row.caption.stringValue, L(lang == "en" && width == 128 ? "mobile.compact" : "mobile.devices"))
            row.mouseExited(with: hover)
            XCTAssertTrue(row.dismiss.isHidden)
            XCTAssertFalse(row.dismiss.frame.intersects(row.download.frame))
            row.download.performClick(nil)
            let popup = try XCTUnwrap(row.download.popup)
            let panel = try XCTUnwrap(popup.contentViewController?.view as? MobileDownloadPanel)
            panel.layoutSubtreeIfNeeded()
            XCTAssertNil(panel.qr)
            XCTAssertNotNil(NSImage(named: "MobilePreview"))
            func button(_ key: String) throws -> NSButton {
                try XCTUnwrap(panel.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityLabel() == L(key)
                })
            }
            let controls = try ["mobile.share", "mobile.scan", "mobile.copy"].map { try button($0) }
            for (control, glyph) in zip(controls, [DesktopLineGlyph.airDrop, .qrCode, .copy]) {
                XCTAssertEqual(control.image?.tiffRepresentation, UI.line(glyph, size: 19).tiffRepresentation)
                XCTAssertNotNil(control.image)
                XCTAssertEqual(control.frame.height, 36)
            }
            if let service = NSSharingService(named: .sendViaAirDrop) {
                var scope = NSSharingService.SharingContentScope.item
                var rect = NSRect.zero
                var edge = NSRectEdge.minY
                XCTAssertTrue(panel.sharingService(service, sourceWindowForShareItems: [MobileDownloadRow.url],
                                                 sharingContentScope: &scope) === panel.window)
                XCTAssertTrue(panel.anchoringView(for: service, showRelativeTo: &rect, preferredEdge: &edge) === panel.air)
                XCTAssertEqual(rect, panel.air.bounds)
                XCTAssertEqual(edge, .maxX)
            }
            XCTAssertEqual(controls.map(\.title), [L("mobile.share"), "", ""])
            let labels = panel.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }
            for label in labels where !label.stringValue.isEmpty {
                XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.intrinsicContentSize.height)
                XCTAssertGreaterThanOrEqual(label.bounds.width + 1, label.intrinsicContentSize.width)
            }
            controls[1].performClick(nil)
            XCTAssertTrue(panel.showingCode)
            let qr = try XCTUnwrap(panel.qr)
            try button("mobile.back").performClick(nil)
            XCTAssertFalse(panel.showingCode)
            controls[1].performClick(nil)
            XCTAssertTrue(qr === panel.qr)
            let escape = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: try XCTUnwrap(panel.window).windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            NSApp.sendEvent(escape)
            XCTAssertFalse(panel.showingCode)
            XCTAssertTrue(popup.isShown)
            let data = try XCTUnwrap(qr.image?.tiffRepresentation)
            let code = try XCTUnwrap(CIImage(data: data))
            let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil))
            let result = detector.features(in: code).first as? CIQRCodeFeature
            XCTAssertEqual(result?.messageString, "https://apps.apple.com/app/id6838636706")
            popup.performClose(nil)
            XCTAssertFalse(row.isHidden)
        }
        let row = try XCTUnwrap(MobileDownloadRow(defaults: defaults, version: "1.0"))
        row.dismiss.performClick(nil)
        XCTAssertTrue(row.isHidden)
        XCTAssertNil(MobileDownloadRow(defaults: defaults, version: "1.0"))
        XCTAssertNotNil(MobileDownloadRow(defaults: defaults, version: "1.1"))
    }

    @MainActor func testImportHistoryAlignsWithHeadingAndTogglesFromTheWholeRow() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let session = PrefSession(store: store)
        store.sources = .object(["batches": .array([.object([
            "active": .bool(true), "id": .string("demo"),
            "preview": .object(["source": .string("codex"), "start": .string("2026-12-01"),
                                "end": .string("2026-12-02"), "tokens": .integer(100)])
        ])])])
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for expanded in [false, true] {
            let card = session.importCard().sized(500)
            card.frame.size = card.fittingSize
            card.layoutSubtreeIfNeeded()
            let controls = descendants(card)
            let labels = controls.compactMap { $0 as? NSTextField }
            let heading = try XCTUnwrap(labels.first { $0.stringValue == L("nav.imports") })
            let history = try XCTUnwrap(labels.first { $0.stringValue == L("import.batches") })
            XCTAssertEqual(history.convert(history.bounds, to: card).minX,
                           heading.convert(heading.bounds, to: card).minX, accuracy: 0.5)
            let buttons = controls.compactMap { $0 as? PrefButton }
            XCTAssertEqual(buttons.contains { $0.title == L("import.undo") }, expanded)
            let toggle = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == L("import.batches") })
            let arrow = try XCTUnwrap(descendants(toggle).compactMap { $0 as? NSImageView }.first)
            XCTAssertNotNil(arrow.image)
            XCTAssertGreaterThan(arrow.convert(arrow.bounds, to: card).minX, card.bounds.width - 48)
            toggle.performClick(nil)
            XCTAssertEqual(session.showBatches, !expanded)
        }
    }

    @MainActor func testAboutCardGivesTheAppNameEnoughWidth() throws {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.object(forKey: "appLanguage")
        defer { defaults.set(previousLanguage, forKey: "appLanguage") }
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = SettingsView(store: UsageStore(directory: location))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 880, height: 610),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered,
                              defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = controller
        window.orderBack(nil)
        let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)

        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }

        for (language, appearance) in [("zh-Hans", NSAppearance.Name.darkAqua), ("en", .aqua)] {
            defaults.set(language, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
            window.appearance = NSAppearance(named: appearance)
            controller.show(.general, reload: true)
            for width: CGFloat in [880, 780, 1100] {
                window.setContentSize(.init(width: width, height: 610))
                controller.view.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(scroll.contentView.bounds.width, 0)
                XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, accuracy: 0.5)
                let title = try XCTUnwrap(fields(in: controller.view).first { $0.stringValue == "Tokenory" })
                XCTAssertGreaterThanOrEqual(title.bounds.width + 0.5, title.intrinsicContentSize.width,
                                            "\(language) at \(width) pt")
            }
        }
    }

    @MainActor func testMenuBarIconStyleAndFootprint() async throws {
        let suite = "Tokenory.menu-style." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let controller = MenuBarController(store: store, defaults: defaults)
        let original = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            NSStatusBar.system.removeStatusItem(original)
            MenuBarIconStyle.hidden.save(to: defaults)
            defaults.removePersistentDomain(forName: suite)
        }
        XCTAssertEqual(MenuBarIconStyle.current(in: defaults), .color)
        let item = try XCTUnwrap(controller.item)
        let button = try XCTUnwrap(item.button)
        let image = try XCTUnwrap(button.image)
        original.button?.image = MenuBarIconStyle.color.image
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertFalse(image.isTemplate)
        XCTAssertTrue(image.isValid)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(item.length, NSStatusItem.variableLength)
        let width = try XCTUnwrap(button.window?.frame.width)
        let square = try XCTUnwrap(original.button?.window?.frame.width)
        XCTAssertLessThanOrEqual(width, square)
        XCTAssertEqual(image.alignmentRect, NSRect(x: 2, y: 0, width: 14, height: 18))
        XCTAssertEqual(button.cell?.imageRect(forBounds: button.bounds).size, image.alignmentRect.size)
        XCTAssertGreaterThanOrEqual(button.bounds.width, image.size.width)
        let reference = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        reference.button?.image = MenuBarIconStyle.color.image
        defer { NSStatusBar.system.removeStatusItem(reference) }
        try await Task.sleep(for: .milliseconds(140))
        let fullWidth = try XCTUnwrap(reference.button?.window?.frame.width)
        XCTAssertEqual(fullWidth - width, 4, accuracy: 0.5)
        print("Status item widths, square, default and compact", square, fullWidth, width)
        MenuBarIconStyle.monochrome.save(to: defaults)
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertTrue(controller.item === item)
        let template = try XCTUnwrap(button.image)
        XCTAssertTrue(template.isTemplate)
        XCTAssertTrue(template.isValid)
        XCTAssertEqual(template.size, image.size)
        XCTAssertEqual(button.window?.frame.width, width)
        XCTAssertEqual(MenuBarIconStyle.current(in: try XCTUnwrap(UserDefaults(suiteName: suite))), .monochrome)
        controller.show()
        MenuBarIconStyle.hidden.save(to: defaults)
        XCTAssertNil(controller.item)
        let restored = MenuBarController(store: store, defaults: defaults)
        XCTAssertNil(restored.item)
        MenuBarIconStyle.color.save(to: defaults)
        XCTAssertEqual(controller.item?.button?.image?.isTemplate, false)
        XCTAssertEqual(restored.item?.button?.image?.isTemplate, false)
        MenuBarIconStyle.hidden.save(to: defaults)
    }

    @MainActor func testMenuBarIconPickerInGeneralSettings() async throws {
        let previous = UserDefaults.standard.object(forKey: "appLanguage")
        defer { UserDefaults.standard.set(previous, forKey: "appLanguage") }
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        func capture(_ view: NSView, _ name: String) throws {
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            shot.name = name + ".png"
            shot.lifetime = .keepAlways
            add(shot)
        }
        for (language, appearance) in [("zh-Hans", NSAppearance.Name.darkAqua), ("en", .aqua)] {
            UserDefaults.standard.set(language, forKey: "appLanguage")
            let settings = SettingsView(store: store)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 780, height: 560),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            window.contentViewController = settings
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(180))
            try capture(settings.view, "general-" + language)
            let menu = try XCTUnwrap(descendants(settings.view).compactMap { $0 as? WorkspaceDropdown<MenuBarIconStyle> }.first)
            XCTAssertEqual(menu.selection, MenuBarIconStyle.current())
            XCTAssertEqual(menu.accessibilityLabel(), L("menubar.icon.title"))
            menu.performClick(nil)
            try await Task.sleep(for: .milliseconds(240))
            let picker = try XCTUnwrap(menu.popup?.contentViewController?.view)
            let choices = descendants(picker).compactMap { $0 as? ChoiceRow }
            XCTAssertEqual(choices.map(\.title), MenuBarIconStyle.allCases.map(\.title))
            XCTAssertEqual(choices.prefix(2).compactMap { $0.image?.isTemplate }, [false, true])
            XCTAssertTrue(choices.allSatisfy { $0.image?.size.width == 18 })
            try capture(picker, "styles-" + language)
            menu.popup?.close()
        }
    }

    @MainActor func testMenuRefreshRotatesClockwiseAroundButtonCenter() async throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        store.connected = true
        store.scanning = true
        let menu = MenuBarView(store: store)
        let window = NSWindow(contentRect: menu.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = menu
        menu.beginPresentation()
        defer { menu.endPresentation(); window.close() }
        window.orderFrontRegardless()
        menu.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(menu.subviews.first { $0.accessibilityIdentifier() == "menu-refresh-status" })
        let host = try XCTUnwrap(button.layer)
        let key = "tokenory.refresh.spin"
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertFalse(host.sublayers?.contains { $0.animation(forKey: key) != nil } == true)
            return
        }
        let icon = try XCTUnwrap(host.sublayers?.first { $0.animation(forKey: key) != nil })
        var vectors: [CGPoint] = []
        for index in 0..<6 {
            if index == 3 { menu.refresh() }
            try await Task.sleep(for: .milliseconds(45))
            let frame = try XCTUnwrap(icon.presentation())
            let parent = try XCTUnwrap(host.presentation())
            func screen(_ x: CGFloat) -> CGPoint {
                let point = frame.convert(CGPoint(x: x, y: frame.bounds.midY), to: parent)
                return window.convertPoint(toScreen: button.convert(point, to: nil))
            }
            let center = screen(frame.bounds.midX)
            let expected = window.convertPoint(toScreen: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
            XCTAssertEqual(center.x, expected.x, accuracy: 0.25)
            XCTAssertEqual(center.y, expected.y, accuracy: 0.25)
            let point = screen(frame.bounds.maxX)
            vectors.append(CGPoint(x: point.x - center.x, y: point.y - center.y))
        }
        // Screen y increases upwards. A clockwise arc sweeps a negative signed area.
        let sweep = zip(vectors, vectors.dropFirst()).reduce(CGFloat.zero) { sum, pair in
            sum + pair.0.x * pair.1.y - pair.0.y * pair.1.x
        }
        for (previous, next) in zip(vectors, vectors.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.x * next.y - previous.y * next.x, 0.01)
        }
        XCTAssertLessThan(sweep, -1, "Screen vectors: \(vectors)")
        store.scanning = false
        menu.refresh()
        XCTAssertNil(icon.animation(forKey: key))
        XCTAssertTrue(CATransform3DIsIdentity(icon.transform))
        store.scanning = true
        menu.refresh()
        XCTAssertNotNil(icon.animation(forKey: key))
        menu.endPresentation()
        XCTAssertNil(icon.animation(forKey: key))
    }

    @MainActor func testToolStripAnimatesInPlaceAndReversesFromCurrentFrame() async throws {
        let strip = MenuToolStrip(width: 360, reduceMotion: { false })
        let window = NSWindow(contentRect: strip.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let scroller = NSScrollView(frame: strip.bounds)
        scroller.documentView = strip
        window.contentView = scroller
        window.appearance = NSAppearance(named: .darkAqua)
        let clients = [UsageGroup(key: "codex", summary: summary(410_000_000, cost: 1)),
                       UsageGroup(key: "antigravity", summary: summary(19_093_500, cost: 1))]
        strip.update(clients)
        window.orderFrontRegardless()
        let wide = try XCTUnwrap(strip.subviews.first as? ActionButton)
        let small = try XCTUnwrap(strip.subviews.last as? ActionButton)
        let mark = try XCTUnwrap(wide.subviews.compactMap { $0 as? BrandIcon }.first)
        let name = try XCTUnwrap(wide.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment != .center })
        let original = strip.subviews.map(\.frame)
        let center = mark.frame.midX

        func snapshot(_ label: String) throws {
            XCTAssertEqual(small.frame.minX - wide.frame.maxX, MenuToolStrip.gap)
            XCTAssertEqual(small.frame.maxX, 360)
            XCTAssertEqual(strip.frame.height, MenuToolStrip.height)
            let bitmap = try XCTUnwrap(scroller.bitmapImageRepForCachingDisplay(in: scroller.bounds))
            scroller.cacheDisplay(in: scroller.bounds, to: bitmap)
            let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            shot.name = label + ".png"
            shot.lifetime = .keepAlways
            add(shot)
        }
        try snapshot("collapsed")
        wide.invoke()
        try await Task.sleep(for: .milliseconds(110))
        XCTAssertLessThan(mark.frame.midX, center)
        XCTAssertGreaterThan(name.alphaValue, 0)
        XCTAssertLessThan(name.alphaValue, 1)
        try snapshot("wide-opening")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(name.alphaValue, 1, accuracy: 0.001)
        try snapshot("wide-open")
        small.invoke()
        try await Task.sleep(for: .milliseconds(100))
        let intermediate = small.frame
        XCTAssertGreaterThan(intermediate.width, original[1].width)
        strip.update(clients)
        XCTAssertEqual(small.frame, intermediate)
        try snapshot("switching")
        try await Task.sleep(for: .milliseconds(160))
        let expanded = small.frame
        XCTAssertGreaterThan(expanded.width, intermediate.width)
        try snapshot("small-open")
        small.invoke()
        try await Task.sleep(for: .milliseconds(90))
        let closing = small.frame
        XCTAssertGreaterThan(closing.width, original[1].width)
        XCTAssertLessThan(closing.width, expanded.width)
        small.invoke()
        XCTAssertEqual(small.frame, closing)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(small.frame, expanded)
        small.invoke()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(strip.subviews.map(\.frame), original)
        XCTAssertNil(strip.selection)
        XCTAssertEqual(mark.frame.midX, center)
    }

    @MainActor func testToolStripAllocatesAllToolsAndExpandsInPlace() throws {
        let strip = MenuToolStrip(width: 360, reduceMotion: { true })
        let window = NSWindow(contentRect: strip.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroller = NSScrollView(frame: strip.bounds)
        scroller.documentView = strip
        window.contentView = scroller
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        let names = ["codex", "claude", "antigravity", "gemini", "copilot", "devin-cli"]
        func update(_ amounts: [Int64]) throws {
            let rows = amounts.enumerated().map { i, n in
                let usage = UsageSummary(tokens: n, tokenBreakdown: .init(input: n, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                         knownEstimatedCostUsd: nil, unpricedTokens: 0, costStatus: "complete",
                                         recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
                return UsageGroup(key: i < names.count ? names[i] : "tool-\(i)", summary: usage)
            }
            strip.update(rows)
            strip.layoutSubtreeIfNeeded()
            XCTAssertEqual(strip.subviews.count, amounts.count)
            var edge: CGFloat = 0
            for (index, button) in strip.subviews.enumerated() {
                XCTAssertEqual(button.frame.minX, edge + (index == 0 ? 0 : MenuToolStrip.gap))
                XCTAssertGreaterThanOrEqual(button.frame.width, 40)
                edge = button.frame.maxX
                let icon = try XCTUnwrap(button.subviews.compactMap { $0 as? BrandIcon }.first)
                let count = try XCTUnwrap(button.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment == .center })
                XCTAssertFalse(icon.isHidden || count.isHidden)
                XCTAssertLessThan(icon.frame.maxY, count.frame.minY)
                XCTAssertEqual(count.font?.pointSize, 10)
                if strip.selection == nil { XCTAssertEqual(icon.frame.midX, count.frame.midX, accuracy: 0.5) }
                for field in button.subviews.compactMap({ $0 as? NSTextField }) where !field.isHidden {
                    XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, field.frame.width + 0.5)
                    XCTAssertTrue(button.bounds.contains(field.frame))
                }
            }
            if !amounts.isEmpty { XCTAssertEqual(edge, strip.bounds.width) }
        }
        try update([300, 100])
        XCTAssertEqual(strip.subviews.map { $0.frame.width }, [266, 88])
        try update([0, 0, 0])
        XCTAssertEqual(strip.subviews.map { $0.frame.width }, [116, 116, 116])
        try update([1_000_000, 33_000, 100, 1])
        let tiny = try XCTUnwrap(strip.subviews.last as? NSButton)
        let collapsed = tiny.frame.width
        tiny.performClick(nil)
        XCTAssertEqual(strip.selection, "gemini")
        XCTAssertGreaterThan(tiny.frame.width, collapsed)
        try update([2_000_000, 900, 500, 10])
        XCTAssertEqual(strip.selection, "gemini")
        XCTAssertEqual(tiny.accessibilityValue() as? String, "10 toks")
        tiny.performClick(nil)
        XCTAssertNil(strip.selection)
        try update([1_000_000_000] + Array(repeating: 1, count: 40))
        let last = try XCTUnwrap(strip.subviews.last as? NSButton)
        last.performClick(nil)
        XCTAssertGreaterThan(last.frame.width, 70)
        XCTAssertTrue(strip.visibleRect.contains(last.frame))
        XCTAssertEqual(strip.frame.height, MenuToolStrip.height)
        try update([10])
        XCTAssertNil(strip.selection)
        try update([])
    }

    @MainActor func testOpenMenuKeepsItsFootprintAsReadingsAndErrorsChange() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 1, costStatus: "partial", recordCount: 1,
                                   activeDays: 1, partialDays: 1, requests: 1)
        func report(_ count: Int) -> LiveUsage {
            LiveUsage(revision: 1, summary: summary, clients: (0..<count).map { UsageGroup(key: "tool-\($0)", summary: summary) })
        }
        let host = MenuBarView(store: store)
        host.beginPresentation()
        func size() -> NSSize {
            host.refresh()
            host.layoutSubtreeIfNeeded()
            return host.fittingSize
        }
        let opening = size()
        XCTAssertEqual(opening.width, 400, accuracy: 1)
        store.today = report(0)
        let empty = size()
        store.today = report(1)
        let populated = size()
        XCTAssertEqual(populated.height - empty.height, 18 + MenuToolStrip.height, accuracy: 1)
        for count in [3, 20] {
            store.today = report(count)
            XCTAssertEqual(size().height, populated.height, accuracy: 1)
        }
        store.fail(NSError(domain: "MenuFixture", code: 1,
                           userInfo: [NSLocalizedDescriptionKey: String(repeating: "Failed to connect. ", count: 40)]))
        XCTAssertEqual(size().height, populated.height, accuracy: 1)
        let warning = host.subviews.first { $0.accessibilityIdentifier() == "workspace-warning" }
        let viewport = host.subviews.first { $0 is NSScrollView }
        XCTAssertEqual(warning?.isHidden, false)
        XCTAssertFalse(warning?.frame.intersects(viewport?.frame ?? .zero) == true)
        let originalFrame = viewport?.frame
        (warning as? ActionButton)?.invoke()
        _ = size()
        XCTAssertEqual(viewport?.frame, originalFrame)
        let recovery = host.subviews.first { $0.accessibilityIdentifier() == "menu-recovery" }
        XCTAssertNotNil(recovery)
        store.today = report(2)
        _ = size()
        XCTAssertTrue(recovery?.superview === host)
        XCTAssertTrue(host.collapseWarning())
        XCTAssertFalse(host.collapseWarning())
        XCTAssertEqual(size().height, populated.height, accuracy: 1)
        store.today = nil
        XCTAssertEqual(size().height, populated.height, accuracy: 1)
    }

    @MainActor func testPartialCollectionAndResumeInMenuAndNarrowSidebar() async throws {
        let suite = "Tokenory.ScanStatus.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let originalLanguage = UserDefaults.standard.object(forKey: "appLanguage")
        defer {
            UserDefaults.standard.set(originalLanguage, forKey: "appLanguage")
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(160, forKey: "dashboard.sidebarWidth")
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: suite))
        store.connected = true
        store.reportFilter = store.filter
        store.report = UsageReport(revision: 1, summary: summary(100, cost: 1), daily: [], clients: [], providers: [],
                                   models: [], details: [], hourly: nil)
        func scan(_ result: String) -> EngineStatus {
            let source = SourceStatus(client: "codex", status: result, files: 1, records: 1, errors: [])
            let last = ScanResult(startedAt: Date.now.addingTimeInterval(-150).ISO8601Format(), durationMs: 100,
                                  changed: 1, revision: 1, sources: [source])
            return EngineStatus(scanning: false, lastScan: last, dataDirectory: "", revision: 1, refreshingPrices: false)
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        for (language, appearance) in [("en", NSAppearance.Name.aqua), ("zh-Hans", .darkAqua)] {
            UserDefaults.standard.set(language, forKey: "appLanguage")
            store.status = scan("partial")
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 800, height: 560),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            let dashboard = DashboardView(store: store, defaults: defaults)
            dashboard.frame = try XCTUnwrap(window.contentView).bounds
            dashboard.layoutSubtreeIfNeeded()
            window.contentView = dashboard
            let overview = try XCTUnwrap(descendants(dashboard).compactMap { $0 as? OverviewView }.first)
            XCTAssertEqual(overview.frame.width, dashboard.bounds.width - 160)
            window.orderBack(nil)
            dashboard.layoutSubtreeIfNeeded()
            XCTAssertTrue(dashboard.updatesStatusTime)
            let menu = MenuBarView(store: store)
            menu.layoutSubtreeIfNeeded()
            let age = LF("menubar.updated_minutes_ago", Int64(2))
            let partial = L("status.partial_short")
            let field = try XCTUnwrap(descendants(dashboard).compactMap { $0 as? NSTextField }.first { $0.stringValue == partial })
            let sidebarButton = try XCTUnwrap(field.superview as? NSButton)
            XCTAssertGreaterThanOrEqual(field.bounds.width + 0.5, field.intrinsicContentSize.width)
            let menuButton = try XCTUnwrap(descendants(menu).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "menu-refresh-status"
            })
            let badge = try XCTUnwrap(menuButton.subviews.compactMap { $0 as? NSImageView }.first)
            XCTAssertNotNil(badge.image)
            XCTAssertFalse(badge.isHidden)
            XCTAssertEqual(menuButton.accessibilityValue() as? String, partial)
            for button in [sidebarButton, menuButton] {
                XCTAssertTrue(button.accessibilityLabel()?.contains(partial) == true)
                for hint in [age, L("action.scan")] {
                    XCTAssertTrue(button.accessibilityLabel()?.contains(hint) == true)
                    XCTAssertTrue(button.toolTip?.contains(hint) == true)
                }
            }
            dashboard.show(.details)
            window.setContentSize(.init(width: 1200, height: 710))
            dashboard.layoutSubtreeIfNeeded()
            dashboard.show(.overview)
            let scroll = try XCTUnwrap(overview.subviews.compactMap { $0 as? NSScrollView }.first)
            XCTAssertEqual(scroll.frame.width, dashboard.bounds.width - 160)
            store.dashboardIsVisible = false
            for _ in 0..<100 where dashboard.updatesStatusTime { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(dashboard.updatesStatusTime)
            store.status = scan("complete")
            menu.refresh()
            XCTAssertNil(badge.image)
            XCTAssertFalse(badge.isHidden)
            store.status = nil
            menu.refresh()
            XCTAssertTrue(badge.isHidden)
            store.status = scan("complete")
            store.dashboardIsVisible = true
            for _ in 0..<100 where !dashboard.updatesStatusTime { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(dashboard.updatesStatusTime)
            XCTAssertTrue(descendants(dashboard).compactMap { $0 as? NSTextField }.contains { $0.stringValue == age })
            window.contentView = nil
            XCTAssertFalse(dashboard.updatesStatusTime)
        }
    }

    @MainActor func testWarningPopoverFitsShortErrorsAndScrollsLongOrConcurrentErrors() {
        func size(_ messages: [String]) -> NSSize {
            WorkspaceWarningDetails(messages.map {
                WorkspaceWarning(title: "Couldn’t refresh", detail: $0, action: "Retry", retry: {})
            }).fittingSize
        }
        let short = size(["Service stopped"])
        let long = size([String(repeating: "Collection timed out. ", count: 80), "Report could not be refreshed"])
        XCTAssertEqual(short.width, long.width, accuracy: 1)
        XCTAssertGreaterThan(long.height, short.height + 60)
        XCTAssertLessThanOrEqual(long.height, 336)
    }

    @MainActor func testLineControlIconsAreDistinctNativeTemplates() throws {
        var artwork = Set<Data>()
        XCTAssertEqual(DesktopLineGlyph.conversation.assetName, "Line-message-circle")
        for glyph in DesktopLineGlyph.allCases {
            let icon = try XCTUnwrap(Bundle.main.image(forResource: NSImage.Name(glyph.assetName)), glyph.rawValue)
            XCTAssertTrue(icon.isTemplate, glyph.rawValue)
            let pixels = try XCTUnwrap(icon.tiffRepresentation, glyph.rawValue)
            XCTAssertTrue(artwork.insert(pixels).inserted, "Duplicate control artwork: \(glyph.rawValue)")
        }
    }

    @MainActor func testDesktopGlyphsHaveDistinctArtworkInBothAppearances() throws {
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            appearance.performAsCurrentDrawingAppearance {
                var seen: [Data: DesktopGlyph] = [:]
                for glyph in DesktopGlyph.allCases {
                    guard let icon = Bundle.main.image(forResource: NSImage.Name(glyph.assetName)),
                          let pixels = icon.tiffRepresentation else {
                        XCTFail("Missing artwork for \(glyph) in \(appearanceName)")
                        continue
                    }
                    let duplicate = seen.updateValue(glyph, forKey: pixels)
                    XCTAssertNil(duplicate, "\(glyph) shares artwork with \(String(describing: duplicate)) in \(appearanceName)")
                }
            }
        }
    }

    @MainActor func testDisplayNumberFontLoadsBundledFaceAndChineseUnits() throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "MapleMono-NF-CN-SemiBold", withExtension: "ttf"))
        XCTAssertNotNil(Bundle.main.url(forResource: "MapleMono-NF-CN-OFL", withExtension: "txt"))
        let font = DisplayNumberFont.native(size: 32)
        XCTAssertEqual(font.fontName, "MapleMono-NF-CN-SemiBold")
        let fontURL = CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL
        XCTAssertEqual(fontURL?.standardizedFileURL, resource.standardizedFileURL)

        let reading = NSAttributedString(string: "7.38亿 12.89万", attributes: [.font: font])
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(reading)) as? [CTRun] ?? []
        XCTAssertFalse(runs.isEmpty)
        for run in runs {
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            XCTAssertEqual(CTFontCopyPostScriptName(runFont) as String, font.fontName)
        }
    }

    @MainActor func testWorkspacePaletteMatchesApprovedLightAndDarkRoles() {
        let roles: [(NSAppearance.Name, [UInt32])] = [
            (.aqua, [0xF5F5F7, 0xFFFFFF, 0x1D1D1F, 0x6E6E73, 0x0A84FF, 0x10A37F,
                      0xE04F5F, 0xD99100, 0x5856D6, 0x0099B8, 0x7C7C88, 0x0071E3, 0xB25000]),
            (.darkAqua, [0x0E0E11, 0x17171C, 0xF5F5F7, 0x9898A2, 0x5C94FA, 0x4CDB90,
                     0xFF7A75, 0xFABE52, 0xAD8FFF, 0x52D1EB, 0x9A9AA6, 0x5C94FA, 0xFABE52])
        ]
        let filterLabel = WorkspaceStyle.lightFilterLabel.usingColorSpace(.sRGB)!
        XCTAssertEqual(filterLabel.redComponent, 89 / 255, accuracy: 0.001)
        XCTAssertEqual(filterLabel.greenComponent, 99 / 255, accuracy: 0.001)
        XCTAssertEqual(filterLabel.blueComponent, 110 / 255, accuracy: 0.001)
        for (scheme, expected) in roles {
            NSAppearance(named: scheme)!.performAsCurrentDrawingAppearance {
            let accent = NSColor(named: "AccentColor", bundle: .main)?.usingColorSpace(.sRGB)
            XCTAssertEqual(accent, WorkspaceStyle.selection.usingColorSpace(.sRGB))
            let colors = [WorkspaceStyle.canvas, WorkspaceStyle.surface,
                          WorkspaceStyle.text, WorkspaceStyle.subtext, WorkspaceStyle.localUsage,
                          WorkspaceStyle.otherDevices, WorkspaceStyle.costColor,
                          WorkspaceStyle.fastUsage, WorkspaceStyle.cacheRead,
                          WorkspaceStyle.cacheWrite, WorkspaceStyle.reasoningTokens, WorkspaceStyle.selection,
                          WorkspaceStyle.warning]
            XCTAssertEqual(colors.count, expected.count)
            for (color, rgb) in zip(colors, expected) {
                let resolved = color.usingColorSpace(.sRGB)!
                let actual = UInt32((resolved.redComponent * 255).rounded()) << 16
                    | UInt32((resolved.greenComponent * 255).rounded()) << 8 | UInt32((resolved.blueComponent * 255).rounded())
                XCTAssertEqual(actual, rgb, "Color in \(scheme)")
            }
            }
        }
    }

    func testOverviewDeviceSharesPartitionFastWithinEachSource() {
        func shares(_ total: Double, _ amount: Double, _ other: Double, _ fast: Double, _ otherFast: Double) -> [Double] {
            let pieces = OverviewShareSegments(total: total, amount: amount, other: other, fast: fast, otherFast: otherFast)
            return [pieces.localStandard, pieces.localFast, pieces.otherStandard, pieces.otherFast]
        }
        XCTAssertEqual(shares(200, 120, 50, 30, 20), [0.30, 0.05, 0.15, 0.10])
        XCTAssertEqual(shares(2, 1.25, 0.5, 0.375, 0.125), [0.25, 0.125, 0.1875, 0.0625])
        XCTAssertEqual(shares(80, 80, 0, 80, 0), [0, 1, 0, 0])
        XCTAssertEqual(shares(80, 80, 80, 80, 80), [0, 0, 0, 1])
        XCTAssertEqual(shares(80, 80, 24, 80, 24), [0, 0.7, 0, 0.3])
        XCTAssertEqual(shares(80, 80, 24, 0, 0), [0.7, 0, 0.3, 0])
        XCTAssertEqual(shares(0, 0, 0, 0, 0), [0, 0, 0, 0])
    }

    @MainActor func testLightCardsKeepShadowsOutsideTheirEdges() async throws {
        let host = TopView(frame: .init(x: 0, y: 0, width: 340, height: 100))
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        let dashboard = NativeCard(frame: .init(x: 10, y: 10, width: 150, height: 80))
        let settings = PrefSurface(WorkspaceStyle.surface, radius: 16, shadow: true)
        settings.frame = dashboard.frame.offsetBy(dx: 170, dy: 0)
        host.addSubview(dashboard)
        host.addSubview(settings)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        for card in [dashboard, settings] as [NSView] {
            let layer = try XCTUnwrap(card.layer)
            XCTAssertGreaterThan(layer.shadowOpacity, 0)
            XCTAssertFalse(layer.masksToBounds, "\(type(of: card))")
        }
    }

    @MainActor func testInactivePanelDropdownUsesTheNativeButtonBackground() throws {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 64))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        let panelView = NativeCard(frame: NSRect(x: 0, y: 0, width: 200, height: 64))
        view.addSubview(panelView)
        for (parent, x) in [(panelView as NSView, 18), (view, 218)] {
            let dropdown = WorkspaceDropdown(value: "All tools", options: ["All tools"], width: 126, title: { $0 }) { _ in }
            dropdown.frame = NSRect(x: x, y: 19, width: 126, height: 26)
            parent.addSubview(dropdown)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 64),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        window.setContentSize(NSSize(width: 400, height: 64))
        window.orderBack(nil)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)

        // Sample the empty face between the title and chevron, at the same point in both buttons.
        func face(at x: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x * bitmap.pixelsWide / 400, y: bitmap.pixelsHigh / 2)?
                .usingColorSpace(.sRGB))
        }
        let panel = try face(at: 115), native = try face(at: 315)
        XCTAssertEqual(panel.alphaComponent, native.alphaComponent, accuracy: 0.01)
        for (actual, expected) in [(panel.redComponent, native.redComponent),
                                   (panel.greenComponent, native.greenComponent),
                                   (panel.blueComponent, native.blueComponent)] {
            XCTAssertEqual(actual, expected, accuracy: 0.06)
        }
    }

    @MainActor func testModelHistoryFocusBrightensTheDateAndQuietsOtherMarksInBothAppearances() throws {
        let mark = NSColor(srgbRed: 0.20, green: 0.60, blue: 0.70, alpha: 1)
        let plot = CGRect(x: 0, y: 10, width: 120, height: 20)
        let focus = CGRect(x: 40, y: 10, width: 40, height: 20)

        func bitmap(in scheme: NSAppearance.Name, showsFocus: Bool) throws -> NSBitmapImageRep {
            let view = OVBox(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
            view.surface = mark
            view.corner = 0
            if showsFocus {
                let shade = ChartFocusShade(plot: plot, focus: focus)
                shade.frame = view.bounds
                view.addSubview(shade)
            }
            return try render(view, appearance: scheme, scale: 1)
        }

        func color(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }

        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
        }

        for scheme: NSAppearance.Name in [.aqua, .darkAqua] {
            let normal = try bitmap(in: scheme, showsFocus: false)
            let history = try bitmap(in: scheme, showsFocus: true)
            let surface = NSColor(rgb: scheme == .aqua ? 0xFFFFFF : 0x20182C)
            let rest = try color(normal, 60, 20)
            XCTAssertGreaterThan(try color(history, 60, 20).redComponent, rest.redComponent + 0.05)
            XCTAssertLessThan(distance(try color(history, 20, 20), surface), distance(rest, surface) * 0.75)
            XCTAssertLessThan(distance(try color(history, 100, 20), surface), distance(rest, surface) * 0.75)
            XCTAssertLessThan(distance(try color(history, 20, 5), rest), 0.02)
        }
    }

    @MainActor func testUsageHabitsHighlightsEvenThePeakBeforeShowingTheReadout() async throws {
        let hover = HoverDwell<Int>(delay: .seconds(30))
        defer { hover.update(nil) }
        let view = HabitsDistribution(title: "Period", values: [70, 100], labels: ["A", "B"],
                                      fullLabels: ["A", "B"], hover: hover)
        view.frame = NSRect(x: 0, y: 0, width: 160, height: 110)
        view.surface = WorkspaceStyle.surface
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 110),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.setContentSize(NSSize(width: 160, height: 110))
        window.orderBack(nil)
        let content = try XCTUnwrap(window.contentView)

        func marks() throws -> (first: NSColor, peak: NSColor) {
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            func sample(_ x: Int) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            }
            return (try sample(bitmap.pixelsWide / 4), try sample(3 * bitmap.pixelsWide / 4))
        }

        let rest = try marks()
        XCTAssertGreaterThan(rest.peak.blueComponent, rest.first.blueComponent + 0.1)
        hover.update(1)
        var emphasized = try marks()
        for _ in 0..<20 where emphasized.peak.redComponent < rest.peak.redComponent + 0.08 {
            try await Task.sleep(for: .milliseconds(20))
            emphasized = try marks()
        }
        XCTAssertNil(hover.readoutTarget)
        XCTAssertGreaterThan(emphasized.peak.redComponent, rest.peak.redComponent + 0.08)
        XCTAssertLessThan(emphasized.first.blueComponent, rest.first.blueComponent - 0.04)
    }

    @MainActor private func render(_ view: NSView, appearance: NSAppearance.Name, scale: Int) throws -> NSBitmapImageRep {
        let size = view.frame.size
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    @MainActor func testRankingBarPaintsBothFastPortionsAtFullHeight() throws {
        let bar = OverviewShareBar(total: 200, amount: 120, other: 50, fast: 30, otherFast: 20, height: 5)
        let view = OVBox(frame: NSRect(x: 0, y: 0, width: 220, height: 5))
        bar.frame = NSRect(x: 0, y: 0, width: 200, height: 5)
        view.addSubview(bar)
        let sample = OVBox(frame: NSRect(x: 200, y: 0, width: 20, height: 5))
        sample.surface = WorkspaceStyle.fastUsage
        sample.corner = 0
        view.addSubview(sample)
        let bitmap = try render(view, appearance: .aqua, scale: 2)
        XCTAssertEqual(bitmap.pixelsWide, 440)
        XCTAssertEqual(bitmap.pixelsHigh, 10)
        let fast = try XCTUnwrap(bitmap.colorAt(x: 420, y: 5)?.usingColorSpace(.sRGB))
        for y in [1, 5, 8] {
            // Pixel centers on both sides of each of the four source/mode boundaries.
            for (x, expectsFast) in [(118, false), (121, true), (138, true), (141, false),
                                     (198, false), (201, true), (226, true), (244, false)] {
                let value = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let distance = max(abs(value.redComponent - fast.redComponent),
                                   abs(value.greenComponent - fast.greenComponent),
                                   abs(value.blueComponent - fast.blueComponent))
                XCTAssertEqual(distance < 0.025, expectsFast, "pixel (\(x), \(y)): \(value), compared with \(fast)")
            }
        }
    }

    func testOverviewCountsDistinctUsedModelsAndShowsUnknownDevicePrices() {
        let used = summary(20, cost: 1), unpriced = summary(3, cost: nil), empty = summary(0, cost: nil)
        let groups = [UsageGroup(key: "shared", summary: used), UsageGroup(key: "shared", summary: used),
                      UsageGroup(key: "remote", summary: unpriced), UsageGroup(key: "unused", summary: empty)]
        let report = UsageReport(revision: 1, summary: used, daily: [], clients: [], providers: [],
                                 models: groups, details: [], hourly: nil)
        XCTAssertEqual(report.overviewModelCount, 2)
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: unpriced).cost, usd(nil))
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: nil).cost, usd(0))
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: empty).cost, usd(0))
    }

    @MainActor
    func testFilterRanksKeysByTokensAcrossTheSelectedMacs() {
        let local = [UsageGroup(key: "local", summary: summary(20, cost: nil)),
                     UsageGroup(key: "shared", summary: summary(10, cost: nil)),
                     UsageGroup(key: "another-local", summary: summary(10, cost: nil))]
        let remote = [UsageGroup(key: "remote", summary: summary(40, cost: nil)),
                      UsageGroup(key: "shared", summary: summary(40, cost: nil)),
                      UsageGroup(key: "another-remote", summary: summary(20, cost: nil))]

        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(local + remote),
                       ["shared", "remote", "another-remote", "local", "another-local"])
        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(local),
                       ["local", "another-local", "shared"])
        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(remote),
                       ["remote", "shared", "another-remote"])
    }

    @MainActor
    func testOverviewDeviceReadoutOrdersOtherMacsByNameThenID() {
        let rows = [OverviewDeviceRow(id: "total", name: "Total", summary: nil),
                    OverviewDeviceRow(id: "local", name: "This Mac", summary: nil),
                    OverviewDeviceRow(id: "remote:c", name: "Studio", summary: nil),
                    OverviewDeviceRow(id: "remote:a", name: "Studio", summary: nil),
                    OverviewDeviceRow(id: "remote:b", name: "Air", summary: nil)]

        XCTAssertEqual(OverviewDeviceReadout(rows: rows).rows.map(\.id),
                       ["total", "local", "remote:b", "remote:a", "remote:c"])
    }

    @MainActor
    func testStackedDeviceChartSegmentsShareOneBaseline() throws {
        let marks = DashboardChartMarks(
            bars: [.init(frame: CGRect(x: 10, y: 70, width: 14, height: 30), emphasized: true),
                   .init(frame: CGRect(x: 10, y: 25, width: 14, height: 45), emphasized: true, otherDevice: true)],
            series: [], dots: [], frameSize: CGSize(width: 120, height: 100),
            range: DashboardDateSpan(from: "2026-11-22", to: "2026-11-22"),
            animateRangeChanges: false, takeEntrance: { false },
            barColor: .systemBlue, lineColor: .systemPurple, otherDeviceColor: .systemTeal
        )
        let chart = DashboardChartMarks.PlotView()
        chart.update(marks)
        let layers = try XCTUnwrap(chart.layer?.sublayers?.first?.sublayers)
        XCTAssertEqual(layers.count, 2)
        XCTAssertEqual(layers[0].frame.maxY, layers[1].frame.minY)
        XCTAssertEqual(layers[1].frame.maxY, 75)
        XCTAssertNotEqual(layers[0].backgroundColor, layers[1].backgroundColor)
    }

    func testOdometerMovesHigherWheelsInTheCarryIntervalOnly() {
        let beforeCarry = OdometerPosition.between(from: 98, to: 102, progress: 0.125)
        let carry = OdometerPosition.between(from: 98, to: 102, progress: 0.375)
        let afterCarry = OdometerPosition.between(from: 98, to: 102, progress: 0.625)
        let places: [Int64] = [100, 10, 1]
        XCTAssertEqual(places.map { beforeCarry.digit(at: $0) }, [0, 9, 8.5])
        XCTAssertEqual(places.map { carry.digit(at: $0) }, [0.5, 9.5, 9.5])
        XCTAssertEqual(places.map { afterCarry.digit(at: $0) }, [1, 0, 0.5])

        let borrow = OdometerPosition.between(from: 102, to: 98, progress: 0.625)
        XCTAssertEqual(borrow, carry)
        XCTAssertEqual(places.map { borrow.wheel(at: $0, relativeTo: 102) }, [0.5, -0.5, -0.5])

        let largest = OdometerPosition.between(from: Int64.max - 5, to: Int64.max, progress: 0.5)
        XCTAssertEqual(largest.whole, Int64.max - 3)
        XCTAssertEqual(largest.fraction, 0.5)
        XCTAssertEqual(largest.digit(at: 1), 4.5)
    }

    func testDashboardReadoutsOnlyAnimateChangedValuesAcrossActiveDateRanges() {
        let first = DashboardDateSpan(from: "2026-11-17", to: "2026-11-17")
        let second = DashboardDateSpan(from: "2026-11-18", to: "2026-11-18")
        typealias Reading = DashboardRollingValue.Reading
        let old = Reading(text: "99", value: 99, range: first)
        XCTAssertTrue(Reading(text: "100", value: 100, range: second).animates(from: old))
        XCTAssertFalse(Reading(text: "100", value: 100, range: first).animates(from: old))
        XCTAssertFalse(Reading(text: "100", value: 100, range: nil).animates(from: old))
        XCTAssertFalse(Reading(text: "—", value: nil, range: second).animates(from: old))
        XCTAssertFalse(Reading(text: "99", value: 99.1, range: second).animates(from: old))
    }

    func testDashboardCounterCarriesCentsAndBorrowsAcrossDigitWidths() throws {
        let cents = try XCTUnwrap(DashboardOdometer(from: "$9.99", to: "$10.00"))
        XCTAssertEqual(cents.startText, "$09.99")
        XCTAssertEqual(cents.targetText, "$10.00")
        XCTAssertEqual(cents.ticks, 1)
        let half = cents.position(at: 0.5)
        let places = cents.columns.compactMap { column -> Int64? in
            if case let .wheel(place) = column { return place }
            return nil
        }
        XCTAssertEqual(places.map { half.digit(at: $0) }, [0.5, 9.5, 9.5, 9.5])

        let reverse = try XCTUnwrap(DashboardOdometer(from: "100", to: "99"))
        XCTAssertEqual(reverse.startText, "100")
        XCTAssertEqual(reverse.targetText, "099")
        XCTAssertEqual(reverse.position(at: 0.5).wheel(at: 10, relativeTo: reverse.rollStart), -0.5)
        XCTAssertEqual(reverse.position(at: 1).whole, 99)
    }

    func testDashboardCounterBoundsLargeChangesAndRequiresMatchingUnits() throws {
        let large = try XCTUnwrap(DashboardOdometer(from: "980.30万", to: "12.99万"))
        XCTAssertEqual(large.start, 98_030)
        XCTAssertEqual(large.target, 1_299)
        XCTAssertEqual(large.rollStart, 1_307)
        XCTAssertEqual(large.position(at: 1).whole, large.target)
        XCTAssertNil(DashboardOdometer(from: "9,999.99万", to: "1亿"))
    }

    func testChartOnlyGrowsOnMountWhenReturningFromEmptyAcrossRanges() {
        let populated = DashboardPlotPresence(range: DashboardDateSpan(from: "2026-11-18", to: "2026-11-18"),
                                              hasData: true)
        let empty = DashboardPlotPresence(range: DashboardDateSpan(from: "2026-11-17", to: "2026-11-17"),
                                          hasData: false)
        let transition = DashboardPlotTransition()
        XCTAssertFalse(transition.takeEntrance(populated))
        transition.commit(empty)
        transition.commit(populated)
        XCTAssertTrue(transition.takeEntrance(populated), "A renderer mounted after commit still gets the entrance.")
        XCTAssertFalse(transition.takeEntrance(populated), "Remounting the same range does not replay it.")

        let emptySameRange = DashboardPlotPresence(range: populated.range, hasData: false)
        transition.commit(emptySameRange)
        XCTAssertFalse(transition.takeEntrance(populated))

        transition.commit(empty)
        XCTAssertTrue(transition.takeEntrance(populated), "A renderer mounted before commit also gets the entrance.")
        transition.commit(populated)
        XCTAssertFalse(transition.takeEntrance(populated))
    }

    @MainActor
    func testChartRendererGrowsFromBaselineAndRevealsLineAfterEmptyRange() throws {
        let range = DashboardDateSpan(from: "2026-11-18", to: "2026-11-18")
        let emptyRange = DashboardDateSpan(from: "2026-11-17", to: "2026-11-17")
        let transition = DashboardPlotTransition()
        transition.commit(.init(range: emptyRange, hasData: false))
        let marks = DashboardChartMarks(
            bars: [.init(frame: CGRect(x: 20, y: 40, width: 12, height: 60), emphasized: true)],
            series: [[CGPoint(x: 20, y: 40), CGPoint(x: 50, y: 10)]], dots: [],
            frameSize: CGSize(width: 100, height: 100), range: range, animateRangeChanges: true,
            takeEntrance: { transition.takeEntrance(.init(range: range, hasData: true)) },
            barColor: .systemBlue, lineColor: .systemOrange
        )
        let chart = DashboardChartMarks.PlotView()
        chart.update(marks)
        let layers = try XCTUnwrap(chart.layer?.sublayers)
        let bar = try XCTUnwrap(layers.first?.sublayers?.first)
        let growth = try XCTUnwrap(bar.animation(forKey: "range") as? CABasicAnimation)
        XCTAssertEqual(growth.keyPath, "bounds.size.height")
        XCTAssertEqual(growth.fromValue as? Double, 0)
        XCTAssertEqual(growth.toValue as? Double, 60)
        XCTAssertEqual(bar.position, CGPoint(x: 20, y: 0))
        XCTAssertNotNil(layers.last?.mask?.animation(forKey: "range"))

        let remounted = DashboardChartMarks.PlotView()
        remounted.update(marks)
        XCTAssertNil(remounted.layer?.sublayers?.first?.sublayers?.first?.animation(forKey: "range"))
        XCTAssertNil(remounted.layer?.sublayers?.last?.mask)
    }

    private func summary(_ tokens: Int64, cost: Double?) -> UsageSummary {
        UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                     knownEstimatedCostUsd: cost, unpricedTokens: cost == nil ? tokens : 0,
                     costStatus: cost == nil ? "unknown" : "complete", recordCount: 1, activeDays: 1, partialDays: 0, requests: 1)
    }
    @MainActor func testTrendRedrawsCachedLabelsAndGridInTheCurrentAppearance() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let days = ["2026-01-01", "2026-01-02"].map { UsageGroup(key: $0, summary: summary(100, cost: 1)) }
        let report = UsageReport(revision: 1, summary: summary(200, cost: 2), daily: days, clients: [], providers: [],
                                 models: [], details: [], hourly: nil)
        let marks = DashboardChartMarks.PlotView()
        let chart = UsageTrendChart(width: 640, report: report, local: report, remote: [:], scope: .local,
                                    timeZone: store.systemTimeZone, filter: .init(from: days[0].key, to: days[1].key),
                                    store: store, marks: marks, transition: DashboardPlotTransition(), pinned: nil, animate: false)

        // Draw only the chart's vector layer. The plot marks are independent subviews.
        func pixels(in region: CGRect, dirty: CGRect) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: Int(region.width), height: Int(region.height),
                                                  bitsPerComponent: 8, bytesPerRow: Int(region.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -region.minX, y: region.maxY)
            context.scaleBy(x: 1, y: -1)
            context.clear(region)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            chart.effectiveAppearance.performAsCurrentDrawingAppearance { chart.draw(dirty) }
            return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * context.height)
        }

        let plot = marks.frame
        let label = CGRect(x: 0, y: floor(plot.midY) - 9, width: floor(plot.minX), height: 20)
        let grid = CGRect(x: 100, y: floor(plot.midY) - 2, width: 300, height: 5)
        for region in [label, grid] {
            chart.appearance = NSAppearance(named: .aqua)
            let light = try pixels(in: region, dirty: chart.bounds)
            XCTAssertTrue(light.contains { $0 != 0 })
            XCTAssertEqual(try pixels(in: region, dirty: region), light)
            chart.appearance = NSAppearance(named: .darkAqua)
            let dark = try pixels(in: region, dirty: region)
            XCTAssertTrue(dark.contains { $0 != 0 })
            XCTAssertNotEqual(dark, light)
            XCTAssertEqual(try pixels(in: region, dirty: chart.bounds), dark)
            XCTAssertTrue(try pixels(in: region, dirty: .init(x: 0, y: 0, width: 50, height: 10)).allSatisfy { $0 == 0 })
        }
    }

    func testHourlyPlotPreservesUnknownCostsAndFutureHours() {
        let hours = HourlyUsage(buckets: [
            UsageGroup(key: "2026-11-06T00:00:00+08:00", summary: summary(100, cost: nil)),
            UsageGroup(key: "2026-11-06T01:00:00+08:00", summary: summary(200, cost: 0.5))
        ], unallocated: summary(20, cost: nil))
        let report = UsageReport(revision: 1, summary: summary(320, cost: 0.5), daily: [], clients: [], providers: [], models: [], details: [], hourly: hours)
        let now = ISO8601DateFormatter().date(from: "2026-11-05T18:20:00Z")!
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        let trend = UsageTrend(report: report, filter: UsageFilter(from: "2026-11-06", to: "2026-11-06"), now: now, timeZone: zone)
        XCTAssertTrue(trend.hourly)
        XCTAssertEqual(trend.points.count, 24)
        XCTAssertEqual(trend.unallocatedTokens, 20)
        XCTAssertEqual(trend.domain.lowerBound, Localization.date("2026-11-06", timeZone: zone))
        XCTAssertEqual(trend.domain.upperBound, Localization.date("2026-11-07", timeZone: zone))
        XCTAssertNil(trend.points[0].cost)
        XCTAssertEqual(trend.points[0].tokens, 100)
        XCTAssertEqual(trend.points[1].cost, 0.5)
        XCTAssertEqual(trend.points[2].tokens, 0)
        XCTAssertEqual(trend.points[2].cost, 0)
        XCTAssertNil(trend.points[3].tokens)
        XCTAssertNil(trend.points[3].cost)
        XCTAssertTrue(trend.points[23].isFuture)
        XCTAssertGreaterThanOrEqual(trend.tokenMaximum, 200)
        XCTAssertGreaterThanOrEqual(trend.costMaximum, 0.5)
    }
    func testHourlyPlotKeepsBothRepeatedHoursOnFallBack() {
        let day = "2026-11-01"
        let zone = TimeZone(identifier: "America/New_York")!
        let hours = HourlyUsage(buckets: [
            UsageGroup(key: "2026-11-01T01:00:00-04:00", summary: summary(100, cost: 1)),
            UsageGroup(key: "2026-11-01T01:00:00-05:00", summary: summary(200, cost: 2))
        ], unallocated: summary(0, cost: 0))
        let report = UsageReport(revision: 1, summary: summary(300, cost: 3), daily: [], clients: [],
                                 providers: [], models: [], details: [], hourly: hours)
        let end = Localization.date("2026-11-02", timeZone: zone)!
        let trend = UsageTrend(report: report, filter: UsageFilter(from: day, to: day), now: end, timeZone: zone)
        XCTAssertEqual(trend.points.count, 25)
        XCTAssertEqual(trend.points[1].tokens, 100)
        XCTAssertEqual(trend.points[2].tokens, 200)
        XCTAssertEqual(trend.domain.upperBound, end)
    }
    func testCostLinesBreakAtUnknownPricesAndMissingDates() {
        let days = [
            UsageGroup(key: "2026-11-01", summary: summary(10, cost: 1)),
            UsageGroup(key: "2026-11-02", summary: summary(20, cost: nil)),
            UsageGroup(key: "2026-11-03", summary: summary(30, cost: 2)),
            UsageGroup(key: "2026-11-05", summary: summary(40, cost: 3))
        ]
        let report = UsageReport(revision: 1, summary: summary(100, cost: 6), daily: days, clients: [], providers: [], models: [], details: [], hourly: nil)
        let trend = UsageTrend(report: report, filter: UsageFilter(), now: Localization.date("2026-11-06")!)
        XCTAssertFalse(trend.hourly)
        XCTAssertNil(trend.points[1].cost)
        XCTAssertNotEqual(trend.points[0].costSegment, trend.points[2].costSegment)
        XCTAssertNotEqual(trend.points[2].costSegment, trend.points[3].costSegment)
    }
    func testSettingsPathCleanupHandlesAliasesAndExistingDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "logs")
        let link = root.appending(path: "alias")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let old = ["unchanged": [target.path, link.path]]
        let draft = ["codex": "~/alias\n~/other\n~/other/\n~/extra",
                     "claude": "~/logs\n~/alias\n~/other",
                     "unchanged": old["unchanged"]!.joined(separator: "\n")]
        let check = CollectionPathCheck(draft: draft, saved: old, defaults: ["codex": [target.path]], home: root.path)
        let cleaned = await check.cleaned()
        XCTAssertEqual(cleaned["codex"], "~/other\n~/extra")
        XCTAssertEqual(cleaned["claude"], "~/logs\n~/other")
        XCTAssertEqual(cleaned["unchanged"], draft["unchanged"])
        XCTAssertEqual(CollectionPathCheck.expanded(cleaned, home: root.path)["codex"],
                       [root.path + "/other", root.path + "/extra"])
    }

    func testPriceSettingsCanReadSnapshotOnlyCatalogs() async throws {
        let entry: JSONValue = .object(["provider": .string("openai"), "model": .string("a"), "rates": .object([:]),
                                        "allowFast": .bool(false), "explicitFree": .bool(false)])
        let current: JSONValue = .object(["id": .string("s1"), "snapshot": .object(["entries": .array([entry])])])
        let old = try await PriceCatalogPresentation.prepare(.object(["current": current]))
        XCTAssertEqual(old.snapshotID, "s1")
        XCTAssertEqual(old.providers.first?.groups.first?.id, "a")
        let empty = try await PriceCatalogPresentation.prepare(.object(["current": current, "catalog": .array([])]))
        XCTAssertTrue(empty.providers.isEmpty)
    }

    func testPriceGroupingIncludesProviderTiersAndSchedules() {
        let base: [String: Double?] = ["input_cost_per_token": 0.000001, "output_cost_per_token": 0.000005]
        let entries = [
            PriceCatalogEntry(provider: "openai", model: "model-a", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-alias", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "anthropic", model: "model-b", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-tiered", rates: base.merging(["input_cost_per_token_above_272k_tokens": 0.000002]) { _, new in new }, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-scheduled", rates: base, schedule: "special", allowFast: false, explicitFree: false)
        ]
        let providers = PriceProviderGroup.make(entries)
        XCTAssertEqual(providers.count, 2)
        let openai = providers.first { $0.id == "openai" }!
        XCTAssertEqual(openai.groups.count, 3)
        XCTAssertEqual(openai.groups.first { $0.entries.count == 2 }?.entries.map(\.model), ["model-a", "model-alias"])
        XCTAssertEqual(providers.first { $0.id == "anthropic" }?.groups.count, 1)
    }

    func testRecordsPageItemsKeepTheirSlotCountAndSemanticIDsWhilePaging() {
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 0, pageCount: 5),
            [.page(0), .page(1), .page(2), .page(3), .page(4)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 2, pageCount: 10),
            [.page(0), .page(1), .page(2), .page(3), .page(4), .trailingEllipsis, .page(9)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 4, pageCount: 10),
            [.page(0), .leadingEllipsis, .page(3), .page(4), .page(5), .trailingEllipsis, .page(9)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 7, pageCount: 10),
            [.page(0), .leadingEllipsis, .page(5), .page(6), .page(7), .page(8), .page(9)]
        )
        for count in [2, 7, 8, 10, 1_000_000] {
            for page in [0, 1, count / 2, count - 2, count - 1] {
                let items = RecordsView.PageItem.make(page: page, pageCount: count)
                XCTAssertEqual(items.count, min(count, 7))
                XCTAssertEqual(Set(items).count, items.count)
                XCTAssertTrue(items.contains(.page(page)))
            }
        }
        XCTAssertNil(DashboardMotion.duration(DashboardMotion.tabDuration, reduceMotion: true))
        XCTAssertNotNil(DashboardMotion.duration(DashboardMotion.tabDuration, reduceMotion: false))
    }

    @MainActor func testFilterButtonSizeIsIndependentOfCountAndScanIndicator() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func size(isSpeed: Bool) -> CGSize {
            let button = DashboardFilterButton(store: store, scopeChange: { _ in })
            button.refresh(speed: isSpeed, scope: nil)
            return button.intrinsicContentSize
        }
        let initial = size(isSpeed: false)
        store.filter.client = "codex"
        XCTAssertEqual(size(isSpeed: false), initial)
        store.filter.model = "model"
        store.filter.provider = "provider"
        XCTAssertEqual(size(isSpeed: false), initial)
        store.turnClient = "codex"
        store.turnAnalytics = TurnPresentation(report: .init(revision: 1, models: [], turns: []))
        store.turnsLoading = true
        XCTAssertEqual(size(isSpeed: true), initial)
    }

    @MainActor func testRecordRestorationConstrainsBothAxesWhenTheWindowOrRowsChange() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let usage = summary(100, cost: 1)
        let rows = (0..<24).map { index in
            UsageDetail(source: "test", batchId: "batch", key: String(index), client: "codex", provider: "openai",
                        model: "m", date: "2026-12-02", timezone: nil, sessionId: nil, timestampMs: nil,
                        tokens: usage.tokenBreakdown, requests: 1, sourceCostUsd: nil, estimatedCostUsd: nil,
                        costBasis: nil, priceSnapshotId: nil, metadata: .null)
        }
        let report = UsageReport(revision: 1, summary: usage, daily: [], clients: [], providers: [],
                                 models: [], details: rows, hourly: nil)
        let workspace = RecordWorkspace(store: store, report: report, openDatePicker: {})
        workspace.frame = .init(x: 0, y: 0, width: 400, height: 360)
        workspace.layoutSubtreeIfNeeded()
        func restore(_ point: NSPoint) -> NSPoint {
            workspace.restore(.init(filter: store.reportSelection, position: point, selectedID: nil))
            return workspace.restoration().position
        }
        XCTAssertEqual(restore(.init(x: -30, y: -60)), .zero)
        let end = restore(.init(x: 10_000, y: 10_000))
        XCTAssertGreaterThan(end.x, 0)
        XCTAssertGreaterThan(end.y, 0)
        XCTAssertLessThanOrEqual(end.x, 512)
        XCTAssertLessThanOrEqual(end.y, 24 * 39)
        workspace.frame.size = .init(width: 760, height: 1400)
        XCTAssertEqual(restore(end), .zero)
    }

    @MainActor func testRecordsFooterKeepsItsHeightNearTheWrapThreshold() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let tokens = TokenBreakdown(input: 1, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let summary = UsageSummary(tokens: 50_000_000, tokenBreakdown: tokens, knownEstimatedCostUsd: 0,
                                   unpricedTokens: 0, costStatus: "complete", recordCount: 50_000_000, activeDays: 1,
                                   partialDays: 0, requests: 50_000_000)
        let detail = UsageDetail(source: "test", batchId: "batch", key: "one", client: "codex", provider: "openai",
                                 model: "m", date: "2026-12-02", timezone: nil, sessionId: nil, timestampMs: nil,
                                 tokens: tokens, requests: 1, sourceCostUsd: nil, estimatedCostUsd: nil, costBasis: nil,
                                 priceSnapshotId: nil, metadata: .null)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [],
                                 details: [detail], hourly: nil)
        func height(width: CGFloat, page: Int) -> CGFloat {
            store.reportFilter = .init(offset: page * 50, limit: 50)
            let view = RecordsView(store: store, report: report, isActive: false, selectedID: nil, compactColumns: false,
                                   openDetail: { _ in }, openDatePicker: {})
            return view.footerHeight(width: width)
        }
        XCTAssertGreaterThan(height(width: 500, page: 0), height(width: 1000, page: 0))
        for width: CGFloat in [500, 620, 700, 760, 1000] {
            let initial = height(width: width, page: 0)
            for page in [2, 499_999, 999_999] {
                XCTAssertEqual(height(width: width, page: page), initial, accuracy: 0.5)
            }
        }
    }

    @MainActor func testRecordColumnsAndTemplateIconsFitNarrowDarkWindows() async throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let record = UsageDetail(source: "fixture", batchId: "one", key: "first", client: "codex", provider: "openai",
                                 model: "gpt-5-codex", date: "2026-01-02", timezone: "Asia/Shanghai", sessionId: nil,
                                 timestampMs: nil, tokens: .init(input: 300, output: 740, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                 requests: 1, sourceCostUsd: nil, estimatedCostUsd: 1.68, costBasis: nil, priceSnapshotId: nil,
                                 metadata: .null)
        let report = UsageReport(revision: 1, summary: summary(1040, cost: 1.68), daily: [], clients: [], providers: [],
                                 models: [], details: [record], hourly: nil)
        let list = RecordsView(store: store, report: report, isActive: true, selectedID: nil,
                               compactColumns: false, openDetail: { _ in }, openDatePicker: {})
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 566, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = TopView(frame: try XCTUnwrap(window.contentView).bounds)
        window.contentView = host
        list.frame = host.bounds
        list.autoresizingMask = [.width, .height]
        host.addSubview(list)
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        for width: CGFloat in [566, 940, 516] {
            window.setContentSize(.init(width: width, height: 480))
            list.layoutSubtreeIfNeeded()
            list.displayIfNeeded()
            let views = descendants(list)
            let table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.first)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
            let row = cell.convert(cell.bounds, to: list)
            XCTAssertLessThanOrEqual(row.maxX, width + 1)
            let readings = views.compactMap { $0 as? DashboardRollingValue }
            XCTAssertEqual(readings.count, 3)
            let cost = try XCTUnwrap(readings.last)
            XCTAssertLessThanOrEqual(cost.convert(cost.bounds, to: list).maxX, width - 10)
            XCTAssertGreaterThanOrEqual(cost.bounds.width, cost.intrinsicContentSize.width)
            let icons = cell.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
            XCTAssertEqual(icons.count, 2)
            XCTAssertTrue(icons.allSatisfy { $0.image?.isTemplate == true && $0.contentTintColor == NSColor.labelColor })
            XCTAssertTrue(icons.allSatisfy { $0.bounds.size == NSSize(width: 14, height: 14) })
        }
        // Leave room around the list, as in the dashboard. AppKit clips a window's root view.
        list.frame = host.bounds.insetBy(dx: 12, dy: 12)
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThan(try XCTUnwrap(list.layer).shadowOpacity, 0)
        XCTAssertEqual(list.layer?.masksToBounds, false)
        let clipping = try XCTUnwrap(list.subviews.first { $0.layer?.masksToBounds == true })
        XCTAssertEqual(clipping.layer?.cornerRadius, list.radius)
        XCTAssertEqual(clipping.frame, list.bounds)
    }

    @MainActor func testLongRecordModelKeepsFastVisibleAndItsFullTitleSelectable() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let name = "shared-provider-model-family-long-production-name-2026-12-10-xhigh"
        let record = UsageDetail(source: "fixture", batchId: "one", key: "first", client: "codex", provider: "openai",
                                 model: name, date: "2026-01-02", timezone: nil, sessionId: nil,
                                 timestampMs: nil, tokens: .init(input: 300, output: 740, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                 requests: 1, sourceCostUsd: nil, estimatedCostUsd: 1.68, costBasis: nil, priceSnapshotId: nil,
                                 metadata: .object(["inferenceSpeed": .object(["speed": .string("fast"), "source": .string("reported")])]))
        let report = UsageReport(revision: 1, summary: summary(1040, cost: 1.68), daily: [], clients: [], providers: [],
                                 models: [], details: [record], hourly: nil)
        let workspace = RecordWorkspace(store: store, report: report, openDatePicker: {})
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 516, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = workspace
        window.orderBack(nil)
        workspace.layoutSubtreeIfNeeded()

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let table = try XCTUnwrap(descendants(workspace).compactMap { $0 as? NSTableView }.first)
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let badge = try XCTUnwrap(cell.subviews.first { $0.identifier?.rawValue == "Tokenory.record.fast" })
        XCTAssertFalse(badge.isHidden)
        XCTAssertTrue(cell.bounds.contains(badge.frame))
        XCTAssertTrue(cell.accessibilityLabel()?.contains(name) == true)

        window.setContentSize(.init(width: 1000, height: 480))
        workspace.layoutSubtreeIfNeeded()
        workspace.select(record)
        workspace.layoutSubtreeIfNeeded()
        let title = try XCTUnwrap(descendants(workspace).compactMap { $0 as? NSTextField }.first { $0.stringValue == name })
        XCTAssertTrue(title.isSelectable)
        XCTAssertEqual(title.lineBreakMode, .byTruncatingMiddle)
        XCTAssertLessThan(title.frame.width, title.intrinsicContentSize.width)
        XCTAssertEqual(title.toolTip, name)
    }
}
