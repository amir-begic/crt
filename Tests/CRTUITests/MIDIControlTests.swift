import CRTCore
@testable import CRTMedia
@testable import CRTMIDI
@testable import CRTUI
import Foundation
import Testing

/// MIDI-learned controls as the render thread handles them.
@MainActor
@Suite(.serialized, .enabled(if: GPU.available, GPU.reason)) struct MIDIControlTests {
    init() {
        CameraFeed.makeFeed = { CameraFeed(deviceID: $0, startsCapture: false) }
    }

    private func event(_ kind: MIDIMessageKind, _ number: UInt8, _ value: Float) -> RawMIDIEvent {
        RawMIDIEvent(id: 0, timestamp: ProcessInfo.processInfo.systemUptime, sourceName: "test",
                     channel: 0, kind: kind, number: number, value: value)
    }

    private func engine(_ mappings: [MIDIMapping]) -> PerformanceEngineController {
        let engine = PerformanceEngineController()
        engine.commitPresetEdit {
            $0.midiMappings = mappings
            $0.quantizeGrid = .off
        }
        return engine
    }

    /// A knob on the controller changes the preset itself, so the next edit in the Control
    /// Deck doesn't turn it back and the value is saved with the set.
    @Test func knobValuesBecomePartOfThePreset() {
        let engine = engine([
            MIDIMapping(kind: .controlChange, number: 20, action: .macroX),
            MIDIMapping(kind: .controlChange, number: 21, action: .masterDimmer),
        ])
        engine.processMIDIEventOnRenderThread(event(.controlChange, 20, 0.7))
        engine.processMIDIEventOnRenderThread(event(.controlChange, 21, 0.4))
        // An unrelated edit before the UI has picked the knobs up.
        engine.commitPresetEdit { $0.shaderParams.feedbackDecay = 0.5 }
        engine.refreshUISnapshot()

        #expect(engine.preset.shaderParams.macroX == 0.7)
        #expect(engine.preset.shaderParams.crtIntensity == 0.7)
        #expect(engine.preset.shaderParams.masterDimmer == 0.4)
        #expect(engine.preset.shaderParams.feedbackDecay == 0.5)

        engine.commitPresetEdit { $0.shaderParams.feedbackDecay = 0.6 }
        engine.refreshUISnapshot()
        #expect(engine.preset.shaderParams.macroX == 0.7, "a later edit keeps the knob's value")
    }

    /// A punch-in learned to a CC button is held while the control is up and released at zero.
    @Test func ccPunchInReleasesAtZero() {
        let engine = engine([
            MIDIMapping(kind: .controlChange, number: 30, action: .punchInFX(.vhsGlitch)),
            MIDIMapping(kind: .controlChange, number: 31, action: .punchInPad(2)),
        ])
        engine.processMIDIEventOnRenderThread(event(.controlChange, 30, 1))
        engine.processMIDIEventOnRenderThread(event(.controlChange, 31, 1))
        engine.refreshUISnapshot()
        #expect(engine.activePunchIns[.vhsGlitch] != nil)
        #expect(engine.activePunchIns.count == 2)

        engine.processMIDIEventOnRenderThread(event(.controlChange, 30, 0))
        engine.processMIDIEventOnRenderThread(event(.controlChange, 31, 0))
        engine.refreshUISnapshot()
        #expect(engine.activePunchIns.isEmpty)
    }

    /// A one-shot action on a knob fires once per upward crossing of the middle, not once for
    /// every value the knob sends on the way.
    @Test func oneShotActionsFireOncePerCrossing() async throws {
        let engine = engine([MIDIMapping(kind: .controlChange, number: 40, action: .toggleAutoReactivity)])
        let before = engine.preset.shaderParams.autoEnergyReactivity
        for value: Float in [0.2, 0.6, 0.8, 1.0] {
            engine.processMIDIEventOnRenderThread(event(.controlChange, 40, value))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.preset.shaderParams.autoEnergyReactivity != before, "one crossing, one toggle")

        for value: Float in [0.7, 0.3, 0.1] {
            engine.processMIDIEventOnRenderThread(event(.controlChange, 40, value))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.preset.shaderParams.autoEnergyReactivity != before, "coming back down fires nothing")

        engine.processMIDIEventOnRenderThread(event(.controlChange, 40, 0.9))
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.preset.shaderParams.autoEnergyReactivity == before, "the next crossing fires again")
    }

    /// A pad with nothing on it, or whose file is gone, leaves the playing clip on screen.
    @Test func aPadWithNothingToPlayLeavesThePictureAlone() {
        let engine = engine([])
        defer { engine.stopEngine() }
        engine.commitPresetEdit {
            $0.clipSlots = [
                .camera(deviceID: "midi-test-cam", name: "Cam", padIndex: 0),
                MediaSlot(padIndex: 3, displayName: "gone", sourcePath: "/nonexistent/clip.mov"),
            ]
        }
        engine.executeClipSwitch(toPadIndex: 0)
        engine.refreshUISnapshot()
        #expect(engine.activeClipPad == 0)

        engine.executeClipSwitch(toPadIndex: 7)
        engine.executeClipSwitch(toPadIndex: 3)
        engine.refreshUISnapshot()
        #expect(engine.activeClipPad == 0)
    }

    /// A clip whose conversion finishes after the show moved to another set goes to the set
    /// it was imported into, not the one on screen.
    @Test func aFinishedImportGoesToTheSetItWasStartedIn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ["a", "b"].map { name -> String in
            let url = dir.appendingPathComponent("\(name).crtset")
            try ShowPreset(name: name).save(to: url)
            return url.path
        }
        let engine = PerformanceEngineController()
        defer { paths.forEach(engine.removeSet) }
        engine.addSets(paths: paths)
        engine.switchToSet(paths[0], immediately: true)
        engine.switchToSet(paths[1], immediately: true)

        let slot = MediaSlot(padIndex: 4, displayName: "late", sourcePath: "/nonexistent/late.mov")
        _ = engine.finishImport(slot, group: .a, intoSet: paths[0])
        #expect(!engine.preset.clipSlots.contains { $0.id == slot.id }, "not in the set on screen")

        engine.switchToSet(paths[0], immediately: true)
        #expect(engine.preset.clipSlots.contains { $0.id == slot.id }, "on its pad in the set it was meant for")

        // The usual case: the set didn't change.
        let here = MediaSlot(padIndex: 5, displayName: "here", sourcePath: "/nonexistent/here.mov")
        _ = engine.finishImport(here, group: .b, intoSet: paths[0])
        #expect(engine.preset.overlaySlots.contains { $0.id == here.id })
    }
}
