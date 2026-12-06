import Accelerate
import CRTCore
import Foundation

/// Zero-allocation, real-time audio analyzer powered by Apple Accelerate (`vDSP`).
///
/// Designed to run directly inside a CoreAudio IOProc callback at 48 kHz / 128-sample buffers:
/// - Sliding 2048-point Hann-windowed FFT with 256-sample hop (~5.33 ms update rate)
/// - 6 perceptually tuned DJ bands with adaptive AGC
/// - Spectral flux transient detectors (Kick / Snare / Hi-Hat)
/// - Breakdown → Buildup → Drop musical energy state machine
public final class AudioAnalyzerDSP: @unchecked Sendable {
    public static let fftSize: Int = 2048
    public static let hopSize: Int = 256
    private static let halfFFT: Int = fftSize / 2
    private static let log2N: vDSP_Length = 11 // 2^11 = 2048

    private let fftSetup: FFTSetup
    private var ringBuffer: [Float]
    private var ringWriteIndex: Int = 0
    private var samplesSinceLastHop: Int = 0

    // Pre-allocated scratch buffers (zero heap allocation during live audio)
    private var hannWindow: [Float]
    private var windowedFrame: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magnitudes: [Float]
    private var prevMagnitudes: [Float]
    private var waveformOut: [Float]
    private var spectrumOut: [Float]

    // Per-band AGC & envelope followers
    private var bandPeaks: [Float] = Array(repeating: 0.05, count: 6)
    private var bandSmoothed: [Float] = Array(repeating: 0.0, count: 6)
    private var kickFluxEnv: Float = 0
    private var snareFluxEnv: Float = 0
    private var hatFluxEnv: Float = 0

    // Musical section / drop state machine
    private var shortRMS: Float = 0
    private var longRMS: Float = 0.02
    private var shortBass: Float = 0
    private var longBass: Float = 0.02
    private var tension: Float = 0
    private var dropImpulse: Float = 0
    private var dropCooldownFrames: Int = 0
    /// Drop arming, so a drop fires once per breakdown/buildup instead of on every bass return:
    /// seconds with the bass away (see `bass1s`) accumulate and leak away slowly otherwise, so
    /// short interruptions still add up; a drop needs `dropArmSeconds` of it and at least
    /// `dropRefractorySeconds` since the previous drop. Firing empties the account.
    private var quietSeconds: Double = 0
    /// Bass averaged over ~1 s and ~30 s. Quiet time only counts while the 1 s average is well
    /// below the 30 s one: a real breakdown takes the bass away for seconds (sparse stabs still
    /// leave it at ~40–50%), while a pumping or wobbling bassline averages out near 100%.
    private var bass1s: Float = 0
    private var bass30s: Float = 0.05
    private static let breakdownBassRatio: Float = 0.6
    private var secondsSinceQuiet: Double = .infinity
    private var secondsSinceDrop: Double = .infinity
    private static let dropArmSeconds: Double = 1.0
    /// 4 s of groove erase 1 s of accumulated quiet.
    private static let quietLeakRate: Double = 0.25
    /// Minimum gap after a real drop (a breakdown plus drop takes ≥ 4 bars ≈ 7.5 s at 128 BPM).
    private static let dropRefractorySeconds: Double = 8.0
    /// Minimum gap after a drop that turned out to be only a big hit (see `lastDropWasHit`).
    private static let hitRefractorySeconds: Double = 3.5
    /// Whether the last drop was real is decided `dropJudgeWindow` after it: if the 1 s bass
    /// average is still up (not "away"), it was a drop and the refractory applies. If the bass
    /// has gone again, it was only a big hit (a bass stab in a breakdown) and doesn't block the
    /// next drop. The 1 s average rides over side-chain pumping in a real drop.
    private static let dropJudgeWindow: Double = 1.5
    private var lastDropWasHit = false
    /// A drop may fire this long after the section has already left breakdown/buildup: the first
    /// loud hops flip the section before the smoothed bass registers the surge (~20 ms later).
    private static let dropGraceSeconds: Double = 0.4
    private var silentFrameCount: Int = 0
    private var currentSection: MusicalSection = .breakdown

