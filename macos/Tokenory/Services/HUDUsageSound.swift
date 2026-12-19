// [INPUT]: Newly collected tokens, generation speed or time between collection reports.
// [OUTPUT]: Nine bounded ratchet and relay levels with a distinct closing impact using the theme's own PCM.
// [POS]: Pure sound design. No timers, audio devices or ledger queries.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

struct HUDUsageSound {
    let count: Int
    let spacing: Double

    init(tokens: Int64, speed: Double?, elapsed: Double?) {
        // Preserve light taps for short requests. Spread cache-heavy batches across
        // the middle levels, reserving the last two for unusually large updates.
        let level: (count: Int, milliseconds: Double) = switch tokens {
        case ..<5_000: (1, 66)
        case ..<60_000: (3, 63)
        case ..<110_000: (5, 56)
        case ..<155_000: (7, 50)
        case ..<225_000: (10, 44)
        case ..<300_000: (13, 37)
        case ..<400_000: (16, 31)
        case ..<550_000: (19, 26)
        default: (23, 21)
        }
        count = level.count
        let pace: Double
        if let speed, speed.isFinite, speed > 0 {
            // Resolve differences around 20–45 tok/s while retaining headroom for parallel work.
            pace = log(min(100, max(10, speed)) / 10) / log(10)
        } else if let elapsed, elapsed.isFinite, elapsed > 0 {
            pace = log(20 / min(20, max(1.5, elapsed))) / log(20 / 1.5)
        } else {
            pace = 0.5
        }
        spacing = level.milliseconds * (1 - 0.48 * pace) / 1_000
    }

    struct Voice {
        private let header: Data
        private let original: [Int16]
        private let latch: [Int16]
        private let clicks: [[Int16]]
        private let flap: Bool
        private static let rate = 44_100

        init?(wav: Data, flap: Bool) {
            // Both bundled assets use the canonical 44-byte mono PCM16 WAV header.
            guard wav.count > 44, wav.count.isMultiple(of: 2),
                  wav.starts(with: "RIFF".utf8), wav[8..<16].elementsEqual("WAVEfmt ".utf8),
                  wav[20..<28].elementsEqual([1, 0, 1, 0, 68, 172, 0, 0]),
                  wav[34..<40].elementsEqual([16, 0] + Array("data".utf8)) else { return nil }
            self.flap = flap
            header = wav.prefix(44)
            let source = wav.dropFirst(44).withUnsafeBytes { bytes in
                (0..<(bytes.count / 2)).map { bytes.loadUnaligned(fromByteOffset: 2 * $0, as: Int16.self) }
            }
            original = source
            // A short, heavier return stroke ends the train even when the displayed cents stay fixed.
            let latchLength = Int(0.046 * Double(Self.rate))
            latch = (0..<latchLength).map { i in
                let index = Int(Double(i) * (flap ? 0.86 : 0.91))
                guard index < source.count else { return 0 }
                let fade = min(1, Double(latchLength - i) / 350)
                return Int16(Double(source[index]) * fade * (flap ? 0.55 : 0.45))
            }
            // Preserve more of the ratchet body and keep the relay contact short and dry.
            let decay = Double(Self.rate) * (flap ? 0.016 : 0.007)
            clicks = [1.42, 1.68, 1.52, 1.77, 1.58].map { ratio in
                var low = 0.0
                return (0..<Int(Double(source.count) / ratio)).map { i in
                    let position = Double(i) * ratio
                    let j = Int(position)
                    let x = Double(source[j])
                    let sample = x + (Double(source[j + 1]) - x) * (position - Double(j))
                    low += 0.24 * (sample - low)
                    return Int16(clamping: Int((sample - 0.65 * low) * exp(-Double(i) / decay)))
                }
            }
        }

        func render(_ plan: HUDUsageSound, preview: Bool = false) -> Data {
            let step = plan.spacing * (flap ? 0.92 : 1)
            let delay = flap ? 0.0 : min(step, 0.032)
            let last = delay + Double(plan.count - 1) * step
            let closing = Int((last + 0.026) * Double(Self.rate))
            let impact = flap ? Int(0.135 * Double(Self.rate)) : 0
            let length = closing + latch.count
            var pcm = [Int16](repeating: 0, count: max(length, preview ? impact + original.count : 0))
            if preview { pcm.replaceSubrange(impact..<(impact + original.count), with: original) }
            func mix(_ samples: [Int16], at offset: Int, gain: Double) {
                for (j, sample) in samples.enumerated() {
                    pcm[offset + j] = Int16(clamping: Int(pcm[offset + j]) + Int(Double(sample) * gain))
                }
            }
            for i in 0..<plan.count {
                let progress = Double(i) / Double(max(1, plan.count - 1))
                // The ratchet coasts to a stop. Relay contacts arrive in tight pairs.
                let phase = flap ? progress * (0.82 + 0.18 * progress) : progress
                let stagger = !flap && i.isMultiple(of: 2) && i > 0 && i < plan.count - 1 ? step * 0.17 : 0
                let offset = Int((delay + (last - delay) * phase + stagger) * Double(Self.rate))
                let accent = i.isMultiple(of: flap ? 3 : 2) ? 1.0 : 0.72
                let gain = (flap ? 0.84 : 0.60) * accent * (1 - 0.14 * progress)
                mix(clicks[i % clicks.count], at: offset, gain: gain)
            }
            if plan.count >= 5 {
                mix(latch, at: closing, gain: min(1, 0.52 + Double(plan.count) * 0.025))
            }
            var data = header
            for (offset, size) in [(4, pcm.count * 2 + 36), (40, pcm.count * 2)] {
                withUnsafeBytes(of: UInt32(size).littleEndian) { data.replaceSubrange(offset..<offset+4, with: $0) }
            }
            pcm.withUnsafeBytes { data.append(contentsOf: $0) }
            return data
        }
    }
}
