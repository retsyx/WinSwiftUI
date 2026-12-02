// swift-tools-version: 5.9
import PackageDescription

// Hello, written as a macOS SwiftUI app. Scripts\build-app.ps1 Examples\Hello
// builds it for Windows with no recipe.
let package = Package(
    name: "Hello",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Hello"),
    ]
)
