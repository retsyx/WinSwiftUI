// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Spike 3.1: Swift driving WinUI 3 through a C++/WinRT DLL. Build the DLL
// first with bridge\build.ps1. See Docs/winui-bridge-spike.md.

let bridgeBuild = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("bridge").appendingPathComponent("build").path

let package = Package(
    name: "WinUIBridgeSpike",
    targets: [
        .target(name: "CSpikeBridge"),
        .executableTarget(
            name: "BridgeSpike",
            dependencies: ["CSpikeBridge"],
            linkerSettings: [.unsafeFlags(["-L", bridgeBuild]), .linkedLibrary("SpikeBridge")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
