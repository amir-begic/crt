import CoreMIDI
import CRTCore
import Foundation
import os

/// Raw CoreMIDI packet normalized for zero-allocation lock-free dispatch.
public struct RawMIDIEvent: Identifiable, Sendable {
    public let id: UInt64
    public let timestamp: Double
    public let sourceName: String
    public let channel: UInt8          // 0...15
    public let kind: MIDIMessageKind
    public let number: UInt8           // Note or CC number
    public let value: Float            // Normalized 0.0...1.0 (velocity, CC value, pressure, bend)

    public var summaryText: String {
        let ch = Int(channel) + 1
        switch kind {
        case .noteOn:            return "CH\(ch) NOTE ON  #\(number)  vel=\(Int(value * 127))"
        case .noteOff:           return "CH\(ch) NOTE OFF #\(number)"
        case .controlChange:     return "CH\(ch) CC       #\(number)  val=\(Int(value * 127))"
        case .polyAftertouch:    return "CH\(ch) POLY AT  #\(number)  prs=\(Int(value * 127))"
        case .channelAftertouch: return "CH\(ch) CHAN AT  prs=\(Int(value * 127))"
        case .pitchBend:         return "CH\(ch) BEND     \(String(format: "%.2f", value))"
        }
    }
}

/// High-priority CoreMIDI input engine tailored for the Teenage Engineering EP-133 K.O. II
/// (USB-C plug-and-play hot-connect, universal 1-click MIDI Learn, and raw MIDI Monitor).
public final class KO2MIDIEngine: @unchecked Sendable {
    public let eventQueue = EventRingBuffer<RawMIDIEvent>(capacity: 256)

    private var clientRef = MIDIClientRef()
    private var inputPortRef = MIDIPortRef()
    private var connectedSources: Set<MIDIEndpointRef> = []

    private struct SharedState {
        var connectedDeviceNames: [String] = []
        var recentLog: [RawMIDIEvent] = []
        var nextEventID: UInt64 = 1
        var learningAction: (action: MIDIControlAction, mode: PadTriggerMode)?
        var learnedCallback: ((MIDIMapping) -> Void)?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: SharedState())

    public init() {}

    deinit {
        stop()
    }

    public var connectedDevices: [String] {
        stateLock.withLock { $0.connectedDeviceNames }
    }

    public var recentMIDILog: [RawMIDIEvent] {
        stateLock.withLock { $0.recentLog }
    }

    public var isLearning: Bool {
        stateLock.withLock { $0.learningAction != nil }
    }

    public func start() {
        guard clientRef == 0 else { return }

        let clientStatus = MIDIClientCreateWithBlock("local.dj.crt.midi" as CFString, &clientRef) { [weak self] notification in
            let msgID = notification.pointee.messageID
            if msgID == .msgObjectAdded || msgID == .msgObjectRemoved || msgID == .msgSetupChanged {
                self?.refreshConnectedSources()
            }
        }
        guard clientStatus == noErr else { return }

        let portStatus = MIDIInputPortCreateWithProtocol(
            clientRef,
            "CRT K.O. II Input" as CFString,
            ._1_0,
            &inputPortRef
        ) { [weak self] eventListPtr, srcConnRefCon in
            let sourceName: String
            if let refCon = srcConnRefCon {
                sourceName = Unmanaged<NSString>.fromOpaque(refCon).takeUnretainedValue() as String
            } else {
                sourceName = "MIDI"
            }
            self?.handleEventList(eventListPtr, sourceName: sourceName)
        }
        guard portStatus == noErr else { return }

        refreshConnectedSources()
    }

    public func stop() {
        for src in connectedSources {
            MIDIPortDisconnectSource(inputPortRef, src)
        }
        connectedSources.removeAll()
        if inputPortRef != 0 {
            MIDIPortDispose(inputPortRef)
            inputPortRef = 0
        }
        if clientRef != 0 {
            MIDIClientDispose(clientRef)
            clientRef = 0
        }
    }

    /// Arms 1-click MIDI Learn: the very next Note On or CC received from your K.O. II
    /// binds automatically to `action` and invokes `onLearned`.
    public func beginMIDILearn(
        for action: MIDIControlAction,
        mode: PadTriggerMode = .latch,
        onLearned: @escaping (MIDIMapping) -> Void
    ) {
        stateLock.withLock { state in
            state.learningAction = (action, mode)
            state.learnedCallback = onLearned
        }
    }

    public func cancelMIDILearn() {
        stateLock.withLock { state in
            state.learningAction = nil
            state.learnedCallback = nil
        }
    }

    // MARK: - Device Discovery & Hot-Plug

