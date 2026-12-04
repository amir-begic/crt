import CRTCore
@testable import CRTUI
import Foundation
import Testing

@MainActor
@Suite(.enabled(if: GPU.available, GPU.reason)) struct SetSwitchTests {
    private func writeSet(_ name: String, crt: Float, sceneName: String, in dir: URL) throws -> String {
        var set = ShowPreset(name: name)
        set.shaderParams.crtIntensity = crt
        set.shaderParams.masterDimmer = 1
        var look = set.shaderParams
        look.crtIntensity = crt
        set.scenes = [SceneSnapshot(padIndex: 3, name: sceneName, shaderParams: look)]
        set.midiMappings = [MIDIMapping(kind: .noteOn, number: UInt8(crt * 100), action: .nextSet)]
        let url = dir.appendingPathComponent("\(name).crtset")
        try set.save(to: url)
        return url.path
    }

    /// Switching keeps the controller and dimmer, opens on the set's first scene, and brings back
    /// edits made during the show when switching back.
    @Test func switchingKeepsLiveControlsAndRemembersEdits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try writeSet("set a", crt: 0.2, sceneName: "a opener", in: dir)
        let b = try writeSet("set b", crt: 0.9, sceneName: "b opener", in: dir)

        let engine = PerformanceEngineController()
        defer { engine.removeSet(a); engine.removeSet(b) }
        engine.addSets(paths: [a, b])
        #expect(engine.currentSetPath == nil, "nothing is on screen until a set is loaded")

        engine.switchToSet(a, immediately: true)
        #expect(engine.currentSetPath == a && engine.pendingSetPath == nil)
        #expect(engine.preset.name == "set a")
        #expect(engine.activeScenePad == 3, "opens on its lowest scene")
        let firstMappings = engine.preset.midiMappings
        #expect(firstMappings.first?.number == 20, "the first set brings its own mappings")

        // An edit made during the show, and a dimmer pulled down.
        engine.captureCurrentScene(toPad: 8)
        engine.commitPresetEdit { $0.shaderParams.masterDimmer = 0.5 }

        engine.switchSet(by: 1)
        #expect(engine.pendingSetPath == b, "armed for the next bar")
        engine.switchToSet(b) // choosing the armed set again switches at once
        #expect(engine.currentSetPath == b && engine.preset.name == "set b")
        #expect(engine.preset.shaderParams.crtIntensity == 0.9)
        #expect(engine.preset.shaderParams.masterDimmer == 0.5, "the dimmer stays where it is")
        #expect(engine.preset.midiMappings == firstMappings, "the controller doesn't change mid-show")

        engine.switchSet(by: 1)
        engine.switchToSet(a)
        #expect(engine.currentSetPath == a)
        #expect(engine.preset.scenes.contains { $0.padIndex == 8 }, "edits from earlier in the show come back")

        // Choosing the set on screen cancels an armed switch.
        engine.switchSet(by: 1)
        #expect(engine.pendingSetPath == b)
        engine.switchToSet(a)
        #expect(engine.pendingSetPath == nil && engine.currentSetPath == a)
    }
}
