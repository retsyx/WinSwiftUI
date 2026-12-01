@testable import WSUAppKit
import WSUPlatform
import XCTest

/// What a view says to assistive technology reaches its platform element.
final class ElementAccessibilityTests: XCTestCase {
    func testAViewsRoleLabelAndHelpReachItsElement() {
        onMainActor {
            _ = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(0, 0, 100, 50))
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.image)
            view.setAccessibilityLabel("Bracket preview")
            window.contentView?.addSubview(view)
            XCTAssertEqual(view.headless.accessibility.role, .image)
            XCTAssertEqual(view.headless.accessibility.label, "Bracket preview")

            // Changed while in the window: pushed at once.
            view.setAccessibilityHelp("The part as it was last built")
            view.setAccessibilityValue(3)
            XCTAssertEqual(view.headless.accessibility.hint, "The part as it was last built")
            XCTAssertEqual(view.headless.accessibility.value, "3")
            view.setAccessibilityRole(.checkBox)
            XCTAssertEqual(view.headless.accessibility.role, .toggle)
        }
    }

    func testAViewThatSaysNothingLeavesItsElementAlone() {
        onMainActor {
            _ = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(0, 0, 100, 50))
            view.identifier = NSUserInterfaceItemIdentifier("plain")
            window.contentView?.addSubview(view)
            XCTAssertEqual(view.headless.accessibility.role, .none)
            XCTAssertNil(view.headless.accessibility.label)
            XCTAssertEqual(view.headless.accessibility.identifier, "plain", "the identifier still goes")
        }
    }

    func testAGreyImageIsDrawnWithoutTrapping() throws {
        try onMainActor {
            _ = installHeadlessPlatform()
            // A 2 by 1 image of 8-bit grey: black, then white.
            let bytes: [UInt8] = [0, 255]
            let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as NSData))
            let grey = try XCTUnwrap(CGImage(
                width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let image = NSImage(cgImage: grey, size: NSSize(width: 2, height: 1))
            // Converted to premultiplied colour: one pixel a point.
            let platformImage = try XCTUnwrap(image._platformImage())
            XCTAssertEqual(platformImage.size, CGSize(width: 2, height: 1))
        }
    }
}
