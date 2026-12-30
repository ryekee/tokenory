// [INPUT]: Isolated HUD preferences and injected playback without audio output.
// [OUTPUT]: Verifies nine calibrated PCM levels, speed mapping, live, preview and stall sample selection, retry, cache invalidation, off-main playback and cancellation.
import AVFoundation
import XCTest
@testable import Tokenory

@MainActor
final class RamsSoundTests: XCTestCase {
    func testQueuedPlaybackDropsObsoleteSoundsWithoutMutingStall() async throws {
        let name = "Tokenory-queued-audio-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.theme = .rams
        prefs.soundEnabled = true
        prefs.volume = 0.4
        let queue = DispatchQueue(label: "test.hud.playback")
        let delivered = expectation(description: "Only the independent alert and latest theme tick survive")
        delivered.expectedFulfillmentCount = 2
        delivered.assertForOverFulfill = true
        let sound = HUDSound(queue: queue) { player in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertTrue([442, 52].contains(Int((player.duration * 1000).rounded())))
            delivered.fulfill()
            return true
        }
        queue.suspend()
        sound.drive(HUDUsageSound(tokens: 500_000, speed: nil, elapsed: 3), preferences: prefs)
        sound.tick(preferences: prefs)
        sound.preview(preferences: prefs)
        sound.playStallAlert(theme: .rams, volume: 0.4)
        prefs.soundEnabled = false
        sound.update(preferences: prefs)
        prefs.soundEnabled = true
        prefs.theme = .nixie
        sound.tick(preferences: prefs, now: 10)
        sound.tick(preferences: prefs, now: 11)
        queue.resume()
        await fulfillment(of: [delivered], timeout: 5)
    }

    func testStallAlertsUseThemedSamplesAndRecoverIndependentlyOfTicks() throws {
        let name = "Tokenory-stall-audio-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.volume = 0.42
        var plays: [AVAudioPlayer] = []
        let sound = HUDSound { player in
            plays.append(player)
            return plays.count != 1
        }
        sound.playStallAlert(theme: .mechanical, volume: 0)
        XCTAssertTrue(plays.isEmpty)
        sound.playStallAlert(theme: .mechanical, volume: prefs.volume)
        XCTAssertNotNil(sound.stallError)
        XCTAssertNil(sound.error)
        prefs.soundEnabled = true
        sound.tick(preferences: prefs, now: 1)
        XCTAssertNotNil(sound.stallError)
        prefs.soundEnabled = false
        sound.update(preferences: prefs)
        for theme in [HUDTheme.mechanical, .rams, .nixie, .liquidGlass] {
            sound.playStallAlert(theme: theme, volume: prefs.volume)
            XCTAssertNil(sound.stallError)
        }
        XCTAssertEqual(plays.map { Int(($0.duration * 1000).rounded()) }, [540, 35, 540, 442, 414, 321])
        guard plays.count == 6 else { return }
        XCTAssertFalse(plays[0] === plays[2])
        XCTAssertEqual(plays[5].volume, 0.42, accuracy: 0.001)
        prefs.volume = 0
        sound.update(preferences: prefs)
        XCTAssertEqual(plays[5].volume, 0)
    }

    func testThemeSwitchReplacesBothPlayersAndResetsTickGate() throws {
        let name = "Tokenory-Rams-audio-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.soundEnabled = true
        var plays: [AVAudioPlayer] = []
        let sound = HUDSound { player in
            plays.append(player)
            return true
        }
        sound.tick(preferences: prefs, now: 10)
        sound.preview(preferences: prefs)
        prefs.theme = .rams
        sound.tick(preferences: prefs, now: 10.01)
        sound.tick(preferences: prefs, now: 10.06)
        sound.preview(preferences: prefs)
        sound.tick(preferences: prefs, now: 10.12)
        prefs.theme = .nixie
        sound.preview(preferences: prefs)
        sound.tick(preferences: prefs, now: 10.125)
        prefs.theme = .mechanical
        sound.preview(preferences: prefs)
        sound.tick(preferences: prefs, now: 10.13)
        prefs.theme = .liquidGlass
        sound.tick(preferences: prefs, now: 11)
        sound.tick(preferences: prefs, now: 11.02)
        sound.tick(preferences: prefs, now: 11.05)
        sound.preview(preferences: prefs)
        let durations = plays.map { Int(($0.duration * 1000).rounded()) }
        XCTAssertEqual(durations.enumerated().filter { ![3, 5].contains($0.offset) }.map(\.element),
                       [35, 215, 78, 78, 52, 215, 35, 44, 44, 224])
        guard plays.count == 12 else { return }
        XCTAssertGreaterThan(durations[3], 135)
        XCTAssertGreaterThan(durations[5], 100)
        XCTAssertFalse(plays[2] === plays[3])
        XCTAssertTrue(plays[2] === plays[4])
        XCTAssertEqual(plays[2].numberOfChannels, 1)
    }

