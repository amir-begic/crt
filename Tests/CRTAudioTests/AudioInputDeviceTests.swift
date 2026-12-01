import CRTAudio
import CRTCore
import Testing

@Suite struct AudioInputDeviceTests {
    let mixer = AudioInputDevice(id: 10, uid: "AppleUSBAudioEngine:Pioneer:DJM:1", name: "DJM-450")
    let mic = AudioInputDevice(id: 2, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone")

    @Test func noSavedDeviceUsesTheDefault() {
        #expect(AudioInputDevices.resolve(nil, among: [mic, mixer]) == .systemDefault)
    }

    @Test func matchesByUIDFirst() {
        let saved = InputDeviceRef(uid: mixer.uid, name: "renamed")
        #expect(AudioInputDevices.resolve(saved, among: [mic, mixer]) == .exact(mixer))
    }

    @Test func fallsBackToTheName() {
        // Same interface, new UID (other USB port, macOS reinstall).
        let saved = InputDeviceRef(uid: "AppleUSBAudioEngine:Pioneer:DJM:9", name: "DJM-450")
        #expect(AudioInputDevices.resolve(saved, among: [mic, mixer]) == .byName(mixer))
    }

    @Test func missingDeviceWarns() {
        let saved = InputDeviceRef(uid: "gone", name: "Interface X")
        let match = AudioInputDevices.resolve(saved, among: [mic])
        #expect(match == .missing(saved))
        #expect(match.device == nil)
        #expect(match.warning?.contains("Interface X") == true)
        #expect(AudioInputDevices.resolve(nil, among: [mic]).warning == nil)
    }

    @Test func listsConnectedInputsWithNames() {
        // Whatever is connected here: every listed device has a UID and a name.
        let devices = AudioInputDevices.list()
        #expect(devices.allSatisfy { !$0.uid.isEmpty && !$0.name.isEmpty })
        #expect(!devices.contains { $0.uid.hasPrefix("local.dj.crt.") })
    }
}
