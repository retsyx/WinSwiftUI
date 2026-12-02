import ShimSupport
import WSUPlatform

// MARK: Attributes

extension NSAttributedString.Key {
    public static let font = NSAttributedString.Key("NSFont")
    public static let paragraphStyle = NSAttributedString.Key("NSParagraphStyle")
    public static let foregroundColor = NSAttributedString.Key("NSColor")
    public static let backgroundColor = NSAttributedString.Key("NSBackgroundColor")
    public static let ligature = NSAttributedString.Key("NSLigature")
    public static let kern = NSAttributedString.Key("NSKern")
    public static let tracking = NSAttributedString.Key("NSTracking")
    public static let strikethroughStyle = NSAttributedString.Key("NSStrikethrough")
    public static let underlineStyle = NSAttributedString.Key("NSUnderline")
    public static let strokeColor = NSAttributedString.Key("NSStrokeColor")
    public static let strokeWidth = NSAttributedString.Key("NSStrokeWidth")
    public static let shadow = NSAttributedString.Key("NSShadow")
    public static let attachment = NSAttributedString.Key("NSAttachment")
    public static let link = NSAttributedString.Key("NSLink")
    public static let baselineOffset = NSAttributedString.Key("NSBaselineOffset")
    public static let underlineColor = NSAttributedString.Key("NSUnderlineColor")
    public static let strikethroughColor = NSAttributedString.Key("NSStrikethroughColor")
    public static let obliqueness = NSAttributedString.Key("NSObliqueness")
    public static let expansion = NSAttributedString.Key("NSExpansion")
    public static let writingDirection = NSAttributedString.Key("NSWritingDirection")
    public static let cursor = NSAttributedString.Key("NSCursor")
    public static let toolTip = NSAttributedString.Key("NSToolTip")
    public static let superscript = NSAttributedString.Key("NSSuperScript")
}

/// The style of an underline or a strikethrough.
public struct NSUnderlineStyle: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let single = NSUnderlineStyle(rawValue: 0x01)
    public static let thick = NSUnderlineStyle(rawValue: 0x02)
    public static let double = NSUnderlineStyle(rawValue: 0x09)
    public static let patternDot = NSUnderlineStyle(rawValue: 0x0100)
    public static let patternDash = NSUnderlineStyle(rawValue: 0x0200)
    public static let patternDashDot = NSUnderlineStyle(rawValue: 0x0300)
    public static let patternDashDotDot = NSUnderlineStyle(rawValue: 0x0400)
    public static let byWord = NSUnderlineStyle(rawValue: 0x8000)
}

// MARK: Paragraph style

/// The paragraph attributes of a run of text: spacing, indents, alignment and
/// line breaking. Immutable; see `NSMutableParagraphStyle`.
open class NSParagraphStyle: NSObject, NSCopying, NSMutableCopying, @unchecked Sendable {
    public override init() { super.init() }

    /// The style used when text has none.
    open class var `default`: NSParagraphStyle { NSParagraphStyle() }

    var _lineSpacing: CGFloat = 0
    var _paragraphSpacing: CGFloat = 0
    var _paragraphSpacingBefore: CGFloat = 0
    var _alignment: NSTextAlignment = .natural
    var _headIndent: CGFloat = 0
    var _tailIndent: CGFloat = 0
    var _firstLineHeadIndent: CGFloat = 0
    var _minimumLineHeight: CGFloat = 0
    var _maximumLineHeight: CGFloat = 0
    var _lineHeightMultiple: CGFloat = 0
    var _lineBreakMode: NSLineBreakMode = .byWordWrapping
    var _baseWritingDirection: NSWritingDirection = .natural
    var _hyphenationFactor: Float = 0
    var _defaultTabInterval: CGFloat = 0
    var _allowsDefaultTighteningForTruncation = false

    open var lineSpacing: CGFloat { _lineSpacing }
    open var paragraphSpacing: CGFloat { _paragraphSpacing }
    open var paragraphSpacingBefore: CGFloat { _paragraphSpacingBefore }
    open var alignment: NSTextAlignment { _alignment }
    open var headIndent: CGFloat { _headIndent }
    open var tailIndent: CGFloat { _tailIndent }
    open var firstLineHeadIndent: CGFloat { _firstLineHeadIndent }
    open var minimumLineHeight: CGFloat { _minimumLineHeight }
    open var maximumLineHeight: CGFloat { _maximumLineHeight }
    open var lineHeightMultiple: CGFloat { _lineHeightMultiple }
    open var lineBreakMode: NSLineBreakMode { _lineBreakMode }
    open var baseWritingDirection: NSWritingDirection { _baseWritingDirection }
    open var hyphenationFactor: Float { _hyphenationFactor }
    open var defaultTabInterval: CGFloat { _defaultTabInterval }
    open var allowsDefaultTighteningForTruncation: Bool { _allowsDefaultTighteningForTruncation }

