@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records a text view's delegate calls in order, and can refuse changes
/// and take commands.
private final class TextRecorder: NSObject, NSTextViewDelegate {
    var log: [String] = []
    var refusesChanges = false
    var takes: Set<Selector> = []

    func textDidBeginEditing(_ notification: Notification) { log.append("begin") }
    func textDidEndEditing(_ notification: Notification) { log.append("end") }

    func textDidChange(_ notification: Notification) {
        log.append("change(\((notification.object as? NSTextView)?.string ?? "?"))")
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let range = (notification.object as? NSTextView)?.selectedRange() ?? NSRange(location: -1, length: 0)
        log.append("selection(\(range.location),\(range.length))")
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        log.append("should(\(affectedCharRange.location),\(affectedCharRange.length),\(replacementString ?? "nil"))")
        return !refusesChanges
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        log.append("command(\(commandSelector))")
        return takes.contains(commandSelector)
    }
}

/// A text view that submits on Return, as LAD's prompt editor does, and
/// counts the keys it is given.
private final class SubmittingTextView: NSTextView {
    var submitted = 0
    var keyDowns = 0

    override func keyDown(with event: NSEvent) {
        keyDowns += 1
        if !hasMarkedText(), event.keyCode == 36, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            submitted += 1
            return
        }
        super.keyDown(with: event)
    }
}

private final class CancelCatcher: NSView {
    var cancelled = 0
    override func cancelOperation(_ sender: Any?) { cancelled += 1 }
}

private final class Item: NSObject, NSValidatedUserInterfaceItem {
    let action: Selector?
    let tag = 0
    init(_ action: Selector) { self.action = action }
}