    /// Receives one onset-strength value per hop for tempo detection, if set.
    public var onsetHistory: OnsetHistory?
    /// Kick, snare and bass per frame, for finding beat 1 of the bar.
    public var beatFeatures: BeatFeatureHistory?
    private var lastKickTrigger: Float = 0
    private var lastSnareTrigger: Float = 0
    private var lastBassLevel: Float = 0
    private var lastOnsetStrength: Float = 0

    /// Drop-detector internals for offline tuning (`CRTTempoBench --trace`).
    public struct DropDebug: Sendable {
        public var quietSeconds: Double
        public var bass1s: Float
        public var bass30s: Float
        public var armed: Bool
        public var bassEnergy: Float
        public var shortBass: Float
        public var longBass: Float
        public var kickEnv: Float
    }
    public private(set) var dropDebug = DropDebug(quietSeconds: 0, bass1s: 0, bass30s: 0, armed: false, bassEnergy: 0, shortBass: 0, longBass: 0, kickEnv: 0)

    public private(set) var latestSnapshot: AudioAnalysisSnapshot = .zero
    public private(set) var latestTexturePayload: AudioTexturePayload = .empty

    public init() {
        guard let setup = vDSP_create_fftsetup(Self.log2N, FFTRadix(kFFTRadix2)) else {
            fatalError("Failed to create vDSP FFT setup")
        }
        self.fftSetup = setup
        self.ringBuffer = Array(repeating: 0, count: Self.fftSize)
        self.hannWindow = Array(repeating: 0, count: Self.fftSize)
        self.windowedFrame = Array(repeating: 0, count: Self.fftSize)
        self.realPart = Array(repeating: 0, count: Self.halfFFT)
        self.imagPart = Array(repeating: 0, count: Self.halfFFT)
        self.magnitudes = Array(repeating: 0, count: Self.halfFFT)
        self.prevMagnitudes = Array(repeating: 0, count: Self.halfFFT)
        self.waveformOut = Array(repeating: 0, count: AudioTexturePayload.waveformCount)
        self.spectrumOut = Array(repeating: 0, count: AudioTexturePayload.spectrumCount)

        vDSP_hann_window(&hannWindow, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    /// Processes a block of mono (or mixed-down stereo) float samples.
    /// Returns `true` whenever a new FFT hop completed and updated `latestSnapshot`.
    @discardableResult
    ///
    /// `blockEndUptime` is the `systemUptime` at which the last sample of this block was captured;
    /// it timestamps onset frames for tempo detection. It defaults to "now", which is right for
    /// live capture; offline analysis passes its own stream time.
    public func process(
        samples: UnsafePointer<Float>,
        count: Int,
        sampleRate: Double,
        timestamp: Double,
        blockEndUptime: Double? = nil
    ) -> Bool {
        var didUpdate = false
        let n = Self.fftSize
        let blockEnd = blockEndUptime ?? ProcessInfo.processInfo.systemUptime
        // The strongest transient of each kind over the hops in this block (see below).
        var hops = 0
        var kickPeak: Float = 0, snarePeak: Float = 0, hatPeak: Float = 0, dropPeak: Float = 0, levelPeak: Float = 0

        for i in 0..<count {
            ringBuffer[ringWriteIndex] = samples[i]
            ringWriteIndex += 1
            if ringWriteIndex >= n { ringWriteIndex = 0 }

            samplesSinceLastHop += 1
            if samplesSinceLastHop >= Self.hopSize {
                samplesSinceLastHop = 0
                analyzeCurrentWindow(sampleRate: sampleRate, timestamp: timestamp)
                didUpdate = true
                hops += 1
                kickPeak = max(kickPeak, latestSnapshot.kickOnset)
                snarePeak = max(snarePeak, latestSnapshot.snareOnset)
                hatPeak = max(hatPeak, latestSnapshot.hiHatOnset)
                dropPeak = max(dropPeak, latestSnapshot.dropImpulse)
                levelPeak = max(levelPeak, latestSnapshot.peak)
                let frameTime = blockEnd - Double(count - 1 - i) / sampleRate
                let frameRate = sampleRate / Double(Self.hopSize)
                onsetHistory?.push(lastOnsetStrength, frameTime: frameTime, frameRate: frameRate)
                beatFeatures?.push(kick: lastKickTrigger, snare: lastSnareTrigger, bass: lastBassLevel,
                                   frameTime: frameTime, frameRate: frameRate)
            }
        }
        // The caller publishes one snapshot per block. Line-in delivers blocks of many hops
        // (AVAudioEngine hands a tap about 100 ms whatever size is asked for), and the onset
        // envelopes decay within a few hops, so the last hop alone would miss a kick from
        // earlier in the block. Hold each transient at its strongest value in the block.
        if hops > 1 {
            latestSnapshot.kickOnset = kickPeak
            latestSnapshot.snareOnset = snarePeak
            latestSnapshot.hiHatOnset = hatPeak
            latestSnapshot.dropImpulse = dropPeak
            latestSnapshot.peak = levelPeak
        }
        return didUpdate
    }

    /// Convenience overload for Swift arrays (ideal for unit tests & synthetic signals).
    @discardableResult
    public func process(
        samples: [Float],
        sampleRate: Double = 48_000,
        timestamp: Double = 0,
        blockEndUptime: Double? = nil
    ) -> Bool {
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return false }
            return process(
                samples: base,
                count: ptr.count,
                sampleRate: sampleRate,
                timestamp: timestamp,
                blockEndUptime: blockEndUptime
            )
        }
    }

