// [INPUT]: Isolated HUD preferences, simulated live reports and real AppKit panels.
// [OUTPUT]: A single menu-style surface while paired, split windows, speed details and timed collapse.
// [POS]: Integration coverage for the Liquid Glass panel lifecycle.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class GlassHUDTests: XCTestCase {
    func testCompactTokensFollowLanguageWithoutChangingExactReadings() throws {
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        func reading(_ tokens: Int64, metric: HUDMetric = .tokens) -> HUDReading {
            HUDReading(day: "today", metric: metric, summary: UsageSummary(tokens: tokens,
                tokenBreakdown: .init(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                knownEstimatedCostUsd: 1234.56, unpricedTokens: 0, costStatus: "complete",
                recordCount: 1, activeDays: 1, partialDays: nil, requests: 1))
        }
        for (tokens, language, expected) in [(Int64(189_170_000), en, "189.17M"), (175_230, en, "175.23K"),
            (10_202_300, zh, "1,020.23万"), (165_000_000, zh, "1.65亿"), (9_999, zh, "9,999"),
            (10_000, zh, "1万"), (1_500, en, "1.5K"), (0, en, "0"), (999_999, en, "1M"),
            (99_999_999, zh, "1亿"), (123_456, en, "123.46K")] {
            let value = reading(tokens)
            XCTAssertEqual(value.glassText(compact: true, locale: language), expected)
            XCTAssertEqual(value.glassText(compact: false, locale: language), value.formatted)
            XCTAssertEqual(value.value, tokens)
        }
        XCTAssertTrue(reading(165_001_000).glassSteps(from: 165_000_000, compact: true, locale: zh).isEmpty)
        XCTAssertEqual(reading(168_000_000).glassSteps(from: 165_000_000, compact: true, locale: zh).map { $0.1 },
                       ["1.66亿", "1.67亿", "1.68亿"])
        XCTAssertEqual(reading(Int64.max).glassSteps(from: 0, compact: false, locale: en).last?.0, Int64.max)
        XCTAssertEqual(reading(100, metric: .cost).glassText(compact: true, locale: zh), "$1,234.56")
        XCTAssertEqual(HUDReading(day: "", metric: .tokens, summary: nil).glassText(compact: true), "—")
    }

    func testRoundedDigitsKeepNaturalSeparatorsAndReflowEqualLengthValues() throws {
        let font = GlassHUDDigits.font(size: 19.5)
        XCTAssertEqual(font, NSFont(descriptor: try XCTUnwrap(NSFont.monospacedDigitSystemFont(
            ofSize: 19.5, weight: .semibold).fontDescriptor.withDesign(.rounded)), size: 19.5))
        func width(_ text: String) -> CGFloat { GlassHUDDigits.width(text, font: font) }
        XCTAssertEqual(width("111,111,111"), width("888,888,888"))
        XCTAssertLessThan(width("123,456,789"), width("12345678901"))
        let digits = GlassHUDDigits(frame: CGRect(x: 0, y: 0, width: 240, height: 54))
        digits.leading = true
        for value in ["12345", "$1.23", "123,456,789", "$123,456,789.00"] {
            digits.update(value, font: font, animated: false)
            let glyphs = try XCTUnwrap(digits.layer?.sublayers).compactMap { $0 as? CATextLayer }.filter { $0.opacity == 1 }
            XCTAssertEqual(glyphs.count, value.count)
            XCTAssertEqual(try XCTUnwrap(glyphs.first).frame.maxX, width(value), accuracy: 1.5)
        }
    }

    func testGlassTicksFollowIncrementAndStopOnMuteOrMetricChange() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let name = "GlassAudio-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.theme = .liquidGlass
        prefs.soundEnabled = true
        var ticks = 0
        let audio = HUDSound { _ in ticks += 1; return true }
        let store = UsageStore()
        func report(_ tokens: Int64) -> LiveUsage {
            let summary = UsageSummary(tokens: tokens, tokenBreakdown: .init(input: tokens, output: 0,
                cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 1, unpricedTokens: 0,
                costStatus: "complete", recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
            return LiveUsage(revision: tokens, summary: summary, clients: [])
        }
        store.today = report(100)
        let view = MechanicalHUDView(store: store, preferences: prefs, canPlaySound: { true }, audio: audio)
        let panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        let digits = try XCTUnwrap(view.subviews.compactMap { $0 as? GlassHUDDigits }.first)
        XCTAssertEqual(ticks, 0)
        store.today = report(128)
        view.refresh()
        XCTAssertEqual(digits.value, "107")
        XCTAssertEqual(ticks, 1)
        try await eventually { digits.value == "128" }
        XCTAssertEqual(ticks, 4)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(ticks, 4)
        store.today = report(129)
        view.refresh()
        XCTAssertEqual(digits.value, "129")
        XCTAssertEqual(ticks, 5)
        prefs.soundEnabled = false
        store.today = report(300)
        view.refresh()
        store.today = report(400)
        view.refresh()
        try await eventually { digits.value == "400" }
        XCTAssertEqual(ticks, 5)
        prefs.soundEnabled = true
        store.today = report(500)
        view.refresh()
        XCTAssertEqual(ticks, 6)
        prefs.metric = .cost
        view.refresh()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(digits.value, "$1.00")
        XCTAssertEqual(ticks, 6)
    }

    private actor Feed {
        var rows: [ConversationSummary] = []
        func set(_ values: [ConversationSummary]) { rows = values }
        func load() -> ConversationReport {
            .init(revision: 1, total: rows.count, sessions: rows, turns: [], details: [], timings: [])
        }
    }

    private func views<T: NSView>(_ type: T.Type, in panel: NSPanel?) -> [T] {
        func find(_ view: NSView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap(find)
        }
        guard let root = panel?.contentView else { return [] }
        root.layoutSubtreeIfNeeded()
        return find(root)
    }

    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Glass panel state did not settle", file: file, line: line)
    }

    private func click(_ face: MechanicalSpeedView, count: Int = 1) throws {
        let window = try XCTUnwrap(face.window)
        let center = face.convert(CGPoint(x: face.bounds.midX, y: face.bounds.midY), to: nil)
        let target = try XCTUnwrap(window.contentView?.hitTest(center))
        XCTAssertTrue(target === face)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: count, clickCount: count, pressure: 0))
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
    }

    func testGlassPairLayoutsDetailsAndCooldown() async throws {
        try await exercisePair(reduceMotion: true)
    }

    func testAnimatedGlassPairAndInterruptedCollapse() async throws {
        try await exercisePair(reduceMotion: false)
    }

    private func exercisePair(reduceMotion: Bool) async throws {
        let suite = "GlassHUD-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.theme = .liquidGlass
        prefs.enabled = true
        prefs.speedEnabled = true
        prefs.followPointer = false
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            prefs.placement = mouse.x > screen.frame.midX ? .bottomLeft : .bottomRight
        }
        let feed = Feed()
        await feed.set([.init(client: "codex", id: "glass", title: "Glass session", model: nil,
            lastMs: 0, expiresMs: Int64(Date.now.timeIntervalSince1970 * 1000) + 60_000, turnCount: 0,
            durationMs: 0, speed: 123.7, averageSpeed: nil, tokens: 0, cost: nil, partial: false,
            requests: nil, records: 0, children: [])])
        let conversations = ConversationStore { _ in await feed.load() }
        let hud = HUDController(preferences: prefs, store: UsageStore(conversations: conversations),
                                idleTimeout: .milliseconds(250), reduceMotion: { reduceMotion })
        hud.start()
        defer { hud.stop() }
        let base = try XCTUnwrap(hud.panel)
        func merged() -> Bool {
            base.isVisible && (hud.speedPanel === base || hud.speedPanel?.isVisible != true)
                && views(MenuBarSurface.self, in: base).count == 1
                && views(MechanicalHUDView.self, in: base).count == 1
                && views(MechanicalSpeedView.self, in: base).count == 1
        }
        let expanded = GlassHUDView.size(width: GlassHUDView.minimumWidth(false), compact: false, pair: .stacked)
        try await eventually { merged() && base.frame.height == expanded.height }
        if !reduceMotion {
            prefs.speedEnabled = false
            try await eventually { base.frame.height < expanded.height }
            prefs.speedEnabled = true
            try await eventually { merged() && base.frame.height == expanded.height }
            try await Task.sleep(for: .milliseconds(420))
            XCTAssertTrue(merged())
            XCTAssertEqual(base.frame.height, expanded.height)
            prefs.speedEnabled = false
            try await eventually { self.views(MechanicalSpeedView.self, in: base).isEmpty }
            XCTAssertEqual(base.frame.height, GlassHUDView.soloHeight(false) + 10)
            return
        }
        XCTAssertTrue(base.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(HUDPreferences(defaults: defaults).theme, .liquidGlass)
        let stacked = base.frame
        let face = try XCTUnwrap(views(MechanicalSpeedView.self, in: base).first)
        XCTAssertEqual(face.accessibilityValue() as? String, "124 tok/s")
        let odo = try XCTUnwrap(views(MechanicalHUDView.self, in: base).first)
        XCTAssertTrue(face.menu is HUDContextMenu)
        XCTAssertTrue(odo.menu is HUDContextMenu)
        XCTAssertGreaterThan(face.convert(face.bounds, to: nil).midY, odo.convert(odo.bounds, to: nil).midY)
        try click(face)
        let details = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "speed-hud-details" && $0.isVisible })
        prefs.autoHideWhenIdle = true
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(merged())
        XCTAssertTrue(details.isVisible)
        try click(face, count: 2)
        XCTAssertFalse(details.isVisible)
        try await eventually { !base.isVisible && hud.speedPanel?.isVisible == true }
        prefs.autoHideWhenIdle = false
        try await eventually { merged() }

        prefs.compact = true
        try await eventually { merged() && base.frame.height < stacked.height }
        let compact = base.frame
        XCTAssertEqual(compact.width, stacked.width - 32)
        XCTAssertEqual(views(MechanicalHUDView.self, in: base).first?.frame.width, compact.width)
        XCTAssertEqual(views(MechanicalSpeedView.self, in: base).first?.frame.width, compact.width)
        XCTAssertEqual(compact.minY, stacked.minY, accuracy: 1)
        prefs.pairing = .sideBySide
        try await eventually { merged() && base.frame.width > compact.width && base.frame.height < compact.height }
        let horizontal = base.frame
        XCTAssertEqual(horizontal.width, compact.width + 160)
        let left = try XCTUnwrap(views(MechanicalSpeedView.self, in: base).first)
        let right = try XCTUnwrap(views(MechanicalHUDView.self, in: base).first)
        XCTAssertLessThan(left.convert(left.bounds, to: nil).midX, right.convert(right.bounds, to: nil).midX)

        prefs.pairing = .independent
        try await eventually { hud.speedPanel !== base && hud.speedPanel?.isVisible == true && base.frame.width < horizontal.width }
        let solo = base.frame.size
        XCTAssertEqual(views(MenuBarSurface.self, in: base).count, 1)
        XCTAssertTrue(views(MechanicalSpeedView.self, in: base).isEmpty)
        XCTAssertEqual(views(MenuBarSurface.self, in: hud.speedPanel).count, 1)
        XCTAssertEqual(views(MechanicalSpeedView.self, in: hud.speedPanel).count, 1)
        XCTAssertEqual(hud.speedPanel?.frame.width, solo.width)
        XCTAssertEqual(solo.width, compact.width)

        prefs.enabled = false
        try await eventually { !base.isVisible && hud.speedPanel?.isVisible == true }
        XCTAssertEqual(views(MechanicalSpeedView.self, in: hud.speedPanel).first?.accessibilityValue() as? String, "124 tok/s")
        prefs.pairing = .stacked
        prefs.enabled = true
        try await eventually { merged() }
        prefs.theme = .mechanical
        try await eventually {
            base.contentView is MechanicalHUDView && hud.speedPanel?.contentView is MechanicalSpeedView
                && hud.speedPanel?.isVisible == true
        }
        prefs.theme = .liquidGlass
        try await eventually { merged() && base.frame.size == compact.size }
        let before = base.frame
        await feed.set([])
        conversations.changed()
        try await eventually { conversations.live.isEmpty }
        XCTAssertTrue(merged())
        try await Task.sleep(for: .milliseconds(3100))
        try await eventually { base.frame.size == solo && views(MechanicalSpeedView.self, in: base).isEmpty }
        XCTAssertTrue(base.isVisible)
        XCTAssertEqual(views(MenuBarSurface.self, in: base).count, 1)
        XCTAssertEqual(views(MechanicalHUDView.self, in: base).count, 1)
        XCTAssertEqual(base.frame.minY, before.minY, accuracy: 1)
    }
}
