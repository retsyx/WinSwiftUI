@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Which view gets the keyboard next (Runtime/KeyViews.swift), and the
/// initial first responder.
final class KeyViewTests: XCTestCase {
    /// A view that takes the keyboard, and notes the way it came.
    private final class KeyView: NSView {
        var takes = true
        var directions: [NSWindow.SelectionDirection] = []
        override var acceptsFirstResponder: Bool { takes }
        override func becomeFirstResponder() -> Bool {
            directions.append(window!.keyViewSelectionDirection)
            return super.becomeFirstResponder()
        }
    }

    /// What a field's delegate hears.
    @MainActor private final class Delegate: NSObject, NSTextFieldDelegate {
        var log: [String] = []
        var letsGo = true
        func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool { letsGo }
        func controlTextDidEndEditing(_ notification: Notification) {
            log.append("end \(notification.userInfo?["NSTextMovement"] as? Int ?? -1) \((notification.object as? NSControl)?.stringValue ?? "")")
        }
    }

    @MainActor private func add<View: NSView>(_ view: View, _ frame: NSRect, to superview: NSView) -> View {
        view.frame = frame
        superview.addSubview(view)
        return view
    }

    @MainActor private func tab(_ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: modifiers.contains(.shift) ? "\u{19}" : "\t",
                                     charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        window.sendEvent(event)
    }

