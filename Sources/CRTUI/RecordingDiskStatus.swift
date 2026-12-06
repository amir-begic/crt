import Foundation

/// How big the recording is so far and how much room is left on its disk; shown next to the
/// rec key while recording.
public struct RecordingDiskStatus: Equatable, Sendable {
    public let fileBytes: Int64
    /// nil when the volume doesn't report it.
    public let freeBytes: Int64?

    /// Below this the free space is shown as a warning (about 20 min of 1080p left).
    static let lowFreeBytes: Int64 = 3_000_000_000
    /// Below this the recording is stopped, so the file can still be closed and stays playable.
    static let stopFreeBytes: Int64 = 500_000_000

    public init(fileBytes: Int64, freeBytes: Int64?) {
        self.fileBytes = fileBytes
        self.freeBytes = freeBytes
    }

    public var isLow: Bool { freeBytes.map { $0 < Self.lowFreeBytes } ?? false }
    public var mustStop: Bool { freeBytes.map { $0 < Self.stopFreeBytes } ?? false }

    /// "1.2 GB · 212 GB free"
    public var text: String {
        let file = Self.format(fileBytes)
        guard let freeBytes else { return file }
        return "\(file) · \(Self.format(freeBytes)) free"
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Free space on the volume that holds `folder`.
    static func freeBytes(in folder: URL) -> Int64? {
        // A fresh URL: resource values are cached on the URL object.
        try? URL(fileURLWithPath: folder.path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    /// The state of the recording being written to `url`.
    static func read(recordingAt url: URL) -> RecordingDiskStatus {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return RecordingDiskStatus(fileBytes: size, freeBytes: freeBytes(in: url.deletingLastPathComponent()))
    }
}
