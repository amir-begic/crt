import AppKit
import CoreVideo
import CRTCore
@testable import CRTRender
import Foundation
import Testing

/// Renders every punch-in effect over a generated test image through the real Metal pipeline.
/// Proves the shaders compile and every effect produces a picture. Set `CRT_RENDER_DUMP=<dir>`
/// to also write the frames as PNGs for a visual check.
@Suite(.serialized, .enabled(if: GPU.available, GPU.reason)) struct PunchInRenderTests {
    static let width = 1920, height = 1080

    /// A colourful test image: gradient background, discs and a large "CRT" wordmark.
    static func testImage(inverted: Bool = false) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        let pb = try #require(status == kCVReturnSuccess ? buffer : nil)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let ctx = try #require(CGContext(
            data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ))
        let colors = [CGColor(srgbRed: 0.05, green: 0.02, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.9, green: 0.3, blue: 0.1, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        for (i, c) in [(0.1, 0.9, 1.0), (1.0, 0.1, 0.55), (0.7, 1.0, 0.2)].enumerated() {
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 200 + i * 520, y: 120 + (i % 2) * 300, width: 420, height: 420))
        }
        if inverted {
            ctx.setBlendMode(.difference)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setBlendMode(.normal)
        }
        let text = NSAttributedString(string: "CRT", attributes: [
            .font: NSFont.systemFont(ofSize: 360, weight: .black),
            .foregroundColor: NSColor.white,
        ])
        let line = CTLineCreateWithAttributedString(text)
        ctx.textPosition = CGPoint(x: 620, y: 560)
        CTLineDraw(line, ctx)
        return pb
    }

    static func render(_ engine: MetalRenderEngine, image: CVPixelBuffer, punchIns: [PunchInFXKind: Float], frames: Int = 3) throws -> [UInt8] {
        var base = MasterShaderParams()
        base.proceduralOpacity = 0   // generators off: look at the punch-in alone
        base.feedbackDecay = 0
        var beat = BeatSnapshot.initial
        beat.beatPosition = 8.1      // just after a downbeat
        let params = base.evaluated(audio: .zero, beat: beat, routes: [], activePunchIns: punchIns)
        for _ in 0..<frames {        // a few frames so feedback-based effects settle
            engine.renderFrame(
                hostTime: 0, params: params, audio: .zero, audioTextures: .empty, beat: beat,
                deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil
            )
        }
        return try #require(engine.readMasterOutputForTesting()).bgra
    }

    static func dump(_ bgra: [UInt8], name: String) {
        guard let dir = ProcessInfo.processInfo.environment["CRT_RENDER_DUMP"] else { return }
        var bytes = bgra
        let image = bytes.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )?.makeImage()
        }
        guard let image else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Mean absolute difference per byte between two frames.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var total = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            total += abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2]))
        }
        return Double(total) / Double(a.count / 4 * 3)
    }

    @Test func everyPunchInRendersAndChangesThePicture() throws {
        let engine = try MetalRenderEngine()
        engine.setTypeFlashWords(["crt", "louder", "again"], font: nil)
        let image = try Self.testImage()
        let plain = try Self.render(engine, image: image, punchIns: [:])
        Self.dump(plain, name: "00-none")
        #expect(plain.contains { $0 > 40 }, "plain render should show the test image")

        // Stutters drive video playback, and slit-scan needs motion (tested separately).
        let skipped: Set<PunchInFXKind> = [.beatStutterEighth, .beatStutterSixteenth, .slitScan]
        for fx in PunchInFXKind.allCases where !skipped.contains(fx) {
            for pressure: Float in [0.3, 1.0] {
                let frame = try Self.render(engine, image: image, punchIns: [fx: pressure])
                Self.dump(frame, name: "\(fx.shortLabel.replacingOccurrences(of: "/", with: "-"))-\(Int(pressure * 100))")
                if fx != .beatStrobe {   // the strobe flashes on 8ths, so it can be dark at this beat position
                    #expect(Self.difference(frame, plain) > 1.0, "\(fx.title) at \(pressure) should change the picture")
                }
            }
        }
    }

    @Test func slitScanShowsOlderFramesLowerDown() throws {
        let engine = try MetalRenderEngine()
        let first = try Self.testImage()
        let second = try Self.testImage(inverted: true)
        // 40 frames of the first image, then a few of the second with slit-scan held.
        _ = try Self.render(engine, image: first, punchIns: [:], frames: 40)
        let frame = try Self.render(engine, image: second, punchIns: [.slitScan: 1.0], frames: 4)
        let plainSecond = try Self.render(engine, image: second, punchIns: [:], frames: 1)
        Self.dump(frame, name: "SLIT-100")

        func rowDiff(_ a: [UInt8], _ b: [UInt8], row: Int) -> Double {
            let start = row * Self.width * 4
            return Self.difference(Array(a[start..<start + Self.width * 4]), Array(b[start..<start + Self.width * 4]))
        }
        // Top rows are live (the second image); bottom rows still show the first one.
        #expect(rowDiff(frame, plainSecond, row: 10) < 4)
        #expect(rowDiff(frame, plainSecond, row: Self.height - 10) > 20)
    }

    @Test func codeCharactersGetMuchBiggerWithPressure() throws {
        let engine = try MetalRenderEngine()
        let image = try Self.testImage()
        for pressure: Float in [0.0, 0.3, 0.5, 0.7, 0.85, 1.0] {
            let frame = try Self.render(engine, image: image, punchIns: [.code: pressure])
            Self.dump(frame, name: "code-scale-\(Int(PunchInFXKind.codeCellScale(pressure: pressure)))")
        }
        #expect(PunchInFXKind.codeCellScale(pressure: 1.0) == 16)
        #expect(PunchInFXKind.codeCellScale(pressure: 0.3) == 1)
    }
}
