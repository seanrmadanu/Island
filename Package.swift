// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Island",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "Island", targets: ["Island"]),
    ],
    targets: [
        // Awareness's pure-Swift signal processing and phrase matching. Easy to test.
        .target(name: "AwarenessCore"),
        // AI Limits: reads Claude and ChatGPT plan usage from local files, and sets up Claude Code's status line.
        .target(name: "IslandLimits"),
        // AI Updates: the rules for spotting a finished ChatGPT or Claude answer (no accessibility calls).
        .target(name: "AIUpdatesCore"),
        // syncType: the hotkey chord and field rules for typing into several text fields at once.
        .target(name: "SyncTypeCore"),
        // The notch hub: the island window, clock, tasks, media and per-app volume, and the tools.
        .executableTarget(
            name: "Island",
            dependencies: ["AwarenessCore", "IslandLimits", "AIUpdatesCore", "SyncTypeCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Speech"),
                .linkedFramework("SoundAnalysis"),
            ]
        ),
        // `./build.sh test` checks Awareness's DSP on simulated audio.
        .executableTarget(name: "awareness-selftest", dependencies: ["AwarenessCore"]),
        // `swift test --filter IslandLimitsTests` checks AI Limits' parsing and status-line setup.
        .testTarget(name: "IslandLimitsTests", dependencies: ["IslandLimits"]),
        // `swift test --filter AIUpdatesCoreTests` checks AI Updates' completion rules.
        .testTarget(name: "AIUpdatesCoreTests", dependencies: ["AIUpdatesCore"]),
        // `swift test --filter SyncTypeCoreTests` checks syncType's hotkey and field rules.
        .testTarget(name: "SyncTypeCoreTests", dependencies: ["SyncTypeCore"]),
        // `swift test --filter IslandTests` checks the app's own logic (sizes, sky, weather, Audio Sync packets,
        // limit resets, the AI-working signal, song tags, GIF matching) through `@testable import Island`.
        .testTarget(name: "IslandTests", dependencies: ["Island"]),
    ]
)
