import ShimSupport
import WSUPlatform

// A text view that draws its text.
//
// A text view that cannot be edited when it enters a window shows no
// platform editor (NSText.swift): it draws its text in its own drawing, as
// a custom view does, through its layout manager — the blocks' backgrounds,
// the background colours and the selection with `drawBackground(forGlyphRange:at:)`,
// its find bar's incremental matches (TextFinder.swift), then the glyphs
// with `drawGlyphs(forGlyphRange:at:)`, the text container's
// origin at `textContainerOrigin` — and it handles the mouse and the keys
// that select and copy itself:
//
// - A click puts the insertion point where the layout manager says
//   (`characterIndexForInsertion(at:)`); a drag selects from there; a
//   double click selects a word and a triple click a paragraph, and a drag
//   after either grows the selection by words or paragraphs; a click with
//   Shift extends the selection to the click.
//   Drags posted to the application's queue before the press is handled are
//   part of it, as in AppKit, whose text view tracks the mouse itself.
// - A click on a link that the mouse comes up on without dragging is
//   `clicked(onLink:at:)`: the delegate's `textView(_:clickedOnLink:at:)`,
//   else the link opens with the system.
// - Command-C (Control-C on Windows) copies and Command-A selects all; the
//   arrow keys move the insertion point by characters, words and lines.
//   `pageUp(_:)` and `pageDown(_:)` move it by pages; scrolling by pages and
//   to either end of the text leaves it. These work in no window too, where
//   the view's layout manager still lays its text out.
// - The pointer is an I-beam over the view and the link cursor
//   (`linkTextAttributes`' `.cursor`) over links.
// - Its size, when it resizes with its text, is the layout manager's.
//
// The scroll wheel goes on up the responder chain, to the scroll view that
// shows the view, as it does for any view.

extension NSTextView {
    /// AppKit's link attributes: the link colour, underlined, the pointing hand.
    static var _defaultLinkTextAttributes: [NSAttributedString.Key: Any] {
        _defaultDrawnLinkAttributes.merging([.cursor: NSCursor.pointingHand]) { $1 }
    }

