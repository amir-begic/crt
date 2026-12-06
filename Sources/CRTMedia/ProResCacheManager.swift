import AVFoundation
import CoreGraphics
import CRTCore
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Quality profile for the ProRes ingest cache.
public enum ProResCacheProfile: String, Codable, CaseIterable, Sendable {
    /// ~45 Mbps @ 1080p30 — ultra-lean disk footprint, 100% intra-frame hardware decode.
    case proxy = "ProRes 422 Proxy"
    /// ~100 Mbps @ 1080p30 — broadcast 10-bit fidelity, ideal balance for 1080p60/4K60 live sets.
    case lt    = "ProRes 422 LT"

    var codecType: AVVideoCodecType {
        switch self {
        case .proxy: return .proRes422Proxy
        case .lt:    return .proRes422LT
        }
    }
}

/// Manages automatic background transcoding of imported videos into intra-frame Apple ProRes
/// (ProRes 422 Proxy/LT for base clips, ProRes 4444 for alpha overlays) using Apple Silicon's
/// dedicated hardware Media Engine, plus thumbnail extraction for the K.O. II pad mirror.
public final class ProResCacheManager: @unchecked Sendable {
    public let cacheDirectory: URL
    public let thumbnailDirectory: URL
    public var profile: ProResCacheProfile = .lt

    private let liveLock = OSAllocatedUnfairLock(initialState: false)
    private let queue = DispatchQueue(label: "local.dj.crt.prores.ingest", qos: .utility)

    public var isLiveLocked: Bool {
        get { liveLock.withLock { $0 } }
        set { liveLock.withLock { $0 = newValue } }
    }

    public init(baseCacheURL: URL? = nil) {
        let root: URL
        if let custom = baseCacheURL {
            root = custom
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            root = caches.appendingPathComponent("local.dj.crt/ProResCache", isDirectory: true)
        }
        self.cacheDirectory = root
        self.thumbnailDirectory = root.appendingPathComponent("Thumbnails", isDirectory: true)

        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true)
    }

    /// Imports and auto-optimizes a video clip into the hardware ProRes cache.
    /// Rejects background transcode work if `LIVE LOCK` is active to protect Rekordbox & live FPS.
    public func ingestClip(
        from sourceURL: URL,
        padIndex: Int,
        preserveAlpha: Bool = false,
        nativeBPM: Double? = 128.0
    ) async throws -> MediaSlot {
        guard !isLiveLocked else {
            throw NSError(domain: "CRTMedia", code: 100, userInfo: [
                NSLocalizedDescriptionKey: "LIVE LOCK is active. Disable LIVE LOCK to import and transcode new clips."
            ])
        }

        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw NSError(domain: "CRTMedia", code: 101, userInfo: [
                NSLocalizedDescriptionKey: "No video track found in \(sourceURL.lastPathComponent)"
            ])
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let nominalFPS = try await videoTrack.load(.nominalFrameRate)
        let fps = Double(nominalFPS > 1 ? nominalFPS : 30.0)
        let durationSec = max(0.1, CMTimeGetSeconds(duration))

        let slotID = UUID()
        let codec: AVVideoCodecType = preserveAlpha ? .proRes4444 : profile.codecType
        let outputURL = cacheDirectory.appendingPathComponent("\(slotID.uuidString).mov")
        let thumbURL = thumbnailDirectory.appendingPathComponent("\(slotID.uuidString).png")

        try await transcodeToProRes(
            asset: asset,
            videoTrack: videoTrack,
            naturalSize: naturalSize,
            codec: codec,
            destinationURL: outputURL
        )

        let thumbPath = await generateThumbnail(from: outputURL, destinationURL: thumbURL)

        return MediaSlot(
            id: slotID,
            padIndex: padIndex,
            displayName: sourceURL.deletingPathExtension().lastPathComponent,
            sourcePath: sourceURL.path,
            cachedProResPath: outputURL.path,
            hasAlpha: preserveAlpha,
            nativeBPM: nativeBPM,
            loopBars: max(1, Int(round((durationSec * (nativeBPM ?? 128.0)) / 240.0))),
            frameRate: fps,
            durationSeconds: durationSec,
            thumbnailPath: thumbPath
        )
    }

    private func transcodeToProRes(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        naturalSize: CGSize,
        codec: AVVideoCodecType,
        destinationURL: URL
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)

        let reader = try AVAssetReader(asset: asset)
        let readerOutputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerOutputSettings)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            throw NSError(domain: "CRTMedia", code: 102, userInfo: [
                NSLocalizedDescriptionKey: "Cannot attach AVAssetReaderTrackOutput"
            ])
        }
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mov)
        let width = max(2, Int(abs(naturalSize.width)))
        let height = max(2, Int(abs(naturalSize.height)))
        let writerInputSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerInputSettings)
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else {
            throw NSError(domain: "CRTMedia", code: 103, userInfo: [
                NSLocalizedDescriptionKey: "Cannot attach ProRes AVAssetWriterInput"
            ])
        }
        writer.add(writerInput)

        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "CRTMedia", code: 104)
        }
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "CRTMedia", code: 105)
        }
        writer.startSession(atSourceTime: .zero)

        // AVFoundation's reader/writer objects aren't Sendable. They're only used from `queue`
        // (requestMediaDataWhenReady calls back serially there), so carrying them in an
        // unchecked box is safe.
        struct TranscodeSession: @unchecked Sendable {
            let reader: AVAssetReader
            let readerOutput: AVAssetReaderTrackOutput
            let writer: AVAssetWriter
            let writerInput: AVAssetWriterInput
        }
        let session = TranscodeSession(reader: reader, readerOutput: readerOutput, writer: writer, writerInput: writerInput)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var hasCompleted = false
            session.writerInput.requestMediaDataWhenReady(on: queue) {
                let reader = session.reader, readerOutput = session.readerOutput
                let writer = session.writer, writerInput = session.writerInput
                while writerInput.isReadyForMoreMediaData && !hasCompleted {
                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        if !writerInput.append(sampleBuffer) {
                            hasCompleted = true
                            reader.cancelReading()
                            writerInput.markAsFinished()
                            continuation.resume(throwing: writer.error ?? NSError(domain: "CRTMedia", code: 106))
                            return
                        }
                    } else {
                        hasCompleted = true
                        writerInput.markAsFinished()
                        // No more samples is the end of the clip only if the reader got there;
                        // a read error part-way (a damaged file, a drive pulled) ends the same
                        // way and would otherwise leave a cut-short clip that looks imported.
                        if reader.status == .failed || reader.status == .cancelled {
                            writer.cancelWriting()
                            try? FileManager.default.removeItem(at: destinationURL)
                            continuation.resume(throwing: reader.error ?? NSError(domain: "CRTMedia", code: 108, userInfo: [
                                NSLocalizedDescriptionKey: "The clip could not be read to the end"
                            ]))
                            return
                        }
                        writer.finishWriting {
                            if writer.status == .completed {
                                continuation.resume(returning: ())
                            } else {
                                continuation.resume(throwing: writer.error ?? NSError(domain: "CRTMedia", code: 107))
                            }
                        }
                        return
                    }
                }
            }
        }
    }

    private func generateThumbnail(from videoURL: URL, destinationURL: URL) async -> String? {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)

        do {
            let cgImage = try await generator.image(at: .zero).image
            guard let dest = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            return CGImageDestinationFinalize(dest) ? destinationURL.path : nil
        } catch {
            return nil
        }
    }
}
