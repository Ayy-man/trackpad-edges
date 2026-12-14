// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TrackpadEdges",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure gesture logic. No AppKit, no hardware. Fully unit tested.
        .target(name: "EdgeCore"),
        // Hardware and system access: touch frames, volume, brightness, media keys, cursor.
        .target(name: "EdgeSystem", dependencies: ["EdgeCore"]),
        // The menu bar app: wiring, level pill, settings window.
        .executableTarget(name: "TrackpadEdges", dependencies: ["EdgeCore", "EdgeSystem"]),
        .testTarget(name: "EdgeCoreTests", dependencies: ["EdgeCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
