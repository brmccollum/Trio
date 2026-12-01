import Foundation

/// Finds the instant a spoken word began, from a short history of loudness.
///
/// Speech recognition says *that* "go" was said, but only after a delay and without a precise time.
/// This looks back through the sound for where that word actually started.
enum OnsetFinder {
    struct Sample {
        /// Seconds, on the touch clock (uptime).
        let time: Double
        /// RMS loudness over 10 ms.
        let level: Float
        /// Share of samples that cross zero (0...1). Voices are low; radio hiss and squelch are high.
        let crossings: Float
    }

    /// 10 ms frames of loudness and zero crossings for a run of samples starting at `start`.
    static func frames(_ samples: UnsafeBufferPointer<Float>, rate: Double, start: Double) -> [Sample] {
        let size = max(1, Int(rate * 0.01))
        var out: [Sample] = []
        var i = 0
        while i + size <= samples.count {
            var energy: Float = 0
            var crossings = 0
            var previous = samples[i]
            for j in i..<(i + size) {
                let x = samples[j]
                energy += x * x
                if (x >= 0) != (previous >= 0) { crossings += 1 }
                previous = x
            }
            out.append(Sample(time: start + Double(i) / rate, level: (energy / Float(size)).squareRoot(),
                              crossings: Float(crossings) / Float(size)))
            i += size
        }
        return out
    }

    /// Starts of voiced sounds in `from...to` that each followed at least `quietGap` of quiet, oldest first.
    /// "Voiced" excludes hiss and squelch bursts, which cross zero far more often than a voice does.
    static func onsets(in samples: [Sample], from: Double, to: Double, quietGap: Double = 0.2,
                       requireVoiced: Bool = true) -> [Double] {
        let history = samples.filter { $0.time >= from - 1.5 && $0.time <= to }
        guard history.count > 30 else { return [] }
        let sorted = history.map(\.level).sorted()
        let floor = sorted[sorted.count / 5]
        let peak = sorted[sorted.count - 1]
        guard peak > max(floor * 3, 0.002) else { return [] }
        let quiet = floor + (peak - floor) * 0.05
        let loud = floor + (peak - floor) * 0.25
        let voicedLimit: Float = 0.2

        var quietSince: Double? = history.first?.time
        var riseStart: Double?
        var riseIndex = 0
        var quietRun = 0.0
        var inSound = false
        var noisyStreak = 0
        var found: [Double] = []
        for (index, s) in history.enumerated() {
            let voiced = s.level > quiet && (!requireVoiced || s.crossings < voicedLimit)
            if !voiced {
                // A hard consonant ("G") is briefly noisy at the start of a word; don't let one or two
                // such frames break a word that has just begun.
                if riseStart != nil, s.level > quiet, noisyStreak < 2 {
                    noisyStreak += 1
                    continue
                }
                if quietSince == nil { quietSince = s.time }
                riseStart = nil
                inSound = false
                noisyStreak = 0
                continue
            }
            noisyStreak = 0
            if riseStart == nil {
                riseStart = s.time
                riseIndex = index
                quietRun = quietSince.map { s.time - $0 } ?? 0
            }
            quietSince = nil
            if !inSound, s.level >= loud, riseStart != nil {
                inSound = true
                // Walk back over up to 40 ms of sound just before the voice: the burst of the "G".
                var start = riseIndex
                while start > 0, riseIndex - start < 4, history[start - 1].level > quiet { start -= 1 }
                let onset = history[start].time
                if onset >= from, quietRun >= quietGap { found.append(onset) }
            }
        }
        return found
    }

    /// Where the "go" began. `trailingGoes` is how many times "go" was just heard in a row
    /// ("go, go, go" = 3): the start is that many words back from the latest.
    static func goOnset(in samples: [Sample], heardAt: Double, trailingGoes: Int) -> Double? {
        let found = onsets(in: samples, from: heardAt - 2.5, to: heardAt)
        guard !found.isEmpty else { return nil }
        return found[max(0, found.count - max(1, trailingGoes))]
    }
}
