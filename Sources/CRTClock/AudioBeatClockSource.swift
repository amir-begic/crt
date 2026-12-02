import CRTCore
import Foundation
import os

/// Beat clock that follows the tempo of the music CRT is hearing (the Rekordbox process tap or
/// line-in), with tap tempo as an override. CRT's default clock.
///
/// Every `updateInterval` it runs `TempoEstimator` over the last few seconds of onsets and steers
/// a free-running beat timeline:
/// - **locking**: no confident tempo yet; keeps the last tempo.
/// - **locked**: follows small tempo drift and keeps the beat phase on the detected beats.
/// - **holding**: breakdown, silence or no audio; keeps tempo and phase running unchanged.
/// - **manual**: tap/BPM/×2/÷2 set the tempo; detection takes over again as soon as it agrees
///   (folding half/double onto the tapped tempo), or after it disagrees for `manualOverrideHold`.
///
/// A new tempo (e.g. after a mix) is only adopted once it has been stable for
/// `tempoChangeHold`, and every phase change glides over about a beat instead of jumping.
/// Corrections only ever move the phase by a fraction of a beat, so the bar count is kept.
///
/// **Beat 1 of the bar:** while locked, `DownbeatDetector` looks at the last ~16 s of kick,
/// snare and bass (`BeatFeatureHistory`). When one bar position clearly wins for
/// `downbeatHold`, the bar count moves forward by 1–3 whole beats so beat 1 of the music is
/// beat 0 of the bar. Setting the bar by hand (clicking the beat display, or a whole-beat
/// ⌥-nudge) is kept for `manualBarHold`; after that detection carries on from there.
public final class AudioBeatClockSource: ClockSource, @unchecked Sendable {
    public let kind: ClockSourceKind = .audioTap

    // MARK: Tuning

    public static let updateInterval: Double = 0.25
    /// Seconds of onsets analysed per update (precise tempo and phase).
    static let analysisWindow: Double = 8.0
    /// Shorter window checked for a new tempo, so a cut to a different tempo is noticed sooner.
    static let changeWindow: Double = 4.0
    /// The newest 2 s must carry at least this share of the window's average onset level,
    /// otherwise the beat has stopped (breakdown) and the clock holds.
    static let minRecentActivity: Double = 0.35
    /// Below this confidence (or onset level) an update counts as "no beat".
    static let minConfidence: Double = 0.25
    static let minOnsetLevel: Double = 0.01
    /// Relative tempo difference still treated as the same tempo (pitch-fader drift).
    static let sameTempoTolerance: Double = 0.03
    /// How long a different tempo must be stable before switching to it.
    static let tempoChangeHold: Double = 2.0
    static let initialLockHold: Double = 1.0
    static let manualOverrideHold: Double = 8.0
    /// Fraction of the measured tempo / phase error corrected per update while locked.
    static let tempoFollowGain: Double = 0.25
    static let phaseFollowGain: Double = 0.5
    /// After a hold (or the first lock), only the phase is corrected for this long: the window
    /// is still mostly empty, so tempo readings are rough.
    static let tempoSettle: Double = 4.0
    /// Audio older than this means the input stopped.
    static let staleAudio: Double = 1.0
    /// Seconds of kick / snare / bass the downbeat detector looks at.
    static let downbeatWindow: Double = 16.0
    /// Minimum score margin of the winning bar position.
    static let minDownbeatConfidence: Double = 0.15
    /// The same bar position must win for this long before the bar count moves.
    static let downbeatHold: Double = 2.0
    /// After the user sets the bar by hand, downbeat detection leaves it alone this long.
    static let manualBarHold: Double = 8.0

    // MARK: State

    private struct Timeline {
        var bpm: Double = 128.0
        var anchorTime: Double
        var anchorBeat: Double = 0.0
        /// Extra beats per second applied until `slewEnd`, used to glide phase corrections.
        var slewRate: Double = 0.0
        var slewEnd: Double = 0.0
        /// Local offset from `nudgePhase`, kept separate so detection doesn't undo it.
        var phaseOffset: Double = 0.0
        /// Whole beats added by downbeat detection so beat 1 of the music is beat 0 of the bar.
        var barOffset: Double = 0.0
        /// When the user last moved the bar by hand (a nudge of half a beat or more).
        var lastManualBarMove: Double = -.infinity
        var sync: ClockSyncState = .locking
        var manualSince: Double = 0.0
        var taps: [Double] = []
        var candidateBPM: Double = 0.0
        var candidateSince: Double = 0.0
        /// When the beat was last (re)acquired; tempo following waits `tempoSettle` after it.
        var acquiredAt: Double = 0.0

