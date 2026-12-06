import Foundation

/// The four 12-pad performance banks on the Teenage Engineering EP-133 K.O. II.
public enum KO2Group: String, Codable, CaseIterable, Sendable {
    case a = "A"
    case b = "B"
    case c = "C"
    case d = "D"

    public var defaultChannel: UInt8 {
        switch self {
        case .a: return 0 // MIDI Channel 1 (0-indexed)
        case .b: return 1 // MIDI Channel 2
        case .c: return 2 // MIDI Channel 3
        case .d: return 3 // MIDI Channel 4
        }
    }

    public var defaultRoleTitle: String {
        switch self {
        case .a: return "CLIPS"
        case .b: return "OVERLAYS"
        case .c: return "PUNCH-IN FX"
        case .d: return "SCENES"
        }
    }
}

/// How a physical K.O. II pad behaves when pressed/released.
public enum PadTriggerMode: String, Codable, CaseIterable, Sendable {
    case latch     // Stays active until another pad in the bank is hit (Group A clips)
    case toggle    // Toggles on/off per press (Group B overlays)
    case momentary // Active only while held down, scaled by velocity/pressure (Group C Punch-In FX)
}

/// Optimized local video/image clip entry stored in a show bank.
public struct MediaSlot: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var padIndex: Int              // 0 ... 11 matching K.O. II 3x4 grid
    public var displayName: String
    public var sourcePath: String
    public var cachedProResPath: String?
    public var hasAlpha: Bool
    public var nativeBPM: Double?         // nil = free-run; set e.g. 128.0 for BPM-locked speed
    public var loopBars: Int?
    public var frameRate: Double
    public var durationSeconds: Double
    public var thumbnailPath: String?
    /// Set for a live camera instead of a file: the capture device's `uniqueID`. The paths are
    /// then empty and the BPM, loop and duration fields don't apply.
    public var cameraDeviceID: String?
    /// Mirror and zoom of a camera slot; nil = as it comes (sets saved before this existed).
    public var cameraFraming: CameraFraming?

    public var isCamera: Bool { cameraDeviceID != nil }
    /// The framing a camera slot is shown with.
    public var framing: CameraFraming { cameraFraming ?? CameraFraming() }

    /// A pad that shows a live camera.
    public static func camera(deviceID: String, name: String, padIndex: Int) -> MediaSlot {
        var slot = MediaSlot(padIndex: padIndex, displayName: name, sourcePath: "",
                             nativeBPM: nil, loopBars: nil, frameRate: 30, durationSeconds: 0)
        slot.cameraDeviceID = deviceID
        return slot
    }

    public init(
        id: UUID = UUID(),
        padIndex: Int,
        displayName: String,
        sourcePath: String,
        cachedProResPath: String? = nil,
        hasAlpha: Bool = false,
        nativeBPM: Double? = 128.0,
        loopBars: Int? = 4,
        frameRate: Double = 60.0,
        durationSeconds: Double = 8.0,
        thumbnailPath: String? = nil
    ) {
        self.id = id
        self.padIndex = padIndex
        self.displayName = displayName
        self.sourcePath = sourcePath
        self.cachedProResPath = cachedProResPath
        self.hasAlpha = hasAlpha
        self.nativeBPM = nativeBPM
        self.loopBars = loopBars
        self.frameRate = frameRate
        self.durationSeconds = durationSeconds
        self.thumbnailPath = thumbnailPath
    }
}

/// Incoming MIDI message type captured by CoreMIDI & MIDI Learn.
public enum MIDIMessageKind: String, Codable, Equatable, Sendable {
    case noteOn
    case noteOff
    case controlChange
    case polyAftertouch
    case channelAftertouch
    case pitchBend
}

/// Action bound to a MIDI message via default K.O. II mapping or MIDI Learn.
public enum MIDIControlAction: Codable, Equatable, Hashable, Sendable {
    case triggerClipPad(Int)           // 0...11
    case toggleOverlayPad(Int)         // 0...11
    case punchInFX(PunchInFXKind)      // Momentary hold FX (a fixed effect)
    case punchInPad(Int)               // Momentary hold of Group C pad 0...11, whichever effect is assigned
    case recallScene(Int)              // 0...11
    case crossfader
    case macroX
    case macroY
    case masterDimmer
    case tapTempo
    case nudgePhaseForward
    case nudgePhaseBackward
    case cycleMorphMode
    case toggleAutoReactivity
    /// Autopilot on/off. A note toggles it; a CC sets it (on at 64 and above).
    case toggleAutopilot
    /// Drop all FX and go back to a clean picture (the clip keeps playing).
    case cleanOutput
    /// Switch to the next / previous set in the set list (on the next bar). A note fires it; a
    /// CC fires each time it crosses the middle upwards.
    case nextSet
    case previousSet
    /// Start / stop recording the output and the set audio. A note toggles it; a CC toggles it
    /// each time it crosses the middle upwards.
    case toggleRecording
}

