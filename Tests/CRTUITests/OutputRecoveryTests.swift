import CoreGraphics
@testable import CRTUI
import Testing

@Suite @MainActor struct OutputRecoveryTests {
    typealias C = PerformanceEngineController
    let builtIn: CGDirectDisplayID = 1
    let projector: CGDirectDisplayID = 42
    let otherScreen: CGDirectDisplayID = 7

    @Test func noOutputChosenDoesNothing() {
        #expect(C.outputRecovery(wanted: nil, screens: [builtIn, projector]) == .none)
    }

    @Test func unpluggingTheProjectorWaitsInsteadOfGrabbingAnotherScreen() {
        // Old behaviour fell back to "screen 2", which could be any other display.
        #expect(C.outputRecovery(wanted: projector, screens: [builtIn]) == .waitForDisplay)
        #expect(C.outputRecovery(wanted: projector, screens: [builtIn, otherScreen]) == .waitForDisplay)
    }

    @Test func replugReopensOnTheSameDisplayEvenAtANewPosition() {
        #expect(C.outputRecovery(wanted: projector, screens: [builtIn, projector]) == .reopen(index: 1))
        #expect(C.outputRecovery(wanted: projector, screens: [builtIn, otherScreen, projector]) == .reopen(index: 2))
        #expect(C.outputRecovery(wanted: projector, screens: [projector, builtIn]) == .reopen(index: 0))
    }

    @Test func screensWithoutAnIDNeverMatch() {
        #expect(C.outputRecovery(wanted: projector, screens: [nil, builtIn]) == .waitForDisplay)
    }
}
