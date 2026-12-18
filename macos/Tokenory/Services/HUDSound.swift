// [INPUT]: Drum crossings, visible glass steps, flap landings, tube ignition, stalled sessions, theme and sound preferences.
// [OUTPUT]: Localized playback failures, independent one-shot effects and previews, with retry after playback fails.
// [POS]: Separate players for rolling, preview and stall alerts. No persistent audio engine.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import AVFoundation
import Observation

@MainActor @Observable
final class HUDSound {
    static let shared = HUDSound()
    private(set) var error: String?
    private(set) var stallError: String?
    @ObservationIgnored private var stallPlayer: AVAudioPlayer?
    @ObservationIgnored private var rollPlayer: AVAudioPlayer?
    @ObservationIgnored private var previewPlayer: AVAudioPlayer?
    @ObservationIgnored private var nextTickTime: TimeInterval = 0
    @ObservationIgnored private var sample: Sample = .drum
    private enum Sample: String {
        case drum = "HUDDrumClick"
        case flap = "HUDRamsFlap"
        case relay = "HUDNixieRelay"
        case glass = "HUDGlassTick"
    }
    private let startPlayback: (AVAudioPlayer) -> Bool

    init(startPlayback: @escaping (AVAudioPlayer) -> Bool = { $0.play() }) {
        self.startPlayback = startPlayback
    }

    private func selectSample(_ preferences: HUDPreferences) {
        let next: Sample = switch preferences.theme {
        case .mechanical: .drum
        case .rams: .flap
        case .nixie: .relay
        case .liquidGlass: .glass
        }
        guard sample != next else { return }
        rollPlayer?.stop()
        previewPlayer?.stop()
        rollPlayer = nil
        previewPlayer = nil
        nextTickTime = 0
        sample = next
    }

    func update(preferences: HUDPreferences) {
        selectSample(preferences)
        let vol = Float(preferences.volume)
        stallPlayer?.volume = vol
        if vol == 0 { stallPlayer?.stop() }
        rollPlayer?.volume = vol
        previewPlayer?.volume = vol
        if !preferences.soundEnabled || preferences.volume == 0 {
            stop()
            previewPlayer?.stop()
        }
    }

    func tick(preferences: HUDPreferences, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        selectSample(preferences)
        guard preferences.soundEnabled, preferences.volume > 0, now >= nextTickTime else { return }
        rollPlayer = play(rollPlayer, volume: preferences.volume, asset: sample.rawValue)
        error = rollPlayer == nil ? L("hud.sound.unavailable") : nil
        // Avoid asking for an unavailable output on each drum crossing.
        let spacing = sample == .drum || sample == .glass ? 0.04 : 0.08
        nextTickTime = now + (rollPlayer == nil ? 1 : spacing)
    }

    func preview(preferences: HUDPreferences) {
        update(preferences: preferences)
        guard preferences.soundEnabled, preferences.volume > 0 else { return }
        previewPlayer = play(previewPlayer, volume: preferences.volume, asset: sample.rawValue)
        error = previewPlayer == nil ? L("hud.sound.unavailable") : nil
    }

    // Stall alerts have their own switch. Rolling and preview activity must not interrupt them.
    func playStallAlert(theme: HUDTheme, volume: Double = HUDPreferences.shared.volume) {
        guard volume > 0 else { return }
        let asset: String = switch theme {
        case .mechanical: "HUDMechanicalStall"
        case .rams: "HUDRamsStall"
        case .nixie: "HUDNixieStall"
        case .liquidGlass: "HUDGlassStall"
        }
        stallPlayer?.stop()
        stallPlayer = play(nil, volume: volume, asset: asset)
        stallError = stallPlayer == nil ? L("hud.sound.unavailable") : nil
    }

    func stop() {
        rollPlayer?.stop()
    }

    // Use the player's start result for retry. AVAudioPlayerNode.play() previously
    // raised an Objective-C exception that Swift's catch could not handle.
    private func play(_ existing: AVAudioPlayer?, volume: Double, asset: String) -> AVAudioPlayer? {
        guard let player = existing ?? makePlayer(named: asset) else { return nil }
        player.volume = Float(volume)
        player.currentTime = 0
        return startPlayback(player) ? player : nil
    }

    private func makePlayer(named name: String) -> AVAudioPlayer? {
        guard let asset = NSDataAsset(name: name) else { return nil }
        return try? AVAudioPlayer(data: asset.data, fileTypeHint: AVFileType.wav.rawValue)
    }
}