/// Single persisted MIDI Learn binding.
public struct MIDIMapping: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var channel: UInt8?          // nil = omni (match any MIDI channel)
    public var kind: MIDIMessageKind
    public var number: UInt8            // Note number or CC number
    public var mode: PadTriggerMode
    public var action: MIDIControlAction

    public init(
        id: UUID = UUID(),
        channel: UInt8? = nil,
        kind: MIDIMessageKind,
        number: UInt8,
        mode: PadTriggerMode = .latch,
        action: MIDIControlAction
    ) {
        self.id = id
        self.channel = channel
        self.kind = kind
        self.number = number
        self.mode = mode
        self.action = action
    }
}

/// Curated live scene snapshot (Group D instant recall).
public struct SceneSnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var padIndex: Int
    public var name: String
    public var clipPadIndex: Int?
    public var overlayPadIndex: Int?
    public var shaderParams: MasterShaderParams
    /// How the look reacts to the music (audio modulation routes). nil for scenes saved before
    /// scenes held them: recalling those keeps the current routes.
    public var modulationRoutes: [ModulationRoute]?

    public init(
        id: UUID = UUID(),
        padIndex: Int,
        name: String,
        clipPadIndex: Int? = nil,
        overlayPadIndex: Int? = nil,
        shaderParams: MasterShaderParams = MasterShaderParams(),
        modulationRoutes: [ModulationRoute]? = nil
    ) {
        self.id = id
        self.padIndex = padIndex
        self.name = name
        self.clipPadIndex = clipPadIndex
        self.overlayPadIndex = overlayPadIndex
        self.shaderParams = shaderParams
        self.modulationRoutes = modulationRoutes
    }
}

/// Complete saveable gig preset (`.crtset` JSON file) containing clips, overlays,
/// shader baseline, modulation matrix, and EP-133 K.O. II MIDI Learn mappings.
public struct ShowPreset: Identifiable, Codable, Equatable, Sendable {
    public static let fileExtension = "crtset"

    public var id: UUID
    public var name: String
    public var updatedAt: Date
    public var quantizeGrid: QuantizeGrid
    public var clipSlots: [MediaSlot]
    public var overlaySlots: [MediaSlot]
    public var scenes: [SceneSnapshot]
    public var shaderParams: MasterShaderParams
    public var modulationRoutes: [ModulationRoute]
    public var midiMappings: [MIDIMapping]
    /// Which punch-in effect each Group C pad (0...11) triggers. Swappable in Settings.
    public var punchInPads: [PunchInFXKind]
    /// Words for the TYPE FLASH punch-in, shown one per beat. Edited in Settings.
    public var typeFlashWords: [String] = ShowPreset.defaultTypeFlashWords
    /// Autopilot for punch-ins: on/off, how often, and which effects it may use.
    public var autopilot = AutopilotSettings()
    /// How scene recalls move to the new look.
    public var sceneGlide: SceneGlide = .beat
    /// Pad-to-note layout the default K.O. II mappings were written with. Presets saved before
    /// the field existed used layout 1 (wrong pad order, transport keys on Group D) and are
    /// migrated on load.
    public var midiPadLayout: Int = ShowPreset.currentMIDIPadLayout
    /// The camera the source layer shows when its generator is "camera" (`padIndex` is unused).
    public var sourceCamera: MediaSlot?
    public static let currentMIDIPadLayout = 4
    public static let defaultTypeFlashWords = ["crt", "louder", "again"]

