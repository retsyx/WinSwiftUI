// swift-tools-version: 6.0
import PackageDescription

// The general layer: shim modules that stand in for Apple's frameworks, so
// that an unmodified macOS app compiles on Windows. See DESIGN.md.
//
// A shim's real module name is Apple's name with a `WSU` prefix: `WSUAppKit`,
// `WSUDarwin`. An app target sees it under Apple's name through the compiler
// flag `-module-alias AppKit=WSUAppKit`, which the app's adapter manifest
// passes. Third-party packages in the same build never see a module called
// `Darwin` or `AppKit`, so their `#if canImport(Darwin)` checks stay false and
// they take their normal Windows code paths. See Docs/toolchain-probe.md.

/// A shim for the Apple module `apple`. Sources live in `Sources/<apple>`.
struct Shim {
    var apple: String
    var dependencies: [Target.Dependency] = []
    var name: String { "WSU" + apple }
    var path: String { "Sources/" + apple }
}

/// Dependency on another shim, by Apple name.
func shim(_ apple: String) -> Target.Dependency { .target(name: "WSU" + apple) }

let shims: [Shim] = [
    // Language-runtime layer.
    Shim(apple: "ObjectiveC", dependencies: ["ShimSupport"]),
    Shim(apple: "Darwin", dependencies: ["ShimSupport"]),
    Shim(apple: "CoreFoundation", dependencies: ["ShimSupport"]),
    Shim(apple: "os"),

    // Leaf frameworks.
    Shim(apple: "simd"),
    // vImage's histogram of an 8-bit plane.
    Shim(apple: "Accelerate"),
    Shim(apple: "CoreGraphics", dependencies: ["ShimSupport"]),
    Shim(apple: "UniformTypeIdentifiers", dependencies: ["ShimSupport"]),
    // Launch Services' quarantine keys.
    Shim(apple: "CoreServices", dependencies: [shim("CoreFoundation")]),
    Shim(apple: "Network", dependencies: ["ShimSupport"]),
    Shim(apple: "zlib", dependencies: ["CWSUZlib"]),
    Shim(apple: "Combine", dependencies: [
        .product(name: "OpenCombine", package: "OpenCombine"),
        .product(name: "OpenCombineDispatch", package: "OpenCombine"),
        .product(name: "OpenCombineFoundation", package: "OpenCombine"),
    ]),
    Shim(apple: "CryptoKit", dependencies: [.product(name: "Crypto", package: "swift-crypto")]),

    // Graphics.
    Shim(apple: "ImageIO", dependencies: [
        shim("CoreGraphics"), shim("CoreFoundation"), shim("UniformTypeIdentifiers"), "ShimSupport",
    ]),
    // Lines of text, drawn by Core Graphics's text engine.
    Shim(apple: "CoreText", dependencies: [shim("CoreGraphics"), shim("CoreFoundation"), "ShimSupport"]),
    // Images of the app's own windows.
    Shim(apple: "ScreenCaptureKit", dependencies: [shim("CoreGraphics"), shim("CoreFoundation"), "ShimSupport", "WSUPlatform"]),
    Shim(apple: "Metal", dependencies: ["ShimSupport", "WSUShaderTranslator"]),
    Shim(apple: "QuartzCore", dependencies: [
        shim("CoreGraphics"), shim("Metal"), shim("ObjectiveC"), "ShimSupport", "WSUPlatform",
    ]),

    // UI frameworks.
    Shim(apple: "AppKit", dependencies: [
        "FoundationCompat", shim("ObjectiveC"), shim("CoreFoundation"), shim("CoreGraphics"),
        // Bitmaps decode and encode through ImageIO.
        shim("ImageIO"), shim("CoreText"),
        shim("QuartzCore"), shim("UniformTypeIdentifiers"), "WSUPlatform", "ShimSupport",
        // Linked, it sets up the resolver of a Mac's applications' paths.
        "CWSUAppKitSupport",
    ]),
    Shim(apple: "SceneKit", dependencies: [
        shim("AppKit"), shim("Metal"), shim("QuartzCore"), shim("CoreGraphics"), shim("simd"), "ShimSupport",
        // The splitting of shader modifiers at their pragmas.
        "WSUShaderTranslator",
    ]),
    Shim(apple: "Quartz", dependencies: [
        shim("AppKit"), shim("ImageIO"), shim("UniformTypeIdentifiers"), "ShimSupport",
    ]),
    Shim(apple: "SwiftUI", dependencies: [
        shim("AppKit"), shim("Combine"), shim("CoreGraphics"), shim("UniformTypeIdentifiers"),
        shim("ObjectiveC"), "FoundationCompat", "WSUPlatform", "ShimSupport",
    ]),
    // Web pages, shown by the platform seam's engine.
    Shim(apple: "WebKit", dependencies: [shim("AppKit"), "WSUPlatform", "ShimSupport"]),
    // Power assertions, listed beside FoundationCompat's process activities.
    Shim(apple: "IOKit", dependencies: [shim("CoreFoundation"), "FoundationCompat"]),
]