    func testUsageCadenceIsBoundedAndRespondsToSpeedSeparatelyFromVolume() throws {
        let amounts: [Int64] = [1, 5_000, 60_000, 110_000, 155_000, 225_000, 300_000, 400_000, 550_000]
        let counts = amounts.map {
            HUDUsageSound(tokens: $0, speed: 30, elapsed: nil).count
        }
        XCTAssertEqual(counts, [1, 3, 5, 7, 10, 13, 16, 19, 23])
        for (index, threshold) in amounts.enumerated() where index > 0 {
            XCTAssertEqual(HUDUsageSound(tokens: threshold - 1, speed: nil, elapsed: nil).count, counts[index - 1])
        }
        let speeds = [14.0, 23, 32, 44, 67, 80].map {
            HUDUsageSound(tokens: 190_267, speed: $0, elapsed: nil).spacing
        }
        XCTAssertTrue(zip(speeds, speeds.dropFirst()).allSatisfy { $0 > $1 })
        let slow = HUDUsageSound(tokens: 10_000, speed: 30, elapsed: 1.5)
        let fast = HUDUsageSound(tokens: 10_000, speed: 180, elapsed: 8)
        XCTAssertEqual(slow.count, fast.count)
        XCTAssertLessThan(fast.spacing, slow.spacing)
        XCTAssertLessThan(HUDUsageSound(tokens: 10_000, speed: nil, elapsed: 1.5).spacing,
                          HUDUsageSound(tokens: 10_000, speed: .nan, elapsed: 8).spacing)
        for (name, flap) in [("HUDRamsFlap", true), ("HUDNixieRelay", false)] {
            let source = try XCTUnwrap(NSDataAsset(name: name)?.data)
            let voice = try XCTUnwrap(HUDUsageSound.Voice(wav: source, flap: flap))
            let extremes = (amounts + [.max]).flatMap { tokens in
                [1.0, 32, 150].map { HUDUsageSound(tokens: tokens, speed: $0, elapsed: nil) }
            }
            for plan in extremes {
                let data = voice.render(plan)
                let player = try AVAudioPlayer(data: data)
                XCTAssertLessThan(player.duration, 0.6)
                XCTAssertEqual(player.numberOfChannels, 1)
                let peak = data.dropFirst(44).withUnsafeBytes { bytes in
                    bytes.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0
                }
                XCTAssertGreaterThan(peak, 1000)
                XCTAssertLessThan(peak, 12000)
            }
            XCTAssertLessThan(voice.render(fast).count, voice.render(slow).count)
        }
    }

    func testDriveRetriesAndDoesNotInterruptStallOrLanding() throws {
        let name = "HUD-drive-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = HUDPreferences(defaults: defaults)
        prefs.theme = .rams
        prefs.soundEnabled = true
        prefs.volume = 0.38
        var plays: [AVAudioPlayer] = []
        let sound = HUDSound { player in plays.append(player); return plays.count > 1 }
        let plan = HUDUsageSound(tokens: 20000, speed: 60, elapsed: nil)
        sound.drive(plan, preferences: prefs, now: 1)
        XCTAssertNotNil(sound.error)
        sound.drive(plan, preferences: prefs, now: 1.8)
        XCTAssertEqual(plays.count, 1)
        sound.drive(plan, preferences: prefs, now: 2)
        XCTAssertNil(sound.error)
        sound.tick(preferences: prefs, now: 2)
        sound.playStallAlert(theme: .rams, volume: prefs.volume)
        sound.stopTick()
        XCTAssertEqual(Set(plays.map(ObjectIdentifier.init)).count, 4)
        prefs.volume = 0
        sound.update(preferences: prefs)
        sound.drive(plan, preferences: prefs, now: 4)
        XCTAssertEqual(plays.count, 4)
        XCTAssertEqual(plays.last?.volume, 0)
        prefs.volume = 0.4
        prefs.soundEnabled = false
        sound.drive(plan, preferences: prefs, now: 5)
        XCTAssertEqual(plays.count, 4)
    }
}
