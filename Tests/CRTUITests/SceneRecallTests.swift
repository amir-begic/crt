import CRTCore
@testable import CRTUI
import Testing

@MainActor
@Suite(.enabled(if: GPU.available, GPU.reason)) struct SceneRecallTests {
    /// Saving captures the look and its audio modulation; recalling restores them but never
    /// changes the master dimmer.
    @Test func recallRestoresTheLookButKeepsTheDimmer() {
        let engine = PerformanceEngineController()
        engine.commitPresetEdit {
            $0.shaderParams.crtIntensity = 0.9
            $0.shaderParams.proceduralKind = .bitcrush
            $0.modulationRoutes = [ModulationRoute(source: .kick, target: .zoomPunch, amount: 0.5)]
        }
        engine.captureCurrentScene(toPad: 6)
        #expect(engine.preset.scenes.first?.name == "scene 7")

        engine.commitPresetEdit {
            $0.shaderParams.crtIntensity = 0.1
            $0.shaderParams.proceduralKind = .sparkle
            $0.shaderParams.masterDimmer = 0.4
            $0.modulationRoutes = []
        }
        engine.recallScene(6)

        #expect(engine.preset.shaderParams.crtIntensity == 0.9)
        #expect(engine.preset.shaderParams.proceduralKind == .bitcrush)
        #expect(engine.preset.shaderParams.masterDimmer == 0.4, "a scene never changes the dimmer")
        #expect(engine.preset.modulationRoutes.count == 1)
        #expect(engine.activeScenePad == 6)

        // Replacing overwrites; clearing empties the pad.
        engine.commitPresetEdit { $0.shaderParams.crtIntensity = 0.3 }
        engine.captureCurrentScene(toPad: 6)
        #expect(engine.preset.scenes.filter { $0.padIndex == 6 }.map(\.shaderParams.crtIntensity) == [0.3])
        engine.clearScene(6)
        #expect(!engine.preset.scenes.contains { $0.padIndex == 6 })
        #expect(engine.activeScenePad == nil)
    }
}
