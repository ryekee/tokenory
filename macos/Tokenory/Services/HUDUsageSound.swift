// [INPUT]: Newly collected tokens, generation speed or time between collection reports.
// [OUTPUT]: A bounded, non-looping ratchet or electrical pulse train using the theme's own PCM.
// [POS]: Pure sound design. No timers, audio devices or ledger queries.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

struct HUDUsageSound {
    let count: Int
    let spacing: Double

    init(tokens: Int64, speed: Double?, elapsed: Double?) {
        // Keep input/cache bursts perceptible without playing a long backlog.
        count = min(15, 1 + Int(pow(max(0, log10(Double(max(1, tokens))) - 1), 1.55) * 1.4))
        let pace: Double
        if let speed, speed.isFinite, speed > 0 {
            pace = min(1, max(0, log2(speed / 20) / 3.5))
        } else if let elapsed, elapsed > 0 {
            // Collection is batched (normally at least 1.5 s apart).
            pace = min(1, 1.5 / elapsed)
        } else {
            pace = 0.4
        }
        spacing = min(0.078, 0.51 / Double(count)) * (1 - 0.55 * pace)
    }

    struct Voice {
        private let header: Data
        private let original: [Int16]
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
            // Shorten and high-pass the impact. Leave the body of the sound to the original sample.
            let decay = Double(Self.rate) * (flap ? 0.012 : 0.005)
            clicks = [1.65, 1.49, 1.74, 1.54, 1.62].map { ratio in
                var low = 0.0
                return (0..<Int(Double(source.count) / ratio)).map { i in
                    let position = Double(i) * ratio
                    let j = Int(position)
                    let x = Double(source[j])
                    let sample = x + (Double(source[j + 1]) - x) * (position - Double(j))
                    low += 0.24 * (sample - low)
                    return Int16(clamping: Int((sample - low) * exp(-Double(i) / decay)))
                }
            }
        }

        func render(_ plan: HUDUsageSound, preview: Bool = false) -> Data {
            let step = plan.spacing * (flap ? 0.72 : 1)
            let delay = flap ? 0.0 : step
            let last = delay + Double(plan.count - 1) * step
            let impact = Int((flap ? max(0.135, last + 0.028) : 0) * Double(Self.rate))
            let length = Int(last * Double(Self.rate)) + (clicks.map(\.count).max() ?? 0)
            var pcm = [Int16](repeating: 0, count: max(length, preview ? impact + original.count : 0))
            if preview { pcm.replaceSubrange(impact..<(impact + original.count), with: original) }
            for i in 0..<plan.count {
                let offset = Int((delay + Double(i) * step) * Double(Self.rate))
                let gain = (flap ? 0.62 : 0.48) * (1 - 0.36 * Double(i) / Double(plan.count))
                for (j, sample) in clicks[i % clicks.count].enumerated() {
                    pcm[offset + j] = Int16(clamping: Int(pcm[offset + j]) + Int(Double(sample) * gain))
                }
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
