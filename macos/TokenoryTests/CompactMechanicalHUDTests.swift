// [INPUT]: Isolated HUD preferences, native compact view and long ledger readings.
// [OUTPUT]: Speaker confirmation, compact tray alignment, exact integer capacity and anchored trailing key frames.
// [POS]: Exercise the real drum and button views without enabling a desktop HUD.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class CompactMechanicalHUDTests: XCTestCase {
    func testCompactMetricAndSpeakerHaveSeparateHitAreasAndResizeWithLongReadings() throws {
        let suite = "CompactHUD-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.compact = true
        prefs.volume = 0.5
        var previews: [TimeInterval] = []
        let audio = HUDSound { player in
            previews.append(player.duration)
            return true
        }
        let view = MechanicalHUDView(store: UsageStore(), preferences: prefs, canPlaySound: { false }, audio: audio)
        let panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = view
        defer { panel.contentView = nil }
        XCTAssertEqual(view.bounds.size, CGSize(width: 200, height: 52))
        let keys = view.subviews.compactMap { $0 as? HUDKey }
        XCTAssertEqual(keys.count, 2)
        let metric = try XCTUnwrap(keys.first)
        let sound = try XCTUnwrap(keys.last)
        XCTAssertEqual(metric.frame.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(sound.frame.size, metric.frame.size)
        XCTAssertFalse(metric.frame.intersects(sound.frame))
        XCTAssertEqual(metric.cap.size, CGSize(width: 19, height: 22))
        XCTAssertEqual(sound.cap.size, CGSize(width: 19, height: 22))
        for key in keys {
            XCTAssertEqual(key.cap.midX, key.bounds.midX)
            XCTAssertEqual(key.cap.midY, key.bounds.midY)
        }
        metric.performClick(nil)
        XCTAssertEqual(metric.cap.size, CGSize(width: 19, height: 22))
        XCTAssertEqual(prefs.metric, .cost)
        metric.performClick(nil)
        XCTAssertEqual(prefs.metric, .tokens)
        sound.performClick(nil)
        XCTAssertTrue(prefs.soundEnabled)
        sound.performClick(nil)
        XCTAssertFalse(prefs.soundEnabled)
        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(try XCTUnwrap(previews.first), 0.215, accuracy: 0.001)

        let summary = UsageSummary(tokens: .max, tokenBreakdown: TokenBreakdown(input: .max, output: 0,
            cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 1234567890.34,
            unpricedTokens: 1, costStatus: "partial", recordCount: 1, activeDays: 1, partialDays: nil, requests: nil)
        let drum = try XCTUnwrap(view.subviews.compactMap { $0 as? HUDDrumView }.first)
        let animator = HUDAnimator()
        for mode in HUDMetric.allCases {
            let reading = HUDReading(day: "2026-12-17", metric: mode, summary: summary)
            let size = MechanicalHUDView.windowSize(compact: true, reading: reading)
            XCTAssertGreaterThan(size.width, 200)
            XCTAssertEqual(MechanicalHUDView.windowSize(compact: false, reading: reading), MechanicalHUDView.windowSize)
            panel.setContentSize(size)
            animator.receive(reading, animated: false)
            drum.render(animator)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.maxX - sound.frame.maxX, 11, accuracy: 0.5)
            XCTAssertGreaterThan(metric.frame.minX, drum.frame.maxX)
            XCTAssertEqual(view.keyTray.minY, drum.frame.minY)
            XCTAssertEqual(view.keyTray.maxY, drum.frame.maxY)
            let strips = try XCTUnwrap(drum.layer?.sublayers).filter { !($0 is CAGradientLayer) }
            XCTAssertEqual(strips.count, animator.positions.count)
            XCTAssertTrue(strips.allSatisfy { $0.frame.width >= 10 && $0.frame.maxX <= drum.bounds.maxX })
        }
    }
}
