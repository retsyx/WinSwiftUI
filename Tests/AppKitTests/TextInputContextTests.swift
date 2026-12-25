@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A view of an app's own that takes text, and writes down what it is given.
private final class ClientView: NSView, NSTextInputClient {
    var log: [String] = []
    var marked = ""
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

    func insertText(_ string: Any, replacementRange: NSRange) { log.append("insert(\(string))") }
    override func doCommand(by selector: Selector) { log.append("command(\(selector))") }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = string as? String ?? ""
        log.append("mark(\(marked))")
    }
    func unmarkText() {
        marked = ""
        log.append("unmark")
    }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: (marked as NSString).length) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}

final class TextInputContextTests: XCTestCase {
    private let nowhere = NSRange(location: NSNotFound, length: 0)

    @MainActor
    private func key(_ characters: String, _ code: UInt16, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    @MainActor
    private func makeText(_ string: String) -> (NSWindow, NSTextView) {
        let window = makeShownWindow(), text = NSTextView(frame: rect(10, 10, 300, 200))
        text.string = string
        text.allowsUndo = true
        window.contentView?.addSubview(text)
        return (window, text)
    }

    func testAViewThatTakesTextHasAContextWhichIsCurrentWhileItIsFirstResponder() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text) = makeText("")
            XCTAssertNil(NSView().inputContext, "a view that takes no text has none")
            let context = text.inputContext
            XCTAssertNotNil(context)
            XCTAssertTrue(text.inputContext === context)
            XCTAssertTrue(context?.client === text)

            XCTAssertNil(NSTextInputContext.current)
            window.makeFirstResponder(text)
            XCTAssertTrue(NSTextInputContext.current === context)
            let client = ClientView(frame: rect(0, 0, 10, 10))
            window.contentView?.addSubview(client)
            window.makeFirstResponder(client)
            XCTAssertTrue(NSTextInputContext.current === client.inputContext)
            window.makeFirstResponder(nil)
            XCTAssertNil(NSTextInputContext.current)

            // The key window's, whichever that is.
            window.makeFirstResponder(text)
            let other = makeShownWindow()
            XCTAssertNil(NSTextInputContext.current)
            window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(NSTextInputContext.current === context)
            context?.deactivate()
            XCTAssertNil(NSTextInputContext.current)
            context?.activate()
            XCTAssertTrue(NSTextInputContext.current === context)
            other.close()
        }
    }

    func testDiscardingMarkedTextPutsBackWhatItReplacedAndCommitsNothing() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text) = makeText("a wall")
            let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
            text.setSelectedRange(NSRange(location: 2, length: 4))
            text.setMarkedText("せっけい", selectedRange: NSRange(location: 4, length: 0), replacementRange: nowhere)
            text.setMarkedText("設計", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
            XCTAssertEqual(text.string, "a 設計")
            text.inputContext?.discardMarkedText()
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.markedRange().location, NSNotFound)
            XCTAssertEqual(text.string, "a wall")
            XCTAssertEqual(editor.text, "a wall")
            XCTAssertNotEqual(text.undoManager?.canUndo, true, "there is nothing to undo")

            // Nothing composed, nothing discarded; and the text can be replaced.
            text.inputContext?.discardMarkedText()
            XCTAssertEqual(text.string, "a wall")
            text.insertText("door", replacementRange: NSRange(location: 2, length: 4))
            XCTAssertEqual(text.string, "a door")
        }
    }

    func testAKeyIsACommandOrTextToTheClient() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), client = ClientView(frame: rect(0, 0, 10, 10))
            window.contentView?.addSubview(client)
            window.makeFirstResponder(client)
            window.sendEvent(key("x", 7, in: window))
            window.sendEvent(key("\r", 36, in: window))
            XCTAssertEqual(client.log, ["insert(x)", "command(insertNewline:)"])

            // While it composes, Return commits, Escape cancels, and any
            // other key commits and is then itself.
            client.log = []
            client.marked = "k"
            window.sendEvent(key("\r", 36, in: window))
            client.marked = "k"
            window.sendEvent(key("\u{1b}", 53, in: window))
            client.marked = "k"
            window.sendEvent(key("x", 7, in: window))
            XCTAssertEqual(client.log, ["unmark", "mark()", "unmark", "insert(x)"])

            XCTAssertEqual(client.inputContext?.handleEvent(key("y", 16, in: window)), true)
            let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            XCTAssertEqual(client.inputContext?.handleEvent(click), false)
        }
    }

    func testATextViewTellsWhereItsCharactersAre() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text) = makeText("first\nsecond")
            var actual = NSRange()
            let first = text.firstRect(forCharacterRange: NSRange(location: 1, length: 8), actualRange: &actual)
            XCTAssertEqual(actual, NSRange(location: 1, length: 5), "what is on the first line")
            XCTAssertTrue(window.frame.contains(first))
            XCTAssertGreaterThan(first.width, 0)
            XCTAssertEqual(text.characterIndex(for: NSPoint(x: first.minX + 1, y: first.midY)), 1)
            let second = text.firstRect(forCharacterRange: NSRange(location: 6, length: 1), actualRange: nil)
            XCTAssertLessThan(second.midY, first.minY, "a line further down the screen")
            XCTAssertEqual(text.characterIndex(for: NSPoint(x: second.midX, y: second.midY)), 6)
            XCTAssertEqual(text.characterIndex(for: NSPoint(x: window.frame.maxX + 50, y: first.midY)), NSNotFound)
            let end = text.firstRect(forCharacterRange: NSRange(location: 12, length: 0), actualRange: nil)
            XCTAssertEqual(end.width, 0)
            XCTAssertEqual(end.minY, second.minY, accuracy: 1e-6)

            XCTAssertEqual(text.attributedSubstring(forProposedRange: NSRange(location: 6, length: 50), actualRange: &actual)?.string, "second")
            XCTAssertEqual(actual, NSRange(location: 6, length: 6))
            XCTAssertNil(text.attributedSubstring(forProposedRange: NSRange(location: 20, length: 1), actualRange: nil))
            text.string = ""
            XCTAssertEqual(text.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil).width, 0)
        }
    }
}