    func _copyValues(to other: NSParagraphStyle) {
        other._lineSpacing = _lineSpacing
        other._paragraphSpacing = _paragraphSpacing
        other._paragraphSpacingBefore = _paragraphSpacingBefore
        other._alignment = _alignment
        other._headIndent = _headIndent
        other._tailIndent = _tailIndent
        other._firstLineHeadIndent = _firstLineHeadIndent
        other._minimumLineHeight = _minimumLineHeight
        other._maximumLineHeight = _maximumLineHeight
        other._lineHeightMultiple = _lineHeightMultiple
        other._lineBreakMode = _lineBreakMode
        other._baseWritingDirection = _baseWritingDirection
        other._hyphenationFactor = _hyphenationFactor
        other._defaultTabInterval = _defaultTabInterval
        other._allowsDefaultTighteningForTruncation = _allowsDefaultTighteningForTruncation
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = NSParagraphStyle()
        _copyValues(to: copy)
        return copy
    }

    open func mutableCopy(with zone: NSZone? = nil) -> Any {
        let copy = NSMutableParagraphStyle()
        _copyValues(to: copy)
        return copy
    }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSParagraphStyle else { return false }
        return _lineSpacing == other._lineSpacing && _paragraphSpacing == other._paragraphSpacing
            && _paragraphSpacingBefore == other._paragraphSpacingBefore && _alignment == other._alignment
            && _headIndent == other._headIndent && _tailIndent == other._tailIndent
            && _firstLineHeadIndent == other._firstLineHeadIndent && _minimumLineHeight == other._minimumLineHeight
            && _maximumLineHeight == other._maximumLineHeight && _lineHeightMultiple == other._lineHeightMultiple
            && _lineBreakMode == other._lineBreakMode && _baseWritingDirection == other._baseWritingDirection
            && _hyphenationFactor == other._hyphenationFactor && _defaultTabInterval == other._defaultTabInterval
            && _allowsDefaultTighteningForTruncation == other._allowsDefaultTighteningForTruncation
    }
}

/// A paragraph style whose attributes can be changed.
open class NSMutableParagraphStyle: NSParagraphStyle, @unchecked Sendable {
    open override var lineSpacing: CGFloat { get { _lineSpacing } set { _lineSpacing = newValue } }
    open override var paragraphSpacing: CGFloat { get { _paragraphSpacing } set { _paragraphSpacing = newValue } }
    open override var paragraphSpacingBefore: CGFloat { get { _paragraphSpacingBefore } set { _paragraphSpacingBefore = newValue } }
    open override var alignment: NSTextAlignment { get { _alignment } set { _alignment = newValue } }
    open override var headIndent: CGFloat { get { _headIndent } set { _headIndent = newValue } }
    open override var tailIndent: CGFloat { get { _tailIndent } set { _tailIndent = newValue } }
    open override var firstLineHeadIndent: CGFloat { get { _firstLineHeadIndent } set { _firstLineHeadIndent = newValue } }
    open override var minimumLineHeight: CGFloat { get { _minimumLineHeight } set { _minimumLineHeight = newValue } }
    open override var maximumLineHeight: CGFloat { get { _maximumLineHeight } set { _maximumLineHeight = newValue } }
    open override var lineHeightMultiple: CGFloat { get { _lineHeightMultiple } set { _lineHeightMultiple = newValue } }
    open override var lineBreakMode: NSLineBreakMode { get { _lineBreakMode } set { _lineBreakMode = newValue } }
    open override var baseWritingDirection: NSWritingDirection { get { _baseWritingDirection } set { _baseWritingDirection = newValue } }
    open override var hyphenationFactor: Float { get { _hyphenationFactor } set { _hyphenationFactor = newValue } }
    open override var defaultTabInterval: CGFloat { get { _defaultTabInterval } set { _defaultTabInterval = newValue } }
    open override var allowsDefaultTighteningForTruncation: Bool {
        get { _allowsDefaultTighteningForTruncation }
        set { _allowsDefaultTighteningForTruncation = newValue }
    }

