/// The order active punch-ins started in, so effects can stack in the order they were pressed.
///
/// Updated once per frame with the set of active effects (held pads plus autopilot): effects that
/// just appeared get the next number, effects that ended are forgotten. Two that start on the same
/// frame share a number and count as simultaneous.
public struct PunchInPressOrder: Sendable {
    private var started: [PunchInFXKind: UInt64] = [:]
    private var counter: UInt64 = 0

    public init() {}

    public mutating func update<S: Sequence>(active: S) where S.Element == PunchInFXKind {
        let now = Set(active)
        if started.keys.contains(where: { !now.contains($0) }) {
            started = started.filter { now.contains($0.key) }
        }
        var bumped = false
        for fx in now where started[fx] == nil {
            if !bumped { counter += 1; bumped = true }
            started[fx] = counter
        }
    }

    /// When `fx` started, if active (higher = later).
    public func startOrder(of fx: PunchInFXKind) -> UInt64? { started[fx] }

    /// TYPE FLASH goes under GLYPH/CODE/SEGMENT (into the picture, so the words become glyphs too) when it
    /// was pressed before every active one of them. Pressed after, or together, it stays on top.
    public func typeFlashUnderText(active: [PunchInFXKind: Float]) -> Bool {
        guard active[.typeFlash] != nil, let type = started[.typeFlash] else { return false }
        let textEffects = [PunchInFXKind.glyph, .code, .segment].filter { active[$0] != nil }.compactMap { started[$0] }
        guard let firstText = textEffects.min() else { return false }
        return type < firstText
    }
}
