import Accelerate
import Foundation

/// One tempo/phase reading from the onset signal.
public struct TempoEstimate: Sendable, Equatable {
    /// Detected tempo, already folded into the preferred range where the evidence allows.
    public var bpm: Double
    /// 0 ... 1: how strongly the onsets repeat at this tempo (normalized autocorrelation).
    public var confidence: Double
    /// Uptime of the most recent beat in the analysed window.
    public var lastBeatTime: Double
    /// Mean onset strength over the window; near 0 in silence or a beatless breakdown.
    public var onsetLevel: Double
    /// Mean onset strength over the newest `recentWindow` seconds. Much lower than `onsetLevel`
    /// means the beat just stopped (breakdown) and the window is living on older beats.
    public var recentOnsetLevel: Double
}

/// Estimates tempo and beat phase from an onset-strength signal (see `OnsetHistory`).
///
/// 1. Autocorrelate the lightly smoothed, mean-removed onsets.
/// 2. Score each candidate tempo with a comb over up to eight beat-period multiples, which
///    separates the real tempo from 2:3 / 3:4 relatives (8th-note riffs, dembow).
/// 3. Half and double tempo score alike, so fold the winner into the one-octave
///    `preferredRange` when the folded tempo has at least half its beat strength.
/// 4. Refine the period on the furthest multiple that fits the window, for sub-frame precision.
/// 5. Fold the recent onsets modulo the period to find where the beats fall.
///
/// Not thread-safe; owned by one queue. Reuses its buffers between calls.
public struct TempoEstimator {
    public var searchRange: ClosedRange<Double>
    /// One octave wide on purpose: every tempo has exactly one half/double inside it
    /// (85 stays 85, 150 stays 150, 172 drum & bass reads as 86; ×2 fixes that).
    public var preferredRange: ClosedRange<Double>
    /// Seconds of recent onsets used to locate the beat phase.
    public var phaseWindow: Double = 4.0
    /// Seconds over which `recentOnsetLevel` is measured.
    public var recentWindow: Double = 2.0
    /// Delay from a hit in the audio to its onset frame (analysis window), subtracted from beat times.
    public var onsetLatency: Double

    private var smoothed: [Float] = []
    private var centered: [Float] = []
    private var acf: [Float] = []

    /// Minimum seconds of onsets needed before estimating.
    public static let minimumSeconds: Double = 4.0
    private static let bpmStep: Double = 0.1

    public init(
        searchRange: ClosedRange<Double> = 70...180,
        preferredRange: ClosedRange<Double> = 80...160,
        onsetLatency: Double = 0.0
    ) {
        self.searchRange = searchRange
        self.preferredRange = preferredRange
        self.onsetLatency = onsetLatency
    }

    public mutating func estimate(onsets: [Float], frameRate: Double, newestFrameTime: Double) -> TempoEstimate? {
        let n = onsets.count
        guard frameRate > 0, Double(n) >= Self.minimumSeconds * frameRate else { return nil }

        // Smooth with [1 2 1]/4 so single-frame peaks have width and interpolate cleanly.
        smoothed.removeAll(keepingCapacity: true)
        for i in 0..<n {
            let prev = onsets[max(0, i - 1)]
            let next = onsets[min(n - 1, i + 1)]
            smoothed.append(0.25 * prev + 0.5 * onsets[i] + 0.25 * next)
        }

        var mean: Float = 0
        vDSP_meanv(smoothed, 1, &mean, vDSP_Length(n))
        let onsetLevel = Double(mean)
        let recentCount = max(1, min(n, Int(recentWindow * frameRate)))
        var recentMean: Float = 0
        smoothed.withUnsafeBufferPointer { buf in
            vDSP_meanv(buf.baseAddress! + (n - recentCount), 1, &recentMean, vDSP_Length(recentCount))
        }
        guard mean > 1e-6 else {
            return TempoEstimate(bpm: 0, confidence: 0, lastBeatTime: newestFrameTime, onsetLevel: 0, recentOnsetLevel: 0)
        }

        centered.removeAll(keepingCapacity: true)
        centered.append(contentsOf: smoothed)
        var negMean = -mean
        vDSP_vsadd(centered, 1, &negMean, &centered, 1, vDSP_Length(n))

        // Unbiased autocorrelation up to half the window, normalized so acf[0] == 1.
        let maxLag = n / 2
        acf.removeAll(keepingCapacity: true)
        centered.withUnsafeBufferPointer { x in
            guard let base = x.baseAddress else { return }
            for lag in 0...maxLag {
                var dot: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &dot, vDSP_Length(n - lag))
                acf.append(dot / Float(n - lag))
            }
        }
        let zeroLag = acf[0]
        guard zeroLag > 0 else { return nil }
        for i in acf.indices { acf[i] /= zeroLag }

        // Coarse search over the full range.
        var bestBPM = 0.0
        var bestScore = -Double.infinity
        var bpm = searchRange.lowerBound
        while bpm <= searchRange.upperBound {
            let score = combScore(bpm: bpm, frameRate: frameRate)
            if score > bestScore {
                bestScore = score
                bestBPM = bpm
            }
            bpm += Self.bpmStep
        }
        guard bestScore.isFinite, bestBPM > 0 else { return nil }

