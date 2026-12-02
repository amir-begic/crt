import Foundation

/// What the clip/scene autopilot wants done on this bar.
public enum LookAutopilotAction: Equatable, Sendable {
    case switchClip(pad: Int)
    case recallScene(pad: Int)
}

/// Changes the base picture by itself: clips on phrase boundaries, scenes on big moments.
///
/// Stepped once per rendered frame next to the punch-in `Autopilot`; decisions are only made on
/// beat 1 of a bar, so every change lands on the bar grid.
/// - **Scenes** (group D) on big moments: the first bar of a drop, or the first bar of the groove
///   after a breakdown that lasted at least `minBreakdownBars`. At most one every
///   `minSceneGapBars`, so a flickering section display can't fire a scene every few bars.
/// - **Clips** (group A) on phrase boundaries: every `clipEveryBars` bars, counted from the last
///   change (a scene with a clip counts). Never during a buildup; a boundary that falls in one
///   waits for the next bar after it.
/// - **No repeats:** clips and scenes are each dealt from a shuffled bag, so every one is used
///   once before any repeats, and the next bag never starts with the one just shown.
/// - **Hands take over:** a manual clip or scene change pauses clip/scene autopilot for one
///   clip phrase.
/// Deterministic for a given seed (tests).
public struct LookAutopilot: Sendable {
    /// Bars a breakdown has to last before the groove after it counts as a big moment.
    public static let minBreakdownBars = 4
    /// Fewest bars between two scene recalls.
    public static let minSceneGapBars = 16

    private var lastBar: Int = .min
    private var lastChangeBar: Int?
    private var lastSceneBar: Int?
    private var pausedUntilBar: Int = .min
    private var manualChangePending = false

    private var lastSection: MusicalSection = .groove
    private var dropPending = false
    private var breakdownBeats: Double = 0
    private var lastBeatPosition: Double?
    private var afterBreakdownPending = false

    private var clipBag = ShuffleBag()
    private var sceneBag = ShuffleBag()
    private var rng: SplitMix64