/// Modules that carry their own names: nothing on macOS is called this.
let support: [Target] = [
    // `unimplemented()` and other helpers shared by the shims.
    .target(name: "ShimSupport"),
    // Foundation API that Windows Foundation lacks. Re-exports Foundation and,
    // as Apple's Foundation does, Combine.
    // Markdown is parsed by Apple's swift-cmark, the CommonMark parser with
    // GitHub's extensions that Apple's Foundation parses with.
    .target(
        name: "FoundationCompat",
        dependencies: [
            shim("ObjectiveC"), shim("CoreFoundation"), shim("Darwin"), shim("Combine"),
            shim("UniformTypeIdentifiers"), "ShimSupport",
            // NSData's compression.
            "CWSULZFSE", "CWSUZlib",
            .product(name: "cmark-gfm", package: "swift-cmark"),
            .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        ],
        // swift-cmark builds as a static library on Windows; without this its
        // header declares its functions as imported from a DLL.
        swiftSettings: [.unsafeFlags(["-Xcc", "-DCMARK_GFM_STATIC_DEFINE"])]
    ),
    // The seam to the native bridge (WinUI 3, Direct3D 11, system services).
    // Its headless platform draws an element into a bitmap with Core Graphics.
    .target(name: "WSUPlatform", dependencies: [shim("CoreGraphics"), "ShimSupport"]),
    // The seam implemented on WSUBridge.dll, which it loads at first use. An
    // app's adapter links it, and linking it makes it the default platform;
    // nothing in the general layer depends on it.
    .target(name: "WSUBridgePlatform", dependencies: ["WSUPlatform", "CWSUBridge", "ShimSupport"]),
    // The bridge header's types, and the generated table of its functions.
    .target(name: "CWSUBridge"),
    // WSUAppKit's set-up before `main`: the resolver of a Mac's applications'
    // paths, which the path conversions below AppKit ask (Install.c).
    .target(name: "CWSUAppKitSupport"),
    // Metal Shading Language to HLSL, for the Metal shim. Pure Swift.
    .target(name: "WSUShaderTranslator", path: "Sources/ShaderTranslator"),
    // zlib 1.3.1, vendored unmodified. `WSUzlib` re-exports it, so that an
    // app's `import zlib` sees the C API.
    .target(
        name: "CWSUZlib",
        exclude: ["LICENSE"],
        cSettings: [
            // zlib uses the POSIX names of the C runtime's I/O functions.
            .define("_CRT_SECURE_NO_WARNINGS"),
            .define("_CRT_NONSTDC_NO_WARNINGS"),
        ]
    ),
    // LZFSE 1.0, Apple's reference implementation (github.com/lzfse/lzfse,
    // tag lzfse-1.0), vendored unmodified without its command-line tool.
    .target(name: "CWSULZFSE", exclude: ["LICENSE"]),
]

/// The Apple modules the app-shaped test below imports under Apple's names.
let overlayTestModules = [
    "ObjectiveC", "Darwin", "CoreFoundation", "UniformTypeIdentifiers", "Network", "Combine", "CryptoKit", "zlib", "IOKit",
]

/// Tests for the system modules (work package 1.5A).
let systemTests: [Target] = [
    // A module built the way an app is: it imports the shims by Apple's names
    // through module aliases, and has the standard overlay compiled into it.
    // It checks that source written for macOS compiles and that the pins take
    // effect. The tests sit beside the overlay because a target's sources
    // must share a folder; apps get `Overlay/Standard` only.
    .testTarget(
        name: "StandardOverlayTests",
        dependencies: overlayTestModules.map { shim($0) } + ["FoundationCompat"],
        path: "Overlay",
        exclude: ["Standard/README.md"],
        sources: ["Standard", "StandardTests"],
        swiftSettings: [
            .unsafeFlags(overlayTestModules.flatMap { ["-module-alias", "\($0)=WSU\($0)"] }),
        ]
    ),
    .testTarget(name: "DarwinTests", dependencies: [shim("Darwin")]),
    .testTarget(name: "CoreFoundationTests", dependencies: [shim("CoreFoundation")]),
    .testTarget(name: "FoundationCompatTests", dependencies: ["FoundationCompat"]),
    .testTarget(name: "UniformTypeIdentifiersTests", dependencies: [shim("UniformTypeIdentifiers")]),
    .testTarget(name: "NetworkTests", dependencies: [shim("Network"), "FoundationCompat"]),
    .testTarget(name: "ZlibTests", dependencies: [shim("zlib")]),
    .testTarget(name: "CombineCryptoTests", dependencies: [shim("Combine"), shim("CryptoKit")]),
]

