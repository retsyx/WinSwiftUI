import Foundation
import XCTest

@testable import WSUPlatform

/// `InputHandlers.pointerCanceled`: a press an element handled, or a capture
/// it holds, ends without a release reaching it.
@MainActor
final class CancellationTests: XCTestCase {
    /// A target that logs its pointer events and its cancellations.
    @discardableResult
    private func target(_ f: Fixture, _ name: String, _ frame: CGRect, in parent: HeadlessElement? = nil,
                        handles: Bool = true) -> HeadlessElement {
        let element = f.target(name, frame, in: parent, handles: handles)
        element.input.pointerCanceled = { [log = f.log] in log.add("\(name).canceled") }
        return element
    }

    // MARK: Causes

    func testADragStartedFromTheElementCancelsItsPressAfterTheHandlerReturns() {
        let f = Fixture()
        let source = target(f, "source", rect(0, 0, 100, 100))
        let log = f.log
        source.input.pointerMoved = { _ in
            log.add("source.moved")
            _ = source.beginDrag(items: [DataItem(type: "public.utf8-plain-text", data: Data("x".utf8))],
                                 preview: nil, allowed: .copy) { _ in }
            log.add("source.moved.end")
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        f.window.userPointerMove(to: point(20, 10))
        f.window.userPointerUp(at: point(30, 10))
        XCTAssertEqual(log.entries, ["source.down(10, 10)", "source.moved", "source.moved.end", "source.canceled"],
                       "one cancellation, after the handler, and no pointerUp")
        XCTAssertNil(f.window.pressHandler)
        XCTAssertNil(f.platform.activeDrag, "the release dropped the drag")
    }

    func testTheElementLeavingItsWindowCancelsItsPress() {
        let f = Fixture()
        target(f, "behind", rect(0, 0, 400, 300))
        let a = target(f, "a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertTrue(f.window.pressHandler === a)
        a.removeFromParent()
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"],
                       "the release of a cancelled press goes nowhere, not even to what is now under the pointer")
    }

    func testMovingTheElementToAnotherWindowCancelsItsPress() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        let other = f.platform.makeHeadlessWindow()
        f.window.userPointerDown(at: point(10, 10))
        other.rootElement.insertChild(a, at: nil)
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"])
    }

