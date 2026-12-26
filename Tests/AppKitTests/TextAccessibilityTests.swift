@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records what a text view's delegate is asked and told.
private final class EditLog: NSObject, NSTextViewDelegate {
    var asked: [String] = []
    var changes = 0
    var refuses = false
    let manager = UndoManager()

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        asked.append("\(affectedCharRange.location),\(affectedCharRange.length):\(replacementString ?? "nil")")
        return !refuses
    }

    func textDidChange(_ notification: Notification) { changes += 1 }
    func undoManager(for view: NSTextView) -> UndoManager? { manager }
}

/// A text view read and changed as an assistive application does it.
final class TextAccessibilityTests: XCTestCase {
    @MainActor
    private func makeText(_ string: String) -> (NSTextView, EditLog) {
        let window = makeShownWindow()
        let text = NSTextView(frame: rect(10, 10, 300, 200))
        text.string = string
        text.allowsUndo = true
        let log = EditLog()
        // Each edit is a group of its own, as an event makes it.
        log.manager.groupsByEvent = false
        text.delegate = log
        window.contentView?.addSubview(text)
        return (text, log)
    }

    /// Makes an edit in an undo group of its own.
    @MainActor
    private func edit(_ log: EditLog, _ body: () -> Void) {
        log.manager.beginUndoGrouping()
        body()
        log.manager.endUndoGrouping()
    }

    func testTheTextIsTheValue() {
        onMainActor {
            installHeadlessPlatform()
            let (text, _) = makeText("Lid and hinge")
            XCTAssertEqual(text.accessibilityRole(), .textArea)
            XCTAssertEqual(text.accessibilityValue() as? String, "Lid and hinge")
            text.setAccessibilitySelectedTextRange(NSRange(location: 4, length: 3))
            XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 3))
            XCTAssertEqual(text.accessibilitySelectedText(), "and")
            XCTAssertEqual(text.accessibilitySelectedTextRange(), NSRange(location: 4, length: 3))
        }
    }

    func testSettingTheValueOrTheSelectedTextIsAnEdit() {
        onMainActor {
            installHeadlessPlatform()
            let (text, log) = makeText("Lid")
            text.setSelectedRange(NSRange(location: 3, length: 0))
            edit(log) { text.setAccessibilitySelectedText(" and hinge") }
            XCTAssertEqual(text.string, "Lid and hinge")
            XCTAssertEqual(text.selectedRange(), NSRange(location: 13, length: 0))
            edit(log) { text.setAccessibilityValue("Gasket") }
            XCTAssertEqual(text.string, "Gasket")
            XCTAssertEqual(log.asked, ["3,0: and hinge", "0,13:Gasket"])
            XCTAssertEqual(log.changes, 2)

            // Each is undone by itself.
            log.manager.undo()
            XCTAssertEqual(text.string, "Lid and hinge")
            log.manager.undo()
            XCTAssertEqual(text.string, "Lid")
            log.manager.redo()
            XCTAssertEqual(text.string, "Lid and hinge")
        }
    }

    func testARefusedEditLeavesTheTextAndTheSelection() {
        onMainActor {
            installHeadlessPlatform()
            let (text, log) = makeText("Lid")
            text.setSelectedRange(NSRange(location: 1, length: 1))
            log.refuses = true
            text.setAccessibilityValue("Lid é")
            text.setAccessibilitySelectedText("é")
            XCTAssertEqual(log.asked, ["0,3:Lid é", "1,1:é"])
            XCTAssertEqual(text.string, "Lid")
            XCTAssertEqual(text.selectedRange(), NSRange(location: 1, length: 1))
            XCTAssertEqual(log.changes, 0)
            XCTAssertFalse(log.manager.canUndo)
        }
    }

    func testATextThatCannotBeEditedIsNotChanged() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let text = NSTextView(frame: rect(10, 10, 300, 200))
            text.string = "Lid"
            text.isEditable = false
            text.setAccessibilityLabel("Request")
            window.contentView?.addSubview(text)
            XCTAssertEqual(text.headless.accessibility.role, .text)
            XCTAssertEqual(text.headless.accessibility.value, "Lid")
            text.string = "Hinge"
            XCTAssertEqual(text.headless.accessibility.value, "Hinge", "the element says the text the view draws")

            text.setAccessibilitySelectedText("x")
            text.setAccessibilityValue("A hinge")
            XCTAssertEqual(text.string, "Hinge")
            XCTAssertEqual(text.accessibilityValue() as? String, "A hinge")
        }
    }
}
