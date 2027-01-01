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
    /// Core Foundation's type word (`_wsuCFTypeInfo`): it must stay the first
    /// stored property, so that values of attributes compare.
    let _cfTypeInfo = _wsuCFTypeInfo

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
    var _tabStops: [NSTextTab] = NSParagraphStyle._defaultTabStops
    var _textBlocks: [NSTextBlock] = []
    var _lineBreakStrategy: LineBreakStrategy = []

    /// Twelve left tab stops 28 points apart, AppKit's default.
    static var _defaultTabStops: [NSTextTab] {
        (1...12).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 28) }
    }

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
    /// The tab stops, in order of location. Past the last, tabs stop every
    /// `defaultTabInterval` points, when that is not zero.
    open var tabStops: [NSTextTab] { _tabStops }
    /// The text blocks the paragraph is in, outermost first.
    open var textBlocks: [NSTextBlock] { _textBlocks }
    /// Kept, and not acted on: lines break where DirectWrite breaks them,
    /// as the platform's text elements' lines do, whatever the strategy.
    open var lineBreakStrategy: LineBreakStrategy { _lineBreakStrategy }

    /// How lines are broken beyond where words allow.
    public struct LineBreakStrategy: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        /// Lines are pushed out to avoid a single word on a paragraph's last line.
        public static let pushOut = LineBreakStrategy(rawValue: 1 << 0)
        /// Korean is broken between words rather than between characters.
        public static let hangulWordPriority = LineBreakStrategy(rawValue: 1 << 16)
        /// The system's standard strategy.
        public static let standard = LineBreakStrategy(rawValue: 0xFFFF)
    }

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
        other._tabStops = _tabStops
        other._textBlocks = _textBlocks
        other._lineBreakStrategy = _lineBreakStrategy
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
            && _tabStops == other._tabStops && _lineBreakStrategy == other._lineBreakStrategy
            && _textBlocks.count == other._textBlocks.count && zip(_textBlocks, other._textBlocks).allSatisfy { $0 === $1 }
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

    open override var tabStops: [NSTextTab] {
        get { _tabStops }
        set { _tabStops = newValue.sorted { $0.location < $1.location } }
    }

    open override var textBlocks: [NSTextBlock] { get { _textBlocks } set { _textBlocks = newValue } }

    open override var lineBreakStrategy: LineBreakStrategy {
        get { _lineBreakStrategy }
        set { _lineBreakStrategy = newValue }
    }

    /// Adds a tab stop, in its place by location.
    open func addTabStop(_ anObject: NSTextTab) {
        tabStops = _tabStops + [anObject]
    }

    /// Removes the tab stops equal to `anObject`.
    open func removeTabStop(_ anObject: NSTextTab) {
        _tabStops.removeAll { $0 == anObject }
    }

    /// Replaces every attribute with those of `obj`.
    open func setParagraphStyle(_ obj: NSParagraphStyle) {
        obj._copyValues(to: self)
    }
}

