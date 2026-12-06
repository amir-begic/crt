import AVFoundation
import CoreVideo
import CRTCore
@testable import CRTMedia
@testable import CRTUI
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

    // MARK: A whole set

    /// Hands one buffer of silence to the recorder, with a click (full scale) at frame `click`.
    static func sendSilence(_ recorder: SetRecorder, frames: Int, rate: Double, click: Int? = nil) {
        var samples = [Float](repeating: 0, count: frames * 2)
        if let click {
            samples[2 * click] = 1
            samples[2 * click + 1] = 1
        }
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

    /// When the first white frame is shown in `range` of the movie.
    static func flashTime(in asset: AVAsset, range: CMTimeRange) async throws -> Double? {
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.timeRange = range
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let first = CVPixelBufferGetBaseAddress(image)!.load(as: UInt8.self)
            if first > 128 { return CMSampleBufferGetPresentationTimeStamp(sample).seconds }
        }
        return nil
    }

    /// When the loudest sample (the click) sounds in `range` of the movie.
    static func clickTime(in asset: AVAsset, range: CMTimeRange) async throws -> Double? {
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1])
        reader.add(output)
        reader.timeRange = range
        reader.startReading()
        var loudest: (level: Float, time: Double)?
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let format = CMSampleBufferGetFormatDescription(sample),
                  let rate = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate else { continue }
            var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            for (i, v) in data.enumerated() where abs(v) > loudest?.level ?? 0.1 {
                loudest = (abs(v), start + Double(i) / rate)
            }
        }
        return loudest?.time
    }

    /// A whole 1 h set with an audio interface whose clock is 100 ppm off (a poor one; it would
    /// end 360 ms off the picture). A white frame and a click are recorded at the same moment
    /// 5 s in and 5 s before the end: in the movie they are still together at the end.
    ///
    /// Runs faster than real time: 2 pictures a second, silence for sound.
    @Test(arguments: [0.9999, 1.0001]) func soundStaysInSyncOverAOneHourSet(ratio: Double) async throws {
        let url = Self.tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let clock = FakeClock()
        let recorder = SetRecorder(url: url, width: 64, height: 36, now: { clock.now })
        let rate = 48_000.0, chunk = 512, length = 3600.0, fps = 2.0
        let chunkTime = Double(chunk) / rate / ratio   // host time between two buffers
        Self.sendSilence(recorder, frames: chunk, rate: rate)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            recorder.start(waitForAudio: 0) { error in error.map { c.resume(throwing: $0) } ?? c.resume() }
        }

        let start = clock.now
        let marks = [5.0, length - 5]
        var nextAudio = start
        for frame in 0..<Int(length * fps) {
            let t = start + Double(frame) / fps
            while nextAudio + chunkTime <= t {
                nextAudio += chunkTime
                clock.now = nextAudio
                // The buffer holds what was captured in the `chunkTime` before it arrived.
                let captureStart: Double = nextAudio - chunkTime
                var click: Int?
                for mark in marks where start + mark > captureStart && start + mark <= nextAudio {
                    let into: Double = (start + mark - captureStart) / chunkTime
                    click = min(chunk - 1, Int(into * Double(chunk)))
                }
                Self.sendSilence(recorder, frames: chunk, rate: rate, click: click)
            }
            clock.now = t
            recorder.drain()
            let buffer = try #require(recorder.nextFrameBuffer())
            Self.fill(buffer, gray: marks.contains(Double(frame) / fps) ? 255 : 0)
            recorder.frameRendered(buffer, at: t)
        }
        let summary = try await withCheckedThrowingContinuation { c in recorder.finish { c.resume(with: $0) } }
        #expect(summary.videoFrames == Int(length * fps))
        #expect(summary.droppedFrames == 0)

        let asset = AVURLAsset(url: url)
        var offsets: [Double] = []
        for mark in marks {
            let range = CMTimeRange(start: CMTime(seconds: mark - 2, preferredTimescale: 600),
                                    duration: CMTime(seconds: 4, preferredTimescale: 600))
            let flash = try #require(try await Self.flashTime(in: asset, range: range))
            let click = try #require(try await Self.clickTime(in: asset, range: range))
            offsets.append(click - flash)
        }
        #expect(abs(offsets[0]) < 0.025, "at the start the click is \(offsets[0]) s off the flash")
        #expect(abs(offsets[1]) < 0.025, "after 1 h the click is \(offsets[1]) s off the flash")
        #expect(abs(offsets[1] - offsets[0]) < 0.015, "the sound moved \(offsets[1] - offsets[0]) s against the picture in 1 h")
    }

    // MARK: Disk space

    @Test func diskStatusShowsFileSizeAndFreeSpaceAndSaysWhenToStop() {
        let fine = RecordingDiskStatus(fileBytes: 1_200_000_000, freeBytes: 212_000_000_000)
        #expect(fine.text == "\(RecordingDiskStatus.format(1_200_000_000)) · \(RecordingDiskStatus.format(212_000_000_000)) free")
        #expect(!fine.isLow && !fine.mustStop)
        let low = RecordingDiskStatus(fileBytes: 0, freeBytes: 2_000_000_000)
        #expect(low.isLow && !low.mustStop)
        #expect(RecordingDiskStatus(fileBytes: 0, freeBytes: 400_000_000).mustStop)
        let unknown = RecordingDiskStatus(fileBytes: 5_000, freeBytes: nil)
        #expect(unknown.text == RecordingDiskStatus.format(5_000))
        #expect(!unknown.isLow && !unknown.mustStop)
    }

    /// The file grows on disk while it records, so its size can be shown live.
    @Test func diskStatusReadsTheGrowingFile() async throws {
        let url = Self.tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = SetRecorder(url: url, width: 320, height: 180)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            recorder.start(waitForAudio: 0) { error in error.map { c.resume(throwing: $0) } ?? c.resume() }
        }
        var sizes: [Int64] = []
        for i in 0..<240 {
            recorder.drain()
            let buffer = try #require(recorder.nextFrameBuffer())
            // Noise, so the encoder has something to write.
            CVPixelBufferLockBaseAddress(buffer, [])
            arc4random_buf(CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            recorder.frameRendered(buffer, at: 50 + Double(i) / 60)
            if i % 60 == 59 {
                recorder.drain()
                sizes.append(RecordingDiskStatus.read(recordingAt: url).fileBytes)
            }
        }
        _ = try await withCheckedThrowingContinuation { c in recorder.finish { c.resume(with: $0) } }
        let status = RecordingDiskStatus.read(recordingAt: url)
        #expect(sizes.last! > sizes.first!, "sizes while recording: \(sizes)")
        #expect(status.fileBytes >= sizes.last!)
        #expect(status.freeBytes != nil)
    }
}
