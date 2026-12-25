@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// The button Return clicks, as the window names it.
final class DefaultButtonTests: XCTestCase {
    @MainActor
    private func button(_ title: String, key: String = "", at x: CGFloat = 0, in window: NSWindow) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.keyEquivalent = key
        button.frame = rect(x, 0, 80, 30)
        window.contentView?.addSubview(button)
        return button
    }

    func testTheDefaultButtonIsTheOneWhoseKeyEquivalentIsReturn() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            XCTAssertNil(window.defaultButtonCell)
            let cancel = button("Cancel", key: "\u{1b}", in: window)
            let save = button("Save", key: "\r", at: 100, in: window)
            XCTAssertEqual(window.defaultButtonCell?.title, "Save")
            XCTAssertTrue(window.defaultButtonCell === save.cell)
            XCTAssertTrue(window.defaultButtonCell?.controlView === save)
            XCTAssertNotNil(cancel.cell, "every button has a cell")

            // The cell says what the button says, and the other way round.
            save.title = "Save As"
            XCTAssertEqual(window.defaultButtonCell?.title, "Save As")
            window.defaultButtonCell?.title = "Keep"
            XCTAssertEqual(save.title, "Keep")

            // With a modifier it is another key; hidden, it takes no key.
            save.keyEquivalentModifierMask = .command
            XCTAssertNil(window.defaultButtonCell)
            save.keyEquivalentModifierMask = []
            save.isHidden = true
            XCTAssertNil(window.defaultButtonCell)
        }
    }

    func testSettingTheDefaultButtonMovesReturn() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let first = button("First", key: "\r", in: window)
            let second = button("Second", at: 100, in: window)
            window.defaultButtonCell = second.cell as? NSButtonCell
            XCTAssertEqual(first.keyEquivalent, "")
            XCTAssertEqual(second.keyEquivalent, "\r")
            XCTAssertEqual(window.defaultButtonCell?.title, "Second")
            window.defaultButtonCell = second.cell as? NSButtonCell
            XCTAssertEqual(second.keyEquivalent, "\r")
            window.defaultButtonCell = nil
            XCTAssertNil(window.defaultButtonCell)
            XCTAssertEqual(second.keyEquivalent, "")
        }
    }

    func testACellSetOnAButtonGivesItWhatTheCellHas() {
        onMainActor {
            installHeadlessPlatform()
            let cell = NSButtonCell()
            cell.title = "Open"
            cell.keyEquivalent = "\r"
            let button = NSButton(frame: .zero)
            let old = button.cell
            button.cell = cell
            XCTAssertEqual(button.title, "Open")
            XCTAssertEqual(button.keyEquivalent, "\r")
            XCTAssertTrue(cell.controlView === button)
            XCTAssertNil(old?.controlView)
        }
    }

    func testAnAlertSheetsDefaultButton() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let alert = NSAlert()
            for title in ["Keep Both", "Overwrite", "Cancel"] { alert.addButton(withTitle: title) }
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertEqual(sheet.defaultButtonCell?.title, "Keep Both")
            sheet.defaultButtonCell?.performClick(nil)
            XCTAssertEqual(responses, [.alertFirstButtonReturn])

            // The application may make another the default.
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[1].keyEquivalent = "\r"
            XCTAssertEqual(alert.window.defaultButtonCell?.title, "Overwrite")
        }
    }
}

/// Gives a text view an undo manager of its own.
private final class OwnUndo: NSObject, NSTextViewDelegate {
    let manager = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { manager }
}

/// A window that refuses to undo.
private final class LockedWindow: NSWindow {
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == Selector("undo:") ? false : super.validateMenuItem(menuItem)
    }
}

final class WindowMenuItemValidationTests: XCTestCase {
    private let undo = Selector("undo:")

    func testTheWindowValidatesUndoForWhatHasTheFocus() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let own = OwnUndo()
            let text = NSTextView(frame: rect(0, 0, 200, 80))
            text.allowsUndo = true
            text.delegate = own
            window.contentView?.addSubview(text)
            let item = NSMenuItem(title: "Undo", action: undo, keyEquivalent: "z")
            XCTAssertFalse((window as NSMenuItemValidation).validateMenuItem(item))

            final class Part { var isHidden = true }
            let part = Part()
            let manager = try XCTUnwrap(window.undoManager)
            manager.registerUndo(withTarget: part) { $0.isHidden = false }
            manager.setActionName("Hide Part")
            XCTAssertTrue(window.makeFirstResponder(text))
            text.insertText("abc", replacementRange: text.selectedRange())

            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertTrue((window as NSMenuItemValidation).validateMenuItem(item))
            XCTAssertEqual(item.title, "Undo Hide Part")
            window.perform(undo, with: item)
            XCTAssertFalse(part.isHidden)
            XCTAssertEqual(text.string, "abc")

            XCTAssertTrue(window.makeFirstResponder(text))
            XCTAssertTrue(window.validateMenuItem(item))
            XCTAssertEqual(item.title, "Undo Typing")
            window.perform(undo, with: item)
            XCTAssertEqual(text.string, "")
            XCTAssertFalse(window.validateMenuItem(item))
            XCTAssertEqual(item.title, "Undo")
        }
    }

    func testAMenuAsksASubclassedWindow() {
        onMainActor {
            installHeadlessPlatform()
            let window = LockedWindow(contentRect: rect(0, 0, 200, 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.makeKeyAndOrderFront(nil)
            window.undoManager?.registerUndo(withTarget: self) { _ in }
            XCTAssertFalse(NSMenu._validateFirstResponderItem(title: "Undo", action: undo).isEnabled)
            window.close()
        }
    }
}
