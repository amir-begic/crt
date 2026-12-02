import AVFoundation
import CoreGraphics
import CoreText
import CRTCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Development aid behind the `--test-kit` launch flag: generates 12 labelled base clips
/// (Group A) and 12 alpha overlays (Group B) as small ProRes files, so every pad can be tested
/// on the K.O. II without importing media.
///
/// Each clip shows its group and K.O. II key (e.g. "A 7") in its own colour, with a beat
/// counter and a sweep locked to 128 BPM, so it's obvious which pad fired and whether
/// playback, stutter and quantize line up. Files are cached and only generated once.
public enum TestKitGenerator {
    /// K.O. II key cap for each CRT pad index (0...8 = "1"..."9", 9 = ".", 10 = "0", 11 = ENTER).
    public static let keyCaps = ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "ent"]

    public struct Kit: Sendable {
        public var clips: [MediaSlot]
        public var overlays: [MediaSlot]
    }

    static let width = 960
    static let height = 540
    static let fps: Int32 = 30
    static let bpm = 128.0
    static let beats = 8 // two bars per loop
    /// Bump to regenerate cached files after changing how they're drawn.
    static let version = "v1"

    public static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("local.dj.crt/TestKit/\(version)", isDirectory: true)
    }

    /// Returns the kit, generating any missing files first (a few seconds on first use).
    public static func make(in directory: URL = defaultDirectory()) async throws -> Kit {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var clips: [MediaSlot] = []
            var overlays: [MediaSlot] = []
            for pad in 0..<12 {
                clips.append(try slot(group: "A", pad: pad, alpha: false, in: directory))
                overlays.append(try slot(group: "B", pad: pad, alpha: true, in: directory))
            }
            return Kit(clips: clips, overlays: overlays)
        }.value
    }

    private static func slot(group: String, pad: Int, alpha: Bool, in dir: URL) throws -> MediaSlot {
        let base = "\(group)-\(String(format: "%02d", pad))"
        let movie = dir.appendingPathComponent("\(base).mov")
        let thumb = dir.appendingPathComponent("\(base).png")
        let frameCount = Int((Double(beats) * 60.0 / bpm * Double(fps)).rounded())

        if !FileManager.default.fileExists(atPath: movie.path) {
            try writeMovie(to: movie, frames: frameCount, alpha: alpha) { ctx, frame in
                draw(ctx, group: group, pad: pad, alpha: alpha, frame: frame)
            }
        }
        if !FileManager.default.fileExists(atPath: thumb.path) {
            try writeThumbnail(to: thumb, alpha: alpha) { ctx in
                draw(ctx, group: group, pad: pad, alpha: alpha, frame: 0)
            }
        }

        // Stable IDs so a reload gives the same slots (frame-zero cache, scenes).
        let id = UUID(uuidString: String(format: "7E57C000-0000-4000-8000-%012X", (alpha ? 0x100 : 0) + pad))!
        return MediaSlot(
            id: id,
            padIndex: pad,
            displayName: "test \(group) \(keyCaps[pad])",
            sourcePath: movie.path,
            cachedProResPath: movie.path,
            hasAlpha: alpha,
            nativeBPM: bpm,
            loopBars: beats / 4,
            frameRate: Double(fps),
            durationSeconds: Double(frameCount) / Double(fps),
            thumbnailPath: thumb.path
        )
    }

    // MARK: - Drawing

    private static func draw(_ ctx: CGContext, group: String, pad: Int, alpha: Bool, frame: Int) {
        let w = CGFloat(width), h = CGFloat(height)
        let beatPos = Double(frame) / Double(fps) * bpm / 60.0
        let beat = Int(beatPos) % 4
        let beatPhase = CGFloat(beatPos - floor(beatPos))
        let hue = CGFloat(pad) / 12.0
        let color = hsb(hue, 0.85, 1.0)

        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        if !alpha {
            // Dark background in the pad's hue, with a bright bar sweeping across each beat.
            ctx.setFillColor(hsb(hue, 0.7, 0.28))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(hsb(hue, 0.6, 0.55))
            ctx.fill(CGRect(x: beatPhase * w - 60, y: 0, width: 120, height: h))
            // Diagonal stripes so motion, stutter and feedback are easy to see.
            ctx.setStrokeColor(hsb(hue, 0.5, 0.4))
            ctx.setLineWidth(6)
            let offset = CGFloat(frame * 4).truncatingRemainder(dividingBy: 80)
            var x = -h + offset
            while x < w {
                ctx.move(to: CGPoint(x: x, y: 0))
                ctx.addLine(to: CGPoint(x: x + h, y: h))
                x += 80
            }
            ctx.strokePath()
        } else {
            // Transparent, with a pulsing ring that shrinks over each beat.
            let r = 120 + 140 * (1 - beatPhase)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(14)
            ctx.strokeEllipse(in: CGRect(x: w / 2 - r, y: h / 2 - r, width: 2 * r, height: 2 * r))
        }

        // Group + key, big.
        let label = "\(group) \(keyCaps[pad])"
        drawText(ctx, label, size: alpha ? 120 : 220, color: alpha ? color : CGColor(gray: 1, alpha: 1),
                 center: CGPoint(x: w / 2, y: h / 2 + (alpha ? 0 : 20)))

        // Beat counter: four boxes, the current beat lit.
        for i in 0..<4 {
            let box = CGRect(x: w / 2 - 110 + CGFloat(i) * 60, y: 40, width: 40, height: 40)
            ctx.setFillColor(i == beat ? color : CGColor(gray: 1, alpha: alpha ? 0.0 : 0.15))
            ctx.fill(box)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(3)
            ctx.stroke(box)
        }
        drawText(ctx, "frame \(frame)", size: 22, color: CGColor(gray: 1, alpha: 0.8),
                 center: CGPoint(x: w - 90, y: 30))
    }

    private static func hsb(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat) -> CGColor {
        // HSV -> RGB
        let i = Int(h * 6) % 6
        let f = h * 6 - floor(h * 6)
        let p = b * (1 - s), q = b * (1 - f * s), t = b * (1 - (1 - f) * s)
        let (r, g, bl): (CGFloat, CGFloat, CGFloat)
        switch i {
        case 0: (r, g, bl) = (b, t, p)
        case 1: (r, g, bl) = (q, b, p)
        case 2: (r, g, bl) = (p, b, t)
        case 3: (r, g, bl) = (p, q, b)
        case 4: (r, g, bl) = (t, p, b)
        default: (r, g, bl) = (b, p, q)
        }
        return CGColor(srgbRed: r, green: g, blue: bl, alpha: 1)
    }

    private static func drawText(_ ctx: CGContext, _ text: String, size: CGFloat, color: CGColor, center: CGPoint) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textPosition = CGPoint(x: center.x - bounds.width / 2 - bounds.minX,
                                   y: center.y - bounds.height / 2 - bounds.minY)
        CTLineDraw(line, ctx)
    }

    // MARK: - Writing

    private static func makeContext(on buffer: CVPixelBuffer) -> CGContext? {
        CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }

    private static func writeMovie(
        to url: URL, frames: Int, alpha: Bool, draw: (CGContext, Int) -> Void
    ) throws {
        // Written under a temporary name so an interrupted run never leaves a half file behind.
        let partial = url.deletingPathExtension().appendingPathExtension("partial.mov")
        try? FileManager.default.removeItem(at: partial)
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: alpha ? AVVideoCodecType.proRes4444 : AVVideoCodecType.proRes422LT,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(1_000) }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = makeContext(on: buffer) { draw(ctx, frame) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try FileManager.default.moveItem(at: partial, to: url)
    }

    private static func writeThumbnail(to url: URL, alpha: Bool, draw: (CGContext) -> Void) throws {
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        draw(ctx)
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