    public func refreshConnectedSources() {
        let sourceCount = MIDIGetNumberOfSources()
        var names: [String] = []
        var activeSet: Set<MIDIEndpointRef> = []

        for index in 0..<sourceCount {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0 else { continue }
            activeSet.insert(endpoint)

            let name = Self.endpointDisplayName(endpoint)
            names.append(name)

            if !connectedSources.contains(endpoint) {
                let retainedName = Unmanaged.passRetained(name as NSString).toOpaque()
                if MIDIPortConnectSource(inputPortRef, endpoint, retainedName) == noErr {
                    connectedSources.insert(endpoint)
                } else {
                    Unmanaged<NSString>.fromOpaque(retainedName).release()
                }
            }
        }

        // Remove unplugged devices cleanly
        let removed = connectedSources.subtracting(activeSet)
        for src in removed {
            MIDIPortDisconnectSource(inputPortRef, src)
            connectedSources.remove(src)
        }

        let deviceNames = names
        stateLock.withLock { $0.connectedDeviceNames = deviceNames }
    }

    private static func endpointDisplayName(_ endpoint: MIDIEndpointRef) -> String {
        var cfName: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &cfName) == noErr,
           let name = cfName?.takeRetainedValue() as String? {
            return name
        }
        return "USB MIDI Device"
    }

    // MARK: - CoreMIDI UMP Packet Decoding (Real-Time Callback Thread)

    private func handleEventList(_ eventListPtr: UnsafePointer<MIDIEventList>, sourceName: String) {
        let numPackets = Int(eventListPtr.pointee.numPackets)
        var packetPtr = UnsafePointer<MIDIEventPacket>(
            OpaquePointer(UnsafeRawPointer(eventListPtr).advanced(by: MemoryLayout<MIDIEventList>.offset(of: \.packet)!))
        )

        let now = ProcessInfo.processInfo.systemUptime

        for _ in 0..<numPackets {
            let wordCount = Int(packetPtr.pointee.wordCount)
            if wordCount > 0 {
                // MIDI 1.0 Channel Voice message packed in 32-bit UMP word 0
                let word0 = packetPtr.pointee.words.0
                let messageType = (word0 >> 28) & 0xF
                if messageType == 0x2 {
                    let statusByte = UInt8((word0 >> 16) & 0xFF)
                    let data1 = UInt8((word0 >> 8) & 0x7F)
                    let data2 = UInt8(word0 & 0x7F)
                    decodeChannelVoice(
                        statusByte: statusByte,
                        data1: data1,
                        data2: data2,
                        sourceName: sourceName,
                        timestamp: now
                    )
                }
            }
            packetPtr = UnsafePointer(MIDIEventPacketNext(packetPtr))
        }
    }

    private func decodeChannelVoice(
        statusByte: UInt8,
        data1: UInt8,
        data2: UInt8,
        sourceName: String,
        timestamp: Double
    ) {
        let command = statusByte & 0xF0
        let channel = statusByte & 0x0F

        let kind: MIDIMessageKind
        let number: UInt8
        let value: Float

        switch command {
        case 0x90:
            if data2 == 0 {
                kind = .noteOff
                number = data1
                value = 0.0
            } else {
                kind = .noteOn
                number = data1
                value = Float(data2) / 127.0
            }
        case 0x80:
            kind = .noteOff
            number = data1
            value = 0.0
        case 0xB0:
            kind = .controlChange
            number = data1
            value = Float(data2) / 127.0
        case 0xA0:
            kind = .polyAftertouch
            number = data1
            value = Float(data2) / 127.0
        case 0xD0:
            kind = .channelAftertouch
            number = 0
            value = Float(data1) / 127.0
        case 0xE0:
            kind = .pitchBend
            number = 0
            let raw14 = (Int(data2) << 7) | Int(data1)
            value = Float(raw14) / 16383.0
        default:
            return
        }

        let (event, learned) = stateLock.withLock { state -> (RawMIDIEvent, (MIDIMapping, (MIDIMapping) -> Void)?) in
            let event = RawMIDIEvent(
                id: state.nextEventID,
                timestamp: timestamp,
                sourceName: sourceName,
                channel: channel,
                kind: kind,
                number: number,
                value: value
            )
            state.nextEventID += 1
            state.recentLog.insert(event, at: 0)
            if state.recentLog.count > 16 {
                state.recentLog.removeLast()
            }

            // Capture MIDI Learn if armed and incoming message is Note On or CC
            if let pending = state.learningAction,
               let callback = state.learnedCallback,
               (kind == .noteOn || kind == .controlChange) {
                let mapping = MIDIMapping(
                    channel: channel,
                    kind: kind,
                    number: number,
                    mode: pending.mode,
                    action: pending.action
                )
                state.learningAction = nil
                state.learnedCallback = nil
                return (event, (mapping, callback))
            }
            return (event, nil)
        }

        if let (mapping, callback) = learned {
            DispatchQueue.main.async {
                callback(mapping)
            }
        } else {
            eventQueue.push(event)
        }
    }
}
