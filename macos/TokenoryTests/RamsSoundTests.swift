// [INPUT]: Isolated HUD preferences and injected playback without audio output.
// [OUTPUT]: Verifies live and preview sample selection, cache invalidation and gating.
import AVFoundation
import XCTest
@testable import Tokenory

@MainActor
final class RamsSoundTests: XCTestCase {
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
        XCTAssertEqual(plays.map { Int(($0.duration * 1000).rounded()) }, [35, 35, 78, 78, 78, 52, 52, 35, 35, 44, 44])
        guard plays.count == 11 else { return }
        XCTAssertFalse(plays[2] === plays[3])
        XCTAssertTrue(plays[2] === plays[4])
        XCTAssertEqual(plays[2].numberOfChannels, 1)
    }
}
