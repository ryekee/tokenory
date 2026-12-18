// [INPUT]: Isolated preferences, a simulated worker, real nonactivating panels and synthetic displays.
// [OUTPUT]: Stable metric switching, paired motion, speed-only demand, live detail disclosure, stall deadlines, one-shot alerts, cooldown and preference regressions.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class PairedHUDTests: XCTestCase {
    private func row(_ id: String, speed: Double?, last: Int64 = 0) -> ConversationSummary {
        .init(client: "codex", id: id, title: "Conversation " + id, model: nil, lastMs: last,
              expiresMs: Int64(Date.now.timeIntervalSince1970 * 1000) + 60_000, turnCount: 0,
              durationMs: 0, speed: speed, averageSpeed: nil, tokens: 0, cost: nil, partial: false,
              requests: nil, records: 0, children: [.init(id: "child", name: "Worker", speed: 20, fast: false)])
    }

    func testStallDeadlinesAndOneShotRecovery() {
        let start: Int64 = 1_700_000_000_000
        let a = row("waiting", speed: nil, last: start)
        let b = row("running", speed: 88, last: start)
        func at(_ elapsed: Int64, _ rows: [ConversationSummary]) -> SpeedHUDReading {
            SpeedHUDReading(rows, now: Date(timeIntervalSince1970: Double(start + elapsed)/1000))
        }
        XCTAssertEqual(at(59_999, [a]).warning, 0)
        XCTAssertEqual(at(0, [a]).deadlineMs, start + 60_000)
        XCTAssertEqual(at(60_000, [a]).warning, 1)
        XCTAssertEqual(at(60_000, [a]).deadlineMs, start + 180_000)
        XCTAssertEqual(at(179_999, [a]).warning, 1)
        let red = at(180_000, [a,b])
        XCTAssertEqual(red.warning, 2)
        XCTAssertEqual(red.speed, 88)
        XCTAssertNil(red.deadlineMs)
        XCTAssertEqual(red.stalled, [a.conversationID: start])
        XCTAssertEqual(at(180_000, [row("zero", speed: 0, last: start)]).warning, 0)
        XCTAssertEqual(at(180_000, [row("waiting", speed: nil, last: start+179_000)]).warning, 0)
        var alerts = HUDStallAlerts()
        XCTAssertTrue(alerts.consume(red, uptime: 1))
        let batch = at(182_000, [a,b,row("other", speed: nil, last: start+2_000)])
        XCTAssertFalse(alerts.consume(batch, uptime: 3))
        XCTAssertFalse(alerts.consume(batch, uptime: 30))
        XCTAssertFalse(alerts.consume(at(200_000, [b]), uptime: 40))
        XCTAssertTrue(alerts.consume(at(400_000, [row("waiting", speed: nil, last: start+220_000)]), uptime: 221))
        XCTAssertEqual(SpeedHUDReading([a], now: .now.addingTimeInterval(100)).warning, 0)
    }

    func testStallWarningChangesWithoutPollingAndKeepsLiveSpeedVisible() async throws {
        actor Feed {
            var rows: [ConversationSummary] = []
            var reads = 0
            func set(_ next: [ConversationSummary]) { rows = next }
            func load() -> ConversationReport {
                reads += 1
                return .init(revision: 1, total: rows.count, sessions: rows, turns: [], details: [], timings: [])
            }
        }
        let feed = Feed()
        let store = ConversationStore { _ in await feed.load() }
        let name = "HUD-stall-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let p = HUDPreferences(defaults: defaults)
        p.enabled = false
        p.speedEnabled = true
        p.stallSoundEnabled = false
        let hud = HUDController(preferences: p, store: UsageStore(conversations: store), reduceMotion: { true })
        let active = row("fast", speed: 123)
        let waiting = row("idle", speed: nil, last: Int64(Date.now.timeIntervalSince1970 * 1000)-179_400)
        await feed.set([active,waiting])
        hud.start()
        defer { hud.stop() }
        func wait(_ predicate: () -> Bool) async throws {
            for _ in 0..<120 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Speed HUD did not settle")
        }
        try await wait { store.live.count == 2 }
        try await wait { hud.speedPanel?.isVisible == true }
        let face = try XCTUnwrap(hud.speedPanel?.contentView as? MechanicalSpeedView)
        try await wait { (face.accessibilityValue() as? String)?.contains(L("hud.stall.red")) == true }
        XCTAssertTrue(hud.speedPanel?.isVisible == true)
        let reads = await feed.reads
        XCTAssertEqual(reads, 1)
        await feed.set([active])
        store.changed()
        try await wait { face.accessibilityValue() as? String == "123 tok/s" }
        XCTAssertTrue(hud.speedPanel?.isVisible == true)
        XCTAssertTrue(hud.speedPanel?.contentView === face)
    }

    func testSumBeforeRoundingAndCooldownPause() {
        let reading = SpeedHUDReading([row("one", speed: 80.4), row("two", speed: 90.4)])
        XCTAssertEqual(reading.speed?.rounded(), 171)
        XCTAssertFalse(reading.fast)
        XCTAssertNil(SpeedHUDReading([row("x", speed: nil)]).speed)
        XCTAssertTrue(SpeedHUDReading(reading.sessions, now: .now.addingTimeInterval(90)).sessions.isEmpty)
        var timer = HUDCooldown()
        timer.begin()
        XCTAssertEqual(timer.resume(at: 1), 3)
        timer.pause(at: 2)
        XCTAssertEqual(timer.resume(at: 100), 2)
        timer.pause(at: 101.5)
        XCTAssertEqual(timer.resume(at: 200), 0.5)
    }

    func testAnchorsKeepEightPointsBetweenCases() {
        let bounds = CGRect(x: -1440, y: 50, width: 1440, height: 900)
        for placement in HUDPlacement.allCases {
            let size = MechanicalHUDView.windowSize(compact: true)
            let origin = placement.origin(in: bounds, screenFrame: bounds, size: size)
            let base = CGRect(origin: origin, size: size)
            let speed = MechanicalSpeedView.windowSize
            for mode in [HUDPairing.stacked, .sideBySide] {
                let p = HUDLayoutSolver.pairedSpeedOrigin(odometer: base, speed: speed,
                    anchor: placement.anchor, mode: mode, bounds: bounds)
                let s = CGRect(origin: p, size: speed)
                XCTAssertTrue(bounds.contains(s))
                let a = base.insetBy(dx: 5, dy: 5), b = s.insetBy(dx: 5, dy: 5)
                let gap = mode == .stacked ? max(a.minY-b.maxY, b.minY-a.maxY) : max(a.minX-b.maxX, b.minX-a.maxX)
                XCTAssertEqual(gap, 8, accuracy: 0.5)
            }
        }
    }

    func testSharedDemandRealPanelsAndRestoringSettings() async throws {
        actor Feed {
            var queries: [ConversationQuery] = []
            var rows: [ConversationSummary] = []
            func set(_ values: [ConversationSummary]) { rows = values }
            func load(_ query: ConversationQuery) -> ConversationReport {
                queries.append(query)
                return .init(revision: 1, total: rows.count, sessions: rows, turns: [], details: [], timings: [])
            }
        }
        let feed = Feed()
        await feed.set([row("one", speed: 123.7)])
        let conversations = ConversationStore { await feed.load($0) }
        let store = UsageStore(conversations: conversations)
        let name = "HUD-pair-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let p = HUDPreferences(defaults: defaults)
        XCTAssertFalse(p.compact || p.speedEnabled)
        p.enabled = true
        p.speedEnabled = true
        p.followPointer = false
        let hud = HUDController(preferences: p, store: store, reduceMotion: { true })
        hud.start()
        defer { hud.stop() }
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<100 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("HUD state did not settle")
        }
        try await wait { hud.speedPanel?.isVisible == true }
        let base = try XCTUnwrap(hud.panel)
        let speed = try XCTUnwrap(hud.speedPanel)
        let face = try XCTUnwrap(speed.contentView as? MechanicalSpeedView)
        XCTAssertEqual(face.accessibilityValue() as? String, "124 tok/s")
        XCTAssertEqual(speed.frame.minY - base.frame.maxY, -2, accuracy: 1)
        let first = await feed.queries
        XCTAssertEqual(first.map(\.speedOnly), [true])
        func click(_ count: Int = 1) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: CGPoint(x: face.bounds.midX, y: face.bounds.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: speed.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 0))
                if type == .leftMouseDown { face.mouseDown(with: event) } else { face.mouseUp(with: event) }
            }
        }
        var navigations = 0
        face.onAccessibilityOpenConversations = { navigations += 1 }
        try click()
        let popup = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "speed-hud-details" && $0.isVisible })
        func controls(_ view: NSView) -> [ActionButton] {
            (view as? ActionButton).map { [$0] } ?? view.subviews.flatMap(controls)
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(popup.contentView))
        XCTAssertTrue(views.contains { $0 is BrandIcon })
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("Conversation one"))
        XCTAssertFalse(labels.contains(clientName("codex")))
        let height = popup.frame.height
        let button = try XCTUnwrap(controls(try XCTUnwrap(popup.contentView)).last)
        button.invoke()
        XCTAssertGreaterThan(popup.frame.height, height)
        await conversations.prepareMenu()
        try click(2)
        XCTAssertFalse(popup.isVisible)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        XCTAssertEqual(navigations, 0)
        try click()
        try click(2)
        XCTAssertEqual(navigations, 0)
        XCTAssertFalse(NSApp.windows.contains { $0.identifier?.rawValue == "speed-hud-details" && $0.isVisible })
        try click(3)
        XCTAssertTrue(p.enabled && p.speedEnabled)
        conversations.setMenuVisible(false)
        let menu = try XCTUnwrap(face.menu as? HUDContextMenu)
        menu.menuNeedsUpdate(menu)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == L("hud.compact") }))
        try await wait { base.frame.width == 200 && speed.frame.width == base.frame.width }
        XCTAssertEqual(speed.frame.minX, base.frame.minX, accuracy: 0.5)
        XCTAssertEqual(speed.frame.maxX, base.frame.maxX, accuracy: 0.5)
        XCTAssertEqual(face.bounds.width, 200)
        let lamps = try XCTUnwrap(face.layer?.sublayers).filter { $0.bounds.height == 14 }
        XCTAssertEqual(lamps.count, 18)
        XCTAssertLessThan(try XCTUnwrap(lamps.last).frame.maxX, face.bounds.maxX - 16)
        XCTAssertEqual(p.theme, .mechanical)
        p.theme = .rams
        try await wait { base.frame.width == 208 && speed.frame.width == 208 && speed.frame.height == 114 }
        XCTAssertTrue(base.contentView?.subviews.contains { $0 is RamsFlapView } == true)
        XCTAssertEqual(HUDPreferences(defaults: defaults).theme, .rams)
        XCTAssertEqual(speed.contentView?.accessibilityValue() as? String, "124 tok/s")
        XCTAssertEqual(speed.frame.minX, base.frame.minX, accuracy: 0.5)
        p.compact = false
        try await wait { base.frame.width == 234 && speed.frame.width == base.frame.width }
        XCTAssertEqual(base.frame.height, 98)
        p.theme = .nixie
        try await wait { base.frame.width == 241 && speed.frame.width == 241 && speed.frame.height == 80 }
        XCTAssertEqual(HUDPreferences(defaults: defaults).theme, .nixie)
        XCTAssertEqual(speed.contentView?.accessibilityValue() as? String, "124 tok/s")
        p.compact = true
        try await wait { base.frame.width == 241 && speed.frame.width == 241 && base.frame.height == 56 }
        XCTAssertEqual(base.frame.minX, speed.frame.minX, accuracy: 0.5)
        // Either metric may need the wider case.
        let bay = try XCTUnwrap(base.contentView?.subviews.compactMap { $0 as? NixieReadoutView }.first)
        let toggle = try XCTUnwrap(base.contentView?.subviews.compactMap { $0 as? HUDKey }.first)
        for (tokens, cost) in [(Int64(123_456_789), 12.34), (123, 1_234_567.89)] {
            let summary = UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0,
                cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: cost, unpricedTokens: 0,
                costStatus: "complete", recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
            store.today = LiveUsage(revision: tokens, summary: summary, clients: [])
            let expected = NixieHardware.windowSize(compact: true, slots: 9).width
            try await wait { bay.accessibilityValue() as? String == HUDReading(day: "", metric: .tokens, summary: summary).formatted }
            for metric in [HUDMetric.cost, .tokens] {
                base.contentView?.layoutSubtreeIfNeeded()
                let slots = bay.subviews.compactMap { $0 as? NixieTubeView }
                XCTAssertEqual(slots.count, 9)
                let positions = slots.map(\.frame)
                let before = [base.frame, speed.frame, toggle.frame]
                toggle.performClick(nil)
                let target = HUDReading(day: "", metric: metric, summary: summary)
                try await wait { bay.accessibilityValue() as? String == target.formatted }
                base.contentView?.layoutSubtreeIfNeeded()
                let after = bay.subviews.compactMap { $0 as? NixieTubeView }
                XCTAssertEqual(after, slots)
                XCTAssertEqual(after.map(\.frame), positions)
                XCTAssertEqual([base.frame, speed.frame, toggle.frame], before)
                XCTAssertEqual(base.frame.width, expected)
                XCTAssertEqual(speed.frame.width, expected)
            }
        }
        store.today = nil
        p.compact = false
        p.theme = .mechanical
        try await wait { base.frame.width == 220 && speed.frame.width == 220 }
        p.compact = true
        p.pairing = .sideBySide
        try await wait { base.frame.height == 52 && speed.frame.maxX <= base.frame.minX + 3 }
        p.pairing = .independent
        try await wait { speed.frame.minY > base.frame.maxY }
        p.enabled = false
        try await wait { !base.isVisible && speed.isVisible }
        p.toggleGroup()
        try await wait { !speed.isVisible }
        p.toggleGroup()
        try await wait { speed.isVisible }
        let restored = HUDPreferences(defaults: defaults)
        XCTAssertTrue(restored.speedEnabled && restored.compact && !restored.enabled)
        let activeMenu = try XCTUnwrap(speed.contentView?.menu as? HUDContextMenu)
        activeMenu.menuWillOpen(activeMenu)
        await feed.set([])
        conversations.changed()
        try await wait { conversations.live.isEmpty }
        XCTAssertTrue(speed.isVisible)
        try await Task.sleep(for: .milliseconds(3200))
        XCTAssertTrue(speed.isVisible)
        activeMenu.menuDidClose(activeMenu)
        try await Task.sleep(for: .milliseconds(3200))
        XCTAssertFalse(speed.isVisible)
    }
}
