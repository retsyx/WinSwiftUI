// swift-tools-version: 6.0
import PackageDescription

// Adapter for Hello, the general layer's smoke-test app (Source/HelloApp.swift,
// written as a macOS SwiftUI app). It compiles lowered copies of the app's
// sources, produced by Scripts/build-app.ps1, against the general layer, and
// links the platform over the native bridge, which makes WinUI the default
// platform. Running it with WSU_PLATFORM=headless still works.

/// Apple module names the app and the standard overlay import, each provided by the shim WSU<name>.
let appleModules = [
    "ObjectiveC", "Darwin", "CoreFoundation", "simd", "CoreGraphics", "UniformTypeIdentifiers",
    "Combine", "QuartzCore", "AppKit", "SwiftUI", "os",
]

let shimDependencies: [Target.Dependency] = appleModules.map { .product(name: "WSU" + $0, package: "WinSwiftUI") } + [
    .product(name: "FoundationCompat", package: "WinSwiftUI"),
    .product(name: "WSUBridgePlatform", package: "WinSwiftUI"),
]

// The app's `import SwiftUI` must find the shim. See the root manifest.
let moduleAliases: [SwiftSetting] = [
    .unsafeFlags(appleModules.flatMap { ["-module-alias", "\($0)=WSU\($0)"] }),
]

let package = Package(
    name: "Hello",
    dependencies: [.package(name: "WinSwiftUI", path: "../..")],
    targets: [
        .executableTarget(
            name: "Hello",
            dependencies: shimDependencies,
            path: "Generated/Hello",
            swiftSettings: moduleAliases
        ),
    ],
    swiftLanguageModes: [.v5]
)
