// [INPUT]: Isolated settings and native AppKit panels.
// [OUTPUT]: Rams key geometry, shared controls and whole-instrument rendering.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class RamsPanelTests: XCTestCase {
    func testPanels() throws {
        let suite = "Rams-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = HUDPreferences(defaults: defaults)
        p.theme = .rams
        p.volume = 0
        XCTAssertEqual(Localization.string("hud.rams.sound", language: "zh-Hans"), "翻页音效")
        XCTAssertEqual(Localization.string("hud.theme.rams", language: "en"), "Dieter Rams")
        for compact in [false, true] {
            p.compact = compact
            let odo = MechanicalHUDView(store: UsageStore(), preferences: p, canPlaySound: { false }, dismiss: {})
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
            let keys = odo.subviews.compactMap { $0 as? HUDKey }
            let bay = try XCTUnwrap(odo.subviews.compactMap { $0 as? RamsFlapView }.first)
            XCTAssertEqual(keys.count, compact ? 2 : 3)
            XCTAssertEqual(odo.frame.width, speed.frame.width)
            XCTAssertEqual(odo.frame.width, compact ? 208 : 234)
            XCTAssertEqual(speed.frame.height, 114)
            XCTAssertFalse(keys[0].frame.intersects(keys[1].frame))
            if compact {
                for key in keys {
                    XCTAssertEqual(key.frame.minY, bay.frame.minY)
                    XCTAssertEqual(key.frame.maxY, bay.frame.maxY)
                    XCTAssertFalse(key.frame.intersects(bay.frame))
                }
            }
            keys[compact ? 0 : 1].performClick(nil)
            XCTAssertNil(keys[0].layer?.animation(forKey: "hud.key.release"))
            XCTAssertEqual(p.metric, .cost)
            keys[0].performClick(nil)
            XCTAssertEqual(p.metric, .tokens)
            keys.last?.performClick(nil)
            XCTAssertNil(keys.last?.layer?.animation(forKey: "hud.key.release"))
            XCTAssertTrue(p.soundEnabled)
            keys.last?.performClick(nil)
            XCTAssertFalse(p.soundEnabled)
            speed.update(speed: 128, count: 7, colors: [], fast: true, cooling: false)
            let summary = UsageSummary(tokens: 12345678, tokenBreakdown: TokenBreakdown(input: 12345678, output: 0,
                cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 123.45, unpricedTokens: 1,
                costStatus: "partial", recordCount: 1, activeDays: 1, partialDays: nil, requests: nil)
            let reading = HUDReading(day: "test", metric: .tokens, summary: summary)
            bay.update(reading, animated: false)
            XCTAssertEqual(RamsHardware.windowSize(compact: compact, reading: reading).width,
                           RamsHardware.windowSize(compact: compact, reading: reading, speed: true).width)
            for metric in [HUDMetric.cost, .tokens] {
                p.metric = metric
                odo.refresh()
                bay.update(HUDReading(day: "test", metric: metric, summary: summary), animated: false)
                windows[0].display()
                let image = try XCTUnwrap(bay.bitmapImageRepForCachingDisplay(in: bay.bounds))
                bay.cacheDisplay(in: bay.bounds, to: image)
                let scale = CGFloat(image.pixelsWide) / bay.bounds.width
                let tiles = try XCTUnwrap(bay.layer?.sublayers).filter { $0.name == "rams.digit" }
                XCTAssertEqual(tiles.count, metric == .cost ? 6 : 8)
                for (index, tile) in tiles.enumerated() {
                    let pixel = try XCTUnwrap(image.colorAt(x: Int(tile.frame.midX * scale),
                                                           y: Int((tile.frame.minY + 2) * scale))?.usingColorSpace(.sRGB))
                    let orange = pixel.redComponent - pixel.blueComponent > 0.45
                    XCTAssertEqual(orange, metric == .cost && index >= tiles.count - 2)
                }
            }
            for window in windows {
                let view = try XCTUnwrap(window.contentView)
                window.display()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)).alphaComponent, 0.9)
            }
        }
    }
}
