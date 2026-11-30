// swift-tools-version: 6.0
import PackageDescription

// The general layer: shim modules that carry Apple's module names, so that an
// unmodified macOS app's `import` lines resolve on Windows. See DESIGN.md.

/// A shim module: a library target plus a product of the same name.
struct Shim {
    var name: String
    var dependencies: [Target.Dependency] = []
}

let shims: [Shim] = [
    Shim(name: "ShimSupport"),

    // Language-runtime layer.
    Shim(name: "ObjectiveC", dependencies: ["ShimSupport"]),
    Shim(name: "CoreFoundation", dependencies: ["ShimSupport"]),
    Shim(name: "FoundationCompat", dependencies: ["ObjectiveC", "CoreFoundation", "Darwin", "ShimSupport"]),
    Shim(name: "Darwin", dependencies: ["ShimSupport"]),

    // Leaf frameworks.
    Shim(name: "simd"),
    Shim(name: "CoreGraphics", dependencies: ["ShimSupport"]),
    Shim(name: "UniformTypeIdentifiers", dependencies: ["ShimSupport"]),
    Shim(name: "Network", dependencies: ["ShimSupport"]),
    Shim(name: "Combine", dependencies: [
        .product(name: "OpenCombine", package: "OpenCombine"),
        .product(name: "OpenCombineDispatch", package: "OpenCombine"),
        .product(name: "OpenCombineFoundation", package: "OpenCombine"),
    ]),
    Shim(name: "CryptoKit", dependencies: [.product(name: "Crypto", package: "swift-crypto")]),

    // The seam to the native bridge (WinUI 3, Direct3D 11, system services).
    Shim(name: "WSUPlatform", dependencies: ["ShimSupport"]),

    // Graphics.
    Shim(name: "ImageIO", dependencies: ["CoreGraphics", "CoreFoundation", "UniformTypeIdentifiers", "ShimSupport"]),
    Shim(name: "Metal", dependencies: ["ShimSupport"]),
    Shim(name: "QuartzCore", dependencies: ["CoreGraphics", "Metal", "ObjectiveC", "ShimSupport"]),

    // UI frameworks.
    Shim(name: "AppKit", dependencies: [
        "ObjectiveC", "CoreFoundation", "FoundationCompat", "CoreGraphics", "QuartzCore",
        "UniformTypeIdentifiers", "WSUPlatform", "ShimSupport",
    ]),
    Shim(name: "SceneKit", dependencies: ["AppKit", "Metal", "QuartzCore", "CoreGraphics", "simd", "ShimSupport"]),
    Shim(name: "Quartz", dependencies: ["AppKit", "ShimSupport"]),
    Shim(name: "SwiftUI", dependencies: [
        "AppKit", "Combine", "CoreGraphics", "UniformTypeIdentifiers", "ObjectiveC",
        "FoundationCompat", "WSUPlatform", "ShimSupport",
    ]),
]

let package = Package(
    name: "WinSwiftUI",
    products: shims.map { .library(name: $0.name, targets: [$0.name]) } + [
        .executable(name: "objc-lower", targets: ["objc-lower"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0"..<"700.0.0"),
        .package(url: "https://github.com/OpenCombine/OpenCombine.git", from: "0.14.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: shims.map { .target(name: $0.name, dependencies: $0.dependencies) } + [
        // The lowering tool: rewrites Objective-C-only syntax before compilation.
        .target(
            name: "ObjCLowering",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
            ]
        ),
        .executableTarget(name: "objc-lower", dependencies: ["ObjCLowering"]),

        .testTarget(name: "ObjectiveCTests", dependencies: ["ObjectiveC"]),
        .testTarget(name: "ObjCLoweringTests", dependencies: ["ObjCLowering"]),
    ],
    swiftLanguageModes: [.v5]
)
