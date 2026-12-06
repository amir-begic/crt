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
    dependencies: [],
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

        // MARK: - Ableton Link (vendored git submodule at Vendor/link, pinned to Link-3.1.5)
        // Compiles Link's official C wrapper (`abl_link`) so Swift can call the header-only C++ SDK.
        // Run `git submodule update --init --recursive` after cloning to fetch Link and its asio.
        .target(
            name: "CAbletonLink",
            path: "Vendor/link/extensions/abl_link",
            sources: ["src/abl_link.cpp"],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("../../include"),
                .headerSearchPath("../../modules/asio-standalone/asio/include"),
                .define("LINK_PLATFORM_UNIX", to: "1"),
                .define("LINK_PLATFORM_MACOSX", to: "1"),
                .unsafeFlags(["-w"])
            ]
        ),

        // MARK: - Clock (ClockSource protocol, Ableton Link adapter, Tap/Audio Beat, Pro DJ Link UDP)
        .target(
            name: "CRTClock",
            dependencies: ["CRTCore", "CAbletonLink"],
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
                .linkedFramework("IOKit"),
                // Embed Info.plist in the bare executable so runs from Xcode / `swift run`
                // have a bundle identifier and the camera / microphone usage descriptions.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Sources/CRTApp/Info.plist"
                ])
            ]
        ),

        // MARK: - Offline tempo-detection bench (`swift run -c release CRTTempoBench [file.wav]`)
        .executableTarget(
            name: "CRTTempoBench",
            dependencies: ["CRTCore", "CRTAudio", "CRTClock"]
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
        .testTarget(
            name: "CRTClockTests",
            dependencies: ["CRTClock", "CRTCore"]
        ),
        .testTarget(
            name: "CRTUITests",
            dependencies: ["CRTUI"]
        ),
        .testTarget(
            name: "CRTRenderTests",
            dependencies: ["CRTRender", "CRTCore"]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
