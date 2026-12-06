import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os

/// A capture device the user can put on a pad.
public struct CameraDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One of a camera's capture formats, as far as choosing between them goes.
public struct CameraCaptureFormat: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let maxFrameRate: Double

    public init(width: Int, height: Int, maxFrameRate: Double) {
        self.width = width
        self.height = height
        self.maxFrameRate = maxFrameRate
    }
}

/// A live camera as a frame source for the decks: always the newest frame, never a queue, so
/// the picture stays live. One feed per device is shared by every deck showing it (a device
/// can only be in one capture session), and runs while at least one deck holds it.
///
/// If the camera disappears mid-set the last frame stays on screen; when a device with the same
/// unique ID comes back it's picked up again.
public final class CameraFeed: @unchecked Sendable {
    public let deviceID: String

    // CVPixelBuffer isn't Sendable; the buffers are immutable IOSurface-backed frames published
    // under this lock (same reasoning as BankFrameZeroCache).
    private let latest = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)
    fileprivate let sessionQueue: DispatchQueue
    private let frameQueue: DispatchQueue
    private var session: AVCaptureSession?
    private var delegate: FrameDelegate?
    private var observers: [NSObjectProtocol] = []

    /// Without a session: only `ingest` delivers frames (tests).
    init(deviceID: String, startsCapture: Bool) {
        self.deviceID = deviceID
        sessionQueue = DispatchQueue(label: "crt.camera.session.\(deviceID)")
        frameQueue = DispatchQueue(label: "crt.camera.frames.\(deviceID)", qos: .userInteractive)
        guard startsCapture else { return }
        observeHotPlug()
        sessionQueue.async { [weak self] in self?.startSession() }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        let session = self.session
        sessionQueue.async { session?.stopRunning() }
    }

    /// The newest frame, or nil before the first one arrives. Never blocks.
    public func latestPixelBuffer() -> CVPixelBuffer? {
        latest.withLockUnchecked { $0 }
    }

    func ingest(_ buffer: CVPixelBuffer) {
        latest.withLockUnchecked { $0 = buffer }
    }

    // MARK: Shared feeds

    private struct Entry { let feed: CameraFeed; var holders: Int }
    private static let registry = OSAllocatedUnfairLock<[String: Entry]>(uncheckedState: [:])
    /// Tests swap this to get feeds that don't touch real hardware.
    nonisolated(unsafe) static var makeFeed: (String) -> CameraFeed = { CameraFeed(deviceID: $0, startsCapture: true) }

    /// The running feed for this device, started if no deck holds it yet. Pair with `release`.
    public static func acquire(deviceID: String) -> CameraFeed {
        registry.withLockUnchecked { feeds in
            if var entry = feeds[deviceID] {
                entry.holders += 1
                feeds[deviceID] = entry
                return entry.feed
            }
            let feed = makeFeed(deviceID)
            feeds[deviceID] = Entry(feed: feed, holders: 1)
            return feed
        }
    }

    /// Stops the feed once the last deck lets go of it.
    public static func release(_ feed: CameraFeed) {
        registry.withLockUnchecked { feeds in
            guard var entry = feeds[feed.deviceID], entry.feed === feed else { return }
            entry.holders -= 1
            feeds[feed.deviceID] = entry.holders > 0 ? entry : nil
        }
    }

    static var runningFeedCount: Int { registry.withLockUnchecked { $0.count } }

    // MARK: Capture format

    /// Cameras don't capture above this: more than the output shows only costs GPU time.
    private static let targetSize = OSAllocatedUnfairLock(initialState: (width: 1920, height: 1080))
    /// Capturing faster than the output draws is wasted too.
    static let maxFrameRate = 60.0
    /// Slower formats are only used when a camera has nothing else.
    static let minFrameRate = 24.0

    /// The output's render size. Cameras that are running switch to the format that fits it.
    public static func setTargetSize(width: Int, height: Int) {
        let changed = targetSize.withLock { size -> Bool in
            guard size.width != width || size.height != height else { return false }
            size = (width, height)
            return true
        }
        guard changed else { return }
        let feeds = registry.withLockUnchecked { $0.values.map(\.feed) }
        for feed in feeds {
            feed.sessionQueue.async { feed.applyBestFormat() }
        }
    }

    /// The format to capture in: the largest one at or below the output size (the highest
    /// frame rate up to 60 fps breaks a tie), or the smallest one when all are larger. Formats
    /// under 24 fps lose to any that reach it. Returns an index into `formats`.
    public static func bestFormatIndex(_ formats: [CameraCaptureFormat], targetWidth: Int, targetHeight: Int) -> Int? {
        let smooth = formats.indices.filter { formats[$0].maxFrameRate >= minFrameRate }
        let candidates = smooth.isEmpty ? Array(formats.indices) : smooth
        func area(_ i: Int) -> Int { formats[i].width * formats[i].height }
        func rate(_ i: Int) -> Double { min(formats[i].maxFrameRate, maxFrameRate) }
        let fitting = candidates.filter { formats[$0].width <= targetWidth && formats[$0].height <= targetHeight }
        if !fitting.isEmpty {
            return fitting.max { (area($0), rate($0)) < (area($1), rate($1)) }
        }
        return candidates.min { (area($0), -rate($0)) < (area($1), -rate($1)) }
    }

    /// Switches the device to the best format for the output size. Runs on `sessionQueue`.
    private func applyBestFormat() {
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { return }
        let formats = device.formats
        let described = formats.map { format -> CameraCaptureFormat in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let rate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return CameraCaptureFormat(width: Int(size.width), height: Int(size.height), maxFrameRate: rate)
        }
        let target = Self.targetSize.withLock { $0 }
        guard let index = Self.bestFormatIndex(described, targetWidth: target.width, targetHeight: target.height),
              (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        let format = formats[index]
        if device.activeFormat != format { device.activeFormat = format }
        // The fastest rate the format has, up to the output's.
        let rates = format.videoSupportedFrameRateRanges
        if let range = rates.filter({ $0.maxFrameRate <= Self.maxFrameRate + 0.5 }).max(by: { $0.maxFrameRate < $1.maxFrameRate })
            ?? rates.min(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            if let duration = Self.frameDuration(
                minFrameRate: range.minFrameRate,
                maxFrameRate: range.maxFrameRate,
                minFrameDuration: range.minFrameDuration
            ) {
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
        }
    }

    /// The frame duration to ask a frame-rate range for, or nil to leave the device's own.
    /// A range at or below the output's rate gets its own shortest duration, exactly as the
    /// device reports it: cameras run at 29.97 or 30.00003 fps, and a duration rebuilt from
    /// the rounded rate can fall outside the range, which AVFoundation answers with an
    /// Objective-C exception. Only a range that really spans 60 fps is asked for 1/60 s.
    static func frameDuration(minFrameRate: Double, maxFrameRate: Double, minFrameDuration: CMTime) -> CMTime? {
        if maxFrameRate <= Self.maxFrameRate + 0.5 {
            return minFrameDuration.isValid && minFrameDuration.seconds > 0 ? minFrameDuration : nil
        }
        guard minFrameRate <= Self.maxFrameRate else { return nil }
        return CMTime(value: 1, timescale: CMTimeScale(Self.maxFrameRate))
    }

    // MARK: Devices

    /// Cameras connected now: built-in, USB/external and Continuity Camera.
    public static func availableDevices() -> [CameraDevice] {
        discovery().devices.map { CameraDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    private static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
    }

    /// Asks for camera access the first time; true once it's allowed.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    // MARK: Capture

    private func startSession() {
        guard let device = AVCaptureDevice(uniqueID: deviceID),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .high
        guard session.canAddInput(input) else { session.commitConfiguration(); return }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ]
        output.alwaysDiscardsLateVideoFrames = true
        let delegate = FrameDelegate { [weak self] buffer in self?.ingest(buffer) }
        output.setSampleBufferDelegate(delegate, queue: frameQueue)
        guard session.canAddOutput(output) else { session.commitConfiguration(); return }
        session.addOutput(output)
        session.commitConfiguration()

        self.delegate = delegate
        self.session = session
        // After the session is set up: choosing a format puts the session on "input priority",
        // replacing the `.high` preset (which stays if the device can't be locked).
        applyBestFormat()
        session.startRunning()
    }

    private func observeHotPlug() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, (note.object as? AVCaptureDevice)?.uniqueID == self.deviceID else { return }
            self.sessionQueue.async {
                // The old session lost its input when the device went away; build a fresh one.
                self.session?.stopRunning()
                self.session = nil
                self.startSession()
            }
        })
    }
}

private final class FrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let onFrame: (CVPixelBuffer) -> Void

    init(onFrame: @escaping (CVPixelBuffer) -> Void) {
        self.onFrame = onFrame
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) { onFrame(buffer) }
    }
}
