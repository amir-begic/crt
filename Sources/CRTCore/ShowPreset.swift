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

    public init(
        id: UUID = UUID(),
        padIndex: Int,
        name: String,
        clipPadIndex: Int? = nil,
        overlayPadIndex: Int? = nil,
        shaderParams: MasterShaderParams = MasterShaderParams()
    ) {
        self.id = id
        self.padIndex = padIndex
        self.name = name
        self.clipPadIndex = clipPadIndex
        self.overlayPadIndex = overlayPadIndex
        self.shaderParams = shaderParams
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
    /// Audio interface used when the input is set to line-in; nil = the macOS default input.
    public var lineInDevice: InputDeviceRef? = nil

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

    /// Generates the default Teenage Engineering EP-133 K.O. II 4-group mapping:
    /// - Group A (Notes 36-47): Base Video Clips (Latch)
    /// - Group B (Notes 48-59): Overlays & Procedural Layers (Toggle)
    /// - Group C (Notes 60-71): Momentary Punch-In FX (Hold + Velocity)
    /// - Group D (Notes 72-83): Scenes & Transport Macros
    /// - FX Knobs (OS 2.5+): CC 12 -> Macro X, CC 13 -> Macro Y, CC 1 -> Crossfader
    public static func defaultKO2Mappings() -> [MIDIMapping] {
        var list: [MIDIMapping] = []

        for i in 0..<12 {
            list.append(MIDIMapping(
                channel: nil,
                kind: .noteOn,
                number: UInt8(36 + i),
                mode: .latch,
                action: .triggerClipPad(i)
            ))
        }
        for i in 0..<12 {
            list.append(MIDIMapping(
                channel: nil,
                kind: .noteOn,
                number: UInt8(48 + i),
                mode: .toggle,
                action: .toggleOverlayPad(i)
            ))
        }
        for pad in 0..<12 {
            list.append(MIDIMapping(
                channel: nil,
                kind: .noteOn,
                number: UInt8(60 + pad),
                mode: .momentary,
                action: .punchInPad(pad)
            ))
        }
        for i in 0..<8 {
            list.append(MIDIMapping(
                channel: nil,
                kind: .noteOn,
                number: UInt8(72 + i),
                mode: .latch,
                action: .recallScene(i)
            ))
        }

        // Utility transport pads on Group D (pads 8-11)
        list.append(MIDIMapping(channel: nil, kind: .noteOn, number: 80, mode: .momentary, action: .tapTempo))
        list.append(MIDIMapping(channel: nil, kind: .noteOn, number: 81, mode: .momentary, action: .nudgePhaseBackward))
        list.append(MIDIMapping(channel: nil, kind: .noteOn, number: 82, mode: .momentary, action: .nudgePhaseForward))
        list.append(MIDIMapping(channel: nil, kind: .noteOn, number: 83, mode: .toggle, action: .cycleMorphMode))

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
        lineInDevice = read(.lineInDevice, lineInDevice)
        if punchInPads.count != 12 {
            punchInPads = (0..<12).map { punchInFX(forPad: $0) }
        }
    }
}

// MARK: - Line-in device

/// A saved audio input device. Matched on load by UID (stable per device), then by name
/// (UIDs can change between macOS installs or interface firmware), then the default input.
public struct InputDeviceRef: Codable, Equatable, Hashable, Sendable {
    public var uid: String
    public var name: String

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}
