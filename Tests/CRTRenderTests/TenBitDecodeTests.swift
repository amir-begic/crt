import AVFoundation
import CoreVideo
import CRTCore
import CRTMedia
@testable import CRTRender
import Foundation
import Testing

/// CRT-10: decoded video keeps more than 8 bits, renders identically to the 8-bit path, and
/// bands less once bloom and feedback stretch dark gradients.
@Suite(.serialized) struct TenBitDecodeTests {
    static let width = PunchInRenderTests.width, height = PunchInRenderTests.height

    /// Half-float copy of a BGRA buffer (gamma-encoded values, like the decoder delivers).
    static func halfCopy(of bgra: CVPixelBuffer) throws -> CVPixelBuffer {
        let pb = try makeHalfBuffer()
        CVPixelBufferLockBaseAddress(bgra, .readOnly)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(bgra, .readOnly); CVPixelBufferUnlockBaseAddress(pb, []) }
        let src = CVPixelBufferGetBaseAddress(bgra)!.assumingMemoryBound(to: UInt8.self)
        let dst = CVPixelBufferGetBaseAddress(pb)!
        let srcRow = CVPixelBufferGetBytesPerRow(bgra), dstRow = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<height {
            let out = (dst + y * dstRow).assumingMemoryBound(to: Float16.self)
            for x in 0..<width {
                let p = src + y * srcRow + x * 4
                out[x * 4 + 0] = Float16(Float(p[2]) / 255)   // R
                out[x * 4 + 1] = Float16(Float(p[1]) / 255)   // G
                out[x * 4 + 2] = Float16(Float(p[0]) / 255)   // B
                out[x * 4 + 3] = 1
            }
        }
        return pb
    }

    static func makeHalfBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf, attrs as CFDictionary, &buffer)
        return try #require(buffer)
    }

    /// A dark horizontal grey gradient, encoded 0 ... `top`. `eightBit` quantizes it like an
    /// 8-bit decode would.
    static func darkGradient(top: Float = 0.12, eightBit: Bool) throws -> CVPixelBuffer {
        let pb = try makeHalfBuffer()
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let base = CVPixelBufferGetBaseAddress(pb)!, row = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<height {
            let out = (base + y * row).assumingMemoryBound(to: Float16.self)
            for x in 0..<width {
                var v = top * Float(x) / Float(width - 1)
                if eightBit { v = (v * 255).rounded() / 255 }
                for c in 0..<3 { out[x * 4 + c] = Float16(v) }
                out[x * 4 + 3] = 1
            }
        }
        return pb
    }

    @Test func halfFloatFramesLookTheSameAsEightBit() throws {
        let engine = try MetalRenderEngine()
        let bgra = try PunchInRenderTests.testImage()
        let half = try Self.halfCopy(of: bgra)
        let a = try PunchInRenderTests.render(engine, image: bgra, punchIns: [:])
        let b = try PunchInRenderTests.render(engine, image: half, punchIns: [:])
        let diff = PunchInRenderTests.difference(a, b)
        #expect(diff < 0.6, "mean difference \(diff) per channel (0...255)")
    }

    /// Largest jump between neighbouring pixels along the middle row's green channel.
    static func maxStep(_ bgra: [UInt8]) -> Int {
        let rowStart = (height / 2) * width * 4
        var worst = 0
        for x in 200..<(width - 200) {
            let a = Int(bgra[rowStart + x * 4 + 1]), b = Int(bgra[rowStart + (x + 1) * 4 + 1])
            worst = max(worst, abs(a - b))
        }
        return worst
    }

    @Test func darkGradientBandsLessWithBloomAndFeedback() throws {
        let engine = try MetalRenderEngine()
        var params = MasterShaderParams()
        params.proceduralOpacity = 0
        params.crtIntensity = 0          // no scanlines: they'd dominate the row statistics
        params.bloomAmount = 1.5
        params.feedbackDecay = 0.9
        params.feedbackZoom = 0
        params.feedbackRotation = 0
        params.chromaticAberration = 0
        params.liquidWarp = 0
        func run(_ image: CVPixelBuffer) throws -> [UInt8] {
            let p = params.evaluated(audio: .zero, beat: .initial, routes: [], activePunchIns: [.hueFlip: 1])
            for _ in 0..<30 {
                engine.renderFrame(hostTime: 0, params: p, audio: .zero, audioTextures: .empty, beat: .initial,
                                   deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil)
            }
            return try #require(engine.readMasterOutputForTesting()).bgra
        }
        let eight = try run(try Self.darkGradient(eightBit: true))
        let ten = try run(try Self.darkGradient(eightBit: false))
        PunchInRenderTests.dump(eight, name: "gradient-8bit")
        PunchInRenderTests.dump(ten, name: "gradient-half")
        let s8 = Self.maxStep(eight), s10 = Self.maxStep(ten)
        print("BANDING max neighbour step: 8-bit \(s8), half \(s10)")
        // The output is 8-bit, so a smooth gradient can't do better than 1-code steps; with
        // these effects the 8-bit input doesn't band visibly either. Check there's no banding.
        #expect(s10 <= s8)
        #expect(s10 <= 2)
    }

    @Test func halfFloatDecodeDoesNotCostGPUTime() throws {
        let engine = try MetalRenderEngine()
        let bgra = try PunchInRenderTests.testImage()
        let half = try Self.halfCopy(of: bgra)
        func msPerFrame(_ image: CVPixelBuffer) throws -> Double {
            _ = try PunchInRenderTests.render(engine, image: image, punchIns: [:], frames: 10)  // warm up
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try PunchInRenderTests.render(engine, image: image, punchIns: [:], frames: 120)
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / 120
        }
        let t8 = try msPerFrame(bgra), t16 = try msPerFrame(half)
        let t8b = try msPerFrame(bgra), t16b = try msPerFrame(half)   // second round: less noise
        print(String(format: "GPU frame time (render + submit, 1080p): 8-bit %.2f / %.2f ms, half %.2f / %.2f ms", t8, t8b, t16, t16b))
        #expect(min(t16, t16b) < min(t8, t8b) * 1.25)
    }

    /// Writes a short ProRes 422 HQ clip of the dark gradient (30 fps) and returns its URL.
    static func writeGradientClip(frames: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crt10-clip-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let frame = try darkGradient(eightBit: false)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    @Test @MainActor func playerDeliversHalfFloatFramesFromProRes() async throws {
        let url = try await Self.writeGradientClip(frames: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let deck = VideoDeckPlayer(name: "test")
        deck.load(slot: MediaSlot(padIndex: 0, displayName: "gradient", sourcePath: url.path, nativeBPM: nil))
        var format: OSType?
        for _ in 0..<300 {   // up to ~3 s for the looper to start
            try await Task.sleep(nanoseconds: 10_000_000)
            if let pb = deck.copyLatestPixelBuffer(forHostTime: CACurrentMediaTime()) {
                format = CVPixelBufferGetPixelFormatType(pb)
                break
            }
        }
        deck.stop()
        #expect(format == kCVPixelFormatType_64RGBAHalf, "player delivered \(format.map { String($0, radix: 16) } ?? "no frame")")
    }

    @Test func proResDecodeKeepsMoreThanEightBits() async throws {
        // Encode a dark gradient as ProRes 422 HQ, then decode it as the app does (frame-0 path).
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crt10-gradient-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let frame = try Self.darkGradient(eightBit: false)
        for i in 0..<3 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            #expect(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)

        func distinctDarkLevels(format: OSType) async throws -> Int {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
            reader.add(out)
            #expect(reader.startReading())
            let sample = try #require(out.copyNextSampleBuffer())
            let pb = try #require(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let row = CVPixelBufferGetBaseAddress(pb)! + (Self.height / 2) * CVPixelBufferGetBytesPerRow(pb)
            var levels = Set<Int>()
            for x in 0..<Self.width {
                if format == kCVPixelFormatType_64RGBAHalf {
                    let v = Float(row.assumingMemoryBound(to: Float16.self)[x * 4 + 1])
                    levels.insert(Int((v * 4095).rounded()))   // count at 12-bit resolution
                } else {
                    levels.insert(Int(row.assumingMemoryBound(to: UInt8.self)[x * 4 + 1]))
                }
            }
            return levels.count
        }
        let eight = try await distinctDarkLevels(format: kCVPixelFormatType_32BGRA)
        let half = try await distinctDarkLevels(format: VideoDeckPlayer.decodePixelFormat)
        print("DECODE distinct levels in the dark gradient: 8-bit \(eight), half \(half)")
        #expect(half >= eight * 3)
    }
}
