@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A text view that uses the find bar finds in its text through the find bar
/// of the scroll view that shows it (TextKit/TextFinder.swift).
final class TextFinderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated { NSTextFinder._searchString = "" }
    }

    /// A scroll view filling a shown window's content, its document a text
    /// view that uses the find bar.
    /// With `inDocument`, the text view is in the document view, not it,
    /// and so draws its own text when it cannot be edited.
    @MainActor
    private func makeTextView(_ string: String, editable: Bool = false, incremental: Bool = true, inDocument: Bool = false,
                              in window: NSWindow) -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: rect(0, 0, 400, 300))
        let view = NSTextView(frame: rect(0, 0, 400, 300))
        view.isEditable = editable
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = incremental
        view.string = string
        if inDocument {
            let document = NSView(frame: rect(0, 0, 400, 300))
            document.addSubview(view)
            scroll.documentView = document
        } else {
            scroll.documentView = view
        }
        window.contentView?.addSubview(scroll)
        return (scroll, view)
    }

    /// A menu item that sends the action, as a Find menu's items do.
    @MainActor
    private func item(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: Selector("performTextFinderAction:"), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }

    @MainActor
    private func bar(of scroll: NSScrollView) throws -> _NSFindBar {
        try XCTUnwrap(scroll.findBarView as? _NSFindBar)
    }

    /// Types into the bar's search field, as the field reports it.
    @MainActor
    private func type(_ text: String, in bar: _NSFindBar) {
        bar.searchField.stringValue = text
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
    }

    func testTheFindBarShowsAboveTheContentAndHides() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("Some text", in: window)
            XCTAssertFalse(scroll.isFindBarVisible)
            XCTAssertTrue(view.validateUserInterfaceItem(item(.showFindInterface)))
            XCTAssertFalse(view.validateUserInterfaceItem(item(.hideFindInterface)))

            view.performTextFinderAction(item(.showFindInterface))
            XCTAssertTrue(scroll.isFindBarVisible)
            let bar = try bar(of: scroll)
            XCTAssertTrue(bar.superview === scroll)
            XCTAssertGreaterThan(bar.frame.height, 0)
            // Above the content: at the top of the unflipped scroll view.
            XCTAssertEqual(bar.frame, rect(0, 300 - bar.frame.height, 400, bar.frame.height))
            XCTAssertEqual(scroll.contentView.frame, rect(0, 0, 400, 300 - bar.frame.height))
            XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: bar) == true, "the search field has the keyboard")
            XCTAssertTrue(view.validateUserInterfaceItem(item(.hideFindInterface)))

            // Escape in the search field hides the bar and gives the view the keyboard back.
            XCTAssertTrue(bar.control(bar.searchField, textView: NSTextView(frame: .zero), doCommandBy: Selector("cancelOperation:")))
            XCTAssertFalse(scroll.isFindBarVisible)
            XCTAssertNil(bar.superview)
            XCTAssertEqual(scroll.contentView.frame, rect(0, 0, 400, 300))
            XCTAssertTrue(window.firstResponder === view)
        }
    }

    func testBelowContentTheBarIsAtTheBottom() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("Some text", in: window)
            scroll.findBarPosition = .belowContent
            view.performTextFinderAction(item(.showFindInterface))
            let bar = try bar(of: scroll)
            XCTAssertEqual(bar.frame.minY, 0)
            XCTAssertEqual(scroll.contentView.frame, rect(0, bar.frame.height, 400, 300 - bar.frame.height))
        }
    }

    func testTypingSelectsTheFirstMatchAndShowsEveryMatch() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("one Two three two TWO", in: window)
            view.setSelectedRange(NSRange(location: 6, length: 0))
            view.performTextFinderAction(item(.showFindInterface))
            let bar = try bar(of: scroll)
            let finder = try XCTUnwrap(view._textFinder)

            type("two", in: bar)
            let matches = [NSRange(location: 4, length: 3), NSRange(location: 14, length: 3), NSRange(location: 18, length: 3)]
            XCTAssertEqual(finder.incrementalMatchRanges.map(\.rangeValue), matches, "case is ignored")
            XCTAssertEqual(view.selectedRange(), matches[1], "the first match from where the selection starts")
            XCTAssertEqual(bar.countLabel.stringValue, "3 found")

            type("four", in: bar)
            XCTAssertEqual(finder.incrementalMatchRanges, [])
            XCTAssertEqual(bar.countLabel.stringValue, "Not found")
            XCTAssertEqual(view.selectedRange(), matches[1], "nothing found leaves the selection")

            // Without incremental searching, typing selects nothing and shows no matches.
            view.isIncrementalSearchingEnabled = false
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.performTextFinderAction(item(.showFindInterface))
            type("two", in: bar)
            XCTAssertEqual(finder.incrementalMatchRanges, [])
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0))
        }
    }

    func testNextAndPreviousWrapAround() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("ab ab ab", incremental: false, in: window)
            XCTAssertFalse(view.validateUserInterfaceItem(item(.nextMatch)), "nothing to find yet")
            view.performTextFinderAction(item(.showFindInterface))
            let bar = try bar(of: scroll)
            type("ab", in: bar)
            XCTAssertTrue(view.validateUserInterfaceItem(item(.nextMatch)))

            var found: [Int] = []
            for _ in 0..<4 {
                view.performTextFinderAction(item(.nextMatch))
                found.append(view.selectedRange().location)
            }
            XCTAssertEqual(found, [0, 3, 6, 0])
            view.performTextFinderAction(item(.previousMatch))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 2))

            // Return in the search field finds the next match.
            XCTAssertTrue(bar.control(bar.searchField, textView: NSTextView(frame: .zero), doCommandBy: Selector("insertNewline:")))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 2))
        }
    }

    func testTheSelectionBecomesTheSearchString() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("find me, find me", in: window)
            XCTAssertFalse(view.validateUserInterfaceItem(item(.setSearchString)), "nothing selected")
            view.setSelectedRange(NSRange(location: 0, length: 7))
            view.performTextFinderAction(item(.setSearchString))
            view.performTextFinderAction(item(.showFindInterface))
            XCTAssertEqual(try bar(of: scroll).searchField.stringValue, "find me")
            view.performTextFinderAction(item(.nextMatch))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 9, length: 7))
            view.performTextFinderAction(item(.selectAll))
            XCTAssertEqual(view.selectedRanges.map(\.rangeValue), [NSRange(location: 0, length: 7), NSRange(location: 9, length: 7)])
        }
    }

    func testAnEditableViewReplaces() throws {
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (readOnlyScroll, readOnly) = makeTextView("cat", in: window)
            XCTAssertFalse(readOnly.validateUserInterfaceItem(item(.showReplaceInterface)))
            _ = readOnlyScroll

            let (scroll, view) = makeTextView("cat dog cat bird cat", editable: true, incremental: false, in: window)
            view.performTextFinderAction(item(.showReplaceInterface))
            let bar = try bar(of: scroll)
            XCTAssertTrue(bar.showsReplace)
            let oneRow = bar.frame.height / 2
            XCTAssertEqual(scroll.contentView.frame.height, 300 - bar.frame.height)
            type("cat", in: bar)
            bar.replaceField.stringValue = "cow"

            // Replace takes the selected match only; Return in the replacement field replaces and finds.
            view.performTextFinderAction(item(.replace))
            XCTAssertEqual(view.string, "cat dog cat bird cat", "the selection is not a match")
            view.performTextFinderAction(item(.nextMatch))
            XCTAssertTrue(bar.control(bar.replaceField, textView: NSTextView(frame: .zero), doCommandBy: Selector("insertNewline:")))
            XCTAssertEqual(view.string, "cow dog cat bird cat")
            XCTAssertEqual(view.selectedRange(), NSRange(location: 8, length: 3))

            view.performTextFinderAction(item(.replaceAll))
            XCTAssertEqual(view.string, "cow dog cow bird cow")

            view.performTextFinderAction(item(.hideReplaceInterface))
            XCTAssertFalse(bar.showsReplace)
            XCTAssertEqual(bar.frame.height, oneRow)
            XCTAssertEqual(scroll.contentView.frame.height, 300 - oneRow)
        }
    }

    func testAViewThatDrawsItsTextHighlightsTheMatchesUnderIt() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("match, no, match", inDocument: true, in: window)
            platform.runPostedWork()
            XCTAssertTrue(view._drawsText)
            XCTAssertTrue(view.enclosingScrollView === scroll)
            let highlight = NSColor.systemYellow.withAlphaComponent(0.5)._platformColor
            @MainActor func highlights() -> Int {
                (view.headlessCanvas?.commands ?? []).filter { command in
                    if case .fill(_, .color(let color), _) = command { return color == highlight }
                    return false
                }.count
            }
            XCTAssertEqual(highlights(), 0)
            view.performTextFinderAction(item(.showFindInterface))
            type("match", in: try bar(of: scroll))
            platform.runPostedWork()
            XCTAssertEqual(highlights(), 2)
            view.performTextFinderAction(item(.hideFindInterface))
            platform.runPostedWork()
            XCTAssertEqual(highlights(), 0)
        }
    }

    func testAViewThatUsesNoFindBarPassesTheActionOn() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (scroll, view) = makeTextView("text", in: window)
            view.usesFindBar = false
            XCTAssertFalse(view.validateUserInterfaceItem(item(.showFindInterface)))
            view.performTextFinderAction(item(.showFindInterface))
            XCTAssertFalse(scroll.isFindBarVisible)
            XCTAssertNil(view._textFinder)
        }
    }
}
