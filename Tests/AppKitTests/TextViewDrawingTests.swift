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
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
