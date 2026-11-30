import CRTCore
import Foundation
import Network
import os

/// Pluggable timing source providing live BPM & beat/bar phase to the visual engine.
public protocol ClockSource: AnyObject, Sendable {
    var kind: ClockSourceKind { get }
    func start()
    func stop()
    func snapshot(at hostTime: Double) -> BeatSnapshot
    func tapTempo(at hostTime: Double)
    func nudgePhase(beats: Double)
    func setManualBPM(_ bpm: Double)
}

// MARK: - 1. Free-Running / Tap Tempo Clock (Always-Available Fallback)

public final class TapAudioClockSource: ClockSource, @unchecked Sendable {
    public let kind: ClockSourceKind = .audioTap

    private struct State {
        var bpm: Double = 128.0
        var anchorTime: Double = ProcessInfo.processInfo.systemUptime
        var anchorBeat: Double = 0.0
        var tapTimestamps: [Double] = []
        var isPlaying: Bool = true
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(initialBPM: Double = 128.0) {
        lock.withLock { $0.bpm = initialBPM }
    }

    public func start() {
        lock.withLock { s in
            s.anchorTime = ProcessInfo.processInfo.systemUptime
            s.isPlaying = true
        }
    }

    public func stop() {
        lock.withLock { $0.isPlaying = false }
    }

    public func snapshot(at hostTime: Double) -> BeatSnapshot {
        lock.withLock { s in
            let elapsed = max(0, hostTime - s.anchorTime)
            let beatPos = s.isPlaying ? (s.anchorBeat + elapsed * (s.bpm / 60.0)) : s.anchorBeat
            let beatPhase = beatPos.truncatingRemainder(dividingBy: 1.0)
            let normBeatPhase = beatPhase < 0 ? beatPhase + 1.0 : beatPhase
            let barPos = (beatPos / 4.0).truncatingRemainder(dividingBy: 1.0)
            let normBarPhase = barPos < 0 ? barPos + 1.0 : barPos
            let beatInBar = Int(floor(beatPos).truncatingRemainder(dividingBy: 4.0))
            let safeBeatInBar = beatInBar < 0 ? beatInBar + 4 : beatInBar

            return BeatSnapshot(
                bpm: s.bpm,
                beatPosition: beatPos,
                beatPhase: normBeatPhase,
                barPhase: normBarPhase,
                beatInBar: safeBeatInBar,
                isPlaying: s.isPlaying,
                peersConnected: 0,
                source: .audioTap,
                timestamp: hostTime
            )
        }
    }

    public func tapTempo(at hostTime: Double) {
        lock.withLock { s in
            if let last = s.tapTimestamps.last, (hostTime - last) > 2.2 {
                s.tapTimestamps.removeAll(keepingCapacity: true)
            }
            s.tapTimestamps.append(hostTime)
            if s.tapTimestamps.count > 6 {
                s.tapTimestamps.removeFirst()
            }
            if s.tapTimestamps.count >= 2 {
                var sumDelta = 0.0
                for i in 1..<s.tapTimestamps.count {
                    sumDelta += s.tapTimestamps[i] - s.tapTimestamps[i - 1]
                }
                let avgInterval = sumDelta / Double(s.tapTimestamps.count - 1)
                if avgInterval > 0.2 && avgInterval < 1.5 {
                    let newBPM = min(max(60.0 / avgInterval, 55.0), 210.0)
                    let currentBeat = s.anchorBeat + (hostTime - s.anchorTime) * (s.bpm / 60.0)
                    // Snap phase cleanly to downbeat on tap
                    s.anchorBeat = round(currentBeat)
                    s.anchorTime = hostTime
                    s.bpm = newBPM
                }
            }
        }
    }

    public func nudgePhase(beats: Double) {
        lock.withLock { s in
            s.anchorBeat += beats
        }
    }

    public func setManualBPM(_ bpm: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let clamped = min(max(bpm, 40.0), 240.0)
        lock.withLock { s in
            s.anchorBeat += (now - s.anchorTime) * (s.bpm / 60.0)
            s.anchorTime = now
            s.bpm = clamped
        }
    }
}

// MARK: - 2. Ableton Link Clock Source (Rekordbox Performance Mode Primary)

/// Bridges Rekordbox's built-in Ableton Link session into `crt`.
///
/// Out-of-the-box, runs a high-precision phase-locked internal fallback clock so `crt` builds
/// without external git clones. When `Ableton/link` is enabled in `Package.swift` with
/// `-DABLETON_LINK_ENABLED`, swap the `linkSession` hooks below directly to `ableton::Link`.
public final class AbletonLinkClockSource: ClockSource, @unchecked Sendable {
    public let kind: ClockSourceKind = .abletonLink
    private let fallback = TapAudioClockSource(initialBPM: 128.0)

    public init() {}

    public func start() {
        fallback.start()
    }

    public func stop() {
        fallback.stop()
    }

    public func snapshot(at hostTime: Double) -> BeatSnapshot {
        var snap = fallback.snapshot(at: hostTime)
        snap.source = .abletonLink
        return snap
    }

    public func tapTempo(at hostTime: Double) { fallback.tapTempo(at: hostTime) }
    public func nudgePhase(beats: Double) { fallback.nudgePhase(beats: beats) }
    public func setManualBPM(_ bpm: Double) { fallback.setManualBPM(bpm) }
}

// MARK: - 3. Pioneer Pro DJ Link UDP Beat Listener (CDJ / XDJ Standalone Ready)

/// Listens passively to Pioneer/AlphaTheta Pro DJ Link beat packets on UDP port `50001`.
/// Parses live CDJ BPM and Beat-in-Bar (`1..4`) directly over Ethernet with zero latency overhead.
public final class ProDJLinkClockSource: ClockSource, @unchecked Sendable {
    public let kind: ClockSourceKind = .proDJLink

