import AppKit
import SwiftUI

/// Maps trackpad input to punch-in strength (0...1), so the on-screen pads can stand in for the
/// K.O. II's velocity + aftertouch when it isn't connected.
enum PadPressure {
    /// Strength for a light click; pressing harder rises to 1.0.
    static let lightClick: Float = 0.3

    /// `pressure` is AppKit's 0...1 within a click stage; past a force click (stage 2) it's full.
    /// A plain mouse reports pressure 1 on click, so it plays at full strength.
    static func strength(pressure: Float, stage: Int) -> Float {
        if stage >= 2 { return 1.0 }
        let p = min(max(pressure, 0), 1)
        return lightClick + (1 - lightClick) * p
    }
}

/// A transparent surface over a pad: press = start, Force Touch pressure = live strength,
/// release = stop. Right-clicks (and control-clicks) pass through to the pad's right-click menu.
struct PressurePadSurface: NSViewRepresentable {
    var onPress: (Float) -> Void
    var onPressure: (Float) -> Void
    var onRelease: () -> Void

    func makeNSView(context: Context) -> PressurePadView {
        let view = PressurePadView()
        update(view)
        return view
    }

    func updateNSView(_ view: PressurePadView, context: Context) {
        update(view)
    }

    private func update(_ view: PressurePadView) {
        view.onPress = onPress
        view.onPressure = onPressure
        view.onRelease = onRelease
    }
}

final class PressurePadView: NSView {
    var onPress: ((Float) -> Void)?
    var onPressure: ((Float) -> Void)?
    var onRelease: (() -> Void)?
    /// The release for the current press, captured at press time so a pad reassigned while
    /// held still releases the effect it started.
    private var pendingRelease: (() -> Void)?
    private var pendingPressure: ((Float) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // One continuous pressure range with no force-click haptic stage change mid-hold.
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryGeneric)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Play the pad on the first click even when CRT isn't the active app.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Let right-clicks and control-clicks fall through to the pad's menu (`rightClickMenu`).
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent {
            if event.type == .rightMouseDown || event.type == .rightMouseUp { return nil }
            if event.type == .leftMouseDown, event.modifierFlags.contains(.control) { return nil }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        pendingRelease = onRelease
        pendingPressure = onPressure
        // Only pressure events carry a `stage`; reading it on a mouse event throws.
        onPress?(PadPressure.strength(pressure: event.pressure, stage: 1))
    }

    override func pressureChange(with event: NSEvent) {
        pendingPressure?(PadPressure.strength(pressure: event.pressure, stage: event.stage))
    }

    override func mouseUp(with event: NSEvent) {
        let release = pendingRelease
        pendingRelease = nil
        pendingPressure = nil
        release?()
    }
}
