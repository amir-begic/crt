import CRTCore
@testable import CRTRender
import Metal
import QuartzCore
import Testing

@Suite(.enabled(if: GPU.available, GPU.reason)) struct PreviewBestEffortTests {
    typealias E = MetalRenderEngine

    @Test func drawsNormallyWhenDrawablesAreFree() {
        #expect(E.shouldDrawPreview(inFlight: 0, maxDrawables: 3, sinceLastShown: 0.01, frame: 1, hdmiAttached: false))
        #expect(E.shouldDrawPreview(inFlight: 2, maxDrawables: 3, sinceLastShown: 0.01, frame: 2, hdmiAttached: false))
    }

    @Test func skipsWhenEveryDrawableIsStillWaiting() {
        #expect(!E.shouldDrawPreview(inFlight: 3, maxDrawables: 3, sinceLastShown: 0.05, frame: 1, hdmiAttached: false))
    }

    @Test func retriesAfterAStallSoItCannotFreezeForGood() {
        #expect(E.shouldDrawPreview(inFlight: 3, maxDrawables: 3, sinceLastShown: 0.6, frame: 1, hdmiAttached: false))
    }

    @Test func halfRateWhileHDMIIsAttached() {
        #expect(E.shouldDrawPreview(inFlight: 0, maxDrawables: 3, sinceLastShown: 0.01, frame: 2, hdmiAttached: true))
        #expect(!E.shouldDrawPreview(inFlight: 0, maxDrawables: 3, sinceLastShown: 0.01, frame: 3, hdmiAttached: true))
    }

    /// Regression check: rendering with a preview layer that isn't in any window stays fast.
    /// Note: this does NOT reproduce the original stall (a covered / minimised window): macOS
    /// still reports a windowless layer's drawables as shown, so its pool never runs dry. The
    /// skip logic itself is covered by the unit tests above; the real case needs a window + HDMI.
    @Test func previewWithoutAWindowDoesNotSlowRendering() throws {
        let engine = try MetalRenderEngine()
        let layer = CAMetalLayer()            // not in any window: drawables are never shown
        layer.device = engine.device
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = CGSize(width: 640, height: 360)
        layer.maximumDrawableCount = 3
        engine.attachPreviewLayer(layer)
        let image = try PunchInRenderTests.testImage()

        let start = CACurrentMediaTime()
        for _ in 0..<30 {
            engine.renderFrame(hostTime: 0, params: MasterShaderParams(), audio: .zero, audioTextures: .empty,
                               beat: .initial, deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil)
        }
        let elapsed = CACurrentMediaTime() - start
        print(String(format: "30 frames with a never-shown preview: %.2f s, preview frames skipped: %d", elapsed, engine.previewFramesSkipped))
        #expect(elapsed < 1.5)
    }

    /// A minimised or covered window never shows its preview frames, so asking for a drawable
    /// would block the render thread. While the layer is reported hidden, the preview isn't
    /// drawn at all; once it's visible again, it draws again.
    @Test func hiddenPreviewIsNotDrawn() throws {
        let engine = try MetalRenderEngine()
        let layer = CAMetalLayer()
        layer.device = engine.device
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = CGSize(width: 640, height: 360)
        engine.attachPreviewLayer(layer)
        let image = try PunchInRenderTests.testImage()
        func render(_ n: Int) {
            for _ in 0..<n {
                engine.renderFrame(hostTime: 0, params: MasterShaderParams(), audio: .zero, audioTextures: .empty,
                                   beat: .initial, deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil)
            }
        }

        engine.setPreviewLayerVisible(layer, false)
        render(5)
        #expect(engine.previewFramesDrawn == 0)
        #expect(engine.previewFramesSkipped == 0)

        engine.setPreviewLayerVisible(layer, true)
        render(5)
        #expect(engine.previewFramesDrawn > 0)
    }
}
