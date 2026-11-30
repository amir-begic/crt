import Foundation

/// High-level musical energy state inferred by the real-time audio DSP engine.
public enum MusicalSection: Int32, Codable, CaseIterable, Sendable {
    case breakdown = 0
    case buildup = 1
    case drop = 2
    case groove = 3

    public var displayName: String {
        switch self {
        case .breakdown: return "BREAKDOWN"
        case .buildup:   return "BUILDUP"
        case .drop:      return "DROP"
        case .groove:    return "GROOVE"
        }
    }
}

/// Real-time audio analysis metrics published ~187 times/sec (256-sample hop @ 48 kHz)
/// into the lock-free triple buffer and consumed by Metal shaders & the modulation matrix.
public struct AudioAnalysisSnapshot: Sendable, Equatable {
    // 6 perceptually tuned DJ frequency bands (0.0 ... 1.0, AGC-normalized)
    public var subBass: Float       // 20 - 60 Hz
    public var kick: Float          // 60 - 180 Hz
    public var lowMid: Float        // 180 - 500 Hz
    public var mid: Float           // 500 - 2500 Hz
    public var high: Float          // 2500 - 10000 Hz
    public var air: Float           // 10000 - 18000 Hz

    // Broadband levels
    public var rms: Float
    public var peak: Float

    // Fast-attack transient impulses (0.0 ... 1.0)
    public var kickOnset: Float
    public var snareOnset: Float
    public var hiHatOnset: Float

    // Musical macro-dynamics
    public var energy: Float           // Smoothed overall energy (0.0 ... 1.0)
    public var buildupTension: Float   // Rising tension during breakdowns/snare rolls (0.0 ... 1.0)
    public var dropImpulse: Float      // Decaying impulse fired on sudden bass+RMS drop (0.0 ... 1.0)
    public var section: MusicalSection

    // Diagnostic health (detects CoreAudio Process Tap silent permission state)
    public var isSilent: Bool
    public var sampleRate: Double
    public var timestamp: Double

    public static let zero = AudioAnalysisSnapshot(
        subBass: 0, kick: 0, lowMid: 0, mid: 0, high: 0, air: 0,
        rms: 0, peak: 0,
        kickOnset: 0, snareOnset: 0, hiHatOnset: 0,
        energy: 0, buildupTension: 0, dropImpulse: 0,
        section: .breakdown,
        isSilent: true,
        sampleRate: 48_000,
        timestamp: 0
    )

    public init(
        subBass: Float,
        kick: Float,
        lowMid: Float,
        mid: Float,
        high: Float,
        air: Float,
        rms: Float,
        peak: Float,
        kickOnset: Float,
        snareOnset: Float,
        hiHatOnset: Float,
        energy: Float,
        buildupTension: Float,
        dropImpulse: Float,
        section: MusicalSection,
        isSilent: Bool,
        sampleRate: Double,
        timestamp: Double
    ) {
        self.subBass = subBass
        self.kick = kick
        self.lowMid = lowMid
        self.mid = mid
        self.high = high
        self.air = air
        self.rms = rms
        self.peak = peak
        self.kickOnset = kickOnset
        self.snareOnset = snareOnset
        self.hiHatOnset = hiHatOnset
        self.energy = energy
        self.buildupTension = buildupTension
        self.dropImpulse = dropImpulse
        self.section = section
        self.isSilent = isSilent
        self.sampleRate = sampleRate
        self.timestamp = timestamp
    }
}

/// Raw waveform & spectrum payload uploaded directly into a 1D Metal texture
/// for procedural oscilloscope, radial spectrum, and displacement shaders.
public struct AudioTexturePayload: Sendable {
    public static let waveformCount = 512
    public static let spectrumCount = 256

    public var waveform: [Float]   // Normalized -1.0 ... 1.0
    public var spectrum: [Float]   // Log-spaced FFT magnitudes 0.0 ... 1.0

    public static let empty = AudioTexturePayload(
        waveform: Array(repeating: 0, count: waveformCount),
        spectrum: Array(repeating: 0, count: spectrumCount)
    )

    public init(waveform: [Float], spectrum: [Float]) {
        self.waveform = waveform
        self.spectrum = spectrum
    }
}
