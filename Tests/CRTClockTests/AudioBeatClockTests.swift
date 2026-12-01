@testable import CRTClock
import CRTCore
import Foundation
import Testing

/// Synthetic onset signal at the analyzer's frame rate (48 kHz / 256).
private let frameRate = 48_000.0 / 256.0

private struct Groove {
    var bpm: Double
    var seconds: Double
    /// Onset strength per beat-in-bar (4 entries); 0 = no hit.
    var beats: [Float] = [1, 1, 1, 1]
    /// Strength of the 8th-note offbeats.
    var offbeats: Float = 0.3
}

/// Renders grooves back to back into onset frames, spreading each hit over the two nearest
/// frames so fractional beat times survive. Returns the frames and the true beat times.
private func onsets(_ grooves: [Groove], startTime: Double = 0) -> (frames: [Float], beatTimes: [Double]) {
    let total = grooves.reduce(0) { $0 + $1.seconds }
    var frames = [Float](repeating: 0, count: Int(total * frameRate) + 2)
    var beatTimes: [Double] = []
    func hit(_ t: Double, _ strength: Float) {
        let pos = t * frameRate
        let i = Int(pos)
        guard i + 1 < frames.count, strength > 0 else { return }
        let frac = Float(pos - Double(i))
        frames[i] += strength * (1 - frac)
        frames[i + 1] += strength * frac
    }
    var t = 0.0
    var sectionStart = 0.0
    var index = 0
    for g in grooves {
        while t < sectionStart + g.seconds {
            hit(t, g.beats[index % 4])
            hit(t + 30.0 / g.bpm, g.offbeats)
            beatTimes.append(startTime + t)
            index += 1
            t += 60.0 / g.bpm
        }
        sectionStart += g.seconds
    }
    return (frames, beatTimes)
}

/// Feeds frames into an `OnsetHistory` in real-time order, calling `update` every 0.25 s.
private func drive(
    _ clock: AudioBeatClockSource,
    history: OnsetHistory,
    frames: [Float],
    startTime: Double = 1_000,
    onUpdate: (Double) -> Void = { _ in }
) {
    var nextUpdate = startTime + AudioBeatClockSource.updateInterval
    for (i, v) in frames.enumerated() {
        let t = startTime + Double(i) / frameRate
        history.push(v, frameTime: t, frameRate: frameRate)
        if t >= nextUpdate {
            clock.update(now: t)
            onUpdate(t)
            nextUpdate += AudioBeatClockSource.updateInterval
        }
    }
}

@Suite struct TempoEstimatorTests {
    private func estimate(_ groove: Groove) -> TempoEstimate? {
        var estimator = TempoEstimator()
        let (frames, _) = onsets([groove])
        return estimator.estimate(onsets: frames, frameRate: frameRate, newestFrameTime: Double(frames.count - 1) / frameRate)
    }

    @Test(arguments: [96.0, 123.0, 128.0, 150.0, 159.0])
    func findsFourOnTheFloorTempo(bpm: Double) throws {
        let est = try #require(estimate(Groove(bpm: bpm, seconds: 8)))
        #expect(abs(est.bpm - bpm) < 0.1)
        #expect(est.confidence > 0.5)
    }

    @Test func eighthNoteRiffDoesNotPullTowardTwoThirds() throws {
        // Strong 8ths (synth riff) at 123: the 2:3 relative 82 must not win.
        let est = try #require(estimate(Groove(bpm: 123, seconds: 8, offbeats: 0.8)))
        #expect(abs(est.bpm - 123) < 0.2)
    }

    @Test func hipHopStaysAtItsOwnTempo() throws {
        // 85 BPM: kick 1+3, snare 2+4, 8th hats. Double (170) must fold back into 80–160.
        let est = try #require(estimate(Groove(bpm: 85, seconds: 8, beats: [1, 0.7, 1, 0.7], offbeats: 0.5)))
        #expect(abs(est.bpm - 85) < 0.2)
    }

    @Test func fastTrackFoldsIntoPreferredOctave() throws {
        let est = try #require(estimate(Groove(bpm: 172, seconds: 8)))
        #expect(abs(est.bpm - 86) < 0.2)
    }

    @Test func findsBeatPhase() throws {
        var estimator = TempoEstimator()
        let (frames, beats) = onsets([Groove(bpm: 128, seconds: 8)])
        let newest = Double(frames.count - 1) / frameRate
        let result = estimator.estimate(onsets: frames, frameRate: frameRate, newestFrameTime: newest)
        let est = try #require(result)
        let nearest = beats.min { abs($0 - est.lastBeatTime) < abs($1 - est.lastBeatTime) }!
        #expect(abs(est.lastBeatTime - nearest) < 0.005)
    }

