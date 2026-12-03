import CRTCore
@testable import CRTUI
import Testing

@MainActor
@Suite(.enabled(if: GPU.available, GPU.reason)) struct CleanOutputTests {
    /// One press drops every punch-in and returns to the calm look; the key flashes.
    @Test func cleanDropsAllEffects() {
        let engine = PerformanceEngineController()
        engine.setPunchInFX(.vhsGlitch, active: true)
        engine.setPunchInFX(.zoomPunch, active: true)
        engine.commitPresetEdit {
            $0.shaderParams.proceduralOpacity = 1
            $0.shaderParams.feedbackDecay = 0.9
            $0.shaderParams.masterDimmer = 0.7
        }
        engine.activeScenePad = 3

        engine.cleanOutput()

        #expect(engine.activePunchIns.isEmpty)
        #expect(engine.preset.shaderParams.proceduralOpacity == 0)
        #expect(engine.preset.shaderParams.feedbackDecay == MasterShaderParams().feedbackDecay)
        #expect(engine.preset.shaderParams.masterDimmer == 0.7, "the dimmer isn't an effect")
        #expect(engine.activeScenePad == nil)
        #expect(engine.isCleanFlashing)
    }
}
