// [INPUT]: Isolated HUD preferences, simulated live reports and real AppKit panels.
// [OUTPUT]: A single menu-style surface while paired, split windows, speed details and timed collapse.
// [POS]: Integration coverage for the Liquid Glass panel lifecycle.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class GlassHUDTests: XCTestCase {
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

    private func click(_ face: MechanicalSpeedView) throws {
        let window = try XCTUnwrap(face.window)
        let center = face.convert(CGPoint(x: face.bounds.midX, y: face.bounds.midY), to: nil)
        let target = try XCTUnwrap(window.contentView?.hitTest(center))
        XCTAssertTrue(target === face)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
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
        let expanded = GlassHUDView.size(width: GlassHUDView.minimumWidth, compact: false, pair: .stacked)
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
        XCTAssertGreaterThan(face.convert(face.bounds, to: nil).midY, odo.convert(odo.bounds, to: nil).midY)
        try click(face)
        let details = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "speed-hud-details" && $0.isVisible })
        prefs.autoHideWhenIdle = true
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(merged())
        XCTAssertTrue(details.isVisible)
        try click(face)
        XCTAssertFalse(details.isVisible)
        try await eventually { !base.isVisible && hud.speedPanel?.isVisible == true }
        prefs.autoHideWhenIdle = false
        try await eventually { merged() }

        prefs.compact = true
        try await eventually { merged() && base.frame.height < stacked.height }
        let compact = base.frame
        XCTAssertEqual(compact.width, stacked.width)
        XCTAssertEqual(compact.minY, stacked.minY, accuracy: 1)
        prefs.pairing = .sideBySide
        try await eventually { merged() && base.frame.width > compact.width && base.frame.height < compact.height }
        let horizontal = base.frame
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
