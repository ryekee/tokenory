import AppKit
import AVFoundation
import XCTest
@testable import Tokenory

private final class HUDClickCompletion: NSObject, AVAudioPlayerDelegate {
    let finished = XCTestExpectation(description: "The preview finished playing")

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        XCTAssertTrue(flag)
        finished.fulfill()
    }
}

@MainActor
final class HUDTests: XCTestCase {
    private func reading(_ tokens: Int64, day: String = "2026-11-16", metric: HUDMetric = .tokens,
                         cost: Double? = 18.645, status: String = "complete") -> HUDReading {
        HUDReading(day: day, metric: metric, summary: UsageSummary(
            tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            knownEstimatedCostUsd: cost, unpricedTokens: status == "partial" ? 10 : 0,
            costStatus: status, recordCount: 1, activeDays: 1, partialDays: nil, requests: nil))
    }
    func testReadingPreservesExactTokensAndUnknownCost() {
        XCTAssertEqual(reading(9_007_199_254_740_993).value, 9_007_199_254_740_993)
        XCTAssertEqual(reading(10, metric: .cost).value, 1865)
        XCTAssertNil(reading(10, metric: .cost, cost: nil, status: "unknown").value)
        XCTAssertTrue(reading(10, metric: .cost, status: "partial").partial)
        XCTAssertFalse(reading(10, status: "partial").partial)
        XCTAssertNil(reading(10, metric: .cost, cost: .infinity).value)
    }
    func testCostPrefixAndWidthStayStableWhenPricingBecomesPartial() {
        let full = reading(10, metric: .cost)
        let partial = reading(10, metric: .cost, status: "partial")
        XCTAssertEqual(partial.metric.displayPrefix, "$")
        XCTAssertEqual(partial.formatted, "$18.65")
        XCTAssertEqual(HUDMetric.tokens.displayPrefix, "")
        XCTAssertEqual(HUDDrumView.minimumCompactWidth(digits: 6, reading: full),
                       HUDDrumView.minimumCompactWidth(digits: 6, reading: partial))
        for compact in [false, true] {
            XCTAssertEqual(RamsFlapView.minimumWidth(for: full, compact: compact),
                           RamsFlapView.minimumWidth(for: partial, compact: compact))
        }
    }

    func testLocalDayUsesDeviceZoneAndDSTMidnights() {
        let parse = ISO8601DateFormatter()
        let instant = parse.date(from: "2026-11-06T02:00:00Z")!
        let la = LocalUsageDay(now: instant, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let tokyo = LocalUsageDay(now: instant, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        XCTAssertEqual(la.day, "2026-11-05")
        XCTAssertEqual(tokyo.day, "2026-11-06")
        XCTAssertEqual(parse.string(from: la.start), "2026-11-05T08:00:00Z")
        XCTAssertEqual(parse.string(from: la.end), "2026-11-06T08:00:00Z")
        let ny = TimeZone(identifier: "America/New_York")!
        let spring = LocalUsageDay(now: parse.date(from: "2026-03-08T12:00:00Z")!, timeZone: ny)
        let autumn = LocalUsageDay(now: parse.date(from: "2026-11-01T12:00:00Z")!, timeZone: ny)
        XCTAssertEqual(spring.end.timeIntervalSince(spring.start), 23 * 3600)
        XCTAssertEqual(autumn.end.timeIntervalSince(autumn.start), 25 * 3600)
    }
    func testIntegerTokensAndPointerSelectedScreen() {
        XCTAssertEqual(reading(163_704_355).formatted, "163,704,355")
        XCTAssertEqual(reading(1).formatted, "1")
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                      CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                      CGRect(x: 0, y: 900, width: 1440, height: 900)]
        XCTAssertEqual(HUDController.activeScreenIndex(pointer: CGPoint(x: 50, y: 50), frames: frames), 0)
        XCTAssertEqual(HUDController.activeScreenIndex(pointer: CGPoint(x: -50, y: 50), frames: frames), 1)
        XCTAssertEqual(HUDController.activeScreenIndex(pointer: CGPoint(x: 50, y: 1000), frames: frames), 2)
        XCTAssertNil(HUDController.activeScreenIndex(pointer: CGPoint(x: 2000, y: 2000), frames: frames))
    }
    func testRollCarriesAndDeceleratesToExactTarget() {
        let roll = HUDRoll(from: 999_999, to: 1_000_008)
        XCTAssertEqual(roll.positions(at: 0).map { Int($0) % 10 }, [0, 9, 9, 9, 9, 9, 9])
        XCTAssertEqual(roll.positions(at: 1).map { Int($0) % 10 }, [1, 0, 0, 0, 0, 0, 8])
        let peak = HUDRoll.curve(0.34)
        XCTAssertGreaterThan(peak.speed, HUDRoll.curve(0.6).speed)
        XCTAssertGreaterThan(HUDRoll.curve(0.6).speed, HUDRoll.curve(0.9).speed)
        XCTAssertEqual(HUDRoll.curve(1).speed, 0)
        XCTAssertEqual(HUDRoll.curve(1).progress, 1)
        var prior = 0.0
        for step in 0...1000 {
            let progress = HUDRoll.curve(Double(step) / 1000).progress
            XCTAssertGreaterThanOrEqual(progress, prior)
            prior = progress
        }
    }
    func testFirstReadingSwitchMidnightAndCorrectionsAreSilent() {
        let model = HUDAnimator()
        model.receive(reading(128_648), animated: true)
        XCTAssertFalse(model.isRolling)
        model.receive(reading(128_656), animated: true)
        XCTAssertTrue(model.isRolling)
        model.receive(reading(2, day: "2026-11-17"), animated: true)
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.reading?.value, 2)
        model.receive(reading(1, day: "2026-11-17"), animated: true)
        XCTAssertFalse(model.isRolling)
        model.receive(reading(1, day: "2026-11-17", metric: .cost), animated: true)
        XCTAssertFalse(model.isRolling)
    }

