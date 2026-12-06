import CRTCore
import Foundation
import Testing

@Suite struct CRTCoreTests {
    @Test func tripleBufferPublishesLatestSnapshotWithoutLoss() {
        let buffer = TripleBuffer<Int>(initialValue: 0)
        #expect(buffer.read() == 0)

        buffer.publish(42)
        buffer.publish(99)
        #expect(buffer.read() == 99)
        // Reading again without new publish returns the latest front value
        #expect(buffer.read() == 99)
    }

    @Test func eventRingBufferDropsOldestWhenFull() {
        let ring = EventRingBuffer<Int>(capacity: 8)
        for i in 1...12 {
            ring.push(i)
        }
        var drained: [Int] = []
        ring.drain(into: &drained)
        #expect(drained == [5, 6, 7, 8, 9, 10, 11, 12])
    }

    @Test func onsetHistoryReturnsNewestFramesInOrder() {
        let history = OnsetHistory(capacity: 8)
        for i in 0..<12 {
            history.push(Float(i), frameTime: Double(i) * 0.01, frameRate: 100)
        }
        var out: [Float] = []
        let info = history.copyNewest(maxFrames: 5, into: &out)
        #expect(out == [7, 8, 9, 10, 11])
        #expect(info.count == 5)
        #expect(info.frameRate == 100)
        #expect(abs(info.newestFrameTime - 0.11) < 1e-9)

        history.reset()
        #expect(history.copyNewest(maxFrames: 5, into: &out).count == 0)
    }

    @Test func beatMathPlaybackRateAndQuantization() {
        // 140 BPM live track with 128 BPM video clip
        let rate = BeatMath.playbackRate(liveBPM: 140.0, clipNativeBPM: 128.0)
        #expect(abs(rate - 140.0 / 128.0) < 0.0001)

        // Clamped within 0.25x ... 4.0x
        #expect(BeatMath.playbackRate(liveBPM: 180.0, clipNativeBPM: 20.0) == 4.0)
        #expect(BeatMath.playbackRate(liveBPM: 30.0, clipNativeBPM: 200.0) == 0.25)

        // Quantization to next 1-bar (4 beats) boundary
        #expect(abs(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .oneBar) - 8.0) < 0.0001)
        #expect(abs(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .oneBeat) - 6.0) < 0.0001)
        #expect(abs(BeatMath.nextQuantizedBeat(currentBeat: 5.2, grid: .off) - 5.2) < 0.0001)
    }

    @Test func shaderEvaluationAppliesModulationAndPunchInBlackout() {
        var base = MasterShaderParams()
        base.crtIntensity = 0.2
        base.masterDimmer = 1.0

        var audio = AudioAnalysisSnapshot.zero
        audio.kickOnset = 1.0
        audio.dropImpulse = 1.0
        audio.section = .drop

        let routes = [
            ModulationRoute(source: .kickOnset, target: .crtIntensity, amount: 0.5)
        ]

        let boosted = base.evaluated(audio: audio, beat: .initial, routes: routes, activePunchIns: [.code: 0.8])
        #expect(abs(boosted.crtIntensity - 0.7) < 0.001)
        // Code is a full replacement; pad pressure sets the character size instead (0.8 -> size 11).
        #expect(abs(boosted.codeAmount - 1.0) < 0.001)
        #expect(boosted.codeCellScale == 11.0)

        // Blackout punch-in forces master dimmer to 0 regardless of modulation
        let blackout = base.evaluated(audio: audio, beat: .initial, routes: routes, activePunchIns: [.blackout: 1.0])
        #expect(abs(blackout.masterDimmer) < 0.0001)
    }