        func beat(at t: Double) -> Double {
            let dt = t - anchorTime
            let slewSeconds = min(max(dt, 0), max(0, slewEnd - anchorTime))
            return anchorBeat + dt * bpm / 60.0 + slewSeconds * slewRate
        }

        mutating func reanchor(at t: Double) {
            anchorBeat = beat(at: t)
            anchorTime = t
            if slewEnd <= t { slewRate = 0 }
        }

        mutating func setTempo(_ newBPM: Double, at t: Double) {
            reanchor(at: t)
            bpm = min(max(newBPM, 40.0), 240.0)
        }

        /// Beats of phase shift still scheduled by an unfinished glide.
        func pendingShift(at t: Double) -> Double {
            slewEnd > t ? slewRate * (slewEnd - t) : 0
        }

        /// Replaces any unfinished glide with one that shifts the phase by `total` beats from
        /// now, spread over `duration` seconds.
        mutating func glidePhase(total: Double, at t: Double, over duration: Double) {
            reanchor(at: t)
            // Keep the effective rate at least half the tempo so the beat never stalls or reverses.
            let maxRate = 0.5 * bpm / 60.0
            let seconds = max(duration, abs(total) / maxRate, 0.05)
            slewRate = total / seconds
            slewEnd = t + seconds
        }

        /// Moves the phase so a detected beat at `beatTime` lands `gain` of the way onto a whole
        /// beat. Counts the unfinished glide as already applied, so repeated updates during one
        /// glide don't correct the same error twice and overshoot.
        mutating func correctPhase(towardBeatAt beatTime: Double, gain: Double, at t: Double) {
            let pending = pendingShift(at: t)
            let b = beat(at: beatTime) + pending
            let errAfterPending = b - b.rounded()
            glidePhase(total: pending - errAfterPending * gain, at: t, over: 60.0 / bpm)
        }
    }

    private let history: OnsetHistory
    private let features: BeatFeatureHistory?
    private let lock: OSAllocatedUnfairLock<Timeline>
    // Downbeat detection (owned by `queue`, like the estimator).
    private var kickScratch: [Float] = []
    private var snareScratch: [Float] = []
    private var bassScratch: [Float] = []
    private var downbeatCandidate: (shift: Int, since: Double)?
    /// The latest downbeat estimate, for diagnostics.
    public private(set) var lastDownbeat: DownbeatEstimate?

    // Owned by `queue` (or the caller of `update(now:)` when driven manually, e.g. in tests).
    private var estimator: TempoEstimator
    private var onsetScratch: [Float] = []
    private let queue = DispatchQueue(label: "local.dj.crt.tempo", qos: .userInitiated)
    private var timer: DispatchSourceTimer?

    /// The latest raw estimate, for diagnostics.
    public private(set) var lastEstimate: TempoEstimate?

    public init(
        history: OnsetHistory,
        features: BeatFeatureHistory? = nil,
        initialBPM: Double = 128.0,
        estimator: TempoEstimator = TempoEstimator(onsetLatency: AudioBeatClockSource.defaultOnsetLatency)
    ) {
        self.history = history
        self.features = features
        self.estimator = estimator
        let now = ProcessInfo.processInfo.systemUptime
        self.lock = OSAllocatedUnfairLock(initialState: Timeline(bpm: initialBPM, anchorTime: now))
        onsetScratch.reserveCapacity(history.capacity)
    }

    /// Delay from a hit leaving the speakers to its onset frame, measured with the offline bench.
    public static let defaultOnsetLatency: Double = 0.016

    // MARK: ClockSource

