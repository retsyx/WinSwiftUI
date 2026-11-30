// swift-tools-version: 6.0
import PackageDescription

// Spike 3.2: translates the subset of Metal Shading Language that LAD uses
// into HLSL for Direct3D 11. See Docs/shader-translator-spike.md.
//
// The translator itself has moved into the general layer as the root
// package's `WSUShaderTranslator`, with its tests (`Tests/ShaderTranslatorTests`).
// What stays here is the command-line front end, `msl2hlsl`, and the C++
// harness in `Harness/` that first proved the translation on a device. The
// Metal shim's tests (`Tests/MetalTests`) now make the same checks through
// the Metal API.

let package = Package(
    name: "ShaderTranslatorSpike",
    products: [
        .executable(name: "msl2hlsl", targets: ["msl2hlsl"]),
    ],
    dependencies: [
        .package(name: "WinSwiftUI", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "msl2hlsl", dependencies: [
            .product(name: "WSUShaderTranslator", package: "WinSwiftUI"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