    @Test func sourceLayerDecodesFromOldPresetsAndRoundTrips() throws {
        // A look saved before the source layer existed: no source keys at all.
        let old = try JSONSerialization.data(withJSONObject: ["proceduralKind": 2, "proceduralOpacity": 0.5])
        let decoded = try JSONDecoder().decode(MasterShaderParams.self, from: old)
        #expect(decoded.sourceKind == .none && decoded.sourceOpacity == 1 && decoded.sourceBlendMode == .normal)
        #expect(decoded.sourceColorRange == 1)
        #expect(decoded.sourceColorA == .plasmaOrange && decoded.sourceColorB == .plasmaCyan)
        #expect(decoded.proceduralKind == .bitcrush)

        var layered = MasterShaderParams()
        layered.sourceKind = .acidTunnel
        layered.sourceOpacity = 0.7
        layered.sourceBlendMode = .screen
        layered.sourceColorRange = 0.3
        layered.sourceColorA = PaletteColor(r: 0.1, g: 0.9, b: 0.2)
        layered.proceduralKind = .bitcrush
        let again = try JSONDecoder().decode(MasterShaderParams.self, from: JSONEncoder().encode(layered))
        #expect(again == layered)
    }

    @Test func punchInPressureBehaviours() {
        // Code: six whole-pixel sizes up to 16 (≈ 20 characters across at 1080p).
        #expect(PunchInFXKind.codeCellScale(pressure: 0) == 1)
        #expect(PunchInFXKind.codeCellScale(pressure: 0.3) == 1)    // a light K.O. II press: finest
        #expect(PunchInFXKind.codeCellScale(pressure: 0.45) == 2)
        #expect(PunchInFXKind.codeCellScale(pressure: 0.99) == 16)
        #expect(PunchInFXKind.codeCellScale(pressure: 1) == 16)
        // Glyph: sizes 1...8, light presses finest.
        #expect(PunchInFXKind.glyphCellScale(pressure: 0.3) == 1)
        #expect(PunchInFXKind.glyphCellScale(pressure: 0.45) == 2)
        #expect(PunchInFXKind.glyphCellScale(pressure: 1) == 8)
        let glyph = MasterShaderParams().evaluated(audio: .zero, beat: .initial, routes: [], activePunchIns: [.glyph: 1])
        #expect(glyph.glyphAmount == 1 && glyph.glyphCellScale == 8)
        // Stutter: a hard press halves the slice.
        #expect(PunchInFXKind.beatStutterEighth.stutterDivision(pressure: 0.3) == 0.5)
        #expect(PunchInFXKind.beatStutterEighth.stutterDivision(pressure: 0.9) == 0.25)
        #expect(PunchInFXKind.beatStutterSixteenth.stutterDivision(pressure: 0.3) == 0.25)
        #expect(PunchInFXKind.beatStutterSixteenth.stutterDivision(pressure: 0.9) == 0.125)
        #expect(PunchInFXKind.code.stutterDivision(pressure: 1) == nil)
        // Tile: 2×2 ... 8×8. Slit-scan: 6 ... 47 frames. Type flash: 35% ... 95% of the width.
        #expect(PunchInFXKind.tileCount(pressure: 0) == 2)
        #expect(PunchInFXKind.tileCount(pressure: 1) == 8)
        #expect(PunchInFXKind.slitScanDepth(pressure: 0) == 6)
        #expect(PunchInFXKind.slitScanDepth(pressure: 1) == 47)
        #expect(abs(PunchInFXKind.typeFlashSize(pressure: 1) - 0.95) < 1e-6)
        let both = MasterShaderParams().evaluated(audio: .zero, beat: .initial, routes: [],
                                                  activePunchIns: [.tile: 0.5, .slitScan: 0.5, .typeFlash: 0.5])
        #expect(both.tileCount == 4 && both.slitScanDepth > 6 && both.typeFlashAmount == 1)
        #expect(MasterShaderParams().tileCount == 1 && MasterShaderParams().slitScanDepth == 0)
        // Every effect describes its pressure behaviour (shown in Settings).
        #expect(PunchInFXKind.allCases.allSatisfy { $0.pressureBehaviour.hasPrefix("pressure → ") })
    }

