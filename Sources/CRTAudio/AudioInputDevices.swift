import CoreAudio
import CRTCore
import Foundation

/// An audio device with at least one input channel (interface, mixer USB audio, microphone).
public struct AudioInputDevice: Equatable, Hashable, Sendable, Identifiable {
    public var id: AudioObjectID
    public var uid: String
    public var name: String

    public init(id: AudioObjectID, uid: String, name: String) {
        self.id = id
        self.uid = uid
        self.name = name
    }

    public var ref: InputDeviceRef { InputDeviceRef(uid: uid, name: name) }
}

/// How a saved device was found among the connected ones.
public enum InputDeviceMatch: Equatable, Sendable {
    /// No device saved: the macOS default input.
    case systemDefault
    /// Found by UID.
    case exact(AudioInputDevice)
    /// UID not found, but a device with the same name is connected.
    case byName(AudioInputDevice)
    /// Neither found: using the macOS default input instead.
    case missing(InputDeviceRef)

    public var device: AudioInputDevice? {
        switch self {
        case .exact(let d), .byName(let d): return d
        case .systemDefault, .missing: return nil
        }
    }

    /// A short warning for the deck when the saved device isn't connected.
    public var warning: String? {
        if case .missing(let ref) = self {
            return "Line-in device \u{201C}\(ref.name)\u{201D} isn't connected; using the default input."
        }
        return nil
    }
}

public enum AudioInputDevices {
    /// Matches a saved device by UID, then by name, else reports it missing.
    public static func resolve(_ saved: InputDeviceRef?, among devices: [AudioInputDevice]) -> InputDeviceMatch {
        guard let saved else { return .systemDefault }
        if let d = devices.first(where: { $0.uid == saved.uid }) { return .exact(d) }
        if let d = devices.first(where: { $0.name == saved.name }) { return .byName(d) }
        return .missing(saved)
    }

    /// All connected devices with input channels, in CoreAudio's order. Skips CRT's own
    /// process-tap aggregate devices.
    public static func list() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.compactMap { id in
            guard inputChannelCount(id) > 0,
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("local.dj.crt.") else { return nil }
            let name = stringProperty(id, kAudioObjectPropertyName) ?? uid
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    private static func inputChannelCount(_ id: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
