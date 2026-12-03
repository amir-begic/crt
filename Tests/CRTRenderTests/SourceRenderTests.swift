import CoreVideo
import CRTCore
@testable import CRTRender
import Foundation
import Testing

/// Renders every source generator through the real Metal pipeline over the punch-in test image.
/// `CRT_RENDER_DUMP=<dir>` also writes the frames as PNGs (see `PunchInRenderTests`).
@Suite(.serialized, .enabled(if: GPU.available, GPU.reason)) struct SourceRenderTests {
    static func render(
        _ engine: MetalRenderEngine, image: CVPixelBuffer, source: SourceGeneratorKind, colorRange: Float = 1,
        colorA: PaletteColor = .plasmaOrange
    ) throws -> [UInt8] {
        var look = MasterShaderParams()
        look.proceduralOpacity = 0       // glitch off: look at the source alone
        look.feedbackDecay = 0
        look.sourceKind = source
        look.sourceOpacity = 1
        look.sourceBlendMode = .normal
        look.sourceColorRange = colorRange
        look.sourceColorA = colorA
        var beat = BeatSnapshot.initial
        beat.beatPosition = 8.6
        beat.barPhase = 0.15
        let params = look.evaluated(audio: .zero, beat: beat, routes: [], activePunchIns: [:])
        for _ in 0..<3 {
            engine.renderFrame(
                hostTime: 0, params: params, audio: .zero, audioTextures: .empty, beat: beat,
                deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil
            )
        }
        return try #require(engine.readMasterOutputForTesting()).bgra
    }

    /// Circular variance of hue over the clearly coloured pixels: 0 = one hue, toward 1 = many.
    static func hueSpread(_ bgra: [UInt8]) -> Double {
        var sx = 0.0, sy = 0.0, n = 0.0
        for i in stride(from: 0, to: bgra.count, by: 16) {   // every 4th pixel is plenty
            let b = Double(bgra[i]), g = Double(bgra[i + 1]), r = Double(bgra[i + 2])
            let hi = max(r, g, b), lo = min(r, g, b)
            guard hi - lo > 40 else { continue }
            // Hue angle from the RGB hexagon projection.
            let angle = atan2(sqrt(3) * (g - b), 2 * r - g - b)
            sx += cos(angle)
            sy += sin(angle)
            n += 1
        }
        guard n > 0 else { return 0 }
        return 1 - sqrt(sx * sx + sy * sy) / n
    }

    @Test func everySourceRendersOverTheDeck() throws {
        let engine = try MetalRenderEngine()
        let image = try PunchInRenderTests.testImage()
        let plain = try Self.render(engine, image: image, source: .none)
        for source in SourceGeneratorKind.allCases where source != .none {
            let frame = try Self.render(engine, image: image, source: source)
            PunchInRenderTests.dump(frame, name: "source-\(source)")
            #expect(PunchInRenderTests.difference(frame, plain) > 5, "\(source) should replace the deck")
        }
    }

    @Test func colorRangeZeroIsADuotone() throws {
        let engine = try MetalRenderEngine()
        let image = try PunchInRenderTests.testImage()
        for source: SourceGeneratorKind in [.plasma, .liquidChrome, .meltField] {
            let full = try Self.render(engine, image: image, source: source, colorRange: 1)
            let mono = try Self.render(engine, image: image, source: source, colorRange: 0)
            PunchInRenderTests.dump(full, name: "range-\(source)-100")
            PunchInRenderTests.dump(mono, name: "range-\(source)-0")
            let spreadFull = Self.hueSpread(full), spreadMono = Self.hueSpread(mono)
            #expect(spreadMono < 0.05, "\(source) at color range 0 should be one hue (spread \(spreadMono))")
            #expect(spreadFull > spreadMono * 3, "\(source): full \(spreadFull) vs mono \(spreadMono)")
        }
    }

    /// A chosen accent reaches the screen: a green accent A in duotone (accent A's bar) is green.
    @Test func chosenPaletteColorIsUsed() throws {
        let engine = try MetalRenderEngine()
        let image = try PunchInRenderTests.testImage()
        let frame = try Self.render(engine, image: image, source: .plasma, colorRange: 0,
                                    colorA: PaletteColor(r: 0.1, g: 0.95, b: 0.2))
        PunchInRenderTests.dump(frame, name: "palette-green")
        var greenWins = 0, colored = 0
        for i in stride(from: 0, to: frame.count, by: 16) {
            let b = Int(frame[i]), g = Int(frame[i + 1]), r = Int(frame[i + 2])
            guard max(r, g, b) > 40 else { continue }
            colored += 1
            if g > r && g > b { greenWins += 1 }
        }
        #expect(colored > 0 && Double(greenWins) / Double(colored) > 0.95)
    }

    /// With your own colors at color range 0, every source and every glitch that draws its own
    /// colors stays on the bar's tint. Master CRT and RGB split are off: they fringe any picture.
    @Test func duotoneStaysOnTheChosenColor() throws {
        let engine = try MetalRenderEngine()
        let image = try PunchInRenderTests.testImage()
        let combos: [(SourceGeneratorKind, ProceduralGeneratorKind)] =
            SourceGeneratorKind.allCases.filter { $0 != .none }.map { ($0, .none) }
            + [(.plasma, .sparkle), (.plasma, .bitcrush), (.plasma, .windowCascade)]
        for (source, glitch) in combos {
            var look = MasterShaderParams()
            look.proceduralKind = glitch
            look.proceduralOpacity = glitch == .none ? 0 : 1
            look.crtIntensity = 0
            look.chromaticAberration = 0
            look.bloomAmount = 0
            look.feedbackDecay = 0
            look.sourceKind = source
            look.sourceColorRange = 0
            look.sourceColorA = PaletteColor(r: 1, g: 0.9, b: 0.1)   // yellow: accent A's bar
            look.sourceColorB = PaletteColor(r: 0.1, g: 0.3, b: 1)
            var beat = BeatSnapshot.initial
            beat.beatPosition = 8.6
            let params = look.evaluated(audio: .zero, beat: beat, routes: [], activePunchIns: [:])
            for _ in 0..<3 {
                engine.renderFrame(hostTime: 0, params: params, audio: .zero, audioTextures: .empty, beat: beat,
                                   deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil)
            }
            let frame = try #require(engine.readMasterOutputForTesting()).bgra
            PunchInRenderTests.dump(frame, name: "duotone-\(source)-\(glitch)")
            var onTint = 0, colored = 0
            for i in stride(from: 0, to: frame.count, by: 16) {
                let b = Double(frame[i]), g = Double(frame[i + 1]), r = Double(frame[i + 2])
                guard max(r, g, b) - min(r, g, b) > 40 else { continue }
                var hue = atan2(sqrt(3) * (g - b), 2 * r - g - b) * 180 / .pi
                if hue < 0 { hue += 360 }
                colored += 1
                if hue >= 40 && hue < 75 { onTint += 1 }
            }
            let share = Double(onTint) / Double(max(colored, 1))
            #expect(share > 0.98, "\(source) + \(glitch): \(Int(share * 100))% of colored pixels on the tint")
        }
    }
}
