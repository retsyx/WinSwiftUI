import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class ControlTests: XCTestCase {
    /// Logs every control handler as "name.handler(value)".
    private func logHandlers(_ control: HeadlessControl, _ log: EventLog, consumes: Set<UInt32> = []) {
        control.handlers.activated = { log.add("activated") }
        control.handlers.valueChanged = { log.add("value(\(HeadlessGeometry.format($0)))") }
        control.handlers.textChanged = { log.add("text(\($0))") }
        control.handlers.editingChanged = { log.add("editing(\($0))") }
        control.handlers.colorChanged = { log.add("color(\($0.red))") }
        control.handlers.command = { event in
            log.add("command(\(event.virtualKey))")
            return consumes.contains(event.virtualKey)
        }
        control.handlers.selectionChanged = { log.add("selection(\($0.location),\($0.length))") }
    }

    // MARK: Buttons, toggles, sliders, pickers

    func testPressingAButtonCallsActivated() {
        let f = Fixture()
        let button = f.control(.button)
        logHandlers(button, f.log)
        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(f.log.entries, ["activated"])
    }

    func testAControlTheUserCannotReachTakesNoInput() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 100, 100))
        let button = f.control(.button, in: parent)
        logHandlers(button, f.log)
        button.isEnabled = false
        XCTAssertFalse(button.userPresses())
        button.isEnabled = true
        parent.isEnabled = false
        XCTAssertFalse(button.userPresses())
        parent.isEnabled = true
        parent.isHidden = true
        XCTAssertFalse(button.userPresses())
        parent.isHidden = false
        button.removeFromParent()
        XCTAssertFalse(button.userPresses())
        XCTAssertEqual(f.log.entries, [])
    }

    func testProgrammaticChangesCallNoHandlers() {
        let f = Fixture()
        let slider = f.control(.slider)
        let picker = f.control(.picker)
        let well = f.control(.colorWell)
        let field = f.field()
        for control in [slider, picker, well, field] { logHandlers(control, f.log) }
        slider.setRange(minimum: 0, maximum: 10, step: 1)
        slider.value = 5
        picker.items = ["a", "b"]
        picker.value = 1
        well.setColor(.white, supportsAlpha: false)
        field.text = "hello"
        field.selection = NSRange(location: 1, length: 2)
        field.insert("X")
        field.focus()
        XCTAssertEqual(field.text, "hXlo")
        XCTAssertEqual(field.insertions, ["X"])
        XCTAssertEqual(f.log.entries, [], "focus() calls focusChanged, but no control handler")
    }

    func testTogglesAndCheckBoxesFlip() {
        let f = Fixture()
        let toggle = f.control(.toggle)
        let check = f.control(.checkBox)
        logHandlers(toggle, f.log)
        logHandlers(check, f.log)
        toggle.userPresses()
        toggle.userPresses()
        check.userSetsValue(1)
        check.userSetsValue(1)
        XCTAssertEqual(f.log.entries, ["value(1)", "value(0)", "value(1)"])
        XCTAssertEqual(toggle.value, 0)
        XCTAssertEqual(check.value, 1)
    }

    func testASliderIsSetAsADragClampedAndSnapped() {
        let f = Fixture()
        let slider = f.control(.slider)
        slider.setRange(minimum: 0, maximum: 10, step: 0.5)
        logHandlers(slider, f.log)
        slider.userSetsValue(3.3)
        slider.userSetsValue(20)
        XCTAssertEqual(slider.value, 10)
        slider.userDragsSlider(through: [1, 1.1, 2])
        XCTAssertEqual(f.log.entries, ["editing(true)", "value(3.5)", "editing(false)",
                                       "editing(true)", "value(10)", "editing(false)",
                                       "editing(true)", "value(1)", "value(2)", "editing(false)"])
    }

    func testPickersAndSegmentedControlsSelectAnIndex() {
        let f = Fixture()
        let picker = f.control(.picker)
        picker.items = ["a", "b", "c"]
        let segmented = f.control(.segmented)
        segmented.items = ["x", "y"]
        logHandlers(picker, f.log)
        logHandlers(segmented, f.log)
        picker.userSelects(index: 2)
        picker.userSelects(index: 2)
        segmented.userSelects(index: 1)
        XCTAssertEqual(f.log.entries, ["value(2)", "value(1)"])
        XCTAssertEqual(picker.value, 2)
    }

    func testAStepperStepsWithinItsRange() {
        let f = Fixture()
        let stepper = f.control(.stepper)
        stepper.setRange(minimum: 0, maximum: 2, step: 1)
        logHandlers(stepper, f.log)
        stepper.userIncrements()
        stepper.userIncrements()
        stepper.userIncrements()
        stepper.userDecrements()
        XCTAssertEqual(f.log.entries, ["value(1)", "value(2)", "value(1)"])
    }

    func testAColourWellReportsTheChosenColour() {
        let f = Fixture()
        let well = f.control(.colorWell)
        logHandlers(well, f.log)
        well.userChoosesColor(PlatformColor(red: 0.5, green: 0, blue: 0))
        well.userChoosesColor(PlatformColor(red: 0.5, green: 0, blue: 0))
        XCTAssertEqual(f.log.entries, ["color(0.5)"])
        XCTAssertEqual(well.color, PlatformColor(red: 0.5, green: 0, blue: 0))
    }

    func testAButtonWithAMenuOpensTheMenuInsteadOfActivating() {
        let f = Fixture()
        let button = f.control(.button, rect(10, 10, 80, 30))
        logHandlers(button, f.log)
        let menu = f.menu("Options", [MenuItem(title: "One", tag: 1)])
        f.logMenu(menu)
        button.menu = menu
        button.userPresses()
        XCTAssertEqual(f.log.entries, ["Options.open"])
        XCTAssertTrue(menu.popUpElement === button)
        XCTAssertEqual(menu.popUpLocation, point(0, 30))
        menu.userChooses(tag: 1)
        XCTAssertEqual(f.log.entries, ["Options.open", "Options.chosen(1)", "Options.closed"])
    }

    // MARK: Fields

    func testTypingCallsCommandThenChangesTheTextThenActivatesOnEnter() {
        let f = Fixture()
        let field = f.field()
        logHandlers(field, f.log)
        XCTAssertTrue(field.userTypes("ab\n"))
        XCTAssertTrue(field.isFocused)
        XCTAssertEqual(field.text, "ab")
        XCTAssertEqual(f.log.entries, ["editing(true)", "text(a)", "selection(1,0)", "text(ab)", "selection(2,0)",
                                       "command(13)", "editing(false)", "activated"])
    }

    func testACommandThatConsumesTheKeyStopsIt() {
        let f = Fixture()
        let field = f.field()
        logHandlers(field, f.log, consumes: [VirtualKey.enter, VirtualKey.tab])
        let log = f.log
        f.root.input.keyDown = { log.add("root.key(\($0.virtualKey))"); return false }
        field.userTypes("a\n\t\u{1B}")
        XCTAssertEqual(f.log.entries, ["editing(true)", "text(a)", "selection(1,0)", "command(13)", "command(9)",
                                       "command(27)", "root.key(27)"],
                       "Escape is not consumed, and the field leaves it to its ancestors")
        XCTAssertTrue(field.isFocused, "the consumed Tab did not move focus")
    }

    func testHomeEndAndThePageKeysGoToCommandFirst() {
        let f = Fixture()
        let field = f.field()
        logHandlers(field, f.log, consumes: [VirtualKey.end])
        let log = f.log
        f.root.input.keyDown = { log.add("root.key(\($0.virtualKey))"); return false }
        for key in [VirtualKey.home, VirtualKey.end, VirtualKey.pageUp, VirtualKey.pageDown] {
            field.userPressesKey(key)
        }
        XCTAssertEqual(f.log.entries, ["command(36)", "root.key(36)", "command(35)", "command(33)", "root.key(33)",
                                       "command(34)", "root.key(34)"],
                       "the field leaves the ones not consumed to its ancestors")
    }

    func testAnUnconsumedTabLeavesTheFieldForTheNextFocusableElement() {
        let f = Fixture()
        let first = f.field()
        let second = f.field()
        logHandlers(first, f.log)
        first.userTypes("x\t")
        XCTAssertTrue(second.isFocused)
        XCTAssertEqual(f.log.entries, ["editing(true)", "text(x)", "selection(1,0)", "command(9)", "editing(false)"])
    }

    func testDeletingAndMovingTheInsertionPoint() {
        let f = Fixture()
        let field = f.field()
        field.text = "abc"
        field.selection = NSRange(location: 3, length: 0)
        logHandlers(field, f.log)
        field.userTypes("\u{8}")
        XCTAssertEqual(field.text, "ab")
        field.userPressesKey(VirtualKey.left)
        field.userTypes("X")
        XCTAssertEqual(field.text, "aXb")
        field.userPressesKey(VirtualKey.delete)
        XCTAssertEqual(field.text, "aX")
        XCTAssertEqual(f.log.entries, ["editing(true)", "text(ab)", "selection(2,0)", "command(37)", "selection(1,0)",
                                       "text(aXb)", "selection(2,0)", "text(aX)", "selection(2,0)"])
    }

    func testEditingCountsWholeCharactersInUTF16() {
        let f = Fixture()
        let field = f.field()
        field.text = "a😀b"
        field.selection = NSRange(location: 3, length: 0)
        field.userTypes("\u{8}")
        XCTAssertEqual(field.text, "ab")
        XCTAssertEqual(field.selection, NSRange(location: 1, length: 0))
        field.userTypes("é😀")
        XCTAssertEqual(field.text, "aé😀b")
        XCTAssertEqual(field.selection, NSRange(location: 4, length: 0))
    }

    func testCopyCutAndPasteUseTheClipboard() {
        let f = Fixture()
        let source = f.field()
        source.text = "hello"
        source.userPressesKey(VirtualKey.letter("a"), modifiers: .control)
        XCTAssertEqual(source.selection, NSRange(location: 0, length: 5))
        source.userPressesKey(VirtualKey.letter("c"), modifiers: .control)
        XCTAssertEqual(f.platform.headlessClipboard.string, "hello")
        source.userPressesKey(VirtualKey.letter("x"), modifiers: .control)
        XCTAssertEqual(source.text, "")
        let target = f.field()
        target.userPressesKey(VirtualKey.letter("v"), modifiers: .control)
        XCTAssertEqual(target.text, "hello")

        let secure = f.field(.secureField)
        secure.text = "secret"
        secure.userPressesKey(VirtualKey.letter("a"), modifiers: .control)
        secure.userPressesKey(VirtualKey.letter("c"), modifiers: .control)
        XCTAssertEqual(f.platform.headlessClipboard.string, "hello", "a secure field does not copy")
    }

    func testAnEditorTakesEnterAsANewline() {
        let f = Fixture()
        let editor = f.field(.textEditor)
        logHandlers(editor, f.log)
        editor.userTypes("a\nb")
        XCTAssertEqual(editor.text, "a\nb")
        XCTAssertFalse(f.log.entries.contains("activated"))
        XCTAssertTrue(f.log.entries.contains("command(13)"))
    }

    func testAReadOnlyFieldLeavesTypingToItsAncestors() {
        let f = Fixture()
        let field = f.field()
        field.isEditable = false
        logHandlers(field, f.log)
        let log = f.log
        f.root.input.keyDown = { log.add("root.key(\($0.characters))"); return true }
        field.userTypes("q")
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(f.log.entries, ["root.key(q)"])
    }

    func testTheEditSessionEndsWhenTheFieldLosesFocus() {
        let f = Fixture()
        let field = f.field()
        let other = f.control(.button)
        logHandlers(field, f.log)
        field.userTypes("a")
        XCTAssertTrue(field.isEditing)
        other.focus()
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(f.log.entries, ["editing(true)", "text(a)", "selection(1,0)", "editing(false)"])
    }

    func testTypingFocusesTheFieldAndActivatesItsWindow() {
        let f = Fixture()
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: true)
        let field = f.field()
        var focus: [Bool] = []
        field.input.focusChanged = { focus.append($0) }
        field.userTypes("z")
        XCTAssertTrue(f.window.isActive)
        XCTAssertEqual(focus, [true])
        XCTAssertEqual(field.text, "z")
    }

    func testAFieldTheUserCannotReachTakesNoTyping() {
        let f = Fixture()
        let field = f.field()
        logHandlers(field, f.log)
        field.isHidden = true
        XCTAssertFalse(field.userTypes("a"))
        let detached = f.platform.makeField(.textField) as! HeadlessField
        XCTAssertFalse(detached.userTypes("a"))
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(f.log.entries, [])
    }

    func testAFocusedFieldTakesKeysFromTheWindow() {
        let f = Fixture()
        let field = f.field()
        field.focus()
        f.window.userTypes("hi")
        XCTAssertEqual(field.text, "hi")
    }

    func testTheUserSelectingTextCallsSelectionChanged() {
        let f = Fixture()
        let field = f.field()
        field.text = "hello"
        logHandlers(field, f.log)
        field.userSelects(NSRange(location: 1, length: 3))
        field.userSelects(NSRange(location: 1, length: 3))
        XCTAssertEqual(f.log.entries, ["selection(1,3)"])
    }

    func testFieldDefaults() {
        let f = Fixture()
        let field = f.field()
        XCTAssertTrue(field.isEditable)
        XCTAssertTrue(field.isFocusable)
        XCTAssertEqual(field.effectiveFont.size, 14)
        XCTAssertFalse(f.control(.progress).isFocusable)
        XCTAssertTrue(f.control(.button).isFocusable)
        XCTAssertFalse(f.container(rect(0, 0, 1, 1)).isFocusable)
    }
}
