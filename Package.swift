// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CRT",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "CRTApp", targets: ["CRTApp"]),
        .library(name: "CRTCore", targets: ["CRTCore"]),
        .library(name: "CRTAudio", targets: ["CRTAudio"]),
        .library(name: "CRTClock", targets: ["CRTClock"]),
        .library(name: "CRTMedia", targets: ["CRTMedia"]),
        .library(name: "CRTMIDI", targets: ["CRTMIDI"]),
        .library(name: "CRTRender", targets: ["CRTRender"]),
        .library(name: "CRTUI", targets: ["CRTUI"]),
    ],
    dependencies: [
        // Optional: uncomment when linking Ableton Link C++ SDK on macOS:
        // .package(url: "https://github.com/Ableton/link.git", branch: "master")
    ],
    targets: [
        // MARK: - Core (Zero-dependency lock-free primitives, presets, state snapshots)
        .target(
            name: "CRTCore",
            dependencies: [],
            swiftSettings: [
                .enableUpcomingFeature("BareSlashRegexLiterals")
            ]
        ),

        // MARK: - Audio (CoreAudio Process Tap, HAL Line-In, vDSP 6-Band FFT & Drop Detector)
        .target(
            name: "CRTAudio",
            dependencies: ["CRTCore"],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation")
            ]
        ),

        // MARK: - Clock (ClockSource protocol, Ableton Link adapter, Tap/Audio Beat, Pro DJ Link UDP)
        .target(
            name: "CRTClock",
            dependencies: ["CRTCore"],
            linkerSettings: [
                .linkedFramework("Network")
            ]
        ),

        // MARK: - Media (Hardware ProRes 422/4444 Auto-Transcode Cache + VideoToolbox Frame Pump)
        .target(
            name: "CRTMedia",
            dependencies: ["CRTCore"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ImageIO")
            ]
        ),

        // MARK: - MIDI (CoreMIDI UMP Engine, EP-133 K.O. II Profile, MIDI Learn & Monitor)
        .target(
            name: "CRTMIDI",
            dependencies: ["CRTCore"],
            linkerSettings: [
                .linkedFramework("CoreMIDI")
            ]
        ),

        // MARK: - Render (Metal 3 16-bit HDR Render Graph, CVMetalTextureCache, Dual-Window Blit)
        .target(
            name: "CRTRender",
            dependencies: ["CRTCore", "CRTMedia"],
            resources: [
                .copy("Shaders")
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("AppKit")
            ]
        ),

        // MARK: - UI (SwiftUI Control Deck, K.O. II Pad Mirror, Modulation Matrix, Output Picker)
        .target(
            name: "CRTUI",
            dependencies: [
                "CRTCore",
                "CRTAudio",
                "CRTClock",
                "CRTMedia",
                "CRTMIDI",
                "CRTRender"
            ],
            resources: [
                // Doto + Space Mono (SIL OFL 1.1, licences alongside)
                .copy("Resources/Fonts")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreText")
            ]
        ),

        // MARK: - Executable App
        .executableTarget(
            name: "CRTApp",
            dependencies: [
                "CRTCore",
                "CRTAudio",
                "CRTClock",
                "CRTMedia",
                "CRTMIDI",
                "CRTRender",
                "CRTUI"
            ],
            exclude: ["Info.plist"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit")
            ]
        ),

        // MARK: - Tests
        .testTarget(
            name: "CRTCoreTests",
            dependencies: ["CRTCore"]
        ),
        .testTarget(
            name: "CRTAudioTests",
            dependencies: ["CRTAudio", "CRTCore"]
        ),
    ]
)