    @Test func silenceGivesNoTempo() {
        var estimator = TempoEstimator()
        let est = estimator.estimate(onsets: [Float](repeating: 0, count: 1500), frameRate: frameRate, newestFrameTime: 8)
        #expect((est?.bpm ?? 0) == 0)
    }

    @Test func tooLittleAudioGivesNothing() {
        var estimator = TempoEstimator()
        let (frames, _) = onsets([Groove(bpm: 128, seconds: 2)])
        let est = estimator.estimate(onsets: frames, frameRate: frameRate, newestFrameTime: 2)
        #expect(est == nil)
    }
}

@Suite struct AudioBeatClockSourceTests {
    @Test func locksToTempoAndBeat() {
        let history = OnsetHistory()
        let clock = AudioBeatClockSource(history: history, estimator: TempoEstimator())
        let start = 1_000.0
        let (frames, beats) = onsets([Groove(bpm: 150, seconds: 12)], startTime: start)
        var lockedAt: Double?
        drive(clock, history: history, frames: frames, startTime: start) { t in
            if lockedAt == nil, clock.snapshot(at: t).syncState == .locked { lockedAt = t - start }
        }
        let end = start + 12
        let snap = clock.snapshot(at: end)
        #expect(snap.syncState == .locked)
        #expect(abs(snap.bpm - 150) < 0.1)
        #expect((lockedAt ?? .infinity) < 6)
        // The last true beat lands on a whole beat of the clock.
        let pos = clock.snapshot(at: beats.last!).beatPosition
        #expect(abs(pos - pos.rounded()) < 0.02)
    }

    @Test func followsCutToNewTempoWithinSixSeconds() {
        let history = OnsetHistory()
        let clock = AudioBeatClockSource(history: history, estimator: TempoEstimator())
        let start = 1_000.0
        let (frames, _) = onsets([Groove(bpm: 128, seconds: 12), Groove(bpm: 85, seconds: 12)], startTime: start)
        var switchedAfterCut: Double?
        drive(clock, history: history, frames: frames, startTime: start) { t in
            if switchedAfterCut == nil, t > start + 12, abs(clock.snapshot(at: t).bpm - 85) < 0.5 {
                switchedAfterCut = t - (start + 12)
            }
        }
        // Short window needs a few seconds of the new tempo, then it must stay stable for 2 s.
        #expect((switchedAfterCut ?? .infinity) < 6)
        #expect(abs(clock.snapshot(at: start + 24).bpm - 85) < 0.1)
    }

    @Test func holdsTempoThroughBreakdown() {
        let history = OnsetHistory()
        let clock = AudioBeatClockSource(history: history, estimator: TempoEstimator())
        let start = 1_000.0
        let (frames, _) = onsets([
            Groove(bpm: 126, seconds: 12),
            Groove(bpm: 126, seconds: 8, beats: [0, 0, 0, 0], offbeats: 0),
            Groove(bpm: 126, seconds: 10),
        ], startTime: start)
        var sawHold = false
        var worstDuringBreakdown = 0.0
        drive(clock, history: history, frames: frames, startTime: start) { t in
            let snap = clock.snapshot(at: t)
            if snap.syncState == .holding { sawHold = true }
            if t > start + 12, t < start + 20 { worstDuringBreakdown = max(worstDuringBreakdown, abs(snap.bpm - 126)) }
        }
        #expect(sawHold)
        #expect(worstDuringBreakdown < 0.2)
        #expect(clock.snapshot(at: start + 30).syncState == .locked)
    }

    @Test func doublingSticksWhileTheGrooveMatches() {
        let history = OnsetHistory()
        let clock = AudioBeatClockSource(history: history, estimator: TempoEstimator())
        let start = 1_000.0
        // 86 BPM (e.g. drum & bass read at half time); the DJ wants 172.
        let (first, _) = onsets([Groove(bpm: 86, seconds: 10)], startTime: start)
        drive(clock, history: history, frames: first, startTime: start)
        #expect(abs(clock.snapshot(at: start + 10).bpm - 86) < 0.2)

        clock.scaleTempo(by: 2)
        let (second, _) = onsets([Groove(bpm: 86, seconds: 6)], startTime: start + 10)
        drive(clock, history: history, frames: second, startTime: start + 10)
        let snap = clock.snapshot(at: start + 16)
        #expect(abs(snap.bpm - 172) < 0.5)
        #expect(snap.syncState == .locked)
    }

    @Test func noAudioMeansNoLock() {
        let clock = AudioBeatClockSource(history: OnsetHistory(), estimator: TempoEstimator())
        clock.update(now: ProcessInfo.processInfo.systemUptime)
        let snap = clock.snapshot(at: ProcessInfo.processInfo.systemUptime)
        #expect(snap.syncState == .locking)
        #expect(snap.bpm == 128)
        #expect(snap.source == .audioTap)
    }
}
