import Foundation

/// How a scene recall moves to the new look.
public enum SceneGlide: String, Codable, CaseIterable, Sendable {
    case cut, beat, bar

    /// Glide length in beats (0 = cut).
    public var beats: Double {
        switch self {
        case .cut: return 0
        case .beat: return 1
        case .bar: return 4
        }
    }

    public var title: String {
        switch self {
        case .cut: return "cut"
        case .beat: return "1 beat"
        case .bar: return "1 bar"
        }
    }
}

extension MasterShaderParams {
    /// A scene's look applied on top of the current settings, keeping what a scene must not
    /// change: the master dimmer (a scene must never black out or flash the room), the deck
    /// crossfader (owned by clip switching), the macro values (they follow the physical knobs)
    /// and the auto-reactivity switch.
    public func sceneLook(keepingGlobalsFrom current: MasterShaderParams) -> MasterShaderParams {
        var look = self
        look.masterDimmer = current.masterDimmer
        look.crossfader = current.crossfader
        look.macroX = current.macroX
        look.macroY = current.macroY
        look.autoEnergyReactivity = current.autoEnergyReactivity
        return look
    }

    /// The continuous values that glide on a scene recall. Modes, kinds and switches change
    /// at the start of the glide.
    static let glidingValues: [WritableKeyPath<MasterShaderParams, Float>] = [
        \.overlayOpacity, \.proceduralOpacity, \.sourceColorRange,
        \.sourceColorA.r, \.sourceColorA.g, \.sourceColorA.b,
        \.sourceColorB.r, \.sourceColorB.g, \.sourceColorB.b,
        \.feedbackDecay, \.feedbackZoom, \.feedbackRotation,
        \.crtIntensity, \.scanlineDensity, \.curvature, \.bloomAmount,
        \.glitchAmount, \.liquidWarp, \.chromaticAberration,
        \.glyphAmount, \.codeAmount, \.codeCellScale, \.glyphCellScale, \.segmentAmount, \.segmentCellScale, \.xrayAmount, \.xraySmear,
        \.tileCount, \.slitScanDepth, \.typeFlashAmount, \.typeFlashSize,
        \.strobeIntensity, \.hueFlipAmount, \.zoomPunch,
        \.macroX, \.macroY, \.masterDimmer, \.crossfader,
    ]

    /// `target` with its continuous values a fraction `t` (0...1) of the way from `self`.
    public func gliding(to target: MasterShaderParams, t: Float) -> MasterShaderParams {
        let t = min(max(t, 0), 1)
        guard t < 1 else { return target }
        var out = target
        for path in Self.glidingValues {
            out[keyPath: path] = self[keyPath: path] + (target[keyPath: path] - self[keyPath: path]) * t
        }
        // The source layer fades in or out instead of popping when a scene turns it on or off:
        // "off" counts as opacity 0, and a source being turned off stays visible while it fades.
        let fromSource = sourceKind == .none ? 0 : sourceOpacity
        let toSource = target.sourceKind == .none ? 0 : target.sourceOpacity
        out.sourceOpacity = fromSource + (toSource - fromSource) * t
        if target.sourceKind == .none {
            out.sourceKind = sourceKind
            out.sourceBlendMode = sourceBlendMode
        }
        return out
    }
}

/// A scene recall in progress: the look glides from `from` to the preset's current look.
public struct SceneGlideState: Sendable {
    public let from: MasterShaderParams
    public let startBeat: Double
    public let lengthBeats: Double

    public init(from: MasterShaderParams, startBeat: Double, lengthBeats: Double) {
        self.from = from
        self.startBeat = startBeat
        self.lengthBeats = lengthBeats
    }

    /// Progress 0...1 at `beat` (smoothstep, so it eases in and out).
    public func progress(at beat: Double) -> Float {
        guard lengthBeats > 0 else { return 1 }
        let x = Float(min(max((beat - startBeat) / lengthBeats, 0), 1))
        return x * x * (3 - 2 * x)
    }
}

extension ShowPreset {
    /// K.O. II key cap for a CRT pad index (0...8 = "1"..."9", 9 = ".", 10 = "0", 11 = ENTER).
    public static func keyCap(forPad pad: Int) -> String {
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "ent"][((pad % 12) + 12) % 12]
    }
}

extension SceneSnapshot {
    /// Short description of what the scene holds, for the pad mirror ("clip 7 · layer 3 · melt field · datamosh").
    public func summary(keyCap: (Int) -> String = ShowPreset.keyCap(forPad:)) -> String {
        var parts: [String] = []
        if let clip = clipPadIndex { parts.append("clip \(keyCap(clip))") }
        if let overlay = overlayPadIndex { parts.append("layer \(keyCap(overlay))") }
        if shaderParams.sourceKind != .none && shaderParams.sourceOpacity > 0.01 {
            parts.append(shaderParams.sourceKind.displayName.lowercased())
        }
        if shaderParams.proceduralOpacity > 0.01 {
            parts.append(shaderParams.proceduralKind.displayName.lowercased())
        }
        return parts.isEmpty ? "look only" : parts.joined(separator: " · ")
    }
}
