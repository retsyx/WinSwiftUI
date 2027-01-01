@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// A target whose action records the sender's state when it arrives, as
/// the lowering tool registers an `@objc` method.
private final class ActionTarget: NSObject {
    var log: [String] = []

    func clicked(_ sender: Any?) {
        if let button = sender as? NSButton {
            log.append("clicked(\(button.title),\(button.state.rawValue))")
        } else if let field = sender as? NSTextField {
            log.append("action(\(field.stringValue))")
        } else {
            log.append("clicked")
        }
    }

    static let register: Void = {
        _objcRegisterMethod(ActionTarget.self, "clicked:") { o, a in o.clicked(a[0]) }
    }()
}

/// Records a text field's delegate calls in order.
private final class FieldRecorder: NSObject, NSTextFieldDelegate {
    var log: [String] = []
    var consumes: Set<Selector> = []
    var refusesToBegin = false

    func controlTextDidBeginEditing(_ obj: Notification) {
        log.append("begin")
        XCTAssertTrue(obj.userInfo?["NSFieldEditor"] is NSTextView)
    }

    func controlTextDidChange(_ obj: Notification) {
        log.append("change(\((obj.object as? NSTextField)?.stringValue ?? "?"))")
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        log.append("end(\(obj.userInfo?["NSTextMovement"] as? Int ?? -1))")
    }

    func control(_ control: NSControl, textShouldBeginEditing fieldEditor: NSText) -> Bool {
        log.append("shouldBegin")
        return !refusesToBegin
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        log.append("command(\(commandSelector))")
        if commandSelector == Selector("insertNewline:") { log.append("editor(\(textView.string))") }
        return consumes.contains(commandSelector)
    }
}

final class ControlTests: XCTestCase {
    /// The platform element that shows a control.
    @MainActor
    private func shown<Element: HeadlessElement>(_ view: NSView, as type: Element.Type = Element.self) -> Element {
        guard let element = view.headless.children.first(where: { $0 is Element }) as? Element else {
            XCTFail("no \(Element.self) in \(view.headless.describe())")
            return view.headless as! Element
        }
        return element
    }

    // MARK: Buttons

    func testAPushButtonIsThePlatformsButton() {
        onMainActor {
            installHeadlessPlatform()
            _ = ActionTarget.register
            let target = ActionTarget()
            let window = makeShownWindow()
            let button = NSButton(title: "Save", target: target, action: "clicked:")
            // Measured before it is shown: 2 × 12 padding + 4 characters at 0.6 × 14.
            XCTAssertEqual(button.intrinsicContentSize.width, 24 + 4 * 8.4, accuracy: 1e-9)
            XCTAssertEqual(button.intrinsicContentSize.height, 32)
            button.frame = rect(10, 10, 80, 32)
            window.contentView?.addSubview(button)

            let control: HeadlessControl = shown(button)
            XCTAssertEqual(control.controlKind, .button)
            XCTAssertEqual(control.title, "Save")
            XCTAssertEqual(control.frame, CGRect(x: 0, y: 0, width: 80, height: 32), "it fills the button")
            XCTAssertEqual(control.prominence, .standard)

            XCTAssertTrue(control.userPresses())
            XCTAssertEqual(target.log, ["clicked(Save,0)"])

            // A programmatic change is shown and sends nothing.
            button.title = "Save All"
            XCTAssertEqual(control.title, "Save All")
            button.controlSize = .small
            XCTAssertEqual(control.controlSize, .small)
            button.sizeToFit()
            XCTAssertEqual(button.frame.width, 16 + 8 * 0.6 * 12, accuracy: 1e-9)
            XCTAssertEqual(button.frame.height, 24)
            button.isBordered = false
            XCTAssertEqual(control.prominence, .borderless)
            button.isEnabled = false
            XCTAssertFalse(control.isEnabled)
            XCTAssertFalse(control.userPresses())
            XCTAssertEqual(target.log, ["clicked(Save,0)"])

            // Leaving the window releases the element; coming back makes a new one.
            button.removeFromSuperview()
            XCTAssertNil(control.parent)
            XCTAssertNil(button._shownElement)
            window.contentView?.addSubview(button)
            let again: HeadlessControl = shown(button)
            XCTAssertFalse(again === control)
            XCTAssertEqual(again.title, "Save All")
            XCTAssertFalse(again.isEnabled)
        }
    }

