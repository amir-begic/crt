import Foundation

/// How a live camera's picture is placed in the output: always cropped to fill the output's
/// shape (never stretched), optionally mirrored and zoomed in.
public struct CameraFraming: Codable, Equatable, Hashable, Sendable {
    /// Flipped left to right, like a mirror (for a camera facing the DJ or the crowd).
    public var mirrored: Bool
    /// 1 = the whole picture that fits the output's shape; 2 = the middle half, and so on.
    public var zoom: Float

    public static let zoomRange: ClosedRange<Float> = 1...4
    /// The zoom steps offered in the menus.
    public static let zoomSteps: [Float] = [1, 1.25, 1.5, 2, 3, 4]

    public init(mirrored: Bool = false, zoom: Float = 1) {
        self.mirrored = mirrored
        self.zoom = zoom
    }

    /// The part of the camera picture to show, as a scale around its centre: an output position
    /// `uv` (0...1) reads the camera at `0.5 + (uv - 0.5) * scale`. A negative x mirrors.
    public func sampleScale(sourceWidth: Int, sourceHeight: Int, outputWidth: Int, outputHeight: Int) -> (x: Float, y: Float) {
        guard sourceWidth > 0, sourceHeight > 0, outputWidth > 0, outputHeight > 0 else { return (mirrored ? -1 : 1, 1) }
        let source = Float(sourceWidth) / Float(sourceHeight)
        let output = Float(outputWidth) / Float(outputHeight)
        // A camera wider than the output loses its sides; a taller one its top and bottom.
        var x: Float = source > output ? output / source : 1
        var y: Float = source > output ? 1 : source / output
        let z = min(max(zoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        x /= z
        y /= z
        return (mirrored ? -x : x, y)
    }
}
