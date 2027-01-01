// [INPUT]: Native paired panels, isolated settings and exact test values.
// [OUTPUT]: Fixed tube positions, leading blanks, cent placement, relay gating, localized theme previews, width and cooldown checks.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class NixieHUDTests: XCTestCase {
    private func summary(_ amount: Int64, cost: Double = 1234.56) -> UsageSummary {
        UsageSummary(tokens: amount,
            tokenBreakdown: TokenBreakdown(input: amount, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            knownEstimatedCostUsd: cost, unpricedTokens: 1, costStatus: "partial",
            recordCount: 1, activeDays: 1, partialDays: nil, requests: nil)
    }

    private func reading(_ amount: Int64, metric: HUDMetric = .tokens, day: String = "today") -> HUDReading {
        HUDReading(day: day, metric: metric, summary: summary(amount))
    }

    private func digits(_ view: NSView) -> [Int] {
        view.subviews.compactMap { $0 as? NixieTubeView }.sorted { $0.frame.minX < $1.frame.minX }.compactMap(\.digit)
    }

    func testDirectIgnitionAndLongValues() {
        for compact in [false, true] {
            let bay = NixieReadoutView(frame: NixieHardware.bay(compact: compact), compact: compact)
            XCTAssertFalse(bay.update(reading(123456), slots: 9, animated: true))
            XCTAssertTrue(bay.update(reading(123457), slots: 9, animated: true))
            XCTAssertTrue(bay.update(reading(123456789), slots: 9, animated: true))
            XCTAssertEqual(digits(bay), Array(1...9))
            XCTAssertFalse(bay.update(reading(1, metric: .cost), slots: 9, animated: true))
            XCTAssertEqual(digits(bay), Array(1...6))
            XCTAssertFalse(bay.update(reading(1), slots: 9, animated: true))
            XCTAssertFalse(bay.update(reading(2, day: "next"), slots: 9, animated: true))
            XCTAssertFalse(bay.update(reading(.max, day: "next"), slots: 19, animated: false))
            let size = NixieHardware.windowSize(compact: compact, slots: 19)
            XCTAssertEqual(size.width, NixieHardware.windowSize(compact: compact, slots: 19, speed: true).width)
            XCTAssertGreaterThan(size.width, NixieHardware.windowSize(compact: compact).width)
            bay.frame.size.width += size.width - NixieHardware.windowSize(compact: compact).width
            bay.layoutSubtreeIfNeeded()
            XCTAssertEqual(digits(bay), String(Int64.max).compactMap(\.wholeNumberValue))
            XCTAssertTrue(bay.subviews.allSatisfy { bay.bounds.contains($0.frame) })
            bay.settle()
        }
    }

    func testCompactChangesOnlyCaseHeight() {
        for count in [6, 8, 9, 10, 19] {
            let standard = NixieHardware.windowSize(compact: false, slots: count)
            let compact = NixieHardware.windowSize(compact: true, slots: count)
            XCTAssertEqual(standard.width, compact.width)
            XCTAssertEqual(standard.height, 98)
            XCTAssertEqual(compact.height, 56)
            XCTAssertEqual(NixieHardware.windowSize(compact: false, slots: count, speed: true),
                           NixieHardware.windowSize(compact: true, slots: count, speed: true))
        }
    }

    func testStandardAddsOnlyALeftSocketAtTenDigits() {
        let bay = NixieReadoutView(frame: NixieHardware.bay(compact: false), compact: false)
        func set(_ value: Int64) -> [NixieTubeView] {
            let count = NixieReadoutView.capacity(for: summary(value))
            let size = NixieHardware.windowSize(compact: false, slots: count)
            XCTAssertEqual(size.width, NixieHardware.windowSize(compact: false, slots: count, speed: true).width)
            bay.frame.size.width = size.width - 34
            _ = bay.update(reading(value), slots: count, animated: false)
            bay.layoutSubtreeIfNeeded()
            return bay.subviews.compactMap { $0 as? NixieTubeView }.sorted { $0.frame.minX < $1.frame.minX }
        }
        let initial = set(0)
        XCTAssertEqual(initial.count, 9)
        let positions = initial.map { $0.frame }
        for value: Int64 in [99_999_999, 100_000_000, 999_999_999] {
            let bank = set(value)
            XCTAssertEqual(bank, initial)
            XCTAssertEqual(bank.map { $0.frame }, positions)
        }
        let larger = set(1_000_000_000)
        XCTAssertEqual(larger.count, 10)
        XCTAssertEqual(Array(larger.dropFirst()), initial)
        XCTAssertTrue(larger.allSatisfy { $0.frame.width == 17 })
        XCTAssertEqual(initial.map { $0.frame }, positions.map { $0.offsetBy(dx: 21, dy: 0) })
    }

    func testSubDollarAmountsAndZero() {
        let bay = NixieReadoutView(frame: NixieHardware.bay(compact: false), compact: false)
        for (cost, expected) in [(0.0, [0, 0, 0]), (0.05, [0, 0, 5]), (1.20, [1, 2, 0])] {
            let totals = summary(0, cost: cost)
            let slots = NixieReadoutView.capacity(for: totals)
            _ = bay.update(HUDReading(day: "today", metric: .cost, summary: totals), slots: slots, animated: false)
            XCTAssertEqual(digits(bay), expected)
            _ = bay.update(HUDReading(day: "today", metric: .tokens, summary: totals), slots: slots, animated: false)
            XCTAssertEqual(digits(bay), [0])
        }
    }

    func testThemeSelectorFitsBothLanguages() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "appLanguage")
        defer {
            defaults.set(previous, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        for (language, appearance) in [("zh-Hans", NSAppearance.Name.darkAqua), ("en", .aqua)] {
            defaults.set(language, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
            let controller = SettingsView(store: UsageStore())
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 560),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            window.contentViewController = controller
            window.orderBack(nil)
            controller.show(.hud)
            for width: CGFloat in [780, 1100] {
                window.setContentSize(CGSize(width: width, height: 560))
                controller.view.layoutSubtreeIfNeeded()
                let picker = try XCTUnwrap(all(controller.view).compactMap { $0 as? HUDThemeChoices }.first)
                XCTAssertEqual(picker.accessibilityLabel(), L("hud.theme"))
                let buttons = picker.subviews.compactMap { $0 as? HUDThemeButton }
                XCTAssertEqual(buttons.map(\.theme), HUDTheme.allCases)
                XCTAssertEqual(buttons.filter(\.selected).map(\.theme), [HUDPreferences.shared.theme])
                XCTAssertEqual(buttons.first { $0.theme == .liquidGlass }?.label.stringValue,
                               language == "en" ? "Liquid Glass" : "液态玻璃")
                XCTAssertEqual(buttons.first { $0.theme == .nixie }?.label.stringValue, language == "en" ? "Nixie" : "辉光")
                for button in buttons {
                    XCTAssertEqual(button.accessibilityLabel(), button.theme.label)
                    XCTAssertGreaterThanOrEqual(button.label.frame.width, button.label.intrinsicContentSize.width)
                    XCTAssertTrue(picker.bounds.contains(button.frame))
                }
                XCTAssertEqual(picker.visibleRect.intersection(picker.bounds).width, picker.bounds.width, accuracy: 1)
            }
        }
    }

    func testPanels() throws {
        let suite = "Nixie-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = HUDPreferences(defaults: defaults)
        p.theme = .nixie
        p.volume = 0
        XCTAssertEqual(Localization.string("hud.theme.nixie", language: "zh-Hans"), "辉光")
        XCTAssertEqual(Localization.string("hud.theme.nixie", language: "en"), "Nixie")
        for compact in [false, true] {
            p.compact = compact
            let store = UsageStore()
            store.today = LiveUsage(revision: 1, summary: summary(12345678), clients: [])
            let odo = MechanicalHUDView(store: store, preferences: p, canPlaySound: { false })
            let speed = MechanicalSpeedView(preferences: p)
            let windows = [odo as NSView, speed as NSView].map { view in
                let panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
                panel.contentView = view
                panel.isOpaque = false
                panel.backgroundColor = .clear
                return panel
            }
            defer { windows.forEach { $0.orderOut(nil); $0.contentView = nil } }
            windows[0].setContentSize(NixieHardware.windowSize(compact: compact, slots: 9))
            windows[1].setContentSize(NixieHardware.windowSize(compact: compact, slots: 9, speed: true))
            odo.layoutSubtreeIfNeeded()
            let keys = odo.subviews.compactMap { $0 as? HUDKey }
            let bay = try XCTUnwrap(odo.subviews.compactMap { $0 as? NixieReadoutView }.first)
            let meter = try XCTUnwrap(speed.subviews.compactMap { $0 as? NixieSpeedView }.first)
            func assertLamps(_ expected: [Bool], file: StaticString = #filePath, line: UInt = #line) throws {
                windows[1].display()
                let image = try XCTUnwrap(meter.bitmapImageRepForCachingDisplay(in: meter.bounds))
                meter.cacheDisplay(in: meter.bounds, to: image)
                let lights = try XCTUnwrap(meter.layer?.sublayers)
                    .filter { $0.name == "nixie.fast" || $0.name == "nixie.channel" }
                    .sorted { $0.position.x < $1.position.x }
                let lit = try lights.map { light in
                    let x = light.position.x / meter.bounds.width
                    let y = light.position.y / meter.bounds.height
                    let center = try XCTUnwrap(image.colorAt(x: Int(x * CGFloat(image.pixelsWide)),
                                                            y: Int(y * CGFloat(image.pixelsHigh)))?.usingColorSpace(.sRGB))
                    return center.redComponent > 0.75
                }
                XCTAssertEqual(lit, expected, file: file, line: line)
            }
            XCTAssertEqual(odo.frame.width, speed.frame.width)
            XCTAssertEqual(keys.count, 2)
            for key in keys {
                XCTAssertFalse(key.frame.intersects(bay.frame))
                if compact { XCTAssertEqual(key.frame.height, bay.frame.height) }
            }
            func bank() -> [NixieTubeView] {
                bay.subviews.compactMap { $0 as? NixieTubeView }.sorted { $0.frame.minX < $1.frame.minX }
            }
            let original = bank()
            let positions = original.map(\.frame)
            XCTAssertEqual(original.count, 9)
            keys[0].performClick(nil)
            XCTAssertEqual(p.metric, .cost)
            keys[1].performClick(nil)
            XCTAssertTrue(p.soundEnabled)
            for metric in [HUDMetric.cost, .tokens] {
                p.metric = metric
                p.soundEnabled = metric == .cost
                odo.refresh()
                speed.update(speed: 128.2, count: 3, colors: [], fast: true, cooling: false)
                XCTAssertEqual(digits(meter), [1, 2, 8])
                odo.layoutSubtreeIfNeeded()
                XCTAssertEqual(bank(), original)
                XCTAssertEqual(bank().map(\.frame), positions)
                XCTAssertTrue(bank().allSatisfy { bay.bounds.contains($0.frame) })
                if metric == .cost {
                    XCTAssertTrue(bank().prefix(original.count - 6).allSatisfy { $0.digit == nil })
                }
                XCTAssertEqual(digits(bay), metric == .cost ? Array(1...6) : Array(1...8))
            }
            try assertLamps([true, true, true, false, false, true])
            speed.update(speed: 1245, count: 12, colors: [], fast: false, cooling: false)
            XCTAssertEqual(digits(meter), [1, 2, 4, 5])
            speed.update(speed: nil, count: 1, colors: [], fast: false, cooling: false)
            XCTAssertEqual(digits(meter), [0, 0, 0])
            speed.update(speed: nil, count: 0, colors: [], fast: false, cooling: true)
            XCTAssertEqual(digits(meter), [0, 0, 0])
            try assertLamps(Array(repeating: false, count: 6))
            XCTAssertFalse(bay.update(HUDReading(day: "today", metric: .cost, summary: nil), slots: 9, animated: true))
            XCTAssertTrue(digits(bay).isEmpty)
            XCTAssertEqual(bank(), original)
            XCTAssertEqual(bank().map(\.frame), positions)
            XCTAssertTrue(speed.hitTest(CGPoint(x: speed.bounds.midX, y: speed.bounds.midY)) === speed)
            speed.suspend()
        }
    }
}
