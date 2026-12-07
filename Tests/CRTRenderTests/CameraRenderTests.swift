import CoreGraphics
import CoreVideo
import CRTCore
@testable import CRTRender
import Foundation
import Testing

/// A camera frame goes through the real Metal pipeline: cropped to the output's shape, mirrored
/// and zoomed on a deck, and shown by the source layer.
@Suite(.serialized, .enabled(if: GPU.available, GPU.reason)) struct CameraRenderTests {
    /// A "camera frame": left half red, right half blue, with a green band along the top and
    /// bottom tenth and a white square in the middle (a quarter of the width and height).
    static func cameraFrame(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(pb)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<height {
            for x in 0..<width {
                var (b, g, r): (UInt8, UInt8, UInt8) = x < width / 2 ? (0, 0, 255) : (255, 0, 0)
                if y < height / 10 || y >= height - height / 10 { (b, g, r) = (0, 255, 0) }
                if abs(x - width / 2) < width / 8 && abs(y - height / 2) < height / 8 { (b, g, r) = (255, 255, 255) }
                let p = base + y * stride + x * 4
                p[0] = b; p[1] = g; p[2] = r; p[3] = 255
            }
        }
        return pb
    }

    /// A look with nothing on top of the decks, so the output is the deck picture. Nothing in it
    /// moves with the clock either (the liquid warp does), so two renders can be compared however
    /// long the machine takes between them.
    static func plainLook() -> MasterShaderParams {
        var look = MasterShaderParams()
        look.proceduralOpacity = 0
        look.feedbackDecay = 0
        look.crtIntensity = 0
        look.chromaticAberration = 0
        look.liquidWarp = 0
        look.bloomAmount = 0
        return look
    }

    static func render(
        _ engine: MetalRenderEngine, look: MasterShaderParams, deckA: CVPixelBuffer?,
        source: CVPixelBuffer? = nil, cameras: CameraInputs
    ) throws -> (width: Int, height: Int, bgra: [UInt8]) {
        let params = look.evaluated(audio: .zero, beat: .initial, routes: [], activePunchIns: [:])
        for _ in 0..<3 {
            engine.renderFrame(hostTime: 0, params: params, audio: .zero, audioTextures: .empty, beat: .initial,
                               deckABuffer: deckA, deckBBuffer: nil, overlayBuffer: nil,
                               sourceCameraBuffer: source, cameras: cameras)
        }
        return try #require(engine.readMasterOutputForTesting())
    }

    /// Average (r, g, b) around a point given as fractions of the output.
    static func color(_ frame: (width: Int, height: Int, bgra: [UInt8]), x: Double, y: Double) -> (r: Double, g: Double, b: Double) {
        let cx = Int(x * Double(frame.width)), cy = Int(y * Double(frame.height))
        var (r, g, b, n) = (0.0, 0.0, 0.0, 0.0)
        for py in max(0, cy - 4)...min(frame.height - 1, cy + 4) {
            for px in max(0, cx - 4)...min(frame.width - 1, cx + 4) {
                let i = (py * frame.width + px) * 4
                b += Double(frame.bgra[i]); g += Double(frame.bgra[i + 1]); r += Double(frame.bgra[i + 2]); n += 1
            }
        }
        return (r / n, g / n, b / n)
    }

    static func isRed(_ c: (r: Double, g: Double, b: Double)) -> Bool { c.r > 150 && c.g < 80 && c.b < 80 }
    static func isBlue(_ c: (r: Double, g: Double, b: Double)) -> Bool { c.b > 150 && c.g < 80 && c.r < 80 }
    static func isGreen(_ c: (r: Double, g: Double, b: Double)) -> Bool { c.g > 150 && c.r < 80 && c.b < 80 }
    static func isWhite(_ c: (r: Double, g: Double, b: Double)) -> Bool { c.r > 180 && c.g > 180 && c.b > 180 }

    /// A 4:3 camera in a 16:9 output fills it: the top and bottom eighth are cut off (here the
    /// green bands), nothing is stretched (the white square stays a quarter of the height wide
    /// in output terms: a third of the output's height).
    @Test func aFourByThreeCameraIsCroppedToTheOutputNotStretched() throws {
        let engine = try MetalRenderEngine()
        let camera = try Self.cameraFrame(width: 800, height: 600)
        let cropped = try Self.render(engine, look: Self.plainLook(), deckA: camera, cameras: CameraInputs(deckA: CameraFraming()))
        #expect(Self.isRed(Self.color(cropped, x: 0.2, y: 0.03)), "top edge: the green band is cut off")
        #expect(Self.isBlue(Self.color(cropped, x: 0.8, y: 0.97)), "bottom edge: the green band is cut off")
        // The square is 1/4 of the camera's height = 1/3 of the 3/4 that is shown.
        #expect(Self.isWhite(Self.color(cropped, x: 0.5, y: 0.5 - 0.14)))
        #expect(!Self.isWhite(Self.color(cropped, x: 0.5, y: 0.5 - 0.20)))

        // The same frame as a clip file is stretched, bands and all, as before.
        let stretched = try Self.render(engine, look: Self.plainLook(), deckA: camera, cameras: CameraInputs())
        #expect(Self.isGreen(Self.color(stretched, x: 0.2, y: 0.03)))
    }

    @Test func mirrorFlipsLeftAndRight() throws {
        let engine = try MetalRenderEngine()
        let camera = try Self.cameraFrame(width: 1280, height: 720)
        let plain = try Self.render(engine, look: Self.plainLook(), deckA: camera, cameras: CameraInputs(deckA: CameraFraming()))
        #expect(Self.isRed(Self.color(plain, x: 0.2, y: 0.3)))
        #expect(Self.isBlue(Self.color(plain, x: 0.8, y: 0.3)))
        let mirrored = try Self.render(engine, look: Self.plainLook(), deckA: camera,
                                       cameras: CameraInputs(deckA: CameraFraming(mirrored: true)))
        #expect(Self.isBlue(Self.color(mirrored, x: 0.2, y: 0.3)))
        #expect(Self.isRed(Self.color(mirrored, x: 0.8, y: 0.3)))
    }

    @Test func zoomShowsTheMiddleOfThePicture() throws {
        let engine = try MetalRenderEngine()
        let camera = try Self.cameraFrame(width: 1280, height: 720)
        // At 4× the white square (a quarter of the picture) fills the output.
        let zoomed = try Self.render(engine, look: Self.plainLook(), deckA: camera,
                                     cameras: CameraInputs(deckA: CameraFraming(zoom: 4)))
        for (x, y) in [(0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95), (0.5, 0.5)] {
            #expect(Self.isWhite(Self.color(zoomed, x: x, y: y)), "white at \(x), \(y)")
        }
        // At 2× the square is half the output: white in the middle, red and blue at the sides.
        let half = try Self.render(engine, look: Self.plainLook(), deckA: camera,
                                   cameras: CameraInputs(deckA: CameraFraming(zoom: 2)))
        #expect(Self.isWhite(Self.color(half, x: 0.5, y: 0.5)))
        #expect(Self.isRed(Self.color(half, x: 0.1, y: 0.5)))
        #expect(Self.isBlue(Self.color(half, x: 0.9, y: 0.5)))
    }

    /// The source layer set to "camera" puts the camera over the deck, framed like on a pad.
    @Test func theSourceLayerShowsItsCamera() throws {
        let engine = try MetalRenderEngine()
        let deck = try PunchInRenderTests.testImage()
        let camera = try Self.cameraFrame(width: 1280, height: 720)
        var look = Self.plainLook()
        look.sourceKind = .camera
        look.sourceOpacity = 1
        look.sourceBlendMode = .normal

        let shown = try Self.render(engine, look: look, deckA: deck, source: camera,
                                    cameras: CameraInputs(source: CameraFraming(mirrored: true)))
        #expect(Self.isBlue(Self.color(shown, x: 0.2, y: 0.3)), "mirrored: blue on the left")
        #expect(Self.isRed(Self.color(shown, x: 0.8, y: 0.3)))
        #expect(Self.isWhite(Self.color(shown, x: 0.5, y: 0.5)))

        // Half opacity: the deck shows through.
        look.sourceOpacity = 0.5
        let half = try Self.render(engine, look: look, deckA: deck, source: camera, cameras: CameraInputs(source: CameraFraming()))
        var off = look
        off.sourceKind = .none
        let deckOnly = try Self.render(engine, look: off, deckA: deck, cameras: CameraInputs())
        #expect(PunchInRenderTests.difference(half.bgra, deckOnly.bgra) > 5)
        #expect(PunchInRenderTests.difference(half.bgra, shown.bgra) > 5)

        // Before the camera's first frame the layer leaves the deck alone.
        look.sourceOpacity = 1
        let waiting = try Self.render(engine, look: look, deckA: deck, cameras: CameraInputs())
        #expect(PunchInRenderTests.difference(waiting.bgra, deckOnly.bgra) < 0.5)
    }

    /// The camera textures follow the output's shape when the resolution changes.
    @Test func framingFollowsANewOutputResolution() throws {
        let engine = try MetalRenderEngine()
        let camera = try Self.cameraFrame(width: 800, height: 600)
        _ = try Self.render(engine, look: Self.plainLook(), deckA: camera, cameras: CameraInputs(deckA: CameraFraming()))
        // A 4:3 output shows the whole 4:3 camera, green bands included.
        engine.setRenderResolution(width: 1024, height: 768)
        let whole = try Self.render(engine, look: Self.plainLook(), deckA: camera, cameras: CameraInputs(deckA: CameraFraming()))
        #expect(whole.width == 1024 && whole.height == 768)
        #expect(Self.isGreen(Self.color(whole, x: 0.2, y: 0.03)))
        #expect(Self.isRed(Self.color(whole, x: 0.2, y: 0.3)))
    }
}
