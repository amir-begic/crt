@testable import CRTCore
import Testing

@Suite struct OutputResolutionTests {
    @Test func followsTheDisplayShapeAndNeverExceedsIt() {
        // 4K TV.
        #expect(OutputResolution.p1080.renderSize(displayWidth: 3840, displayHeight: 2160) == (1920, 1080))
        #expect(OutputResolution.p2160.renderSize(displayWidth: 3840, displayHeight: 2160) == (3840, 2160))
        // 1080p projector: 4K is capped at the display's own pixels.
        #expect(OutputResolution.p2160.renderSize(displayWidth: 1920, displayHeight: 1080) == (1920, 1080))
        // 16:10 display keeps its shape.
        #expect(OutputResolution.p1080.renderSize(displayWidth: 2560, displayHeight: 1600) == (1728, 1080))
    }

    @Test func noDisplayMeansSixteenByNine() {
        #expect(OutputResolution.p1440.width == 2560)
        #expect(OutputResolution.p720.renderSize(displayWidth: 0, displayHeight: 0) == (1280, 720))
    }
}
