import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class PointerTests: XCTestCase {
    func testPressMoveAndReleaseCarryTheirButtonsAndState() {
        let f = Fixture()
        let a = f.container(rect(10, 10, 100, 100))
        var events: [PointerEvent] = []
        a.input.pointerDown = { events.append($0); return true }
        a.input.pointerMoved = { events.append($0); return true }
        a.input.pointerUp = { events.append($0); return true }
        f.platform.advanceClock(by: 3)
        f.window.userChangesModifiers(to: .shift)
        f.window.userPointerDown(at: point(20, 30))
        XCTAssertEqual(f.platform.currentPointerButtons, .primary)
        f.window.userPointerMove(to: point(25, 35))
        f.window.userPointerUp(at: point(25, 35))
        XCTAssertEqual(f.platform.currentPointerButtons, [])
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0], PointerEvent(location: point(10, 20), windowLocation: point(20, 30), button: .primary,
                                               buttons: .primary, modifiers: .shift, clickCount: 1, timestamp: 3))
        XCTAssertEqual(events[1], PointerEvent(location: point(15, 25), windowLocation: point(25, 35), button: [],
                                               buttons: .primary, modifiers: .shift, clickCount: 0, timestamp: 3))
        XCTAssertEqual(events[2], PointerEvent(location: point(15, 25), windowLocation: point(25, 35), button: .primary,
                                               buttons: [], modifiers: .shift, clickCount: 1, timestamp: 3))
    }

    func testMovesWithNoButtonHeldReachOnlyTrackingElements() {
        let f = Fixture()
        let outer = f.target("outer", rect(0, 0, 200, 200))
        let inner = f.target("inner", rect(0, 0, 100, 100), in: outer, handles: false)
        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.log.entries, [])
        outer.tracksPointer = true
        f.window.userPointerMove(to: point(20, 20))
        XCTAssertEqual(f.log.entries, ["outer.moved(20, 20)"], "inner does not track, so the move passes it by")
        inner.tracksPointer = true
        f.log.clear()
        f.window.userPointerMove(to: point(30, 30))
        XCTAssertEqual(f.log.entries, ["inner.moved(30, 30)", "outer.moved(30, 30)"])
    }

    func testMovesWithAButtonHeldReachEveryElement() {
        let f = Fixture()
        f.target("a", rect(0, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        f.window.userPointerMove(to: point(20, 20))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.moved(20, 20)"])
    }

    func testTrackingElementsAreEnteredAndExitedAsThePointerCrossesThem() {
        let f = Fixture()
        func tracking(_ name: String, _ frame: CGRect, in parent: HeadlessElement? = nil) -> HeadlessElement {
            let element = f.container(frame, in: parent)
            element.tracksPointer = true
            let log = f.log
            element.input.pointerEntered = { log.add("\(name).entered\(HeadlessGeometry.format($0.location))") }
            element.input.pointerExited = { log.add("\(name).exited\(HeadlessGeometry.format($0.location))") }
            return element
        }
        let outer = tracking("outer", rect(0, 0, 200, 200))
        _ = tracking("inner", rect(50, 50, 50, 50), in: outer)
        _ = tracking("other", rect(300, 0, 50, 50))

        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.log.entries, ["outer.entered(10, 10)"])
        f.log.clear()
        f.window.userPointerMove(to: point(60, 60))
        XCTAssertEqual(f.log.entries, ["inner.entered(10, 10)"])
        f.log.clear()
        f.window.userPointerMove(to: point(70, 70))
        XCTAssertEqual(f.log.entries, [])
        f.window.userPointerMove(to: point(310, 10))
        XCTAssertEqual(f.log.entries, ["inner.exited(260, -40)", "outer.exited(310, 10)", "other.entered(10, 10)"])
        f.log.clear()
        f.window.userPointerLeaves()
        XCTAssertEqual(f.log.entries, ["other.exited(10, 10)"])
        XCTAssertTrue(f.window.hoveredElements.isEmpty)
    }

    func testAPressSomewhereNewEntersBeforeThePress() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        a.tracksPointer = true
        a.input.pointerEntered = { [log = f.log] _ in log.add("a.entered") }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertEqual(f.log.entries, ["a.entered", "a.down(10, 10)"])
    }

    func testHoverIsFrozenWhileThePointerIsCaptured() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.container(rect(200, 0, 100, 100))
        b.tracksPointer = true
        let log = f.log
        b.input.pointerEntered = { _ in log.add("b.entered") }
        a.input.pointerDown = { _ in a.capturePointer(); return true }
        f.window.userPointerDown(at: point(10, 10))
        f.window.userPointerMove(to: point(250, 50))
        XCTAssertEqual(log.entries, ["a.moved(250, 50)"])
        f.window.userPointerUp(at: point(250, 50))
        XCTAssertEqual(log.entries, ["a.moved(250, 50)", "a.up(250, 50)", "b.entered"])
    }

    func testTwoPressesWithinTheIntervalAreADoubleClick() {
        let f = Fixture()
        let a = f.container(rect(0, 0, 100, 100))
        var counts: [Int] = []
        a.input.pointerDown = { counts.append($0.clickCount); return true }
        f.window.userClick(at: point(10, 10))
        f.platform.advanceClock(by: 0.5)
        f.window.userClick(at: point(11, 12))
        f.platform.advanceClock(by: 0.1)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(counts, [1, 2, 3])
        f.platform.advanceClock(by: 0.6)
        f.window.userClick(at: point(10, 10))
        f.window.userClick(at: point(13, 10))
        f.window.userClick(at: point(13, 10), button: .secondary)
        f.window.userDoubleClick(at: point(50, 50))
        XCTAssertEqual(counts, [1, 2, 3, 1, 1, 1, 1, 2],
                       "too late, too far, another button, then a fresh double click")
    }

    func testTheDoubleClickIntervalIsAPropertyOfThePlatform() {
        let f = Fixture()
        f.platform.doubleClickInterval = 1
        let a = f.container(rect(0, 0, 100, 100))
        var counts: [Int] = []
        a.input.pointerDown = { counts.append($0.clickCount); return true }
        f.window.userClick(at: point(10, 10))
        f.platform.advanceClock(by: 0.9)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(counts, [1, 2])
    }

    func testScrollGoesToTheTargetThenItsAncestors() {
        let f = Fixture()
        let outer = f.container(rect(0, 0, 200, 200))
        let inner = f.container(rect(10, 10, 50, 50), in: outer)
        let log = f.log
        inner.input.scrolled = { log.add("inner\(HeadlessGeometry.format($0.location))"); return false }
        outer.input.scrolled = { log.add("outer\(HeadlessGeometry.format($0.location)) \($0.delta.height)"); return true }
        XCTAssertTrue(f.window.userScroll(at: point(20, 20), delta: CGSize(width: 0, height: -3)))
        XCTAssertEqual(log.entries, ["inner(10, 10)", "outer(20, 20) -3.0"])
    }

    func testAScrollElementScrollsItselfAndPassesTheRestOn() {
        let f = Fixture()
        f.root.input.scrolled = { [log = f.log] _ in log.add("root"); return true }
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 0, 100, 100)
        f.root.insertChild(scroll, at: nil)
        f.container(rect(0, 0, 100, 150), in: scroll)
        let log = f.log
        scroll.offsetChanged = { log.add("offset\(HeadlessGeometry.format($0))") }
        scroll.interactionChanged = { log.add("interaction(\($0))") }
        // Negative y moves away from the start, so the offset grows.
        f.window.userScroll(at: point(50, 50), delta: CGSize(width: 0, height: -40))
        XCTAssertEqual(scroll.offset, point(0, 40))
        f.window.userScroll(at: point(50, 50), delta: CGSize(width: 0, height: -40))
        XCTAssertEqual(scroll.offset, point(0, 50), "the extent is 150 - 100")
        f.window.userScroll(at: point(50, 50), delta: CGSize(width: 0, height: -40))
        XCTAssertEqual(log.entries, ["interaction(true)", "offset(0, 40)", "interaction(false)",
                                     "interaction(true)", "offset(0, 50)", "interaction(false)", "root"])
    }

    func testSettingTheScrollOffsetClampsItAndReportsTheChange() {
        let f = Fixture()
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 0, 100, 100)
        f.root.insertChild(scroll, at: nil)
        f.container(rect(0, 0, 300, 300), in: scroll)
        var offsets: [CGPoint] = []
        var interactions = 0
        scroll.offsetChanged = { offsets.append($0) }
        scroll.interactionChanged = { _ in interactions += 1 }
        scroll.setOffset(point(50, 500), animated: true)
        XCTAssertEqual(scroll.offset, point(0, 200), "only the vertical axis scrolls by default")
        XCTAssertTrue(scroll.lastOffsetWasAnimated)
        scroll.setOffset(point(0, 200), animated: false)
        scroll.setAxes(horizontal: true, vertical: true)
        scroll.setOffset(point(50, 200), animated: false)
        scroll.setAxes(horizontal: false, vertical: false)
        XCTAssertEqual(offsets, [point(0, 200), point(50, 200), .zero])
        XCTAssertEqual(interactions, 0, "only the user's scrolling is an interaction")
    }

    func testMagnifyGoesToTheTargetThenItsAncestors() {
        let f = Fixture()
        let outer = f.container(rect(0, 0, 200, 200))
        let inner = f.container(rect(10, 10, 50, 50), in: outer)
        var events: [MagnifyEvent] = []
        inner.input.magnified = { events.append($0); return false }
        outer.input.magnified = { events.append($0); return true }
        f.platform.advanceClock(by: 4)
        f.window.userChangesModifiers(to: .control)
        XCTAssertTrue(f.window.userMagnify(at: point(20, 20), by: 0.25))
        XCTAssertEqual(events, [
            MagnifyEvent(location: point(10, 10), windowLocation: point(20, 20), magnification: 0.25,
                         modifiers: .control, timestamp: 4),
            MagnifyEvent(location: point(20, 20), windowLocation: point(20, 20), magnification: 0.25,
                         modifiers: .control, timestamp: 4),
        ])
    }

    func testARightClickOpensTheNearestContextMenu() {
        let f = Fixture()
        let owner = f.container(rect(100, 100, 100, 100))
        let menu = f.menu("Context", [MenuItem(title: "Cut", tag: 1)])
        f.logMenu(menu)
        owner.contextMenu = menu
        let child = f.container(rect(10, 10, 20, 20), in: owner)
        child.input.pointerDown = { _ in false }
        f.window.userClick(at: point(115, 120), button: .secondary)
        XCTAssertEqual(f.log.entries, ["Context.open"])
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(menu.popUpElement === owner)
        XCTAssertEqual(menu.popUpLocation, point(15, 20))
        XCTAssertTrue(menu.userChooses(tag: 1))
        XCTAssertEqual(f.log.entries, ["Context.open", "Context.chosen(1)", "Context.closed"])
    }

    func testAnElementsOwnContextMenuWinsAndAHandledReleaseOpensNone() {
        let f = Fixture()
        let outer = f.container(rect(0, 0, 200, 200))
        let outerMenu = f.menu("Outer", [MenuItem(title: "A", tag: 1)])
        outer.contextMenu = outerMenu
        let inner = f.container(rect(0, 0, 50, 50), in: outer)
        let innerMenu = f.menu("Inner", [MenuItem(title: "B", tag: 2)])
        inner.contextMenu = innerMenu
        f.window.userClick(at: point(10, 10), button: .secondary)
        XCTAssertTrue(innerMenu.isOpen)
        XCTAssertFalse(outerMenu.isOpen)
        innerMenu.userDismisses()
        f.window.userClick(at: point(100, 100), button: .secondary)
        XCTAssertTrue(outerMenu.isOpen, "over the outer element outside the inner one")
        outerMenu.userDismisses()
        outer.input.pointerUp = { $0.button == .secondary }
        f.window.userClick(at: point(100, 100), button: .secondary)
        XCTAssertFalse(outerMenu.isOpen, "the release was handled")
    }

    func testAHandledRightClickOpensNoContextMenu() {
        let f = Fixture()
        let owner = f.container(rect(0, 0, 100, 100))
        let menu = f.menu("Context", [MenuItem(title: "Cut", tag: 1)])
        owner.contextMenu = menu
        owner.input.pointerDown = { $0.button == .secondary }
        f.window.userClick(at: point(10, 10), button: .secondary)
        XCTAssertFalse(menu.isOpen)
        f.window.userClick(at: point(10, 10))
        XCTAssertFalse(menu.isOpen, "the primary button never opens it")
    }

    func testClickingAButtonPressesIt() {
        let f = Fixture()
        let button = f.control(.button, rect(10, 10, 80, 30))
        var presses = 0
        button.handlers.activated = { presses += 1 }
        XCTAssertTrue(f.window.userClick(at: point(20, 20)))
        XCTAssertEqual(presses, 1)
        // Pressed inside, released outside: the button keeps the pointer but is not pressed.
        f.window.userPointerDown(at: point(20, 20))
        XCTAssertTrue(button.isPressed)
        f.window.userPointerUp(at: point(200, 200))
        XCTAssertFalse(button.isPressed)
        XCTAssertEqual(presses, 1)
    }

    /// Seam version 2 (note 79): the control's own handling of the primary
    /// button comes first, as WinUI's controls take those presses before
    /// they bubble; its handlers hear the other buttons.
    func testAControlsOwnBehaviourComesBeforeItsInputHandlers() {
        let f = Fixture()
        let button = f.control(.button, rect(0, 0, 80, 30))
        var presses = 0
        var heard: [String] = []
        button.handlers.activated = { presses += 1 }
        button.input.pointerDown = { heard.append("down \($0.button.rawValue)"); return true }
        button.input.pointerUp = { heard.append("up \($0.button.rawValue)"); return true }
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(presses, 1)
        XCTAssertEqual(heard, [])
        f.window.userClick(at: point(10, 10), button: .secondary)
        XCTAssertEqual(heard, ["down 2", "up 2"])
        XCTAssertEqual(presses, 1)
    }

    func testClickingAToggleCheckBoxOrSegmentChangesIt() {
        let f = Fixture()
        let toggle = f.control(.toggle, rect(0, 0, 50, 30))
        let check = f.control(.checkBox, rect(0, 40, 50, 30))
        let segmented = f.control(.segmented, rect(0, 80, 90, 30))
        segmented.items = ["a", "b", "c"]
        var changes: [String] = []
        toggle.handlers.valueChanged = { changes.append("toggle \($0)") }
        check.handlers.valueChanged = { changes.append("check \($0)") }
        segmented.handlers.valueChanged = { changes.append("segment \($0)") }
        f.window.userClick(at: point(10, 10))
        f.window.userClick(at: point(10, 50))
        f.window.userClick(at: point(70, 90))
        f.platform.advanceClock(by: 1)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(changes, ["toggle 1.0", "check 1.0", "segment 2.0", "toggle 0.0"])
    }

    func testASliderFollowsThePointer() {
        let f = Fixture()
        let slider = f.control(.slider, rect(0, 0, 100, 32))
        slider.setRange(minimum: 0, maximum: 10, step: 1)
        var log: [String] = []
        slider.handlers.editingChanged = { log.append("editing(\($0))") }
        slider.handlers.valueChanged = { log.append("value(\($0))") }
        f.window.userPointerDown(at: point(25, 10))
        f.window.userPointerMove(to: point(70, 10))
        f.window.userPointerMove(to: point(300, 10))
        f.window.userPointerUp(at: point(300, 10))
        XCTAssertEqual(log, ["editing(true)", "value(3.0)", "value(7.0)", "value(10.0)", "editing(false)"])
    }

    func testClickingAFieldFocusesIt() {
        let f = Fixture()
        let field = f.field(.textField, rect(0, 0, 200, 30))
        var focus: [Bool] = []
        field.input.focusChanged = { focus.append($0) }
        f.window.userClick(at: point(10, 10))
        XCTAssertTrue(field.isFocused)
        XCTAssertEqual(focus, [true])
    }

    func testAPressActivatesAnInactiveWindow() {
        let f = Fixture()
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: true)
        XCTAssertFalse(f.window.isActive)
        f.window.userClick(at: point(1, 1))
        XCTAssertTrue(f.window.isActive)
        XCTAssertFalse(other.isActive)
    }

    func testThePointerLocationIsInScreenCoordinates() {
        let f = Fixture()
        f.window.frame = rect(100, 50, 400, 332)
        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.platform.pointerLocation, point(110, 92), "the title bar is 32 high")
        XCTAssertEqual(f.window.pointerLocation, point(10, 10))
    }
}