    /// Replaces every attribute with those of `obj`.
    open func setParagraphStyle(_ obj: NSParagraphStyle) {
        obj._copyValues(to: self)
    }
}

// MARK: The text system

/// The attributed text that layout managers lay out, and that tells them
/// when it is edited.
open class NSTextStorage: NSMutableAttributedString {
    public struct EditActions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let editedAttributes = EditActions(rawValue: 1 << 0)
        public static let editedCharacters = EditActions(rawValue: 1 << 1)
    }

    public static let willProcessEditingNotification = NSNotification.Name("NSTextStorageWillProcessEditingNotification")
    public static let didProcessEditingNotification = NSNotification.Name("NSTextStorageDidProcessEditingNotification")

    private var _layoutManagers: [NSLayoutManager] = []

    open var layoutManagers: [NSLayoutManager] { _layoutManagers }

    open func addLayoutManager(_ aLayoutManager: NSLayoutManager) {
        guard !_layoutManagers.contains(where: { $0 === aLayoutManager }) else { return }
        aLayoutManager.textStorage?.removeLayoutManager(aLayoutManager)
        _layoutManagers.append(aLayoutManager)
        aLayoutManager._textStorage = self
    }

    open func removeLayoutManager(_ aLayoutManager: NSLayoutManager) {
        _layoutManagers.removeAll { $0 === aLayoutManager }
        if aLayoutManager._textStorage === self { aLayoutManager._textStorage = nil }
    }
}

/// A region in which text is laid out.
open class NSTextContainer: NSObject {
    public init(size: NSSize) {
        self.size = size
        super.init()
    }

