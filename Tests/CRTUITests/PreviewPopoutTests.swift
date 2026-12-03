import AppKit
@testable import CRTUI
import CRTRender
import Testing

@MainActor
@Suite(.enabled(if: GPU.available, GPU.reason)) struct PreviewPopoutTests {
    /// The floating preview stays over fullscreen apps without stealing focus, keeps 16:9,
    /// and docks back into the Control Deck when closed.
    @Test func popsOutOverFullscreenAppsAndDocksBack() throws {
        let engine = PerformanceEngineController()
        defer { engine.dockPreview() }

        engine.popOutPreview(show: false)   // checked without flashing a window on screen
        #expect(engine.isPreviewPoppedOut)
        let panel = try #require(Mirror(reflecting: engine).descendant("previewPanel") as? PreviewPopoutPanel)

        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.resizable))
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(!panel.hidesOnDeactivate)
        #expect(panel.contentAspectRatio == NSSize(width: 16, height: 9))

        // The panel's surface has taken over the single preview target; the deck view being
        // torn down afterwards must not detach it.
        let deckSurface = MetalSurfaceView(device: engine.renderEngine.device)
        engine.renderEngine.detachPreviewLayer(deckSurface.metalLayer)
        #expect(engine.renderEngine.previewLayerForTesting === panel.surface.metalLayer)

        engine.dockPreview()
        #expect(!engine.isPreviewPoppedOut)
        #expect(engine.renderEngine.previewLayerForTesting == nil)
    }
}
