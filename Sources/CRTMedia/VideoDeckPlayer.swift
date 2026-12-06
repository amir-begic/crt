import AVFoundation
import CoreMedia
import CoreVideo
import CRTCore
import Foundation
import os

/// Holds pre-decoded Frame-0 `IOSurface`-backed `CVPixelBuffer` instances in Unified Memory
/// for every pad in the active bank, enabling guaranteed 0-frame clip switching latency.
public final class BankFrameZeroCache: @unchecked Sendable {
    // CVPixelBuffer isn't Sendable, but the buffers are immutable IOSurface-backed frames that
    // are only read after being published under this lock, so unchecked access is safe.
    private let lock = OSAllocatedUnfairLock<[UUID: CVPixelBuffer]>(uncheckedState: [:])

    public init() {}

    public func prewarm(slots: [MediaSlot]) {
        for slot in slots {
            let path = slot.cachedProResPath ?? slot.sourcePath
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            Task.detached(priority: .utility) { [weak self] in
                if let buffer = await Self.extractFrameZeroBuffer(from: url) {
                    self?.lock.withLockUnchecked { $0[slot.id] = buffer }
                }
            }
        }
    }

    /// Like `prewarm`, but returns once these slots' first frames are decoded (or failed), so a
    /// set switch can wait until its opening clip shows at once.
    public func prewarmAndWait(slots: [MediaSlot]) async {
        await withTaskGroup(of: Void.self) { group in
            for slot in slots {
                let path = slot.cachedProResPath ?? slot.sourcePath
                guard frameZero(for: slot.id) == nil, FileManager.default.fileExists(atPath: path) else { continue }
                group.addTask { [weak self] in
                    if let buffer = await Self.extractFrameZeroBuffer(from: URL(fileURLWithPath: path)) {
                        self?.lock.withLockUnchecked { $0[slot.id] = buffer }
                    }
                }
            }
        }
    }

    /// Drops every first frame except these slots' (a 1080p frame is ~8 MB, so a show with
    /// several sets would otherwise keep all of them in memory).
    public func keepOnly(_ slotIDs: Set<UUID>) {
        lock.withLockUnchecked { cache in cache = cache.filter { slotIDs.contains($0.key) } }
    }

    public func frameZero(for slotID: UUID) -> CVPixelBuffer? {
        lock.withLockUnchecked { $0[slotID] }
    }

    public func clear() {
        lock.withLockUnchecked { $0.removeAll() }
    }

    private static func extractFrameZeroBuffer(from url: URL) async -> CVPixelBuffer? {
        let asset = AVURLAsset(url: url)
        guard let reader = try? AVAssetReader(asset: asset),
              let track = (try? await asset.loadTracks(withMediaType: .video))?.first else {
            return nil
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading(),
              let sample = output.copyNextSampleBuffer(),
              let imageBuffer = CMSampleBufferGetImageBuffer(sample) else {
            return nil
        }
        reader.cancelReading()
        return imageBuffer
    }
}

/// Zero-copy Unified Memory hardware video deck played through AVPlayer (IOSurface-backed BGRA frames).
/// Supports seamless looping, continuous BPM-locked variable playback speed (0.25x..4.0x),
/// and instantaneous beat-synced stutter jumps.
public final class VideoDeckPlayer: @unchecked Sendable {
    public let name: String

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    /// One video output per looping replica. `AVPlayerLooper` plays *copies* of the template
    /// item, so an output attached to the template never receives frames; each replica needs
    /// its own. Only the replica currently playing produces new pixel buffers.
    private let videoOutputs = OSAllocatedUnfairLock<[AVPlayerItemVideoOutput]>(initialState: [])
    /// Watches the current looper until its replicas exist.
    private var looperStatusObservation: NSKeyValueObservation?
    private var currentSlot: MediaSlot?
    /// The live camera this deck shows, when its slot is a camera instead of a file.
    private let camera = OSAllocatedUnfairLock<CameraFeed?>(uncheckedState: nil)
    private let framing = OSAllocatedUnfairLock<CameraFraming?>(initialState: nil)

    /// Mirror and zoom of the camera this deck shows; nil while it plays a file. Read on the
    /// render thread with each frame.
    public var cameraFraming: CameraFraming? { framing.withLock { $0 } }

    private var lastValidPixelBuffer: CVPixelBuffer?
    private var currentRate: Float = 1.0
    private var stutterAnchorTime: CMTime?
    private var lastStutterStep: Int = -1

    // See BankFrameZeroCache.lock: immutable frames handed between threads, unchecked is safe.
    private let pixelBufferLock = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)

    public init(name: String) {
        self.name = name
        self.player.isMuted = true
        self.player.automaticallyWaitsToMinimizeStalling = false
        self.player.actionAtItemEnd = .none
    }

    public var loadedSlot: MediaSlot? { currentSlot }

