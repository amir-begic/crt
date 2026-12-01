import AppKit
import CRTCore
import CRTMIDI
import CRTRender
import SwiftUI

/// High-frequency readouts (BPM, beat LEDs, audio meters, GPU telemetry, MIDI monitor) kept
/// separate from `PerformanceEngineController` so 30 Hz polling only re-evaluates the small
/// leaf views that display them, not the whole Control Deck.
///
/// Values are stored at display precision and only assigned when they change, so a silent
/// input or steady tempo produces no SwiftUI invalidations at all.
@MainActor
public final class LiveMonitorModel: ObservableObject {
    @Published public private(set) var bpm: Double = BeatSnapshot.initial.bpm
    @Published public private(set) var beatInBar: Int = BeatSnapshot.initial.beatInBar
    @Published public private(set) var clockSource: ClockSourceKind = BeatSnapshot.initial.source
    @Published public private(set) var clockPeers: Int = 0
    @Published public private(set) var clockSyncState: ClockSyncState = BeatSnapshot.initial.syncState

    /// Six band levels quantized to the meter's pixel resolution.
    @Published public private(set) var bands: [Float] = Array(repeating: 0, count: 6)
    @Published public private(set) var section: MusicalSection = AudioAnalysisSnapshot.zero.section
    @Published public private(set) var isSilent: Bool = AudioAnalysisSnapshot.zero.isSilent

    @Published public private(set) var fps: Int = 60
    @Published public private(set) var gpuFrameTimeMs: Double = 0

    @Published public private(set) var connectedMIDIDevices: [String] = []
    @Published public private(set) var recentMIDILog: [RawMIDIEvent] = []

    public init() {}

    func update(audio: AudioAnalysisSnapshot, beat: BeatSnapshot, telemetry: RenderTelemetry) {
        assign(\.bpm, (beat.bpm * 10).rounded() / 10)
        assign(\.beatInBar, beat.beatInBar)
        assign(\.clockSource, beat.source)
        assign(\.clockPeers, beat.peersConnected)
        assign(\.clockSyncState, beat.syncState)

        let levels = [audio.subBass, audio.kick, audio.lowMid, audio.mid, audio.high, audio.air]
        assign(\.bands, levels.map { ($0 * Self.meterSteps).rounded() / Self.meterSteps })
        assign(\.section, audio.section)
        assign(\.isSilent, audio.isSilent)

        // Smoothed FPS jitters by ±1 nearly every frame; refreshing it at 30 Hz would force a
        // window-wide SwiftUI layout pass each tick for a number nobody can read that fast.
        telemetryTick += 1
        if telemetryTick >= Self.telemetryInterval {
            telemetryTick = 0
            assign(\.fps, Int(telemetry.fps.rounded()))
            assign(\.gpuFrameTimeMs, (telemetry.gpuFrameTimeMs * 10).rounded() / 10)
        }
    }

    /// Telemetry refresh divider relative to the 30 Hz UI poll (→ 2 Hz).
    private static let telemetryInterval = 15
    private var telemetryTick = 0

    func update(connectedMIDIDevices devices: [String], recentMIDILog log: [RawMIDIEvent]) {
        assign(\.connectedMIDIDevices, devices)
        if log.map(\.id) != recentMIDILog.map(\.id) {
            recentMIDILog = log
        }
    }

    /// Meter bars are 26 pt tall; quantizing to 1/32 keeps them visually identical.
    private static let meterSteps: Float = 32

    private func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<LiveMonitorModel, T>, _ value: T) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}

/// Decodes pad thumbnails once instead of hitting disk on every SwiftUI body evaluation.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    func image(atPath path: String) -> NSImage? {
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