/// A tab stop: where a tab takes the text after it, and how that text sits
/// on the stop.
open class NSTextTab: NSObject, NSCopying {
    public struct OptionKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The characters that end a column at a right tab stop: a decimal tab.
        public static let columnTerminators = OptionKey(rawValue: "NSTabColumnTerminatorsAttributeName")
    }

    /// From the start of the line fragment's text.
    public let location: CGFloat
    /// Left (natural, justified): the text starts at the stop; right: it
    /// ends there; centre: it is centred on it.
    public let alignment: NSTextAlignment
    public let options: [OptionKey: Any]

    public init(textAlignment alignment: NSTextAlignment, location loc: CGFloat, options: [OptionKey: Any] = [:]) {
        self.alignment = alignment
        self.location = loc
        self.options = options
        super.init()
    }

    /// The characters that end a column of numbers in a locale: its decimal
    /// separator, and the space and tab.
    open class func columnTerminators(for aLocale: Locale?) -> CharacterSet {
        var set = CharacterSet(charactersIn: " \u{9}")
        set.insert(charactersIn: (aLocale ?? .current).decimalSeparator ?? ".")
        return set
    }

    open func copy(with zone: NSZone? = nil) -> Any { self }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSTextTab else { return false }
        return other.location == location && other.alignment == alignment
    }

    open override var hash: Int {
        var hasher = Hasher()
        hasher.combine(location)
        hasher.combine(alignment.rawValue)
        return hasher.finalize()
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

    /// An empty text storage.
    public convenience init() {
        self.init(string: "")
    }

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

    // MARK: Editing
    //
    // Every change to the text, made through any of the mutable attributed
    // string's methods, is an edit: `edited(_:range:changeInLength:)` records
    // it, and `processEditing()` tells the delegate, the notification's
    // observers and the layout managers, at once or, between `beginEditing()`
    // and `endEditing()`, when the outermost editing ends.

    open weak var delegate: (any NSTextStorageDelegate)?

    /// What the edits being processed changed.
    open private(set) var editedMask: EditActions = []
    /// The edited characters, in the text as it is now.
    open private(set) var editedRange = NSRange(location: NSNotFound, length: 0)
    /// How much longer the edits made the text.
    open private(set) var changeInLength = 0

    private var _editingDepth = 0
    /// A mutating method is running: the methods it calls are not edits of
    /// their own.
    private var _mutating = 0

    /// Records an edit of the characters that were at `editedRange`.
    open func edited(_ editedMask: EditActions, range editedRange: NSRange, changeInLength delta: Int) {
        let now = NSRange(location: editedRange.location, length: max(0, editedRange.length + delta))
        if self.editedMask.isEmpty {
            self.editedRange = now
            changeInLength = delta
        } else {
            var before = self.editedRange
            if NSMaxRange(before) >= editedRange.location { before.length = max(0, before.length + delta) }
            self.editedRange = NSUnionRange(before, now)
            changeInLength += delta
        }
        self.editedMask.formUnion(editedMask)
        if _editingDepth == 0 { processEditing() }
    }

    /// Tells the delegate, the observers and the layout managers about the
    /// edits recorded, and forgets them.
    open func processEditing() {
        let mask = editedMask, range = editedRange, delta = changeInLength
        guard !mask.isEmpty else { return }
        delegate?.textStorage(self, willProcessEditing: mask, range: range, changeInLength: delta)
        NotificationCenter.default.post(name: NSTextStorage.willProcessEditingNotification, object: self)
        delegate?.textStorage(self, didProcessEditing: mask, range: range, changeInLength: delta)
        NotificationCenter.default.post(name: NSTextStorage.didProcessEditingNotification, object: self)
        editedMask = []
        editedRange = NSRange(location: NSNotFound, length: 0)
        changeInLength = 0
        for manager in _layoutManagers {
            manager.processEditing(for: self, edited: mask, range: range, changeInLength: delta, invalidatedRange: range)
        }
    }

    open override func beginEditing() {
        _editingDepth += 1
        super.beginEditing()
    }

    open override func endEditing() {
        super.endEditing()
        _editingDepth = max(0, _editingDepth - 1)
        if _editingDepth == 0 { processEditing() }
    }

    private func _edit(_ mask: EditActions, _ range: NSRange, _ delta: Int, _ body: () -> Void) {
        _mutating += 1
        body()
        _mutating -= 1
        if _mutating == 0 { edited(mask, range: range, changeInLength: delta) }
    }

    open override func replaceCharacters(in range: NSRange, with str: String) {
        _edit(.editedCharacters, range, (str as NSString).length - range.length) {
            super.replaceCharacters(in: range, with: str)
        }
    }

    open override func replaceCharacters(in range: NSRange, with attrString: NSAttributedString) {
        _edit([.editedCharacters, .editedAttributes], range, attrString.length - range.length) {
            super.replaceCharacters(in: range, with: attrString)
        }
    }

    open override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        _edit(.editedAttributes, range, 0) { super.setAttributes(attrs, range: range) }
    }

    open override func addAttribute(_ name: NSAttributedString.Key, value: Any, range: NSRange) {
        _edit(.editedAttributes, range, 0) { super.addAttribute(name, value: value, range: range) }
    }

    open override func addAttributes(_ attrs: [NSAttributedString.Key: Any], range: NSRange) {
        _edit(.editedAttributes, range, 0) { super.addAttributes(attrs, range: range) }
    }

    open override func removeAttribute(_ name: NSAttributedString.Key, range: NSRange) {
        _edit(.editedAttributes, range, 0) { super.removeAttribute(name, range: range) }
    }

    open override func insert(_ attrString: NSAttributedString, at loc: Int) {
        _edit([.editedCharacters, .editedAttributes], NSRange(location: loc, length: 0), attrString.length) {
            super.insert(attrString, at: loc)
        }
    }

    open override func append(_ attrString: NSAttributedString) {
        _edit([.editedCharacters, .editedAttributes], NSRange(location: length, length: 0), attrString.length) {
            super.append(attrString)
        }
    }

    open override func deleteCharacters(in range: NSRange) {
        _edit(.editedCharacters, range, -range.length) { super.deleteCharacters(in: range) }
    }

    open override func setAttributedString(_ attrString: NSAttributedString) {
        _edit([.editedCharacters, .editedAttributes], NSRange(location: 0, length: length), attrString.length - length) {
            super.setAttributedString(attrString)
        }
    }
}

