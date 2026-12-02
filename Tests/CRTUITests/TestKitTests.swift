import AVFoundation
import CRTMedia
import Foundation
import Testing

@Suite struct TestKitTests {
    /// The `--test-kit` media: 12 clips + 12 alpha overlays that AVFoundation can play back.
    @Test func generatesPlayableClipsAndOverlaysForEveryPad() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("crt-testkit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let kit = try await TestKitGenerator.make(in: dir)
        #expect(kit.clips.map(\.padIndex) == Array(0..<12))
        #expect(kit.overlays.map(\.padIndex) == Array(0..<12))
        #expect(kit.overlays.allSatisfy(\.hasAlpha) && !kit.clips.contains(where: \.hasAlpha))
        #expect(kit.clips[6].displayName == "test A 7" && kit.overlays[9].displayName == "test B .")

        for slot in [kit.clips[0], kit.overlays[11]] {
            let asset = AVURLAsset(url: URL(fileURLWithPath: try #require(slot.cachedProResPath)))
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - 3.75) < 0.05) // two bars at 128 BPM
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 960, height: 540))
            #expect(FileManager.default.fileExists(atPath: try #require(slot.thumbnailPath)))
        }

        // A second call reuses the files and gives the same slot IDs.
        let again = try await TestKitGenerator.make(in: dir)
        #expect(again.clips.map(\.id) == kit.clips.map(\.id))
    }
}

