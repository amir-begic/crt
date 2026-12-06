import AppKit
import CRTCore
import CRTUI
import SwiftUI

@main
struct CRTApp: App {
    @NSApplicationDelegateAdaptor(CRTAppDelegate.self) private var appDelegate

    var body: some Scene {
        // The Control Deck window is created by CRTAppDelegate (see makeControlDeckWindow).
        // Settings (⌘,): punch-in pad assignments.
        Settings {
            PunchInSettingsView(engine: appDelegate.engine)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                PreviewPopoutCommand(engine: appDelegate.engine)
            }
            CommandMenu("Sets") {
                SetCommands(engine: appDelegate.engine)
            }
        }
    }
}

@MainActor
final class CRTAppDelegate: NSObject, NSApplicationDelegate {
    let engine = PerformanceEngineController()
    private var controlDeckWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        CRTTheme.registerFonts()

        let window = makeControlDeckWindow()
        controlDeckWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        engine.startEngine()
        engine.restorePreviewPopout()
        if Self.testKitRequested { engine.loadTestKit() }
        scheduleSnapshotIfRequested(of: window)
    }

    /// Development aid: `--test-kit` (or `CRT_TEST_KIT=1`) fills every clip, overlay, punch-in
    /// and scene pad with generated test media, e.g. `open dist/CRT.app --args --test-kit`.
    private static var testKitRequested: Bool {
        CommandLine.arguments.contains("--test-kit")
            || ProcessInfo.processInfo.environment["CRT_TEST_KIT"].map { !$0.isEmpty && $0 != "0" } == true
    }

    /// Development aid: `CRT_SNAPSHOT=/path/out.png` renders the Control Deck window to a PNG
    /// after a short delay and quits. Works without Screen Recording permission because the
    /// app draws its own view hierarchy (the Metal preview layer renders black).
    private func scheduleSnapshotIfRequested(of window: NSWindow) {
        guard let path = ProcessInfo.processInfo.environment["CRT_SNAPSHOT"], !path.isEmpty else { return }
        let delay = Double(ProcessInfo.processInfo.environment["CRT_SNAPSHOT_DELAY"] ?? "") ?? 2.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
            NSApp.terminate(nil)
            if !ok { exit(1) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous: a deferred Task would never run before the process exits.
        engine.prepareForTermination()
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

        // ControlDeckWindow opens the deck's right-click menus (see `rightClickMenu`).
        let window = ControlDeckWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "CRT — Live DJ Visualizer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(CRTTheme.Palette.chassis)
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

/// Sets menu: next / previous set (⌘] / ⌘[) and the first nine sets (⌘1…⌘9), all switching
/// on the next bar.
private struct SetCommands: View {
    @ObservedObject var engine: PerformanceEngineController

    var body: some View {
        Button("Next Set") { engine.switchSet(by: 1) }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(engine.setList.paths.isEmpty)
        Button("Previous Set") { engine.switchSet(by: -1) }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(engine.setList.paths.isEmpty)
        if engine.pendingSetPath != nil {
            Button("Cancel Set Switch") { engine.cancelPendingSet() }
                .keyboardShortcut(".", modifiers: .command)
        }
        Divider()
        ForEach(Array(engine.setList.paths.prefix(9).enumerated()), id: \.element) { index, path in
            Button(SetList.displayName(of: path)) { engine.switchToSet(path) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        }
        Divider()
        Button("Add Sets…") { engine.addSetsPanel() }
        Button("Load Set…") { engine.loadPresetPanel() }
            .keyboardShortcut("o", modifiers: .command)
        Button("Save Set As…") { engine.savePresetPanel() }
            .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

/// View menu: pop the output preview out into a floating window (⌘⇧P), or dock it back.
private struct PreviewPopoutCommand: View {
    @ObservedObject var engine: PerformanceEngineController

    var body: some View {
        Button(engine.isPreviewPoppedOut ? "Dock Preview" : "Pop Out Preview") {
            engine.togglePreviewPopout()
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
    }
}
