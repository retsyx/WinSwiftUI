// swift-tools-version: 6.0
import PackageDescription

// Adapter for LAD (https://github.com/retsyx/LAD). It compiles lowered copies
// of LAD's sources, produced by Scripts/build-lad.ps1, against the general
// layer. LAD's own manifest is not used: it targets macOS only.

/// Apple module names LAD imports, each provided by the shim WSU<name>.
let appleModules = [
    "ObjectiveC", "Darwin", "CoreFoundation", "simd", "CoreGraphics", "UniformTypeIdentifiers",
    "Network", "Combine", "CryptoKit", "ImageIO", "Metal", "QuartzCore", "AppKit", "SceneKit",
    "Quartz", "SwiftUI", "zlib",
]

let package = Package(
    name: "LAD",
    dependencies: [.package(name: "WinSwiftUI", path: "../..")],
    targets: [
        .executableTarget(
            name: "LAD",
            dependencies: appleModules.map { .product(name: "WSU" + $0, package: "WinSwiftUI") } + [
                .product(name: "FoundationCompat", package: "WinSwiftUI"),
            ],
            path: "Generated/LAD",
            resources: [.copy("Resources")],
            swiftSettings: [
                // LAD's `import AppKit` must find the shim. See the root manifest.
                .unsafeFlags(appleModules.flatMap { ["-module-alias", "\($0)=WSU\($0)"] }),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
