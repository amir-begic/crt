import Foundation

/// Video-to-video deck transition & morph algorithms executed on the GPU.
public enum MorphTransitionMode: Int32, Codable, CaseIterable, Sendable {
    case crossfade     = 0
    case lumaWipe      = 1
    case liquidMelt    = 2
    case feedbackSmear = 3

    public var displayName: String {
        switch self {
        case .crossfade:     return "Crossfade"
        case .lumaWipe:      return "Luma Wipe"
        case .liquidMelt:    return "Liquid Melt"
        case .feedbackSmear: return "Feedback Smear"
        }
    }
}

/// GPU blend modes for compositing ProRes 4444 overlays and procedural layers.
public enum OverlayBlendMode: Int32, Codable, CaseIterable, Sendable {
    case normal     = 0
    case add        = 1
    case screen     = 2
    case multiply   = 3
    case difference = 4
    case exclusion  = 5
    case hardLight  = 6
    case lumaKey    = 7

    public var displayName: String {
        switch self {
        case .normal:     return "Normal"
        case .add:        return "Add"
        case .screen:     return "Screen"
        case .multiply:   return "Multiply"
        case .difference: return "Difference"
        case .exclusion:  return "Exclusion"
        case .hardLight:  return "Hard Light"
        case .lumaKey:    return "Luma Key"
        }
    }
}

/// Built-in procedural audio-reactive Metal generators.
public enum ProceduralGeneratorKind: Int32, Codable, CaseIterable, Sendable {
    case none           = 0
    case datamosh       = 1
    case bitcrush       = 2
    case pixelDrip      = 3
    case sparkle        = 4
    case windowCascade  = 5

    public var displayName: String {
        switch self {
        case .none:          return "Off"
        case .datamosh:      return "Datamosh"
        case .bitcrush:      return "Bitcrush"
        case .pixelDrip:     return "Pixel Drip"
        case .sparkle:       return "Sparkle"
        case .windowCascade: return "Window Cascade"
        }
    }
}

/// An sRGB color (components 0...1), as chosen in a color picker. Shaders linearize it.
public struct PaletteColor: Codable, Equatable, Sendable {
    public var r: Float
    public var g: Float
    public var b: Float

    public init(r: Float, g: Float, b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// The plasma family's original accent pair.
    public static let plasmaOrange = PaletteColor(r: 0.9777, g: 0.5064, b: 0.3133)
    public static let plasmaCyan = PaletteColor(r: 0.2478, g: 0.865, b: 0.9777)
}

/// Generative source layers (the plasma family). Unlike the glitch generators they draw their own
/// image, blended over the decks before the overlay, so a glitch generator can process them.
/// `camera` puts a live camera on the layer instead (`ShowPreset.sourceCamera`).
public enum SourceGeneratorKind: Int32, Codable, CaseIterable, Sendable {
    case none       = 0
    case plasma     = 1
    case moire      = 2
    case acidTunnel = 3
    case badSignal  = 4
    case meltField  = 5
    case corruptGradient = 6
    case liquidChrome = 7
    case camera = 8

    /// The kinds that draw their own picture (everything but off and the camera).
    public static let generators: [SourceGeneratorKind] = allCases.filter { $0 != .none && $0 != .camera }

