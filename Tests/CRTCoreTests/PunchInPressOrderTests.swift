@testable import CRTCore
import Testing

@Suite struct PunchInPressOrderTests {
    static func active(_ fx: [PunchInFXKind]) -> [PunchInFXKind: Float] {
        Dictionary(uniqueKeysWithValues: fx.map { ($0, Float(0.5)) })
    }

    /// Feeds one frame per list of active effects; returns whether TYPE FLASH goes under at the end.
    static func under(_ frames: [[PunchInFXKind]]) -> Bool {
        var order = PunchInPressOrder()
        for frame in frames { order.update(active: frame) }
        return order.typeFlashUnderText(active: active(frames.last ?? []))
    }

    @Test func typeFirstGoesUnderGlyph() {
        #expect(Self.under([[.typeFlash], [.typeFlash, .glyph]]))
        #expect(Self.under([[.typeFlash], [.typeFlash, .code]]))
    }

    @Test func glyphFirstKeepsTypeOnTop() {
        #expect(!Self.under([[.glyph], [.glyph, .typeFlash]]))
        #expect(!Self.under([[.code], [.code, .typeFlash]]))
    }

    @Test func sameFrameKeepsTypeOnTop() {
        #expect(!Self.under([[.typeFlash, .glyph]]))
    }

    @Test func typeAloneOrWithOtherEffectsStaysOnTop() {
        #expect(!Self.under([[.typeFlash]]))
        #expect(!Self.under([[.typeFlash], [.typeFlash, .liquidMelt]]))
    }

    @Test func mustBeBeforeEveryActiveTextEffect() {
        // CODE held, then TYPE, then GLYPH: CODE was first, so TYPE stays on top.
        #expect(!Self.under([[.code], [.code, .typeFlash], [.code, .typeFlash, .glyph]]))
    }

    @Test func releasingAndRepressingResetsTheOrder() {
        // TYPE first, GLYPH added, TYPE released and pressed again: now it's after GLYPH.
        #expect(!Self.under([[.typeFlash], [.typeFlash, .glyph], [.glyph], [.glyph, .typeFlash]]))
        // GLYPH released and pressed again while TYPE is held: TYPE is first again.
        #expect(Self.under([[.glyph], [.glyph, .typeFlash], [.typeFlash], [.typeFlash, .glyph]]))
    }
}