    func testHidingTheElementOrAnAncestorCancelsItsPress() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 200, 200))
        target(f, "a", rect(0, 0, 100, 100), in: parent)
        f.window.userPointerDown(at: point(10, 10))
        parent.isHidden = true
        parent.isHidden = false
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"])
    }

    func testDisablingTheElementCancelsItsPress() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        a.isEnabled = false
        a.isEnabled = true
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"])
    }

    func testMinimizingTheWindowCancelsThePress() {
        let f = Fixture()
        target(f, "a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        f.window.minimize()
        f.window.restore()
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"])
    }

    func testHidingTheWindowCancelsThePress() {
        let f = Fixture()
        target(f, "a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        f.window.hide()
        f.window.show(activating: true)
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled"])
    }

    func testClosingTheWindowCancelsThePressBeforeItCloses() {
        let f = Fixture()
        target(f, "a", rect(0, 0, 100, 100))
        let delegate = WindowDelegateRecorder("w", log: f.log)
        f.window.delegate = delegate
        f.window.userPointerDown(at: point(10, 10))
        f.window.close()
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled", "w.active(false)", "w.didClose"])
    }

    func testACaptureHeldWithoutAPressIsCancelledToo() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        a.capturePointer()
        a.isHidden = true
        XCTAssertEqual(f.log.entries, ["a.canceled"])
        XCTAssertNil(f.window.capturedElement)
    }

    // MARK: Who hears it

    func testThePressHandlerAndTheCapturingElementEachHearItOnce() {
        let f = Fixture()
        let parent = target(f, "parent", rect(0, 0, 200, 200))
        let child = target(f, "child", rect(0, 0, 100, 100), in: parent)
        child.input.pointerDown = { [log = f.log] _ in
            log.add("child.down")
            child.capturePointer()
            return false
        }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertTrue(f.window.pressHandler === parent)
        XCTAssertTrue(f.window.capturedElement === child)
        parent.isHidden = true
        child.removeFromParent()
        XCTAssertEqual(f.log.entries, ["child.down", "parent.down(10, 10)", "parent.canceled", "child.canceled"])
    }

    func testAnElementThatHandledThePressAndCapturesHearsItOnce() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        a.input.pointerDown = { _ in
            a.capturePointer()
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        a.isHidden = true
        a.removeFromParent()
        XCTAssertEqual(f.log.entries, ["a.canceled"])
    }

    func testACancellationWaitsForTheRunningHandler() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        a.input.pointerDown = { [log = f.log] _ in
            log.add("a.down")
            a.isHidden = true
            log.add("a.down.end")
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.down", "a.down.end", "a.canceled"])
    }

    func testAnElementThatDidNotHandleThePressHearsNothing() {
        let f = Fixture()
        let parent = target(f, "parent", rect(0, 0, 200, 200))
        target(f, "child", rect(0, 0, 100, 100), in: parent, handles: false)
        f.window.userPointerDown(at: point(10, 10))
        f.log.clear()
        parent.children[0].isHidden = true
        XCTAssertEqual(f.log.entries, [], "the child declined the press, so hiding it cancels nothing")
        parent.isHidden = true
        XCTAssertEqual(f.log.entries, ["parent.canceled"])
    }

    // MARK: Not a cancellation

    func testAReleaseThatReachesThePressIsNotACancellation() {
        let f = Fixture()
        let a = target(f, "a", rect(0, 0, 100, 100))
        f.window.userClick(at: point(10, 10))
        f.window.userPointerDown(at: point(10, 10))
        a.capturePointer()
        a.releasePointer()
        f.window.userPointerUp(at: point(10, 10))
        a.isHidden = true
        f.window.hide()
        XCTAssertFalse(f.log.entries.contains("a.canceled"))
        XCTAssertNil(f.window.pressHandler)
    }

    func testTheNextPressIsDeliveredAsUsual() {
        let f = Fixture()
        target(f, "a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        f.window.minimize()
        f.window.restore()
        // Pressed again without the release ever arriving: the new press is a fresh one.
        f.window.userPointerDown(at: point(20, 20))
        f.window.userPointerUp(at: point(20, 20))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.canceled", "a.down(20, 20)", "a.up(20, 20)"])
    }

    // MARK: Controls

    func testACancelledSliderDragEndsWithoutAnotherValue() {
        let f = Fixture()
        let slider = f.control(.slider, rect(0, 0, 100, 32))
        slider.setRange(minimum: 0, maximum: 10, step: 1)
        let log = f.log
        slider.handlers.editingChanged = { log.add("editing(\($0))") }
        slider.handlers.valueChanged = { log.add("value(\($0))") }
        slider.input.pointerCanceled = { log.add("canceled") }
        f.window.userPointerDown(at: point(30, 10))
        XCTAssertTrue(slider.isPressed)
        slider.isHidden = true
        XCTAssertFalse(slider.isPressed)
        slider.isHidden = false
        f.window.userPointerUp(at: point(80, 10))
        XCTAssertEqual(log.entries, ["editing(true)", "value(3.0)", "canceled", "editing(false)"])
    }

    func testACancelledButtonPressDoesNotActivate() {
        let f = Fixture()
        let button = f.control(.button, rect(0, 0, 100, 32))
        var presses = 0
        button.handlers.activated = { presses += 1 }
        f.window.userPointerDown(at: point(10, 10))
        button.isEnabled = false
        button.isEnabled = true
        f.window.userPointerUp(at: point(10, 10))
        XCTAssertEqual(presses, 0)
        XCTAssertFalse(button.isPressed)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(presses, 1)
    }
}