    public var displayName: String {
        switch self {
        case .none:       return "Off"
        case .plasma:     return "Plasma"
        case .moire:      return "Moiré"
        case .acidTunnel: return "Acid Tunnel"
        case .badSignal:  return "Bad Signal"
        case .meltField:  return "Melt Field"
        case .corruptGradient: return "Corrupt Gradient"
        case .liquidChrome: return "Liquid Chrome"
        case .camera: return "Camera"
        }
    }
}

/// Library of momentary "Punch-In FX". Any of them can be assigned to any of the 12 K.O. II
/// Group C pads (see `ShowPreset.punchInPads`); raw values are stable for presets and MIDI.
public enum PunchInFXKind: Int, Codable, CaseIterable, Sendable {
    // Declaration order is the order shown in the assignment menus.
    case crtOverdrive         = 0
    case vhsGlitch            = 1
    case chromaticSplit       = 7
    case liquidMelt           = 2
    case zoomPunch            = 10
    case feedbackTunnel       = 9
    case code                 = 12  // ASCII art approximation of the image
    case glyph                = 4   // glitchy glyph field (was the first "code" effect; before that kaleidoscope)
    case segment              = 16  // the image as K.O. II-style 14-segment display characters
    case xray                 = 17  // black-and-white negative with etched texture and diagonal smears
    case hueFlip              = 8   // was invertFlash
    case beatStrobe           = 3
    case beatStutterEighth    = 5
    case beatStutterSixteenth = 6
    case blackout             = 11
    case tile                 = 13  // the screen as a grid of copies shifting on the beat
    case slitScan             = 14  // each row from a slightly earlier moment
    case typeFlash            = 15  // words from Settings, one per beat

    public var shortLabel: String {
        switch self {
        case .crtOverdrive:         return "CRT OVR"
        case .vhsGlitch:            return "VHS TEAR"
        case .liquidMelt:           return "LIQUID"
        case .beatStrobe:           return "STROBE"
        case .glyph:                return "GLYPH"
        case .code:                 return "CODE"
        case .segment:              return "SEGMENT"
        case .xray:                 return "X-RAY"
        case .beatStutterEighth:    return "1/8 STUT"
        case .beatStutterSixteenth: return "1/16 STUT"
        case .chromaticSplit:       return "RGB SPLT"
        case .hueFlip:              return "HUE FLIP"
        case .feedbackTunnel:       return "TUNNEL"
        case .zoomPunch:            return "ZOOM"
        case .blackout:             return "BLACKOUT"
        case .tile:                 return "TILE"
        case .slitScan:             return "SLIT"
        case .typeFlash:            return "TYPE"
        }
    }

    /// Full name for menus and settings.
    public var title: String {
        switch self {
        case .crtOverdrive:         return "CRT overdrive"
        case .vhsGlitch:            return "VHS tear"
        case .liquidMelt:           return "Liquid melt"
        case .beatStrobe:           return "Beat strobe"
        case .glyph:                return "Glyph field"
        case .code:                 return "Code (ASCII art)"
        case .segment:              return "Segment display"
        case .xray:                 return "X-ray"
        case .beatStutterEighth:    return "Stutter 1/8"
        case .beatStutterSixteenth: return "Stutter 1/16"
        case .chromaticSplit:       return "RGB split"
        case .hueFlip:              return "Hue flip"
        case .feedbackTunnel:       return "Feedback tunnel"
        case .zoomPunch:            return "Zoom punch"
        case .blackout:             return "Blackout"
        case .tile:                 return "Tile"
        case .slitScan:             return "Slit-scan"
        case .typeFlash:            return "Type flash"
        }
    }

    /// One-line description for the settings window.
    public var summary: String {
        switch self {
        case .crtOverdrive:         return "Heavy scanlines, curvature and phosphor bloom"
        case .vhsGlitch:            return "Tape tears, snow and colour bleed"
        case .liquidMelt:           return "The image warps like liquid"
        case .beatStrobe:           return "White flash on every 8th note"
        case .glyph:                return "Glitchy glyph field, rows slip on the beat"
        case .code:                 return "The image redrawn as shape-matched ASCII art"
        case .segment:              return "The image as a wall of 14-segment display characters, unlit segments ghosted"
        case .xray:                 return "Bright black-and-white negative, etched texture, diagonal smears that stretch on kicks"
        case .beatStutterEighth:    return "Clips loop 1/8-note slices"
        case .beatStutterSixteenth: return "Clips loop 1/16-note slices"
        case .chromaticSplit:       return "Wide red/blue channel split"
        case .hueFlip:              return "Complementary colours, brightness kept"
        case .feedbackTunnel:       return "Zooming, rotating feedback trails"
        case .zoomPunch:            return "Punch the image in"
        case .blackout:             return "Master output to black"
        case .tile:                 return "The screen as a grid of copies, shifting on the beat"
        case .slitScan:             return "Each row shows a slightly earlier moment; motion bends and melts"
        case .typeFlash:            return "Your words (Settings) slam in, one per beat"
        }
    }

