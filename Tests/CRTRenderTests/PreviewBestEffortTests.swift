import CRTCore
@testable import CRTRender
import Metal
import QuartzCore
import Testing

@Suite struct PreviewBestEffortTests {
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

    /// A minimised or covered window never shows its preview frames, so asking for a drawable
    /// would block the render thread. While the layer is reported hidden, the preview isn't
    /// drawn at all; once it's visible again, it draws again.
    @Test(.enabled(if: GPU.available, GPU.reason)) func hiddenPreviewIsNotDrawn() throws {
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
