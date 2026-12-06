import AVFoundation
import CoreVideo
import CRTCore
import CRTMedia
import Foundation
import os
import Testing

/// The recorder writes picture and sound into one playable movie, in sync.
@Suite struct RecordingTests {
    final class FakeClock: @unchecked Sendable {
        private let t = OSAllocatedUnfairLock(initialState: 100.0)
        var now: Double { get { t.withLock { $0 } } set { t.withLock { $0 = newValue } } }
    }

    static func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crt-rec-\(UUID().uuidString).mov")
    }

    /// Hands `frames` of a 440 Hz stereo sine (interleaved Float32) to the recorder.
    static func sendAudio(_ recorder: SetRecorder, frames: Int, rate: Double, phase: inout Int) {
        var samples = [Float](repeating: 0, count: frames * 2)
        for f in 0..<frames {
            let v = Float(sin(2 * .pi * 440 * Double(phase + f) / rate)) * 0.5
            samples[2 * f] = v
            samples[2 * f + 1] = v
        }
        phase += frames
        let format = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            recorder.appendAudio(&list, frames: frames, format: format)
        }
    }

    static func fill(_ buffer: CVPixelBuffer, gray: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(gray), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
    }

    /// Records `seconds` at 60 fps with audio whose device clock runs `audioClockRatio` × real
    /// time (1 = exact), the way it arrives in a live set: one 512-frame buffer at a time.
    static func record(seconds: Double, audioClockRatio: Double = 1, url: URL) async throws -> SetRecorder.Summary {
        let clock = FakeClock()
        let recorder = SetRecorder(url: url, width: 320, height: 180, now: { clock.now })
        let rate = 48_000.0, chunk = 512
        var phase = 0
        sendAudio(recorder, frames: chunk, rate: rate, phase: &phase)   // tells the recorder the format
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            recorder.start(waitForAudio: 0) { error in error.map { c.resume(throwing: $0) } ?? c.resume() }
        }

        let start = clock.now
        var nextAudio = start
        for frame in 0..<Int(seconds * 60) {
            let t = start + Double(frame) / 60
            // Audio buffers that arrived up to this frame.
            while nextAudio + Double(chunk) / rate / audioClockRatio <= t {
                nextAudio += Double(chunk) / rate / audioClockRatio
                clock.now = nextAudio
                sendAudio(recorder, frames: chunk, rate: rate, phase: &phase)
            }
            clock.now = t
            let buffer = try #require(recorder.nextFrameBuffer())
            fill(buffer, gray: UInt8(frame % 200 + 20))
            recorder.frameRendered(buffer, at: t)
            try await Task.sleep(nanoseconds: 8_000_000)   // about real time (the encoder has 6 buffers)
        }
        return try await withCheckedThrowingContinuation { c in
            recorder.finish { c.resume(with: $0) }
        }
    }

    @Test func writesAPlayableMovieWithPictureAndSoundInSync() async throws {
        let url = Self.tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try await Self.record(seconds: 2, url: url)
        #expect(summary.hasAudio)
        #expect(summary.droppedFrames == 0)
        #expect(summary.videoFrames == 120)

        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 180))
        let videoRange = try await video.load(.timeRange)
        let audioRange = try await audio.load(.timeRange)
        #expect(abs(videoRange.duration.seconds - 2) < 0.05)
        #expect(abs(audioRange.start.seconds - videoRange.start.seconds) < 0.03, "sound starts with the picture")
        #expect(abs(audioRange.end.seconds - videoRange.end.seconds) < 0.025, "sound ends with the picture")
    }

    /// An audio interface whose clock runs 1 % slow or fast would end 40 ms off the picture
    /// after 4 s; the recorder adds or drops samples, so sound still ends with the picture.
    @Test(arguments: [0.99, 1.01]) func soundStaysInSyncWhenTheAudioClockDrifts(ratio: Double) async throws {
        let url = Self.tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await Self.record(seconds: 4, audioClockRatio: ratio, url: url)

        let asset = AVURLAsset(url: url)
        let videoEnd = try await #require(try await asset.loadTracks(withMediaType: .video).first).load(.timeRange).end.seconds
        let audioEnd = try await #require(try await asset.loadTracks(withMediaType: .audio).first).load(.timeRange).end.seconds
        #expect(abs(audioEnd - videoEnd) < 0.025, "audio ends \(audioEnd - videoEnd) s off the picture")
    }

    @Test func recordsPictureOnlyWithoutAudio() async throws {
        let url = Self.tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = SetRecorder(url: url, width: 64, height: 36)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            recorder.start(waitForAudio: 0) { error in error.map { c.resume(throwing: $0) } ?? c.resume() }
        }
        for i in 0..<10 {
            let buffer = try #require(recorder.nextFrameBuffer())
            Self.fill(buffer, gray: 128)
            recorder.frameRendered(buffer, at: 50 + Double(i) / 30)
            try await Task.sleep(nanoseconds: 8_000_000)
        }
        let summary = try await withCheckedThrowingContinuation { c in recorder.finish { c.resume(with: $0) } }
        #expect(!summary.hasAudio)
        #expect(summary.videoFrames == 10)
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).isEmpty)
    }
}
