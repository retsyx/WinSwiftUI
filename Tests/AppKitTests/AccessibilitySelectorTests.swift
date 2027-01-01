@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Accessibility methods sent by name, as to an object that Mac code knows
/// nothing else of.
@MainActor
final class AccessibilitySelectorTests: XCTestCase {
    private final class Gauge: NSView {
        override func accessibilityRole() -> NSAccessibility.Role? { .slider }
        override func accessibilityValue() -> Any? { NSNumber(value: 4) }
    }

    private func send(_ name: String, to object: NSObject) -> Any? {
        object.perform(NSSelectorFromString(name))?.takeUnretainedValue()
    }

    func testAViewsOverridesAnswer() {
        let view = NSView(frame: .zero), gauge = Gauge(frame: .zero)
        view.addSubview(gauge)
        gauge.setAccessibilityLabel("speed")
        XCTAssertEqual(send("accessibilityRole", to: gauge) as? String, "AXSlider")
        XCTAssertEqual(send("accessibilityValue", to: gauge) as? NSNumber, NSNumber(value: 4))
        XCTAssertEqual(send("accessibilityLabel", to: gauge) as? String, "speed")
        XCTAssertTrue(send("accessibilityParent", to: gauge) as AnyObject? === view)
        XCTAssertEqual((send("accessibilityChildren", to: view) as? [Any])?.count, 1)
        XCTAssertNil(send("accessibilityRole", to: view))
    }

    func testAnElementAnswers() {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityValue("lid")
        XCTAssertTrue(element.responds(to: NSSelectorFromString("accessibilityRole")))
        XCTAssertEqual(send("accessibilityRole", to: element) as? String, "AXStaticText")
        XCTAssertEqual(send("accessibilityValue", to: element) as? String, "lid")
        XCTAssertNil(send("accessibilityChildren", to: element))
    }

    /// A Mac's screen reader tells the app it is there; nothing has to
    /// change for it.
    func testAScreenReaderMayAnnounceItself() {
        let application = NSApplication.shared
        let method = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        XCTAssertTrue(application.responds(to: method))
        application.perform(method, with: NSNumber(value: true), with: "AXEnhancedUserInterface")
    }
}
