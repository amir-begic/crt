import CRTCore
import Foundation
import XCTest

final class CRTCoreTests: XCTestCase {
    func testTripleBufferPublishesLatestSnapshotWithoutLoss() {
        let buffer = TripleBuffer<Int>(initialValue: 0)
        XCTAssertEqual(buffer.read(), 0)

        buffer.publish(42)
        buffer.publish(99)
        XCTAssertEqual(buffer.read(), 99)
        // Reading again without new publish returns the latest front value
        XCTAssertEqual(buffer.read(), 99)
    }

    func testEventRingBufferDropsOldestWhenFull() {
        let ring = EventRingBuffer<Int>(capacity: 8)
        for i in 1...12 {
            ring.push(i)
        }
        var drained: [Int] = []
        ring.drain(into: &drained)
        XCTAssertEqual(drained, [5, 6, 7, 8, 9, 10, 11, 12])
    }

    func testBeatMathPlaybackRateAndQuantization() {
        // 140 BPM live track with 128 BPM video clip
        let rate = BeatMath.playbackRate(liveBPM: 140.0, clipNativeBPM: 128.0)
        XCTAssertEqual(rate, 140.0 / 128.0, accuracy: 0.0001)

        // Clamped within 0.25x ... 4.0x
        XCTAssertEqual(BeatMath.playbackRate(liveBPM: 180.0, clipNativeBPM: 20.0), 4.0)
        XCTAssertEqual(BeatMath.playbackRate(liveBPM: 30.0, clipNativeBPM: 200.0), 0.25)

        // Quantization to next 1-bar (4 beats) boundary
        XCTAssertEqual(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .oneBar), 8.0, accuracy: 0.0001)
        XCTAssertEqual(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .oneBeat), 6.0, accuracy: 0.0001)
        XCTAssertEqual(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .off), 5.2, accuracy: 0.0001)
    }

    func testShaderEvaluationAppliesModulationAndPunchInBlackout() {
        var base = MasterShaderParams()
        base.crtIntensity = 0.2
        base.masterDimmer = 1.0

        var audio = AudioAnalysisSnapshot.zero
        audio.kickOnset = 1.0
        audio.dropImpulse = 1.0
        audio.section = .drop

        let routes = [
            ModulationRoute(source: .kickOnset, target: .crtIntensity, amount: 0.5)
        ]

        let boosted = base.evaluated(audio: audio, beat: .initial, routes: routes, activePunchIns: [.kaleidoscope: 0.8])
        XCTAssertEqual(boosted.crtIntensity, 0.7, accuracy: 0.001)
        XCTAssertEqual(boosted.kaleidoscopeSlices, 8.0, accuracy: 0.001)

        // Blackout punch-in forces master dimmer to 0 regardless of modulation
        let blackout = base.evaluated(audio: audio, beat: .initial, routes: routes, activePunchIns: [.blackout: 1.0])
        XCTAssertEqual(blackout.masterDimmer, 0.0, accuracy: 0.0001)
    }

    func testShowPresetJSONRoundTrip() throws {
        var preset = ShowPreset(name: "Warehouse Peak Set")
        preset.clipSlots = [
            MediaSlot(padIndex: 0, displayName: "Tunnel Loop", sourcePath: "/tmp/tunnel.mov", nativeBPM: 132.0)
        ]

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_set.\(ShowPreset.fileExtension)")
        try preset.save(to: tmpURL)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let loaded = try ShowPreset.load(from: tmpURL)
        XCTAssertEqual(loaded.name, preset.name)
        XCTAssertEqual(loaded.clipSlots.count, 1)
        XCTAssertEqual(loaded.clipSlots.first?.displayName, "Tunnel Loop")
        XCTAssertFalse(loaded.midiMappings.isEmpty)
    }
}
