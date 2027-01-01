@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A text view that cannot be edited draws its text through its layout
/// manager and selects with the mouse (TextKit/TextViewDrawing.swift); one
/// that can keeps the platform's editor.
final class TextViewDrawingTests: XCTestCase {
    /// Records what reaches `fillBackgroundRectArray`, as LAD's layout manager overrides it.
    private final class RecordingLayoutManager: NSLayoutManager {
        var fills: [(range: NSRange, color: NSColor, rects: [NSRect])] = []

        override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                              forCharacterRange charRange: NSRange, color: NSColor) {
            fills.append((charRange, color, Array(UnsafeBufferPointer(start: rectArray, count: rectCount))))
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
    }

    private final class RecordingBlock: NSTextBlock {
        var frames: [(frame: NSRect, range: NSRange)] = []

        override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                                     layoutManager: NSLayoutManager) {
            frames.append((frameRect, charRange))
            super.drawBackground(withFrame: frameRect, in: controlView, characterRange: charRange, layoutManager: layoutManager)
        }
    }

    /// Records copies and the links clicked, and says what it writes.
    private final class RecordingTextView: NSTextView {
        var written: [[NSPasteboard.PasteboardType]] = []
        var sizes: [NSSize] = []

        override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .html] }

        override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            written.append(types)
            return true
        }

        override func setFrameSize(_ newSize: NSSize) {
            sizes.append(newSize)
            super.setFrameSize(newSize)
        }
    }

    /// Records the glyphs drawn.
    private final class GlyphRecordingLayoutManager: NSLayoutManager {
        var drawn: [NSRange] = []

        override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
            drawn.append(glyphsToShow)
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        }
    }

    private final class LinkDelegate: NSObject, NSTextViewDelegate {
        var clicked: [(link: Any, index: Int)] = []

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            clicked.append((link, charIndex))
            return true
        }
    }

    private let font = NSFont.systemFont(ofSize: 12)

    /// A text view that cannot be edited, set up as LAD sets its messages up,
    /// in the top-left corner of a shown window's content.
    @MainActor
    private func makeView(_ text: NSAttributedString, manager: NSLayoutManager = RecordingLayoutManager(),
                          in window: NSWindow) -> RecordingTextView {
        let storage = NSTextStorage(string: "")
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let view = RecordingTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isVerticallyResizable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        storage.setAttributedString(text)
        // The content view is 300 high and not flipped: this is its top.
        view.frame = rect(0, 200, 300, 100)
        window.contentView?.addSubview(view)
        return view
    }

    private func text(_ string: String, _ attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font].merging(attributes) { $1 })
    }

    /// The text each text command the view's canvas shows draws.
    @MainActor
    private func drawnText(_ view: NSView) -> [String] {
        (view.headlessCanvas?.commands ?? []).compactMap { command in
            if case .text(let runs, _, _) = command { return runs.map(\.text).joined() }
            return nil
        }
    }

    func testAReadOnlyTextViewDrawsItsTextThroughItsLayoutManager() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let block = RecordingBlock()
            block.backgroundColor = .blue
            block.setWidth(6, type: .absoluteValueType, for: .padding)
            let quoted = NSMutableParagraphStyle()
            quoted.textBlocks = [block]
            let content = NSMutableAttributedString(attributedString: text("Plain words, then "))
            content.append(text("code", [.backgroundColor: NSColor.green]))
            content.append(text(" and\tafter a tab.\n"))
            content.append(text("Quoted line", [.paragraphStyle: quoted]))
            let view = makeView(content, in: window)
            platform.runPostedWork()
            let manager = try XCTUnwrap(view.layoutManager as? RecordingLayoutManager)

            XCTAssertTrue(view._drawsText)
            XCTAssertNil(view._ownEditor, "no platform editor")
            XCTAssertEqual(drawnText(view), ["Plain words, then code and", "after a tab.", "Quoted line"],
                           "a stretch between tabs at a time")
            // The block draws its frame, its background through the layout manager.
            let quoteRange = (content.string as NSString).range(of: "Quoted line")
            let frame = manager.boundsRect(for: block, glyphRange: quoteRange)
            XCTAssertEqual(block.frames.map(\.frame), [frame])
            XCTAssertEqual(block.frames.first?.range, quoteRange)
            XCTAssertTrue(manager.fills.contains { $0.color == .blue && $0.range == quoteRange && $0.rects == [frame] })
            // A background colour covers its text on its line.
            let code = (content.string as NSString).range(of: "code")
            let fill = try XCTUnwrap(manager.fills.first { $0.range == code })
            XCTAssertEqual(fill.color, .green)
            XCTAssertEqual(fill.rects.count, 1)
            XCTAssertEqual(fill.rects[0].minX, manager.location(forGlyphAt: code.location).x, accuracy: 1e-3)
            XCTAssertEqual(fill.rects[0].maxX, manager.location(forGlyphAt: NSMaxRange(code)).x, accuracy: 1e-3)

            // A temporary background colour is drawn in place of the text's.
            manager.fills = []
            manager.addTemporaryAttributes([.backgroundColor: NSColor.yellow, .foregroundColor: NSColor.red],
                                           forCharacterRange: NSRange(location: code.location, length: 2))
            XCTAssertTrue(view.needsDisplay)
            platform.runPostedWork()
            XCTAssertTrue(manager.fills.contains { $0.color == .yellow && $0.range == NSRange(location: code.location, length: 2) })
            XCTAssertTrue(manager.fills.contains { $0.color == .green && $0.range == NSRange(location: code.location + 2, length: 2) })
            let red = (view.headlessCanvas?.commands ?? []).contains { command in
                if case .text(let runs, _, _) = command {
                    return runs.contains { $0.text == "co" && $0.color == NSColor.red._platformColor }
                }
                return false
            }
            XCTAssertTrue(red, "a temporary colour replaces the text's")

            // The selection is drawn through the layout manager too.
            manager.fills = []
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 6, length: 5))
            platform.runPostedWork()
            let selection = try XCTUnwrap(manager.fills.first { $0.range == NSRange(location: 6, length: 5) })
            XCTAssertEqual(selection.color, .selectedTextBackgroundColor)
            window.makeFirstResponder(nil)
            manager.fills = []
            platform.runPostedWork()
            XCTAssertEqual(manager.fills.first { $0.range == NSRange(location: 6, length: 5) }?.color,
                           .unemphasizedSelectedTextBackgroundColor)
        }
    }

    /// A text's headings stay bold and its paragraphs indented when the view
    /// is given a colour, and its colours stay when it is given a font.
    func testTheViewsColourAndFontLeaveTheTextsOtherAttributes() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let indented = NSMutableParagraphStyle()
            indented.firstLineHeadIndent = 12
            indented.headIndent = 12
            let bold = NSFont.boldSystemFont(ofSize: 13)
            let content = NSMutableAttributedString(attributedString: text("Reason\n", [.font: bold]))
            content.append(text("Reason", [.paragraphStyle: indented]))
            let view = makeView(content, in: window), storage = view.textStorage!
            func box(_ location: Int) -> NSRect {
                view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: location, length: 6), in: view.textContainer!)
            }
            let heading = box(0), words = box(7)
            XCTAssertGreaterThan(heading.width, words.width)
            XCTAssertEqual(words.minX, heading.minX + 12, accuracy: 0.01)
            view.textColor = .magenta
            XCTAssertEqual(box(0), heading)
            XCTAssertEqual(box(7), words)
            for location in [0, 7] {
                XCTAssertEqual(storage.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor, .magenta)
            }
            view.font = .systemFont(ofSize: 20)
            for location in [0, 7] {
                XCTAssertEqual(storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont, .systemFont(ofSize: 20))
                XCTAssertEqual(storage.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor, .magenta)
            }
            XCTAssertEqual(box(7).minX, words.minX, accuracy: 0.01)
        }
    }

    func testAnEditableTextViewKeepsThePlatformsEditor() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let editable = NSTextView(frame: rect(0, 0, 200, 50))
            window.contentView?.addSubview(editable)
            XCTAssertNotNil(editable._ownEditor)
            XCTAssertFalse(editable._drawsText)
            editable.isEditable = false
            XCTAssertNotNil(editable._ownEditor, "a view shown in an editor keeps it, read-only")

            let view = makeView(text("Read only"), in: window)
            platform.runPostedWork()
            XCTAssertNil(view._ownEditor)
            view.isEditable = true
            XCTAssertNotNil(view._ownEditor, "made editable, it moves to an editor")
            XCTAssertFalse(view._drawsText)
            XCTAssertEqual((view._ownEditor as? HeadlessField)?.text, "Read only")
        }
    }

    func testTheMouseSelectsText() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = makeView(text("Alpha beta gamma\nSecond line"), in: window)
            platform.runPostedWork()
            let manager = try XCTUnwrap(view.layoutManager)
            func point(_ index: Int, _ fraction: CGFloat = 0.25) -> CGPoint {
                let line = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
                let x = manager.location(forGlyphAt: index).x, next = manager.location(forGlyphAt: index + 1).x
                return CGPoint(x: line.minX + x + (next - x) * fraction, y: line.midY)
            }
            window.headless.userClick(at: point(6))
            XCTAssertTrue(window.firstResponder === view)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
            platform.advanceClock(by: 1)
            window.headless.userDrags(from: point(6), through: [point(9, 0.75)])
            XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 4))
            platform.advanceClock(by: 1)
            window.headless.userDoubleClick(at: point(12))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 11, length: 5), "a double click selects the word")
            platform.advanceClock(by: 1)
            window.headless.userClick(at: point(2))
            window.headless.userChangesModifiers(to: .shift)
            window.headless.userClick(at: point(19))
            window.headless.userChangesModifiers(to: [])
            XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 17), "a click with Shift extends the selection")

            // Control-C copies, through the types the view writes; Control-A selects all.
            window.headless.userPressesKey(0x43, characters: "c", modifiers: .control)
            XCTAssertEqual(view.written, [[.string, .html]])
            window.headless.userPressesKey(0x41, characters: "a", modifiers: .control)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: view.string.utf16.count))
            // The arrow keys move by lines.
            view.setSelectedRange(NSRange(location: 3, length: 0))
            view.moveDown(nil)
            XCTAssertTrue((17...20).contains(view.selectedRange().location), "on the second line, under where it was")
            view.moveUp(nil)
            XCTAssertEqual(view.selectedRange().location, 3)
            view.moveWordRight(nil)
            XCTAssertEqual(view.selectedRange().location, 5)

            // The I-beam over the text.
            window.resetCursorRects()
            XCTAssertTrue(view._cursorRects.contains { $0.cursor === NSCursor.iBeam && $0.rect == view.visibleRect })
        }
    }

    func testAPressTakesTheDragsPostedToItsWindow() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow(), other = makeShownWindow()
            let view = makeView(text("Alpha beta gamma\nSecond line"), in: window)
            platform.runPostedWork()
            let manager = try XCTUnwrap(view.layoutManager)
            func event(_ type: NSEvent.EventType, at index: Int, in target: NSWindow) throws -> NSEvent {
                let line = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
                let point = NSPoint(x: line.minX + manager.location(forGlyphAt: index).x + 1, y: line.midY)
                return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                                        timestamp: 0, windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                                        clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            }
            let elsewhere = try event(.leftMouseUp, at: 0, in: other)
            window.postEvent(elsewhere, atStart: false)
            window.postEvent(try event(.leftMouseDragged, at: 9, in: window), atStart: false)
            window.postEvent(try event(.leftMouseDragged, at: 19, in: window), atStart: false)
            window.postEvent(try event(.leftMouseUp, at: 19, in: window), atStart: false)
            let later = try event(.leftMouseDragged, at: 2, in: window)
            window.postEvent(later, atStart: false)
            view.mouseDown(with: try event(.leftMouseDown, at: 6, in: window))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 13), "selected before the press returns")
            let left = NSApplication.shared
            XCTAssertTrue(left.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) === elsewhere, "another window's stay")
            XCTAssertTrue(left.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) === later, "so do those after the release")
            XCTAssertNil(left.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true))

            // With none posted, the platform's own drag goes on as before.
            view.mouseDown(with: try event(.leftMouseDown, at: 2, in: window))
            view.mouseDragged(with: try event(.leftMouseDragged, at: 4, in: window))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 2))
        }
    }

    func testLinksAreClickedAndShowTheirCursor() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let url = try XCTUnwrap(URL(string: "https://example.com"))
            let content = NSMutableAttributedString(attributedString: text("See "))
            content.append(text("the site", [.link: url]))
            content.append(text(" for more."))
            let view = makeView(content, in: window)
            let delegate = LinkDelegate()
            view.delegate = delegate
            platform.runPostedWork()
            let manager = try XCTUnwrap(view.layoutManager)
            let linkStart = 4
            let x = manager.location(forGlyphAt: linkStart + 2).x
            let line = manager.lineFragmentRect(forGlyphAt: linkStart, effectiveRange: nil)
            window.headless.userClick(at: CGPoint(x: x + 1, y: line.midY))
            XCTAssertEqual(delegate.clicked.count, 1)
            XCTAssertEqual(delegate.clicked.first?.link as? URL, url)
            XCTAssertEqual(delegate.clicked.first?.index, linkStart + 2)
            // Text outside the link is not a link.
            window.headless.userClick(at: CGPoint(x: 1, y: line.midY))
            XCTAssertEqual(delegate.clicked.count, 1)

            // Links are drawn with the link attributes, and show the pointing hand.
            XCTAssertEqual(view.linkTextAttributes?[.foregroundColor] as? NSColor, .linkColor)
            let colours = (view.headlessCanvas?.commands ?? []).flatMap { command -> [TextRun] in
                if case .text(let runs, _, _) = command { return runs }
                return []
            }
            XCTAssertTrue(colours.contains { $0.text == "the site" && $0.isUnderlined })
            window.resetCursorRects()
            let hand = view._cursorRects.filter { $0.cursor === NSCursor.pointingHand }
            XCTAssertEqual(hand.count, 1)
            XCTAssertEqual(hand.first?.rect.minX ?? 0, manager.location(forGlyphAt: linkStart).x, accuracy: 1e-3)
        }
    }

    func testTheContextMenuIsTheTextViewsStandardOne() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = makeView(text("A reply to look up."), in: window)
            platform.runPostedWork()
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: 5, y: 5), to: nil),
                                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try XCTUnwrap(view.menu(for: event))
            func actions(_ menu: NSMenu) -> [String] {
                menu.items.flatMap { item in (item.action.map { [NSStringFromSelector($0)] } ?? []) + (item.submenu.map(actions) ?? []) }
            }
            let all = actions(menu)
            for action in ["cut:", "copy:", "paste:", "showGuessPanel:", "toggleContinuousSpellChecking:",
                           "orderFrontSubstitutionsPanel:", "toggleAutomaticQuoteSubstitution:"] {
                XCTAssertTrue(all.contains(action), action)
            }
            XCTAssertFalse(menu === view.menu(for: event), "a new menu each time")
            final class Item: NSObject, NSValidatedUserInterfaceItem {
                let action: Selector?
                let tag = 0
                init(_ action: String) { self.action = Selector(action) }
            }
            XCTAssertFalse(view.validateUserInterfaceItem(Item("copy:")), "nothing selected")
            view.setSelectedRange(NSRange(location: 2, length: 5))
            XCTAssertTrue(view.validateUserInterfaceItem(Item("copy:")))
            XCTAssertFalse(view.validateUserInterfaceItem(Item("cut:")), "read-only")
            XCTAssertFalse(view.validateUserInterfaceItem(Item("paste:")), "read-only")
            XCTAssertTrue(view.validateUserInterfaceItem(Item("toggleAutomaticQuoteSubstitution:")))
            view.toggleAutomaticQuoteSubstitution(nil)
            XCTAssertTrue(view.isAutomaticQuoteSubstitutionEnabled)
        }
    }

    func testTheScrollWheelScrollsTheScrollViewAroundTheText() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let scroll = NSScrollView(frame: rect(0, 0, 300, 200))
            let document = FlippedView(frame: rect(0, 0, 300, 1000))
            scroll.documentView = document
            window.contentView?.addSubview(scroll)
            let view = makeView(text("A message over which the wheel turns."), in: window)
            view.removeFromSuperview()
            view.frame = rect(0, 100, 300, 40)
            document.addSubview(view)
            platform.runPostedWork()
            let start = scroll.contentView.bounds.origin.y
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0,
                                              wheel3: 0))
            wheel.location = CGPoint(x: 150, y: 150)
            view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            XCTAssertNotEqual(scroll.contentView.bounds.origin.y, start)
        }
    }

    func testAFrameSetGoesThroughSetFrameSizeAndTheContainerKeepsItsSize() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = makeView(text("Words that wrap at the width the container is given, not the view's."), in: window)
            platform.runPostedWork()
            view.sizes = []
            view.frame = rect(0, 150, 120, 150)
            XCTAssertEqual(view.sizes, [NSSize(width: 120, height: 150)], "as AppKit's setFrame calls setFrameSize")
            XCTAssertEqual(view.frame, rect(0, 150, 120, 150))
            XCTAssertEqual(view.textContainer?.size.width, 300, "a container that does not track the view keeps its size")
            let manager = view.layoutManager!, container = view.textContainer!
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).width, 300)
            container.size = NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude)
            XCTAssertTrue(view.needsDisplay)
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).width, 100)
        }
    }

    // MARK: A scroll view's document

    /// A scroll view as LAD's library viewer makes one: made with no size,
    /// with a text view of no size as its document, which resizes with its
    /// text and follows the clip view's width, the scroll view sized once it
    /// is in the window.
    @MainActor
    private func makeDocument(in window: NSWindow, editable: Bool = false,
                              manager: NSLayoutManager? = nil) -> (NSScrollView, NSTextView) {
        let view = NSTextView(frame: .zero)
        if let manager { view.textContainer?.replaceLayoutManager(manager) }
        view.isEditable = editable
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 20, height: 16)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        window.contentView?.addSubview(scroll)
        scroll.frame = rect(0, 0, 300, 200)
        return (scroll, view)
    }

    private func lines(_ count: Int) -> NSAttributedString {
        text((1...count).map { "Line \($0)" }.joined(separator: "\n"))
    }

    func testAReadOnlyDocumentDrawsItsTextAndTheClipViewScrollsIt() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeDocument(in: window)
            // Through the storage, not the view.
            view.textStorage?.setAttributedString(lines(40))
            platform.runPostedWork()
            let clip = scroll.contentView
            XCTAssertTrue(view._drawsText)
            XCTAssertNil(view._ownEditor, "no platform editor")
            let element = try XCTUnwrap(clip.headless.children.first { $0 is HeadlessScrollElement } as? HeadlessScrollElement)
            XCTAssertTrue(element.children.contains { $0 === view.headless }, "the scroll element holds the view")
            XCTAssertEqual(view.frame.width, clip.bounds.width, "as wide as the clip view, by its autoresizing")
            let container = try XCTUnwrap(view.textContainer)
            let used = try XCTUnwrap(view.layoutManager?.usedRect(for: container))
            XCTAssertEqual(view.frame.height, used.height + 32, accuracy: 0.5, "as tall as its text and the inset")
            XCTAssertGreaterThan(view.frame.height, clip.bounds.height)
            XCTAssertEqual(drawnText(view).count, 40)
            XCTAssertEqual(drawnText(view).first, "Line 1")

            // The end scrolls into view through the clip view.
            view.scrollRangeToVisible((view.string as NSString).range(of: "Line 40"))
            XCTAssertGreaterThan(clip.bounds.minY, 0)
            XCTAssertEqual(element.offset.y, clip.bounds.minY, accuracy: 0.5)

            // Narrower, a long line wraps again and the view grows with it.
            view.textStorage?.setAttributedString(text(String(repeating: "Words that wrap again. ", count: 20)))
            let wide = view.frame.height
            scroll.frame = rect(0, 0, 150, 200)
            XCTAssertEqual(view.frame.width, clip.bounds.width)
            XCTAssertGreaterThan(view.frame.height, wide)

            // Short text makes it short again.
            view.textStorage?.setAttributedString(text("Short"))
            XCTAssertLessThan(view.frame.height, clip.bounds.height)
        }
    }

    func testAnEditorShowsItsStorageEditedDirectly() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (_, view) = makeDocument(in: window, editable: true)
            let editor = view._ownEditor as? HeadlessField
            XCTAssertNotNil(editor)
            view.textStorage?.setAttributedString(text("Set in the storage"))
            platform.runPostedWork()
            XCTAssertEqual(editor?.text, "Set in the storage")

            // An edit through the view shows once.
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
            platform.runPostedWork()
            XCTAssertEqual(view.string, "Set in the storage!")
            XCTAssertEqual(editor?.text, "Set in the storage!")
        }
    }

    func testAReadOnlyDocumentMadeEditableMovesToAnEditor() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeDocument(in: window)
            view.textStorage?.setAttributedString(lines(40))
            platform.runPostedWork()
            XCTAssertTrue(view._drawsText)

            view.isEditable = true
            platform.runPostedWork()
            XCTAssertFalse(view._drawsText)
            let editor = try XCTUnwrap(view._ownEditor as? HeadlessField)
            XCTAssertEqual(editor.text, view.string)
            let clip = scroll.contentView
            XCTAssertFalse(clip.headless.children.contains { $0 is HeadlessScrollElement }, "the editor scrolls")
            XCTAssertTrue(clip.headless.children.contains { $0 === view.headless })
            XCTAssertEqual(view.frame, clip.bounds, "the clip view's size")
        }
    }

    func testALongDocumentDrawsTheLinesAroundWhatShows() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (_, view) = makeDocument(in: window)
            view.textStorage?.setAttributedString(lines(2000))
            platform.runPostedWork()
            XCTAssertGreaterThan(view.frame.height, NSView._canvasPixelBudget, "too tall to draw whole")
            let canvas = try XCTUnwrap(view.headlessCanvas)
            XCTAssertLessThanOrEqual(canvas.frame.height, NSView._canvasPixelBudget)
            XCTAssertEqual(drawnText(view).first, "Line 1")
            XCTAssertFalse(drawnText(view).contains("Line 2000"))

            view.scrollRangeToVisible((view.string as NSString).range(of: "Line 2000"))
            platform.runPostedWork()
            XCTAssertEqual(drawnText(view).last, "Line 2000")
            XCTAssertFalse(drawnText(view).contains("Line 1"))
        }
    }

    func testASmallerDirtyRectDrawsOnlyTheLinesItTouches() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let manager = GlyphRecordingLayoutManager()
            let (_, view) = makeDocument(in: window, manager: manager)
            XCTAssertTrue(view.layoutManager === manager)
            view.textStorage?.setAttributedString(lines(40))
            platform.runPostedWork()
            XCTAssertEqual(manager.drawn.last, NSRange(location: 0, length: view.string.utf16.count), "the whole view, all the text")

            let tenth = (view.string as NSString).range(of: "Line 10")
            let line = manager.lineFragmentRect(forGlyphAt: tenth.location, effectiveRange: nil)
            manager.drawn = []
            view.draw(line.offsetBy(dx: 20, dy: 16).insetBy(dx: 0, dy: 1))
            XCTAssertEqual(manager.drawn, [NSRange(location: tenth.location, length: "Line 10\n".utf16.count)])
        }
    }

    func testAReadOnlyTextViewInNoWindowLaysOutItsTextAndScrollsByPagesAndToTheEnds() throws {
        try onMainActor {
            installHeadlessPlatform()
            // As LAD's tests of its Library viewer set one up: in a scroll
            // view, in no window.
            let view = NSTextView(frame: .zero)
            view.isEditable = false
            view.isVerticallyResizable = true
            view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textContainerInset = NSSize(width: 20, height: 16)
            let scroll = NSScrollView(frame: rect(0, 0, 300, 200))
            scroll.documentView = view
            view.frame = rect(0, 0, 300, 200)
            view.textStorage?.setAttributedString(lines(200))
            XCTAssertNil(view.window)
            XCTAssertFalse(view._drawsText)
            let manager = try XCTUnwrap(view.layoutManager)
            let container = try XCTUnwrap(view.textContainer)
            XCTAssertEqual(view.frame.height, manager.usedRect(for: container).height + 32, accuracy: 0.5,
                           "as tall as the text its layout manager lays out")
            let clip = scroll.contentView
            let page = 200 - scroll.pageScroll

            view.scrollToEndOfDocument(nil)
            XCTAssertEqual(clip.bounds.maxY, view.frame.maxY, accuracy: 0.5)
            let shown = manager.glyphRange(forBoundingRect: scroll.documentVisibleRect.offsetBy(dx: -20, dy: -16), in: container)
            XCTAssertEqual(NSMaxRange(shown), view.string.utf16.count, "the last line shows")
            view.scrollToBeginningOfDocument(nil)
            XCTAssertEqual(clip.bounds.minY, 0)
            view.scrollPageDown(nil)
            XCTAssertEqual(clip.bounds.minY, page, accuracy: 0.5, "a page, less the page scroll")
            view.scrollPageUp(nil)
            XCTAssertEqual(clip.bounds.minY, 0)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0), "scrolling leaves the selection")

            // Moving by a page moves the insertion point as far as the text
            // scrolls; moving by a line works in no window too.
            let first = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            view.pageDown(nil)
            XCTAssertEqual(clip.bounds.minY, page, accuracy: 0.5)
            XCTAssertEqual(view.selectedRange().length, 0)
            let paged = manager.lineFragmentRect(forGlyphAt: view.selectedRange().location, effectiveRange: nil)
            XCTAssertEqual(paged.midY - first.midY, page, accuracy: first.height, "a page down")
            view.moveDown(nil)
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: view.selectedRange().location, effectiveRange: nil).minY,
                           paged.maxY, accuracy: 0.5, "and a line")
            view.pageUp(nil)
            XCTAssertEqual(clip.bounds.minY, 0)
            view.pageUp(nil)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0), "at the top, to the start")
        }
    }

    func testALongDocumentLaidOutInPiecesDrawsWhatShowsAndScrollsToItsEnd() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let manager = NSLayoutManager()
            manager.allowsNonContiguousLayout = true
            let (scroll, view) = makeDocument(in: window, manager: manager)
            view.textStorage?.setAttributedString(lines(3000))
            platform.runPostedWork()
            let length = view.string.utf16.count
            let container = try XCTUnwrap(view.textContainer)
            XCTAssertEqual(drawnText(view).first, "Line 1")
            XCTAssertLessThan(manager.firstUnlaidCharacterIndex(), length, "what lies between what shows and the end is not laid out")
            XCTAssertEqual(view.frame.height, manager.usedRect(for: container).height + 32, accuracy: 0.5,
                           "as tall as the text, estimated")

            view.scrollToEndOfDocument(nil)
            platform.runPostedWork()
            let clip = scroll.contentView
            XCTAssertEqual(clip.bounds.maxY, view.frame.maxY, accuracy: 0.5, "at the end")
            XCTAssertEqual(drawnText(view).last, "Line 3000")
            XCTAssertEqual(view.frame.height, manager.usedRect(for: container).height + 32, accuracy: 0.5)
            XCTAssertLessThan(manager.firstUnlaidCharacterIndex(), length)

            // All of it laid out, the lines are where the whole text puts them.
            manager.ensureLayout(for: container)
            let whole = NSLayoutManager()
            let wholeContainer = NSTextContainer(size: container.size)
            wholeContainer.widthTracksTextView = false
            wholeContainer.size = NSSize(width: view.bounds.width - 40, height: CGFloat.greatestFiniteMagnitude)
            whole.addTextContainer(wholeContainer)
            let copy = NSTextStorage(attributedString: try XCTUnwrap(view.textStorage))
            copy.addLayoutManager(whole)
            let last = length - 1
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).minY,
                           whole.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).minY, accuracy: 1e-6)
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
