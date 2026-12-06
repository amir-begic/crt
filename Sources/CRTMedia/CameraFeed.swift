import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os

/// A capture device the user can put on a pad.
public struct CameraDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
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
    private let sessionQueue: DispatchQueue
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