/// Is told about a text storage's edits.
///
/// Every requirement is optional in Apple's protocol and has a default here.
public protocol NSTextStorageDelegate: NSObjectProtocol {
    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorage.EditActions,
                     range editedRange: NSRange, changeInLength delta: Int)
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                     range editedRange: NSRange, changeInLength delta: Int)
}

extension NSTextStorageDelegate {
    public func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorage.EditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {}
    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {}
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

    /// A change to the size, the padding or the tracking lays the text out
    /// again, and the container's text view shows it in its editor.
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

    /// The layout manager lays the text out again, and the text view shows
    /// the change: a view whose text it lays out resizes with it. Text with no
    /// text view is laid out on any thread, without waiting for the main one:
    /// it may itself be waiting for text laid out on several threads.
    private func _layoutDidChange() {
        _layoutManager?.textContainerChangedGeometry(self)
        guard _textView != nil else { return }
        _onMain { [weak self] in
            guard let self, let textView = _textView, textView.textContainer === self else { return }
            textView._pushEditorState()
            if textView._laysOutText { textView._textDidChangeSize() }
        }
    }

    open var layoutManager: NSLayoutManager? { _layoutManager }

    /// Puts `newLayoutManager` in the place of the container's layout
    /// manager: it takes that layout manager's text containers, in their
    /// order, and its text storage, so that the text views of those
    /// containers lay their text out through it. A container with no layout
    /// manager is added to `newLayoutManager`.
    open func replaceLayoutManager(_ newLayoutManager: NSLayoutManager) {
        guard let old = _layoutManager else { return newLayoutManager.addTextContainer(self) }
        guard old !== newLayoutManager else { return }
        for container in old.textContainers { newLayoutManager.addTextContainer(container) }
        if let storage = old.textStorage {
            storage.addLayoutManager(newLayoutManager)
            storage.removeLayoutManager(old)
        }
    }

    /// The text view that displays the container.
    @preconcurrency @MainActor open var textView: NSTextView? { _textView }

    open var isSimpleRectangularTextContainer: Bool { exclusionPaths.isEmpty }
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
// drawn, and on any thread but the main one, which the platform's text
// measurement would have to wait for.

extension NSAttributedString {
    /// Whether Core Graphics's text engine measures, not the platform.
    private var _isMeasuredByCoreGraphics: Bool { NSGraphicsContext._drawingCG != nil || !Thread.isMainThread }

    /// The size the string takes when drawn without a width to wrap in. The
    /// white space a line ends in counts, as in every line AppKit measures;
    /// the platform's text elements leave it out.
    public func size() -> NSSize {
        var size = NSSize.zero
        if _isMeasuredByCoreGraphics {
            let text = _cgText
            size = CGContext.measureText(text.runs, options: text.options, proposed: _NSTextLayout.unconstrained)
        } else {
            size = _NSTextLayout(self).size(proposed: _NSTextLayout.unconstrained)
        }
        size.width = max(size.width, _widthWithTrailingWhiteSpace)
        return size
    }

    /// The unwrapped string's width with the white space its lines end in, or
    /// zero when none does. Only Core Graphics's text engine measures it.
    private var _widthWithTrailingWhiteSpace: CGFloat {
        let endsInWhiteSpace = string.split(whereSeparator: \.isNewline).contains { $0.last?.isWhitespace == true }
        guard endsInWhiteSpace else { return 0 }
        let text = _cgText
        return CGContext.measureText(text.runs, options: text.options, proposed: _NSTextLayout.unconstrained,
                                     countsTrailingWhitespace: true).width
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
    /// line's baseline, so for one line `minY` is the descent, negated. The
    /// white space a line ends in counts where the string does not wrap.
    public func boundingRect(with size: NSSize, options: NSStringDrawingOptions = [], context: NSStringDrawingContext? = nil) -> NSRect {
        var bounds = _isMeasuredByCoreGraphics
            ? _cgBoundingRect(_cgText, with: size, options: options)
            : _boundingRect(_NSTextLayout(self), with: size, options: options)
        if !options.contains(.usesLineFragmentOrigin) || size.width <= 0 {
            bounds.size.width = max(bounds.width, _widthWithTrailingWhiteSpace)
        }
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
