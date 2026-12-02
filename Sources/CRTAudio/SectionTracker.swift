import CRTCore

/// Turns the analyzer's per-hop section guess into the section shown and used by autopilot.
///
/// The per-hop guess flickers: one quiet bar, one snare fill or a gap between kicks can flip it
/// for a few hops. Sections in dance music last bars, so the tracker:
/// - **Confirms before switching:** every section keeps a score of how long it has recently been
///   the guess (it rises while it is the guess and falls otherwise). The shown section changes
///   only when another one has gathered `confirmSeconds`. A 50/50 flicker never gets there.
/// - **Holds after switching:** no change for `minHoldSeconds` after one (except a drop hit).
/// - **Keeps drops:** a drop hit switches to `.drop` at once and keeps it for `dropHoldSeconds`
///   (about 8 bars at 128 BPM). Only a confirmed breakdown ends it early, and not before
///   `dropMinSeconds`.
public struct SectionTracker: Sendable {
    public static let confirmSeconds: Double = 1.5
    public static let minHoldSeconds: Double = 2.0
    public static let dropHoldSeconds: Double = 15.0
    public static let dropMinSeconds: Double = 4.0

    public private(set) var section: MusicalSection
    /// Seconds since the shown section last changed.
    public private(set) var secondsInSection: Double = 0
    /// Recent-guess scores, indexed by `MusicalSection.rawValue` (a tuple: no allocation on the
    /// audio thread).
    private var scores: (Double, Double, Double, Double) = (0, 0, 0, 0)

    public init(initial: MusicalSection = .breakdown) {
        section = initial
    }

    /// Advances by `dt` seconds with this hop's guess. `dropHit` is true on the hop a drop fired.
    @discardableResult
    public mutating func update(guess: MusicalSection, dropHit: Bool, dt: Double) -> MusicalSection {
        secondsInSection += dt
        func step(_ v: inout Double, _ s: MusicalSection) {
            v = s == guess ? min(Self.confirmSeconds, v + dt) : max(0, v - dt)
        }
        step(&scores.0, .breakdown)
        step(&scores.1, .buildup)
        step(&scores.2, .drop)
        step(&scores.3, .groove)

        if dropHit {
            switchTo(.drop)
            return section
        }

        if section == .drop {
            let breakdownConfirmed = score(.breakdown) >= Self.confirmSeconds
            if secondsInSection >= Self.dropHoldSeconds
                || (breakdownConfirmed && secondsInSection >= Self.dropMinSeconds) {
                // Leave the drop for whatever the music is doing now.
                switchTo(breakdownConfirmed ? .breakdown : (guess == .drop ? .groove : guess))
            }
            return section
        }

        guard secondsInSection >= Self.minHoldSeconds else { return section }
        // The guess only says `.drop` right after a hit, which is handled above.
        if section != .breakdown, score(.breakdown) >= Self.confirmSeconds {
            switchTo(.breakdown)
        } else if section != .buildup, score(.buildup) >= Self.confirmSeconds {
            switchTo(.buildup)
        } else if section != .groove, score(.groove) >= Self.confirmSeconds {
            switchTo(.groove)
        }
        return section
    }

    private mutating func switchTo(_ next: MusicalSection) {
        if next != section { secondsInSection = 0 }
        if next == .drop { secondsInSection = 0 }   // a new drop hit restarts the hold
        section = next
    }

    private func score(_ s: MusicalSection) -> Double {
        switch s {
        case .breakdown: return scores.0
        case .buildup:   return scores.1
        case .drop:      return scores.2
        case .groove:    return scores.3
        }
    }
}