    public init(
        id: UUID = UUID(),
        name: String = "Default Club Set",
        updatedAt: Date = Date(),
        quantizeGrid: QuantizeGrid = .oneBeat,
        clipSlots: [MediaSlot] = [],
        overlaySlots: [MediaSlot] = [],
        scenes: [SceneSnapshot] = [],
        shaderParams: MasterShaderParams = MasterShaderParams(),
        modulationRoutes: [ModulationRoute] = MasterShaderParams.defaultRoutes,
        midiMappings: [MIDIMapping] = ShowPreset.defaultKO2Mappings(),
        punchInPads: [PunchInFXKind] = PunchInFXKind.defaultPadLayout
    ) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.quantizeGrid = quantizeGrid
        self.clipSlots = clipSlots
        self.overlaySlots = overlaySlots
        self.scenes = scenes
        self.shaderParams = shaderParams
        self.modulationRoutes = modulationRoutes
        self.midiMappings = midiMappings
        self.punchInPads = punchInPads
    }

    /// The effect assigned to a Group C pad, falling back to the default layout.
    public func punchInFX(forPad pad: Int) -> PunchInFXKind {
        if punchInPads.indices.contains(pad) { return punchInPads[pad] }
        let defaults = PunchInFXKind.defaultPadLayout
        return defaults[((pad % defaults.count) + defaults.count) % defaults.count]
    }

    /// MIDI note a K.O. II pad sends, for a group's base note (A 36, B 48, C 60, D 72).
    ///
    /// CRT pad indices follow the key caps: 0...8 = keys 1...9, 9 = ".", 10 = "0", 11 = ENTER.
    /// The K.O. II numbers its notes from the bottom row up instead: "." "0" ENTER = base + 0...2,
    /// then 1 2 3 = base + 3...5, 4 5 6 = base + 6...8, 7 8 9 = base + 9...11 (measured on the
    /// device, 02.12.2026).
    public static func ko2Note(base: Int, padIndex: Int) -> UInt8 {
        UInt8(base + (padIndex + 3) % 12)
    }

    /// Generates the default Teenage Engineering EP-133 K.O. II 4-group mapping:
    /// - Group A (Notes 36-47): Base Video Clips (Latch)
    /// - Group B (Notes 48-59): Overlays & Procedural Layers (Toggle)
    /// - Group C (Notes 60-71): Momentary Punch-In FX (Hold + Velocity)
    /// - Group D (Notes 72-83): Scenes 1-12
    /// - FX Knobs (OS 2.5+): CC 12 -> Macro X, CC 13 -> Macro Y, CC 1 -> Crossfader
    /// Pads are placed with `ko2Note(base:padIndex:)`, so pad index n is always the key cap
    /// CRT shows for n.
    public static func defaultKO2Mappings() -> [MIDIMapping] {
        defaultKO2PadMappings(note: ko2Note) + defaultKO2CCMappings()
    }

    private static func defaultKO2PadMappings(note: (Int, Int) -> UInt8) -> [MIDIMapping] {
        var list: [MIDIMapping] = []
        for i in 0..<12 {
            list.append(MIDIMapping(kind: .noteOn, number: note(36, i), mode: .latch, action: .triggerClipPad(i)))
        }
        for i in 0..<12 {
            list.append(MIDIMapping(kind: .noteOn, number: note(48, i), mode: .toggle, action: .toggleOverlayPad(i)))
        }
        for pad in 0..<12 {
            list.append(MIDIMapping(kind: .noteOn, number: note(60, pad), mode: .momentary, action: .punchInPad(pad)))
        }
        for i in 0..<12 {
            if let action = groupDActionPads[i] {
                list.append(MIDIMapping(kind: .noteOn, number: note(72, i), mode: .toggle, action: action))
            } else {
                list.append(MIDIMapping(kind: .noteOn, number: note(72, i), mode: .latch, action: .recallScene(i)))
            }
        }
        return list
    }

    /// Group D keys that run a control instead of holding a scene: "." (pad 9) = autopilot,
    /// "0" (pad 10) = clean. ENTER (pad 11) is reserved for a further control and stays a
    /// scene until then.
    public static let groupDActionPads: [Int: MIDIControlAction] = [9: .toggleAutopilot, 10: .cleanOutput]

    /// Moves Group D control keys onto pads older layouts had as scenes (layout 3: autopilot
    /// on "."; layout 4: clean on "0"). Only a mapping that still has its default (that scene
    /// on that key's note) changes, and only if the control isn't mapped elsewhere already.
    static func migrateGroupDActionPads(_ mappings: [MIDIMapping]) -> [MIDIMapping] {
        var migrated = mappings
        for (pad, action) in groupDActionPads {
            let note = ko2Note(base: 72, padIndex: pad)
            guard !migrated.contains(where: { $0.action == action }),
                  let index = migrated.firstIndex(where: {
                      $0.kind == .noteOn && $0.number == note && $0.action == .recallScene(pad)
                  })
            else { continue }
            migrated[index].action = action
            migrated[index].mode = .toggle
        }
        return migrated
    }

    /// Layout 1 mapped Group D keys 9 . 0 ENTER (notes 80-83) to tap tempo, phase nudge and
    /// morph cycling. Since layout 2 all 12 Group D keys are scenes.
    private static let legacyTransportPads: [(note: UInt8, action: MIDIControlAction)] = [
        (80, .tapTempo), (81, .nudgePhaseBackward), (82, .nudgePhaseForward), (83, .cycleMorphMode),
    ]

    /// Moves default pad mappings saved with layout 1 (note = base + pad index, which put
    /// key 7 on "." and so on) to the real K.O. II note order. Only mappings that still hold
    /// their old default note change; MIDI-learned notes are left alone.
    /// Default Group D transport mappings become scenes 9-12, unless that scene already has
    /// a mapping of its own.
    static func migrateLayout1PadMappings(_ mappings: [MIDIMapping]) -> [MIDIMapping] {
        let legacy = defaultKO2PadMappings { base, pad in UInt8(base + pad) }
        let current = defaultKO2PadMappings(note: ko2Note)
        var noteFix: [MIDIControlAction: (old: UInt8, new: UInt8)] = [:]
        for (o, n) in zip(legacy, current) { noteFix[o.action] = (o.number, n.number) }
        let transportNotes = Set(legacyTransportPads.map(\.note))
        let transportActions = legacyTransportPads.map(\.action)
        var migrated: [MIDIMapping] = mappings.compactMap { map in
            if map.kind == .noteOn, transportNotes.contains(map.number), transportActions.contains(map.action) {
                return nil
            }
            guard map.kind == .noteOn, let fix = noteFix[map.action], map.number == fix.old else { return map }
            var moved = map
            moved.number = fix.new
            return moved
        }
        for scene in 8..<12 where !migrated.contains(where: { $0.action == .recallScene(scene) }) {
            migrated.append(MIDIMapping(kind: .noteOn, number: ko2Note(base: 72, padIndex: scene),
                                        mode: .latch, action: .recallScene(scene)))
        }
        return migrated
    }

    private static func defaultKO2CCMappings() -> [MIDIMapping] {
        var list: [MIDIMapping] = []
        // Continuous CCs (K.O. II OS 2.5+ FX knobs & mod wheel / learnable fader)
        list.append(MIDIMapping(channel: nil, kind: .controlChange, number: 12, mode: .latch, action: .macroX))
        list.append(MIDIMapping(channel: nil, kind: .controlChange, number: 13, mode: .latch, action: .macroY))
        list.append(MIDIMapping(channel: nil, kind: .controlChange, number: 1, mode: .latch, action: .crossfader))

        return list
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> ShowPreset {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ShowPreset.self, from: data)
    }
}