    public func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.updateInterval, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in
            self?.update(now: ProcessInfo.processInfo.systemUptime)
        }
        t.resume()
        timer = t
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    public func snapshot(at hostTime: Double) -> BeatSnapshot {
        let (beatPos, bpm, sync) = lock.withLock { s in
            (s.beat(at: hostTime) + s.phaseOffset + s.barOffset, s.bpm, s.sync)
        }
        func wrap(_ x: Double, _ m: Double) -> Double {
            let r = x.truncatingRemainder(dividingBy: m)
            return r < 0 ? r + m : r
        }
        let barBeat = wrap(beatPos, 4.0)
        return BeatSnapshot(
            bpm: bpm,
            beatPosition: beatPos,
            beatPhase: wrap(beatPos, 1.0),
            barPhase: barBeat / 4.0,
            beatInBar: min(Int(barBeat), 3),
            isPlaying: true,
            peersConnected: 0,
            source: .audioTap,
            timestamp: hostTime,
            syncState: sync
        )
    }

    public func tapTempo(at hostTime: Double) {
        lock.withLock { s in
            if let last = s.taps.last, hostTime - last > 2.2 {
                s.taps.removeAll(keepingCapacity: true)
            }
            s.taps.append(hostTime)
            if s.taps.count > 6 { s.taps.removeFirst() }
            guard s.taps.count >= 2 else { return }
            let avgInterval = (s.taps[s.taps.count - 1] - s.taps[0]) / Double(s.taps.count - 1)
            guard avgInterval > 0.2, avgInterval < 1.5 else { return }
            s.setTempo(min(max(60.0 / avgInterval, 55.0), 210.0), at: hostTime)
            // The tap lands on a beat.
            s.anchorBeat = s.anchorBeat.rounded()
            s.slewRate = 0
            s.slewEnd = 0
            s.sync = .manual
            s.manualSince = hostTime
            s.candidateBPM = 0
        }
    }

    public func nudgePhase(beats: Double) {
        nudgePhase(beats: beats, at: ProcessInfo.processInfo.systemUptime)
    }

    public func setDownbeat(at hostTime: Double) {
        lock.withLock { s in
            let beat = s.beat(at: hostTime) + s.phaseOffset + s.barOffset
            s.barOffset += Double(Self.downbeatShift(beatPosition: beat))
            // Counts as setting the bar by hand even when it was already right.
            s.lastManualBarMove = hostTime
        }
    }

    /// `nudgePhase` at a given time (tests drive the clock with their own time).
    func nudgePhase(beats: Double, at now: Double) {
        lock.withLock { s in
            s.phaseOffset += beats
            // Moving by half a beat or more is the user setting the bar by hand.
            if abs(beats) >= 0.5 { s.lastManualBarMove = now }
        }
    }

    public func setManualBPM(_ bpm: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { s in
            s.setTempo(bpm, at: now)
            s.sync = .manual
            s.manualSince = now
            s.candidateBPM = 0
        }
    }

    public func scaleTempo(by factor: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { s in
            s.setTempo(s.bpm * factor, at: now)
            s.sync = .manual
            s.manualSince = now
            s.candidateBPM = 0
        }
    }

    // MARK: Detection

    /// Runs one detection step. Called by the internal timer; tests and the offline bench call it
    /// directly with their own clock (don't mix the two).
    public func update(now: Double) {
        let maxFrames = min(history.capacity, Int(Self.analysisWindow * 200))
        let info = history.copyNewest(maxFrames: maxFrames, into: &onsetScratch)
        let windowFrames = Int(Self.analysisWindow * max(info.frameRate, 1))
        if onsetScratch.count > windowFrames {
            onsetScratch.removeFirst(onsetScratch.count - windowFrames)
        }

        let stale = info.count == 0 || now - info.newestFrameTime > Self.staleAudio
        let estimate = stale ? nil : estimator.estimate(
            onsets: onsetScratch,
            frameRate: info.frameRate,
            newestFrameTime: info.newestFrameTime
        )
        let changeFrames = Int(Self.changeWindow * max(info.frameRate, 1))
        let changeEstimate: TempoEstimate? = (!stale && onsetScratch.count > changeFrames)
            ? estimator.estimate(
                onsets: Array(onsetScratch.suffix(changeFrames)),
                frameRate: info.frameRate,
                newestFrameTime: info.newestFrameTime
            )
            : nil
        lastEstimate = estimate
        if Self.diagnosticsEnabled { logDiagnostics(now: now, info: info, stale: stale, estimate: estimate, change: changeEstimate) }

        defer { updateDownbeat(now: now) }
        lock.withLock { s in
            guard let est = estimate, Self.isUsable(est) else {
                // No usable beat: keep running on the current timeline.
                if s.sync == .locked { s.sync = .holding }
                s.candidateBPM = 0
                return
            }
            // Prefer the short window when it hears a different tempo than the clock runs at:
            // after a cut the long window is still dominated by the previous track.
            if let change = changeEstimate, Self.isUsable(change), !Self.isSameTempo(change.bpm, as: s.bpm) {
                apply(change, to: &s, now: now)
            } else {
                apply(est, to: &s, now: now)
            }
        }
    }

    // MARK: Downbeat

    /// Moves the bar count when `DownbeatDetector` has clearly found beat 1 for `downbeatHold`.
    private func updateDownbeat(now: Double) {
        guard let features else { return }
        let timeline = lock.withLock { $0 }
        guard timeline.sync == .locked,
              now - timeline.acquiredAt >= Self.tempoSettle,
              now - timeline.lastManualBarMove >= Self.manualBarHold
        else {
            downbeatCandidate = nil
            return
        }
        let frames = min(features.capacity, Int(Self.downbeatWindow * 200))
        let info = features.kick.copyNewest(maxFrames: frames, into: &kickScratch)
        _ = features.snare.copyNewest(maxFrames: frames, into: &snareScratch)
        _ = features.bass.copyNewest(maxFrames: frames, into: &bassScratch)
        guard info.count > 0, now - info.newestFrameTime <= Self.staleAudio else { return }

        let estimate = DownbeatDetector.estimate(
            kick: kickScratch, snare: snareScratch, bass: bassScratch,
            frameRate: info.frameRate, newestFrameTime: info.newestFrameTime,
            beatAt: { timeline.beat(at: $0) + timeline.phaseOffset + timeline.barOffset }
        )
        lastDownbeat = estimate
        guard let estimate, estimate.confidence >= Self.minDownbeatConfidence, estimate.shift != 0 else {
            downbeatCandidate = nil
            return
        }
        if downbeatCandidate?.shift != estimate.shift {
            downbeatCandidate = (estimate.shift, now)
        }
        guard let candidate = downbeatCandidate, now - candidate.since >= Self.downbeatHold else { return }
        lock.withLock { $0.barOffset += Double(candidate.shift) }
        downbeatCandidate = nil
    }

    // MARK: Diagnostics

    /// `CRT_TEMPO_LOG=1` prints one line per second describing what detection sees.
    static let diagnosticsEnabled = ProcessInfo.processInfo.environment["CRT_TEMPO_LOG"] == "1"
    private var lastLogTime = 0.0

    private func logDiagnostics(now: Double, info: OnsetHistory.Info, stale: Bool, estimate: TempoEstimate?, change: TempoEstimate?) {
        guard now - lastLogTime >= 1.0 else { return }
        lastLogTime = now
        let snap = snapshot(at: now)
        func fmt(_ e: TempoEstimate?) -> String {
            guard let e else { return "none" }
            return String(format: "%.2f bpm conf %.2f level %.4f recent %.4f usable %@",
                          e.bpm, e.confidence, e.onsetLevel, e.recentOnsetLevel, Self.isUsable(e) ? "yes" : "no")
        }
        let downbeat = lastDownbeat.map {
            String(format: "shift %d conf %.2f bars %d", $0.shift, $0.confidence, $0.bars)
        } ?? "none"
        let line = String(
            format: "[tempo] frames %d @ %.1f Hz, newest %.2fs ago%@ | 8s: %@ | 4s: %@ | clock %.2f %@ beat %d | downbeat %@\n",
            info.count, info.frameRate, now - info.newestFrameTime, stale ? " (STALE)" : "",
            fmt(estimate), fmt(change), snap.bpm, snap.syncState.rawValue, snap.beatInBar + 1, downbeat
        )
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static func isUsable(_ est: TempoEstimate) -> Bool {
        est.bpm > 0
            && est.confidence >= minConfidence
            && est.onsetLevel >= minOnsetLevel
            && est.recentOnsetLevel >= est.onsetLevel * minRecentActivity
    }

    /// Folds a half/double reading onto `current` so the same groove at another octave still matches.
    private static func folded(_ bpm: Double, toward current: Double) -> Double {
        [bpm, bpm * 2, bpm / 2].min { abs($0 - current) < abs($1 - current) } ?? bpm
    }

    private static func isSameTempo(_ bpm: Double, as current: Double) -> Bool {
        abs(folded(bpm, toward: current) - current) / current < sameTempoTolerance
    }

    private func apply(_ est: TempoEstimate, to s: inout Timeline, now: Double) {
        let folded = Self.folded(est.bpm, toward: s.bpm)
        let sameTempo = abs(folded - s.bpm) / s.bpm < Self.sameTempoTolerance

        if sameTempo && s.sync != .locking {
            if s.sync != .locked { s.acquiredAt = now }
            s.sync = .locked
            s.candidateBPM = 0
            if now - s.acquiredAt >= Self.tempoSettle {
                s.setTempo(s.bpm + (folded - s.bpm) * Self.tempoFollowGain, at: now)
            }
            s.correctPhase(towardBeatAt: est.lastBeatTime, gain: Self.phaseFollowGain, at: now)
            return
        }

        // A different tempo (or the first lock): wait until it has been stable for a while.
        if s.candidateBPM > 0, abs(est.bpm - s.candidateBPM) / s.candidateBPM < 0.02 {
            s.candidateBPM = s.candidateBPM * 0.7 + est.bpm * 0.3
        } else {
            s.candidateBPM = est.bpm
            s.candidateSince = now
        }

        let hold: Double
        switch s.sync {
        case .locking: hold = Self.initialLockHold
        case .manual: hold = Self.manualOverrideHold
        case .locked, .holding: hold = Self.tempoChangeHold
        }
        guard now - s.candidateSince >= hold else { return }

        s.setTempo(s.candidateBPM, at: now)
        s.correctPhase(towardBeatAt: est.lastBeatTime, gain: 1.0, at: now)
        s.sync = .locked
        s.acquiredAt = now
        s.candidateBPM = 0
    }
}