let package = Package(
    name: "WinSwiftUI",
    products: shims.map { .library(name: $0.name, targets: [$0.name]) } + [
        .library(name: "FoundationCompat", targets: ["FoundationCompat"]),
        .library(name: "WSUPlatform", targets: ["WSUPlatform"]),
        .library(name: "WSUBridgePlatform", targets: ["WSUBridgePlatform"]),
        .library(name: "WSUShaderTranslator", targets: ["WSUShaderTranslator"]),
        .executable(name: "objc-lower", targets: ["objc-lower"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0"..<"700.0.0"),
        .package(url: "https://github.com/OpenCombine/OpenCombine.git", from: "0.14.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        // The release Swift 6.4's toolchain is built with.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.8.0"),
    ],
    targets: shims.map { .target(name: $0.name, dependencies: $0.dependencies, path: $0.path) } + support + [
        // The lowering tool: rewrites Objective-C-only syntax before compilation.
        .target(
            name: "ObjCLowering",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
            ]
        ),
        .executableTarget(name: "objc-lower", dependencies: ["ObjCLowering"]),
        // What the launcher's tests start: it reports its arguments, environment,
        // open handles and what it can reach. In C, so that it runs in a sandbox
        // that cannot load the Swift runtime. See Docs/process-and-sandbox.md.
        .executableTarget(name: "wsu-launch-probe"),

        .testTarget(name: "ObjectiveCTests", dependencies: [shim("ObjectiveC")]),
        .testTarget(name: "ObjCLoweringTests", dependencies: ["ObjCLowering", shim("ObjectiveC")]),
        .testTarget(name: "AppKitTests", dependencies: [shim("AppKit"), shim("ObjectiveC")]),
        .testTarget(name: "SwiftUITests", dependencies: [shim("SwiftUI"), "WSUPlatform"]),
        .testTarget(name: "simdTests", dependencies: [shim("simd")]),
        .testTarget(name: "CoreGraphicsTests", dependencies: [shim("CoreGraphics")]),
        .testTarget(name: "ImageIOTests", dependencies: [shim("ImageIO")]),
        // AppKit for NSFont, which an attributed string names.
        .testTarget(name: "CoreTextTests", dependencies: [shim("CoreText"), shim("AppKit")]),
        .testTarget(name: "ScreenCaptureKitTests", dependencies: [shim("ScreenCaptureKit"), "WSUPlatform"]),
        .testTarget(name: "MetalTests", dependencies: [shim("Metal"), shim("QuartzCore"), "WSUPlatform", "WSUShaderTranslator"]),
        .testTarget(name: "ShaderTranslatorTests", dependencies: ["WSUShaderTranslator"], exclude: ["Fixtures"]),
        .testTarget(name: "QuartzCoreTests", dependencies: [shim("QuartzCore")]),
        .testTarget(name: "SceneKitTests", dependencies: [shim("SceneKit")]),
        .testTarget(name: "QuartzTests", dependencies: [shim("Quartz"), shim("AppKit"), shim("ImageIO"), "WSUPlatform"]),
        .testTarget(name: "WSUPlatformTests", dependencies: ["WSUPlatform"]),
        .testTarget(name: "WSUBridgePlatformTests", dependencies: ["WSUBridgePlatform", "WSUPlatform", "CWSUBridge"]),
        // Scenarios for the bridge platform, run by Scripts/test-bridge-platform.ps1;
        // `run` never returns, so they cannot live in an XCTest case.
        .executableTarget(name: "WSUBridgePlatformCheck", dependencies: [
            "WSUBridgePlatform", "WSUPlatform", "CWSUBridge",
            // Core Graphics's text, compared with the bridge's.
            shim("CoreGraphics"),
        ]),
        .testTarget(name: "osTests", dependencies: [shim("os")]),
        // The bridge platform for its web engine, Microsoft Edge WebView2.
        .testTarget(name: "WebKitTests", dependencies: [shim("WebKit"), shim("AppKit"), "WSUPlatform", "WSUBridgePlatform"]),
        .testTarget(name: "AccelerateTests", dependencies: [shim("Accelerate")]),
        .testTarget(name: "IOKitTests", dependencies: [shim("IOKit"), "FoundationCompat"]),
        // A module built the way an app is, with Apple's module names through
        // aliases: it draws an SVG file off screen with WebKit and measures
        // the picture with Accelerate, in the shapes LAD does.
        .testTarget(
            name: "WebKitAppTests",
            dependencies: [
                shim("WebKit"), shim("AppKit"), shim("Accelerate"), shim("os"), shim("ObjectiveC"), "FoundationCompat",
                "WSUPlatform", "WSUBridgePlatform",
            ],
            swiftSettings: [
                .unsafeFlags(["WebKit", "AppKit", "Accelerate", "os", "ObjectiveC"].flatMap { ["-module-alias", "\($0)=WSU\($0)"] }),
            ]
        ),
    ] + systemTests,
    swiftLanguageModes: [.v5]
)

// A warning in our own code fails the build. Vendored C is left as it is.
let ourCTargets: Set = ["CWSUBridge", "wsu-launch-probe"]
for target in package.targets where !["CWSUZlib", "CWSULZFSE"].contains(target.name) {
    if ourCTargets.contains(target.name) {
        target.cSettings = (target.cSettings ?? []) + [.unsafeFlags(["-Werror"])]
    } else {
        target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-warnings-as-errors"])]
    }
}
