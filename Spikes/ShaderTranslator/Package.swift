// swift-tools-version: 6.0
import PackageDescription

// Spike 3.2: translates the subset of Metal Shading Language that LAD uses
// into HLSL for Direct3D 11. See Docs/shader-translator-spike.md.

let package = Package(
    name: "ShaderTranslator",
    products: [
        .library(name: "ShaderTranslator", targets: ["ShaderTranslator"]),
        .executable(name: "msl2hlsl", targets: ["msl2hlsl"]),
    ],
    targets: [
        .target(name: "ShaderTranslator"),
        .executableTarget(name: "msl2hlsl", dependencies: ["ShaderTranslator"]),
        .testTarget(
            name: "ShaderTranslatorTests",
            dependencies: ["ShaderTranslator"],
            exclude: ["Fixtures"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
