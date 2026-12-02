import Foundation

/// Where beat 1 of the bar is, as found by `DownbeatDetector`.
public struct DownbeatEstimate: Sendable, Equatable {
    /// Whole beats to add to the clock so beat 1 of the music lands on beat 0 of the bar
    /// (0 = already right; 1...3 otherwise; always forward, so the beat never runs backwards).
    public var shift: Int
    /// How clearly the winning position beats the runner-up (0 = undecided).
    public var confidence: Double
    /// Bars the estimate is based on.
    public var bars: Int
}

/// Finds beat 1 of the bar in 4/4 dance music, given the clock's beat grid and per-frame kick,
/// snare and bass levels (`BeatFeatureHistory`). Each of the four positions in the clock's bar
/// is scored as the candidate for beat 1:
///
/// - **Backbeat:** the snare or clap lands on beats 2 and 4. On its own it can't tell 1 from 3.
/// - **Accent:** beat 1 carries the strongest kick and the most bass (bass notes and chord
///   changes start there), which separates 1 from 3.
///
/// Pure and allocation-light; the clock calls it a few times a second on the last ~16 s.
public enum DownbeatDetector {
    /// Fewer bars than this and there's no estimate.
    public static let minBars = 4
    /// Half-width of the window around a beat in which kick and snare hits count, in beats.
    static let hitWindow = 0.15

    static let backbeatWeight = 1.0
    static let kickWeight = 0.5
    static let bassWeight = 0.5

    /// - Parameters:
    ///   - kick, snare, bass: frames, oldest first, all the same length and timing.
    ///   - beatAt: the clock's beat position at an uptime (whole numbers are beats; a multiple
    ///     of 4 is beat 0 of the bar).
    public static func estimate(
        kick: [Float], snare: [Float], bass: [Float],
        frameRate: Double, newestFrameTime: Double,
        beatAt: (Double) -> Double
    ) -> DownbeatEstimate? {
        let n = min(kick.count, snare.count, bass.count)
        guard n > 0, frameRate > 0 else { return nil }

        // Per beat: strongest kick and snare near it, mean bass over the beat.
        struct BeatFeature { var kick: Float = 0; var snare: Float = 0; var bassSum: Float = 0; var bassCount = 0 }
        var firstBeat = Int.max, lastBeat = Int.min
        var features: [Int: BeatFeature] = [:]
        features.reserveCapacity(64)
        for i in 0..<n {
            let t = newestFrameTime - Double(n - 1 - i) / frameRate
            let b = beatAt(t)
            let nearest = Int(b.rounded())
            var f = features[nearest] ?? BeatFeature()
            if abs(b - Double(nearest)) <= hitWindow {
                f.kick = max(f.kick, kick[i])
                f.snare = max(f.snare, snare[i])
            }
            // Bass belongs to the beat it follows (from just before the beat to the next one).
            let owner = Int(floor(b + 0.1))
            features[nearest] = f
            var o = features[owner] ?? BeatFeature()
            o.bassSum += bass[i]
            o.bassCount += 1
            features[owner] = o
            firstBeat = min(firstBeat, nearest)
            lastBeat = max(lastBeat, nearest)
        }
        // Only whole beats inside the window (the edges are partial).
        let beats = (firstBeat + 1)..<lastBeat
        guard beats.count >= minBars * 4 else { return nil }

        var kickSum = [Double](repeating: 0, count: 4)
        var snareSum = [Double](repeating: 0, count: 4)
        var bassSum = [Double](repeating: 0, count: 4)
        var counts = [Double](repeating: 0, count: 4)
        for beat in beats {
            guard let f = features[beat] else { continue }
            let c = ((beat % 4) + 4) % 4
            kickSum[c] += Double(f.kick)
            snareSum[c] += Double(f.snare)
            bassSum[c] += f.bassCount > 0 ? Double(f.bassSum / Float(f.bassCount)) : 0
            counts[c] += 1
        }
        guard counts.allSatisfy({ $0 > 0 }) else { return nil }
        let kickAvg = (0..<4).map { kickSum[$0] / counts[$0] }
        let snareAvg = (0..<4).map { snareSum[$0] / counts[$0] }
        let bassAvg = (0..<4).map { bassSum[$0] / counts[$0] }

        func normalized(_ v: [Double]) -> [Double] {
            let mean = v.reduce(0, +) / 4
            return mean > 1e-6 ? v.map { $0 / mean } : [0, 0, 0, 0]
        }
        let k = normalized(kickAvg), s = normalized(snareAvg), bs = normalized(bassAvg)

        // Score each position h as beat 1.
        let scores: [Double] = (0..<4).map { h in
            let backbeat = (s[(h + 1) % 4] + s[(h + 3) % 4] - s[h] - s[(h + 2) % 4]) / 2
            let kickAccent = k[h] - (k[(h + 1) % 4] + k[(h + 2) % 4] + k[(h + 3) % 4]) / 3
            let bassAccent = bs[h] - (bs[(h + 1) % 4] + bs[(h + 2) % 4] + bs[(h + 3) % 4]) / 3
            return backbeatWeight * backbeat + kickWeight * kickAccent + bassWeight * bassAccent
        }
        let ranked = scores.enumerated().sorted { $0.element > $1.element }
        let best = ranked[0], second = ranked[1]
        return DownbeatEstimate(
            shift: (4 - best.offset) % 4,
            confidence: max(0, best.element - second.element),
            bars: beats.count / 4
        )
    }
}
