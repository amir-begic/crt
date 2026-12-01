import Foundation
import os

/// Rolling history of the onset-strength signal (one value per analyzer hop), shared from the
/// audio thread to the tempo detector.
///
/// The writer pushes into a fixed-size ring under an unfair lock without allocating; the reader
/// copies the most recent frames into its own preallocated buffer.
public final class OnsetHistory: @unchecked Sendable {
    /// Frames are timestamped on the `ProcessInfo.systemUptime` timeline (seconds), the same
    /// timeline the clock sources and render loop use.
    public struct Info: Sendable, Equatable {
        /// Number of frames copied into the destination buffer.
        public var count: Int
        /// Onset frames per second (sample rate / hop size).
        public var frameRate: Double
        /// Uptime of the newest copied frame.
        public var newestFrameTime: Double
    }

    private struct Storage {
        var ring: [Float]
        var writeIndex = 0
        var filled = 0
        var frameRate: Double = 0
        var newestFrameTime: Double = 0
    }

    public let capacity: Int
    private let lock: OSAllocatedUnfairLock<Storage>

    /// `capacity` frames; the default holds ~10.9 s at 48 kHz with a 256-sample hop.
    public init(capacity: Int = 2048) {
        self.capacity = capacity
        self.lock = OSAllocatedUnfairLock(initialState: Storage(ring: Array(repeating: 0, count: capacity)))
    }

    /// Appends one onset frame. Called from the audio thread.
    public func push(_ value: Float, frameTime: Double, frameRate: Double) {
        lock.withLock { s in
            s.ring[s.writeIndex] = value
            s.writeIndex += 1
            if s.writeIndex == capacity { s.writeIndex = 0 }
            s.filled = min(s.filled + 1, capacity)
            s.frameRate = frameRate
            s.newestFrameTime = frameTime
        }
    }

    /// Drops all frames, e.g. when the audio source changes.
    public func reset() {
        lock.withLock { s in
            s.writeIndex = 0
            s.filled = 0
        }
    }

    /// Copies up to `maxFrames` of the newest frames into `destination` in chronological order
    /// (oldest first). `destination` keeps its capacity, so steady-state reads don't allocate.
    public func copyNewest(maxFrames: Int, into destination: inout [Float]) -> Info {
        // Unchecked: the closure runs synchronously under the lock, so the inout capture is safe.
        lock.withLockUnchecked { s in
            let n = min(maxFrames, s.filled)
            destination.removeAll(keepingCapacity: true)
            var idx = s.writeIndex - n
            if idx < 0 { idx += capacity }
            for _ in 0..<n {
                destination.append(s.ring[idx])
                idx += 1
                if idx == capacity { idx = 0 }
            }
            return Info(count: n, frameRate: s.frameRate, newestFrameTime: s.newestFrameTime)
        }
    }
}
