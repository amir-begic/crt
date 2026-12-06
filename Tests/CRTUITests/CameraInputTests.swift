import CoreMedia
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
    @Test func deckReportsItsCamerasFraming() throws {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        #expect(deck.cameraFraming == nil)
        var slot = MediaSlot.camera(deviceID: "cam-4", name: "Cam", padIndex: 0)
        let feed = CameraFeed.acquire(deviceID: "cam-4")
        defer { CameraFeed.release(feed) }
        feed.ingest(try Self.frame(50))
        deck.load(slot: slot)
        _ = deck.copyLatestPixelBuffer(forHostTime: 0)
        #expect(deck.cameraFraming == CameraFraming())
        slot.cameraFraming = CameraFraming(mirrored: true, zoom: 2)
        deck.load(slot: slot)
        _ = deck.copyLatestPixelBuffer(forHostTime: 0)
        #expect(deck.cameraFraming == CameraFraming(mirrored: true, zoom: 2))
        #expect(CameraFeed.runningFeedCount == 1, "changing the framing keeps the same feed")
        deck.load(slot: MediaSlot(padIndex: 1, displayName: "clip", sourcePath: "/nonexistent.mov"))
        #expect(deck.cameraFraming == nil)
    }

    /// Until the camera's first frame the deck still shows the picture from before. That
    /// picture isn't the camera's, so it isn't cropped, mirrored or zoomed like it.
    @Test func thePictureBeforeTheFirstCameraFrameIsNotFramedAsCamera() throws {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        var slot = MediaSlot.camera(deviceID: "cam-5", name: "Cam", padIndex: 0)
        slot.cameraFraming = CameraFraming(mirrored: true, zoom: 2)
        let previous = try Self.frame(60)
        deck.load(slot: slot, frameZeroFallback: previous)
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) === previous)
        #expect(deck.cameraFraming == nil)

        let feed = CameraFeed.acquire(deviceID: "cam-5")
        defer { CameraFeed.release(feed) }
        let live = try Self.frame(70)
        feed.ingest(live)
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) === live)
        #expect(deck.cameraFraming == CameraFraming(mirrored: true, zoom: 2))
    }

    /// A deck whose clip file is missing plays nothing, instead of carrying on with the clip
    /// it had before under the new pad's name.
    @Test func loadingAMissingFileStopsTheDeck() throws {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        let feed = CameraFeed.acquire(deviceID: "cam-6")
        defer { CameraFeed.release(feed) }
        feed.ingest(try Self.frame(80))
        #expect(deck.load(slot: .camera(deviceID: "cam-6", name: "Cam", padIndex: 0)))
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) != nil)
        #expect(!deck.load(slot: MediaSlot(padIndex: 1, displayName: "gone", sourcePath: "/nonexistent.mov")))
        #expect(deck.copyLatestPixelBuffer(forHostTime: 0) == nil)
    }

    /// Loading, stopping and sampling a deck from several threads at once (the main thread
    /// and the render thread do) must not corrupt it.
    @Test func aDeckCanBeLoadedAndSampledFromSeveralThreads() throws {
        let deck = VideoDeckPlayer(name: "test")
        defer { deck.stop() }
        let frame = try Self.frame(90)
        let feed = CameraFeed.acquire(deviceID: "cam-7")
        defer { CameraFeed.release(feed) }
        feed.ingest(frame)
        let slots = [MediaSlot.camera(deviceID: "cam-7", name: "Cam", padIndex: 0),
                     MediaSlot(padIndex: 1, displayName: "gone", sourcePath: "/nonexistent.mov")]
        DispatchQueue.concurrentPerform(iterations: 2_000) { i in
            switch i % 4 {
            case 0: deck.load(slot: slots[(i / 4) % 2], frameZeroFallback: frame)
            case 1: _ = deck.copyLatestPixelBuffer(forHostTime: 0)
            case 2: deck.syncToClock(beat: .initial); _ = deck.cameraFraming; _ = deck.loadedSlot
            default: deck.stop()
            }
        }
        deck.stop()
        #expect(deck.loadedSlot == nil)
    }

    // MARK: Capture format

    /// The frame duration asked of the device is the range's own, not one rebuilt from its
    /// rounded rate: AVFoundation throws an Objective-C exception for a duration outside the
    /// range, and cameras report rates like 29.97 and 30.00003.
    @Test func frameDurationIsTheDevicesOwn() {
        let ntsc = CMTime(value: 1001, timescale: 30000)
        #expect(CameraFeed.frameDuration(minFrameRate: 29.97, maxFrameRate: 29.97, minFrameDuration: ntsc) == ntsc)
        let odd = CMTime(value: 333333, timescale: 10_000_000)
        #expect(CameraFeed.frameDuration(minFrameRate: 1, maxFrameRate: 30.00003, minFrameDuration: odd) == odd)
        let ntsc60 = CMTime(value: 1001, timescale: 60000)
        #expect(CameraFeed.frameDuration(minFrameRate: 59.94, maxFrameRate: 59.94, minFrameDuration: ntsc60) == ntsc60)
        // A range that spans 60 fps is capped at the output's rate.
        let fast = CMTime(value: 1, timescale: 120)
        #expect(CameraFeed.frameDuration(minFrameRate: 1, maxFrameRate: 120, minFrameDuration: fast)
                == CMTime(value: 1, timescale: 60))
        // A range entirely above 60 fps, or a broken one: leave the device as it is.
        #expect(CameraFeed.frameDuration(minFrameRate: 120, maxFrameRate: 240, minFrameDuration: fast) == nil)
        #expect(CameraFeed.frameDuration(minFrameRate: 30, maxFrameRate: 30, minFrameDuration: .invalid) == nil)
    }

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
