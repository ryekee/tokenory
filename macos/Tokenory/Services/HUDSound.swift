// [INPUT]: HUD readings, ticks, preview, alert and sound preference changes on the main actor.
// [OUTPUT]: Serialized playback with theme-specific previews with separate alert status and no audio I/O on the UI thread.
// [POS]: HUDSound owns scheduling and observation. HUDSoundOutput owns AVAudioPlayer and PCM state.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import AVFoundation
import Observation

@MainActor @Observable
final class HUDSound {
    static let shared = HUDSound()
    private(set) var error: String?
    private(set) var stallError: String?

    private enum Channel { case tick, drive, preview, stall }
    private let output: HUDSoundOutput
    private let queue: DispatchQueue?
    @ObservationIgnored private var pending: [Channel: DispatchWorkItem] = [:]
    @ObservationIgnored private var theme: HUDTheme?
    @ObservationIgnored private var nextTick: TimeInterval = 0
    @ObservationIgnored private var nextDrive: TimeInterval = 0

    convenience init() {
        self.init(queue: DispatchQueue(label: "ee.ryek.tokenory.hud-sound", qos: .userInitiated),
                  playback: { $0.play() })
    }

    init(queue: DispatchQueue, playback: @escaping @Sendable (AVAudioPlayer) -> Bool) {
        self.queue = queue
        self.output = HUDSoundOutput(startPlayback: playback)
    }

    // Synchronous test doubles can inspect their players on the invoking actor.
    init(startPlayback: @escaping (AVAudioPlayer) -> Bool) {
        queue = nil
        output = HUDSoundOutput(startPlayback: startPlayback)
    }

    private func cancel(_ channel: Channel) {
        pending.removeValue(forKey: channel)?.cancel()
    }

    private func submit(_ channel: Channel? = nil,
                        _ action: @escaping @Sendable (HUDSoundOutput) -> Bool?) {
        guard let queue else {
            if let success = action(output) { report(success, stall: channel == .stall) }
            return
        }
        // A busy output device must not replay a backlog of ticks after it recovers.
        let item = DispatchWorkItem { @Sendable [weak self, output] in
            guard let success = action(output) else { return }
            Task { @MainActor [weak self] in self?.report(success, stall: channel == .stall) }
        }
        if let channel {
            cancel(channel)
            pending[channel] = item
        }
        queue.async(execute: item)
    }

    private func report(_ success: Bool, stall: Bool) {
        let issue = success ? nil : L("hud.sound.unavailable")
        if stall { stallError = issue } else { error = issue }
    }

    private func select(_ next: HUDTheme) {
        guard next != theme else { return }
        theme = next
        nextTick = 0
        nextDrive = 0
        cancel(.tick)
        cancel(.drive)
        cancel(.preview)
        submit { $0.select(next); return nil }
    }

    func update(preferences: HUDPreferences) {
        select(preferences.theme)
        let volume = Float(preferences.volume)
        let enabled = preferences.soundEnabled && volume > 0
        if !enabled { cancel(.tick); cancel(.drive); cancel(.preview) }
        if volume == 0 { cancel(.stall) }
        submit { $0.update(volume: volume, enabled: enabled); return nil }
    }

    func tick(preferences: HUDPreferences, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        select(preferences.theme)
        guard preferences.soundEnabled, preferences.volume > 0, now >= nextTick else { return }
        nextTick = now + (theme == .mechanical || theme == .liquidGlass ? 0.04 : 0.08)
        let volume = Float(preferences.volume)
        submit(.tick) { $0.tick(volume: volume, now: now) }
    }

    func drive(_ plan: HUDUsageSound, preferences: HUDPreferences,
               now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        select(preferences.theme)
        guard preferences.soundEnabled, preferences.volume > 0, now >= nextDrive,
              theme == .rams || theme == .nixie else { return }
        nextDrive = now + 0.08
        let volume = Float(preferences.volume)
        submit(.drive) { $0.drive(plan, volume: volume, now: now) }
    }

    func preview(preferences: HUDPreferences) {
        update(preferences: preferences)
        guard preferences.soundEnabled, preferences.volume > 0 else { return }
        let volume = Float(preferences.volume)
        submit(.preview) { $0.preview(volume: volume) }
    }

    func playStallAlert(theme: HUDTheme, volume: Double = HUDPreferences.shared.volume) {
        guard volume > 0 else { return }
        submit(.stall) { $0.alert(theme: theme, volume: Float(volume)) }
    }

    func stop() {
        cancel(.drive)
        cancel(.tick)
        submit { $0.stop(); return nil }
    }

    func stopTick() {
        cancel(.tick)
        submit { $0.stopTick(); return nil }
    }
}