    /// Those of them that say how a link is drawn.
    nonisolated static var _defaultDrawnLinkAttributes: [NSAttributedString.Key: Any] {
        [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
    }

    /// The selection the layout manager draws, in the colour it is drawn in:
    /// the selected-text background while the view is the key window's
    /// first responder, else the unemphasized one.
    var _selectionDrawing: (ranges: [NSRange], color: NSColor)? {
        guard isSelectable else { return nil }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { return nil }
        let active = window?.firstResponder === self && window?.isKeyWindow == true
        let color = active ? selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor
            : .unemphasizedSelectedTextBackgroundColor
        return (ranges, color)
    }

    /// Draws the text through the layout manager: all of it, or only the
    /// lines a smaller dirty rectangle touches (a long document drawn a
    /// part at a time).
    func _drawText(in dirtyRect: NSRect) {
        guard let layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let glyphs = dirtyRect.contains(bounds) ? layoutManager.glyphRange(for: container)
            : layoutManager.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        layoutManager._drawingTextView = self
        defer { layoutManager._drawingTextView = nil }
        layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
        _drawIncrementalMatches(at: origin, in: dirtyRect)
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }

    /// The size the laid-out text takes, its extra line included.
    func _laidOutTextSize(width: CGFloat) -> CGSize? {
        guard let layoutManager, let container = textContainer else { return nil }
        let used = layoutManager.usedRect(for: container)
        let extra = layoutManager.extraLineFragmentUsedRect
        return CGSize(width: used.maxX, height: max(used.maxY, extra.maxY))
    }

    // MARK: The mouse

    private func _location(of event: NSEvent) -> NSPoint {
        convert(event.locationInWindow, from: nil)
    }

    func _textMouseDown(_ event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = _location(of: event)
        let index = characterIndexForInsertion(at: point)
        let text = _storage as NSAttributedString
        _pressedLink = _link(at: point)
        _verticalMoveX = nil
        switch event.clickCount {
        case 2:
            let word = text.doubleClick(at: min(index, max(0, text.length - 1)))
            _selectionAnchor = (word, .selectByWord)
            setSelectedRange(word)
        case 3...:
            let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: min(index, text.length), length: 0))
            _selectionAnchor = (paragraph, .selectByParagraph)
            setSelectedRange(paragraph)
        default:
            if event.modifierFlags.contains(.shift) {
                let current = selectedRange()
                let anchor = index < current.location ? NSMaxRange(current) : current.location
                _selectionAnchor = (NSRange(location: anchor, length: 0), .selectByCharacter)
                setSelectedRange(NSRange(location: min(anchor, index), length: abs(index - anchor)))
            } else {
                _selectionAnchor = (NSRange(location: index, length: 0), .selectByCharacter)
                setSelectedRange(NSRange(location: index, length: 0))
            }
        }
        _followQueuedMouse()
    }

    /// AppKit's text view follows the mouse itself until it comes up, taking
    /// the drags from the application's queue. Here the platform's input comes
    /// through `mouseDragged(with:)` and `mouseUp(with:)`, and the queue holds
    /// what the program posted: the view's own window's share of that is taken
    /// before `mouseDown(with:)` returns, without waiting for more.
    private func _followQueuedMouse() {
        guard let window else { return }
        while let next = NSApplication.shared._takePostedEvent(matching: [.leftMouseDragged, .leftMouseUp], of: window, dequeue: true) {
            if next.type == .leftMouseUp { return mouseUp(with: next) }
            mouseDragged(with: next)
        }
    }

    func _textMouseDragged(_ event: NSEvent) {
        guard let anchor = _selectionAnchor else { return }
        _pressedLink = nil
        let text = _storage as NSAttributedString
        let index = characterIndexForInsertion(at: _location(of: event))
        let unit: NSRange
        switch anchor.granularity {
        case .selectByWord: unit = text.length > 0 ? text.doubleClick(at: min(index, text.length - 1)) : NSRange(location: 0, length: 0)
        case .selectByParagraph: unit = (text.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
        case .selectByCharacter: unit = NSRange(location: index, length: 0)
        }
        let start = min(anchor.range.location, unit.location)
        let end = max(NSMaxRange(anchor.range), NSMaxRange(unit))
        setSelectedRange(NSRange(location: start, length: end - start))
    }

    func _textMouseUp(_ event: NSEvent) {
        defer {
            _selectionAnchor = nil
            _pressedLink = nil
        }
        guard let pressed = _pressedLink, event.clickCount <= 1, let released = _link(at: _location(of: event)),
              released.index == pressed.index else { return }
        clicked(onLink: pressed.link, at: pressed.index)
    }

    /// The link under a point in the view, and the character it is on.
    private func _link(at point: NSPoint) -> (link: Any, index: Int)? {
        guard let layoutManager, let container = textContainer, _storage.length > 0 else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: container)
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.contains(local), let link = _storage.attribute(.link, at: glyph, effectiveRange: nil) else { return nil }
        return (link, glyph)
    }

    // MARK: The pointer

    func _addTextCursorRects() {
        guard isSelectable else { return }
        let visible = visibleRect
        addCursorRect(visible, cursor: .iBeam)
        guard let layoutManager, let container = textContainer, _storage.length > 0 else { return }
        let cursor = linkTextAttributes?[.cursor] as? NSCursor ?? .pointingHand
        let origin = textContainerOrigin
        // The links on the lines that show.
        let shown = layoutManager.glyphRange(forBoundingRect: visible.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        guard shown.length > 0, let laidOut = layoutManager._layout(for: shown) else { return }
        _storage.enumerateAttribute(.link, in: shown, options: []) { value, range, _ in
            guard value != nil else { return }
            for rect in layoutManager._glyphRects(range, in: laidOut, wholeEmptyLines: false) {
                let shown = rect.offsetBy(dx: origin.x, dy: origin.y).intersection(visible)
                if !shown.isEmpty { addCursorRect(shown, cursor: cursor) }
            }
        }
    }

    // MARK: Keys

    /// Command-C copies and Command-A selects all, for the first responder.
    func _performTextKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isSelectable, window?.firstResponder === self,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "c":
            guard selectedRanges.contains(where: { $0.rangeValue.length > 0 }) else { return false }
            copy(nil)
            return true
        case "a":
            selectAll(nil)
            return true
        default:
            return false
        }
    }

    /// Moves the insertion point to the line above or below, as near as it
    /// can to where it was across; extending moves the selection's end.
    func _moveByLine(down: Bool, extending: Bool) {
        guard let layoutManager, let container = textContainer else { return }
        let length = _storage.length
        let range = selectedRange()
        let caret = down ? NSMaxRange(range) : range.location
        guard length > 0 else { return }
        let glyph = min(caret, length - 1)
        // The lines above and below laid out first, which can move this one.
        let around = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        layoutManager.ensureLayout(forBoundingRect: around.insetBy(dx: 0, dy: -max(1, around.height)), in: container)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = _verticalMoveX ?? layoutManager._insertionPointX(at: caret)
        var target: Int
        if !down, line.minY <= 0 {
            target = 0
        } else {
            let y = down ? line.maxY + 0.5 : line.minY - 0.5
            var fraction: CGFloat = 0
            target = layoutManager.characterIndex(for: NSPoint(x: x, y: y), in: container,
                                                  fractionOfDistanceBetweenInsertionPoints: &fraction)
            if target < length, fraction > 0.5 { target = NSMaxRange((_storage.string as NSString).rangeOfComposedCharacterSequence(at: target)) }
            if down, target <= caret, layoutManager.lineFragmentRect(forGlyphAt: min(target, length - 1), effectiveRange: nil).maxY <= line.maxY {
                target = length
            }
        }
        if extending {
            let anchor = down ? range.location : NSMaxRange(range)
            setSelectedRange(NSRange(location: min(anchor, target), length: abs(target - anchor)))
        } else {
            setSelectedRange(NSRange(location: target, length: 0))
        }
        _verticalMoveX = x
    }

    /// Moves the insertion point to the end of the word after it, or the
    /// start of the word before it.
    func _moveByWord(forward: Bool) {
        let text = _storage.string as NSString
        let range = selectedRange()
        var index = forward ? NSMaxRange(range) : range.location
        func isWord(_ at: Int) -> Bool { NSAttributedString._isWordCharacter(text, at) }
        if forward {
            while index < text.length, !isWord(index) { index += 1 }
            while index < text.length, isWord(index) { index += 1 }
        } else {
            while index > 0, !isWord(index - 1) { index -= 1 }
            while index > 0, isWord(index - 1) { index -= 1 }
        }
        setSelectedRange(NSRange(location: index, length: 0))
    }

    /// Scrolls the scroll view the view is in the least that shows the range.
    func _scrollTextRangeToVisible(_ range: NSRange) {
        guard let layoutManager, let container = textContainer, let clip = _enclosingClip else { return }
        let origin = textContainerOrigin
        let glyphs = layoutManager.boundingRect(forGlyphRange: range, in: container)
        // Laid out only now, the range can make the text another height.
        _textDidChangeSize()
        let rect = clip.convert(glyphs.offsetBy(dx: origin.x, dy: origin.y), from: self)
        let visible = clip.bounds
        var target = visible.origin
        if rect.minX < visible.minX { target.x = rect.minX } else if rect.maxX > visible.maxX { target.x = rect.maxX - visible.width }
        if rect.minY < visible.minY { target.y = rect.minY } else if rect.maxY > visible.maxY { target.y = rect.maxY - visible.height }
        guard target != visible.origin else { return }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: visible.size)).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    // MARK: Scrolling by pages and to the ends

    /// The clip view the view scrolls in.
    var _enclosingClip: NSClipView? {
        var ancestor = superview
        while let view = ancestor, !(view is NSClipView) { ancestor = view.superview }
        return ancestor as? NSClipView
    }

    /// What of the view its clip view shows, in the view's coordinates.
    private func _shownRect(in clip: NSClipView) -> NSRect { convert(clip.bounds, from: clip) }

    /// A page: what the clip view shows, less the scroll view's page scroll,
    /// the part of the page before that stays in view.
    private func _pageHeight(in clip: NSClipView) -> CGFloat {
        let shown = _shownRect(in: clip).height
        return max(shown / 2, shown - (clip.enclosingScrollView?.pageScroll ?? 0))
    }

    /// Scrolls the clip view so that the view shows from `y` down, or as far
    /// down as it goes. What shows there is laid out first, and the view
    /// resized with it: a layout manager that lays out only what it is asked
    /// about estimates the height of the rest.
    func _scrollText(toY y: CGFloat) {
        guard let clip = _enclosingClip else { return }
        func target() -> NSRect {
            let shown = _shownRect(in: clip)
            let top = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - shown.height))
            return NSRect(x: shown.minX, y: top, width: shown.width, height: shown.height)
        }
        if let layoutManager, let container = textContainer {
            let origin = textContainerOrigin
            _textDidChangeSize()
            for _ in 0..<8 {
                let height = frame.height
                layoutManager.ensureLayout(forBoundingRect: target().offsetBy(dx: -origin.x, dy: -origin.y), in: container)
                _textDidChangeSize()
                if frame.height == height { break }
            }
        }
        let shown = clip.convert(target(), from: self)
        let visible = clip.bounds
        clip.scroll(to: clip.constrainBoundsRect(NSRect(x: visible.minX, y: shown.minY, width: visible.width,
                                                        height: visible.height)).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Scrolls the text a page, leaving the selection where it is.
    func _scrollByPage(down: Bool) {
        guard let clip = _enclosingClip else { return }
        let shown = _shownRect(in: clip), page = _pageHeight(in: clip)
        _scrollText(toY: down ? shown.minY + page : shown.minY - page)
    }

    /// Moves the insertion point a page, to where it shows after the text
    /// scrolls a page: as far across as it was, and as far down what shows.
    /// Where the text scrolls no further, it goes to the start or the end.
    func _moveByPage(down: Bool) {
        guard let layoutManager, let container = textContainer, let clip = _enclosingClip else { return }
        let length = _storage.length
        let caret = down ? NSMaxRange(selectedRange()) : selectedRange().location
        let origin = textContainerOrigin
        let before = _shownRect(in: clip)
        var x: CGFloat = 0, offset: CGFloat = 0
        if length > 0 {
            let line = layoutManager.lineFragmentRect(forGlyphAt: min(caret, length - 1), effectiveRange: nil)
            x = _verticalMoveX ?? layoutManager._insertionPointX(at: caret)
            offset = line.midY + origin.y - before.minY
        }
        _scrollByPage(down: down)
        let after = _shownRect(in: clip)
        var target: Int
        if after.minY == before.minY {
            target = down ? length : 0
        } else {
            var fraction: CGFloat = 0
            target = layoutManager.characterIndex(for: NSPoint(x: x, y: after.minY + offset - origin.y), in: container,
                                                  fractionOfDistanceBetweenInsertionPoints: &fraction)
            if target < length, fraction > 0.5 {
                target = NSMaxRange((_storage.string as NSString).rangeOfComposedCharacterSequence(at: target))
            }
        }
        setSelectedRange(NSRange(location: target, length: 0))
        _verticalMoveX = x
    }

    // MARK: The context menu

    /// Cut, Copy and Paste; Spelling and Grammar; Substitutions.
    static func _standardTextMenu() -> NSMenu {
        func item(_ title: String, _ action: String) -> NSMenuItem {
            NSMenuItem(title: title, action: Selector(action), keyEquivalent: "")
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            for item in items { menu.addItem(item) }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            return holder
        }
        let menu = NSMenu(title: "Text")
        menu.addItem(item("Cut", "cut:"))
        menu.addItem(item("Copy", "copy:"))
        menu.addItem(item("Paste", "paste:"))
        menu.addItem(.separator())
        menu.addItem(submenu("Spelling and Grammar", [
            item("Show Spelling and Grammar", "showGuessPanel:"),
            item("Check Document Now", "checkSpelling:"),
            .separator(),
            item("Check Spelling While Typing", "toggleContinuousSpellChecking:"),
            item("Check Grammar With Spelling", "toggleGrammarChecking:"),
            item("Correct Spelling Automatically", "toggleAutomaticSpellingCorrection:"),
        ]))
        menu.addItem(submenu("Substitutions", [
            item("Show Substitutions", "orderFrontSubstitutionsPanel:"),
            .separator(),
            item("Smart Copy/Paste", "toggleSmartInsertDelete:"),
            item("Smart Quotes", "toggleAutomaticQuoteSubstitution:"),
            item("Smart Dashes", "toggleAutomaticDashSubstitution:"),
            item("Smart Links", "toggleAutomaticLinkDetection:"),
            item("Data Detectors", "toggleAutomaticDataDetection:"),
            item("Text Replacement", "toggleAutomaticTextReplacement:"),
        ]))
        return menu
    }
}