    /// What pad pressure (velocity, then aftertouch while held) does for this effect.
    public var pressureBehaviour: String {
        switch self {
        case .code:                 return "pressure → character size"
        case .glyph:                return "pressure → glyph size"
        case .segment:              return "pressure → character size"
        case .xray:                 return "pressure → smear length"
        case .beatStutterEighth:    return "pressure → slice 1/8 → 1/16"
        case .beatStutterSixteenth: return "pressure → slice 1/16 → 1/32"
        case .crtOverdrive:         return "pressure → scanlines, curve, bloom"
        case .vhsGlitch:            return "pressure → how much tears"
        case .liquidMelt:           return "pressure → warp depth"
        case .chromaticSplit:       return "pressure → split distance"
        case .hueFlip:              return "pressure → colour flip blend"
        case .feedbackTunnel:       return "pressure → tunnel depth & spin"
        case .zoomPunch:            return "pressure → zoom depth"
        case .beatStrobe:           return "pressure → flash brightness"
        case .blackout:             return "pressure → none"
        case .tile:                 return "pressure → number of tiles"
        case .slitScan:             return "pressure → how far back in time"
        case .typeFlash:            return "pressure → text size"
        }
    }

    /// TILE copies per side for a pad pressure (2×2 ... 8×8).
    public static let tileCounts: [Float] = [2, 3, 4, 6, 8]
    public static func tileCount(pressure: Float) -> Float { step(pressure, tileCounts) }

    /// SLIT-SCAN delay at the bottom row, in frames (the top row is live): 6 ... 47 frames,
    /// up to ~0.8 s at 60 fps. Limited by the renderer's frame history.
    public static func slitScanDepth(pressure: Float) -> Float {
        6 + 41 * min(max(pressure, 0), 1)
    }

    /// TYPE FLASH word width as a fraction of the screen width.
    public static func typeFlashSize(pressure: Float) -> Float {
        0.35 + 0.6 * min(max(pressure, 0), 1)
    }

    private static func step(_ pressure: Float, _ steps: [Float]) -> Float {
        let p = min(max(pressure, 0), 1)
        return steps[min(steps.count - 1, Int(p * Float(steps.count)))]
    }

    /// Pressure below which GLYPH and CODE stay at their finest size. A light K.O. II press sends
    /// a velocity of about 0.2-0.4, which the even split put on the second step, so the finest
    /// (the one that holds the picture best on the TV) was out of reach.
    public static let finestBelowPressure: Float = 0.4

    /// The first step for any press lighter than `finestBelowPressure`, the rest shared out evenly above it.
    private static func stepLightFinest(_ pressure: Float, _ steps: [Float]) -> Float {
        let p = min(max(pressure, 0), 1)
        guard p >= finestBelowPressure, steps.count > 1 else { return steps[0] }
        let rest = steps.count - 1
        let t = (p - finestBelowPressure) / (1 - finestBelowPressure)
        return steps[1 + min(rest - 1, Int(t * Float(rest)))]
    }

    /// CODE character size for a pad pressure 0...1: glyph pixel size at 1080p, in whole steps so
    /// characters stay crisp. About 320, 160, 80, 46, 29 or 20 characters across.
    public static let codeCellScales: [Float] = [1, 2, 4, 7, 11, 16]
    public static func codeCellScale(pressure: Float) -> Float { stepLightFinest(pressure, codeCellScales) }

