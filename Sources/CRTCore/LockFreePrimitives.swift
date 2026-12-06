import Foundation
import os

/// Hands the newest snapshot from a real-time producer thread (CoreAudio / CoreMIDI / Clock)
/// to its readers: the Metal render thread and the 30 Hz UI refresh on the main thread.
///
/// The value is swapped and copied under a ~15 ns unfair lock, which is never held across
/// anything else. (It used to be three slots with only the indices locked. That is only safe
/// with a single reader: with two, one reader's slot could be handed back to the producer and
/// overwritten while the other was still copying it.) The name is kept for its call sites.
public final class TripleBuffer<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    public init(initialValue: Value) {
        self.lock = OSAllocatedUnfairLock(initialState: initialValue)
    }

    /// Publishes a new value from the producer thread.
    @inline(__always)
    public func publish(_ value: Value) {
        // The previous value comes back out, so it's released after the lock is dropped.
        let previous = lock.withLock { current -> Value in
            let previous = current
            current = value
            return previous
        }
        _ = previous
    }

    /// The most recently published value. Safe from any number of threads.
    @inline(__always)
    public func read() -> Value {
        lock.withLock { $0 }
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
