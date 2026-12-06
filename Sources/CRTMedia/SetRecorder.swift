import AVFoundation
import CoreMedia
import CoreVideo
import CRTCore
import Foundation
import os
import QuartzCore

/// Records the output picture and the set audio to a `.mov` (HEVC + AAC).
///
/// The render thread asks for a frame buffer (`nextFrameBuffer`), draws the output into it and
/// hands it back once the GPU is done (`frameRendered`). The audio thread hands over each
/// captured buffer (`appendAudio`). Everything is written on the recorder's own queue; when
/// the encoder falls behind, frames are dropped, never waited for, so the output keeps its
/// frame rate.
///
/// Picture and sound share one clock (`now`, host time in seconds). The sound track is one
/// continuous run of samples (the AAC encoder ignores gaps in timestamps), so the audio device's
/// clock drifting against host time is corrected in the samples: a few are repeated or dropped
/// per buffer (at most 1 %, inaudible), a stall is filled with silence, and audio that arrives
/// far ahead is dropped.
public final class SetRecorder: AudioRecordingSink, @unchecked Sendable {
    public struct Summary: Sendable {
        public let url: URL
        public let duration: Double
        public let videoFrames: Int
        public let droppedFrames: Int
        public let hasAudio: Bool
    }

    public enum RecorderError: LocalizedError {
        case cannotStart(String)
        public var errorDescription: String? {
            switch self { case .cannotStart(let why): return "Recording couldn't start: \(why)" }
        }
    }

    public let url: URL
    public let width: Int
    public let height: Int
    private let now: @Sendable () -> CFTimeInterval
    private let queue = DispatchQueue(label: "crt.recorder", qos: .userInitiated)

    // Queue-only state.
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var audioFormat: CMAudioFormatDescription?
    private var audioChannels = 0
    private var audioSampleRate: Double = 0
    private var sessionStart: CMTime?
    private var lastVideoTime: CMTime = .negativeInfinity
    private var audioStart: Double?
    private var audioFramesWritten: Int64 = 0
    private var videoFrames = 0
    private var finished = false

    /// Set once the writer is running, read on the render thread.
    private let pool = OSAllocatedUnfairLock<CVPixelBufferPool?>(uncheckedState: nil)
    private let dropped = OSAllocatedUnfairLock(initialState: 0)
    /// The first audio format seen before the writer exists, to set up a matching AAC track.
    private let seenAudio = OSAllocatedUnfairLock<(rate: Double, channels: Int)?>(initialState: nil)

    /// Frames waiting for the encoder beyond this are dropped.
    static let maxBuffersInFlight = 6
    /// Drift the sound may have before samples are added or dropped.
    static let driftTolerance = 0.005
    /// Beyond this the sound is out of step (a stall or a burst), not drifting.
    static let maxDriftCorrection = 0.100

    public init(url: URL, width: Int, height: Int,
                now: @escaping @Sendable () -> CFTimeInterval = { CACurrentMediaTime() }) {
        self.url = url
        self.width = width & ~1
        self.height = height & ~1
        self.now = now
    }

