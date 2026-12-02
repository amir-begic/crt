@testable import CRTCore
import Foundation
import Testing

@Suite struct SceneLookTests {
    @Test func recallKeepsDimmerDeckMacrosAndAutoSwitch() {
        var scene = MasterShaderParams()
        scene.masterDimmer = 0.1
        scene.crossfader = 1
        scene.macroX = 0
        scene.autoEnergyReactivity = false
        scene.crtIntensity = 0.95
        scene.proceduralKind = .datamosh
        var current = MasterShaderParams()
        current.masterDimmer = 0.8
        current.macroX = 0.7
        let look = scene.sceneLook(keepingGlobalsFrom: current)
        #expect(look.masterDimmer == 0.8 && look.crossfader == 0 && look.macroX == 0.7)
        #expect(look.autoEnergyReactivity == true)
        #expect(look.crtIntensity == 0.95 && look.proceduralKind == .datamosh)
    }

    @Test func glideBlendsValuesAndSwitchesModesAtTheStart() {
        var from = MasterShaderParams()
        from.crtIntensity = 0
        from.proceduralOpacity = 0
        from.morphMode = .crossfade
        var to = MasterShaderParams()
        to.crtIntensity = 1
        to.proceduralOpacity = 0.8
        to.morphMode = .lumaWipe
        let start = from.gliding(to: to, t: 0)
        #expect(start.crtIntensity == 0 && start.morphMode == .lumaWipe)
        let half = from.gliding(to: to, t: 0.5)
        #expect(abs(half.crtIntensity - 0.5) < 1e-6 && abs(half.proceduralOpacity - 0.4) < 1e-6)
        #expect(from.gliding(to: to, t: 1) == to)

        let glide = SceneGlideState(from: from, startBeat: 10, lengthBeats: 4)
        #expect(glide.progress(at: 9) == 0)
        #expect(glide.progress(at: 12) == 0.5)
        #expect(glide.progress(at: 14) == 1)
        #expect(SceneGlideState(from: from, startBeat: 0, lengthBeats: 0).progress(at: 0) == 1)
        #expect(SceneGlide.cut.beats == 0 && SceneGlide.beat.beats == 1 && SceneGlide.bar.beats == 4)
    }

    /// "Off" stores opacity 1, so turning a source on or off must fade from/to 0, not pop.
    @Test func glideFadesTheSourceLayerInAndOut() {
        let off = MasterShaderParams()                       // sourceKind .none, sourceOpacity 1
        var on = MasterShaderParams()
        on.sourceKind = .acidTunnel
        on.sourceOpacity = 0.8
        on.sourceBlendMode = .screen

        let fadingIn = off.gliding(to: on, t: 0.5)
        #expect(fadingIn.sourceKind == .acidTunnel && abs(fadingIn.sourceOpacity - 0.4) < 1e-6)

        let fadingOut = on.gliding(to: off, t: 0.25)
        #expect(fadingOut.sourceKind == .acidTunnel && fadingOut.sourceBlendMode == .screen)
        #expect(abs(fadingOut.sourceOpacity - 0.6) < 1e-6)
        #expect(on.gliding(to: off, t: 1) == off)
    }

    @Test func glideBlendsThePaletteColors() {
        let from = MasterShaderParams()
        var to = MasterShaderParams()
        to.sourceColorA = PaletteColor(r: 0, g: 1, b: 0)
        let half = from.gliding(to: to, t: 0.5)
        #expect(abs(half.sourceColorA.g - (PaletteColor.plasmaOrange.g + 1) / 2) < 1e-6)
        #expect(abs(half.sourceColorA.r - PaletteColor.plasmaOrange.r / 2) < 1e-6)
        #expect(half.sourceColorB == .plasmaCyan)
    }

    @Test func scenesSaveRoutesAndOldScenesStillLoad() throws {
        // A scene saved before scenes held routes.
        let old = try JSONDecoder().decode(SceneSnapshot.self, from: JSONEncoder().encode(
            SceneSnapshot(padIndex: 2, name: "old", shaderParams: MasterShaderParams())))
        #expect(old.modulationRoutes == nil)
        let routes = [ModulationRoute(source: .kick, target: .zoomPunch, amount: 0.4)]
        let saved = SceneSnapshot(padIndex: 2, name: "new", clipPadIndex: 6, overlayPadIndex: 9,
                                  shaderParams: MasterShaderParams(), modulationRoutes: routes)
        let round = try JSONDecoder().decode(SceneSnapshot.self, from: JSONEncoder().encode(saved))
        #expect(round.modulationRoutes == routes)
        #expect(round.summary() == "clip 7 · layer . · sparkle")
        var withSource = saved
        withSource.shaderParams.sourceKind = .meltField
        #expect(withSource.summary() == "clip 7 · layer . · melt field · sparkle")

        let preset = try JSONDecoder().decode(ShowPreset.self, from: Data(#"{"name":"old"}"#.utf8))
        #expect(preset.sceneGlide == .beat)
        #expect(ShowPreset.keyCap(forPad: 11) == "ent")
    }
}