    /// GLYPH glyph size for a pad pressure 0...1 (glyph pixel size at 1080p, whole steps).
    public static let glyphCellScales: [Float] = [1, 2, 3, 5, 8]
    public static func glyphCellScale(pressure: Float) -> Float { stepLightFinest(pressure, glyphCellScales) }

    /// SEGMENT character size for a pad pressure 0...1 (multiples of a 12×20 px cell at 1080p):
    /// about 160, 80, 53, 32 or 20 characters across.
    public static let segmentCellScales: [Float] = [1, 2, 3, 5, 8]
    public static func segmentCellScale(pressure: Float) -> Float { stepLightFinest(pressure, segmentCellScales) }

    /// X-RAY smear length as a fraction of the screen height: a light press barely smears.
    public static func xraySmear(pressure: Float) -> Float {
        0.008 + 0.07 * min(max(pressure, 0), 1)
    }

    /// Stutter slice length in beats for a pad pressure: a hard press halves it.
    public func stutterDivision(pressure: Float) -> Double? {
        let hard = pressure >= 0.66
        switch self {
        case .beatStutterEighth:    return hard ? 0.25 : 0.5     // 1/8 → 1/16 note
        case .beatStutterSixteenth: return hard ? 0.125 : 0.25   // 1/16 → 1/32 note
        default:                    return nil
        }
    }

    /// Default Group C pad layout (pad index 0...11 = K.O. II keys 1...ENT order used by the app).
    public static let defaultPadLayout: [PunchInFXKind] = [
        .crtOverdrive, .vhsGlitch, .glyph, .beatStrobe,
        .code, .beatStutterEighth, .beatStutterSixteenth, .chromaticSplit,
        .hueFlip, .feedbackTunnel, .zoomPunch, .blackout
    ]
}

/// Modulation source signal available in the audio/beat modulation matrix.
public enum ModulationSource: String, Codable, CaseIterable, Sendable {
    case subBass
    case kick
    case kickOnset
    case mid
    case high
    case snareOnset
    case hiHatOnset
    case energy
    case buildupTension
    case dropImpulse
    case beatPhase
    case beatPulse
}

/// Shader parameter destination controllable by audio/beat modulation.
public enum ModulationTarget: String, Codable, CaseIterable, Sendable {
    case crtIntensity
    case bloomAmount
    case glitchAmount
    case liquidWarp
    case feedbackDecay
    case feedbackZoom
    case chromaticAberration
    case zoomPunch
    case overlayOpacity
    case proceduralOpacity
}

/// Single modulation patch cable from an audio/clock signal to a visual parameter.
public struct ModulationRoute: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var source: ModulationSource
    public var target: ModulationTarget
    public var amount: Float    // -1.0 ... +1.0
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        source: ModulationSource,
        target: ModulationTarget,
        amount: Float,
        enabled: Bool = true
    ) {
        self.id = id
        self.source = source
        self.target = target
        self.amount = amount
        self.enabled = enabled
    }
}

/// Complete shader & compositor parameter snapshot evaluated once per frame before Metal encoding.
public struct MasterShaderParams: Codable, Equatable, Sendable {
    // Deck blending & transitions
    public var crossfader: Float = 0.0           // 0 = Deck A, 1 = Deck B
    public var morphMode: MorphTransitionMode = .liquidMelt

    // Generative source layer (over the decks, under the overlay and glitch generator)
    public var sourceKind: SourceGeneratorKind = .none
    public var sourceOpacity: Float = 1.0
    public var sourceBlendMode: OverlayBlendMode = .normal
    /// How far the plasma palette's hue swings across the picture: 1 = full orange <-> cyan
    /// sweep, 0 = a single tint at a time (still drifting once per bar).
    public var sourceColorRange: Float = 1.0
    /// The palette's two accent colors (sRGB). The field sweeps between them; the duotone at
    /// color range 0 uses one of them per bar.
    public var sourceColorA: PaletteColor = .plasmaOrange
    public var sourceColorB: PaletteColor = .plasmaCyan