        // Octave guard: prefer the half/double that lands in the preferred range if it's close.
        if !preferredRange.contains(bestBPM) {
            let bestPlain = plainCombScore(period: 60.0 * frameRate / bestBPM)
            for alt in [bestBPM * 2, bestBPM / 2] where preferredRange.contains(alt) {
                if plainCombScore(period: 60.0 * frameRate / alt) >= bestPlain * 0.5 {
                    bestBPM = alt
                    break
                }
            }
        }

        let period = refinePeriod(roughPeriod: 60.0 * frameRate / bestBPM, maxLag: maxLag)
        let refinedBPM = 60.0 * frameRate / period
        let confidence = min(1.0, max(0.0, plainCombScore(period: period)))
        let beatOffset = beatOffsetFrames(period: period, frameRate: frameRate)
        let lastBeatTime = newestFrameTime - beatOffset / frameRate - onsetLatency

        return TempoEstimate(
            bpm: refinedBPM,
            confidence: confidence,
            lastBeatTime: lastBeatTime,
            onsetLevel: onsetLevel,
            recentOnsetLevel: Double(recentMean)
        )
    }

    // MARK: - Scoring

    private func acfAt(_ lag: Double) -> Double {
        guard lag >= 0, lag < Double(acf.count - 1) else { return 0 }
        let i = Int(lag)
        let frac = Float(lag - Double(i))
        return Double(acf[i] * (1 - frac) + acf[i + 1] * frac)
    }

    /// Peak of the ACF within ±1 frame of `lag` (tolerates a slightly-off candidate period).
    private func acfPeakNear(_ lag: Double) -> Double {
        max(acfAt(lag - 1), acfAt(lag), acfAt(lag + 1))
    }

    /// Mean ACF over as many beat-period multiples as fit (4 ... 8). A tempo in a 2:3 or 3:4
    /// relation to the real one (8th-note or dembow patterns) lines up with only some of them.
    private func combScore(bpm: Double, frameRate: Double) -> Double {
        let period = 60.0 * frameRate / bpm
        let multiples = min(8, max(4, Int(Double(acf.count - 2) / period)))
        var score = 0.0
        for k in 1...multiples {
            score += acfPeakNear(Double(k) * period)
        }
        return score / Double(multiples)
    }

    private func plainCombScore(period: Double) -> Double {
        var score = 0.0
        for k in 1...4 { score += acfPeakNear(Double(k) * period) }
        return score / 4.0
    }

    /// Finds the ACF peak near the furthest multiple of `roughPeriod` that fits, with parabolic
    /// interpolation, and divides back down. Error shrinks with the multiple.
    private func refinePeriod(roughPeriod: Double, maxLag: Int) -> Double {
        let multiple = max(1, Int(Double(maxLag - 2) / roughPeriod))
        let target = roughPeriod * Double(multiple)
        let radius = max(2, Int(target * 0.02))
        let lo = max(1, Int(target) - radius)
        let hi = min(acf.count - 2, Int(target) + radius)
        guard lo < hi else { return roughPeriod }

        var peak = lo
        for lag in lo...hi where acf[lag] > acf[peak] { peak = lag }
        let a = Double(acf[peak - 1]), b = Double(acf[peak]), c = Double(acf[peak + 1])
        let denom = a - 2 * b + c
        let shift = abs(denom) > 1e-12 ? 0.5 * (a - c) / denom : 0
        let refined = (Double(peak) + max(-0.5, min(0.5, shift))) / Double(multiple)
        // Reject refinements that wandered to a neighbouring peak.
        return abs(refined - roughPeriod) / roughPeriod < 0.03 ? refined : roughPeriod
    }

    // MARK: - Phase

    /// Frames back from the newest frame to the most recent beat, in `0 ..< period`.
    private func beatOffsetFrames(period: Double, frameRate: Double) -> Double {
        let n = smoothed.count
        let window = min(n, Int(phaseWindow * frameRate))
        let newest = n - 1
        let bins = max(2, Int(period.rounded(.up)))

        func sample(_ pos: Double) -> Double {
            guard pos >= 0, pos <= Double(newest) else { return 0 }
            let i = Int(pos)
            let frac = Float(pos - Double(i))
            let next = min(newest, i + 1)
            return Double(smoothed[i] * (1 - frac) + smoothed[next] * frac)
        }

        func score(_ offset: Double) -> Double {
            var total = 0.0
            var pos = Double(newest) - offset
            let oldest = Double(newest - window + 1)
            while pos >= oldest {
                total += sample(pos)
                pos -= period
            }
            return total
        }

        var bestOffset = 0
        var best = -Double.infinity
        var scores = [Double](repeating: 0, count: bins)
        for o in 0..<bins {
            scores[o] = score(Double(o))
            if scores[o] > best {
                best = scores[o]
                bestOffset = o
            }
        }
        // Parabolic refinement across neighbouring offsets (circular).
        let a = scores[(bestOffset - 1 + bins) % bins]
        let b = scores[bestOffset]
        let c = scores[(bestOffset + 1) % bins]
        let denom = a - 2 * b + c
        let shift = abs(denom) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (a - c) / denom)) : 0
        var offset = Double(bestOffset) + shift
        if offset < 0 { offset += period }
        return offset
    }
}
