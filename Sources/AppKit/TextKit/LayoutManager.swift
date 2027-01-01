import ShimSupport
import WSUPlatform

/// Lays out the glyphs of a text storage in text containers, and draws them.
///
/// The text is laid out in the first container, as TextLayoutEngine.swift
/// describes, when something asks about it after a change: an edit of the
/// storage, or a change of the container's size or padding, or of the width
/// of a text view it tracks. A glyph is a UTF-16 unit of the text, so glyph
/// and character ranges and indexes are the same.
///
/// Text that runs from right to left shows where the Unicode Bidirectional
/// Algorithm puts it (`getGlyphs(in:glyphs:properties:characterIndexes:bidiLevels:)`
/// gives its levels), so the glyphs of a range can show in several places on
/// a line: wherever rectangles are asked for or filled, each is one of them.
///
/// The container of a text view that shows the platform's editor has the
/// editor's lines instead (`usedRect(for:)`, the line fragment rectangles):
/// the editor holds and lays out that text itself.
///
/// Drawing goes to the current graphics context: block backgrounds and
/// borders through each block's `drawBackground(withFrame:in:characterRange:layoutManager:)`,
/// background colours (the text's, or temporary ones in their place) and a
/// text view's selection through `fillBackgroundRectArray(_:count:forCharacterRange:color:)`,
/// and the glyphs as string drawing, a stretch between tabs at a time (or, in
/// text that runs from right to left, a stretch in one direction), each at
/// its place on its line.
open class NSLayoutManager: NSObject {
    public override init() { super.init() }

    weak var _textStorage: NSTextStorage?
    private var _textContainers: [NSTextContainer] = []

    open var textStorage: NSTextStorage? { _textStorage }
    open var textContainers: [NSTextContainer] { _textContainers }

    open func addTextContainer(_ container: NSTextContainer) {
        insertTextContainer(container, at: _textContainers.count)
    }

    open func insertTextContainer(_ container: NSTextContainer, at index: Int) {
        container._layoutManager?._textContainers.removeAll { $0 === container }
        _textContainers.insert(container, at: min(index, _textContainers.count))
        container._layoutManager = self
        _invalidateLayout()
    }

    open func removeTextContainer(at index: Int) {
        let container = _textContainers.remove(at: index)
        container._layoutManager = nil
        _invalidateLayout()
    }

    /// The container's size or padding changed: the text is laid out again.
    open func textContainerChangedGeometry(_ container: NSTextContainer) {
        if container === _textContainers.first { _invalidateLayout() }
    }

    /// The text is laid out a piece at a time, as far as something asks
    /// about it (NonContiguousLayout.swift), rather than all of it at once.
    open var allowsNonContiguousLayout: Bool = false {
        didSet { if allowsNonContiguousLayout != oldValue { _invalidateLayout() } }
    }

    open var usesFontLeading: Bool = true
    open var showsInvisibleCharacters: Bool = false
    open var showsControlCharacters: Bool = false
    open var backgroundLayoutEnabled: Bool = true

    open var numberOfGlyphs: Int { _textStorage?.length ?? 0 }

    /// The text view of the first container.
    @preconcurrency @MainActor open var firstTextView: NSTextView? { _textContainers.first?.textView }

    // MARK: Layout

    private var _laidOut: _NSLaidOutText?
    private var _laidOutWidth: CGFloat = 0
    private var _laidOutPadding: CGFloat = 0
    /// Column widths worked out during a layout, by table.
    private var _columnWidthCache: [ObjectIdentifier: (width: CGFloat, widths: [CGFloat])] = [:]

    /// The text view drawing through the layout manager now, whose selection
    /// it draws.
    weak var _drawingTextView: NSTextView?

    /// The width the first container lays text out in: its own, or its text
    /// view's less the inset when it tracks it; infinite for a container as
    /// wide as can be.
    func _layoutWidth(of container: NSTextContainer) -> CGFloat {
        var width = container.size.width
        if container.widthTracksTextView, container._textView != nil, let tracked: CGFloat = _onMain({
            container.textView.map { $0.bounds.width - 2 * $0.textContainerInset.width }
        }) {
            width = tracked
        }
        return width < CGFloat.greatestFiniteMagnitude / 2 ? max(0, width) : .infinity
    }

    /// The layout of the text as it is now in the first container, if it
    /// has been laid out since it changed.
    private var _currentLayout: _NSLaidOutText? {
        guard let container = _textContainers.first, let storage = _textStorage, let laidOut = _laidOut,
              _laidOutWidth == _layoutWidth(of: container), _laidOutPadding == container.lineFragmentPadding,
              laidOut.paragraphs.last.map({ NSMaxRange($0.range) }) ?? 0 == storage.length else { return nil }
        return laidOut
    }

    /// The whole text laid out in the first container, laid out now if it
    /// is not.
    func _layout() -> _NSLaidOutText? {
        if let pieces = _currentPieces() { return _laidOut(pieces, pieces.all) }
        guard let container = _textContainers.first, let storage = _textStorage else { return nil }
        if let laidOut = _currentLayout { return laidOut }
        let width = _layoutWidth(of: container), padding = container.lineFragmentPadding
        _columnWidthCache = [:]
        var builder = _NSTextLayoutBuilder(storage: storage, container: container, width: width, padding: padding,
                                           defaultFont: NSLayoutManager._defaultFont)
        let laidOut = builder.build()
        _laidOut = laidOut
        _laidOutWidth = width
        _laidOutPadding = padding
        return laidOut
    }

    /// The text laid out as far as it holds the glyphs of a range (with an
    /// empty range, the glyph at its location, or the end of the text): all
    /// of it, or with non-contiguous layout the pieces laid out so far.
    func _layout(for glyphs: NSRange) -> _NSLaidOutText? {
        guard let pieces = _currentPieces() else { return _layout() }
        return _laidOut(pieces, pieces.pieces(holding: _clamped(glyphs)))
    }

    /// The text laid out as far as it holds the lines a rectangle of the
    /// container touches, as `_layout(for:)` is.
    func _layout(in rect: NSRect) -> _NSLaidOutText? {
        guard let pieces = _currentPieces() else { return _layout() }
        if pieces.layOut(overlapping: rect).moved { _textHeightChanged() }
        return pieces.assembled
    }

    private func _laidOut(_ pieces: _NSNonContiguousLayout, _ indices: ClosedRange<Int>) -> _NSLaidOutText {
        if pieces.layOut(indices).moved { _textHeightChanged() }
        return pieces.assembled
    }

    /// The text in pieces, as it is now, for a layout manager that allows
    /// non-contiguous layout.
    private var _pieces: _NSNonContiguousLayout?