    public convenience override init() {
        self.init(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    }

    @available(*, deprecated, renamed: "init(size:)")
    public convenience init(containerSize aContainerSize: NSSize) {
        self.init(size: aContainerSize)
    }

    /// The container's text view shows a change to the size, the padding
    /// and the tracking in its editor.
    open var size: NSSize {
        didSet { if size != oldValue { _layoutDidChange() } }
    }

    /// The older name of `size`.
    open var containerSize: NSSize {
        get { size }
        set { size = newValue }
    }

    /// The space left empty at each end of a line. Five points by default.
    open var lineFragmentPadding: CGFloat = 5 {
        didSet { if lineFragmentPadding != oldValue { _layoutDidChange() } }
    }

    open var widthTracksTextView: Bool = false {
        didSet { if widthTracksTextView != oldValue { _layoutDidChange() } }
    }

    open var heightTracksTextView: Bool = false
    open var maximumNumberOfLines: Int = 0
    open var lineBreakMode: NSLineBreakMode = .byWordWrapping
    open var exclusionPaths: [NSBezierPath] = []

    weak var _layoutManager: NSLayoutManager?
    weak var _textView: NSTextView?

    private func _layoutDidChange() {
        _onMain { [weak self] in
            guard let self, let textView = _textView, textView.textContainer === self else { return }
            textView._pushEditorState()
        }
    }

    open var layoutManager: NSLayoutManager? { _layoutManager }

    /// The text view that displays the container.
    @preconcurrency @MainActor open var textView: NSTextView? { _textView }

    open var isSimpleRectangularTextContainer: Bool { exclusionPaths.isEmpty }
}

/// Lays out the glyphs of a text storage in text containers.
///
/// The connections between the three text system objects are kept here.
/// Layout is the platform's: what is asked of it is measured when it is
/// asked, with the platform's text measurement (or, for the container of a
/// text view in a window, its editor's), so there is nothing to ensure in
/// advance. A glyph is a UTF-16 unit of the text, so glyph and character
/// ranges are the same. Only the first container is laid out.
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
    }

    open func removeTextContainer(at index: Int) {
        let container = _textContainers.remove(at: index)
        container._layoutManager = nil
    }

    open var allowsNonContiguousLayout: Bool = false
    open var usesFontLeading: Bool = true
    open var showsInvisibleCharacters: Bool = false
    open var showsControlCharacters: Bool = false

    open var numberOfGlyphs: Int { _textStorage?.length ?? 0 }

    /// Layout is measured when it is asked for; see the class comment.
    open func ensureLayout(for container: NSTextContainer) {}
    /// Layout is measured when it is asked for; see the class comment.
    open func ensureLayout(forCharacterRange charRange: NSRange) {}

    /// The rectangle the text takes in the container: as wide as its
    /// longest line plus the line fragment padding on both sides, as high
    /// as its lines.
    open func usedRect(for container: NSTextContainer) -> NSRect {
        guard container === _textContainers.first, let storage = _textStorage else { return .zero }
        let padding = container.lineFragmentPadding
        let width = _lineWidth(in: container)
        let measured = _measure(storage, width: width)
        let editorHeight: CGFloat? = _onMain {
            guard let textView = container.textView, textView.textContainer === container,
                  let editor = textView._editorField else { return nil }
            return CGFloat(editor.contentHeight(forWidth: Double(width.isFinite ? width : .greatestFiniteMagnitude)))
        }
        return NSRect(x: 0, y: 0, width: measured.width + 2 * padding, height: editorHeight ?? measured.height)
    }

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

    /// The line a glyph is on, across the container's width (or, in a
    /// container as wide as can be, as far as the line's text and its
    /// padding); see `lineFragmentUsedRect`.
    open func lineFragmentRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?) -> NSRect {
        guard let container = _textContainers.first else { return .zero }
        let used = lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: effectiveGlyphRange)
        let width = container.size.width < CGFloat.greatestFiniteMagnitude / 2
            ? container.size.width
            : used.maxX + container.lineFragmentPadding
        return NSRect(x: 0, y: used.minY, width: width, height: used.height)
    }

    /// The part of a glyph's line its text takes, in the container's
    /// coordinates: the platform's rectangle of the line, moved right by the
    /// line fragment padding. For the container of a text view shown in a
    /// window it is the editor's own line (`PlatformField.lineRect`); for
    /// any other, the line of the text laid out at the container's width
    /// (`PlatformServices.textLineRect`), as `usedRect(for:)` measures it.
    /// The platform does not say where a line starts and ends, so the
    /// effective range is the glyph alone.
    open func lineFragmentUsedRect(forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?) -> NSRect {
        guard let container = _textContainers.first, let storage = _textStorage, storage.length > 0 else { return .zero }
        let index = min(max(0, glyphIndex), storage.length - 1)
        effectiveGlyphRange?.pointee = NSRange(location: index, length: 1)
        let shown: CGRect? = _onMain {
            guard let textView = container.textView, textView.textContainer === container,
                  let editor = textView._ownEditor else { return nil }
            return editor.lineRect(containing: index)
        }
        let line: CGRect
        if let shown {
            line = shown
        } else {
            let layout = _NSTextLayout(_uncoloured(storage))
            let proposed = CGSize(width: _lineWidth(in: container), height: .infinity)
            line = _onMain {
                Platform.current.textLineRect(layout.runs, options: layout.options, proposed: proposed, index: index)
            }
        }
        return NSRect(x: line.minX + container.lineFragmentPadding, y: line.minY, width: line.width, height: line.height)
    }

    /// The width lines wrap at: the container's, or its text view's when it
    /// tracks it, less the padding; unlimited for a container that is.
    func _lineWidth(in container: NSTextContainer) -> CGFloat {
        var width = container.size.width
        if container.widthTracksTextView, let tracked: CGFloat = _onMain({
            container.textView.map { $0.bounds.width - 2 * $0.textContainerInset.width }
        }) {
            width = tracked
        }
        guard width < CGFloat.greatestFiniteMagnitude / 2 else { return .infinity }
        return max(0, width - 2 * container.lineFragmentPadding)
    }

    /// The size of text laid out at a width. Colour does not change the
    /// size, so it is left out rather than resolved.
    private func _measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        _NSTextLayout(_uncoloured(text)).size(proposed: CGSize(width: width, height: .infinity))
    }

    private func _uncoloured(_ text: NSAttributedString) -> NSAttributedString {
        let uncoloured = NSMutableAttributedString(attributedString: text)
        uncoloured.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: uncoloured.length))
        return uncoloured
    }

    private func _clamped(_ range: NSRange) -> NSRange {
        let length = numberOfGlyphs
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }

    open func boundingRect(forGlyphRange glyphRange: NSRange, in container: NSTextContainer) -> NSRect { unimplemented() }
    open func location(forGlyphAt glyphIndex: Int) -> NSPoint { unimplemented() }
    open func glyphIndex(for point: NSPoint, in container: NSTextContainer) -> Int { unimplemented() }

    open func characterIndex(for point: NSPoint, in container: NSTextContainer, fractionOfDistanceBetweenInsertionPoints partialFraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        unimplemented()
    }

    open func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) { unimplemented() }
    open func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) { unimplemented() }
}

