import Foundation
import XCTest

@testable import WSUPlatform

/// `PlatformWindow.element(at:)`, the amendment to version 2 of the seam
/// (`wsu_window_element_at`): the press hit test's target, asked without a
/// press.
@MainActor
final class ElementAtTests: XCTestCase {
    func testItIsThePressHitTestsTarget() {
        let f = Fixture()
        let outer = f.target("outer", rect(10, 10, 200, 200))
        let inner = f.target("inner", rect(20, 20, 50, 50), in: outer)
        // A hover-only element in front takes no presses.
        let hover = f.container(rect(0, 0, 300, 300))
        hover.tracksPointer = true
        hover.input.pointerEntered = { _ in }
        hover.input.pointerExited = { _ in }
        let box = f.control(.checkBox, rect(250, 10, 40, 30))
        for p in [point(40, 40), point(15, 15), point(5, 5), point(260, 20), point(350, 250)] {
            XCTAssertTrue(f.window.element(at: p) === f.window.hitTest(p), "at \(p)")
        }
        XCTAssertTrue(f.window.element(at: point(40, 40)) === inner)
        XCTAssertTrue(f.window.element(at: point(15, 15)) === outer)
        XCTAssertNil(f.window.element(at: point(5, 5)), "the root has no handlers")
        XCTAssertTrue(f.window.element(at: point(260, 20)) === box, "a control takes presses with no handlers")
    }

    func testAskingChangesNothing() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let tracker = f.container(rect(0, 0, 100, 100))
        tracker.tracksPointer = true
        let log = f.log
        tracker.input.pointerEntered = { _ in log.add("enter") }
        tracker.input.pointerExited = { _ in log.add("exit") }
        let field = f.field(.textField, rect(200, 0, 100, 32))
        XCTAssertTrue(f.window.element(at: point(10, 10)) === a)
        XCTAssertTrue(f.window.element(at: point(210, 10)) === field)
        XCTAssertEqual(log.entries, [], "no handler is called")
        XCTAssertEqual(f.window.hoveredElements.count, 0, "nothing is hovered")
        XCTAssertNil(f.window.pointerLocation, "the pointer has not moved")
        XCTAssertNil(f.window.focusedElement, "a field is not focused as a press would focus it")
        XCTAssertNil(f.window.capturedElement)
    }

    func testCaptureIsNotConsidered() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.target("b", rect(200, 0, 100, 100))
        a.input.pointerDown = { _ in
            a.capturePointer()
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertTrue(f.window.capturedElement === a)
        XCTAssertTrue(f.window.element(at: point(250, 50)) === b, "the hit test, not the capturing element")
        XCTAssertTrue(f.window.capturedElement === a, "and the capture stays")
        f.window.userPointerUp(at: point(10, 10))
    }

    func testThroughTheLayers() {
        let f = Fixture()
        let behind = f.target("behind", rect(0, 0, 400, 300))
        let sheet = f.platform.makeContainer() as! HeadlessElement
        sheet.frame = rect(0, 0, 200, 100)
        f.logPointer(sheet, "sheet")
        XCTAssertTrue(f.window.showSheet(sheet, size: CGSize(width: 200, height: 100)))
        // The sheet is at the top, centred: (100, 0) to (300, 100).
        XCTAssertTrue(f.window.element(at: point(150, 50)) === sheet)
        XCTAssertNil(f.window.element(at: point(50, 50)), "outside a sheet, nothing")
        f.window.dismissSheet(sheet)
        XCTAssertTrue(f.window.element(at: point(50, 50)) === behind)

        let anchor = f.container(rect(100, 100, 50, 20))
        let content = f.platform.makeContainer() as! HeadlessElement
        content.frame = rect(0, 0, 80, 40)
        f.logPointer(content, "popover")
        XCTAssertTrue(f.platform.showPopover(content, size: CGSize(width: 80, height: 40), anchor: anchor,
                                             anchorRect: rect(0, 0, 50, 20), preferredEdge: .bottom) {})
        let region = f.window.popovers[0].frameInWindow
        XCTAssertTrue(f.window.element(at: point(region.midX, region.midY)) === content, "inside a popover, its content")
        XCTAssertTrue(f.window.element(at: point(10, 10)) === behind,
                      "outside every popover, the hit test goes on behind; a press would dismiss them")
        XCTAssertEqual(f.window.popovers.count, 1, "asking dismisses nothing")
        XCTAssertEqual(f.log.entries, [])
    }

    func testAClosedWindowAnswersNothing() {
        let f = Fixture()
        f.target("a", rect(0, 0, 100, 100))
        f.window.close()
        XCTAssertNil(f.window.element(at: point(10, 10)))
    }

    /// Version 3 (V6): an alert over the window takes every press, so
    /// nothing in the window answers while it is shown: one shown in the
    /// window, or an app-wide one, which is over the active window.
    func testAnAlertOverTheWindowAnswersNothing() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: false)
        let alert = PlatformAlert(title: "Sure?", buttons: [.init(title: "OK")])
        let inWindow = f.platform.presentAlert(alert, in: f.window, completion: { _ in })
        XCTAssertNil(f.window.element(at: point(10, 10)), "an alert in the window")
        inWindow?.dismiss(button: 0)
        XCTAssertTrue(f.window.element(at: point(10, 10)) === a, "answered, the window answers again")

        let appWide = f.platform.presentAlert(alert, in: nil, completion: { _ in })
        XCTAssertNil(f.window.element(at: point(10, 10)), "an app-wide alert is over the active window")
        appWide?.dismiss(button: 0)
        XCTAssertTrue(f.window.element(at: point(10, 10)) === a)

        let inOther = f.platform.presentAlert(alert, in: other, completion: { _ in })
        XCTAssertTrue(f.window.element(at: point(10, 10)) === a, "an alert in another window is not over this one")
        inOther?.dismiss(button: 0)
    }
}