/// A drag as app code forwards one to a view.
private final class TestDraggingInfo: NSObject, NSDraggingInfo {
    weak var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation: NSPoint = .zero
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(pasteboard: NSPasteboard, window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingDestinationWindow = window
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

final class TextViewTests: XCTestCase {
    /// A shown window with a text view holding "ab", in a view that
    /// catches cancelOperation:, and the view's editor.
    @MainActor
    private func makeTextView() -> (NSWindow, SubmittingTextView, HeadlessField, TextRecorder, CancelCatcher) {
        let window = makeShownWindow()
        let catcher = CancelCatcher(frame: rect(0, 0, 400, 300))
        window.contentView?.addSubview(catcher)
        let text = SubmittingTextView(frame: rect(10, 10, 300, 200))
        text.drawsBackground = false
        text.string = "ab"
        let recorder = TextRecorder()
        text.delegate = recorder
        catcher.addSubview(text)
        let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
        return (window, text, editor, recorder, catcher)
    }

    func testADroppedFileIsInsertedAsTheAppSeesItsPath() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _, _) = makeTextView()
            text.string = ""
            let pasteboard = NSPasteboard.withUniqueName()
            pasteboard.clearContents()
            pasteboard.writeObjects([URL(fileURLWithPath: "C:/designs/bracket.lad") as NSURL])
            XCTAssertTrue(text.readSelection(from: pasteboard, type: .fileURL))
            // A Mac inserts `/...`; app code here sees a path as `/C:/...` (Docs/path-form.md).
            XCTAssertEqual(text.string, "/C:/designs/bracket.lad")
        }
    }

    func testDroppedTextGoesInWhereItWasDropped() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, editor, _, _) = makeTextView()
            text.isRichText = false
            text.font = .systemFont(ofSize: 10)
            text.string = "one two three"
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.writeObjects(["X" as NSString])
            let drag = TestDraggingInfo(pasteboard: pasteboard, window: window)

            // Six points a character after five of padding: just past "one ".
            drag.draggingLocation = text.convert(NSPoint(x: 5 + 4 * 6 + 2, y: 6), to: nil)
            XCTAssertEqual(text.characterIndexForInsertion(at: NSPoint(x: 5 + 4 * 6 + 2, y: 6)), 4)
            XCTAssertEqual(text.draggingEntered(drag), .copy)
            XCTAssertEqual(text.draggingUpdated(drag), .copy)
            XCTAssertTrue(text.prepareForDragOperation(drag))
            XCTAssertTrue(text.performDragOperation(drag))
            XCTAssertEqual(text.string, "one Xtwo three")
            XCTAssertEqual(editor.text, "one Xtwo three", "the editor shows it")
            XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 1), "the dropped text is selected")

            // Past the end of the line, and below the text: the end.
            XCTAssertEqual(text.characterIndexForInsertion(at: NSPoint(x: 290, y: 6)), 14)
            XCTAssertEqual(text.characterIndexForInsertion(at: NSPoint(x: 10, y: 150)), 14)

            // A view that cannot be edited takes no drop; a source that
            // allows no copy gets none.
            text.isEditable = false
            XCTAssertEqual(text.draggingEntered(drag), [])
            XCTAssertFalse(text.performDragOperation(drag))
            text.isEditable = true
            drag.draggingSourceOperationMask = [.move]
            XCTAssertEqual(text.draggingEntered(drag), [])

            // As AppKit's, it is registered for its drag types while it is
            // editable and rich text, and then takes a drag from the platform.
            XCTAssertEqual(NSTextView(frame: .zero).registeredDraggedTypes, [.rtfd, .rtf, .html, .string],
                           "a new text view, editable and rich, is registered")
            XCTAssertEqual(text.registeredDraggedTypes, [], "a plain one is not")
            text.isRichText = true
            XCTAssertEqual(text.registeredDraggedTypes, [.rtfd, .rtf, .html, .string])
            text.importsGraphics = true
            XCTAssertEqual(text.registeredDraggedTypes, [.fileURL, .rtfd, .rtf, .html, .string],
                           "with files when it imports them")
            text.isEditable = false
            XCTAssertEqual(text.registeredDraggedTypes, [], "and none when it cannot be edited")
            text.isEditable = true
            text.string = ""
            let session = window.headless.userBeginsDrag(items: [DataItem(type: "public.utf8-plain-text", data: Data("dropped".utf8))],
                                                        allowed: [.copy], at: CGPoint(x: 50, y: 100))
            XCTAssertEqual(session.drop(), [.copy])
            XCTAssertEqual(text.string, "dropped")

            // Rich text is read as the view's preferred type, HTML here.
            text.string = ""
            let rich = window.headless.userBeginsDrag(items: [
                DataItem(type: "public.html", data: Data("<b>bold</b> words".utf8)),
                DataItem(type: "public.utf8-plain-text", data: Data("plain".utf8)),
            ], allowed: [.copy], at: CGPoint(x: 50, y: 100))
            XCTAssertEqual(rich.drop(), [.copy])
            XCTAssertEqual(text.string, "bold words")
        }
    }

    func testAFieldEditorTakesDroppedText() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let field = NSTextField(string: "Design name")
            field.frame = rect(20, 230, 250, 24)
            window.contentView?.addSubview(field)
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try! XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertTrue(window.contentView?.hitTest(field.convert(NSPoint(x: 10, y: 10), to: nil)) === editor,
                          "the field editor covers the field")
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.writeObjects([" dropped text " as NSString])
            let drag = TestDraggingInfo(pasteboard: pasteboard, window: window)
            drag.draggingLocation = editor.convert(NSPoint(x: 10, y: 10), to: nil)
            XCTAssertEqual(editor.draggingEntered(drag), .copy)
            XCTAssertTrue(editor.performDragOperation(drag))
            XCTAssertTrue(editor.string.contains("dropped text"))
            XCTAssertEqual(field.stringValue, editor.string, "the field's value follows")
        }
    }

    func testADynamicTextColourIsTheOneTheViewsAppearanceGives() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, editor, _, _) = makeTextView()
            let dark = NSAppearance(named: .darkAqua)!, light = NSAppearance(named: .aqua)!
            func label(in appearance: NSAppearance) -> PlatformColor {
                var color = PlatformColor.black
                appearance.performAsCurrentDrawingAppearance { color = NSColor.labelColor._platformColor }
                return color
            }
            XCTAssertNotEqual(label(in: dark), label(in: light))

            // A dark window, whatever the system's appearance is: the text is
            // the dark appearance's label colour, not the system's.
            window.appearance = dark
            text.textColor = .labelColor
            XCTAssertEqual(editor.textColor, label(in: dark))
            // It follows the window's appearance.
            window.appearance = light
            XCTAssertEqual(editor.textColor, label(in: light))
            // And an appearance of a view above it.
            text.superview?.appearance = dark
            XCTAssertEqual(editor.textColor, label(in: dark))
            text.superview?.appearance = nil
            XCTAssertEqual(editor.textColor, label(in: light))
        }
    }

    func testTheEditorShowsTheTextView() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, recorder, _) = makeTextView()
            XCTAssertEqual(editor.controlKind, .textEditor)
            XCTAssertEqual(editor.text, "ab")
            XCTAssertEqual(editor.frame, CGRect(x: 0, y: 0, width: 300, height: 200))
            XCTAssertTrue(editor.isPlain)
            XCTAssertNil(editor.font, "the platform's font until one is set")

            // Programmatic changes are shown and tell nobody but the
            // selection's observers, as in AppKit.
            text.string = "hello"
            text.setSelectedRange(NSRange(location: 1, length: 3))
            text.isEditable = false
            text.textColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            text.font = .systemFont(ofSize: 15)
            XCTAssertEqual(editor.text, "hello")
            XCTAssertEqual(editor.selection, NSRange(location: 1, length: 3))
            XCTAssertFalse(editor.isEditable)
            XCTAssertEqual(editor.font?.size, 15)
            XCTAssertEqual(editor.textColor, PlatformColor(red: 0, green: 0, blue: 1))
            XCTAssertEqual(recorder.log, ["selection(1,3)"])
            XCTAssertEqual(text.typingAttributes[.font] as? NSFont, .systemFont(ofSize: 15))
            XCTAssertEqual(text.textStorage?.attribute(.font, at: 4, effectiveRange: nil) as? NSFont, .systemFont(ofSize: 15),
                           "the storage holds the text in the view's font")

            // The platform measures the text for sizing: one line of 15 points.
            text.isHorizontallyResizable = false
            text.minSize = .zero
            text.sizeToFit()
            XCTAssertEqual(text.frame.size, NSSize(width: 300, height: 18))
        }
    }

    func testTheUserTypesAndTheDelegateIsAskedAndTold() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, editor, recorder, _) = makeTextView()
            editor.userSelects(NSRange(location: 2, length: 0))
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
            recorder.log = []
            editor.userTypes("c")
            XCTAssertTrue(window.firstResponder === text, "the user focused it")
            XCTAssertEqual(text.string, "abc")
            XCTAssertEqual(recorder.log, ["begin", "should(2,0,c)", "change(abc)", "selection(3,0)"])

            // A refused change is undone in the editor.
            recorder.log = []
            recorder.refusesChanges = true
            editor.userTypes("d")
            XCTAssertEqual(text.string, "abc")
            XCTAssertEqual(editor.text, "abc")
            XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
            XCTAssertEqual(recorder.log, ["should(3,0,d)"])

            // Inserting as typing does asks and tells too.
            recorder.log = []
            recorder.refusesChanges = false
            text.insertText("XY", replacementRange: NSRange(location: 0, length: 1))
            XCTAssertEqual(text.string, "XYbc")
            XCTAssertEqual(editor.text, "XYbc")
            XCTAssertEqual(editor.insertions, ["XY"])
            XCTAssertEqual(recorder.log, ["should(0,1,XY)", "change(XYbc)", "selection(2,0)"])

            // Resigning ends the session.
            recorder.log = []
            window.makeFirstResponder(nil)
            XCTAssertEqual(recorder.log, ["end"])
        }
    }

    func testKeysTheEditorOffersGoThroughKeyDownAndCommands() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, recorder, catcher) = makeTextView()
            editor.userSelects(NSRange(location: 2, length: 0))

            // Return: the subclass takes it, and the editor does nothing.
            editor.userPressesKey(VirtualKey.enter, characters: "\r")
            XCTAssertEqual(text.submitted, 1)
            XCTAssertEqual(text.keyDowns, 1)
            XCTAssertEqual(editor.text, "ab")

            // Alt+Return: the subclass passes it on, and insertNewline:
            // inserts a newline as typing does.
            recorder.log = []
            editor.userPressesKey(VirtualKey.enter, characters: "\r", modifiers: [.alt])
            XCTAssertEqual(text.string, "ab\n")
            XCTAssertEqual(editor.text, "ab\n")
            XCTAssertEqual(recorder.log.first, "command(insertNewlineIgnoringFieldEditor:)")
            XCTAssertTrue(recorder.log.contains("change(ab\n)"))

            // Left: the command is the editor's to carry out.
            recorder.log = []
            editor.userPressesKey(VirtualKey.left)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
            XCTAssertEqual(recorder.log, ["command(moveLeft:)", "selection(2,0)"])

            // The delegate may take a command: the editor does nothing.
            recorder.log = []
            recorder.takes = [Selector("moveLeft:")]
            editor.userPressesKey(VirtualKey.left)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
            XCTAssertEqual(recorder.log, ["command(moveLeft:)"])

            // Escape goes up the responder chain.
            editor.userPressesKey(VirtualKey.escape, characters: "\u{1b}")
            XCTAssertEqual(catcher.cancelled, 1)

            // Up, which the editor here leaves alone, reaches keyDown once.
            text.keyDowns = 0
            editor.userPressesKey(VirtualKey.up)
            XCTAssertEqual(text.keyDowns, 1)

            // So do Home, End, Page Up and Page Down: commands the editor
            // carries out, which the editor here leaves alone too.
            text.keyDowns = 0
            recorder.log = []
            for key in [VirtualKey.home, VirtualKey.end, VirtualKey.pageUp, VirtualKey.pageDown] {
                editor.userPressesKey(key)
            }
            XCTAssertEqual(text.keyDowns, 4)
            XCTAssertEqual(recorder.log, ["command(scrollToBeginningOfDocument:)", "command(scrollToEndOfDocument:)",
                                          "command(scrollPageUp:)", "command(scrollPageDown:)"])

            // Tab is typed.
            editor.userPressesKey(VirtualKey.tab, characters: "\t")
            XCTAssertEqual(text.string, "ab\t\n", "inserted at the insertion point")
        }
    }

    func testPasteboardActionsAndTheirValidation() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, recorder, _) = makeTextView()
            text.setSelectedRange(NSRange(location: 0, length: 1))
            XCTAssertTrue(text.validateUserInterfaceItem(Item(Selector("copy:"))))
            text.copy(nil)
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "a")

            text.setSelectedRange(NSRange(location: 2, length: 0))
            XCTAssertFalse(text.validateUserInterfaceItem(Item(Selector("copy:"))))
            XCTAssertTrue(text.validateUserInterfaceItem(Item(Selector("paste:"))))
            recorder.log = []
            text.paste(nil)
            XCTAssertEqual(text.string, "aba")
            XCTAssertEqual(editor.text, "aba")
            XCTAssertEqual(recorder.log, ["begin", "should(2,0,a)", "change(aba)", "selection(3,0)"])

            text.isEditable = false
            XCTAssertFalse(text.validateUserInterfaceItem(Item(Selector("paste:"))))
            XCTAssertFalse(text.hasMarkedText())
        }
    }

    func testTheLayoutManagerLaysTextOutWithCoreGraphicsTextEngine() {
        onMainActor {
            installHeadlessPlatform()
            let font = NSFont.systemFont(ofSize: 10)
            let storage = NSTextStorage(string: "one two three", attributes: [.font: font])
            let container = NSTextContainer(size: CGSize(width: 50, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let layout = NSLayoutManager()
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            XCTAssertEqual(layout.numberOfGlyphs, 13)
            XCTAssertEqual(layout.glyphRange(forCharacterRange: NSRange(location: 9, length: 9), actualCharacterRange: nil),
                           NSRange(location: 9, length: 4))
            // The lines Core Graphics's text engine breaks the text into at
            // 50 points, each as high as the font's line.
            let lines = CGContext.layoutParagraph([CGTextRun("one two three", font: font.cgTextFont, color: CGColor(gray: 0, alpha: 1))],
                                                  options: CGTextParagraphOptions(lineEnd: 50)).lines
            XCTAssertGreaterThan(lines.count, 1)
            let height = lines[0].height
            for (index, line) in lines.enumerated() {
                var range = NSRange(location: 0, length: 0)
                XCTAssertEqual(layout.lineFragmentUsedRect(forGlyphAt: line.range.lowerBound, effectiveRange: &range),
                               rect(0, CGFloat(index) * height, line.width, height))
                XCTAssertEqual(range, NSRange(location: line.range.lowerBound, length: line.range.count))
                XCTAssertEqual(layout.lineFragmentRect(forGlyphAt: line.range.lowerBound, effectiveRange: nil),
                               rect(0, CGFloat(index) * height, 50, height))
            }
            XCTAssertEqual(layout.usedRect(for: container),
                           rect(0, 0, lines.map(\.width).max() ?? 0, CGFloat(lines.count) * height))
        }
    }

    func testFocusFollowsTheFirstResponder() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, editor, _, _) = makeTextView()
            XCTAssertFalse(editor.isFocused)
            window.makeFirstResponder(text)
            XCTAssertTrue(editor.isFocused)
            window.makeFirstResponder(nil)
            XCTAssertFalse(editor.isFocused)

            // A view that cannot be selected cannot be focused.
            text.isSelectable = false
            text.isEditable = false
            XCTAssertFalse(editor.isFocusable)
            XCTAssertFalse(text.acceptsFirstResponder)
        }
    }
}