    /// Sets the file up. `waitForAudio`: how long to wait for the first audio buffer, so the
    /// sound track matches the capture's rate and channels; without audio by then it records
    /// picture only.
    public func start(waitForAudio: TimeInterval = 0.3, completion: @escaping @Sendable (Error?) -> Void) {
        queue.asyncAfter(deadline: .now() + waitForAudio) { [self] in
            // Stopped again before the wait was over: don't create a file nobody will close.
            guard !finished else {
                completion(RecorderError.cannotStart("stopped before it started"))
                return
            }
            do {
                try setUpWriter(audio: seenAudio.withLock { $0 })
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    private func setUpWriter(audio: (rate: Double, channels: Int)?) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let bitsPerSecond = Double(width * height) * 60 * 0.1
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(4_000_000, Int(bitsPerSecond)),
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ])
        guard writer.canAdd(video) else { throw RecorderError.cannotStart("no video track") }
        writer.add(video)

        if let audio {
            audioChannels = min(audio.channels, 2)
            audioSampleRate = audio.rate
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: audio.rate,
                AVNumberOfChannelsKey: audioChannels,
                AVEncoderBitRateKey: audioChannels == 1 ? 128_000 : 256_000
            ])
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
                var asbd = Self.interleavedFloat(rate: audio.rate, channels: audioChannels)
                CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                               magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                               formatDescriptionOut: &audioFormat)
            }
        }

        guard writer.startWriting() else {
            throw RecorderError.cannotStart(writer.error?.localizedDescription ?? "unknown error")
        }
        self.writer = writer
        self.videoInput = video
        self.adaptor = adaptor
        pool.withLockUnchecked { $0 = adaptor.pixelBufferPool }
    }

    // MARK: Picture (render thread → queue)

    /// A buffer to draw this frame into, or nil to skip it (not started yet, or the encoder is behind).
    public func nextFrameBuffer() -> CVPixelBuffer? {
        guard let pool = pool.withLockUnchecked({ $0 }) else { return nil }
        var buffer: CVPixelBuffer?
        let aux = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.maxBuffersInFlight] as CFDictionary
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux, &buffer)
        if status != kCVReturnSuccess {
            dropped.withLock { $0 += 1 }
            return nil
        }
        return buffer
    }

    /// The buffer from `nextFrameBuffer` holds the finished frame. `time`: when it was rendered.
    public func frameRendered(_ buffer: CVPixelBuffer, at time: CFTimeInterval) {
        queue.async { [self] in
            guard !finished, let writer, writer.status == .writing, let videoInput, let adaptor else { return }
            let pts = CMTime(seconds: time, preferredTimescale: 600_000)
            guard pts > lastVideoTime else { return }
            if sessionStart == nil {
                writer.startSession(atSourceTime: pts)
                sessionStart = pts
            }
            guard videoInput.isReadyForMoreMediaData, adaptor.append(buffer, withPresentationTime: pts) else {
                dropped.withLock { $0 += 1 }
                return
            }
            lastVideoTime = pts
            videoFrames += 1
        }
    }

    /// Picture only (tests and callers without a GPU path): stamps the frame with the clock now.
    public func frameRendered(_ buffer: CVPixelBuffer) {
        frameRendered(buffer, at: now())
    }

    // MARK: Sound (audio thread → queue)

    public func appendAudio(_ buffers: UnsafePointer<AudioBufferList>, frames: Int, format: AudioStreamBasicDescription) {
        guard frames > 0, format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { return }
        let arrived = now()
        let channels = Int(format.mChannelsPerFrame)
        seenAudio.withLock { if $0 == nil { $0 = (format.mSampleRate, channels) } }

        // Copy out (the capture reuses its buffer): interleaved Float32, at most two channels.
        let outChannels = min(channels, 2)
        var samples = [Float](repeating: 0, count: frames * outChannels)
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
        let nonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        samples.withUnsafeMutableBufferPointer { out in
            for c in 0..<outChannels {
                if nonInterleaved {
                    guard c < list.count, let data = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for f in 0..<frames { out[f * outChannels + c] = data[f] }
                } else {
                    guard let data = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
                    for f in 0..<frames { out[f * outChannels + c] = data[f * channels + c] }
                }
            }
        }
        // The buffer's first sample was captured about one buffer before it arrived.
        let start = arrived - Double(frames) / format.mSampleRate
        queue.async { [self] in writeAudio(samples, frames: frames, channels: outChannels, rate: format.mSampleRate, start: start) }
    }

    private func writeAudio(_ samples: [Float], frames: Int, channels: Int, rate: Double, start: Double) {
        guard !finished, let sessionStart, let audioInput, let audioFormat,
              channels == audioChannels, rate == audioSampleRate else { return }
        var samples = samples
        var frames = frames
        if let audioStart {
            // Positive: the sound has fallen behind the picture's clock.
            let lag = start - (audioStart + Double(audioFramesWritten) / rate)
            if lag > Self.maxDriftCorrection {
                let silence = Int(min(lag, 2) * rate)
                samples.insert(contentsOf: [Float](repeating: 0, count: silence * channels), at: 0)
                frames += silence
            } else if lag < -Self.maxDriftCorrection {
                return
            } else if abs(lag) > Self.driftTolerance {
                let step = min(Int(abs(lag) * rate), max(1, frames / 100))
                if lag > 0 {
                    samples.append(contentsOf: samples.suffix(channels).cycled(times: step))
                    frames += step
                } else {
                    samples.removeLast(step * channels)
                    frames -= step
                }
            }
        } else {
            // The sound starts where the picture does; earlier audio is dropped.
            let skip = Int(((sessionStart.seconds - start) * rate).rounded())
            guard skip < frames else { return }
            if skip > 0 {
                samples.removeFirst(skip * channels)
                frames -= skip
            }
            audioStart = start + Double(max(skip, 0)) / rate
        }
        let pts = CMTime(value: CMTimeValue(((audioStart ?? start) * rate).rounded()) + audioFramesWritten,
                         timescale: CMTimeScale(rate))
        // Only what reaches the track counts: a buffer the encoder didn't take leaves the sound
        // behind, and the next buffers make up for it with silence.
        guard audioInput.isReadyForMoreMediaData,
              let sample = Self.makeAudioSample(samples, frames: frames, format: audioFormat, pts: pts, rate: rate),
              audioInput.append(sample) else { return }
        audioFramesWritten += Int64(frames)
    }

    /// For tests that record faster than real time: waits until everything handed over so far
    /// is written, the encoders take more and a frame buffer is free.
    func drain() {
        queue.sync {
            while let writer, writer.status == .writing,
                  videoInput?.isReadyForMoreMediaData == false || audioInput?.isReadyForMoreMediaData == false {
                usleep(500)
            }
        }
        guard let pool = pool.withLockUnchecked({ $0 }) else { return }
        let aux = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.maxBuffersInFlight] as CFDictionary
        for _ in 0..<4000 {
            var buffer: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux, &buffer) == kCVReturnSuccess { return }
            usleep(500)
        }
    }

    private static func makeAudioSample(_ samples: [Float], frames: Int, format: CMAudioFormatDescription,
                                        pts: CMTime, rate: Double) -> CMSampleBuffer? {
        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: byteCount,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private static func interleavedFloat(rate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    }

    // MARK: Finish

    /// Closes the file. Work already queued (frames, audio) is written first.
    public func finish(completion: @escaping @Sendable (Result<Summary, Error>) -> Void) {
        queue.async { [self] in
            finished = true
            pool.withLockUnchecked { $0 = nil }
            guard let writer, writer.status == .writing else {
                completion(.failure(self.writer?.error ?? RecorderError.cannotStart("nothing was recorded")))
                return
            }
            guard let sessionStart else {
                writer.cancelWriting()
                completion(.failure(RecorderError.cannotStart("no frames reached the recorder")))
                return
            }
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            writer.endSession(atSourceTime: lastVideoTime)
            let summary = Summary(url: url, duration: (lastVideoTime - sessionStart).seconds, videoFrames: videoFrames,
                                  droppedFrames: dropped.withLock { $0 }, hasAudio: audioInput != nil)
            writer.finishWriting {
                if writer.status == .completed {
                    completion(.success(summary))
                } else {
                    completion(.failure(writer.error ?? RecorderError.cannotStart("writing failed")))
                }
            }
        }
    }

    /// For quitting: finishes and waits (up to `timeout`) so the file is playable.
    public func finishAndWait(timeout: TimeInterval = 5) {
        let done = DispatchSemaphore(value: 0)
        finish { _ in done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }
}

private extension Collection {
    /// This collection repeated `times` times.
    func cycled(times: Int) -> [Element] {
        (0..<times).flatMap { _ in self }
    }
}