    /// Notes measured on a real K.O. II (02.12.2026): the device counts from the bottom row up.
    @Test func ko2PadNotesFollowTheDevice() throws {
        // CRT pad index -> key cap: 0...8 = "1"..."9", 9 = ".", 10 = "0", 11 = ENTER.
        let measuredGroupC: [String: UInt8] = [
            ".": 60, "0": 61, "ent": 62, "1": 63, "2": 64, "3": 65,
            "4": 66, "5": 67, "6": 68, "7": 69, "8": 70, "9": 71,
        ]
        let keyCaps = ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "ent"]
        let mappings = ShowPreset.defaultKO2Mappings()
        for (pad, cap) in keyCaps.enumerated() {
            let map = try #require(mappings.first { $0.action == .punchInPad(pad) })
            #expect(map.number == measuredGroupC[cap], "pad \(cap)")
            // Group A uses the same order (measured: 7 8 9 = 45 46 47, "." = 36).
            let clip = try #require(mappings.first { $0.action == .triggerClipPad(pad) })
            #expect(clip.number == measuredGroupC[cap]! - 24, "clip pad \(cap)")
        }
        // Group D, same order (measured: 9 = 83, "." = 72): "." autopilot, "0" clean, rest scenes.
        for (pad, cap) in keyCaps.enumerated() {
            let action: MIDIControlAction = pad == 9 ? .toggleAutopilot : pad == 10 ? .cleanOutput : .recallScene(pad)
            let map = try #require(mappings.first { $0.action == action })
            #expect(map.number == measuredGroupC[cap]! + 12, "group D pad \(cap)")
        }
        #expect(!mappings.contains { $0.action == .recallScene(9) || $0.action == .recallScene(10) })
        // Every note in each group is used at most once.
        let notes = mappings.filter { $0.kind == .noteOn }.map(\.number)
        #expect(Set(notes).count == notes.count)