    /// The default order: rows from the top, each in the reading direction,
    /// what is inside a view before what comes after it.
    func testTheDefaultLoopIsTheReadingOrder() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), content = window.contentView!
            // Added in another order than they are read in. The content view
            // is not flipped: its top is its largest y.
            let last = add(KeyView(), rect(10, 10, 50, 20), to: content)
            let right = add(KeyView(), rect(200, 200, 50, 20), to: content)
            let group = add(NSView(), rect(10, 180, 150, 60), to: content)
            let lower = add(KeyView(), rect(0, 0, 50, 20), to: group)
            let upper = add(KeyView(), rect(0, 40, 50, 20), to: group)
            let hidden = add(KeyView(), rect(100, 100, 50, 20), to: content)
            hidden.isHidden = true
            let refusing = add(KeyView(), rect(10, 100, 50, 20), to: content)
            refusing.takes = false

            XCTAssertTrue(window.firstResponder === window)
            for expected in [upper, lower, right, last, upper] {
                window.selectNextKeyView(nil)
                XCTAssertTrue(window.firstResponder === expected)
            }
            for expected in [last, right, lower, upper] {
                window.selectPreviousKeyView(nil)
                XCTAssertTrue(window.firstResponder === expected)
            }
            XCTAssertEqual(upper.directions, [.selectingNext, .selectingNext, .selectingPrevious])
            XCTAssertEqual(window.keyViewSelectionDirection, .directSelection)
            XCTAssertTrue(right.nextValidKeyView === last)
            XCTAssertTrue(last.previousValidKeyView === right)
        }
    }

    func testTheAppsLinksComeBeforeTheDefaultLoop() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), content = window.contentView!
            let first = add(KeyView(), rect(10, 200, 50, 20), to: content)
            let second = add(KeyView(), rect(10, 150, 50, 20), to: content)
            let third = add(KeyView(), rect(10, 100, 50, 20), to: content)
            first.nextKeyView = third
            third.nextKeyView = second
            XCTAssertTrue(third.previousKeyView === first)
            XCTAssertNil(first.previousKeyView)
            XCTAssertTrue(first.nextValidKeyView === third)
            second.nextKeyView = first
            window.makeFirstResponder(first)
            for expected in [third, second, first] {
                window.selectKeyView(following: window.firstResponder as! NSView)
                XCTAssertTrue(window.firstResponder === expected)
            }
            window.selectKeyView(preceding: first)
            XCTAssertTrue(window.firstResponder === second)
            // A view that does not take the keyboard is passed over.
            third.takes = false
            XCTAssertTrue(first.nextValidKeyView === second)
            third.takes = true
            // A link moved elsewhere is no longer the old view's.
            first.nextKeyView = second
            XCTAssertNil(third.previousKeyView)
            window.recalculateKeyViewLoop()
            XCTAssertNil(first.nextKeyView)
            XCTAssertTrue(second.nextValidKeyView === third)
        }
    }

    func testAViewAloneHasNoNextOne() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let only = add(KeyView(), rect(10, 200, 50, 20), to: window.contentView!)
            XCTAssertNil(only.nextValidKeyView)
            window.makeFirstResponder(only)
            window.selectNextKeyView(nil)
            XCTAssertTrue(window.firstResponder === only)
        }
    }

    /// A Tab the app sends moves the keyboard; the user's own moves in the
    /// platform's focus order, but for a view the app linked.
    func testTabMovesToTheNextKeyView() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), content = window.contentView!
            let first = add(KeyView(), rect(10, 200, 50, 20), to: content)
            let second = add(KeyView(), rect(10, 150, 50, 20), to: content)
            window.makeFirstResponder(first)
            tab(in: window)
            XCTAssertTrue(window.firstResponder === second)
            tab(.shift, in: window)
            XCTAssertTrue(window.firstResponder === first)
            tab(.control, in: window)
            XCTAssertTrue(window.firstResponder === first, "a shortcut, not a move")

            window.headless.userTypes("\t")
            XCTAssertTrue(window.firstResponder === first, "the platform's to act on")
            first.nextKeyView = second
            window.headless.userTypes("\t")
            XCTAssertTrue(window.firstResponder === second)
        }
    }

    /// The field editor's commands end the field's editing and begin the next
    /// field's, with all of its text selected.
    func testAFieldEditorsTabCommandsMoveBetweenFields() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), content = window.contentView!
            let first = add(NSTextField(string: "one"), rect(10, 200, 100, 22), to: content)
            let second = add(NSTextField(string: "two"), rect(10, 150, 100, 22), to: content)
            let delegate = Delegate()
            first.delegate = delegate
            second.delegate = delegate
            window.makeFirstResponder(first)
            let editor = try XCTUnwrap(first.currentEditor() as? NSTextView)
            editor.insertText("typed", replacementRange: NSRange(location: 0, length: 3))
            editor.doCommand(by: Selector(("insertTab:")))
            XCTAssertEqual(delegate.log, ["end \(_NSTextMovement.tab) typed"])
            XCTAssertNil(first.currentEditor())
            XCTAssertEqual(second.currentEditor()?.selectedRange, NSRange(location: 0, length: 3))
            (second.currentEditor() as? NSTextView)?.insertBacktab(nil)
            XCTAssertEqual(delegate.log.last, "end \(_NSTextMovement.backtab) two")
            XCTAssertNotNil(first.currentEditor())

            // A field that does not let its text go keeps the keyboard.
            (first.currentEditor() as? NSTextView)?.insertText("x", replacementRange: NSRange(location: 0, length: 5))
            delegate.letsGo = false
            (first.currentEditor() as? NSTextView)?.insertTab(nil)
            XCTAssertNotNil(first.currentEditor())
            XCTAssertEqual(delegate.log.count, 2)
            delegate.letsGo = true

            // With nowhere else to go, the editing ends and begins again.
            second.removeFromSuperview()
            (first.currentEditor() as? NSTextView)?.insertTab(nil)
            XCTAssertEqual(delegate.log.last, "end \(_NSTextMovement.tab) x")
            XCTAssertEqual(first.currentEditor()?.selectedRange, NSRange(location: 0, length: 1))
        }
    }

    func testAWindowGivesTheKeyboardToItsInitialFirstResponderAsItShows() {
        onMainActor {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled], backing: .buffered, defer: false)
            let content = window.contentView!
            let other = add(KeyView(), rect(10, 200, 50, 20), to: content)
            let initial = add(KeyView(), rect(10, 150, 50, 20), to: content)
            window.initialFirstResponder = initial
            XCTAssertTrue(window.firstResponder === window)
            window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(window.firstResponder === initial)
            // A view that has the keyboard already keeps it.
            window.makeFirstResponder(other)
            window.orderOut(nil)
            window.makeFirstResponder(other)
            window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(window.firstResponder === other)
            window.orderOut(nil)
            window.makeFirstResponder(nil)
            window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(window.firstResponder === initial)
        }
    }
}