extension NSAttributedString {
    /// Whether the character at an index is part of a word: a letter, a
    /// digit, a mark, an underscore, or an apostrophe between two of those.
    static func _isWordCharacter(_ text: NSString, _ index: Int) -> Bool {
        guard index >= 0, index < text.length else { return false }
        let unit = text.character(at: index)
        if UTF16.isLeadSurrogate(unit) || UTF16.isTrailSurrogate(unit) { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        if scalar == "_" || CharacterSet.alphanumerics.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) {
            return true
        }
        if scalar == "'" || scalar == "\u{2019}" {
            return index > 0 && index + 1 < text.length && _isWordCharacter(text, index - 1) && _isWordCharacter(text, index + 1)
        }
        return false
    }

    /// The word a double click at an index selects: the run of word
    /// characters there, or of white space, or the one other character.
    public func doubleClick(at location: Int) -> NSRange {
        let text = string as NSString
        guard location >= 0, location < text.length else { return NSRange(location: min(max(0, location), text.length), length: 0) }
        let isWord = NSAttributedString._isWordCharacter(text, location)
        func isSpace(_ index: Int) -> Bool {
            let unit = text.character(at: index)
            return unit == 0x20 || unit == 0x09 || unit == 0xA0 || unit == 0x3000
        }
        if !isWord, !isSpace(location) { return text.rangeOfComposedCharacterSequence(at: location) }
        let same: (Int) -> Bool = isWord ? { NSAttributedString._isWordCharacter(text, $0) } : isSpace
        var start = location, end = location + 1
        while start > 0, same(start - 1) { start -= 1 }
        while end < text.length, same(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }
}