    // Overlays
    public var overlayOpacity: Float = 0.0
    public var overlayBlendMode: OverlayBlendMode = .screen
    public var proceduralKind: ProceduralGeneratorKind = .sparkle
    public var proceduralOpacity: Float = 0.8
    /// Unused since the glitch generators process the scene directly (opacity mixes clean ->
    /// glitched). Kept so existing `.crtset` presets still decode.
    public var proceduralBlendMode: OverlayBlendMode = .add

    // Ping-Pong Feedback
    public var feedbackDecay: Float = 0.18       // 0.0 ... 0.96
    public var feedbackZoom: Float = 0.008       // -0.05 ... +0.05
    public var feedbackRotation: Float = 0.004   // radians/frame

    // CRT / Analog Emulation
    public var crtIntensity: Float = 0.55
    public var scanlineDensity: Float = 240.0
    public var curvature: Float = 0.14
    public var bloomAmount: Float = 0.35

    // Glitch / Morph / Beat FX
    public var glitchAmount: Float = 0.0
    public var liquidWarp: Float = 0.08
    public var chromaticAberration: Float = 0.004
    public var glyphAmount: Float = 0.0          // GLYPH punch-in: 0 = off, 1 = full glyph field
    public var codeAmount: Float = 0.0           // CODE punch-in: 0 = off, 1 = full ASCII art
    public var codeCellScale: Float = 2.0        // CODE glyph pixel size at 1080p (1 = finest ... 16 = huge)
    public var glyphCellScale: Float = 2.0       // GLYPH glyph pixel size at 1080p (1 ... 8)
    public var segmentAmount: Float = 0.0        // SEGMENT punch-in: 0 = off, 1 = full segment display
    public var segmentCellScale: Float = 2.0     // SEGMENT cell size at 1080p (1 = 12×20 px ... 8)
    public var xrayAmount: Float = 0.0           // X-RAY punch-in: 0 = off, 1 = full negative
    public var xraySmear: Float = 0.0            // X-RAY smear length, fraction of the screen height
    public var tileCount: Float = 1.0            // TILE copies per side (1 = off)
    public var slitScanDepth: Float = 0.0        // SLIT-SCAN bottom-row delay in frames (0 = off)
    public var typeFlashAmount: Float = 0.0      // TYPE FLASH on/off
    public var typeFlashSize: Float = 0.6        // TYPE FLASH word width / screen width
    /// 1 = TYPE FLASH is drawn into the picture before GLYPH/CODE (it was pressed first), so the
    /// words turn into glyphs too; 0 = on top of everything. Set per frame from the press order.
    public var typeFlashUnderText: Float = 0.0
    public var strobeIntensity: Float = 0.0
    public var hueFlipAmount: Float = 0.0        // HUE FLIP punch-in: complementary colours, same luminance
    public var zoomPunch: Float = 0.0

    // Performance macros
    public var macroX: Float = 0.5
    public var macroY: Float = 0.5
    public var masterDimmer: Float = 1.0
    public var autoEnergyReactivity: Bool = true

    public init() {}

    /// The calm look the clean key returns to: the current clip with the default CRT, feedback
    /// and warp amounts, no source layer, no glitch generator and no overlay. Keeps what isn't
    /// "an effect": deck position, morph mode, the chosen source and generator and their blend
    /// modes (just faded out), the master dimmer and the auto-reactivity switch.
    public func cleaned() -> MasterShaderParams {
        var clean = MasterShaderParams()
        clean.crossfader = crossfader
        clean.morphMode = morphMode
        clean.overlayBlendMode = overlayBlendMode
        clean.sourceKind = sourceKind
        clean.sourceBlendMode = sourceBlendMode
        clean.sourceOpacity = 0
        clean.sourceColorRange = sourceColorRange
        clean.sourceColorA = sourceColorA
        clean.sourceColorB = sourceColorB
        clean.proceduralKind = proceduralKind
        clean.proceduralBlendMode = proceduralBlendMode
        clean.masterDimmer = masterDimmer
        clean.autoEnergyReactivity = autoEnergyReactivity
        clean.overlayOpacity = 0
        clean.proceduralOpacity = 0
        return clean
    }