    func testTensEaseInNearCarryWithoutChangingUnitsPace() {
        let animator = HUDAnimator()
        animator.receive(reading(123), animated: true)
        animator.receive(reading(135), animated: true)
        for (ticks, tens) in [(4.0, 2.0), (5.0, 2.0), (6.0, 2.5), (7.0, 3.0), (9.0, 3.0)] {
            animator.advance(elapsed: time(atProgress: ticks / 12))
            XCTAssertEqual(animator.positions[4], tens, accuracy: 1e-8)
            XCTAssertEqual(animator.positions[5], 3 + ticks, accuracy: 1e-8)
        }
        animator.advance(elapsed: 4.2)
        XCTAssertEqual(Array(animator.positions.suffix(3)).map { Int($0) % 10 }, [1, 3, 5])
        XCTAssertFalse(animator.isRolling)
    }

    func test099CarryMovesBothHigherWheelsAndSettlesTogether() {
        let animator = HUDAnimator()
        animator.receive(reading(99), animated: true)
        animator.receive(reading(100), animated: true)
        animator.advance(elapsed: time(atProgress: 0.5))
        let middle = Array(animator.positions.suffix(3))
        for (actual, expected) in zip(middle, [0.5, 9.5, 9.5]) {
            XCTAssertEqual(actual, expected, accuracy: 1e-8)
        }
        animator.advance(elapsed: 4.2)
        XCTAssertEqual(Array(animator.positions.suffix(3)).map { Int($0) % 10 }, [1, 0, 0])
    }

    func testNewReadingMakesCarryReachableWithoutJumpingHigherWheel() {
        let animator = HUDAnimator()
        animator.receive(reading(123), animated: true)
        animator.receive(reading(129), animated: true)
        animator.advance(elapsed: time(atProgress: 5.5 / 6))
        let before = animator.positions
        XCTAssertEqual(before[4], 2)
        animator.receive(reading(135), animated: true)
        XCTAssertEqual(animator.positions, before)
        animator.advance(elapsed: 9)
        XCTAssertEqual(Array(animator.positions.suffix(3)).map { Int($0) % 10 }, [1, 3, 5])
    }

