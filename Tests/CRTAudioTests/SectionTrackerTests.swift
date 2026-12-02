import CRTAudio
import CRTCore
import Testing

@Suite struct SectionTrackerTests {
    /// One analyzer hop at 48 kHz.
    let hop = 256.0 / 48_000

    /// Feeds `seconds` of hops, taking the guess for each hop from `guess(t)`.
    private func run(_ tracker: inout SectionTracker, seconds: Double, from start: Double = 0,
                     guess: (Double) -> MusicalSection) -> [MusicalSection] {
        var shown: [MusicalSection] = []
        var t = start
        while t < start + seconds {
            shown.append(tracker.update(guess: guess(t), dropHit: false, dt: hop))
            t += hop
        }
        return shown
    }

    @Test func grooveWithShortDipsStaysGroove() {
        var tracker = SectionTracker(initial: .groove)
        // Half a second of "breakdown" or "buildup" every two seconds: gaps between kicks,
        // a quiet bar, a snare fill.
        let shown = run(&tracker, seconds: 30) { t in
            let phase = t.truncatingRemainder(dividingBy: 2)
            if phase < 0.5 { return Int(t / 2) % 2 == 0 ? .breakdown : .buildup }
            return .groove
        }
        #expect(shown.allSatisfy { $0 == .groove })
    }

    @Test func evenFlickerNeverSwitches() {
        var tracker = SectionTracker(initial: .groove)
        // Alternating every hop: neither side can build up a lead.
        var i = 0
        let shown = run(&tracker, seconds: 20) { _ in
            i += 1
            return i % 2 == 0 ? .groove : .buildup
        }
        #expect(shown.allSatisfy { $0 == .groove })
    }

    @Test func realBreakdownSwitchesWithinTwoSeconds() {
        var tracker = SectionTracker(initial: .groove)
        _ = run(&tracker, seconds: 10) { _ in .groove }
        let shown = run(&tracker, seconds: 2) { _ in .breakdown }
        #expect(shown.last == .breakdown)
        // ... but not straight away.
        #expect(shown.first == .groove)
    }

    @Test func dropShowsAtOnceAndHoldsThroughTheDrop() {
        var tracker = SectionTracker(initial: .buildup)
        #expect(tracker.update(guess: .groove, dropHit: true, dt: hop) == .drop)
        // A pumping drop: the guess wavers between groove and short "breakdowns".
        let shown = run(&tracker, seconds: SectionTracker.dropHoldSeconds - 0.5) { t in
            t.truncatingRemainder(dividingBy: 1.9) < 0.4 ? .breakdown : .groove
        }
        #expect(shown.allSatisfy { $0 == .drop })
        // After the hold it falls back to what the music is doing.
        let after = run(&tracker, seconds: 3) { _ in .groove }
        #expect(after.last == .groove)
    }

    @Test func aRealBreakdownEndsTheDropEarly() {
        var tracker = SectionTracker(initial: .groove)
        tracker.update(guess: .groove, dropHit: true, dt: hop)
        _ = run(&tracker, seconds: SectionTracker.dropMinSeconds) { _ in .groove }
        let shown = run(&tracker, seconds: 2) { _ in .breakdown }
        #expect(shown.last == .breakdown)
    }

    @Test func breakdownRightAfterTheHitDoesNotCutTheDropShort() {
        var tracker = SectionTracker(initial: .groove)
        tracker.update(guess: .groove, dropHit: true, dt: hop)
        let shown = run(&tracker, seconds: SectionTracker.dropMinSeconds - 0.5) { _ in .breakdown }
        #expect(shown.allSatisfy { $0 == .drop })
    }
}