// Confined to one serial queue, or to the main actor for injected synchronous test doubles.
// No player or mutable audio state crosses the queue boundary.
private final class HUDSoundOutput: @unchecked Sendable {
    private var stallPlayer: AVAudioPlayer?
    private var rollPlayer: AVAudioPlayer?
    private var previewPlayer: AVAudioPlayer?
    private var drivePlayer: AVAudioPlayer?
    private var voice: HUDUsageSound.Voice?
    private var retryTickAt: TimeInterval = 0
    private var retryDriveAt: TimeInterval = 0
    private var sample: Sample = .drum
    private enum Sample: String {
        case drum = "HUDDrumClick"
        case flap = "HUDRamsFlap"
        case relay = "HUDNixieRelay"
        case glass = "HUDGlassTick"
    }
    private let startPlayback: (AVAudioPlayer) -> Bool

    init(startPlayback: @escaping (AVAudioPlayer) -> Bool) {
        self.startPlayback = startPlayback
    }

    func select(_ theme: HUDTheme) {
        let next: Sample = switch theme {
        case .mechanical: .drum
        case .rams: .flap
        case .nixie: .relay
        case .liquidGlass: .glass
        }
        guard sample != next else { return }
        stop()
        voice = nil
        retryDriveAt = 0
        retryTickAt = 0
        previewPlayer?.stop()
        rollPlayer = nil
        previewPlayer = nil
        sample = next
    }

    func update(volume: Float, enabled: Bool) {
        stallPlayer?.volume = volume
        if volume == 0 { stallPlayer?.stop() }
        drivePlayer?.volume = volume
        rollPlayer?.volume = volume
        previewPlayer?.volume = volume
        if !enabled {
            stop()
            previewPlayer?.stop()
        }
    }

    func tick(volume: Float, now: TimeInterval) -> Bool? {
        guard now >= retryTickAt else { return nil }
        rollPlayer = play(rollPlayer, volume: volume, asset: sample.rawValue)
        if rollPlayer == nil { retryTickAt = now + 1 }
        return rollPlayer != nil
    }

    private func burstPlayer(_ plan: HUDUsageSound, preview: Bool) -> AVAudioPlayer? {
        guard sample == .flap || sample == .relay else { return nil }
        if voice == nil, let wav = NSDataAsset(name: sample.rawValue)?.data {
            voice = HUDUsageSound.Voice(wav: wav, flap: sample == .flap)
        }
        guard let data = voice?.render(plan, preview: preview) else { return nil }
        return try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue)
    }

    func drive(_ plan: HUDUsageSound, volume: Float, now: TimeInterval) -> Bool? {
        guard now >= retryDriveAt else { return nil }
        drivePlayer?.stop()
        drivePlayer = nil
        if let player = burstPlayer(plan, preview: false) {
            player.volume = volume
            if startPlayback(player) { drivePlayer = player }
        }
        if drivePlayer == nil { retryDriveAt = now + 1 }
        return drivePlayer != nil
    }

    // One buffer keeps the confirmation audible even if the output wakes late.
    // The normal tick still plays just one tooth, with no additional scheduling.
    private func previewSound() -> AVAudioPlayer? {
        switch sample {
        case .flap, .relay:
            return burstPlayer(HUDUsageSound(tokens: 190_000, speed: 32, elapsed: nil), preview: true)
        case .drum, .glass:
            // Both assets are canonical mono PCM16 WAV at 44.1 kHz.
            guard var wav = NSDataAsset(name: sample.rawValue)?.data, wav.count > 44,
                  wav[36..<40].elementsEqual("data".utf8) else { return nil }
            let tick = wav.dropFirst(44)
            for frame in [3_087, 7_938] { // 70 ms and 180 ms
                guard wav.count <= 44 + frame * 2 else { return nil }
                wav.count = 44 + frame * 2
                wav.append(tick)
            }
            for offset in [4, 40] {
                withUnsafeBytes(of: UInt32(wav.count - offset - 4).littleEndian) {
                    wav.replaceSubrange(offset..<offset + 4, with: $0)
                }
            }
            return try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
        }
    }

    func preview(volume: Float) -> Bool {
        if previewPlayer == nil {
            previewPlayer = previewSound()
        }
        previewPlayer = play(previewPlayer, volume: volume, asset: sample.rawValue)
        return previewPlayer != nil
    }

    func alert(theme: HUDTheme, volume: Float) -> Bool {
        let asset: String = switch theme {
        case .mechanical: "HUDMechanicalStall"
        case .rams: "HUDRamsStall"
        case .nixie: "HUDNixieStall"
        case .liquidGlass: "HUDGlassStall"
        }
        stallPlayer?.stop()
        stallPlayer = play(nil, volume: volume, asset: asset)
        return stallPlayer != nil
    }

    func stop() {
        drivePlayer?.stop()
        drivePlayer = nil
        stopTick()
    }

    func stopTick() { rollPlayer?.stop() }

    private func play(_ existing: AVAudioPlayer?, volume: Float, asset: String) -> AVAudioPlayer? {
        guard let player = existing ?? makePlayer(named: asset) else { return nil }
        player.volume = volume
        player.currentTime = 0
        return startPlayback(player) ? player : nil
    }

    private func makePlayer(named name: String) -> AVAudioPlayer? {
        guard let asset = NSDataAsset(name: name) else { return nil }
        return try? AVAudioPlayer(data: asset.data, fileTypeHint: AVFileType.wav.rawValue)
    }
}