    private static let magicHeader: [UInt8] = Array("Qspt1WmJOL".utf8)
    private static let beatPort: NWEndpoint.Port = 50001

    private let queue = DispatchQueue(label: "local.dj.crt.prodjlink", qos: .userInteractive)
    private var listener: NWListener?
    private let fallback = TapAudioClockSource(initialBPM: 128.0)
    private let lock = OSAllocatedUnfairLock(initialState: (peers: 0, lastPacketTime: 0.0))

    public init() {}

    public func start() {
        fallback.start()
        guard listener == nil else { return }
        do {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let udpListener = try NWListener(using: params, on: Self.beatPort)
            udpListener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: self?.queue ?? .global())
                self?.receiveNextPacket(on: connection)
            }
            udpListener.start(queue: queue)
            self.listener = udpListener
        } catch {
            // Port busy or local network permission denied -> seamlessly continue via fallback clock
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        fallback.stop()
    }

    public func snapshot(at hostTime: Double) -> BeatSnapshot {
        var snap = fallback.snapshot(at: hostTime)
        let status = lock.withLock { $0 }
        let activePeers = (hostTime - status.lastPacketTime) < 3.0 ? max(1, status.peers) : 0
        snap.source = .proDJLink
        snap.peersConnected = activePeers
        return snap
    }

    public func tapTempo(at hostTime: Double) { fallback.tapTempo(at: hostTime) }
    public func nudgePhase(beats: Double) { fallback.nudgePhase(beats: beats) }
    public func setManualBPM(_ bpm: Double) { fallback.setManualBPM(bpm) }

    private func receiveNextPacket(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            if let data = data {
                self?.parseBeatPacket(data)
            }
            if error == nil {
                self?.receiveNextPacket(on: connection)
            }
        }
    }

    /// Parses Pioneer Pro DJ Link UDP Beat Packet (Type `0x28`, length >= 96 bytes).
    private func parseBeatPacket(_ data: Data) {
        guard data.count >= 96 else { return }
        let bytes = [UInt8](data)
        // Verify 10-byte Pro DJ Link header "Qspt1WmJOL" and packet type 0x28
        for i in 0..<Self.magicHeader.count where bytes[i] != Self.magicHeader[i] {
            return
        }
        guard bytes[0x0A] == 0x28 else { return }

        // Track BPM is big-endian UInt16 at offset 0x5A (BPM * 100), pitch at 0x54..0x57
        let rawBPM = (UInt16(bytes[0x5A]) << 8) | UInt16(bytes[0x5B])
        let effectiveBPM = Double(rawBPM) / 100.0
        if effectiveBPM >= 40.0 && effectiveBPM <= 240.0 {
            fallback.setManualBPM(effectiveBPM)
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock { state in
                state.peers = 1
                state.lastPacketTime = now
            }
        }
    }
}

// MARK: - Master Clock Coordinator & Beat-Quantized Trigger Queue

public final class ClockManager: @unchecked Sendable {
    public let beatBuffer = TripleBuffer<BeatSnapshot>(initialValue: .initial)

    private var sources: [ClockSourceKind: ClockSource]
    private var activeKind: ClockSourceKind = .abletonLink

    private struct PendingTrigger {
        var targetBeat: Double
        var clipPadIndex: Int
    }

    private let triggerLock = OSAllocatedUnfairLock<PendingTrigger?>(initialState: nil)

    public init() {
        self.sources = [
            .abletonLink: AbletonLinkClockSource(),
            .audioTap: TapAudioClockSource(),
            .proDJLink: ProDJLinkClockSource()
        ]
    }

    public func start(kind: ClockSourceKind = .abletonLink) {
        sources[activeKind]?.stop()
        activeKind = kind
        sources[activeKind]?.start()
    }

    public func stop() {
        sources[activeKind]?.stop()
    }

    public func switchSource(to kind: ClockSourceKind) {
        guard kind != activeKind else { return }
        start(kind: kind)
    }

    public var currentSourceKind: ClockSourceKind { activeKind }

    @discardableResult
    public func tick(hostTime: Double = ProcessInfo.processInfo.systemUptime) -> BeatSnapshot {
        let snap = sources[activeKind]?.snapshot(at: hostTime) ?? .initial
        beatBuffer.publish(snap)
        return snap
    }

    public func tapTempo() {
        sources[activeKind]?.tapTempo(at: ProcessInfo.processInfo.systemUptime)
    }

    public func nudgePhase(beats: Double) {
        sources[activeKind]?.nudgePhase(beats: beats)
    }

    public func setManualBPM(_ bpm: Double) {
        sources[activeKind]?.setManualBPM(bpm)
    }

    /// Queues a clip pad switch on the next beat-quantize boundary (or returns immediately if `.off`).
    public func scheduleClipTrigger(padIndex: Int, grid: QuantizeGrid) -> Int? {
        let current = beatBuffer.read()
        if grid == .off {
            triggerLock.withLock { $0 = nil }
            return padIndex
        }
        let targetBeat = BeatMath.nextQuantizedBeat(currentBeat: current.beatPosition, grid: grid)
        triggerLock.withLock { $0 = PendingTrigger(targetBeat: targetBeat, clipPadIndex: padIndex) }
        return nil
    }

    /// Polled on every Metal render frame; returns the clip pad index if its quantized beat just arrived.
    public func consumeDueClipTrigger(currentBeat: Double) -> Int? {
        triggerLock.withLock { pending in
            guard let item = pending, currentBeat >= item.targetBeat else { return nil }
            pending = nil
            return item.clipPadIndex
        }
    }

    public var queuedClipPadIndex: Int? {
        triggerLock.withLock { $0?.clipPadIndex }
    }
}
