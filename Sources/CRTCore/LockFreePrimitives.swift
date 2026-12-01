import Foundation
import os

/// Wait-free-friendly triple buffer for passing immutable snapshots between
/// real-time producer threads (CoreAudio / CoreMIDI / Clock) and the Metal render thread.
///
/// The producer writes to its private back slot and swaps indices under a ~15ns unfair lock.
/// The consumer grabs the latest published slot via `read()` without heap allocations.
public final class TripleBuffer<Value: Sendable>: @unchecked Sendable {
    private struct Indices {
        var front: Int = 0
        var middle: Int = 1
        var back: Int = 2
        var hasNewData: Bool = false
    }

    private var slots: [Value]
    private let lock = OSAllocatedUnfairLock(initialState: Indices())

    public init(initialValue: Value) {
        self.slots = [initialValue, initialValue, initialValue]
    }

    /// Publishes a new value from the producer thread.
    @inline(__always)
    public func publish(_ value: Value) {
        let backIdx = lock.withLock { $0.back }
        slots[backIdx] = value
        lock.withLock { state in
            swap(&state.back, &state.middle)
            state.hasNewData = true
        }
    }

    /// Reads the newest available value on the consumer thread.
    /// Returns the most recently published snapshot (or the previous front snapshot if unchanged).
    @inline(__always)
    public func read() -> Value {
        let frontIdx: Int = lock.withLock { state in
            if state.hasNewData {
                swap(&state.front, &state.middle)
                state.hasNewData = false
            }
            return state.front
        }
        return slots[frontIdx]
    }
}

/// Fixed-capacity ring buffer for passing discrete real-time events (e.g. CoreMIDI messages)
/// from a high-priority callback thread to the Metal render / engine thread without allocations.
public final class EventRingBuffer<Element: Sendable>: @unchecked Sendable {
    private struct Storage {
        var buffer: [Element?]
        var head: Int = 0
        var tail: Int = 0
        var count: Int = 0
        let capacity: Int

        init(capacity: Int) {
            self.capacity = max(8, capacity)
            self.buffer = Array(repeating: nil, count: self.capacity)
        }
    }

    private let lock: OSAllocatedUnfairLock<Storage>

    public init(capacity: Int = 256) {
        self.lock = OSAllocatedUnfairLock(initialState: Storage(capacity: capacity))
    }

    /// Pushes an element without blocking; if full, drops the oldest item so fresh triggers always win.
    @discardableResult
    public func push(_ element: Element) -> Bool {
        lock.withLock { s in
            if s.count == s.capacity {
                // Overwrite oldest event to preserve lowest possible live latency
                s.head = (s.head + 1) % s.capacity
                s.count -= 1
            }
            s.buffer[s.tail] = element
            s.tail = (s.tail + 1) % s.capacity
            s.count += 1
            return true
        }
    }

    /// Drains all queued events into `destination` without allocating if `destination` already has capacity.
    public func drain(into destination: inout [Element]) {
        destination.removeAll(keepingCapacity: true)
        // Unchecked: the closure runs synchronously under the lock, so the inout capture is safe.
        lock.withLockUnchecked { s in
            while s.count > 0 {
                if let item = s.buffer[s.head] {
                    destination.append(item)
                    s.buffer[s.head] = nil
                }
                s.head = (s.head + 1) % s.capacity
                s.count -= 1
            }
        }
    }
}