    func testCheckBoxesAndRadioButtonsSetTheirStateBeforeTheAction() {
        onMainActor {
            installHeadlessPlatform()
            _ = ActionTarget.register
            let target = ActionTarget()
            let window = makeShownWindow()
            let box = NSButton(checkboxWithTitle: "For 3D printing", target: target, action: "clicked:")
            box.state = .on
            XCTAssertEqual(box.integerValue, 1, "a button's value is its state")
            box.integerValue = 0
            XCTAssertEqual(box.state, .off)
            box.state = .on
            box.frame = rect(0, 0, 200, 32)
            window.contentView?.addSubview(box)
            let control: HeadlessControl = shown(box)
            XCTAssertEqual(control.controlKind, .checkBox)
            XCTAssertEqual(control.value, 1)
            XCTAssertEqual(target.log, [], "setting the state sends nothing")

            control.userPresses()
            XCTAssertEqual(box.state, .off)
            XCTAssertEqual(target.log, ["clicked(For 3D printing,0)"])

            // With a mixed state: off, mixed (shown as the platform's -1), on.
            box.allowsMixedState = true
            control.userPresses()
            XCTAssertEqual(box.state, .mixed)
            XCTAssertEqual(control.value, -1, "the platform's flip to on is overruled")
            control.userPresses()
            XCTAssertEqual(box.state, .on)
            XCTAssertEqual(control.value, 1)
            XCTAssertEqual(target.log.count, 3)

            // Radio buttons with one action in one superview are a group.
            target.log = []
            let a = NSButton(radioButtonWithTitle: "A", target: target, action: "clicked:")
            let b = NSButton(radioButtonWithTitle: "B", target: target, action: "clicked:")
            a.frame = rect(0, 40, 100, 32)
            b.frame = rect(0, 80, 100, 32)
            window.contentView?.addSubview(a)
            window.contentView?.addSubview(b)
            let controlA: HeadlessControl = shown(a), controlB: HeadlessControl = shown(b)
            XCTAssertEqual(controlA.controlKind, .radioButton)
            controlA.userPresses()
            controlB.userPresses()
            XCTAssertEqual(a.state, .off)
            XCTAssertEqual(b.state, .on)
            XCTAssertEqual(controlA.value, 0, "the platform's radio buttons are not grouped; AppKit's are")
            controlB.userPresses()
            XCTAssertEqual(b.state, .on, "clicking a radio button that is on leaves it on")
            XCTAssertEqual(controlB.value, 1)
            // The platform reports no click on a radio button that is on, so
            // the action AppKit would send again is not sent.
            XCTAssertEqual(target.log, ["clicked(A,1)", "clicked(B,1)"])

            // Changing the type replaces the element.
            a.setButtonType(.momentaryPushIn)
            let pushA: HeadlessControl = shown(a)
            XCTAssertEqual(pushA.controlKind, .button)
            XCTAssertNil(controlA.parent)
        }
    }

