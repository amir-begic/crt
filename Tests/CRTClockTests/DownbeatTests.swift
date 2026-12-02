@testable import CRTClock
import CRTCore
import Foundation
import Testing

private let frameRate = 48_000.0 / 256.0

/// A 4/4 groove as per-frame kick / snare / bass levels. `downbeatAt` is the beat index
/// (counting from the first frame) that is beat 1 of the music.
private struct FeatureGroove {
    var bpm = 128.0
    var seconds = 20.0
    var downbeatAt = 0
    var kickOnOne: Float = 1.0
    var kick: Float = 0.8
    var backbeat: Float = 0.9      // snare/clap on 2 and 4
    var bassOnOne: Float = 1.0     // bass level for the beat after 1 (others lower)
    var bass: Float = 0.6

    func render(startTime: Double) -> (kick: [Float], snare: [Float], bass: [Float], beats: [Double]) {
        let n = Int(seconds * frameRate)
        var k = [Float](repeating: 0, count: n), s = k, b = k
        var beats: [Double] = []
        let beatFrames = 60.0 / bpm * frameRate
        var beat = 0
        while Double(beat) * beatFrames < Double(n) {
            let i = Int((Double(beat) * beatFrames).rounded())
            let inBar = ((beat - downbeatAt) % 4 + 4) % 4
            if i < n {
                k[i] = inBar == 0 ? kickOnOne : kick
                if inBar == 1 || inBar == 3 { s[i] = backbeat }
                let level = inBar == 0 ? bassOnOne : bass
                for j in i..<min(n, i + Int(beatFrames)) { b[j] = level }
            }
            beats.append(startTime + Double(beat) * 60.0 / bpm)
            beat += 1
        }
        return (k, s, b, beats)
    }
}

@Suite struct DownbeatDetectorTests {
    /// The clock's grid: beat 0 at `start`, at `bpm`.
    private func estimate(_ g: FeatureGroove, clockBeatOffset: Double = 0) -> DownbeatEstimate? {
        let start = 100.0
        let f = g.render(startTime: start)
        let newest = start + Double(f.kick.count - 1) / frameRate
        return DownbeatDetector.estimate(
            kick: f.kick, snare: f.snare, bass: f.bass,
            frameRate: frameRate, newestFrameTime: newest,
            beatAt: { ($0 - start) * g.bpm / 60.0 + clockBeatOffset }
        )
    }

    @Test(arguments: [0, 1, 2, 3])
    func findsBeatOne(downbeat: Int) throws {
        let est = try #require(estimate(FeatureGroove(downbeatAt: downbeat)))
        // The clock calls beat `downbeat` "beat 0 + downbeat"; it must move forward by 4 - downbeat.
        #expect(est.shift == (4 - downbeat) % 4)
        #expect(est.confidence > 0.3)
        #expect(est.bars >= 8)
    }

    @Test func backbeatAloneLeavesOneOrThree() throws {
        // Equal kicks and bass: only the snare on 2 and 4 is there, so 1 and 3 tie.
        let flat = FeatureGroove(downbeatAt: 1, kickOnOne: 0.8, bassOnOne: 0.6)
        let est = try #require(estimate(flat))
        #expect([3, 1].contains(est.shift), "beat 1 or 3, got shift \(est.shift)")
        #expect(est.confidence < 0.05)
    }

    @Test func accentAloneFindsBeatOne() throws {
        // No snare at all (e.g. minimal techno), only the accent on 1.
        let est = try #require(estimate(FeatureGroove(downbeatAt: 2, backbeat: 0)))
        #expect(est.shift == 2)
    }

    @Test func tooShortGivesNothing() {
        #expect(estimate(FeatureGroove(seconds: 5)) == nil)
    }
}

@Suite struct AudioBeatClockDownbeatTests {
    /// Drives a clock with onsets and features; returns the clock's beat-in-bar at the true
    /// beat-1 times in the last 4 seconds.
    private func run(_ g: FeatureGroove, nudgeAt: Double? = nil) -> (clock: AudioBeatClockSource, beatInBarAtOne: [Int]) {
        let start = 1_000.0
        let history = OnsetHistory()
        let features = BeatFeatureHistory()
        let clock = AudioBeatClockSource(history: history, features: features, estimator: TempoEstimator())
        let f = g.render(startTime: start)
        var nextUpdate = start + AudioBeatClockSource.updateInterval
        var nudged = false
        for i in 0..<f.kick.count {
            let t = start + Double(i) / frameRate
            history.push(f.kick[i] + 0.5 * f.snare[i], frameTime: t, frameRate: frameRate)
            features.push(kick: f.kick[i], snare: f.snare[i], bass: f.bass[i], frameTime: t, frameRate: frameRate)
            if let at = nudgeAt, !nudged, t >= start + at {
                clock.nudgePhase(beats: 1, at: t)
                nudged = true
            }
            if t >= nextUpdate {
                clock.update(now: t)
                nextUpdate += AudioBeatClockSource.updateInterval
            }
        }
        let end = start + g.seconds
        let ones = f.beats.enumerated()
            .filter { ($0.offset - g.downbeatAt) % 4 == 0 && $0.offset >= g.downbeatAt && $0.element > end - 4 && $0.element < end - 0.1 }
            .map { clock.snapshot(at: $0.element + 0.02).beatInBar }
        return (clock, ones)
    }

    @Test(arguments: [0, 1, 2, 3])
    func barLinesUpWithBeatOne(downbeat: Int) {
        let result = run(FeatureGroove(seconds: 24, downbeatAt: downbeat))
        #expect(!result.beatInBarAtOne.isEmpty)
        #expect(result.beatInBarAtOne.allSatisfy { $0 == 0 }, "beat 1 shows as \(result.beatInBarAtOne)")
    }

    @Test func manualBarMoveIsRespected() {
        // The user moves the bar by a whole beat at 20 s; detection must leave it for 30 s.
        let result = run(FeatureGroove(seconds: 28, downbeatAt: 1), nudgeAt: 20)
        #expect(result.beatInBarAtOne.allSatisfy { $0 == 1 }, "kept the manual bar: \(result.beatInBarAtOne)")
    }
}
