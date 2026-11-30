import CRTAudio
import CRTCore
import Foundation
import XCTest

final class CRTAudioTests: XCTestCase {
    private func sineWave(frequency: Float, sampleRate: Double = 48_000, frames: Int, amplitude: Float = 0.8) -> [Float] {
        var out = Array(repeating: Float(0), count: frames)
        let twoPiF = Float(2.0 * Double.pi) * frequency / Float(sampleRate)
        for i in 0..<frames {
            out[i] = sinf(twoPiF * Float(i)) * amplitude
        }
        return out
    }

    func testAnalyzerIsolatesSubBassVsHighFrequencies() {
        let dsp = AudioAnalyzerDSP()
        // Feed 90 Hz kick sine wave
        let kickSignal = sineWave(frequency: 90.0, frames: 8192)
        XCTAssertTrue(dsp.process(samples: kickSignal))
        let kickSnap = dsp.latestSnapshot
        XCTAssertFalse(kickSnap.isSilent)
        XCTAssertGreaterThan(kickSnap.kick, kickSnap.high)

        // Feed 6 kHz hi-hat sine wave on a fresh analyzer
        let hatDSP = AudioAnalyzerDSP()
        let hatSignal = sineWave(frequency: 6000.0, frames: 8192)
        XCTAssertTrue(hatDSP.process(samples: hatSignal))
        let hatSnap = hatDSP.latestSnapshot
        XCTAssertGreaterThan(hatSnap.high, hatSnap.kick)
    }

    func testAnalyzerDetectsSilenceForPermissionHealthWarning() {
        let dsp = AudioAnalyzerDSP()
        let silence = Array(repeating: Float(0), count: 32_768)
        XCTAssertTrue(dsp.process(samples: silence))
        XCTAssertTrue(dsp.latestSnapshot.isSilent)
        XCTAssertEqual(dsp.latestSnapshot.section, .breakdown)
    }

    func testDropDetectorFiresOnSuddenBassSurgeAfterBreakdown() {
        let dsp = AudioAnalyzerDSP()
        // 1. Quiet breakdown (~0.6 seconds)
        let quiet = sineWave(frequency: 1200.0, frames: 30_000, amplitude: 0.005)
        dsp.process(samples: quiet)
        XCTAssertEqual(dsp.latestSnapshot.section, .breakdown)

        // 2. Sudden heavy 80 Hz kick/bass drop
        let drop = sineWave(frequency: 80.0, frames: 12_288, amplitude: 0.95)
        dsp.process(samples: drop)

        XCTAssertGreaterThan(dsp.latestSnapshot.dropImpulse, 0.1)
        XCTAssertGreaterThan(dsp.latestSnapshot.kick, 0.5)
    }
}