    private func _currentPieces() -> _NSNonContiguousLayout? {
        guard allowsNonContiguousLayout, let container = _textContainers.first, let storage = _textStorage else { return nil }
        let width = _layoutWidth(of: container), padding = container.lineFragmentPadding
        if let pieces = _pieces, pieces.storage === storage, pieces.container === container, pieces.width == width,
           pieces.padding == padding, pieces.length == storage.length {
            return pieces
        }
        _columnWidthCache = [:]
        let pieces = _NSNonContiguousLayout(storage: storage, container: container, width: width, padding: padding,
                                            defaultFont: NSLayoutManager._defaultFont)
        _pieces = pieces
        return pieces
    }

    /// Pieces laid out changed the text's height, and moved the pieces
    /// after them: at the end of the turn, the text views that lay out their
    /// text resize with it and draw again.
    private func _textHeightChanged() {
        let manager = _UncheckedBox(self)
        let schedule: @Sendable () -> Void = {
            MainActor.assumeIsolated {
                guard !manager.value._textViewsFollowSoon else { return }
                manager.value._textViewsFollowSoon = true
                Platform.current.post {
                    let layoutManager = manager.value
                    layoutManager._textViewsFollowSoon = false
                    for container in layoutManager.textContainers {
                        guard let view = container.textView, view.textContainer === container, view._laysOutText else { continue }
                        view._textDidChangeSize()
                        if view._drawsText { view.needsDisplay = true }
                    }
                }
            }
        }
        if Thread.isMainThread { schedule() } else { DispatchQueue.main.async(execute: schedule) }
    }

    private var _textViewsFollowSoon = false

    /// AppKit's font for text with none, Helvetica 12, for which the system
    /// font stands in.
    static var _defaultFont: NSFont { .systemFont(ofSize: 12) }

    /// Forgets the layout, and has the text views that draw it draw again.
    func _invalidateLayout() {
        _laidOut = nil
        _pieces = nil
        _textViewsNeedDisplay()
    }

    private func _textViewsNeedDisplay() {
        let containers = _UncheckedBox(_textContainers)
        let mark: @Sendable () -> Void = {
            MainActor.assumeIsolated {
                for container in containers.value {
                    guard let view = container.textView, view.textContainer === container, view._drawsText else { continue }
                    view.needsDisplay = true
                    view.window?.invalidateCursorRects(for: view)
                }
            }
        }
        if Thread.isMainThread { mark() } else { DispatchQueue.main.async(execute: mark) }
    }

    /// The first character that is not laid out. Without non-contiguous
    /// layout the text is laid out whole, so this is its end once it is laid
    /// out, and 0 until then; with it, the start of the first piece not
    /// laid out.
    open func firstUnlaidCharacterIndex() -> Int {
        if let pieces = _currentPieces() { return pieces.firstUnlaidCharacterIndex }
        return _currentLayout == nil ? 0 : numberOfGlyphs
    }
    open func firstUnlaidGlyphIndex() -> Int { firstUnlaidCharacterIndex() }

    open func ensureLayout(for container: NSTextContainer) { _ = _layout() }
    open func ensureLayout(forCharacterRange charRange: NSRange) { _ = _layout(for: charRange) }
    open func ensureLayout(forGlyphRange glyphRange: NSRange) { _ = _layout(for: glyphRange) }
    open func ensureLayout(forBoundingRect bounds: NSRect, in container: NSTextContainer) { _ = _layout(in: bounds) }

    /// The whole text is laid out again when next asked about.
    open func invalidateLayout(forCharacterRange charRange: NSRange, actualCharacterRange actualCharRange: NSRangePointer?) {
        actualCharRange?.pointee = _clamped(charRange)
        _invalidateLayout()
    }

    open func invalidateDisplay(forCharacterRange charRange: NSRange) { _textViewsNeedDisplay() }
    open func invalidateDisplay(forGlyphRange glyphRange: NSRange) { _textViewsNeedDisplay() }

