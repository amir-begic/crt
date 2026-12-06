import CoreVideo
import CRTCore
@testable import CRTMedia
import Foundation
import Testing

/// A camera on a pad plays through the same decks as a clip file. Feeds here never touch real
/// hardware: frames are pushed in with `ingest`.
@Suite(.serialized) struct CameraInputTests {
    init() {
        CameraFeed.makeFeed = { CameraFeed(deviceID: $0, startsCapture: false) }
    }

    static func frame(_ value: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ]
        CVPixelBufferCreate(nil, 16, 9, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        memset(CVPixelBufferGetBaseAddress(pb), Int32(value), CVPixelBufferGetDataSize(pb))
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    @Test func deckShowsTheNewestCameraFrame() throws {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        let earlier = try Self.frame(10)
        deck.load(slot: .camera(deviceID: "cam-1", name: "Cam", padIndex: 0), frameZeroFallback: earlier)
        // Before the camera's first frame the deck keeps the previous picture.
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) === earlier)

        let feed = CameraFeed.acquire(deviceID: "cam-1")
        defer { CameraFeed.release(feed) }
        let first = try Self.frame(20), second = try Self.frame(30)
        feed.ingest(first)
        feed.ingest(second)
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) === second)
    }

    /// A crossfade between two pads with the same camera uses one capture session.
    @Test func decksShareOneFeedPerCameraAndStopItWhenDone() throws {
        let deckA = VideoDeckPlayer(name: "A"), deckB = VideoDeckPlayer(name: "B")
        deckA.load(slot: .camera(deviceID: "cam-2", name: "Cam", padIndex: 0))
        deckB.load(slot: .camera(deviceID: "cam-2", name: "Cam", padIndex: 1))
        #expect(CameraFeed.runningFeedCount == 1)

        let frame = try Self.frame(40)
        let feed = CameraFeed.acquire(deviceID: "cam-2")
        feed.ingest(frame)
        CameraFeed.release(feed)
        #expect(deckA.copyLatestPixelBuffer(forHostTime: 0) === frame)
        #expect(deckB.copyLatestPixelBuffer(forHostTime: 0) === frame)

        // Loading a clip file lets go of the camera; stopping the other deck stops the feed.
        deckA.load(slot: MediaSlot(padIndex: 2, displayName: "clip", sourcePath: "/nonexistent.mov"))
        #expect(CameraFeed.runningFeedCount == 1)
        deckB.stop()
        #expect(CameraFeed.runningFeedCount == 0)
        deckA.stop()
    }

    /// Camera slots have no file: the first-frame cache skips them instead of failing.
    @Test func frameZeroCacheIgnoresCameraSlots() async {
        let cache = BankFrameZeroCache()
        let slot = MediaSlot.camera(deviceID: "cam-3", name: "Cam", padIndex: 0)
        await cache.prewarmAndWait(slots: [slot])
        #expect(cache.frameZero(for: slot.id) == nil)
    }

    /// A deck says how its camera is framed, so the renderer can crop, mirror and zoom it; a
    /// clip file has no framing and is shown as it is.
    @Test func deckReportsItsCamerasFraming() {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        #expect(deck.cameraFraming == nil)
        var slot = MediaSlot.camera(deviceID: "cam-4", name: "Cam", padIndex: 0)
        deck.load(slot: slot)
        #expect(deck.cameraFraming == CameraFraming())
        slot.cameraFraming = CameraFraming(mirrored: true, zoom: 2)
        deck.load(slot: slot)
        #expect(deck.cameraFraming == CameraFraming(mirrored: true, zoom: 2))
        #expect(CameraFeed.runningFeedCount == 1, "changing the framing keeps the same feed")
        deck.load(slot: MediaSlot(padIndex: 1, displayName: "clip", sourcePath: "/nonexistent.mov"))
        #expect(deck.cameraFraming == nil)
    }

    // MARK: Capture format

    static let formats = [
        CameraCaptureFormat(width: 640, height: 480, maxFrameRate: 30),
        CameraCaptureFormat(width: 1280, height: 720, maxFrameRate: 30),
        CameraCaptureFormat(width: 1280, height: 720, maxFrameRate: 60),
        CameraCaptureFormat(width: 1920, height: 1080, maxFrameRate: 30),
        CameraCaptureFormat(width: 3840, height: 2160, maxFrameRate: 30),
    ]

    @Test func capturesAtTheLargestFormatTheOutputCanShow() {
        #expect(CameraFeed.bestFormatIndex(Self.formats, targetWidth: 1920, targetHeight: 1080) == 3)
        #expect(CameraFeed.bestFormatIndex(Self.formats, targetWidth: 3840, targetHeight: 2160) == 4)
        // A 1440p output: 1080p is the largest that fits, not 4K.
        #expect(CameraFeed.bestFormatIndex(Self.formats, targetWidth: 2560, targetHeight: 1440) == 3)
    }

    @Test func atTheSameSizeTheFasterFormatWins() {
        #expect(CameraFeed.bestFormatIndex(Self.formats, targetWidth: 1280, targetHeight: 720) == 2)
        // Above 60 fps is no better than 60: the first of the two stays.
        let fast = [CameraCaptureFormat(width: 1280, height: 720, maxFrameRate: 60),
                    CameraCaptureFormat(width: 1280, height: 720, maxFrameRate: 120)]
        #expect(CameraFeed.bestFormatIndex(fast, targetWidth: 1280, targetHeight: 720) == 0)
    }

    @Test func aCameraWithOnlyLargerFormatsUsesItsSmallest() {
        let large = [CameraCaptureFormat(width: 3840, height: 2160, maxFrameRate: 30),
                     CameraCaptureFormat(width: 2560, height: 1440, maxFrameRate: 30)]
        #expect(CameraFeed.bestFormatIndex(large, targetWidth: 1280, targetHeight: 720) == 1)
    }

    @Test func slowFormatsAreTheLastResort() {
        let formats = [CameraCaptureFormat(width: 1920, height: 1080, maxFrameRate: 5),
                       CameraCaptureFormat(width: 1280, height: 720, maxFrameRate: 30)]
        #expect(CameraFeed.bestFormatIndex(formats, targetWidth: 1920, targetHeight: 1080) == 1)
        let onlySlow = [CameraCaptureFormat(width: 1920, height: 1080, maxFrameRate: 5)]
        #expect(CameraFeed.bestFormatIndex(onlySlow, targetWidth: 1920, targetHeight: 1080) == 0)
        #expect(CameraFeed.bestFormatIndex([], targetWidth: 1920, targetHeight: 1080) == nil)
    }
}
