import AppKit
import CRTUI
import SwiftUI

@main
struct CRTApp: App {
    @NSApplicationDelegateAdaptor(CRTAppDelegate.self) private var appDelegate

    var body: some Scene {
        // The Control Deck window is created by CRTAppDelegate (see makeControlDeckWindow).
        Settings { EmptyView() }
    }
}

@MainActor
final class CRTAppDelegate: NSObject, NSApplicationDelegate {
    private let engine = PerformanceEngineController()
    private var controlDeckWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        let window = makeControlDeckWindow()
        controlDeckWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        engine.startEngine()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous: a deferred Task would never run before the process exits.
        engine.stopEngine()
    }

    /// Hosts the Control Deck in an AppKit window instead of a SwiftUI `WindowGroup`.
    ///
    /// A `WindowGroup` keeps the window's min/max size in sync with its content, which makes
    /// SwiftUI re-measure the entire Control Deck after every view update — e.g. on each tick
    /// of a slider drag or meter change. With `sizingOptions = []` no such measuring happens;
    /// the fixed minimum size is set on the window directly.
    private func makeControlDeckWindow() -> NSWindow {
        let hostingView = NSHostingView(
            rootView: ControlDeckView(engine: engine)
                .preferredColorScheme(.dark)
        )
        hostingView.sizingOptions = []

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "CRT — Live DJ Visualizer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 1200, height: 740)
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CRTControlDeck")
        if !window.setFrameUsingName("CRTControlDeck") {
            window.center()
        }
        return window
    }
}
