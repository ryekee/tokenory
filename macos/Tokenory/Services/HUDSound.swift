// [INPUT]: Drum tooth crossings and user changes to mute/volume.
// [OUTPUT]: Independent one-shot drum clicks and previews, with retry after playback fails.
// [POS]: Reuses two AVAudioPlayer instances for the bundled HUDDrumClick sample. No persistent audio engine.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import AVFoundation
import Observation

@MainActor @Observable
final class HUDSound {
    static let shared = HUDSound()
    private(set) var error: String?
    @ObservationIgnored private var rollPlayer: AVAudioPlayer?
    @ObservationIgnored private var previewPlayer: AVAudioPlayer?
    @ObservationIgnored private var nextTickTime: TimeInterval = 0
    private let startPlayback: (AVAudioPlayer) -> Bool

    init(startPlayback: @escaping (AVAudioPlayer) -> Bool = { $0.play() }) {
        self.startPlayback = startPlayback
    }

    func update(preferences: HUDPreferences) {
        let vol = Float(preferences.volume)
        rollPlayer?.volume = vol
        previewPlayer?.volume = vol
        if !preferences.soundEnabled || preferences.volume == 0 {
            stop()
            previewPlayer?.stop()
        }
    }

    func tick(preferences: HUDPreferences, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard preferences.soundEnabled, preferences.volume > 0, now >= nextTickTime else { return }
        rollPlayer = play(rollPlayer, volume: preferences.volume)
        // Avoid asking for an unavailable output on each drum crossing.
        nextTickTime = now + (rollPlayer == nil ? 1 : 0.04)
    }

    func preview(preferences: HUDPreferences) {
        update(preferences: preferences)
        guard preferences.soundEnabled, preferences.volume > 0 else { return }
        previewPlayer = play(previewPlayer, volume: preferences.volume)
    }

    func stop() {
        rollPlayer?.stop()
    }

    // Use the player's start result for retry. AVAudioPlayerNode.play() previously
    // raised an Objective-C exception that Swift's catch could not handle.
    private func play(_ existing: AVAudioPlayer?, volume: Double) -> AVAudioPlayer? {
        do {
            let player = try existing ?? Self.makePlayer()
            player.volume = Float(volume)
            player.currentTime = 0
            guard startPlayback(player) else {
                error = L("hud.sound.unavailable")
                return nil
            }
            error = nil
            return player
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    private static func makePlayer() throws -> AVAudioPlayer {
        guard let sample = NSDataAsset(name: "HUDDrumClick") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try AVAudioPlayer(data: sample.data, fileTypeHint: AVFileType.wav.rawValue)
    }
}
