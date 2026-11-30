// swift-tools-version: 6.0
import PackageDescription

// Adapter for LAD (https://github.com/retsyx/LAD). It compiles lowered copies
// of LAD's sources, produced by Scripts/build-lad.ps1, against the general
// layer. LAD's own manifest is not used: it targets macOS only.

/// Apple module names LAD and its tests import, each provided by the shim WSU<name>.
let appleModules = [
    "ObjectiveC", "Darwin", "CoreFoundation", "simd", "CoreGraphics", "UniformTypeIdentifiers",
    "Network", "Combine", "CryptoKit", "ImageIO", "Metal", "QuartzCore", "AppKit", "SceneKit",
    "Quartz", "SwiftUI", "zlib", "os",
]

let shimDependencies: [Target.Dependency] = appleModules.map { .product(name: "WSU" + $0, package: "WinSwiftUI") } + [
    .product(name: "FoundationCompat", package: "WinSwiftUI"),
    // The platform over the native bridge. Linking it makes WinUI the default
    // platform; with WSU_PLATFORM=headless, as the tests run, it is not used
    // and WSUBridge.dll is not loaded.
    .product(name: "WSUBridgePlatform", package: "WinSwiftUI"),
]

// The app's `import AppKit` must find the shim. See the root manifest.
let moduleAliases: [SwiftSetting] = [
    .unsafeFlags(appleModules.flatMap { ["-module-alias", "\($0)=WSU\($0)"] }),
]

var targets: [Target] = [
    .executableTarget(
        name: "LAD",
        dependencies: shimDependencies,
        path: "Generated/LAD",
        resources: [.copy("Resources")],
        swiftSettings: moduleAliases
    ),
]

// LAD's own XCTest suite, lowered by Scripts/test-lad.ps1 the way the app's
// sources are. The target exists only once that script has produced the
// lowered copies, so that Scripts/build-lad.ps1 works in a checkout where the
// tests have never been lowered.
if Context.environment["WSU_LAD_TESTS"] == "1" {
    targets.append(.testTarget(
        name: "LADTests",
        dependencies: ["LAD"] + shimDependencies,
        path: "Generated/LADTests",
        swiftSettings: moduleAliases
    ))
}

let package = Package(
    name: "LAD",
    dependencies: [.package(name: "WinSwiftUI", path: "../..")],
    targets: targets,
    swiftLanguageModes: [.v5]
)
