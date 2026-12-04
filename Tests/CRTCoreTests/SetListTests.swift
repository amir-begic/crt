@testable import CRTCore
import Foundation
import Testing

@Suite struct SetListTests {
    @Test func addKeepsOrderWithoutDuplicatesAndStepsWrapAround() {
        var list = SetList()
        list.add(["/a.crtset", "/b.crtset"])
        list.add(["/b.crtset", "/c.crtset"])
        #expect(list.paths == ["/a.crtset", "/b.crtset", "/c.crtset"])

        #expect(list.neighbour(of: "/b.crtset", offset: 1) == "/c.crtset")
        #expect(list.neighbour(of: "/c.crtset", offset: 1) == "/a.crtset", "next wraps to the first")
        #expect(list.neighbour(of: "/a.crtset", offset: -1) == "/c.crtset", "previous wraps to the last")
        #expect(list.neighbour(of: nil, offset: 1) == "/a.crtset")
        #expect(list.neighbour(of: "/gone.crtset", offset: -1) == "/c.crtset")
        #expect(SetList().neighbour(of: nil, offset: 1) == nil)

        list.remove("/b.crtset")
        #expect(list.paths == ["/a.crtset", "/c.crtset"])
        #expect(SetList.displayName(of: "/shows/Bon Ajvar.crtset") == "Bon Ajvar")
    }

    /// A set switch never changes what's under the performer's hands: dimmer, deck, macros,
    /// autopilot on/off and (after the first set) the MIDI mappings.
    @Test func handingOverKeepsTheLiveControls() {
        var live = ShowPreset(name: "live")
        live.shaderParams.masterDimmer = 0.4
        live.shaderParams.macroX = 0.9
        live.autopilot.enabled = true
        live.midiMappings = [MIDIMapping(kind: .noteOn, number: 99, action: .nextSet)]

        var incoming = ShowPreset(name: "next")
        incoming.shaderParams.masterDimmer = 1
        incoming.shaderParams.crtIntensity = 0.95
        incoming.autopilot.enabled = false
        incoming.typeFlashWords = ["ajmo"]

        let next = live.handingOver(to: incoming, keepingMIDI: true)
        #expect(next.name == "next" && next.typeFlashWords == ["ajmo"])
        #expect(next.shaderParams.crtIntensity == 0.95)
        #expect(next.shaderParams.masterDimmer == 0.4 && next.shaderParams.macroX == 0.9)
        #expect(next.autopilot.enabled)
        #expect(next.midiMappings == live.midiMappings)

        let first = live.handingOver(to: incoming, keepingMIDI: false)
        #expect(first.midiMappings == incoming.midiMappings, "the show's first set brings its own mappings")
    }

    @Test func aSetOpensWithItsLowestSceneElseItsFirstClip() {
        let clips = [3, 1, 7].map { MediaSlot(padIndex: $0, displayName: "c\($0)", sourcePath: "/c\($0).mov") }
        var set = ShowPreset(clipSlots: clips)
        #expect(set.openingScene == nil && set.openingClipPad == 1)

        set.scenes = [SceneSnapshot(padIndex: 5, name: "b", clipPadIndex: 7),
                      SceneSnapshot(padIndex: 2, name: "a", clipPadIndex: 3, overlayPadIndex: 4)]
        #expect(set.openingScene?.name == "a" && set.openingClipPad == 3)

        set.scenes = [SceneSnapshot(padIndex: 0, name: "look only")]
        #expect(set.openingClipPad == 1, "a scene without a clip keeps the first clip")
    }

    @Test func setActionsRoundTripThroughJSON() throws {
        let mappings = [MIDIMapping(kind: .noteOn, number: 83, mode: .toggle, action: .nextSet),
                        MIDIMapping(kind: .controlChange, number: 20, action: .previousSet)]
        let data = try JSONEncoder().encode(mappings)
        #expect(try JSONDecoder().decode([MIDIMapping].self, from: data) == mappings)
    }
}
