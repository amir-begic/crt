import Foundation

/// Keeps the master beat counter from running backwards.
///
/// Every clock source counts beats on its own timeline: the audio clock from when it locked,
/// Ableton Link from the session's start, and Link's stand-in clock from when CRT started.
/// Switching source, or a Link peer joining or leaving, therefore moves `beatPosition` by an
/// arbitrary amount. Everything that waits for a beat (a queued clip, an armed set, a scene
/// glide, autopilot's pauses and hit lengths) compares against that counter, so a jump back
/// by thousands of beats would leave it waiting for minutes.
///
/// When the counter steps back by more than half a beat, the offset grows by whole bars until
/// it's at or past where it was. Whole bars keep the beat and bar phase, and beat 1 of the
/// bar, exactly as the source reports them, so only the count changes. Small steps back (a
/// phase nudge) pass through untouched.
public struct BeatContinuity: Sendable {
    public static let beatsPerBar = 4.0
    /// A step back smaller than this is a nudge or jitter, not a new timeline.
    public static let tolerance = 0.5

    private var offset = 0.0
    private var last: Double?

    public init() {}

    public mutating func continuing(_ snapshot: BeatSnapshot) -> BeatSnapshot {
        var position = snapshot.beatPosition + offset
        if let last, position < last - Self.tolerance {
            let bars = ((last - position) / Self.beatsPerBar).rounded(.up)
            offset += bars * Self.beatsPerBar
            position = snapshot.beatPosition + offset
        }
        last = position
        var out = snapshot
        out.beatPosition = position
        return out
    }
}