    func testKeyEquivalentsClickDefaultAndCancelButtons() {
        onMainActor {
            installHeadlessPlatform()
            _ = ActionTarget.register
            let target = ActionTarget()
            let window = makeShownWindow()
            let ok = NSButton(title: "OK", target: target, action: "clicked:")
            ok.keyEquivalent = "\r"
            let cancel = NSButton(title: "Cancel", target: target, action: "clicked:")
            cancel.keyEquivalent = "\u{1b}"
            let discard = NSButton(title: "Discard", target: target, action: "clicked:")
            discard.keyEquivalent = "d"
            discard.keyEquivalentModifierMask = [.command]
            for button in [ok, cancel, discard] { window.contentView?.addSubview(button) }
            XCTAssertEqual((shown(ok) as HeadlessControl).prominence, .prominent, "the default button")

            let headless = window.headless
            XCTAssertTrue(headless.userPressesKey(VirtualKey.enter, characters: "\r"))
            XCTAssertTrue(headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}"))
            // Control is Command.
            XCTAssertTrue(headless.userPressesKey(VirtualKey.letter("D"), characters: "d", modifiers: [.control]))
            XCTAssertFalse(headless.userPressesKey(VirtualKey.letter("D"), characters: "d"))
            XCTAssertEqual(target.log, ["clicked(OK,0)", "clicked(Cancel,0)", "clicked(Discard,0)"])

            cancel.isHidden = true
            headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}")
            XCTAssertEqual(target.log.count, 3, "a hidden button takes no key equivalent")
        }
    }

    // MARK: Text fields

    /// A shown window with an editable field holding "ab", its recorder
    /// and target, and the field's platform element.
    @MainActor
    private func makeField() -> (NSWindow, NSTextField, HeadlessField, FieldRecorder, ActionTarget) {
        _ = ActionTarget.register
        let window = makeShownWindow()
        let field = NSTextField(string: "ab")
        field.frame = rect(10, 10, 200, 24)
        let recorder = FieldRecorder()
        let target = ActionTarget()
        field.delegate = recorder
        field.target = target
        field.action = "clicked:"
        window.contentView?.addSubview(field)
        let element = field.headless.children.first { $0 is HeadlessField } as! HeadlessField
        return (window, field, element, recorder, target)
    }

    func testTheUserEditsATextField() {
        onMainActor {
            installHeadlessPlatform()
            let (window, field, element, recorder, target) = makeField()
            XCTAssertEqual(element.controlKind, .textField)
            XCTAssertEqual(element.text, "ab")
            XCTAssertFalse(element.isPlain)
            XCTAssertNil(field.currentEditor())

            // A click keeps the caret where it falls; typing goes there.
            element.userSelects(NSRange(location: 2, length: 0))
            element.userTypes("c")
            XCTAssertTrue(window.firstResponder === field.currentEditor(), "the field editor is first responder")
            XCTAssertTrue(field.currentEditor()?.superview === field)
            XCTAssertEqual(field.stringValue, "abc")
            XCTAssertEqual(recorder.log, ["shouldBegin", "begin", "change(abc)"])
            XCTAssertEqual(target.log, [])

            // Return: the command first, then the end, then the action.
            recorder.log = []
            element.userPressesKey(VirtualKey.enter, characters: "\r")
            XCTAssertEqual(recorder.log, ["command(insertNewline:)", "editor(abc)", "end(16)"])
            XCTAssertEqual(target.log, ["action(abc)"])

            // A programmatic change is shown and sends nothing.
            recorder.log = []
            field.stringValue = "xyz"
            XCTAssertEqual(element.text, "xyz")
            XCTAssertEqual((field.currentEditor() as? NSTextView)?.string, "xyz")
            (field.currentEditor() as? NSTextView)?.string = "2"
            XCTAssertEqual(field.stringValue, "2", "the field editor's text is the field's")
            XCTAssertEqual(element.text, "2")
            XCTAssertEqual(recorder.log, [])
            XCTAssertEqual(target.log, ["action(abc)"])

            // Leaving after Return: the end was announced already.
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertEqual(recorder.log, [])
            XCTAssertNil(field.currentEditor())
            XCTAssertNil(window.headless.focusedElement, "with the window first responder, nothing has the focus")
        }
    }

    /// The field editor undoes typing with the window's undo manager, and
    /// leaves nothing there when the editing ends.
    func testTypingInATextFieldIsUndoneWhileItIsEdited() {
        onMainActor {
            installHeadlessPlatform()
            let (window, field, element, recorder, _) = makeField()
            let undo = window.undoManager!
            field.selectText(nil)
            element.userTypes("5")
            element.userTypes("0")
            XCTAssertEqual(field.stringValue, "50")
            XCTAssertTrue(field.currentEditor()?.undoManager === undo)
            recorder.log = []
            undo.undo()
            XCTAssertEqual(field.stringValue, "ab", "the typing is undone in one step")
            XCTAssertEqual(element.text, "ab")
            XCTAssertEqual(recorder.log, ["change(ab)"])
            undo.redo()
            XCTAssertEqual(field.stringValue, "50")

            // A text the program gives is not what the typing was made in.
            field.stringValue = "program"
            XCTAssertFalse(undo.canUndo)
            XCTAssertFalse(undo.canRedo)

            for leave in [{ _ = element.userPressesKey(VirtualKey.enter, characters: "\r") }, { _ = window.makeFirstResponder(nil) }] {
                element.userTypes("x")
                XCTAssertTrue(undo.canUndo)
                leave()
                XCTAssertFalse(undo.canUndo)
            }
        }
    }

    func testASecureFieldKeepsNothingForUndo() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let field = NSSecureTextField(frame: rect(10, 10, 100, 24))
            window.contentView?.addSubview(field)
            window.makeFirstResponder(field)
            (field.headless.children.first { $0 is HeadlessField } as! HeadlessField).userTypes("secret")
            XCTAssertEqual(field.stringValue, "secret")
            XCTAssertFalse(window.undoManager!.canUndo)
        }
    }

    func testTheDelegateTakesCommandsAndRefusesEditing() {
        onMainActor {
            installHeadlessPlatform()
            let (window, field, element, recorder, target) = makeField()
            recorder.consumes = [Selector("insertNewline:"), Selector("cancelOperation:")]
            field.selectText(nil)
            XCTAssertTrue(window.firstResponder === field.currentEditor())
            XCTAssertTrue(element.isFocused, "AppKit's first responder has the platform's focus")
            XCTAssertEqual(element.selection, NSRange(location: 0, length: 2), "selectText selects everything")

            element.userPressesKey(VirtualKey.enter, characters: "\r")
            element.userPressesKey(VirtualKey.escape, characters: "\u{1b}")
            XCTAssertEqual(recorder.log, ["command(insertNewline:)", "editor(ab)", "command(cancelOperation:)"])
            XCTAssertEqual(target.log, [], "the delegate took Return")
            XCTAssertTrue(element.isFocused)

            // A delegate that refuses to let editing begin undoes the typing.
            recorder.log = []
            recorder.refusesToBegin = true
            element.userTypes("x")
            XCTAssertEqual(field.stringValue, "ab")
            XCTAssertEqual(element.text, "ab")
            XCTAssertEqual(recorder.log, ["shouldBegin"])
        }
    }

    func testLabelsAndSecureFields() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let label = NSTextField(labelWithString: "Hello")
            label.textColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            // Five characters of the 13-point system font: 5 × 0.6 × 13 by 1.2 × 13.
            XCTAssertEqual(label.intrinsicContentSize.width, 39, accuracy: 1e-9)
            XCTAssertEqual(label.intrinsicContentSize.height, 15.6, accuracy: 1e-9)
            label.frame = rect(0, 0, 100, 20)
            window.contentView?.addSubview(label)
            let text: HeadlessTextElement = shown(label)
            XCTAssertEqual(text.string, "Hello")
            XCTAssertEqual(text.runs.first?.font.size, 13)
            XCTAssertEqual(text.runs.first?.color, PlatformColor(red: 1, green: 0, blue: 0))
            XCTAssertEqual(text.options.lineLimit, 1, "a label clips to one line")
            XCTAssertFalse(text.isSelectable)

            label.stringValue = "Bye"
            XCTAssertEqual(text.string, "Bye")
            label.alignment = .center
            XCTAssertEqual(text.options.alignment, .center)

            // Made editable, it becomes a field.
            label.isEditable = true
            let field: HeadlessField = shown(label)
            XCTAssertEqual(field.text, "Bye")
            XCTAssertTrue(field.isPlain, "no bezel and no border")
            XCTAssertNil(text.parent)

            let secure = NSSecureTextField(string: "secret")
            window.contentView?.addSubview(secure)
            let secureField: HeadlessField = shown(secure)
            XCTAssertEqual(secureField.controlKind, .secureField)
            XCTAssertEqual(secureField.text, "secret")

            // An attributed value shows its first font and colour in a field.
            secure.attributedStringValue = NSAttributedString(string: "big", attributes: [
                .font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            ])
            XCTAssertEqual(secureField.text, "big")
            XCTAssertEqual(secureField.font?.size, 20)
            XCTAssertEqual(secureField.textColor, PlatformColor(red: 0, green: 1, blue: 0))
        }
    }

    // MARK: Focus

    func testPlatformFocusAndTheFirstResponderFollowEachOther() {
        onMainActor {
            installHeadlessPlatform()
            let (window, field, element, recorder, _) = makeField()
            let other = NSTextField(string: "other")
            window.contentView?.addSubview(other)
            let otherElement = other.headless.children.first { $0 is HeadlessField } as! HeadlessField

            // The user focuses a field: it becomes first responder.
            XCTAssertTrue(element.focus())
            XCTAssertTrue(window.firstResponder === field.currentEditor())

            // AppKit makes another first responder: the platform focuses it,
            // and the first field's editing ends.
            window.makeFirstResponder(other)
            XCTAssertTrue(otherElement.isFocused)
            XCTAssertEqual(recorder.log, ["end(0)"])

            // The user moves focus to an element no responder stands for:
            // the window becomes first responder, and the focus stays.
            let stray = Platform.current.makeField(.textField) as! HeadlessField
            window.contentView!.headless.insertChild(stray, at: nil)
            stray.isFocusable = true
            XCTAssertTrue(stray.focus())
            XCTAssertTrue(window.firstResponder === window)
            XCTAssertTrue(stray.isFocused)

            // A button the user tabs to is first responder too.
            let button = NSButton(title: "Go", target: nil, action: nil)
            window.contentView?.addSubview(button)
            let control: HeadlessControl = shown(button)
            XCTAssertTrue(control.focus())
            XCTAssertTrue(window.firstResponder === button)
        }
    }

    /// A view records each time the first responder moves to or from it or
    /// a view inside it (SPI for the SwiftUI runtime).
    private final class ResponderWatcher: NSView {
        var log: [String] = []
        override func _firstResponderDidChange() {
            let inside = (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
            log.append(inside ? "in" : "out")
        }
    }

    func testAViewIsToldWhenTheFirstResponderEntersOrLeavesIt() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let watcher = ResponderWatcher(frame: rect(0, 0, 300, 200))
            let other = ResponderWatcher(frame: rect(0, 200, 300, 50))
            window.contentView?.addSubview(watcher)
            window.contentView?.addSubview(other)
            let field = NSTextField(string: "ab")
            field.frame = rect(10, 10, 200, 24)
            watcher.addSubview(field)
            let button = NSButton(title: "Go", target: nil, action: nil)
            other.addSubview(button)

            // Into the field: its field editor takes the role, once.
            XCTAssertTrue(window.makeFirstResponder(field))
            XCTAssertEqual(watcher.log, ["in"])
            XCTAssertEqual(other.log, [])
            // Across to the button: out of one, into the other.
            XCTAssertTrue(window.makeFirstResponder(button))
            XCTAssertEqual(watcher.log, ["in", "out"])
            XCTAssertEqual(other.log, ["in"])
            // The same again tells nobody.
            XCTAssertTrue(window.makeFirstResponder(button))
            XCTAssertEqual(other.log, ["in"])
            // A first responder that leaves its window: told before it goes.
            button.removeFromSuperview()
            XCTAssertEqual(other.log, ["in", "out"])
            XCTAssertTrue(window.firstResponder === window)
        }
    }

    func testAFieldEditorFollowsItsFieldsSize() {
        onMainActor {
            installHeadlessPlatform()
            let (window, field, _, _, _) = makeField()
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = field.currentEditor()!
            XCTAssertEqual(editor.frame, field.bounds)
            field.frame = rect(10, 10, 320, 30)
            XCTAssertEqual(editor.frame, rect(0, 0, 320, 30))
        }
    }
}