    /// Applies the modulation matrix + active momentary Punch-In FX onto a base parameter set,
    /// returning the final clamped per-frame parameters sent to Metal.
    public func evaluated(
        audio: AudioAnalysisSnapshot,
        beat: BeatSnapshot,
        routes: [ModulationRoute],
        activePunchIns: [PunchInFXKind: Float]
    ) -> MasterShaderParams {
        var out = self

        // 1. Apply modulation matrix routes when audio reactivity is enabled
        if autoEnergyReactivity {
            for route in routes where route.enabled {
                let signal = Self.sample(source: route.source, audio: audio, beat: beat)
                let delta = signal * route.amount
                out.apply(delta: delta, to: route.target)
            }

            // Automatic musical macro-dynamics: calm breakdowns, electric drops
            if audio.section == .drop {
                out.bloomAmount += audio.dropImpulse * 0.45
                out.zoomPunch += audio.kickOnset * 0.12
                out.chromaticAberration += audio.dropImpulse * 0.014
            } else if audio.section == .buildup {
                out.liquidWarp += audio.buildupTension * 0.18
                out.feedbackDecay = min(0.92, out.feedbackDecay + audio.buildupTension * 0.25)
            }
        }

        // 2. Layer active momentary K.O. II Punch-In FX (velocity/pressure scaled 0..1)
        for (fx, rawIntensity) in activePunchIns where rawIntensity > 0.001 {
            let v = min(max(rawIntensity, 0.0), 1.0)
            switch fx {
            case .crtOverdrive:
                out.crtIntensity = min(1.0, out.crtIntensity + 0.65 * v)
                out.curvature = min(0.45, out.curvature + 0.18 * v)
                out.bloomAmount = min(1.5, out.bloomAmount + 0.60 * v)
            case .vhsGlitch:
                out.glitchAmount = min(1.0, out.glitchAmount + 0.85 * v)
                out.chromaticAberration = min(0.05, out.chromaticAberration + 0.02 * v)
            case .liquidMelt:
                out.liquidWarp = min(1.0, out.liquidWarp + 0.75 * v)
            case .beatStrobe:
                let pulse = BeatMath.beatPulse(beatPosition: beat.beatPosition, division: 0.5, sharpness: 6.0)
                out.strobeIntensity = max(out.strobeIntensity, pulse * v)
            case .glyph:
                // Pressure sets glyph size, like Code.
                out.glyphAmount = 1.0
                out.glyphCellScale = PunchInFXKind.glyphCellScale(pressure: v)
            case .xray:
                out.xrayAmount = 1.0
                out.xraySmear = PunchInFXKind.xraySmear(pressure: v)
            case .segment:
                out.segmentAmount = 1.0
                out.segmentCellScale = PunchInFXKind.segmentCellScale(pressure: v)
            case .code:
                // Pressure sets character size: light = fine detail, hard = big chunky characters.
                out.codeAmount = 1.0
                out.codeCellScale = PunchInFXKind.codeCellScale(pressure: v)
            case .beatStutterEighth, .beatStutterSixteenth:
                // Stutter transport is handled by the deck clock; add subtle visual crispness
                out.chromaticAberration = min(0.05, out.chromaticAberration + 0.008 * v)
            case .chromaticSplit:
                out.chromaticAberration = min(0.06, out.chromaticAberration + 0.032 * v)
            case .hueFlip:
                out.hueFlipAmount = max(out.hueFlipAmount, v)
            case .feedbackTunnel:
                out.feedbackDecay = max(out.feedbackDecay, 0.88 * v)
                out.feedbackZoom = max(out.feedbackZoom, 0.032 * v)
                out.feedbackRotation = max(out.feedbackRotation, 0.025 * v)
            case .zoomPunch:
                out.zoomPunch = min(0.45, out.zoomPunch + 0.24 * v)
            case .blackout:
                out.masterDimmer = 0.0
            case .tile:
                out.tileCount = max(out.tileCount, PunchInFXKind.tileCount(pressure: v))
            case .slitScan:
                out.slitScanDepth = max(out.slitScanDepth, PunchInFXKind.slitScanDepth(pressure: v))
            case .typeFlash:
                out.typeFlashAmount = 1.0
                out.typeFlashSize = PunchInFXKind.typeFlashSize(pressure: v)
            }
        }

        // 3. Clamp to safe GPU shader ranges
        out.crossfader = clamp(out.crossfader, 0, 1)
        out.overlayOpacity = clamp(out.overlayOpacity, 0, 1)
        out.proceduralOpacity = clamp(out.proceduralOpacity, 0, 1)
        out.feedbackDecay = clamp(out.feedbackDecay, 0, 0.96)
        out.crtIntensity = clamp(out.crtIntensity, 0, 1)
        out.curvature = clamp(out.curvature, 0, 0.5)
        out.bloomAmount = clamp(out.bloomAmount, 0, 1.5)
        out.glitchAmount = clamp(out.glitchAmount, 0, 1)
        out.liquidWarp = clamp(out.liquidWarp, 0, 1)
        out.chromaticAberration = clamp(out.chromaticAberration, 0, 0.08)
        out.strobeIntensity = clamp(out.strobeIntensity, 0, 1)
        out.hueFlipAmount = clamp(out.hueFlipAmount, 0, 1)
        out.codeAmount = clamp(out.codeAmount, 0, 1)
        out.glyphAmount = clamp(out.glyphAmount, 0, 1)
        out.segmentAmount = clamp(out.segmentAmount, 0, 1)
        out.xrayAmount = clamp(out.xrayAmount, 0, 1)
        out.zoomPunch = clamp(out.zoomPunch, 0, 0.5)
        out.masterDimmer = clamp(out.masterDimmer, 0, 1)

        return out
    }

