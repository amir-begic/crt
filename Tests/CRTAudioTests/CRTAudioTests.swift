import CRTAudio
import CRTCore
import Foundation
import Testing

@Suite struct CRTAudioTests {
    private func sineWave(frequency: Float, sampleRate: Double = 48_000, frames: Int, amplitude: Float = 0.8) -> [Float] {
        var out = Array(repeating: Float(0), count: frames)
        let twoPiF = Float(2.0 * Double.pi) * frequency / Float(sampleRate)
        for i in 0..<frames {
            out[i] = sinf(twoPiF * Float(i)) * amplitude
        }
        return out
    }

    @Test func analyzerIsolatesSubBassVsHighFrequencies() {
        let dsp = AudioAnalyzerDSP()
        // Feed 90 Hz kick sine wave
        let kickSignal = sineWave(frequency: 90.0, frames: 8192)
        #expect(dsp.process(samples: kickSignal))
        let kickSnap = dsp.latestSnapshot
        #expect(!kickSnap.isSilent)
        #expect(kickSnap.kick > kickSnap.high)

        // Feed 6 kHz hi-hat sine wave on a fresh analyzer
        let hatDSP = AudioAnalyzerDSP()
        let hatSignal = sineWave(frequency: 6000.0, frames: 8192)
        #expect(hatDSP.process(samples: hatSignal))
        let hatSnap = hatDSP.latestSnapshot
        #expect(hatSnap.high > hatSnap.kick)
    }

    /// Line-in delivers about 100 ms per block and one snapshot is published per block. A kick
    /// early in the block must still be in that snapshot, though its envelope has decayed by
    /// the block's last hop.
    @Test func aKickEarlyInALargeBlockIsStillInItsSnapshot() {
        let quiet = Array(repeating: Float(0.0005), count: 48_000)
        var block = sineWave(frequency: 70.0, frames: 768, amplitude: 0.9)
        block += Array(repeating: Float(0.0005), count: 4_800 - block.count)

        // Hop by hop: what the envelope peaks at, and what's left of it at the end.
        let fine = AudioAnalyzerDSP()
        fine.process(samples: quiet)
        var peak: Float = 0
        for start in stride(from: 0, to: block.count, by: 256) {
            fine.process(samples: Array(block[start..<min(start + 256, block.count)]))
            peak = max(peak, fine.latestSnapshot.kickOnset)
        }
        let atEnd = fine.latestSnapshot.kickOnset
        #expect(peak > 0.1, "the test signal is a kick")
        #expect(atEnd < peak * 0.8, "and its envelope has decayed by the end of the block")

        // The same audio as one block, as line-in delivers it.
        let coarse = AudioAnalyzerDSP()
        coarse.process(samples: quiet)
        coarse.process(samples: block)
        #expect(abs(coarse.latestSnapshot.kickOnset - peak) < 1e-4)
    }

    @Test func analyzerDetectsSilenceForPermissionHealthWarning() {
        let dsp = AudioAnalyzerDSP()
        let silence = Array(repeating: Float(0), count: 32_768)
        #expect(dsp.process(samples: silence))
        #expect(dsp.latestSnapshot.isSilent)
        #expect(dsp.latestSnapshot.section == .breakdown)
    }

    @Test func dropDetectorFiresOnSuddenBassSurgeAfterBreakdown() {
        let dsp = AudioAnalyzerDSP()
        // 1. Quiet breakdown (2 s; a drop needs at least 1 s of breakdown before it)
        let quiet = sineWave(frequency: 1200.0, frames: 96_000, amplitude: 0.005)
        dsp.process(samples: quiet)
        #expect(dsp.latestSnapshot.section == .breakdown)

        // 2. Sudden heavy 80 Hz kick/bass drop: fires right as the bass lands
        let drop = sineWave(frequency: 80.0, frames: 12_288, amplitude: 0.95)
        let drops = countDrops(dsp, drop)

        #expect(drops.count == 1)
        #expect((drops.first ?? 1) < 0.05)
        #expect(dsp.latestSnapshot.kick > 0.5)
    }

    /// Counts drops (rising edges of `dropImpulse`), feeding one hop at a time.
    private func countDrops(_ dsp: AudioAnalyzerDSP, _ samples: [Float]) -> [Double] {
        var times: [Double] = []
        var last: Float = 0
        let hop = AudioAnalyzerDSP.hopSize
        for start in stride(from: 0, to: samples.count, by: hop) {
            dsp.process(samples: Array(samples[start..<min(start + hop, samples.count)]))
            let impulse = dsp.latestSnapshot.dropImpulse
            if impulse > 0.8, impulse > last + 0.2 { times.append(Double(start) / 48_000) }
            last = impulse
        }
        return times
    }

    /// Bass that pumps on and off every beat (`on` seconds of each `period`), for `seconds`.
    private func pumpingBass(seconds: Double, period: Double = 0.47, on: Double = 0.25) -> [Float] {
        let n = Int(seconds * 48_000)
        return (0..<n).map { i in
            let t = Double(i) / 48_000
            let gate: Float = t.truncatingRemainder(dividingBy: period) < on ? 0.95 : 0.02
            return sinf(2 * .pi * 60 * Float(t)) * gate
        }
    }

    @Test func pumpingBassAfterADropDoesNotRetriggerEveryBar() {
        let dsp = AudioAnalyzerDSP()
        let quiet = sineWave(frequency: 1200, frames: 96_000, amplitude: 0.005)
        let drops = countDrops(dsp, quiet + pumpingBass(seconds: 30))
        // One drop when the bass comes in, not one per bar of side-chained bass.
        #expect(drops.count == 1)
        #expect(abs((drops.first ?? 0) - 2.0) < 0.3)
    }

    @Test func bassHitInBreakdownDoesNotBlockTheRealDrop() {
        let dsp = AudioAnalyzerDSP()
        // A groove first, so the long-term bass level reflects the track.
        _ = countDrops(dsp, pumpingBass(seconds: 20))
        let quiet = sineWave(frequency: 1200, frames: 96_000, amplitude: 0.005)
        let hit = sineWave(frequency: 60, frames: 19_200, amplitude: 0.95) // 0.4 s bass note
        let longQuiet = sineWave(frequency: 1200, frames: 192_000, amplitude: 0.005) // 4 s
        let drops = countDrops(dsp, quiet + hit + longQuiet + pumpingBass(seconds: 6))
        // The real drop at 6.4 s must fire on time, whether or not the hit at 2 s flashed.
        #expect(drops.contains { abs($0 - 6.4) < 0.3 })
    }

    @Test func analyzerPushesOneOnsetFramePerHop() {
        let dsp = AudioAnalyzerDSP()
        let history = OnsetHistory()
        dsp.onsetHistory = history
        let frames = AudioAnalyzerDSP.hopSize * 10
        dsp.process(samples: sineWave(frequency: 90, frames: frames), blockEndUptime: 100.0)

        var out: [Float] = []
        let info = history.copyNewest(maxFrames: 100, into: &out)
        #expect(info.count == 10)
        #expect(abs(info.frameRate - 48_000.0 / Double(AudioAnalyzerDSP.hopSize)) < 1e-9)
        // The last hop completes on the block's last sample.
        #expect(abs(info.newestFrameTime - 100.0) < 1e-9)
    }
}