    public init(seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000) &+ 0x5EED) {
        rng = SplitMix64(seed: seed)
    }

    /// Tell autopilot the player changed the clip or recalled a scene by hand.
    public mutating func noteManualChange() {
        manualChangePending = true
    }

    /// Paused after a manual change (as of the last `step`).
    public private(set) var isPaused = false

    /// Advances one frame. `clipPads` are the pads with a clip loaded, `scenePads` those with a
    /// saved scene; `currentClip` is the clip on screen.
    public mutating func step(
        beat: BeatSnapshot,
        audio: AudioAnalysisSnapshot,
        settings: AutopilotSettings,
        clipPads: [Int],
        scenePads: [Int],
        currentClip: Int?
    ) -> LookAutopilotAction? {
        let position = beat.beatPosition
        guard settings.enabled, settings.clips || settings.scenes, !audio.isSilent, beat.isPlaying else {
            lastBar = .min
            lastBeatPosition = nil
            return nil
        }
        let bar = Int(floor(position / 4))

        if manualChangePending {
            manualChangePending = false
            pausedUntilBar = bar + settings.clipEveryBars
            lastChangeBar = bar
        }
        isPaused = bar < pausedUntilBar

        // Section moments, tracked every frame so a short-lived section isn't missed.
        let dt = lastBeatPosition.map { max(0, min(1, position - $0)) } ?? 0
        lastBeatPosition = position
        if audio.section == .breakdown {
            breakdownBeats += dt
        } else if lastSection == .breakdown, audio.section != .buildup {
            // A breakdown (with or without a buildup after it) has ended.
            if breakdownBeats >= Double(Self.minBreakdownBars * 4) { afterBreakdownPending = true }
            breakdownBeats = 0
        }
        if audio.section == .groove || audio.section == .drop, lastSection == .buildup {
            if breakdownBeats >= Double(Self.minBreakdownBars * 4) { afterBreakdownPending = true }
            breakdownBeats = 0
        }
        if (audio.section == .drop && lastSection != .drop) || (audio.dropImpulse > 0.6 && lastSection != .drop) {
            dropPending = true
        }
        lastSection = audio.section

        // A drop detected a moment after beat 1 (the detector needs the bass to arrive first)
        // still gets its scene on this bar, as long as nothing changed on it yet.
        let beatInBarNow = ((Int(floor(position)) % 4) + 4) % 4
        if bar == lastBar, beatInBarNow == 0, dropPending, !isPaused, lastChangeBar != bar,
           let scene = sceneIfAllowed(bar: bar, settings: settings, scenePads: scenePads) {
            dropPending = false
            return scene
        }

        // Decide only on beat 1 of a new bar.
        guard bar != lastBar else { return nil }
        let firstStep = lastBar == .min
        lastBar = bar
        let beatInBar = ((Int(floor(position)) % 4) + 4) % 4
        guard beatInBar == 0, !firstStep else {
            if firstStep, lastChangeBar == nil { lastChangeBar = bar }
            return nil
        }
        guard !isPaused else {
            dropPending = false
            afterBreakdownPending = false
            return nil
        }

        // Scenes: the first bar of a drop, or of the groove after a long breakdown.
        let bigMoment = dropPending || afterBreakdownPending
        dropPending = false
        afterBreakdownPending = false
        if bigMoment, let scene = sceneIfAllowed(bar: bar, settings: settings, scenePads: scenePads) {
            return scene
        }

        // Clips: on phrase boundaries, never in a buildup.
        guard settings.clips, audio.section != .buildup else { return nil }
        let since = bar - (lastChangeBar ?? bar)
        guard since >= settings.clipEveryBars else { return nil }
        guard let clip = clipBag.deal(from: clipPads, avoiding: currentClip, rng: &rng) else { return nil }
        lastChangeBar = bar
        return .switchClip(pad: clip)
    }
}

extension LookAutopilot {
    /// A scene recall on `bar`, if scenes are on, any are saved, and the last one was long enough ago.
    fileprivate mutating func sceneIfAllowed(bar: Int, settings: AutopilotSettings,
                                             scenePads: [Int]) -> LookAutopilotAction? {
        guard settings.scenes, !scenePads.isEmpty,
              lastSceneBar.map({ bar - $0 >= Self.minSceneGapBars }) ?? true,
              let scene = sceneBag.deal(from: scenePads, avoiding: nil, rng: &rng) else { return nil }
        lastSceneBar = bar
        lastChangeBar = bar
        return .recallScene(pad: scene)
    }
}

/// Deals pads in a shuffled order: each one once before any repeats.
struct ShuffleBag: Sendable {
    private var items: [Int] = []
    private(set) var last: Int?

    /// The next pad, refilling with a new shuffle of `pool` when empty. Pads no longer in the
    /// pool are dropped; a new shuffle never starts with the pad dealt last. `avoiding` (the
    /// clip on screen) is passed over, not dropped: it comes up later in the same round.
    mutating func deal(from pool: [Int], avoiding: Int?, rng: inout SplitMix64) -> Int? {
        let usable = Set(pool)
        guard usable.contains(where: { $0 != avoiding }) else { return nil }
        items.removeAll { !usable.contains($0) }
        if !items.contains(where: { $0 != avoiding }) {
            var fresh = usable.sorted()
            for i in stride(from: fresh.count - 1, to: 0, by: -1) {
                fresh.swapAt(i, Int(rng.next() % UInt64(i + 1)))
            }
            if fresh.count > 1, fresh.first == last { fresh.swapAt(0, fresh.count - 1) }
            // Whatever was left (only the avoided pad) goes first in the next round.
            items = items + fresh.filter { !items.contains($0) }
        }
        let index = items.firstIndex { $0 != avoiding }!
        let next = items.remove(at: index)
        last = next
        return next
    }
}
