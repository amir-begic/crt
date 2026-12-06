import CRTCore
import Testing

@Suite struct BeatContinuityTests {
    private func snap(_ position: Double) -> BeatSnapshot {
        var s = BeatSnapshot.initial
        s.beatPosition = position
        return s
    }

    @Test func aSteadyClockPassesThrough() {
        var continuity = BeatContinuity()
        for position in stride(from: 0.0, through: 40.0, by: 0.25) {
            #expect(continuity.continuing(snap(position)).beatPosition == position)
        }
    }

    /// Switching to a clock that counts from somewhere else (or a Link peer leaving) must not
    /// take the counter back: everything waiting for a beat would wait for minutes.
    @Test func aJumpBackKeepsCountingForwardOnTheSameBarPhase() {
        var continuity = BeatContinuity()
        _ = continuity.continuing(snap(5000.0))
        let before = continuity.continuing(snap(5001.5)).beatPosition
        let after = continuity.continuing(snap(12.25)).beatPosition
        #expect(after >= before)
        #expect(after - before < BeatContinuity.beatsPerBar)
        // Whole bars were added: beat-in-bar and phase are the new clock's own.
        #expect((after - 12.25).truncatingRemainder(dividingBy: 4) == 0)
        // And it keeps counting with the new clock.
        #expect(continuity.continuing(snap(13.25)).beatPosition == after + 1)
    }

    @Test func aJumpForwardIsFollowed() {
        var continuity = BeatContinuity()
        _ = continuity.continuing(snap(10))
        #expect(continuity.continuing(snap(900)).beatPosition == 900)
    }

    @Test func aPhaseNudgeBackIsNotATimelineChange() {
        var continuity = BeatContinuity()
        _ = continuity.continuing(snap(20))
        #expect(continuity.continuing(snap(19.96)).beatPosition == 19.96)
    }
}
