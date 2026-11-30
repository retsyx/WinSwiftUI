import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class KeyboardTests: XCTestCase {
    private func focusable(_ f: Fixture, _ name: String, _ frame: CGRect = rect(0, 0, 10, 10),
                           in parent: HeadlessElement? = nil) -> HeadlessElement {
        let element = f.container(frame, in: parent, name: name)
        element.isFocusable = true
        let log = f.log
        element.input.focusChanged = { log.add("\(name).focus(\($0))") }
        return element
    }

    private func logKeys(_ element: HeadlessElement, _ name: String, _ log: EventLog, handles: Bool) {
        element.input.keyDown = { log.add("\(name).down(\($0.characters))"); return handles }
        element.input.keyUp = { log.add("\(name).up(\($0.characters))"); return handles }
    }

    // MARK: Focus

    func testFocusSucceedsOnlyOnAFocusableEnabledVisibleElementInAWindow() {
        let f = Fixture()
        let plain = f.container(rect(0, 0, 10, 10))
        XCTAssertFalse(plain.focus(), "not focusable")
        let a = focusable(f, "a")
        XCTAssertTrue(a.focus())
        XCTAssertTrue(f.window.focusedElement === a)

        let parent = f.container(rect(0, 0, 10, 10))
        let b = focusable(f, "b", in: parent)
        parent.isEnabled = false
        XCTAssertFalse(b.focus(), "a disabled ancestor disables it")
        parent.isEnabled = true
        parent.isHidden = true
        XCTAssertFalse(b.focus(), "a hidden ancestor hides it")
        parent.isHidden = false
        b.removeFromParent()
        XCTAssertFalse(b.focus(), "not in a window")
        XCTAssertTrue(f.window.focusedElement === a)
        XCTAssertEqual(f.log.entries, ["a.focus(true)"])
    }

    func testFocusWorksInAWindowThatIsNotShownOrActive() {
        let platform = HeadlessPlatform()
        let window = platform.makeHeadlessWindow()
        let element = platform.makeContainer() as! HeadlessElement
        element.isFocusable = true
        var focus: [Bool] = []
        element.input.focusChanged = { focus.append($0) }
        window.rootElement.insertChild(element, at: nil)
        XCTAssertTrue(element.focus())
        XCTAssertTrue(window.focusedElement === element)
        window.show(activating: true)
        XCTAssertTrue(element.isFocused)
        XCTAssertEqual(focus, [true], "focus is taken at once and kept when the window is shown")
    }

    func testFocusChangedIsCalledOnTheOldElementThenTheNew() {
        let f = Fixture()
        let a = focusable(f, "a")
        let b = focusable(f, "b")
        a.focus()
        b.focus()
        b.focus()
        XCTAssertEqual(f.log.entries, ["a.focus(true)", "a.focus(false)", "b.focus(true)"])
        XCTAssertTrue(b.isFocused)
        XCTAssertFalse(a.isFocused)
    }

    func testEachWindowHasItsOwnFocusedElement() {
        let f = Fixture()
        let a = focusable(f, "a")
        let other = f.platform.makeHeadlessWindow()
        let b = f.platform.makeContainer() as! HeadlessElement
        b.isFocusable = true
        other.rootElement.insertChild(b, at: nil)
        a.focus()
        b.focus()
        XCTAssertTrue(f.window.focusedElement === a)
        XCTAssertTrue(other.focusedElement === b)
    }

    func testFocusIsDroppedWhenTheElementCanNoLongerHoldIt() {
        let f = Fixture()
        let a = focusable(f, "a")
        a.focus()
        a.isHidden = true
        XCTAssertNil(f.window.focusedElement)
        a.isHidden = false
        a.focus()
        a.isEnabled = false
        XCTAssertNil(f.window.focusedElement)
        a.isEnabled = true
        a.focus()
        a.isFocusable = false
        a.isFocusable = true
        a.focus()
        let parent = f.container(rect(0, 0, 10, 10))
        parent.insertChild(a, at: nil)
        XCTAssertTrue(a.isFocused, "moving within the window keeps focus")
        parent.removeFromParent()
        XCTAssertNil(f.window.focusedElement)
        XCTAssertEqual(f.log.entries, ["a.focus(true)", "a.focus(false)", "a.focus(true)", "a.focus(false)",
                                       "a.focus(true)", "a.focus(false)", "a.focus(true)", "a.focus(false)"])
    }

    // MARK: Keys

    func testAKeyGoesToThePreviewThenTheFocusedElementThenItsAncestors() {
        let f = Fixture()
        let grandparent = f.container(rect(0, 0, 100, 100))
        let parent = f.container(rect(0, 0, 100, 100), in: grandparent)
        let child = focusable(f, "child", in: parent)
        logKeys(grandparent, "grandparent", f.log, handles: true)
        logKeys(parent, "parent", f.log, handles: true)
        logKeys(child, "child", f.log, handles: false)
        let log = f.log
        f.window.keyPreview = { event, isDown in
            log.add("preview(\(event.characters), \(isDown ? "down" : "up"))")
            return false
        }
        child.focus()
        f.log.clear()
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.letter("x"), characters: "x"))
        XCTAssertEqual(f.log.entries, ["preview(x, down)", "child.down(x)", "parent.down(x)",
                                       "preview(x, up)", "child.up(x)", "parent.up(x)"])
    }

    func testThePreviewCanConsumeAKey() {
        let f = Fixture()
        let child = focusable(f, "child")
        logKeys(child, "child", f.log, handles: true)
        child.focus()
        f.log.clear()
        f.window.keyPreview = { _, _ in true }
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.letter("x"), characters: "x"))
        XCTAssertEqual(f.log.entries, [])
    }

    func testWithNothingFocusedKeysGoToTheRoot() {
        let f = Fixture()
        logKeys(f.root, "root", f.log, handles: false)
        XCTAssertFalse(f.window.userPressesKey(VirtualKey.letter("q"), characters: "q"))
        XCTAssertEqual(f.log.entries, ["root.down(q)", "root.up(q)"])
    }

    func testKeyEventsCarryWhatTheTestGives() {
        let f = Fixture()
        var events: [KeyEvent] = []
        f.root.input.keyDown = { events.append($0); return true }
        f.platform.advanceClock(by: 2)
        let event = KeyEvent(virtualKey: 0x41, scanCode: 30, characters: "A", charactersIgnoringModifiers: "a",
                             modifiers: .shift, isRepeat: true, timestamp: 9)
        f.window.userKeyDown(event)
        f.window.userChangesModifiers(to: .control)
        f.window.userPressesKey(0x53)
        XCTAssertEqual(events, [event, KeyEvent(virtualKey: 0x53, modifiers: .control, timestamp: 2)])
    }

    func testChangingModifiersCallsModifiersChangedUpTheChain() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 100, 100))
        let child = focusable(f, "child", in: parent)
        let log = f.log
        parent.input.modifiersChanged = { log.add("parent(\($0.rawValue))") }
        child.input.modifiersChanged = { log.add("child(\($0.rawValue))") }
        child.focus()
        f.log.clear()
        f.window.userChangesModifiers(to: [.shift, .control])
        f.window.userChangesModifiers(to: [.shift, .control])
        f.window.userChangesModifiers(to: [])
        XCTAssertEqual(f.log.entries, ["child(3)", "parent(3)", "child(0)", "parent(0)"])
        XCTAssertEqual(f.platform.currentModifiers, [])
    }

    func testAnUnhandledTabMovesFocusInTreeOrder() {
        let f = Fixture()
        let a = focusable(f, "a")
        let group = f.container(rect(0, 0, 10, 10))
        let b = focusable(f, "b", in: group)
        let c = focusable(f, "c")
        let disabled = focusable(f, "disabled")
        disabled.isEnabled = false
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(a.isFocused)
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(b.isFocused)
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(c.isFocused)
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(a.isFocused, "it wraps, skipping the disabled element")
        f.window.userPressesKey(VirtualKey.tab, characters: "\t", modifiers: .shift)
        XCTAssertTrue(c.isFocused)
    }

    func testTabStaysInsideAShownSheet() {
        let f = Fixture()
        let outside = focusable(f, "outside")
        let sheet = f.platform.makeContainer() as! HeadlessElement
        let first = f.platform.makeContainer() as! HeadlessElement
        let second = f.platform.makeContainer() as! HeadlessElement
        for element in [first, second] {
            element.isFocusable = true
            sheet.insertChild(element, at: nil)
        }
        outside.focus()
        _ = f.window.showSheet(sheet, size: CGSize(width: 100, height: 100))
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(first.isFocused)
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(first.isFocused, "focus cycles within the sheet")
        f.window.dismissSheet(sheet)
        XCTAssertNil(f.window.focusedElement, "focus left with the sheet")
    }

    func testAHandledTabDoesNotMoveFocus() {
        let f = Fixture()
        let a = focusable(f, "a")
        _ = focusable(f, "b")
        a.input.keyDown = { $0.virtualKey == VirtualKey.tab }
        a.focus()
        f.window.userPressesKey(VirtualKey.tab, characters: "\t")
        XCTAssertTrue(a.isFocused)
    }

    func testAFocusedControlHandlesItsKeys() {
        let f = Fixture()
        let button = f.control(.button)
        var presses = 0
        button.handlers.activated = { presses += 1 }
        button.focus()
        f.window.userPressesKey(VirtualKey.space, characters: " ")
        f.window.userPressesKey(VirtualKey.enter, characters: "\r")
        XCTAssertEqual(presses, 2)

        let slider = f.control(.slider)
        slider.setRange(minimum: 0, maximum: 10, step: 2)
        var values: [Double] = []
        slider.handlers.valueChanged = { values.append($0) }
        slider.focus()
        f.window.userPressesKey(VirtualKey.right)
        f.window.userPressesKey(VirtualKey.right)
        f.window.userPressesKey(VirtualKey.left)
        XCTAssertEqual(values, [2, 4, 2])

        let picker = f.control(.picker)
        picker.items = ["a", "b"]
        var selections: [Double] = []
        picker.handlers.valueChanged = { selections.append($0) }
        picker.focus()
        f.window.userPressesKey(VirtualKey.down)
        f.window.userPressesKey(VirtualKey.down)
        XCTAssertEqual(selections, [1])
    }
}
