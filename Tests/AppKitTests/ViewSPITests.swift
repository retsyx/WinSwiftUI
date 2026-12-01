// Deliberately not `@testable`: what this file does, another module can do.
import WSUAppKit
import WSUPlatform
import XCTest

/// A view another module makes that the platform never shows, as the
/// SwiftUI runtime's stand-ins for its controls are.
private final class ElementlessView: NSView {
    override var _ownsPlatformElement: Bool { false }
    override var isFlipped: Bool { true }
}

/// The SPI the SwiftUI runtime builds on, used from outside AppKit.
final class ViewSPITests: XCTestCase {
    func testAViewOfAnotherModuleCanOwnNoElement() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let content = window.contentView!
            let view = ElementlessView(frame: rect(10, 20, 100, 50))
            let inner = NSView(frame: rect(0, 0, 10, 10))
            view.addSubview(inner)
            let elementsBefore = (content._platformElement as! HeadlessElement).children.count
            content.addSubview(view)

            XCTAssertNil(view._platformElement, "the view costs the platform nothing")
            XCTAssertNil(inner._platformElement, "nor do its subviews")
            XCTAssertEqual((content._platformElement as! HeadlessElement).children.count, elementsBefore)

            // It is still a view for everything AppKit does without the platform.
            XCTAssertTrue(view.window === window)
            XCTAssertTrue(content.hitTest(NSPoint(x: 50, y: 30)) === view)
            XCTAssertEqual(view.convert(NSPoint(x: 0, y: 0), to: nil), NSPoint(x: 10, y: 70))
        }
    }
}