        // Presets saved with the old order are moved on load; MIDI-learned notes stay put.
        var legacy = ShowPreset()
        legacy.midiMappings = [
            MIDIMapping(kind: .noteOn, number: 66, mode: .momentary, action: .punchInPad(6)),   // old "7"
            MIDIMapping(kind: .noteOn, number: 100, mode: .momentary, action: .punchInPad(0)),  // learned
            MIDIMapping(kind: .noteOn, number: 80, mode: .momentary, action: .tapTempo),          // old D "9"
        ]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        json.removeValue(forKey: "midiPadLayout")
        let loaded = try JSONDecoder().decode(ShowPreset.self, from: JSONSerialization.data(withJSONObject: json))
        // The old tap-tempo key becomes a scene; D "." is autopilot, "0" clean, 9 and ENT scenes.
        #expect(loaded.midiMappings.map(\.number) == [69, 100, 83, 72, 73, 74])
        #expect(loaded.midiMappings.dropFirst(2).map(\.action)
                == [.recallScene(8), .toggleAutopilot, .cleanOutput, .recallScene(11)])
        #expect(!loaded.midiMappings.contains { $0.action == .tapTempo })
        #expect(loaded.midiPadLayout == ShowPreset.currentMIDIPadLayout)

        // A preset saved with the new layout is not migrated a second time.
        let again = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(loaded))
        #expect(again.midiMappings.map(\.number) == [69, 100, 83, 72, 73, 74])

        // Layout 2 presets (all of Group D scenes): the default "." and "0" scenes become
        // autopilot and clean; a key the user re-learned to something else stays as it is.
        var layout2 = ShowPreset()
        layout2.midiMappings = [
            MIDIMapping(kind: .noteOn, number: 72, mode: .latch, action: .recallScene(9)),
            MIDIMapping(kind: .noteOn, number: 73, mode: .latch, action: .recallScene(10)),
        ]
        layout2.midiPadLayout = 2
        let upgraded = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(layout2))
        #expect(upgraded.midiMappings.map(\.action) == [.toggleAutopilot, .cleanOutput])
        #expect(upgraded.midiMappings[0].mode == .toggle)
        layout2.midiMappings = [MIDIMapping(kind: .noteOn, number: 72, mode: .latch, action: .recallScene(3))]
        let learned = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(layout2))
        #expect(learned.midiMappings.map(\.action) == [.recallScene(3)])

        // Layout 3 (autopilot already on "."): only "0" becomes clean.
        var layout3 = ShowPreset()
        layout3.midiMappings = [
            MIDIMapping(kind: .noteOn, number: 72, mode: .toggle, action: .toggleAutopilot),
            MIDIMapping(kind: .noteOn, number: 73, mode: .latch, action: .recallScene(10)),
            MIDIMapping(kind: .noteOn, number: 74, mode: .latch, action: .recallScene(11)),
        ]
        layout3.midiPadLayout = 3
        let layout4 = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(layout3))
        #expect(layout4.midiMappings.map(\.action) == [.toggleAutopilot, .cleanOutput, .recallScene(11)])
    }

    /// The clean key's look: no generator, no overlay, default FX; keeps deck, morph, dimmer.
    @Test func cleanedLookKeepsTheDeckAndDropsTheEffects() {
        var busy = MasterShaderParams()
        busy.crossfader = 1
        busy.morphMode = .lumaWipe
        busy.masterDimmer = 0.6
        busy.proceduralKind = .datamosh
        busy.proceduralOpacity = 1
        busy.sourceKind = .meltField
        busy.sourceBlendMode = .difference
        busy.sourceColorRange = 0.2
        busy.sourceColorB = PaletteColor(r: 1, g: 0, b: 1)
        busy.overlayOpacity = 0.9
        busy.feedbackDecay = 0.9
        busy.crtIntensity = 1
        busy.glitchAmount = 0.8
        busy.liquidWarp = 0.7
        let clean = busy.cleaned()
        #expect(clean.crossfader == 1 && clean.morphMode == .lumaWipe && clean.masterDimmer == 0.6)
        #expect(clean.proceduralKind == .datamosh && clean.proceduralOpacity == 0)
        #expect(clean.sourceKind == .meltField && clean.sourceBlendMode == .difference && clean.sourceOpacity == 0)
        #expect(clean.sourceColorRange == 0.2 && clean.sourceColorB == PaletteColor(r: 1, g: 0, b: 1))
        #expect(clean.overlayOpacity == 0)
        let defaults = MasterShaderParams()
        #expect(clean.feedbackDecay == defaults.feedbackDecay && clean.crtIntensity == defaults.crtIntensity)
        #expect(clean.glitchAmount == 0 && clean.liquidWarp == defaults.liquidWarp)
    }

    @Test func showPresetJSONRoundTrip() throws {
        var preset = ShowPreset(name: "Warehouse Peak Set")
        preset.clipSlots = [
            MediaSlot(padIndex: 0, displayName: "Tunnel Loop", sourcePath: "/tmp/tunnel.mov", nativeBPM: 132.0)
        ]

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_set.\(ShowPreset.fileExtension)")
        try preset.save(to: tmpURL)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        // Presets saved before TYPE FLASH existed still load, with the default words.
        let legacy = try JSONDecoder().decode(ShowPreset.self, from: Data(#"{"name":"old set"}"#.utf8))
        #expect(legacy.name == "old set" && legacy.typeFlashWords == ShowPreset.defaultTypeFlashWords)

        let loaded = try ShowPreset.load(from: tmpURL)
        #expect(loaded.name == preset.name)
        #expect(loaded.clipSlots.count == 1)
        #expect(loaded.clipSlots.first?.displayName == "Tunnel Loop")
        #expect(!loaded.midiMappings.isEmpty)
    }
}

@Suite struct CameraSlotTests {
    @Test func cameraSlotRoundTripsAndOldSlotsStayFiles() throws {
        let camera = MediaSlot.camera(deviceID: "0x1234-cam", name: "FaceTime HD Camera", padIndex: 5)
        let decoded = try JSONDecoder().decode(MediaSlot.self, from: JSONEncoder().encode(camera))
        #expect(decoded == camera)
        #expect(decoded.isCamera)
        #expect(decoded.nativeBPM == nil)

        // Slots saved before cameras existed have no cameraDeviceID and stay clip files.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            MediaSlot(padIndex: 0, displayName: "clip", sourcePath: "/a.mov"))) as! [String: Any]
        json.removeValue(forKey: "cameraDeviceID")
        let old = try JSONDecoder().decode(MediaSlot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!old.isCamera)
    }
}