    private static func sample(source: ModulationSource, audio: AudioAnalysisSnapshot, beat: BeatSnapshot) -> Float {
        switch source {
        case .subBass:        return audio.subBass
        case .kick:           return audio.kick
        case .kickOnset:      return audio.kickOnset
        case .mid:            return audio.mid
        case .high:           return audio.high
        case .snareOnset:     return audio.snareOnset
        case .hiHatOnset:     return audio.hiHatOnset
        case .energy:         return audio.energy
        case .buildupTension: return audio.buildupTension
        case .dropImpulse:    return audio.dropImpulse
        case .beatPhase:      return Float(beat.beatPhase)
        case .beatPulse:      return BeatMath.beatPulse(beatPosition: beat.beatPosition)
        }
    }

    private mutating func apply(delta: Float, to target: ModulationTarget) {
        switch target {
        case .crtIntensity:        crtIntensity += delta
        case .bloomAmount:         bloomAmount += delta
        case .glitchAmount:        glitchAmount += delta
        case .liquidWarp:          liquidWarp += delta
        case .feedbackDecay:       feedbackDecay += delta
        case .feedbackZoom:        feedbackZoom += delta * 0.04
        case .chromaticAberration: chromaticAberration += delta * 0.03
        case .zoomPunch:           zoomPunch += delta * 0.2
        case .overlayOpacity:      overlayOpacity += delta
        case .proceduralOpacity:   proceduralOpacity += delta
        }
    }