// MARK: - Tolerant preset decoding

extension ShowPreset {
    /// Decodes key by key with defaults, so presets saved before a field existed (e.g.
    /// `punchInPads`) still open.
    public init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        id = read(.id, id)
        name = read(.name, name)
        updatedAt = read(.updatedAt, updatedAt)
        quantizeGrid = read(.quantizeGrid, quantizeGrid)
        clipSlots = read(.clipSlots, clipSlots)
        overlaySlots = read(.overlaySlots, overlaySlots)
        scenes = read(.scenes, scenes)
        shaderParams = read(.shaderParams, shaderParams)
        modulationRoutes = read(.modulationRoutes, modulationRoutes)
        midiMappings = read(.midiMappings, midiMappings)
        punchInPads = read(.punchInPads, punchInPads)
        typeFlashWords = read(.typeFlashWords, typeFlashWords)
        autopilot = read(.autopilot, autopilot)
        sceneGlide = read(.sceneGlide, sceneGlide)
        sourceCamera = read(.sourceCamera, sourceCamera)
        midiPadLayout = read(.midiPadLayout, 1)
        if midiPadLayout < 2 {
            midiMappings = Self.migrateLayout1PadMappings(midiMappings)
        }
        if midiPadLayout < 4 {
            midiMappings = Self.migrateGroupDActionPads(midiMappings)
        }
        midiPadLayout = Self.currentMIDIPadLayout
        if punchInPads.count != 12 {
            punchInPads = (0..<12).map { punchInFX(forPad: $0) }
        }
    }
}