    /// The text storage was edited: the text is laid out again, and the
    /// temporary attributes of characters that were replaced go with them.
    open func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorage.EditActions,
                             range newCharRange: NSRange, changeInLength delta: Int,
                             invalidatedRange invalidatedCharRange: NSRange) {
        if editMask.contains(.editedCharacters), newCharRange.location != NSNotFound {
            let old = NSRange(location: newCharRange.location, length: newCharRange.length - delta)
            // The store as it was, before the edit made the text's length differ.
            if old.length >= 0, NSMaxRange(old) <= _temporaryStore.length {
                _temporaryStore.replaceCharacters(in: old, with: String(repeating: " ", count: newCharRange.length))
                _temporaryStore.setAttributes([:], range: NSRange(location: old.location, length: newCharRange.length))
            }
        }
        _invalidateLayout()
        _textViewsStorageWasEdited()
    }

    /// The text views of the containers show the edited text, whoever
    /// edited the storage (`NSTextView._storageWasEdited()`).
    private func _textViewsStorageWasEdited() {
        let containers = _UncheckedBox(_textContainers)
        let tell: @Sendable () -> Void = {
            MainActor.assumeIsolated {
                for container in containers.value {
                    guard let view = container.textView, view.textContainer === container else { continue }
                    view._storageWasEdited()
                }
            }
        }
        if Thread.isMainThread { tell() } else { DispatchQueue.main.async(execute: tell) }
    }

    // MARK: Glyphs and characters

    open func glyphRange(for container: NSTextContainer) -> NSRange {
        container === _textContainers.first ? NSRange(location: 0, length: numberOfGlyphs) : NSRange(location: 0, length: 0)
    }

    open func glyphRange(forCharacterRange charRange: NSRange, actualCharacterRange actualCharRange: NSRangePointer?) -> NSRange {
        let range = _clamped(charRange)
        actualCharRange?.pointee = range
        return range
    }

    open func characterRange(forGlyphRange glyphRange: NSRange, actualGlyphRange: NSRangePointer?) -> NSRange {
        let range = _clamped(glyphRange)
        actualGlyphRange?.pointee = range
        return range
    }

    open func characterIndexForGlyph(at glyphIndex: Int) -> Int { min(max(0, glyphIndex), numberOfGlyphs) }
    open func glyphIndexForCharacter(at charIndex: Int) -> Int { min(max(0, charIndex), numberOfGlyphs) }
    open func isValidGlyphIndex(_ glyphIndex: Int) -> Bool { glyphIndex >= 0 && glyphIndex < numberOfGlyphs }

    /// What a glyph is besides one that shows a character.
    public struct GlyphProperty: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// A glyph that is not there: neither shown nor given any room.
        public static let null = GlyphProperty(rawValue: 1 << 0)
        /// A glyph of a control character, such as a tab or a line break.
        public static let controlCharacter = GlyphProperty(rawValue: 1 << 1)
        /// A glyph that can be made wider or narrower, such as a space's.
        public static let elastic = GlyphProperty(rawValue: 1 << 2)
        /// A glyph that combines with the one before it, such as an accent's.
        public static let nonBaseCharacter = GlyphProperty(rawValue: 1 << 3)
    }

    /// Fills buffers, each as long as the range, with what is known of its
    /// glyphs, and returns how many there are. A buffer that is not wanted
    /// is nil.
    ///
    /// A glyph's code is the one its character has in its font by itself: 0
    /// where the font has none and another font shows it, and for the second
    /// half of a surrogate pair, a null glyph. The bidirectional levels are
    /// those of the Unicode Bidirectional Algorithm on the lines as they are
    /// laid out: even for glyphs that run to the right, odd for those that
    /// run to the left, and 0 only in a paragraph that runs to the right.
    @discardableResult
    open func getGlyphs(in glyphRange: NSRange, glyphs glyphBuffer: UnsafeMutablePointer<CGGlyph>?,
                        properties props: UnsafeMutablePointer<NSLayoutManager.GlyphProperty>?,
                        characterIndexes charIndexBuffer: UnsafeMutablePointer<Int>?,
                        bidiLevels bidiLevelBuffer: UnsafeMutablePointer<UInt8>?) -> Int {
        let range = _clamped(glyphRange)
        guard range.length > 0, let storage = _textStorage else { return 0 }
        if let charIndexBuffer { for index in 0..<range.length { charIndexBuffer[index] = range.location + index } }
        if glyphBuffer != nil || props != nil {
            let units = Array((storage.string as NSString).substring(with: range).utf16)
            if let props { for index in units.indices { props[index] = NSLayoutManager._property(of: index, in: units) } }
            if let glyphBuffer {
                storage.enumerateAttribute(.font, in: range, options: []) { font, fontRange, _ in
                    let start = fontRange.location - range.location
                    let glyphs = CGContext.nominalGlyphs(Array(units[start..<(start + fontRange.length)]),
                                                         font: (font as? NSFont ?? NSLayoutManager._defaultFont).cgTextFont)
                    for (index, glyph) in glyphs.enumerated() { glyphBuffer[start + index] = glyph }
                }
            }
        }
        if let bidiLevelBuffer, let laidOut = _layout(for: range), let first = laidOut.fragmentIndex(containing: range.location) {
            for fragment in laidOut.fragments[first...] {
                let shown = NSIntersectionRange(fragment.range, range)
                guard shown.length > 0 else { break }
                let paragraph = laidOut.paragraphs[fragment.paragraph]
                for glyph in shown.location..<NSMaxRange(shown) {
                    bidiLevelBuffer[glyph - range.location] = paragraph.text.bidiLevel(at: glyph - paragraph.range.location)
                }
            }
        }
        return range.length
    }

    private static func _property(of index: Int, in units: [UInt16]) -> GlyphProperty {
        guard let scalar = Unicode.Scalar(units[index]) else { return UTF16.isTrailSurrogate(units[index]) ? .null : [] }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return .controlCharacter
        case .spaceSeparator: return .elastic
        case .nonspacingMark, .enclosingMark: return .nonBaseCharacter
        default: return []
        }
    }

    open func textContainer(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?) -> NSTextContainer? {
        guard let container = _textContainers.first, isValidGlyphIndex(glyphIndex) else { return nil }
        effectiveGlyphRange?.pointee = NSRange(location: 0, length: numberOfGlyphs)
        return container
    }

    func _clamped(_ range: NSRange) -> NSRange {
        let length = numberOfGlyphs
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }

    // MARK: Line fragments

    /// The editor that lays out a container's text, when its text view
    /// shows one.
    private func _editor(of container: NSTextContainer) -> (any PlatformField)? {
        guard container._textView != nil else { return nil }
        return _onMain {
            guard let textView = container.textView, textView.textContainer === container else { return nil }
            return textView._ownEditor
        }
    }

    /// The rectangle the text takes in the container: its lines' used
    /// rectangles and its blocks' bounds. The extra line fragment after a
    /// final line break is not part of it. For the container of a text view
    /// that shows the platform's editor: as high as the editor's text, as
    /// wide as the text's longest line with the padding at each end.
    open func usedRect(for container: NSTextContainer) -> NSRect {
        guard container === _textContainers.first, let storage = _textStorage else { return .zero }
        let hasEditor: Bool = container._textView != nil && _onMain {
            guard let textView = container.textView, textView.textContainer === container else { return false }
            return textView._editorField != nil
        }
        guard hasEditor else { return _layout(for: NSRange(location: numberOfGlyphs, length: 0))?.usedRect ?? .zero }
        let padding = container.lineFragmentPadding
        let width = _lineWidth(in: container)
        let measured = _NSTextLayout(_uncoloured(storage)).size(proposed: CGSize(width: width, height: .infinity))
        let editorHeight: CGFloat? = _onMain {
            guard let textView = container.textView, textView.textContainer === container,
                  let editor = textView._editorField else { return nil }
            return CGFloat(editor.contentHeight(forWidth: Double(width.isFinite ? width : .greatestFiniteMagnitude)))
        }
        return NSRect(x: 0, y: 0, width: measured.width + 2 * padding, height: editorHeight ?? measured.height)
    }

    /// The width lines wrap at in a text view's editor: the container's,
    /// or its text view's when it tracks it, less the padding; unlimited for
    /// a container that is.
    func _lineWidth(in container: NSTextContainer) -> CGFloat {
        let width = _layoutWidth(of: container)
        return width.isFinite ? max(0, width - 2 * container.lineFragmentPadding) : .infinity
    }

    private func _uncoloured(_ text: NSAttributedString) -> NSAttributedString {
        let uncoloured = NSMutableAttributedString(attributedString: text)
        uncoloured.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: uncoloured.length))
        return uncoloured
    }

    private func _fragment(at glyphIndex: Int) -> (_NSLaidOutText, Int)? {
        guard let laidOut = _layout(for: NSRange(location: glyphIndex, length: 0)),
              let index = laidOut.fragmentIndex(containing: glyphIndex) else { return nil }
        return (laidOut, index)
    }

    /// The line fragment rectangle of a glyph's line, across its container
    /// or text block, with the spacing above and below the line.
    open func lineFragmentRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?) -> NSRect {
        guard let container = _textContainers.first else { return .zero }
        if _editor(of: container) != nil {
            let used = lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: effectiveGlyphRange)
            let width = container.size.width < CGFloat.greatestFiniteMagnitude / 2
                ? container.size.width
                : used.maxX + container.lineFragmentPadding
            return NSRect(x: 0, y: used.minY, width: width, height: used.height)
        }
        guard let (laidOut, index) = _fragment(at: glyphIndex) else { return .zero }
        effectiveGlyphRange?.pointee = laidOut.fragments[index].range
        return laidOut.fragments[index].rect
    }

    open func lineFragmentRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?,
                               withoutAdditionalLayout flag: Bool) -> NSRect {
        lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: effectiveGlyphRange)
    }

    /// The part of a glyph's line fragment its text takes, with the padding
    /// at each end, as high as the line and its line spacing. For the
    /// container of a text view that shows the platform's editor, the
    /// editor's own line (`PlatformField.lineRect`), moved right by the
    /// padding; the editor does not say where a line starts and ends, so
    /// the effective range is the glyph alone.
    open func lineFragmentUsedRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?) -> NSRect {
        guard let container = _textContainers.first, let storage = _textStorage, storage.length > 0 else { return .zero }
        if let editor = _editor(of: container) {
            let index = min(max(0, glyphIndex), storage.length - 1)
            effectiveGlyphRange?.pointee = NSRange(location: index, length: 1)
            let line = _onMain { editor.lineRect(containing: index) }
            return NSRect(x: line.minX + container.lineFragmentPadding, y: line.minY, width: line.width, height: line.height)
        }
        guard let (laidOut, index) = _fragment(at: glyphIndex) else { return .zero }
        effectiveGlyphRange?.pointee = laidOut.fragments[index].range
        return laidOut.fragments[index].usedRect
    }

    open func lineFragmentUsedRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?,
                                   withoutAdditionalLayout flag: Bool) -> NSRect {
        lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: effectiveGlyphRange)
    }

    /// Calls `block` with each line fragment that holds glyphs of the
    /// range, in order: its rectangle, its used rectangle, its container and
    /// its glyphs. Setting the last argument's value stops it.
    open func enumerateLineFragments(forGlyphRange glyphRange: NSRange,
                                     using block: (NSRect, NSRect, NSTextContainer, NSRange, UnsafeMutablePointer<ObjCBool>)
                                         -> Void) {
        guard let container = _textContainers.first, let laidOut = _layout(for: glyphRange) else { return }
        let range = _clamped(glyphRange)
        guard let first = laidOut.fragmentIndex(containing: range.location) else { return }
        var stop = ObjCBool(false)
        for (offset, fragment) in laidOut.fragments[first...].enumerated() {
            if offset > 0, fragment.range.location >= NSMaxRange(range) { break }
            block(fragment.rect, fragment.usedRect, container, fragment.range, &stop)
            if stop.boolValue { break }
        }
    }

    /// Calls `block` with the rectangles a selection of the range takes on
    /// each line: where its glyphs show, and on to the end of the line
    /// fragment where it goes on to the next line.
    open func enumerateEnclosingRects(forGlyphRange glyphRange: NSRange, withinSelectedGlyphRange selectedRange: NSRange,
                                      in textContainer: NSTextContainer,
                                      using block: (NSRect, UnsafeMutablePointer<ObjCBool>) -> Void) {
        guard textContainer === _textContainers.first, let laidOut = _layout(for: glyphRange) else { return }
        var stop = ObjCBool(false)
        for rect in _selectionRects(_clamped(glyphRange), in: laidOut) {
            block(rect, &stop)
            if stop.boolValue { break }
        }
    }

    /// The rectangles that enclose the glyphs of a range on each line, as
    /// high as its fragment. Within a selection they are the rectangles that
    /// show it, which go on to the end of the line fragment where the
    /// selection goes on to the next line; `NSNotFound` as the selection's
    /// location is for none. The array is the layout manager's own, and
    /// holds until this or `rectArray(forGlyphRange:…)` is called again.
    open func rectArray(forCharacterRange charRange: NSRange, withinSelectedCharacterRange selCharRange: NSRange,
                        in container: NSTextContainer, rectCount: UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<NSRect>? {
        func glyphs(_ range: NSRange) -> NSRange {
            range.location == NSNotFound ? range : glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        }
        return rectArray(forGlyphRange: glyphs(charRange), withinSelectedGlyphRange: glyphs(selCharRange), in: container,
                         rectCount: rectCount)
    }

    /// `rectArray(forCharacterRange:withinSelectedCharacterRange:in:rectCount:)`
    /// of a range of glyphs.
    open func rectArray(forGlyphRange glyphRange: NSRange, withinSelectedGlyphRange selGlyphRange: NSRange,
                        in container: NSTextContainer, rectCount: UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<NSRect>? {
        rectCount.pointee = 0
        guard container === _textContainers.first, glyphRange.location != NSNotFound,
              let laidOut = _layout(for: glyphRange) else { return nil }
        let selection = selGlyphRange.location == NSNotFound ? nil : _clamped(selGlyphRange)
        let range = _clamped(glyphRange)
        var rects: [NSRect] = []
        if range.length > 0, let first = laidOut.fragmentIndex(containing: range.location) {
            for fragment in laidOut.fragments[first...] {
                if fragment.range.location >= NSMaxRange(range) { break }
                rects += _enclosingRects(range, within: selection, on: fragment, laidOut)
            }
        }
        _rectArray = _RectArray(rects)
        rectCount.pointee = _rectArray.count
        return _rectArray.pointer
    }

    private var _rectArray = _RectArray([])

    /// Where a glyph is on its line: its left edge, across from the line
    /// fragment's, and the baseline, down from the fragment's top. The
    /// spaces that end a line of a paragraph that runs from right to left
    /// hang where its leftmost glyph is.
    open func location(forGlyphAt glyphIndex: Int) -> NSPoint {
        guard let (laidOut, index) = _fragment(at: glyphIndex) else { return .zero }
        let fragment = laidOut.fragments[index]
        return NSPoint(x: laidOut.glyphX(glyphIndex, in: fragment) - fragment.rect.minX, y: fragment.baseline)
    }

    /// The x of the insertion point before a character, in the container.
    func _insertionPointX(at charIndex: Int) -> CGFloat {
        guard let (laidOut, index) = _fragment(at: charIndex) else { return 0 }
        return laidOut.caretX(charIndex, in: laidOut.fragments[index])
    }

    /// The empty line after a final line break, or of empty text; zero when
    /// there is none.
    open var extraLineFragmentRect: NSRect { _layoutOfEnd()?.extraFragment?.rect ?? .zero }
    open var extraLineFragmentUsedRect: NSRect { _layoutOfEnd()?.extraFragment?.usedRect ?? .zero }
    open var extraLineFragmentTextContainer: NSTextContainer? {
        _layoutOfEnd()?.extraFragment == nil ? nil : _textContainers.first
    }

    private func _layoutOfEnd() -> _NSLaidOutText? { _layout(for: NSRange(location: numberOfGlyphs, length: 0)) }

    /// The rectangle around the glyphs of a range: on each of their lines,
    /// from the leftmost one's left edge to the rightmost one's right edge,
    /// as high as the line.
    open func boundingRect(forGlyphRange glyphRange: NSRange, in container: NSTextContainer) -> NSRect {
        guard container === _textContainers.first, let laidOut = _layout(for: glyphRange) else { return .zero }
        let range = _clamped(glyphRange)
        var result: NSRect?
        for rect in _glyphRects(range, in: laidOut, wholeEmptyLines: true) {
            result = result.map { $0.union(rect) } ?? rect
        }
        return result ?? .zero
    }

    /// The glyphs of the line fragments a rectangle touches.
    open func glyphRange(forBoundingRect bounds: NSRect, in container: NSTextContainer) -> NSRange {
        guard container === _textContainers.first, let laidOut = _layout(in: bounds) else { return NSRange(location: 0, length: 0) }
        let touched = laidOut.fragments.filter { $0.rect.intersects(bounds) || bounds.contains($0.rect.origin) }
        guard let first = touched.first, let last = touched.last else { return NSRange(location: 0, length: 0) }
        return NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
    }

    open func glyphRange(forBoundingRectWithoutAdditionalLayout bounds: NSRect, in container: NSTextContainer) -> NSRange {
        glyphRange(forBoundingRect: bounds, in: container)
    }

    /// The glyph nearest a point in the container, and how far the point is
    /// through it, from 0 at its leading edge to 1 at its trailing edge.
    open func glyphIndex(for point: NSPoint, in container: NSTextContainer,
                         fractionOfDistanceThroughGlyph partialFraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        let (index, fraction) = _character(at: point, in: container)
        partialFraction?.pointee = fraction
        return min(index, max(0, numberOfGlyphs - 1))
    }

    open func glyphIndex(for point: NSPoint, in container: NSTextContainer) -> Int {
        glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
    }

    /// The character nearest a point in the container, and how far the
    /// point is from the insertion point before it to the one after it.
    /// Past the end of a line that ends with a line break it is the line
    /// break; below the last line, the end of the text.
    open func characterIndex(for point: NSPoint, in container: NSTextContainer,
                             fractionOfDistanceBetweenInsertionPoints partialFraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        let (index, fraction) = _character(at: point, in: container)
        partialFraction?.pointee = fraction
        return index
    }

    private func _character(at point: NSPoint, in container: NSTextContainer) -> (Int, CGFloat) {
        guard container === _textContainers.first, let laidOut = _layout(in: NSRect(origin: point, size: .zero)),
              let index = laidOut.fragmentIndex(nearest: point) else { return (0, 0) }
        if let extra = laidOut.extraFragment, point.y >= extra.rect.minY { return (numberOfGlyphs, 0) }
        let fragment = laidOut.fragments[index]
        let paragraph = laidOut.paragraphs[fragment.paragraph]
        let (position, fraction) = paragraph.text.character(atX: point.x - paragraph.left, line: fragment.line)
        return (paragraph.range.location + position, fraction)
    }

    /// The height of a line of a font, as the text is laid out.
    open func defaultLineHeight(for theFont: NSFont) -> CGFloat {
        _NSTextLayoutBuilder.lineBox(theFont).height
    }

    /// The baseline's distance below the top of a line of a font.
    open func defaultBaselineOffset(for theFont: NSFont) -> CGFloat {
        _NSTextLayoutBuilder.lineBox(theFont).baseline
    }

    /// Lines are wrapped, not truncated, so there is never a truncated range.
    open func truncatedGlyphRange(inLineFragmentForGlyphAt glyphIndex: Int) -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    // MARK: Text blocks

    private func _blockFrame(_ block: NSTextBlock, _ glyphRange: NSRange) -> _NSLaidOutText.Block? {
        _layout(for: glyphRange)?.blocks.first { frame in
            frame.block === block
                && (NSIntersectionRange(frame.range, glyphRange).length > 0 || NSLocationInRange(glyphRange.location, frame.range))
        }
    }

    /// Where the block's text was laid out, for the block around the glyphs.
    open func layoutRect(for block: NSTextBlock, glyphRange: NSRange) -> NSRect {
        _blockFrame(block, glyphRange)?.layoutRect ?? .zero
    }

    /// The block's whole rectangle, for the block around the glyphs.
    open func boundsRect(for block: NSTextBlock, glyphRange: NSRange) -> NSRect {
        _blockFrame(block, glyphRange)?.boundsRect ?? .zero
    }

    /// A table's last row, for the table around `location`.
    func _lastRow(of table: NSTextTable, at location: Int) -> Int? {
        if allowsNonContiguousLayout, let pieces = _pieces ?? _currentPieces() { return pieces.lastRow(of: table, at: location) }
        let id = ObjectIdentifier(table)
        return (_laidOut ?? _layout())?.lastRows.first { $0.table == id && NSLocationInRange(location, $0.range) }?.row
    }

    /// The widths of a table's columns when it is laid out `width` wide: as
    /// its algorithm says, from the cells' text and widths.
    func _columnWidths(of table: NSTextTable, width: CGFloat, textContainer: NSTextContainer, at location: Int) -> [CGFloat]? {
        guard let storage = _textStorage else { return nil }
        let id = ObjectIdentifier(table)
        if let known = _columnWidthCache[id], known.width == width { return known.widths }
        let range = storage.rangeOfTextTable(table, at: location)
        guard range.location != NSNotFound else { return nil }
        let padding = 2 * textContainer.lineFragmentPadding
        var cells: [(cell: NSTextTableBlock, natural: CGFloat, minimum: CGFloat)] = []
        for paragraph in storage._paragraphRanges where NSLocationInRange(paragraph.location, range) {
            guard let cell = storage._textBlocks(at: paragraph.location)
                .first(where: { ($0 as? NSTextTableBlock)?.table === table }) as? NSTextTableBlock else { continue }
            let style = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
                ?? .default
            let text = CGContext.layoutParagraph(_NSTextLayoutBuilder.runs(of: storage, paragraph, defaultFont: NSLayoutManager._defaultFont),
                                                 options: _NSTextLayoutBuilder.options(style, space: .infinity))
            let natural = text.lines.map { $0.x + $0.width }.max() ?? 0
            let minimum = text.minimumWidth() + max(style.headIndent, style.firstLineHeadIndent)
            if let index = cells.firstIndex(where: { $0.cell === cell }) {
                cells[index].natural = max(cells[index].natural, natural)
                cells[index].minimum = max(cells[index].minimum, minimum)
            } else {
                cells.append((cell, natural, minimum))
            }
        }
        let columns = max(table.numberOfColumns, cells.map { $0.cell.startingColumn + max(1, $0.cell.columnSpan) }.max() ?? 1)
        let share: CGFloat = table.collapsesBorders ? 0.5 : 1
        var natural = Array(repeating: CGFloat(0), count: columns)
        var minimum = natural
        var fixed = [CGFloat?](repeating: nil, count: columns)
        for (cell, cellNatural, cellMinimum) in cells where cell.columnSpan <= 1 && cell.startingColumn < columns {
            let column = max(0, cell.startingColumn)
            let insets = cell._inset(.minX, of: width, borderShare: share) + cell._inset(.maxX, of: width, borderShare: share)
            natural[column] = max(natural[column], cellNatural + padding + insets)
            minimum[column] = max(minimum[column], cellMinimum + padding + insets)
            if let given = cell._resolved(.width, of: width) { fixed[column] = max(fixed[column] ?? 0, given + insets) }
        }
        var widths: [CGFloat]
        if table.layoutAlgorithm == .fixedLayoutAlgorithm {
            let given = fixed.compactMap { $0 }.reduce(0, +)
            let open = fixed.filter { $0 == nil }.count
            let each = open > 0 ? max(0, width - given) / CGFloat(open) : 0
            widths = fixed.map { $0 ?? each }
        } else {
            for column in 0..<columns {
                if let given = fixed[column] { natural[column] = given; minimum[column] = given }
            }
            let totalNatural = natural.reduce(0, +), totalMinimum = minimum.reduce(0, +)
            let target = table._resolved(.width, of: width) != nil || !width.isFinite ? width : min(width, totalNatural)
            if !target.isFinite {
                widths = natural
            } else if totalNatural <= target {
                let extra = target - totalNatural
                widths = natural.map { totalNatural > 0 ? $0 + extra * $0 / totalNatural : target / CGFloat(columns) }
            } else if totalMinimum >= target {
                widths = minimum.map { $0 * target / max(totalMinimum, 1) }
            } else {
                let slack = totalNatural - totalMinimum
                widths = zip(minimum, natural).map { $0 + (target - totalMinimum) * ($1 - $0) / max(slack, 1) }
            }
        }
        _columnWidthCache[id] = (width, widths)
        return widths
    }

    // MARK: Temporary attributes
    //
    // Attributes that change how text is drawn, not how it is laid out,
    // kept apart from the text: they override the text's own colours and
    // decorations when drawn, and an edit of the characters they are on
    // removes them.

    private var _temporaryStore = NSMutableAttributedString(string: "")

    /// The temporary attributes, as long as the text.
    private var _temporary: NSMutableAttributedString {
        if _temporaryStore.length != numberOfGlyphs {
            _temporaryStore = NSMutableAttributedString(string: String(repeating: " ", count: numberOfGlyphs))
        }
        return _temporaryStore
    }

    open func setTemporaryAttributes(_ attrs: [NSAttributedString.Key: Any], forCharacterRange charRange: NSRange) {
        _temporary.setAttributes(attrs, range: _clamped(charRange))
        _textViewsNeedDisplay()
    }

    open func addTemporaryAttributes(_ attrs: [NSAttributedString.Key: Any], forCharacterRange charRange: NSRange) {
        _temporary.addAttributes(attrs, range: _clamped(charRange))
        _textViewsNeedDisplay()
    }

    open func addTemporaryAttribute(_ attrName: NSAttributedString.Key, value: Any, forCharacterRange charRange: NSRange) {
        _temporary.addAttribute(attrName, value: value, range: _clamped(charRange))
        _textViewsNeedDisplay()
    }

    open func removeTemporaryAttribute(_ attrName: NSAttributedString.Key, forCharacterRange charRange: NSRange) {
        _temporary.removeAttribute(attrName, range: _clamped(charRange))
        _textViewsNeedDisplay()
    }

    open func temporaryAttributes(atCharacterIndex charIndex: Int, effectiveRange effectiveCharRange: NSRangePointer?)
        -> [NSAttributedString.Key: Any] {
        let temporary = _temporary
        guard charIndex >= 0, charIndex < temporary.length else {
            effectiveCharRange?.pointee = NSRange(location: charIndex, length: 0)
            return [:]
        }
        return temporary.attributes(at: charIndex, effectiveRange: effectiveCharRange)
    }

    open func temporaryAttributes(atCharacterIndex location: Int, longestEffectiveRange range: NSRangePointer?,
                                  in rangeLimit: NSRange) -> [NSAttributedString.Key: Any] {
        let temporary = _temporary
        guard location >= 0, location < temporary.length else {
            range?.pointee = NSRange(location: location, length: 0)
            return [:]
        }
        return temporary.attributes(at: location, longestEffectiveRange: range, in: _clamped(rangeLimit))
    }

    open func temporaryAttribute(_ attrName: NSAttributedString.Key, atCharacterIndex location: Int,
                                 effectiveRange range: NSRangePointer?) -> Any? {
        temporaryAttributes(atCharacterIndex: location, effectiveRange: range)[attrName]
    }

    // MARK: Drawing

    /// Draws what is behind the glyphs of a range, with the container's
    /// origin at `origin` in the current graphics context: the backgrounds
    /// and borders of the text blocks they are in, the background colours of
    /// the text (temporary ones in place of the text's), and, when a text
    /// view draws, its selection.
    open func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let laidOut = _layout(for: glyphsToShow), let storage = _textStorage else { return }
        let range = _clamped(glyphsToShow)
        let view = _drawingTextView
        for frame in laidOut.blocks where NSIntersectionRange(frame.range, range).length > 0
            || (frame.range.length == 0 && NSLocationInRange(frame.range.location, range)) {
            frame.block.drawBackground(withFrame: frame.boundsRect.offsetBy(dx: origin.x, dy: origin.y), in: view,
                                       characterRange: frame.range, layoutManager: self)
        }
        let temporary = _temporary
        var location = range.location
        while location < NSMaxRange(range) {
            var own = NSRange(location: location, length: 1), added = NSRange(location: location, length: 1)
            let addedColor = temporary.attribute(.backgroundColor, at: location, longestEffectiveRange: &added, in: range)
            let ownColor = storage.attribute(.backgroundColor, at: location, longestEffectiveRange: &own, in: range)
            let color = addedColor as? NSColor ?? ownColor as? NSColor
            let end = max(location + 1, min(NSMaxRange(own), NSMaxRange(added)))
            let piece = NSRange(location: location, length: end - location)
            if let color {
                var rects = _glyphRects(piece, in: laidOut, wholeEmptyLines: false).map { $0.offsetBy(dx: origin.x, dy: origin.y) }
                if !rects.isEmpty { fillBackgroundRectArray(&rects, count: rects.count, forCharacterRange: piece, color: color) }
            }
            location = end
        }
        guard let view, let (selection, color) = _onMain({ view._selectionDrawing }) else { return }
        for selected in selection {
            let shown = NSIntersectionRange(selected, range)
            guard shown.length > 0 else { continue }
            var rects = _selectionRects(shown, in: laidOut).map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            if !rects.isEmpty { fillBackgroundRectArray(&rects, count: rects.count, forCharacterRange: shown, color: color) }
        }
    }

    /// Fills rectangles behind text in a colour, compositing it over what is
    /// there: background colours, text blocks' backgrounds and borders, and
    /// the selection all come here. They are filled without antialiasing, as
    /// AppKit fills them: every pixel a rectangle reaches, whole.
    open func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                      forCharacterRange charRange: NSRange, color: NSColor) {
        guard let context = NSGraphicsContext.current else { return }
        color.setFill()
        for index in 0..<max(0, rectCount) { context._pixels(covering: rectArray[index]).fill(using: .sourceOver) }
    }

    /// Draws the glyphs of a range, with the container's origin at `origin`
    /// in the current graphics context: in their fonts and colours, with
    /// their underlines and strikethroughs, temporary attributes in place of
    /// the text's, links with the text view's link attributes, and the
    /// selection with its selected-text attributes.
    open func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let laidOut = _layout(for: glyphsToShow), let storage = _textStorage else { return }
        let range = _clamped(glyphsToShow)
        guard range.length > 0, let first = laidOut.fragmentIndex(containing: range.location) else { return }
        let style = _drawingStyle()
        let text = storage.string as NSString
        for fragment in laidOut.fragments[first...] {
            if fragment.range.location >= NSMaxRange(range) { break }
            let line = laidOut.paragraphs[fragment.paragraph].text.lines[fragment.line]
            let contentEnd = NSMaxRange(fragment.range) - line.newlineLength
            let start = max(range.location, fragment.range.location), end = min(NSMaxRange(range), contentEnd)
            guard start < end else { continue }
            // A stretch between tabs at a time: the tabs' widths are the layout's.
            var pieceStart = start
            for index in start...end where index == end || text.character(at: index) == 0x09 {
                if index > pieceStart {
                    let piece = NSRange(location: pieceStart, length: index - pieceStart)
                    let paragraph = laidOut.paragraphs[fragment.paragraph]
                    if paragraph.text.isBidirectional {
                        _drawDirectionalRuns(of: piece, on: fragment, paragraph, origin: origin, style: style)
                    } else {
                        _draw(piece, at: laidOut.caretX(pieceStart, in: fragment), on: fragment, origin: origin, style: style)
                    }
                }
                pieceStart = index + 1
            }
        }
    }

    /// What drawing takes from the text view: its link attributes, and its
    /// selection with the attributes of selected text while it draws.
    private struct _DrawingStyle {
        var link: [NSAttributedString.Key: Any]
        var selection: [NSRange] = []
        var selected: [NSAttributedString.Key: Any] = [:]
    }

    private func _drawingStyle() -> _DrawingStyle {
        let drawing = _drawingTextView
        guard drawing != nil || _textContainers.first?._textView != nil else {
            return _DrawingStyle(link: NSTextView._defaultDrawnLinkAttributes)
        }
        return _onMain {
            let view = drawing ?? firstTextView
            var style = _DrawingStyle(link: view?.linkTextAttributes ?? NSTextView._defaultLinkTextAttributes)
            if let drawing {
                style.selection = drawing.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
                style.selected = drawing.selectedTextAttributes
            }
            return style
        }
    }

    private static let _drawnKeys: [NSAttributedString.Key] = [
        .font, .foregroundColor, .underlineStyle, .strikethroughStyle, .kern, .tracking, .underlineColor,
        .strikethroughColor,
    ]

    /// Draws a stretch of a line of a bidirectional paragraph: what runs one
    /// way at a time, each where the layout has it.
    private func _drawDirectionalRuns(of range: NSRange, on fragment: _NSLaidOutText.Fragment,
                                      _ paragraph: _NSLaidOutText.Paragraph, origin: NSPoint, style: _DrawingStyle) {
        let start = range.location - paragraph.range.location
        for run in paragraph.text.directionalRuns(of: start..<(start + range.length), line: fragment.line) where run.width > 0 {
            _draw(NSRange(location: paragraph.range.location + run.range.lowerBound, length: run.range.count),
                  at: paragraph.left + run.x, on: fragment, origin: origin, style: style, marks: paragraph.text.marks(around: run))
        }
    }

    /// Draws a stretch of a line, which holds no tab, with its left edge at
    /// `x` in the container, between invisible marks.
    private func _draw(_ range: NSRange, at x: CGFloat, on fragment: _NSLaidOutText.Fragment, origin: NSPoint,
                       style: _DrawingStyle, marks: (before: String, after: String) = ("", "")) {
        guard let storage = _textStorage else { return }
        let temporary = _temporary
        let text = storage.string as NSString
        let shown = NSMutableAttributedString(string: "")
        var ascent: CGFloat = 0
        var location = range.location
        while location < NSMaxRange(range) {
            var own = NSRange(location: 0, length: 0), added = NSRange(location: 0, length: 0)
            let attributes = storage.attributes(at: location, longestEffectiveRange: &own, in: range)
            let overrides = temporary.attributes(at: location, longestEffectiveRange: &added, in: range)
            var end = min(NSMaxRange(own), NSMaxRange(added))
            for selected in style.selection {
                if selected.location > location, selected.location < end { end = selected.location }
                if NSMaxRange(selected) > location, NSMaxRange(selected) < end { end = NSMaxRange(selected) }
            }
            end = max(end, location + 1)
            var drawn: [NSAttributedString.Key: Any] = [:]
            for key in NSLayoutManager._drawnKeys { drawn[key] = attributes[key] }
            if attributes[.link] != nil {
                for key in NSLayoutManager._drawnKeys { if let value = style.link[key] { drawn[key] = value } }
            }
            for key in NSLayoutManager._drawnKeys { if let value = overrides[key] { drawn[key] = value } }
            if style.selection.contains(where: { NSLocationInRange(location, $0) }) {
                for key in NSLayoutManager._drawnKeys where key != .font { if let value = style.selected[key] { drawn[key] = value } }
            }
            let font = drawn[.font] as? NSFont ?? NSLayoutManager._defaultFont
            drawn[.font] = font
            ascent = max(ascent, CGContext.textLineMetrics(font.cgTextFont).ascent)
            shown.append(NSAttributedString(string: text.substring(with: NSRange(location: location, length: end - location)),
                                            attributes: drawn))
            location = end
        }
        // Each mark in the font of the text beside it, and nothing else of its.
        for (mark, index) in [(marks.before, 0), (marks.after, shown.length - 1)] where !mark.isEmpty {
            let font = shown.attribute(.font, at: index, effectiveRange: nil) ?? NSLayoutManager._defaultFont
            shown.insert(NSAttributedString(string: mark, attributes: [.font: font]), at: index == 0 ? 0 : shown.length)
        }
        let top = fragment.rect.minY + fragment.baseline - ascent
        shown.draw(at: NSPoint(x: origin.x + x, y: origin.y + top))
    }

    // MARK: Rectangles of glyphs

    /// On each line holding glyphs of the range, the rectangles around them
    /// (a line's closing line break has no width), as high as the line's
    /// text: one, unless they show in several places. An empty line counts
    /// as wide as its fragment when `wholeEmptyLines`.
    func _glyphRects(_ range: NSRange, in laidOut: _NSLaidOutText, wholeEmptyLines: Bool) -> [NSRect] {
        guard range.length > 0, let first = laidOut.fragmentIndex(containing: range.location) else { return [] }
        var rects: [NSRect] = []
        for fragment in laidOut.fragments[first...] {
            if fragment.range.location >= NSMaxRange(range) { break }
            let line = laidOut.paragraphs[fragment.paragraph].text.lines[fragment.line]
            let contentEnd = NSMaxRange(fragment.range) - line.newlineLength
            let start = max(range.location, fragment.range.location)
            let end = min(NSMaxRange(range), contentEnd)
            if laidOut.paragraphs[fragment.paragraph].text.isBidirectional, contentEnd > fragment.range.location {
                var stretches = laidOut.stretches(of: NSRange(location: start, length: max(0, end - start)), in: fragment)
                if stretches.isEmpty, wholeEmptyLines {
                    let x = laidOut.glyphX(min(start, contentEnd), in: fragment)
                    stretches = [(x, x)]
                }
                rects += stretches.map {
                    NSRect(x: $0.left, y: fragment.textTop, width: $0.right - $0.left, height: fragment.lineHeight)
                }
                continue
            }
            var left = laidOut.caretX(min(start, contentEnd), in: fragment)
            var right = end > start ? laidOut.trailingX(end, in: fragment) : left
            if wholeEmptyLines, contentEnd == fragment.range.location {
                left = fragment.usedRect.minX
                right = fragment.usedRect.maxX
            }
            guard right > left || wholeEmptyLines else { continue }
            rects.append(NSRect(x: left, y: fragment.textTop, width: max(0, right - left), height: fragment.lineHeight))
        }
        return rects
    }

    /// The rectangles a selection of the range takes: on each of its lines,
    /// the whole line fragment's height, where its glyphs show, and on to
    /// the fragment's end where the selection goes on past the line.
    func _selectionRects(_ range: NSRange, in laidOut: _NSLaidOutText) -> [NSRect] {
        guard range.length > 0, let first = laidOut.fragmentIndex(containing: range.location) else { return [] }
        var rects: [NSRect] = []
        for fragment in laidOut.fragments[first...] {
            if fragment.range.location >= NSMaxRange(range) { break }
            if laidOut.paragraphs[fragment.paragraph].text.isBidirectional {
                rects += _enclosingRects(range, within: range, on: fragment, laidOut)
                continue
            }
            let line = laidOut.paragraphs[fragment.paragraph].text.lines[fragment.line]
            let contentEnd = NSMaxRange(fragment.range) - line.newlineLength
            let start = max(range.location, fragment.range.location)
            let left = laidOut.caretX(min(start, contentEnd), in: fragment)
            let right = NSMaxRange(range) > contentEnd ? fragment.rect.maxX : laidOut.trailingX(NSMaxRange(range), in: fragment)
            guard right > left else { continue }
            rects.append(NSRect(x: left, y: fragment.rect.minY, width: right - left, height: fragment.rect.height))
        }
        return rects
    }

    /// The rectangles that enclose the glyphs of a range that are on a line,
    /// as high as its fragment; within a selection that goes on past the
    /// line, from the end of the line on to the fragment's end as well,
    /// which is its left end in a paragraph that runs from right to left.
    private func _enclosingRects(_ range: NSRange, within selection: NSRange?, on fragment: _NSLaidOutText.Fragment,
                                 _ laidOut: _NSLaidOutText) -> [NSRect] {
        let text = laidOut.paragraphs[fragment.paragraph].text
        let contentEnd = NSMaxRange(fragment.range) - text.lines[fragment.line].newlineLength
        let start = min(max(range.location, fragment.range.location), contentEnd), end = min(NSMaxRange(range), contentEnd)
        var stretches: [(left: CGFloat, right: CGFloat)] = []
        if end > start { stretches = laidOut.stretches(of: NSRange(location: start, length: end - start), in: fragment) }
        if NSMaxRange(range) >= contentEnd, let selection, NSMaxRange(selection) > contentEnd {
            let edge = laidOut.endX(of: fragment)
            if text.runsRightToLeft {
                let joins = stretches.first.map { $0.left <= edge + 0.01 } ?? false
                let right = joins ? stretches.removeFirst().right : edge
                stretches.insert((fragment.rect.minX, right), at: 0)
            } else {
                let joins = stretches.last.map { $0.right >= edge - 0.01 } ?? false
                let left = joins ? stretches.removeLast().left : edge
                stretches.append((left, fragment.rect.maxX))
            }
        }
        return stretches.filter { $0.right > $0.left }.map {
            NSRect(x: $0.left, y: fragment.rect.minY, width: $0.right - $0.left, height: fragment.rect.height)
        }
    }
}

/// Rectangles at an address of their own.
private final class _RectArray {
    let pointer: UnsafeMutablePointer<NSRect>
    let count: Int

    init(_ rects: [NSRect]) {
        count = rects.count
        pointer = .allocate(capacity: max(1, rects.count))
        pointer.initialize(from: rects, count: rects.count)
    }

    deinit {
        pointer.deinitialize(count: count)
        pointer.deallocate()
    }
}
