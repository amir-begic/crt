import Foundation

/// Per-frame kick, snare and bass levels from the audio analyzer, for finding beat 1 of the bar
/// (`DownbeatDetector`). Written on the audio thread next to `OnsetHistory`, read by the clock.
///
/// Holds ~16 s at 48 kHz with a 256-sample hop: about 8 bars at 128 BPM.
public final class BeatFeatureHistory: @unchecked Sendable {
    public let kick: OnsetHistory
    public let snare: OnsetHistory
    public let bass: OnsetHistory

    public init(capacity: Int = 3072) {
        kick = OnsetHistory(capacity: capacity)
        snare = OnsetHistory(capacity: capacity)
        bass = OnsetHistory(capacity: capacity)
    }

    public var capacity: Int { kick.capacity }

    /// Appends one frame. Called from the audio thread.
    public func push(kick k: Float, snare s: Float, bass b: Float, frameTime: Double, frameRate: Double) {
        kick.push(k, frameTime: frameTime, frameRate: frameRate)
        snare.push(s, frameTime: frameTime, frameRate: frameRate)
        bass.push(b, frameTime: frameTime, frameRate: frameRate)
    }

    public func reset() {
        kick.reset()
        snare.reset()
        bass.reset()
    }
}
