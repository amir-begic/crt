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

    /// Guards everything below. A deck is loaded and stopped from the main thread (framing
    /// edits, overlay pads, teardown) and from the render thread (clip switches), while the
    /// render thread also syncs and samples it every frame. Recursive because the looper's
    /// status observation fires inside `load` when the looper is ready at once.
    private let stateLock = NSRecursiveLock()

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    /// One video output per looping replica. `AVPlayerLooper` plays *copies* of the template
    /// item, so an output attached to the template never receives frames; each replica needs
    /// its own. Only the replica currently playing produces new pixel buffers.
    private var videoOutputs: [AVPlayerItemVideoOutput] = []
    /// Watches the current looper until its replicas exist.
    private var looperStatusObservation: NSKeyValueObservation?
    private var currentSlot: MediaSlot?
    /// The live camera this deck shows, when its slot is a camera instead of a file.
    private var camera: CameraFeed?
    private var framing: CameraFraming?
    /// False while a camera deck still shows the picture from before the camera's first frame.
    private var showsCameraFrame = false

    /// Mirror and zoom of the camera picture this deck shows; nil while it plays a file, and
    /// while it still shows the previous picture because the camera hasn't delivered a frame
    /// (that picture isn't the camera's and must not be cropped or mirrored like it). Read on
    /// the render thread after `copyLatestPixelBuffer`.
    public var cameraFraming: CameraFraming? {
        stateLock.withLock { showsCameraFrame ? framing : nil }
    }

    // CVPixelBuffers are immutable IOSurface-backed frames; see BankFrameZeroCache.lock.
    private var lastPixelBuffer: CVPixelBuffer?
    private var currentRate: Float = 1.0
    private var stutterAnchorTime: CMTime?
    private var lastStutterStep: Int = -1

    public init(name: String) {
        self.name = name
        self.player.isMuted = true
        self.player.automaticallyWaitsToMinimizeStalling = false
        self.player.actionAtItemEnd = .none
    }

    public var loadedSlot: MediaSlot? { stateLock.withLock { currentSlot } }

    /// Loads a `MediaSlot` (preferring its hardware-cached ProRes `.mov`) with instant Frame-0 handoff.
    /// Returns false when the slot's file is missing: the deck then plays nothing, instead of
    /// carrying on with the clip it had before.
    @discardableResult
    public func load(slot: MediaSlot, frameZeroFallback: CVPixelBuffer? = nil) -> Bool {
        stateLock.withLock {
            currentSlot = slot
            stutterAnchorTime = nil
            lastStutterStep = -1
            showsCameraFrame = false

            if let f0 = frameZeroFallback {
                lastPixelBuffer = f0
            }

            framing = slot.isCamera ? slot.framing : nil
            if let deviceID = slot.cameraDeviceID {
                stopPlayer()
                let old = camera
                camera = CameraFeed.acquire(deviceID: deviceID)
                if let old { CameraFeed.release(old) }
                return true
            }
            releaseCamera()

            let path = slot.cachedProResPath ?? slot.sourcePath
            guard FileManager.default.fileExists(atPath: path) else {
                stopPlayer()
                if frameZeroFallback == nil { lastPixelBuffer = nil }
                return false
            }

            let asset = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let template = AVPlayerItem(asset: asset)

            stopPlayer()
            let newLooper = AVPlayerLooper(player: player, templateItem: template)
            looper = newLooper
            // The looper creates its replicas asynchronously; attach an output to each once it's ready.
            looperStatusObservation = newLooper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
                guard looper.status == .ready, let self else { return }
                self.stateLock.withLock {
                    // Ignore a late callback from a looper that a newer load() has already replaced.
                    guard looper === self.looper else { return }
                    self.attachVideoOutputs(to: looper.loopingPlayerItems)
                }
            }
            player.playImmediately(atRate: currentRate)
            return true
        }
    }

    /// Call with `stateLock` held.
    private func attachVideoOutputs(to replicas: [AVPlayerItem]) {
        videoOutputs = replicas.map { replica -> AVPlayerItemVideoOutput in
            if let existing = replica.outputs.compactMap({ $0 as? AVPlayerItemVideoOutput }).first {
                return existing
            }
            let output = Self.makeVideoOutput()
            replica.add(output)
            return output
        }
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
        stateLock.withLock {
            stopPlayer()
            releaseCamera()
            framing = nil
            showsCameraFrame = false
            currentSlot = nil
            lastPixelBuffer = nil
        }
    }

    /// Call with `stateLock` held.
    private func stopPlayer() {
        looperStatusObservation = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        videoOutputs = []
    }

    /// Call with `stateLock` held.
    private func releaseCamera() {
        if let old = camera {
            camera = nil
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
        stateLock.withLock {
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
    }

    /// Samples the newest `IOSurface`-backed `CVPixelBuffer` for the current vsync host time.
    /// Never waits for a frame; returns the last valid one if no new video frame arrived on this vsync.
    public func copyLatestPixelBuffer(forHostTime hostTime: CFTimeInterval) -> CVPixelBuffer? {
        stateLock.withLock {
            if let feed = camera {
                // Until the camera's first frame: the previous picture, so a pad press never
                // flashes black. `cameraFraming` stays nil for it.
                if let frame = feed.latestPixelBuffer() {
                    lastPixelBuffer = frame
                    showsCameraFrame = true
                }
                return lastPixelBuffer
            }
            for output in videoOutputs {
                let itemTime = output.itemTime(forHostTime: hostTime)
                if itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime),
                   let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    lastPixelBuffer = buffer
                    return buffer
                }
            }
            return lastPixelBuffer
        }
    }
}