    private func analyzeCurrentWindow(sampleRate: Double, timestamp: Double) {
        let n = Self.fftSize
        let half = Self.halfFFT

        // 1. Unwrap circular buffer into chronological order
        let tailCount = n - ringWriteIndex
        for i in 0..<tailCount {
            windowedFrame[i] = ringBuffer[ringWriteIndex + i]
        }
        for i in 0..<ringWriteIndex {
            windowedFrame[tailCount + i] = ringBuffer[i]
        }

        // Copy latest 512 raw samples for oscilloscope Metal texture
        let wfCount = AudioTexturePayload.waveformCount
        let wfStart = n - wfCount
        for i in 0..<wfCount {
            waveformOut[i] = windowedFrame[wfStart + i]
        }

        // 2. Measure broadband RMS & peak
        var rms: Float = 0
        var peak: Float = 0
        vDSP_rmsqv(windowedFrame, 1, &rms, vDSP_Length(n))
        vDSP_maxmgv(windowedFrame, 1, &peak, vDSP_Length(n))

        if rms < 0.0002 {
            silentFrameCount = min(silentFrameCount + 1, 1000)
        } else {
            silentFrameCount = 0
        }
        let isSilent = silentFrameCount > 90 // ~0.5 sec of continuous digital silence

        // 3. Apply Hann window & run real-to-complex FFT
        vDSP_vmul(windowedFrame, 1, hannWindow, 1, &windowedFrame, 1, vDSP_Length(n))

        realPart.withUnsafeMutableBufferPointer { realBuf in
            imagPart.withUnsafeMutableBufferPointer { imagBuf in
                var splitComplex = DSPSplitComplex(
                    realp: realBuf.baseAddress!,
                    imagp: imagBuf.baseAddress!
                )
                windowedFrame.withUnsafeBufferPointer { frameBuf in
                    frameBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &splitComplex, 1, Self.log2N, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }

        // Scale power -> amplitude magnitude
        let normScale: Float = 1.0 / Float(n)
        for i in 0..<half {
            magnitudes[i] = sqrtf(max(0, magnitudes[i])) * normScale
        }

        // 4. Extract 6 perceptually tuned DJ bands + positive spectral flux
        let binHz = Float(sampleRate) / Float(n)
        let bandRanges: [(Float, Float)] = [
            (20, 60),        // 0: Sub-Bass
            (60, 180),       // 1: Kick / Bass
            (180, 500),      // 2: Low-Mid
            (500, 2_500),    // 3: Mid / Vocals
            (2_500, 10_000), // 4: High / Hi-Hat
            (10_000, 18_000) // 5: Air
        ]

        var rawBands: [Float] = Array(repeating: 0, count: 6)
        var kickFlux: Float = 0
        var snareFlux: Float = 0
        var hatFlux: Float = 0

        for (bIndex, (loHz, hiHz)) in bandRanges.enumerated() {
            let startBin = max(1, Int(floor(loHz / binHz)))
            let endBin = min(half - 1, max(startBin, Int(ceil(hiHz / binHz))))
            var sum: Float = 0
            var flux: Float = 0
            for bin in startBin...endBin {
                let m = magnitudes[bin]
                sum += m
                let diff = m - prevMagnitudes[bin]
                if diff > 0 { flux += diff }
            }
            let avg = sum / Float(endBin - startBin + 1)
            rawBands[bIndex] = avg

            if bIndex == 0 || bIndex == 1 { kickFlux += flux }
            if bIndex == 3 { snareFlux += flux }
            if bIndex == 4 || bIndex == 5 { hatFlux += flux }
        }

        // Adaptive AGC normalization per band (fast attack, slow decay)
        for i in 0..<6 {
            let v = rawBands[i]
            if v > bandPeaks[i] {
                bandPeaks[i] = bandPeaks[i] * 0.65 + v * 0.35
            } else {
                bandPeaks[i] = max(0.015, bandPeaks[i] * 0.996)
            }
            let normalized = min(1.0, v / max(bandPeaks[i], 0.001))
            let attack: Float = normalized > bandSmoothed[i] ? 0.55 : 0.18
            bandSmoothed[i] = bandSmoothed[i] + (normalized - bandSmoothed[i]) * attack
        }

        // Transient onset envelopes (crisp punch on hits, clean release)
        let kickTrigger = min(1.0, kickFlux / max(bandPeaks[1] * 3.0, 0.02))
        let snareTrigger = min(1.0, snareFlux / max(bandPeaks[3] * 8.0, 0.02))
        let hatTrigger = min(1.0, hatFlux / max(bandPeaks[4] * 10.0, 0.02))

        // Onset strength for tempo detection: the raw (un-smoothed) per-hop triggers, weighted
        // towards the kick since four-on-the-floor kicks carry the clearest beat.
        lastOnsetStrength = isSilent ? 0 : kickTrigger + 0.5 * snareTrigger + 0.25 * hatTrigger
        // Raw (not AGC-normalized) levels for the downbeat detector, which compares the four
        // beats of the bar against each other.
        lastKickTrigger = isSilent ? 0 : kickTrigger
        lastSnareTrigger = isSilent ? 0 : snareTrigger
        lastBassLevel = isSilent ? 0 : rawBands[0] + rawBands[1]

        kickFluxEnv = max(kickTrigger, kickFluxEnv * 0.80)
        snareFluxEnv = max(snareTrigger, snareFluxEnv * 0.78)
        hatFluxEnv = max(hatTrigger, hatFluxEnv * 0.72)

        // 5. Build 256-bin log-spaced spectrum for Metal 1D texture
        let specCount = AudioTexturePayload.spectrumCount
        let minFreq: Float = 25.0
        let maxFreq: Float = min(Float(sampleRate * 0.45), 18_000.0)
        let logRatio = logf(maxFreq / minFreq)
        for i in 0..<specCount {
            let t = Float(i) / Float(specCount - 1)
            let freq = minFreq * expf(t * logRatio)
            let bin = min(half - 1, max(1, Int(freq / binHz)))
            let dbNorm = min(1.0, log1pf(magnitudes[bin] * 18.0) / 3.0)
            spectrumOut[i] = spectrumOut[i] * 0.5 + dbNorm * 0.5
        }

        // Save magnitudes for next hop's spectral flux
        for i in 0..<half {
            prevMagnitudes[i] = magnitudes[i]
        }

        // 6. Musical Energy & Breakdown -> Buildup -> Drop State Machine
        let bassEnergy = (bandSmoothed[0] + bandSmoothed[1]) * 0.5
        shortRMS = shortRMS * 0.92 + rms * 0.08
        longRMS = max(0.005, longRMS * 0.997 + rms * 0.003)
        shortBass = shortBass * 0.90 + bassEnergy * 0.10
        longBass = max(0.02, longBass * 0.996 + bassEnergy * 0.004)

        let energyRatio = min(1.0, shortRMS / max(longRMS * 1.4, 0.01))
        let highActivity = (snareFluxEnv + hatFluxEnv) * 0.5

        if dropCooldownFrames > 0 { dropCooldownFrames -= 1 }
        dropImpulse *= 0.94

        // Detect rising buildup tension (high/mid active while sub-bass is pulled back)
        let isBassPulledBack = shortBass < (longBass * 0.72)
        if isBassPulledBack && highActivity > 0.25 && !isSilent {
            tension = min(1.0, tension + 0.018)
        } else {
            tension = max(0.0, tension - 0.012)
        }

        // Detect sudden DROP (strong bass + RMS surge after low-bass breakdown/buildup).
        // Only once per armed breakdown/buildup, and still allowed shortly after the section left it.
        let hopSeconds = Double(Self.hopSize) / sampleRate
        let bassSurge = (bassEnergy > 0.62) && (shortBass > longBass * 1.18) && (kickFluxEnv > 0.45)
        let nearQuiet = currentSection == .breakdown || currentSection == .buildup
            || secondsSinceQuiet <= Self.dropGraceSeconds
            || tension > 0.25
        if secondsSinceDrop < Self.dropJudgeWindow, secondsSinceDrop + hopSeconds >= Self.dropJudgeWindow {
            lastDropWasHit = bass1s < bass30s * Self.breakdownBassRatio
        }
        let armed = quietSeconds >= Self.dropArmSeconds
            && (secondsSinceDrop >= Self.dropRefractorySeconds
                || (lastDropWasHit && secondsSinceDrop >= Self.hitRefractorySeconds))
        secondsSinceDrop += hopSeconds
        if bassSurge && dropCooldownFrames == 0 && armed && nearQuiet {
            dropImpulse = 1.0
            dropCooldownFrames = 320 // ~1.7s refractory guard
            quietSeconds = 0
            secondsSinceDrop = 0
            lastDropWasHit = false
            currentSection = .drop
            tension = 0.0
        } else if isSilent || (shortRMS < longRMS * 0.55 && shortBass < 0.25) {
            currentSection = .breakdown
        } else if tension > 0.30 {
            currentSection = .buildup
        } else if dropImpulse > 0.20 {
            currentSection = .drop
        } else {
            currentSection = .groove
        }

        dropDebug = DropDebug(quietSeconds: quietSeconds, bass1s: bass1s, bass30s: bass30s, armed: armed,
                              bassEnergy: bassEnergy, shortBass: shortBass, longBass: longBass, kickEnv: kickFluxEnv)
        bass1s += (bassEnergy - bass1s) * Float(hopSeconds / 1.0)
        bass30s = max(0.05, bass30s + (bassEnergy - bass30s) * Float(hopSeconds / 30.0))
        let bassAway = bass1s < bass30s * Self.breakdownBassRatio

        if bassAway {
            quietSeconds += hopSeconds
            secondsSinceQuiet = 0
        } else {
            quietSeconds = max(0, quietSeconds - hopSeconds * Self.quietLeakRate)
            secondsSinceQuiet += hopSeconds
        }

        latestSnapshot = AudioAnalysisSnapshot(
            subBass: bandSmoothed[0],
            kick: bandSmoothed[1],
            lowMid: bandSmoothed[2],
            mid: bandSmoothed[3],
            high: bandSmoothed[4],
            air: bandSmoothed[5],
            rms: min(1.0, rms * 2.5),
            peak: min(1.0, peak),
            kickOnset: kickFluxEnv,
            snareOnset: snareFluxEnv,
            hiHatOnset: hatFluxEnv,
            energy: energyRatio,
            buildupTension: tension,
            dropImpulse: dropImpulse,
            section: currentSection,
            isSilent: isSilent,
            sampleRate: sampleRate,
            timestamp: timestamp
        )
        latestTexturePayload = AudioTexturePayload(
            waveform: waveformOut,
            spectrum: spectrumOut
        )
    }
}