    private func clamp(_ value: Float, _ lo: Float, _ hi: Float) -> Float {
        min(max(value, lo), hi)
    }

    /// Sensible club-ready default modulation wiring out of the box.
    public static let defaultRoutes: [ModulationRoute] = [
        ModulationRoute(source: .kickOnset, target: .zoomPunch, amount: 0.35),
        ModulationRoute(source: .subBass, target: .liquidWarp, amount: 0.25),
        ModulationRoute(source: .snareOnset, target: .glitchAmount, amount: 0.30),
        ModulationRoute(source: .energy, target: .bloomAmount, amount: 0.35),
        ModulationRoute(source: .dropImpulse, target: .chromaticAberration, amount: 0.60),
    ]
}

// MARK: - Tolerant preset decoding

extension MasterShaderParams {
    /// Decodes key by key, keeping the default for anything missing or unreadable, so `.crtset`
    /// presets survive parameter changes: renamed or removed keys (e.g. the old
    /// `kaleidoscopeSlices` / `invertAmount`) are ignored and new ones fall back to defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        crossfader = read(.crossfader, crossfader)
        morphMode = read(.morphMode, morphMode)
        sourceKind = read(.sourceKind, sourceKind)
        sourceOpacity = read(.sourceOpacity, sourceOpacity)
        sourceBlendMode = read(.sourceBlendMode, sourceBlendMode)
        sourceColorRange = read(.sourceColorRange, sourceColorRange)
        sourceColorA = read(.sourceColorA, sourceColorA)
        sourceColorB = read(.sourceColorB, sourceColorB)
        overlayOpacity = read(.overlayOpacity, overlayOpacity)
        overlayBlendMode = read(.overlayBlendMode, overlayBlendMode)
        proceduralKind = read(.proceduralKind, proceduralKind)
        proceduralOpacity = read(.proceduralOpacity, proceduralOpacity)
        proceduralBlendMode = read(.proceduralBlendMode, proceduralBlendMode)
        feedbackDecay = read(.feedbackDecay, feedbackDecay)
        feedbackZoom = read(.feedbackZoom, feedbackZoom)
        feedbackRotation = read(.feedbackRotation, feedbackRotation)
        crtIntensity = read(.crtIntensity, crtIntensity)
        scanlineDensity = read(.scanlineDensity, scanlineDensity)
        curvature = read(.curvature, curvature)
        bloomAmount = read(.bloomAmount, bloomAmount)
        glitchAmount = read(.glitchAmount, glitchAmount)
        liquidWarp = read(.liquidWarp, liquidWarp)
        chromaticAberration = read(.chromaticAberration, chromaticAberration)
        glyphAmount = read(.glyphAmount, glyphAmount)
        codeAmount = read(.codeAmount, codeAmount)
        codeCellScale = read(.codeCellScale, codeCellScale)
        glyphCellScale = read(.glyphCellScale, glyphCellScale)
        segmentAmount = read(.segmentAmount, segmentAmount)
        segmentCellScale = read(.segmentCellScale, segmentCellScale)
        xrayAmount = read(.xrayAmount, xrayAmount)
        xraySmear = read(.xraySmear, xraySmear)
        tileCount = read(.tileCount, tileCount)
        slitScanDepth = read(.slitScanDepth, slitScanDepth)
        typeFlashAmount = read(.typeFlashAmount, typeFlashAmount)
        typeFlashSize = read(.typeFlashSize, typeFlashSize)
        strobeIntensity = read(.strobeIntensity, strobeIntensity)
        hueFlipAmount = read(.hueFlipAmount, hueFlipAmount)
        zoomPunch = read(.zoomPunch, zoomPunch)
        macroX = read(.macroX, macroX)
        macroY = read(.macroY, macroY)
        masterDimmer = read(.masterDimmer, masterDimmer)
        autoEnergyReactivity = read(.autoEnergyReactivity, autoEnergyReactivity)
    }
}
