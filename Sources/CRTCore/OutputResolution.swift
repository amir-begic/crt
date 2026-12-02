/// Render resolution for the output. Higher looks sharper on a big TV (GLYPH/CODE characters
/// get crisp instead of the TV doubling every pixel) but costs the GPU up to 4× the work.
public enum OutputResolution: String, CaseIterable, Sendable {
    case p720 = "720p"
    case p1080 = "1080p"
    case p1440 = "1440p"
    case p2160 = "4k"

    public var height: Int {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .p1440: return 1440
        case .p2160: return 2160
        }
    }

    /// 16:9 width (used when there's no output display to take the shape from).
    public var width: Int { height * 16 / 9 }

    /// The size to render for a display of `displayWidth`×`displayHeight` pixels: this height (or
    /// the display's, if smaller), in the display's shape, with even dimensions.
    public func renderSize(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        guard displayWidth > 0, displayHeight > 0 else { return (width, height) }
        let h = min(height, displayHeight)
        let w = Int((Double(displayWidth) * Double(h) / Double(displayHeight)).rounded())
        return (w / 2 * 2, h / 2 * 2)
    }
}