// MARK: String drawing

/// How a string is measured and drawn.
public struct NSStringDrawingOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let usesLineFragmentOrigin = NSStringDrawingOptions(rawValue: 1 << 0)
    public static let usesFontLeading = NSStringDrawingOptions(rawValue: 1 << 1)
    public static let usesDeviceMetrics = NSStringDrawingOptions(rawValue: 1 << 3)
    public static let truncatesLastVisibleLine = NSStringDrawingOptions(rawValue: 1 << 5)
}

/// Measurements that string drawing reports back.
open class NSStringDrawingContext: NSObject {
    open var minimumScaleFactor: CGFloat = 0
    open var actualScaleFactor: CGFloat = 1
    open var totalBounds: NSRect = .zero
}

// String drawing measures with the platform's text measurement and records a
// text command into the current graphics context. It uses the string's fonts,
// colours, underlines, strikethroughs and kerning, and the alignment, line
// spacing and line break mode of its first paragraph style; the other
// attributes need the text system proper. With no current context, or one
// that does not record, drawing does nothing, as on macOS.
//
// When the current context draws through Core Graphics (a bitmap's, or one
// made over a CGContext), the same text is measured and drawn by Core
// Graphics's text engine instead (`_cgText`, Images/BitmapGraphicsContext.swift),
// which answers as the platform's text elements do; a string's size is that
// engine's while such a context is current, since that is where it will be
// drawn.

extension NSAttributedString {
    /// The size the string takes when drawn without a width to wrap in.
    public func size() -> NSSize {
        if NSGraphicsContext._drawingCG != nil {
            let text = _cgText
            return CGContext.measureText(text.runs, options: text.options, proposed: _NSTextLayout.unconstrained)
        }
        return _NSTextLayout(self).size(proposed: _NSTextLayout.unconstrained)
    }

    /// Draws the string, unwrapped, with the corner of its box at `point`:
    /// the bottom-left corner, or the top-left in a flipped context.
    public func draw(at point: NSPoint) {
        if let (context, isFlipped) = NSGraphicsContext._drawingCG {
            let text = _cgText
            let size = CGContext.measureText(text.runs, options: text.options, proposed: _NSTextLayout.unconstrained)
            context.drawText(text.runs, options: text.options, in: NSRect(origin: point, size: size), flipped: isFlipped)
            return
        }
        guard let (recorder, isFlipped) = NSGraphicsContext._recording else { return }
        let layout = _NSTextLayout(self)
        let rect = NSRect(origin: point, size: layout.size(proposed: _NSTextLayout.unconstrained))
        recorder.appendUpright(in: rect, contextIsFlipped: isFlipped, .text(layout.runs, options: layout.options, in: rect))
    }

    /// Draws the string, wrapped, inside `rect`, starting at its top. Lines
    /// that do not fit the rectangle whole are left out.
    public func draw(in rect: NSRect) {
        if let (context, isFlipped) = NSGraphicsContext._drawingCG {
            let text = _cgText
            context.drawText(text.runs, options: text.options, in: rect, flipped: isFlipped)
            return
        }
        guard let (recorder, isFlipped) = NSGraphicsContext._recording else { return }
        let layout = _NSTextLayout(self)
        recorder.appendUpright(in: rect, contextIsFlipped: isFlipped, .text(layout.runs, options: layout.options, in: rect))
    }

    /// Draws the string in a rectangle. With `.usesLineFragmentOrigin` the
    /// rectangle's origin is the corner of the text's box and the text wraps
    /// to its width, when that is not zero. Without it the origin is the
    /// start of the baseline of the first line.
    public func draw(with rect: NSRect, options: NSStringDrawingOptions = [], context: NSStringDrawingContext? = nil) {
        if let (cgContext, isFlipped) = NSGraphicsContext._drawingCG {
            var text = _cgText
            if options.contains(.truncatesLastVisibleLine) { text.options.truncation = .tail }
            let bounds = _cgBoundingRect(text, with: rect.size, options: options)
            let box = _box(for: rect, bounds: bounds, options: options, isFlipped: isFlipped)
            context?.totalBounds = bounds
            cgContext.drawText(text.runs, options: text.options, in: box, flipped: isFlipped)
            return
        }
        guard let (recorder, isFlipped) = NSGraphicsContext._recording else { return }
        var layout = _NSTextLayout(self)
        if options.contains(.truncatesLastVisibleLine) { layout.options.truncation = .tail }
        let bounds = _boundingRect(layout, with: rect.size, options: options)
        let box = _box(for: rect, bounds: bounds, options: options, isFlipped: isFlipped)
        context?.totalBounds = bounds
        recorder.appendUpright(in: box, contextIsFlipped: isFlipped, .text(layout.runs, options: layout.options, in: box))
    }

