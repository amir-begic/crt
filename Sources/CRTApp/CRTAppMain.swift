import AppKit
import CRTUI
import SwiftUI

@main
struct CRTApp: App {
    @NSApplicationDelegateAdaptor(CRTAppDelegate.self) private var appDelegate
    @StateObject private var engine = PerformanceEngineController()

    var body: some Scene {
        WindowGroup("CRT — Live DJ Visualizer") {
            ControlDeckView(engine: engine)
                .frame(minWidth: 1200, minHeight: 740)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.engine = engine
                    engine.startEngine()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 840)
    }
}

final class CRTAppDelegate: NSObject, NSApplicationDelegate {
    weak var engine: PerformanceEngineController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            engine?.stopEngine()
        }
    }
}
