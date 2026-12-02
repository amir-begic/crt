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
    private func run(
        _ g: FeatureGroove, nudgeAt: Double? = nil, clickBeat: Int? = nil,
        probe: (AudioBeatClockSource, Double) -> Void = { _, _ in }
    ) -> (clock: AudioBeatClockSource, beatInBarAtOne: [Int]) {
        let start = 1_000.0
        let history = OnsetHistory()
        let features = BeatFeatureHistory()
        let clock = AudioBeatClockSource(history: history, features: features, estimator: TempoEstimator())
        let f = g.render(startTime: start)
        var nextUpdate = start + AudioBeatClockSource.updateInterval
        var nudged = false
        var clicked = false
        for i in 0..<f.kick.count {
            let t = start + Double(i) / frameRate
            history.push(f.kick[i] + 0.5 * f.snare[i], frameTime: t, frameRate: frameRate)
            features.push(kick: f.kick[i], snare: f.snare[i], bass: f.bass[i], frameTime: t, frameRate: frameRate)
            if let at = nudgeAt, !nudged, t >= start + at {
                clock.nudgePhase(beats: 1, at: t)
                nudged = true
            }
            if let beat = clickBeat, !clicked, t >= f.beats[beat] {
                // The user clicks the beat display right on that beat.
                clock.setDownbeat(at: f.beats[beat])
                clicked = true
            }
            if t >= nextUpdate {
                clock.update(now: t)
                probe(clock, t)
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

    @Test func manualBarMoveIsKeptForAWhile() {
        // The user moves the bar by a whole beat at 20 s; detection leaves it for 8 s.
        let result = run(FeatureGroove(seconds: 26, downbeatAt: 1), nudgeAt: 20)
        #expect(result.beatInBarAtOne.allSatisfy { $0 == 1 }, "kept the manual bar: \(result.beatInBarAtOne)")
    }

    /// Clicking the beat display makes that beat beat 1 at once; detection carries on after
    /// the hold, and moves it back when the music clearly says otherwise.
    @Test func clickSetsBeatOneAndDetectionCarriesOn() {
        let g = FeatureGroove(bpm: 128, seconds: 44, downbeatAt: 0)
        // Beat 42 ≈ 19.7 s is beat 3 of the music (42 % 4 == 2).
        let clickBeat = 42
        let clickTime = 1_000 + Double(clickBeat) * 60 / 128
        var rightAfterClick: [Int] = []
        let result = run(g, clickBeat: clickBeat) { clock, t in
            if t > clickTime, t < clickTime + 6 {
                rightAfterClick.append(clock.snapshot(at: clickTime + 0.02).beatInBar)
            }
        }
        #expect(!rightAfterClick.isEmpty && rightAfterClick.allSatisfy { $0 == 0 }, "the clicked beat is beat 1: \(rightAfterClick)")
        #expect(result.beatInBarAtOne.allSatisfy { $0 == 0 }, "detection moved it back: \(result.beatInBarAtOne)")
    }

    @Test func clickWorksOnTheOtherClocks() {
        let clock = TapAudioClockSource(initialBPM: 120)
        let t = ProcessInfo.processInfo.systemUptime + 0.3
        clock.setDownbeat(at: t)
        // The beat nearest to the click (which may still be just ahead) is beat 1 of a bar.
        let nearest = Int(clock.snapshot(at: t).beatPosition.rounded())
        #expect(((nearest % 4) + 4) % 4 == 0)
    }
}
