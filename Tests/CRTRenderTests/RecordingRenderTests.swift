import AVFoundation
import CRTCore
import CRTMedia
@testable import CRTRender
import Foundation
import Testing

/// While recording, the renderer draws each frame into the recorder too.
@Suite(.enabled(if: GPU.available, GPU.reason)) struct RecordingRenderTests {
    @Test func renderedFramesLandInTheRecording() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crt-rec-render-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = try MetalRenderEngine()
        let image = try PunchInRenderTests.testImage()
        // A smaller recording than the render: the frame is scaled into it.
        let recorder = SetRecorder(url: url, width: 640, height: 360)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            recorder.start(waitForAudio: 0) { error in error.map { c.resume(throwing: $0) } ?? c.resume() }
        }
        engine.setRecorder(recorder)

        var look = MasterShaderParams()
        look.proceduralOpacity = 0
        let params = look.evaluated(audio: .zero, beat: .initial, routes: [], activePunchIns: [:])
        for _ in 0..<8 {
            engine.renderFrame(hostTime: 0, params: params, audio: .zero, audioTextures: .empty, beat: .initial,
                               deckABuffer: image, deckBBuffer: nil, overlayBuffer: nil)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let rendered = try #require(engine.readMasterOutputForTesting())
        engine.setRecorder(nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        let summary = try await withCheckedThrowingContinuation { c in recorder.finish { c.resume(with: $0) } }
        #expect(summary.videoFrames == 8)

        // The recorded frame looks like the output: compare average brightness.
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let frame = try await generator.image(at: .zero).image
        let recordedMean = Self.meanBrightness(frame)
        var sum = 0.0
        for i in stride(from: 0, to: rendered.bgra.count, by: 4) {
            sum += (Double(rendered.bgra[i]) + Double(rendered.bgra[i + 1]) + Double(rendered.bgra[i + 2])) / 3
        }
        let renderedMean = sum / Double(rendered.bgra.count / 4)
        #expect(renderedMean > 10, "the test picture should not be black")
        #expect(abs(recordedMean - renderedMean) < 12, "recorded \(recordedMean) vs output \(renderedMean)")
    }

    static func meanBrightness(_ image: CGImage) -> Double {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
        }
        return sum / Double(w * h)
    }
}