    /// Loads a `MediaSlot` (preferring its hardware-cached ProRes `.mov`) with instant Frame-0 handoff.
    public func load(slot: MediaSlot, frameZeroFallback: CVPixelBuffer? = nil) {
        currentSlot = slot
        stutterAnchorTime = nil
        lastStutterStep = -1

        if let f0 = frameZeroFallback {
            pixelBufferLock.withLockUnchecked { $0 = f0 }
            lastValidPixelBuffer = f0
        }

        framing.withLock { $0 = slot.isCamera ? slot.framing : nil }
        if let deviceID = slot.cameraDeviceID {
            stopPlayer()
            let feed = CameraFeed.acquire(deviceID: deviceID)
            if let old = camera.withLockUnchecked({ c -> CameraFeed? in defer { c = feed }; return c }) {
                CameraFeed.release(old)
            }
            return
        }
        releaseCamera()

        let path = slot.cachedProResPath ?? slot.sourcePath
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let template = AVPlayerItem(asset: asset)

        player.pause()
        looper?.disableLooping()
        player.removeAllItems()

        videoOutputs.withLock { $0 = [] }
        let newLooper = AVPlayerLooper(player: player, templateItem: template)
        self.looper = newLooper
        // The looper creates its replicas asynchronously; attach an output to each once it's ready.
        looperStatusObservation = newLooper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
            // Ignore a late callback from a looper that a newer load() has already replaced.
            guard looper.status == .ready, let self, looper === self.looper else { return }
            self.attachVideoOutputs(to: looper.loopingPlayerItems)
        }
        player.playImmediately(atRate: currentRate)
    }

    private func attachVideoOutputs(to replicas: [AVPlayerItem]) {
        let outputs = replicas.map { replica -> AVPlayerItemVideoOutput in
            if let existing = replica.outputs.compactMap({ $0 as? AVPlayerItemVideoOutput }).first {
                return existing
            }
            let output = Self.makeVideoOutput()
            replica.add(output)
            return output
        }
        videoOutputs.withLock { $0 = outputs }
    }

    private static func makeVideoOutput() -> AVPlayerItemVideoOutput {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ])
        output.suppressesPlayerRendering = true
        return output
    }

    public func stop() {
        stopPlayer()
        releaseCamera()
        framing.withLock { $0 = nil }
        currentSlot = nil
        pixelBufferLock.withLockUnchecked { $0 = nil }
    }

    private func stopPlayer() {
        looperStatusObservation = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        videoOutputs.withLock { $0 = [] }
    }

    private func releaseCamera() {
        if let old = camera.withLockUnchecked({ c -> CameraFeed? in defer { c = nil }; return c }) {
            CameraFeed.release(old)
        }
    }

    /// Updates playback rate smoothly to lock onto live Rekordbox BPM, and optionally applies
    /// beat-synced stutter loops (`1/8` or `1/16` note slices) while a K.O. II stutter pad is held.
    public func syncToClock(
        beat: BeatSnapshot,
        speedMultiplier: Double = 1.0,
        stutterDivision: Double? = nil
    ) {
        // A live camera has no tempo or loop to follow.
        guard let slot = currentSlot, !slot.isCamera else { return }

        let targetRate = Float(BeatMath.playbackRate(
            liveBPM: beat.bpm,
            clipNativeBPM: slot.nativeBPM,
            userSpeedMultiplier: speedMultiplier
        ))

        if abs(targetRate - currentRate) > 0.015 {
            currentRate = targetRate
            if player.timeControlStatus == .playing || player.rate > 0 {
                player.rate = targetRate
            }
        }

        // Instant zero-stall stutter loop (possible because ProRes is 100% intra-frame)
        if let div = stutterDivision, div > 0 {
            if stutterAnchorTime == nil {
                stutterAnchorTime = player.currentTime()
            }
            let step = Int(floor(beat.beatPosition / div))
            if step != lastStutterStep, let anchor = stutterAnchorTime {
                lastStutterStep = step
                player.seek(to: anchor, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        } else {
            stutterAnchorTime = nil
            lastStutterStep = -1
        }
    }

    /// Samples the newest `IOSurface`-backed `CVPixelBuffer` for the current vsync host time.
    /// Never blocks; returns the last valid frame if no new video frame arrived on this vsync.
    public func copyLatestPixelBuffer(forHostTime hostTime: CFTimeInterval) -> CVPixelBuffer? {
        if let feed = camera.withLockUnchecked({ $0 }) {
            // Until the camera's first frame: the previous picture, so a pad press never flashes black.
            if let frame = feed.latestPixelBuffer() {
                lastValidPixelBuffer = frame
                return frame
            }
            return pixelBufferLock.withLockUnchecked { $0 } ?? lastValidPixelBuffer
        }
        let outputs = videoOutputs.withLock { $0 }
        for output in outputs {
            let itemTime = output.itemTime(forHostTime: hostTime)
            if itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime),
               let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                lastValidPixelBuffer = buffer
                pixelBufferLock.withLockUnchecked { $0 = buffer }
                return buffer
            }
        }
        return pixelBufferLock.withLockUnchecked { $0 } ?? lastValidPixelBuffer
    }
}