    private func time(atProgress desired: Double) -> TimeInterval {
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<48 {
            let middle = (lower + upper) / 2
            if HUDRoll.curve(middle).progress < desired { lower = middle }
            else { upper = middle }
        }
        return (lower + upper) / 2 * 4.2
    }
    func testUpdatesExtendCurrentRollWithoutRestartAndHideStopsWork() {
        let model = HUDAnimator()
        model.receive(reading(100), animated: true)
        model.receive(reading(110), animated: true)
        model.advance(elapsed: 1)
        let positions = model.positions
        let generation = model.generation
        model.receive(reading(130), animated: true)
        model.receive(reading(150), animated: true)
        XCTAssertEqual(model.reading?.value, 150)
        XCTAssertEqual(model.positions, positions)
        XCTAssertEqual(model.generation, generation)
        model.advance(elapsed: 4.3)
        XCTAssertTrue(model.isRolling)
        model.advance(elapsed: 6)
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.reading?.value, 150)
        model.receive(reading(200), animated: true)
        model.settle()
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.reading?.value, 200)
        XCTAssertEqual(model.positions.map { Int($0) % 10 }, [0, 0, 0, 2, 0, 0])
    }
    func testMidRollUpdatePreservesVelocityAndNewDigitCarry() {
        let model = HUDAnimator()
        model.receive(reading(999_900), animated: true)
        model.receive(reading(999_999), animated: true)
        model.advance(elapsed: 1.4999)
        let before = model.positions
        model.advance(elapsed: 1.5)
        let atUpdate = model.positions
        model.receive(reading(1_000_017), animated: true)
        XCTAssertEqual(Array(model.positions.suffix(6)), atUpdate)
        model.advance(elapsed: 1.5001)
        let after = Array(model.positions.suffix(6))
        for index in before.indices {
            XCTAssertEqual((after[index] - atUpdate[index]) / 0.0001,
                           (atUpdate[index] - before[index]) / 0.0001, accuracy: 0.02)
        }
        var previous = model.positions
        for step in 151...700 {
            model.advance(elapsed: Double(step) / 100)
            for (old, new) in zip(previous, model.positions) { XCTAssertGreaterThanOrEqual(new + 1e-10, old) }
            previous = model.positions
        }
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.positions.map { Int($0) % 10 }, [1, 0, 0, 0, 0, 1, 7])
    }
    func testFrequentIncrementsDoNotQueueExtraRollsOrPhantomClicks() {
        let model = HUDAnimator()
        model.receive(reading(100), animated: true)
        model.receive(reading(200), animated: true)
        let generation = model.generation
        for update in 1...30 {
            let time = Double(update) / 10
            model.advance(elapsed: time)
            let positions = model.positions
            model.receive(reading(200 + Int64(update) * 8400), animated: true)
            XCTAssertEqual(model.positions, positions)
            XCTAssertEqual(model.generation, generation)
            XCTAssertFalse(model.advance(elapsed: time))
            XCTAssertTrue(model.positions.allSatisfy(\.isFinite))
        }
        model.advance(elapsed: 7.3)
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.positions.map { Int($0) % 10 }, [2, 5, 2, 2, 0, 0])
        XCTAssertEqual(model.reading?.value, 252_200)
    }
    func testPreferencesPersistAndValidateStoredValues() {
        let name = "Tokenory-HUD-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        XCTAssertFalse(preferences.enabled)
        XCTAssertFalse(preferences.autoHideWhenIdle)
        XCTAssertFalse(preferences.soundEnabled)
        XCTAssertEqual(preferences.volume, 0.35)
        preferences.placement = .topCenter
        preferences.autoHideWhenIdle = true
        preferences.enabled = true; preferences.soundEnabled = true; preferences.volume = 0.6; preferences.metric = .cost
        let restored = HUDPreferences(defaults: defaults)
        XCTAssertEqual(restored.placement, .topCenter)
        XCTAssertTrue(restored.enabled); XCTAssertTrue(restored.soundEnabled)
        XCTAssertTrue(restored.autoHideWhenIdle)
        XCTAssertEqual(restored.volume, 0.6); XCTAssertEqual(restored.metric, .cost)
        defaults.set(8, forKey: "hud.volume")
        XCTAssertEqual(HUDPreferences(defaults: defaults).volume, 1)
    }
    func testFailedRollSoundSkipsTicksThenRetriesWithFreshPlayer() throws {
        let name = "Tokenory-HUD-audio-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.soundEnabled = true
        var attempts: [AVAudioPlayer] = []
        let sound = HUDSound { player in
            attempts.append(player)
            return attempts.count > 1
        }

        sound.tick(preferences: preferences, now: 10)
        XCTAssertNotNil(sound.error)
        sound.tick(preferences: preferences, now: 10.5)
        XCTAssertEqual(attempts.count, 1)
        sound.tick(preferences: preferences, now: 11)
        XCTAssertNil(sound.error)
        sound.tick(preferences: preferences, now: 11.01)
        sound.tick(preferences: preferences, now: 11.05)
        XCTAssertEqual(attempts.count, 3)
        guard attempts.count == 3 else { return }
        XCTAssertFalse(attempts[0] === attempts[1])
        XCTAssertTrue(attempts[1] === attempts[2])
        XCTAssertEqual(attempts[1].duration, 0.035, accuracy: 0.001)
        XCTAssertEqual(attempts[1].numberOfChannels, 1)
    }

    func testPreviewFailureLeavesRollPlayerUsableAndMuteSkipsBoth() {
        let name = "Tokenory-HUD-preview-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.soundEnabled = true
        var attempts: [AVAudioPlayer] = []
        let sound = HUDSound { player in
            attempts.append(player)
            return attempts.count != 2
        }

        sound.tick(preferences: preferences, now: 10)
        sound.preview(preferences: preferences)
        XCTAssertNotNil(sound.error)
        preferences.volume = 0.6
        sound.preview(preferences: preferences)
        XCTAssertNil(sound.error)
        sound.stop()
        sound.preview(preferences: preferences)
        sound.tick(preferences: preferences, now: 11)
        preferences.soundEnabled = false
        sound.preview(preferences: preferences)
        sound.tick(preferences: preferences, now: 12)
        preferences.soundEnabled = true
        preferences.volume = 0
        sound.preview(preferences: preferences)
        sound.tick(preferences: preferences, now: 13)
        XCTAssertEqual(attempts.count, 5)
        guard attempts.count == 5 else { return }
        XCTAssertFalse(attempts[0] === attempts[1])
        XCTAssertFalse(attempts[1] === attempts[2])
        XCTAssertTrue(attempts[2] === attempts[3])
        XCTAssertTrue(attempts[0] === attempts[4])
    }

    func testPlacementUsesCompactScreenEdgesIncludingOffsetDisplays() {
        let bounds = CGRect(x: -1440, y: 80, width: 1440, height: 790)
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 220, height: 92)
        // Compact 10pt visual edge inset (= 5pt frame inset) and 3pt clearance below menu bar.
        let expected: [CGPoint] = [
            CGPoint(x: -1435, y: 775), CGPoint(x: -830, y: 775), CGPoint(x: -225, y: 775),
            CGPoint(x: -1435, y: 80), CGPoint(x: -830, y: 80), CGPoint(x: -225, y: 80)
        ]
        for (placement, origin) in zip(HUDPlacement.allCases, expected) {
            XCTAssertEqual(placement.origin(in: bounds, screenFrame: screen, size: size), origin)
            XCTAssertTrue(screen.contains(CGRect(origin: origin, size: size)))
        }
    }
    func testBottomCornersSitFlushWhenDockDoesNotOverlapAndLiftWhenOverlapping() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let size = CGSize(width: 220, height: 92)

        // Centered narrow Dock (width 500 -> x: 470...970): bottomLeft and bottomRight sit flush at bottom!
        let narrowDock = CGRect(x: 470, y: 0, width: 500, height: 68)
        let narrowMetrics = HUDDisplayMetrics(screenFrame: screen, visibleFrame: visible, dockRect: narrowDock, menuBarHeight: 30)
        let leftOrigin = HUDLayoutSolver.origin(for: HUDPlacement.bottomLeft.anchor, in: narrowMetrics, size: size)
        let rightOrigin = HUDLayoutSolver.origin(for: HUDPlacement.bottomRight.anchor, in: narrowMetrics, size: size)
        let centerOrigin = HUDLayoutSolver.origin(for: HUDPlacement.bottomCenter.anchor, in: narrowMetrics, size: size)
        XCTAssertEqual(leftOrigin, CGPoint(x: 5, y: 5))
        XCTAssertEqual(rightOrigin, CGPoint(x: 1215, y: 5))
        XCTAssertEqual(centerOrigin.y, 71) // Lifted above Dock (68 + 3pt frame clearance).

        // Wide Dock reaching corners: bottomLeft and bottomRight lift above Dock.
        let wideDock = CGRect(x: 120, y: 0, width: 1200, height: 68)
        let wideMetrics = HUDDisplayMetrics(screenFrame: screen, visibleFrame: visible, dockRect: wideDock, menuBarHeight: 30)
        XCTAssertEqual(HUDLayoutSolver.origin(for: HUDPlacement.bottomLeft.anchor, in: wideMetrics, size: size).y, 71)
        XCTAssertEqual(HUDLayoutSolver.origin(for: HUDPlacement.bottomRight.anchor, in: wideMetrics, size: size).y, 71)

        // Auto-hidden Dock collapsed (dockRect == nil, dockAutoHidden == true): bottomCenter sits flush too.
        let hiddenDockMetrics = HUDDisplayMetrics(screenFrame: screen, visibleFrame: screen, dockRect: nil, menuBarHeight: 0, dockAutoHidden: true, menuBarAutoHidden: true)
        XCTAssertEqual(HUDLayoutSolver.origin(for: HUDPlacement.bottomCenter.anchor, in: hiddenDockMetrics, size: size).y, 5)

        // Notch avoidance when menu bar is auto-hidden and collapsed.
        let notch = CGRect(x: 620, y: 866, width: 200, height: 34)
        let notchMetrics = HUDDisplayMetrics(screenFrame: screen, visibleFrame: screen, dockRect: nil, menuBarHeight: 0, notchRect: notch, dockAutoHidden: true, menuBarAutoHidden: true)
        XCTAssertEqual(HUDLayoutSolver.origin(for: HUDPlacement.topCenter.anchor, in: notchMetrics, size: size).y, 866 - 3 - size.height)
        XCTAssertEqual(HUDLayoutSolver.origin(for: HUDPlacement.topLeft.anchor, in: notchMetrics, size: size).y, 900 - 5 - size.height)
    }
    func testMagneticSnapChoosesNearestEdgeAndScalesBounceWithDistance() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let metrics = HUDDisplayMetrics(screenFrame: screen, visibleFrame: screen, dockRect: nil, menuBarHeight: 0, dockAutoHidden: true, menuBarAutoHidden: true)
        let size = CGSize(width: 220, height: 92)

        let leftSnap = HUDLayoutSolver.snap(from: CGPoint(x: 40, y: 400), velocity: .zero, in: metrics, size: size)
        XCTAssertEqual(leftSnap.edge, .left)
        XCTAssertNil(leftSnap.matchingPreset())

        let rightSnap = HUDLayoutSolver.snap(from: CGPoint(x: 1180, y: 400), velocity: .zero, in: metrics, size: size)
        XCTAssertEqual(rightSnap.edge, .right)

        let near = HUDLayoutSolver.magneticSnapParameters(from: CGPoint(x: 25, y: 10), to: CGPoint(x: 5, y: 10), releaseVelocity: .zero)
        let far = HUDLayoutSolver.magneticSnapParameters(from: CGPoint(x: 400, y: 10), to: CGPoint(x: 5, y: 10), releaseVelocity: .zero)
        XCTAssertLessThan(far.damping, near.damping, "Farther release should have lower effective damping for stronger bounce")
        XCTAssertGreaterThan(abs(far.initialVelocity.dx), abs(near.initialVelocity.dx))
    }
    func testReducedMotionUnavailableAndLargestCounterSettleExactly() {
        let model = HUDAnimator()
        model.receive(reading(999_999), animated: false)
        model.receive(reading(1_000_000), animated: false)
        XCTAssertFalse(model.isRolling)
        XCTAssertEqual(model.positions.map { Int($0) % 10 }, [1, 0, 0, 0, 0, 0, 0])
        model.receive(reading(1, metric: .cost, cost: nil, status: "unknown"), animated: true)
        XCTAssertTrue(model.positions.isEmpty)
        let roll = HUDRoll(from: Int64.max - 5, to: Int64.max)
        XCTAssertEqual(roll.positions(at: 1).map { String(Int($0) % 10) }.joined(), String(Int64.max))
    }
    func testBundledMechanicalFontAndBilingualControls() {
        _ = HUDController.fontRegistered
        XCTAssertNotNil(NSFont(name: "SairaExtraCondensed-SemiBold", size: 60))
        XCTAssertNotNil(Bundle.main.url(forResource: "SairaExtraCondensed-OFL", withExtension: "txt"))
        XCTAssertEqual(Localization.string("hud.sound", language: "en"), "Roller sound")
        XCTAssertEqual(Localization.string("hud.sound", language: "zh-Hans"), "滚轮音效")
        XCTAssertEqual(Localization.string("hud.show", language: "zh-Hans"), "显示 HUD")
    }
    func testFirstPanelOpenInstallsNativeCounterAndHideReleasesIt() async throws {
        let name = "Tokenory-HUD-panel-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.enabled = true
        let controller = HUDController(preferences: preferences, store: UsageStore(), reduceMotion: { true })
        controller.start()
        defer { controller.stop() }
        let content = try XCTUnwrap(controller.panel?.contentView)
        XCTAssertTrue(content is MechanicalHUDView)
        XCTAssertFalse(controller.panel?.isKeyWindow ?? true)
        preferences.placement = .topLeft
        try await Task.sleep(for: .milliseconds(50))
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenNone))
        let screen = try XCTUnwrap(panel.screen)
        XCTAssertEqual(panel.frame.size, MechanicalHUDView.windowSize)
        XCTAssertLessThanOrEqual(panel.frame.maxY, screen.visibleFrame.maxY)
        XCTAssertGreaterThanOrEqual(panel.frame.maxY, screen.visibleFrame.maxY - 10)
        XCTAssertGreaterThanOrEqual(panel.frame.minX, screen.visibleFrame.minX)
        let originalOrigin = panel.frame.origin
        preferences.volume = 0.2
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(panel.frame.origin, originalOrigin)
        preferences.enabled = false
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.panel?.contentView)
        preferences.enabled = true
        try await Task.sleep(for: .milliseconds(50))
        let reopened = try XCTUnwrap(controller.panel?.contentView)
        XCTAssertTrue(reopened is MechanicalHUDView)
    }

    func testDisablingPointerFollowPinsTheVisibleDisplayOverAnOlderPin() async throws {
        let name = "Tokenory-HUD-follow-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.enabled = true
        preferences.pinnedDisplayID = .max
        let controller = HUDController(preferences: preferences, store: UsageStore(), reduceMotion: { true })
        controller.start()
        defer { controller.stop() }

        let screen = try XCTUnwrap(controller.panel?.screen)
        let visibleDisplayID = try XCTUnwrap(HUDDisplayMetrics.displayID(for: screen))
        XCTAssertNotEqual(preferences.pinnedDisplayID, visibleDisplayID)

        preferences.followPointer = false
        let deadline = ContinuousClock.now + .seconds(1)
        while preferences.pinnedDisplayID != visibleDisplayID, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(preferences.pinnedDisplayID, visibleDisplayID)
        XCTAssertEqual(HUDPreferences(defaults: defaults).pinnedDisplayID, visibleDisplayID)
    }

    func testIdleHUDWakesForUsageAndPausesForContextMenu() async throws {
        let name = "Tokenory-HUD-visibility-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        // A real pointer over the test case suspends its idle deadline.
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            preferences.placement = pointer.x > screen.frame.midX ? .bottomLeft : .bottomRight
        }
        let store = UsageStore()
        func report(_ tokens: Int64, cost: Double) -> LiveUsage {
            let summary = UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                       knownEstimatedCostUsd: cost, unpricedTokens: 0, costStatus: "complete",
                                       recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
            return LiveUsage(revision: 0, summary: summary, clients: [])
        }
        store.today = report(100, cost: 1)
        preferences.enabled = true
        let controller = HUDController(preferences: preferences, store: store, idleTimeout: .milliseconds(200), reduceMotion: { true })
        controller.start()
        defer { controller.stop() }
        XCTAssertEqual(controller.panel?.isVisible, true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.panel?.isVisible, true)
        preferences.autoHideWhenIdle = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.panel?.isVisible, false)
        XCTAssertTrue(preferences.enabled)
        preferences.metric = .cost
        store.today = report(100, cost: 2)
        try await Task.sleep(for: .milliseconds(35))
        XCTAssertEqual(controller.panel?.isVisible, false)
        preferences.autoHideWhenIdle = false
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.panel?.isVisible, true)
        preferences.autoHideWhenIdle = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.panel?.isVisible, false)
        store.today = report(120, cost: 2)
        try await Task.sleep(for: .milliseconds(35))
        XCTAssertEqual(controller.panel?.isVisible, true)
        let menu = try XCTUnwrap(controller.panel?.contentView?.menu as? HUDContextMenu)
        menu.menuWillOpen(menu)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(controller.panel?.isVisible == true)
        menu.menuDidClose(menu)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(controller.panel?.isVisible == true)
        XCTAssertTrue(preferences.enabled)
    }

    func testNativeRightClickOpensBothInstrumentMenus() throws {
        let name = "HUD-open-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.enabled = true
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 92),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.center()
        defer { panel.orderOut(nil) }
        for face in [MechanicalHUDView(store: UsageStore(), preferences: prefs, canPlaySound: { false }),
                     MechanicalSpeedView(preferences: prefs)] as [NSView] {
            var events: [Bool] = []
            let menu = HUDContextMenu(preferences: prefs) { events.append($0) }
            face.menu = menu
            panel.setContentSize(face.frame.size)
            panel.contentView = face
            panel.orderFrontRegardless()
            prefs.compact.toggle()
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown,
                location: NSPoint(x: face.bounds.midX, y: face.bounds.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let timer = Timer(timeInterval: 0.3, target: menu, selector: #selector(NSMenu.cancelTracking),
                              userInfo: nil, repeats: false)
            RunLoop.main.add(timer, forMode: .common)
            panel.sendEvent(event)
            timer.invalidate()
            XCTAssertEqual(events, [true, false])
            XCTAssertEqual(menu.item(withTitle: L("hud.compact"))?.state, prefs.compact ? .on : .off)
        }
    }

    func testStallPreferencesInheritMuteOnceAndRemainIndependent() throws {
        for existingSound in [false, true] {
            let name = "HUD-stall-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(existingSound, forKey: "hud.soundEnabled")
            let prefs = HUDPreferences(defaults: defaults)
            XCTAssertEqual(prefs.stallSoundEnabled, existingSound)
            prefs.soundEnabled.toggle()
            let restored = HUDPreferences(defaults: defaults)
            XCTAssertEqual(restored.stallSoundEnabled, existingSound)
            restored.stallSoundEnabled.toggle()
            XCTAssertEqual(HUDPreferences(defaults: defaults).stallSoundEnabled, !existingSound)
        }
    }

    func testHUDContextMenuReflectsPreferencesAndRestoresLastInstrument() throws {
        let name = "HUD-menu-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.enabled = true
        let menu = HUDContextMenu(preferences: prefs) { _ in }
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["hud.odometer", "hud.speedometer", "hud.odoAutoHide", "hud.compact", "hud.theme", "hud.menu.settings"].map { L($0) })
        XCTAssertEqual(menu.items[0].state, .on)
        XCTAssertEqual(menu.items[1].state, .off)
        menu.performActionForItem(at: 3)
        menu.performActionForItem(at: 4)
        XCTAssertTrue(prefs.autoHideWhenIdle && prefs.compact)
        for (index, theme) in HUDTheme.allCases.enumerated() {
            let themes = try XCTUnwrap(menu.items[6].submenu)
            XCTAssertEqual(themes.items.map(\.title), HUDTheme.allCases.map(\.label))
            themes.performActionForItem(at: index)
            XCTAssertEqual(prefs.theme, theme)
            menu.menuNeedsUpdate(menu)
            XCTAssertEqual(menu.items[6].submenu?.items.filter { $0.state == .on }.map(\.title), [theme.label])
        }
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: 0)
        menu.menuNeedsUpdate(menu)
        XCTAssertFalse(menu.items[3].isEnabled)
        XCTAssertEqual(menu.items[1].state, .on)
        menu.performActionForItem(at: 1)
        XCTAssertFalse(prefs.anyEnabled)
        prefs.toggleGroup()
        XCTAssertTrue(prefs.speedEnabled && !prefs.enabled)
    }

    func testOpeningAnExistingDashboardUsesTheSameWindowAndSkipsClosedWindows() async {
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(policy) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 150),
                              styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("dashboard")
        defer { window.close() }
        window.orderFrontRegardless()
        XCTAssertTrue(bringDashboardForward(in: [window], includeClosed: false))
        XCTAssertTrue(window.isVisible)
        let minimized = expectation(forNotification: NSWindow.didMiniaturizeNotification, object: window)
        window.miniaturize(nil)
        await fulfillment(of: [minimized], timeout: 3)
        XCTAssertTrue(window.isMiniaturized)
        XCTAssertTrue(bringDashboardForward(in: [window], includeClosed: false))
        XCTAssertFalse(window.isMiniaturized)
        window.close()
        XCTAssertFalse(bringDashboardForward(in: [window], includeClosed: false))
    }

    func testUserCloseKeepsDashboardContentReadyForTheNextOpen() {
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(policy) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("dashboard")
        let content = NSView()
        window.contentView = content
        let delegate = DashboardCloseDelegate(original: nil) { _ in }
        window.delegate = delegate
        defer { window.close() }
        window.orderFrontRegardless()
        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(delegate.hiddenWindow === window)
        XCTAssertTrue(bringDashboardForward(in: [window], includeClosed: false))
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.contentView === content)
        XCTAssertNil(delegate.hiddenWindow)
    }

    func testHUDDoubleClickOpensImmediatelyAndThirdClickDoesNothing() async throws {
        let name = "Tokenory-HUD-clicks-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.enabled = true
        var openedStatistics = 0
        let controller = HUDController(preferences: preferences, store: UsageStore(), openStatistics: { openedStatistics += 1 }, reduceMotion: { true })
        controller.start()
        defer { controller.stop() }
        let panel = try XCTUnwrap(controller.panel)
        let readout = CGPoint(x: 110, y: 59)
        func click(_ count: Int, at location: CGPoint) throws {
            let previousOpens = openedStatistics
            for click in 1...count {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(
                        with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: click, clickCount: click, pressure: type == .leftMouseDown ? 1 : 0
                    ))
                    panel.sendEvent(event)
                }
                XCTAssertEqual(openedStatistics, previousOpens + (click >= 2 ? 1 : 0))
            }
        }
        try click(2, at: readout)
        try click(2, at: CGPoint(x: 10, y: 59))
        try click(3, at: readout)
        XCTAssertEqual(openedStatistics, 3)
        XCTAssertTrue(preferences.enabled)
        XCTAssertTrue(panel.isVisible)
    }

    func testNativeKeysChangeMetricAndSoundAndDraggingDoesNotOpenStatistics() async throws {
        let name = "Tokenory-HUD-keys-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.volume = 0
        var opens = 0, drags = 0, ends = 0
        let view = MechanicalHUDView(store: UsageStore(), preferences: preferences, canPlaySound: { false },
                                     openStatistics: { opens += 1 },
                                     onDragChanged: { drags += 1 }, onDragEnded: { ends += 1 })
        let panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, count: Int = 1) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                       context: nil, eventNumber: count, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1))
            panel.sendEvent(event)
        }
        func press(_ x: CGFloat, _ y: CGFloat, count: Int = 1) throws {
            try send(.leftMouseDown, x, y, count: count)
            try send(.leftMouseUp, x, y, count: count)
        }
        try press(49, 20)
        XCTAssertEqual(preferences.metric, .cost)
        try press(28, 20)
        XCTAssertEqual(preferences.metric, .tokens)
        try press(196, 20)
        XCTAssertTrue(preferences.soundEnabled)
        try press(196, 20, count: 2)
        XCTAssertFalse(preferences.soundEnabled)
        try press(110, 59)
        try send(.leftMouseDown, 110, 59, count: 2)
        try send(.leftMouseDragged, 120, 59, count: 2)
        try send(.leftMouseUp, 120, 59, count: 2)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(drags, 1)
        XCTAssertEqual(ends, 1)
        drags = 0
        ends = 0
        try send(.leftMouseDown, 49, 20)
        try send(.leftMouseDragged, 51, 20)
        XCTAssertEqual(drags, 0)
        try send(.leftMouseDragged, 57, 20)
        try send(.leftMouseUp, 57, 20)
        XCTAssertEqual(drags, 1)
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(preferences.metric, .tokens)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        XCTAssertEqual(opens, 0)
    }

    func testMenuReadingsShareOneFontAndKeepSpeedHeadingUnitFree() throws {
        let turn = AgentTurn(id: "turn", sessionId: "session", turnId: "turn", project: "project", model: "model",
                             effort: "medium", startMs: 0, endMs: 5000, durationMs: 5000, ttftMs: nil, generatedTokens: 262,
                             reasoningTokens: nil, requests: 1, toolCalls: 0, toolWaitMs: 0)
        let turns = TurnPresentation(report: TurnReport(revision: 1, models: [], turns: [turn]))
        func check(_ summary: UsageSummary?, _ measurement: TurnPresentation?, expectedNotesHeight: CGFloat) throws -> CGFloat {
            let view = MenuBarSummary(summary: summary, averageSpeed: measurement?.averageSpeed)
            XCTAssertEqual(view.columnWidths, [112, 112, 112])
            let columns = try XCTUnwrap(view.subviews.first)
            let titles = columns.subviews.compactMap { $0 as? NSTextField }.filter { $0.frame.minY == 0 }
            let values = columns.subviews.compactMap { $0 as? NSTextField }.filter { $0.frame.minY > 0 }
            XCTAssertEqual(titles.count, 3)
            XCTAssertEqual(values.count, 3)
            for value in values {
                let font = try XCTUnwrap(value.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                let paragraph = try XCTUnwrap(value.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(font.fontName, "MapleMono-NF-CN-SemiBold")
                XCTAssertEqual(font.pointSize, view.readingSize)
                XCTAssertEqual(paragraph.alignment, .center)
                XCTAssertFalse(value.stringValue.contains("≈"))
                XCTAssertEqual(value.frame.width, 112, accuracy: 0.5)
            }
            let speedTitle = try XCTUnwrap(titles.last)
            let speedValue = try XCTUnwrap(values.last)
            XCTAssertEqual(speedTitle.stringValue, L("menubar.speed"))
            if summary != nil, let measurement {
                XCTAssertEqual(speedValue.stringValue, TurnFormat.number(measurement.averageSpeed))
            } else {
                XCTAssertEqual(speedValue.stringValue, "—")
            }
            XCTAssertEqual(view.frame.height, columns.frame.height + expectedNotesHeight)
            return view.readingSize
        }
        let regularSummary = UsageSummary(tokens: 1000, tokenBreakdown: .init(input: 1000, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                          knownEstimatedCostUsd: 5.68, unpricedTokens: 1, costStatus: "partial", recordCount: 1,
                                          activeDays: 1, partialDays: 1, requests: 1)
        let longSummary = UsageSummary(tokens: 14_022_344, tokenBreakdown: .init(input: 14_022_344, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                       knownEstimatedCostUsd: 1_234_567_890.12, unpricedTokens: 1, costStatus: "partial", recordCount: 1,
                                       activeDays: 1, partialDays: 1, requests: 1)
        let unpricedSummary = UsageSummary(tokens: 500, tokenBreakdown: .init(input: 500, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                           knownEstimatedCostUsd: nil, unpricedTokens: 500, costStatus: "unpriced", recordCount: 1,
                                           activeDays: 1, partialDays: nil, requests: 1)
        let regular = try check(regularSummary, nil, expectedNotesHeight: 48)
        let tensOfMillions = UsageSummary(tokens: 25_996_500, tokenBreakdown: .init(input: 25_996_500, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                          knownEstimatedCostUsd: 6.23, unpricedTokens: 0, costStatus: "complete", recordCount: 1,
                                          activeDays: 1, partialDays: nil, requests: 1)
        let millionsSize = try check(tensOfMillions, turns, expectedNotesHeight: 0)
        let millionsFont = DisplayNumberFont.native(size: millionsSize)
        let millionsWidth = ceil((compactTokens(25_996_500) as NSString).size(withAttributes: [.font: millionsFont]).width)
        XCTAssertLessThanOrEqual(millionsWidth + 6, 112)
        let long = try check(longSummary, turns, expectedNotesHeight: 48)
        _ = try check(unpricedSummary, nil, expectedNotesHeight: 24)
        let abnormal = try check(nil, nil, expectedNotesHeight: 0)
        XCTAssertLessThan(long, regular)
        XCTAssertEqual(abnormal, regular)
    }

    func testMenuShellUsesNativeGlassAndAnOpaqueReducedTransparencyFallback() throws {
        let feather = MenuBarGlassFeather.default
        XCTAssertEqual(feather.opacity(at: 0), feather.startOpacity, accuracy: 0.0001)
        XCTAssertEqual(feather.opacity(at: feather.anchorFraction), feather.startOpacity, accuracy: 0.0001)
        XCTAssertEqual(feather.opacity(at: 1), feather.floorOpacity, accuracy: 0.0001)
        XCTAssertGreaterThan(feather.opacity(at: 0.5), feather.floorOpacity)
        XCTAssertLessThan(feather.opacity(at: 0.5), feather.startOpacity)

        let bounds = CGRect(x: 0, y: 0, width: 400, height: 363)
        let content = NSView(frame: bounds)
        let surface = MenuBarSurface(content: content, reduceTransparency: false, increaseContrast: false)
        XCTAssertEqual(surface.frame.size, bounds.size)
        XCTAssertEqual(surface.appearance?.name, .darkAqua)
        if #available(macOS 26, *) {
            let glass = try XCTUnwrap(surface.subviews.first as? NSGlassEffectView)
            let stage = try XCTUnwrap(glass.contentView)
            XCTAssertTrue(stage.subviews.contains(where: { $0 === content }))
            XCTAssertEqual(stage.subviews.count, 2)
            XCTAssertEqual(glass.cornerRadius, 22)
            XCTAssertEqual(glass.style, .regular)
            XCTAssertEqual(surface.subviews.count, 1)
        } else {
            XCTAssertTrue(surface.subviews.first is NSVisualEffectView)
        }
        let accessible = MenuBarSurface(content: NSView(frame: bounds), reduceTransparency: true, increaseContrast: true)
        XCTAssertFalse(accessible.usesGlass)
        let solid = try XCTUnwrap(accessible.subviews.first as? NSBox)
        XCTAssertEqual(solid.layer?.cornerCurve, .continuous)
        XCTAssertEqual(solid.layer?.cornerRadius, 22)
        XCTAssertEqual(accessible.subviews.count, 2)

        // Verify Rust chrono RFC3339 timestamps (microseconds, nanoseconds, Z) parse into relative labels.
        for stamp in ["2026-12-12T02:00:00.123456+00:00", "2026-12-12T02:00:00.123456789+00:00", "2026-12-12T02:00:00Z"] {
            let scan = ScanResult(startedAt: stamp, durationMs: 500, changed: 0, revision: 1, sources: [])
            let finished = try XCTUnwrap(MenuRelativeTime.finishedDate(for: scan), stamp)
            XCTAssertEqual(MenuRelativeTime.label(from: finished, now: finished.addingTimeInterval(30)), L("menubar.updated_just_now"))
            XCTAssertEqual(MenuRelativeTime.label(from: finished, now: finished.addingTimeInterval(125)), LF("menubar.updated_minutes_ago", 2))
        }
    }

    func testMenuToolStripKeepsHUDActionAndUnchangedReadingsInPlace() throws {
        let name = "Tokenory-menu-HUD-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        let store = UsageStore()
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 5, unpricedTokens: 0, costStatus: "complete", recordCount: 1,
                                   activeDays: 1, partialDays: nil, requests: 1)
        store.today = LiveUsage(revision: 1, summary: summary, clients: [.init(key: "codex", summary: summary)])
        let menu = MenuBarView(store: store, hud: preferences)
        let button = try XCTUnwrap(menu.subviews.compactMap { $0 as? ActionButton }.first { $0.accessibilityIdentifier() == "menu-hud-toggle" })
        let frame = button.frame
        let scroll = try XCTUnwrap(menu.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        store.today = LiveUsage(revision: 1, summary: summary, clients: (0..<20).map { .init(key: "tool-\($0)", summary: summary) })
        menu.refresh()
        XCTAssertEqual(document.frame.height, scroll.bounds.height, accuracy: 0.5)
        let strip = try XCTUnwrap(document.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? MenuToolStrip }.first)
        XCTAssertEqual(strip.subviews.count, 20)
        try XCTUnwrap(strip.subviews.last as? NSButton).performClick(nil)
        let original = try XCTUnwrap(document.subviews.first)
        button.invoke()
        menu.refresh()
        XCTAssertTrue(preferences.enabled)
        XCTAssertTrue(original === document.subviews.first)
        XCTAssertEqual(strip.selection, "tool-19")
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
        XCTAssertEqual(button.frame, frame)
    }

    func testHUDFadeOutIsInterruptibleByReshowAndCompletesWhenNotInterrupted() async throws {
        let name = "Tokenory-HUD-fade-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.enabled = true
        let controller = HUDController(preferences: preferences, store: UsageStore(), reduceMotion: { false })
        controller.start()
        defer { controller.stop() }
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(panel.isVisible)

        // Start fading out, then immediately re-enable before the 140ms fade completes.
        preferences.enabled = false
        try await Task.sleep(for: .milliseconds(40))
        preferences.theme = .liquidGlass
        preferences.compact = true
        preferences.enabled = true
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertTrue(panel.contentView is GlassHUDView)
        XCTAssertEqual(panel.frame.height, GlassHUDView.soloHeight(true) + 10)
        XCTAssertTrue(panel.isVisible, "Stale fade-out completion must not orderOut a re-shown HUD")
        XCTAssertNotNil(panel.contentView)

        // Let a full fade-out complete without interruption.
        preferences.enabled = false
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
    }

    func testNativeHUDRollsAcrossFramesInsteadOfSnappingOnFirstTick() async throws {
        let name = "Tokenory-HUD-roll-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        let store = UsageStore()
        func report(_ tokens: Int64) -> LiveUsage {
            let summary = UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                       knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                       recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
            return LiveUsage(revision: 0, summary: summary, clients: [])
        }
        store.today = report(100)
        let animator = HUDAnimator()
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: MechanicalHUDView.windowSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = MechanicalHUDView(
            store: store, preferences: preferences, canPlaySound: { false }, animator: animator
        )
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(animator.reading?.value, 100)
        XCTAssertFalse(animator.isRolling)
        let beforePositions = animator.positions

        store.today = report(250)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(animator.reading?.value, 250)
        XCTAssertTrue(animator.isRolling, "HUD should still be rolling smoothly instead of snapping on the first tick")
        XCTAssertNotEqual(animator.positions, beforePositions, "HUD drums should visibly advance across frames")
        XCTAssertNotEqual(animator.positions.map { Int($0) % 10 }, [0, 0, 0, 2, 5, 0])
    }

    func testUsageDriveFinishesAfterImpactPlayerIsReleased() async throws {
        let name = "HUD-usage-output-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.soundEnabled = true
        prefs.volume = 0.4
        for theme in [HUDTheme.rams, .nixie] {
            prefs.theme = theme
            let completion = HUDClickCompletion()
            let sound = HUDSound { player in
                player.volume = 0
                if player.duration > 0.1 { player.delegate = completion }
                return player.play()
            }
            sound.drive(HUDUsageSound(tokens: 100_000, speed: 30, elapsed: nil), preferences: prefs)
            sound.tick(preferences: prefs)
            try await Task.sleep(for: .milliseconds(95))
            sound.stopTick()
            await fulfillment(of: [completion.finished], timeout: 3)
            XCTAssertNil(sound.error)
        }
    }

    func testPreviewPlaysToCompletionAndMuteStopsTheNextClick() async throws {
        let name = "Tokenory-HUD-click-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HUDPreferences(defaults: defaults)
        preferences.soundEnabled = true
        let completion = HUDClickCompletion()
        var preview: AVAudioPlayer?
        let sound = HUDSound { player in
            player.volume = 0
            player.delegate = completion
            preview = player
            return player.play()
        }

        sound.preview(preferences: preferences)
        let player = try XCTUnwrap(preview)
        XCTAssertNil(sound.error)
        await fulfillment(of: [completion.finished], timeout: 3)
        XCTAssertFalse(player.isPlaying)

        preview = nil
        sound.preview(preferences: preferences)
        XCTAssertTrue(preview === player)
        XCTAssertNil(sound.error)
        preferences.volume = 0
        sound.update(preferences: preferences)
        XCTAssertFalse(player.isPlaying)
    }

    func testHiddenDockExpiresIconsOnceAndKeepsIdleTicksCheap() {
        let prefs = HUDDisplayMetrics.DockPreferencesSnapshot(tileSize: 48, autohide: true, orientation: .bottom)
        var cache = HUDDisplayMetrics.DockCache()
        cache.icons = (12, 0)
        cache.preferences = (prefs, 10)
        cache.expire(at: 14.99)
        XCTAssertEqual(cache.version, 0)
        XCTAssertEqual(cache.icons?.count, 12)

        cache.expire(at: 15)
        XCTAssertEqual(cache.version, 1)
        XCTAssertNil(cache.icons)
        XCTAssertNotNil(cache.preferences)

        // With the Dock hidden, only the preferences need to be read again.
        var refreshes: [TimeInterval] = []
        for tick in 1...120 {
            let now = 15 + Double(tick) / 4
            let previous = cache.version
            cache.expire(at: now)
            if previous != cache.version {
                refreshes.append(now)
                cache.preferences = (prefs, now)
            }
        }
        XCTAssertEqual(refreshes, [20, 30, 40])
        XCTAssertNil(cache.icons)
    }

    func testVisibleDockCanRefreshItsIconCountRepeatedly() {
        var cache = HUDDisplayMetrics.DockCache()
        cache.icons = (12, 0)
        cache.expire(at: 15)
        XCTAssertNil(cache.icons)
        cache.icons = (14, 15)
        cache.expire(at: 29)
        XCTAssertEqual(cache.icons?.count, 14)
        cache.expire(at: 30)
        XCTAssertNil(cache.icons)
        XCTAssertEqual(cache.version, 2)
    }
}
