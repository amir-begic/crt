import Foundation

/// How often autopilot fires.
public enum AutopilotAmount: String, Codable, CaseIterable, Sendable {
    case low, mid, high

    /// Bars between hits in a groove (halved in a drop).
    var grooveEveryBars: Int {
        switch self {
        case .low: return 8
        case .mid: return 4
        case .high: return 2
        }
    }
}

/// Autopilot settings, saved with the show preset.
public struct AutopilotSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var amount: AutopilotAmount = .mid
    /// Effects autopilot never fires. Strobe (photosensitivity) and Blackout (looks like a
    /// failure when not chosen on purpose) are left out by default.
    public var excluded: Set<PunchInFXKind> = AutopilotSettings.defaultExcluded

    public static let defaultExcluded: Set<PunchInFXKind> = [.beatStrobe, .blackout]

    public init(enabled: Bool = false, amount: AutopilotAmount = .mid,
                excluded: Set<PunchInFXKind> = AutopilotSettings.defaultExcluded) {
        self.enabled = enabled
        self.amount = amount
        self.excluded = excluded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        amount = (try? c.decodeIfPresent(AutopilotAmount.self, forKey: .amount)) ?? .mid
        excluded = (try? c.decodeIfPresent(Set<PunchInFXKind>.self, forKey: .excluded)) ?? Self.defaultExcluded
    }
}

/// Plays punch-in effects by itself, in time with the music.
///
/// Stepped once per rendered frame with the beat clock and the audio analysis. Decisions are
/// only made when a new beat starts, so every hit begins on the beat grid and lasts a whole
/// number of beats. What fires depends on the song section:
/// - **drop:** a big hit for a bar as the drop lands, then hits twice as often as in a groove
/// - **buildup:** the last bar of each 4-bar phrase stutters (1/8, then 1/16 for the last two beats)
/// - **groove:** one hit on the bar line every 2 / 4 / 8 bars (amount high / mid / low)
/// - **breakdown:** a soft, calm effect every 8 bars, or nothing on low
///
/// A manual punch-in pauses it for four bars, so it never fights the player.
/// Deterministic for a given seed (tests).
public struct Autopilot: Sendable {
    /// The punch-in autopilot is holding right now, if any.
    public private(set) var active: (fx: PunchInFXKind, strength: Float)?

    private var hitEndsAtBeat: Double = 0
    private var lastBeatIndex: Int = .min
    private var lastSection: MusicalSection = .groove
    private var dropPending = false
    private var pausedUntilBeat: Double = -.infinity
    private var manualHitPending = false
    private var lastFired: PunchInFXKind?
    private var rng: SplitMix64

    /// How long a manual punch-in pauses autopilot.
    public static let manualPauseBeats: Double = 16

    /// Effects that suit a drop landing.
    static let bigHits: [PunchInFXKind] = [.crtOverdrive, .chromaticSplit, .zoomPunch, .feedbackTunnel, .vhsGlitch, .glyph]
    /// Effects that suit a breakdown.
    static let calmHits: [PunchInFXKind] = [.hueFlip, .slitScan, .liquidMelt, .tile]

    public init(seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) {
        rng = SplitMix64(seed: seed)
    }

    /// Tell autopilot the player hit a punch-in by hand.
    public mutating func noteManualHit() {
        manualHitPending = true
    }

    /// Paused after a manual punch-in (as of the last `step`).
    public var isPaused: Bool { pausedBeatsRemaining > 0 }
    private var pausedBeatsRemaining: Double = 0

    /// Advances one frame. `pool` is the set of effects on the Group C pads.
    public mutating func step(
        beat: BeatSnapshot,
        audio: AudioAnalysisSnapshot,
        settings: AutopilotSettings,
        pool: [PunchInFXKind]
    ) {
        let position = beat.beatPosition
        guard settings.enabled, !audio.isSilent, beat.isPlaying else {
            active = nil
            lastBeatIndex = .min
            return
        }

        if manualHitPending {
            manualHitPending = false
            pausedUntilBeat = position + Self.manualPauseBeats
            active = nil
        }
        pausedBeatsRemaining = max(0, pausedUntilBeat - position)

        // A drop arriving (section switch or the drop detector) fires on the next beat.
        if audio.section == .drop && lastSection != .drop { dropPending = true }
        if audio.dropImpulse > 0.6 && lastSection != .drop { dropPending = true }
        lastSection = audio.section

        if active != nil, position >= hitEndsAtBeat { active = nil }

        let beatIndex = Int(floor(position))
        guard beatIndex != lastBeatIndex else { return }
        lastBeatIndex = beatIndex
        guard pausedBeatsRemaining <= 0 else { return }

        let candidates = Array(Set(pool)).filter { !settings.excluded.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        guard !candidates.isEmpty else { return }

        let beatInBar = ((beatIndex % 4) + 4) % 4
        let bar = Int(floor(Double(beatIndex) / 4))
        let strength = min(1, max(0.3, 0.35 + 0.65 * audio.energy))

        if dropPending {
            dropPending = false
            fire(pick(from: candidates, preferring: Self.bigHits), beats: 4, strength: max(strength, 0.85), at: beatIndex)
            return
        }
        guard active == nil else { return }

        switch audio.section {
        case .buildup:
            // Last bar of each 4-bar phrase: stutter, tighter on the last two beats.
            guard bar % 4 == 3 else { return }
            let stutter: PunchInFXKind = beatInBar < 2 ? .beatStutterEighth : .beatStutterSixteenth
            if candidates.contains(stutter) {
                fire(stutter, beats: 1, strength: strength, at: beatIndex)
            } else if beatInBar == 0 {
                fire(pick(from: candidates, preferring: [.zoomPunch, .feedbackTunnel]), beats: 4, strength: strength, at: beatIndex)
            }
        case .groove, .drop:
            let every = max(1, settings.amount.grooveEveryBars / (audio.section == .drop ? 2 : 1))
            guard beatInBar == 0, bar % every == 0 else { return }
            let length = [1.0, 2.0, 4.0][Int(rng.next() % 3)]
            fire(pick(from: candidates, preferring: []), beats: length, strength: strength, at: beatIndex)
        case .breakdown:
            guard settings.amount != .low, beatInBar == 0, bar % 8 == 0 else { return }
            let calm = candidates.filter { Self.calmHits.contains($0) }
            guard !calm.isEmpty else { return }
            fire(pick(from: calm, preferring: []), beats: 4, strength: min(strength, 0.55), at: beatIndex)
        }
    }

    private mutating func fire(_ fx: PunchInFXKind, beats: Double, strength: Float, at beatIndex: Int) {
        active = (fx, strength)
        hitEndsAtBeat = Double(beatIndex) + beats
        lastFired = fx
    }

    /// A random effect, from `preferring` when any of those are available, avoiding a repeat.
    private mutating func pick(from candidates: [PunchInFXKind], preferring: [PunchInFXKind]) -> PunchInFXKind {
        let preferred = candidates.filter { preferring.contains($0) }
        var options = preferred.isEmpty ? candidates : preferred
        if options.count > 1, let last = lastFired { options.removeAll { $0 == last } }
        return options[Int(rng.next() % UInt64(options.count))]
    }
}

/// Small, fast, seedable random number generator.
struct SplitMix64: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
