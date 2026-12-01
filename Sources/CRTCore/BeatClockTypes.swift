import Foundation

/// Active timing authority feeding BPM & beat-grid phase to the visual engine.
public enum ClockSourceKind: String, Codable, CaseIterable, Sendable {
    case abletonLink = "Ableton Link"
    /// Tempo detected from the music, with tap tempo as an override. Not persisted, so the
    /// display name can change freely.
    case audioTap    = "Audio"
    case proDJLink   = "Pro DJ Link"
}

/// How the audio-detected clock is currently tracking the music (shown under the beat LEDs).
public enum ClockSyncState: String, Sendable, Equatable {
    /// No confident tempo yet; running on the last known tempo.
    case locking
    /// Tempo and beat phase are following the detected beat.
    case locked
    /// Breakdown or silence: keeping the last tempo and phase.
    case holding
    /// Tap tempo or manual BPM is in charge until detection confidently disagrees.
    case manual
}

/// Beat-quantization grid for clip triggers and transitions.
public enum QuantizeGrid: String, Codable, CaseIterable, Sendable {
    case off         = "Off"
    case quarterBeat = "1/4"
    case halfBeat    = "1/2"
    case oneBeat     = "1 Beat"
    case oneBar      = "1 Bar"

    public var beats: Double {
        switch self {
        case .off:         return 0.0
        case .quarterBeat: return 0.25
        case .halfBeat:    return 0.5
        case .oneBeat:     return 1.0
        case .oneBar:      return 4.0
        }
    }
}

/// Immutable beat/tempo snapshot queried on every Metal frame.
public struct BeatSnapshot: Sendable, Equatable {
    public var bpm: Double
    public var beatPosition: Double     // Monotonically increasing continuous beat counter
    public var beatPhase: Double        // 0.0 ..< 1.0 within current beat
    public var barPhase: Double         // 0.0 ..< 1.0 within current 4-beat bar
    public var beatInBar: Int           // 0, 1, 2, 3
    public var isPlaying: Bool
    public var peersConnected: Int
    public var source: ClockSourceKind
    public var timestamp: Double
    /// Tracking state of the audio-detected clock; `.manual` for clocks without detection.
    public var syncState: ClockSyncState

    public static let initial = BeatSnapshot(
        bpm: 128.0,
        beatPosition: 0.0,
        beatPhase: 0.0,
        barPhase: 0.0,
        beatInBar: 0,
        isPlaying: true,
        peersConnected: 0,
        source: .audioTap,
        timestamp: 0
    )

    public init(
        bpm: Double,
        beatPosition: Double,
        beatPhase: Double,
        barPhase: Double,
        beatInBar: Int,
        isPlaying: Bool,
        peersConnected: Int,
        source: ClockSourceKind,
        timestamp: Double,
        syncState: ClockSyncState = .manual
    ) {
        self.bpm = bpm
        self.beatPosition = beatPosition
        self.beatPhase = beatPhase
        self.barPhase = barPhase
        self.beatInBar = beatInBar
        self.isPlaying = isPlaying
        self.peersConnected = peersConnected
        self.source = source
        self.timestamp = timestamp
        self.syncState = syncState
    }
}

/// Pure beat-math utilities for BPM-locked clip playback rates and quantized clip switching.
public enum BeatMath {
    /// Computes the video playback speed multiplier so a clip with `clipNativeBPM`
    /// locks cleanly to `liveBPM`, clamped to safe live-VJ bounds (`0.25x ... 4.0x`).
    public static func playbackRate(
        liveBPM: Double,
        clipNativeBPM: Double?,
        userSpeedMultiplier: Double = 1.0
    ) -> Double {
        guard let base = clipNativeBPM, base > 1.0, liveBPM > 1.0 else {
            return min(max(userSpeedMultiplier, 0.25), 4.0)
        }
        let ratio = (liveBPM / base) * userSpeedMultiplier
        return min(max(ratio, 0.25), 4.0)
    }

    /// Computes the next quantized beat target for an action requested at `currentBeat`.
    public static func nextQuantizedBeat(currentBeat: Double, grid: QuantizeGrid) -> Double {
        let step = grid.beats
        guard step > 0 else { return currentBeat }
        let nextIndex = floor(currentBeat / step) + 1.0
        return nextIndex * step
    }

    /// Returns a crisp 1.0 → 0.0 decaying pulse synchronized to every beat division (e.g. `1.0` = quarter note).
    public static func beatPulse(beatPosition: Double, division: Double = 1.0, sharpness: Double = 4.0) -> Float {
        guard division > 0 else { return 0 }
        let phase = (beatPosition / division).truncatingRemainder(dividingBy: 1.0)
        let normalized = phase < 0 ? phase + 1.0 : phase
        return Float(exp(-normalized * sharpness))
    }
}
