import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// `NSColor(_: Color)`: SwiftUI's colours as AppKit's.

@MainActor
final class ColorBridgeTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let platform = HeadlessPlatform()
        Platform.install(platform)
        return platform
    }

    /// The colour's sRGB components in an appearance, in 255ths, and its alpha.
    private func components(_ color: NSColor, in name: NSAppearance.Name) throws -> (rgb: [Int], alpha: CGFloat) {
        var resolved: NSColor?
        try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        let srgb = try XCTUnwrap(resolved)
        func level(_ value: CGFloat) -> Int { Int((value * 255).rounded()) }
        return ([level(srgb.redComponent), level(srgb.greenComponent), level(srgb.blueComponent)], srgb.alphaComponent)
    }

    func testAFixedColourIsAComponentColour() throws {
        _ = install()
        let color = NSColor(Color(red: 0.2, green: 0.4, blue: 0.6, opacity: 0.5))
        XCTAssertEqual(color.type, .componentBased)
        XCTAssertEqual(color.redComponent, 0.2, accuracy: 1e-9)
        XCTAssertEqual(color.greenComponent, 0.4, accuracy: 1e-9)
        XCTAssertEqual(color.blueComponent, 0.6, accuracy: 1e-9)
        XCTAssertEqual(color.alphaComponent, 0.5, accuracy: 1e-9)

        // Hue 0 at full saturation and brightness is red.
        XCTAssertEqual(try components(NSColor(Color(hue: 0, saturation: 1, brightness: 1)), in: .aqua).rgb, [255, 0, 0])
        // Linear 0.5 is 0.7354 encoded: 188 of 255.
        let linear = NSColor(Color(.sRGBLinear, red: 0.5, green: 0, blue: 1, opacity: 1))
        XCTAssertEqual(try components(linear, in: .aqua).rgb, [188, 0, 255])
    }

    func testASystemColourFollowsTheAppearance() throws {
        _ = install()
        let red = NSColor(Color.red)
        // macOS's system red: (255, 59, 48) light, (255, 69, 58) dark.
        XCTAssertEqual(try components(red, in: .aqua).rgb, [255, 59, 48])
        XCTAssertEqual(try components(red, in: .darkAqua).rgb, [255, 69, 58])

        // Primary is the label colour: black or white at 0.85.
        let primary = NSColor(Color.primary)
        XCTAssertEqual(try components(primary, in: .aqua).rgb, [0, 0, 0])
        XCTAssertEqual(try components(primary, in: .darkAqua).rgb, [255, 255, 255])
        XCTAssertEqual(try components(primary, in: .aqua).alpha, 0.85, accuracy: 1e-6)
    }

    func testTheAccentIsThePlatforms() throws {
        let platform = install()
        let accent = platform.appearance.accent
        let color = try components(NSColor(Color.accentColor), in: .aqua)
        func level(_ value: Float) -> Int { Int((value * 255).rounded()) }
        XCTAssertEqual(color.rgb, [level(accent.red), level(accent.green), level(accent.blue)])
    }

    func testAFainterDynamicColourStaysDynamic() throws {
        _ = install()
        let faint = NSColor(Color.primary.opacity(0.5))
        // Half of the label's 0.85, on black in the light appearance and on
        // white in the dark.
        XCTAssertEqual(try components(faint, in: .aqua).rgb, [0, 0, 0])
        XCTAssertEqual(try components(faint, in: .aqua).alpha, 0.425, accuracy: 1e-6)
        XCTAssertEqual(try components(faint, in: .darkAqua).rgb, [255, 255, 255])
        XCTAssertEqual(try components(faint, in: .darkAqua).alpha, 0.425, accuracy: 1e-6)

        // A fixed colour made fainter is still a component colour.
        let fixed = NSColor(Color(red: 1, green: 0, blue: 0).opacity(0.25))
        XCTAssertEqual(fixed.type, .componentBased)
        XCTAssertEqual(fixed.alphaComponent, 0.25, accuracy: 1e-9)
    }

    func testAnAppKitColourComesBackEqual() {
        _ = install()
        let original = NSColor(displayP3Red: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        XCTAssertEqual(NSColor(Color(nsColor: original)), original)
        XCTAssertEqual(NSColor(Color(nsColor: .controlAccentColor)), NSColor.controlAccentColor)
    }
}
