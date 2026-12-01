import AppKit

/// Yap's sounds: a short mechanical click as a take starts, like a key going down, and a softer,
/// lower one as it ends, like the key coming back up. A double tap that turns on hands-free answers
/// with a brighter click-click, like a latch catching. Synthesised once, so there is no audio file
/// to ship.
enum Click {
    static let press = sound(tone: 2_600, body: 190, level: 0.55)
    static let release = sound(tone: 1_900, body: 150, level: 0.35)
    static let latch = NSSound(data: wav(latchSamples()))

    /// The gap between the two clicks of the latch.
    static let latchGap = 0.055

    static let sampleRate = 44_100.0
    /// Long enough for the body of the click to die away.
    static let duration = 0.045

    static func play(_ sound: NSSound?) {
        guard let sound else { return }
        // An NSSound that is still playing ignores play(), so a quick second take restarts it.
        sound.stop()
        sound.play()
    }

    private static func sound(tone: Double, body: Double, level: Double) -> NSSound? {
        NSSound(data: wav(samples(tone: tone, body: body, level: level)))
    }

    /// Three parts, each dying away fast: a burst of high-passed noise for the tick of plastic on
    /// plastic, a short ring at `tone` for the switch, and a low `body` thump for the key bottoming out.
    static func samples(tone: Double, body: Double, level: Double) -> [Float] {
        let count = Int(sampleRate * duration)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var previousNoise = 0.0
        var raw = [Double](repeating: 0, count: count)
        for n in 0..<count {
            let t = Double(n) / sampleRate
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double(seed >> 11) / Double(UInt64(1) << 53) * 2 - 1
            // The difference of successive samples keeps only the bright part of the noise.
            let noise = white - previousNoise
            previousNoise = white
            let attack = 1 - exp(-t / 0.0004)
            let tick = 0.5 * noise * exp(-t / 0.0010)
            let ring = 0.45 * sin(2 * .pi * tone * t) * exp(-t / 0.0035) * attack
            let thump = 0.5 * sin(2 * .pi * body * t) * exp(-t / 0.009) * attack
            raw[n] = tick + ring + thump
        }
        let peak = raw.map(abs).max() ?? 1
        let fade = Int(sampleRate * 0.005)
        return raw.enumerated().map { n, value in
            let tail = n >= count - fade ? Double(count - n) / Double(fade) : 1
            return Float(value / peak * level * tail)
        }
    }

    /// Two quick, brighter clicks, the second a little higher and quieter.
    static func latchSamples() -> [Float] {
        let first = samples(tone: 3_100, body: 230, level: 0.45)
        let second = samples(tone: 3_500, body: 260, level: 0.38)
        let offset = Int(sampleRate * latchGap)
        var mixed = [Float](repeating: 0, count: offset + second.count)
        for (n, value) in first.enumerated() { mixed[n] += value }
        for (n, value) in second.enumerated() { mixed[offset + n] += value }
        return mixed
    }

    /// 16-bit mono PCM in a WAV container, which NSSound reads from memory.
    static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(sampleRate)
        let payload = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + payload)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(rate)
        append(rate * 2)  // bytes per second
        append(UInt16(2))  // bytes per frame
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(payload)
        for sample in samples {
            append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
        }
        return data
    }
}
