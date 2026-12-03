import AppKit
@testable import CRTUI
import SwiftUI
import Testing

@MainActor
@Suite(.enabled(if: GPU.available, GPU.reason)) struct SettingsLayoutTests {
    /// Every Settings tab fits on a 13" laptop screen without scrolling.
    /// `CRT_RENDER_DUMP=<dir>` also writes each tab as a PNG.
    @Test func everyTabFitsOnALaptopScreen() throws {
        let engine = PerformanceEngineController()
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "settingsTab")
        defer { defaults.set(saved, forKey: "settingsTab") }

        for tab in PunchInSettingsView.Tab.allCases {
            defaults.set(tab.rawValue, forKey: "settingsTab")
            let host = NSHostingView(rootView: PunchInSettingsView(engine: engine))
            let size = host.fittingSize
            #expect(size.height <= 720, "\(tab.rawValue): \(size.height) pt tall")
            #expect(size.width <= 640, "\(tab.rawValue): \(size.width) pt wide")

            if let dir = ProcessInfo.processInfo.environment["CRT_RENDER_DUMP"] {
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                let name = tab.rawValue.replacingOccurrences(of: " ", with: "-")
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-\(name).png"))
            }
        }
    }
}
