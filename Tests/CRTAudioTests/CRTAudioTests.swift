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

    @Test func analyzerDetectsSilenceForPermissionHealthWarning() {
        let dsp = AudioAnalyzerDSP()
        let silence = Array(repeating: Float(0), count: 32_768)
        #expect(dsp.process(samples: silence))
        #expect(dsp.latestSnapshot.isSilent)
        #expect(dsp.latestSnapshot.section == .breakdown)
    }

    @Test func dropDetectorFiresOnSuddenBassSurgeAfterBreakdown() {
        let dsp = AudioAnalyzerDSP()
        // 1. Quiet breakdown (~0.6 seconds)
        let quiet = sineWave(frequency: 1200.0, frames: 30_000, amplitude: 0.005)
        dsp.process(samples: quiet)
        #expect(dsp.latestSnapshot.section == .breakdown)

        // 2. Sudden heavy 80 Hz kick/bass drop
        let drop = sineWave(frequency: 80.0, frames: 12_288, amplitude: 0.95)
        dsp.process(samples: drop)

        #expect(dsp.latestSnapshot.dropImpulse > 0.1)
        #expect(dsp.latestSnapshot.kick > 0.5)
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