    /// Where `draw(with:options:context:)` puts the text's box. The box sits
    /// on the origin: above it in an unflipped context, below it in a
    /// flipped one. Without the line fragment origin the origin is the
    /// baseline, which is `-bounds.minY` above the bottom.
    private func _box(for rect: NSRect, bounds: NSRect, options: NSStringDrawingOptions, isFlipped: Bool) -> NSRect {
        if options.contains(.usesLineFragmentOrigin) {
            return NSRect(x: rect.minX, y: rect.minY, width: rect.width > 0 ? rect.width : bounds.width, height: bounds.height)
        } else if isFlipped {
            return NSRect(x: rect.minX, y: rect.minY - (bounds.height + bounds.minY), width: bounds.width, height: bounds.height)
        } else {
            return NSRect(x: rect.minX, y: rect.minY + bounds.minY, width: bounds.width, height: bounds.height)
        }
    }

    /// The rectangle the string takes. With `.usesLineFragmentOrigin` it
    /// wraps to the size's width, when that is not zero, and the rectangle's
    /// origin is zero. Without it the origin is relative to the first
    /// line's baseline, so for one line `minY` is the descent, negated.
    public func boundingRect(with size: NSSize, options: NSStringDrawingOptions = [], context: NSStringDrawingContext? = nil) -> NSRect {
        let bounds = NSGraphicsContext._drawingCG != nil
            ? _cgBoundingRect(_cgText, with: size, options: options)
            : _boundingRect(_NSTextLayout(self), with: size, options: options)
        context?.totalBounds = bounds
        return bounds
    }

    private func _boundingRect(_ layout: _NSTextLayout, with size: NSSize, options: NSStringDrawingOptions) -> NSRect {
        guard options.contains(.usesLineFragmentOrigin) else {
            let measured = layout.size(proposed: _NSTextLayout.unconstrained)
            let font = (length > 0 ? attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? NSFont.systemFont(ofSize: 12)
            return NSRect(x: 0, y: -CGFloat(font._platformMetrics.descent), width: measured.width, height: measured.height)
        }
        let proposed = CGSize(width: size.width > 0 ? size.width : .infinity, height: size.height > 0 ? size.height : .infinity)
        return NSRect(origin: .zero, size: layout.size(proposed: proposed))
    }

    /// `_boundingRect` as Core Graphics's text engine measures, the first
    /// baseline its own.
    private func _cgBoundingRect(_ text: (runs: [CGTextRun], options: CGTextOptions), with size: NSSize,
                                 options: NSStringDrawingOptions) -> NSRect {
        guard options.contains(.usesLineFragmentOrigin) else {
            let unconstrained = _NSTextLayout.unconstrained
            let measured = CGContext.measureText(text.runs, options: text.options, proposed: unconstrained)
            let baseline = CGContext.textFirstBaseline(text.runs, options: text.options, proposed: unconstrained)
            return NSRect(x: 0, y: baseline - measured.height, width: measured.width, height: measured.height)
        }
        let proposed = CGSize(width: size.width > 0 ? size.width : .infinity, height: size.height > 0 ? size.height : .infinity)
        return NSRect(origin: .zero, size: CGContext.measureText(text.runs, options: text.options, proposed: proposed))
    }
}

extension NSString {
    public func size(withAttributes attrs: [NSAttributedString.Key: Any]? = nil) -> NSSize {
        NSAttributedString(string: self as String, attributes: attrs).size()
    }

    public func draw(at point: NSPoint, withAttributes attrs: [NSAttributedString.Key: Any]? = nil) {
        NSAttributedString(string: self as String, attributes: attrs).draw(at: point)
    }

    public func draw(in rect: NSRect, withAttributes attrs: [NSAttributedString.Key: Any]? = nil) {
        NSAttributedString(string: self as String, attributes: attrs).draw(in: rect)
    }

    public func boundingRect(with size: NSSize, options: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext? = nil) -> NSRect {
        NSAttributedString(string: self as String, attributes: attributes).boundingRect(with: size, options: options, context: context)
    }
}
