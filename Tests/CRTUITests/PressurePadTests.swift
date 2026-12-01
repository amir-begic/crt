import AppKit
@testable import CRTUI
import Testing

@Suite struct PressurePadTests {
    @Test func lightClickStartsLowAndPressingHarderReachesFull() {
        #expect(PadPressure.strength(pressure: 0, stage: 1) == PadPressure.lightClick)
        #expect(abs(PadPressure.strength(pressure: 0.5, stage: 1) - 0.65) < 1e-6)
        #expect(PadPressure.strength(pressure: 1, stage: 1) == 1)
        #expect(PadPressure.strength(pressure: 0.2, stage: 2) == 1)
        #expect(PadPressure.strength(pressure: 3, stage: 1) == 1)
        #expect(PadPressure.strength(pressure: -1, stage: 1) == PadPressure.lightClick)
    }

    private func mouseEvent(_ type: NSEvent.EventType, pressure: Float) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure
        )!
    }

    @Test @MainActor func pressAndReleaseDriveTheCallbacks() {
        let view = PressurePadView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var log: [String] = []
        view.onPress = { log.append(String(format: "press %.2f", $0)) }
        view.onRelease = { log.append("release A") }

        // A plain mouse click reports pressure 1 → full strength.
        view.mouseDown(with: mouseEvent(.leftMouseDown, pressure: 1))
        // The pad gets reassigned while held: the release must still go to the original effect.
        view.onRelease = { log.append("release B") }
        view.mouseUp(with: mouseEvent(.leftMouseUp, pressure: 0))
        // A stray mouse-up without a press does nothing.
        view.mouseUp(with: mouseEvent(.leftMouseUp, pressure: 0))

        #expect(log == ["press 1.00", "release A"])
    }
}
