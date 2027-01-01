import FoundationCompat
import ShimSupport
import WSUPlatform

/// Gives `NSText` a `delegate` that `NSTextView` can redeclare with its own
/// delegate type. See `_NSWindowDelegateSlot` for why this is a protocol.
@preconcurrency @MainActor public protocol _NSTextDelegateSlot: AnyObject {}

extension _NSTextDelegateSlot where Self: NSText {
    /// The object that is told about, and can veto, edits.
    public var delegate: (any NSTextDelegate)? {
        get { _delegateSlot as? NSTextDelegate }
        set { _delegateSlot = newValue }
    }
}

/// The abstract interface of a view that displays and edits text.
@preconcurrency @MainActor open class NSText: NSView, _NSTextDelegateSlot {
    public nonisolated static let didBeginEditingNotification = NSNotification.Name("NSTextDidBeginEditingNotification")
    public nonisolated static let didEndEditingNotification = NSNotification.Name("NSTextDidEndEditingNotification")
    public nonisolated static let didChangeNotification = NSNotification.Name("NSTextDidChangeNotification")

    weak var _delegateSlot: AnyObject?

    /// The text, without attributes.
    open var string: String = ""

    open var isEditable: Bool = true
    open var isSelectable: Bool = true
    open var isRichText: Bool = true
    open var importsGraphics: Bool = false
    open var isFieldEditor: Bool = false
    open var usesFontPanel: Bool = true
    open var drawsBackground: Bool = true
    open var backgroundColor: NSColor? = .textBackgroundColor
    open var textColor: NSColor? = .textColor
    open var font: NSFont?
    open var alignment: NSTextAlignment = .natural
    open var baseWritingDirection: NSWritingDirection = .natural
    open var isHorizontallyResizable: Bool = false
    open var isVerticallyResizable: Bool = true
    open var minSize: NSSize = .zero
    open var maxSize: NSSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    /// The selected characters, or the insertion point when the length is zero.
    open var selectedRange: NSRange {
        get { _selection }
        set { _selection = newValue }
    }

    /// Where the selection is kept. `NSTextView` has `selectedRange()` as a
    /// method, so it cannot override the property of that name; it overrides
    /// this instead.
    var _selection: NSRange {
        get { _storedSelection }
        set { _storedSelection = newValue }
    }

    private var _storedSelection = NSRange(location: 0, length: 0)

    open override var acceptsFirstResponder: Bool { isSelectable }
    open override var isFlipped: Bool { true }

    open func replaceCharacters(in range: NSRange, with string: String) {
        self.string = (self.string as NSString).replacingCharacters(in: range, with: string)
    }

    open func setTextColor(_ color: NSColor?, range: NSRange) { unimplemented() }
    open func setFont(_ font: NSFont, range: NSRange) { unimplemented() }

    /// Resizes the view to fit its text, within `minSize` and `maxSize`.
    open func sizeToFit() { unimplemented() }
    open func scrollRangeToVisible(_ range: NSRange) { unimplemented() }

    // MARK: Standard actions

    open func copy(_ sender: Any?) { unimplemented() }
    open func cut(_ sender: Any?) { unimplemented() }
    open func paste(_ sender: Any?) { unimplemented() }
    open func delete(_ sender: Any?) { unimplemented() }
    open func copyFont(_ sender: Any?) { unimplemented() }
    open func pasteFont(_ sender: Any?) { unimplemented() }
    open func copyRuler(_ sender: Any?) { unimplemented() }
    open func pasteRuler(_ sender: Any?) { unimplemented() }
    open func changeFont(_ sender: Any?) { unimplemented() }
    open func alignLeft(_ sender: Any?) { alignment = .left }
    open func alignCenter(_ sender: Any?) { alignment = .center }
    open func alignRight(_ sender: Any?) { alignment = .right }
    open func underline(_ sender: Any?) { unimplemented() }
    open func superscript(_ sender: Any?) { unimplemented() }
    open func `subscript`(_ sender: Any?) { unimplemented() }
    open func unscript(_ sender: Any?) { unimplemented() }
    open func checkSpelling(_ sender: Any?) { unimplemented() }
    open func showGuessPanel(_ sender: Any?) { unimplemented() }
    open func toggleRuler(_ sender: Any?) { unimplemented() }

    open override func selectAll(_ sender: Any?) {
        selectedRange = NSRange(location: 0, length: (string as NSString).length)
    }
}

/// Receives a text object's editing notifications.
///
/// Every requirement is optional in Apple's protocol and has a default here.
@preconcurrency @MainActor public protocol NSTextDelegate: NSObjectProtocol {
    func textShouldBeginEditing(_ textObject: NSText) -> Bool
    func textShouldEndEditing(_ textObject: NSText) -> Bool
    func textDidBeginEditing(_ notification: Notification)
    func textDidEndEditing(_ notification: Notification)
    func textDidChange(_ notification: Notification)
}

extension NSTextDelegate {
    public func textShouldBeginEditing(_ textObject: NSText) -> Bool { true }
    public func textShouldEndEditing(_ textObject: NSText) -> Bool { true }
    public func textDidBeginEditing(_ notification: Notification) {}
    public func textDidEndEditing(_ notification: Notification) {}
    public func textDidChange(_ notification: Notification) {}
}

/// A view that displays and edits text laid out by the text system.
@preconcurrency @MainActor open class NSTextView: NSText, NSUserInterfaceValidations {
    public nonisolated static let didChangeSelectionNotification = NSNotification.Name("NSTextViewDidChangeSelectionNotification")
    public nonisolated static let didChangeTypingAttributesNotification = NSNotification.Name("NSTextViewDidChangeTypingAttributesNotification")

    // MARK: Creating a text view

    /// A text view with a new text container, layout manager and text storage.
    public override init(frame frameRect: NSRect) {
        let container = NSTextContainer(size: NSSize(width: frameRect.width, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        _storage = NSTextStorage(string: "")
        _storage.addLayoutManager(layoutManager)
        textContainer = container
        super.init(frame: frameRect)
        container._textView = self
        // A text view starts no smaller than it was made: as it grows and
        // shrinks with its text, the frame it was given is its least.
        minSize = frameRect.size
        updateDragTypeRegistration()
    }

    /// A text view that displays `container`, which the caller has connected
    /// to a layout manager and a text storage.
    public init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        _storage = container?.layoutManager?.textStorage ?? NSTextStorage(string: "")
        textContainer = container
        super.init(frame: frameRect)
        container?._textView = self
        minSize = frameRect.size
        updateDragTypeRegistration()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// A scroll view with a text view as its document view, set up to wrap
    /// and scroll vertically.
    open class func scrollableTextView() -> NSScrollView {
        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: .zero)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        return scroll
    }

    // MARK: The text system

    var _storage: NSTextStorage

    open var textContainer: NSTextContainer?
    open var layoutManager: NSLayoutManager? { textContainer?.layoutManager }
    open var textStorage: NSTextStorage? { _storage }

    /// The undo manager the view registers its edits with and that Undo
    /// acts on while it is first responder: the delegate's
    /// (`undoManager(for:)`), or else the responder chain's, the window's.
    open override var undoManager: UndoManager? {
        if let manager = delegate?.undoManager(for: self) { return manager }
        return super.undoManager
    }

    /// The text. Setting it is not an edit: the delegate is not told.
    open override var string: String {
        get { _storage.string }
        set {
            _storage.replaceCharacters(in: NSRange(location: 0, length: _storage.length), with: newValue)
            _textDidChangeByProgram()
        }
    }

    /// The space between the view's edges and its text container: above
    /// and below the text, and at each side, where the container's line
    /// fragment padding is added (see `_platformTextInsets`).
    open var textContainerInset: NSSize = .zero {
        didSet { if textContainerInset != oldValue { _pushEditorState() } }
    }
    open var textContainerOrigin: NSPoint { NSPoint(x: textContainerInset.width, y: textContainerInset.height) }

    // MARK: The delegate

    /// The text view's delegate. It shares one slot with `NSText.delegate`.
    open var delegate: (any NSTextViewDelegate)? {
        get { _delegateSlot as? NSTextViewDelegate }
        set { _delegateSlot = newValue }
    }

    // MARK: Selection

    private var _selectedRanges: [NSRange] = [NSRange(location: 0, length: 0)]

    override var _selection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }

    open func selectedRange() -> NSRange { _selectedRanges.first ?? NSRange(location: 0, length: 0) }

    open func setSelectedRange(_ charRange: NSRange) {
        setSelectedRanges([NSValue(range: charRange)])
    }

    open var selectedRanges: [NSValue] {
        get { _selectedRanges.map { NSValue(range: $0) } }
        set { setSelectedRanges(newValue) }
    }

    /// Sets the selection, kept within the text. The platform's editor
    /// shows the first range, which is all it can show.
    open func setSelectedRanges(_ ranges: [NSValue]) {
        let length = _storage.length
        let new = ranges.isEmpty ? [NSRange(location: 0, length: 0)] : ranges.map { range -> NSRange in
            let value = range.rangeValue
            let location = min(max(0, value.location), length)
            return NSRange(location: location, length: min(max(0, value.length), length - location))
        }
        if let field = _editorField, let first = new.first, field.selection != first { field.selection = first }
        guard new != _selectedRanges else { return }
        _selectedRanges = new
        if _drawsText { needsDisplay = true }
        _selectionMovedForUndo(to: new)
        let notification = Notification(name: NSTextView.didChangeSelectionNotification, object: self)
        delegate?.textViewDidChangeSelection(notification)
        NotificationCenter.default.post(notification)
    }

    open override func selectAll(_ sender: Any?) {
        setSelectedRange(NSRange(location: 0, length: _storage.length))
    }

    /// The range that typing would replace, or a range whose location is
    /// `NSNotFound` when the text cannot be edited.
    open var rangeForUserTextChange: NSRange {
        isEditable ? selectedRange() : NSRange(location: NSNotFound, length: 0)
    }

    open var selectedTextAttributes: [NSAttributedString.Key: Any] = [:] {
        didSet { if _drawsText { needsDisplay = true } }
    }
    open var markedTextAttributes: [NSAttributedString.Key: Any]?
    /// How links are shown: AppKit's link colour, underlined, with the
    /// pointing hand over them, unless set otherwise.
    open var linkTextAttributes: [NSAttributedString.Key: Any]? = NSTextView._defaultLinkTextAttributes {
        didSet { if _drawsText { needsDisplay = true } }
    }

    /// The attributes typed text takes: the text's one font and colour,
    /// which setting them changes. Other attributes are not kept.
    open var typingAttributes: [NSAttributedString.Key: Any] {
        get {
            var attributes: [NSAttributedString.Key: Any] = [.font: _shownFont]
            if let textColor { attributes[.foregroundColor] = textColor }
            return attributes
        }
        set {
            if let font = newValue[.font] as? NSFont { self.font = font }
            if let color = newValue[.foregroundColor] as? NSColor { textColor = color }
        }
    }

    open var insertionPointColor: NSColor = .textColor
    open var defaultParagraphStyle: NSParagraphStyle?

    // MARK: Editing

    /// Inserts text as typing does, replacing `replacementRange` or, when its
    /// location is `NSNotFound`, the selection: the delegate may refuse the
    /// change and is told of it, and the insertion point ends up after the
    /// new text. A view that is not editable beeps.
    ///
    /// With marked text, as `NSTextInputClient` has it: a replacement range
    /// whose location is `NSNotFound` replaces the marked text, which is
    /// then committed as this text; any other range commits the marked text
    /// first. A view that allows undo registers the edit
    /// (Controls/TextUndo.swift).
    open func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? "\(string)"
        if hasMarkedText(), replacementRange.location != NSNotFound { unmarkText() }
        let replacesMarkedText = hasMarkedText()
        let length = _storage.length
        let requested = replacementRange.location != NSNotFound ? replacementRange
            : replacesMarkedText ? _markedRange : selectedRange()
        let location = min(max(0, requested.location), length)
        let range = NSRange(location: location, length: min(max(0, requested.length), length - location))
        guard isEditable else {
            NSSound.beep()
            return
        }
        guard _beginEditingIfNeeded(), shouldChangeText(in: range, replacementString: text) else { return }
        // Marked text was never registered for undo: the edit replaces what
        // was there before the composition began.
        let replaced = replacesMarkedText ? (_markingOriginal ?? "") : (_storage.string as NSString).substring(with: range)
        if replacesMarkedText { _clearMarking() }
        _isEditingText = true
        defer { _isEditingText = false }
        _storage.replaceCharacters(in: range, with: text)
        _restyleStorage()
        if let field = _editorField {
            // As typing: the platform records it in its own undo history.
            field.selection = range
            field.insert(text)
        }
        _registerUndo(location: range.location, replaced: replaced, newLength: (text as NSString).length)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        _textDidChangeSize()
    }

    /// Typing a key that types text, as `interpretKeyEvents(_:)` sends it.
    open override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // MARK: Accessibility
    //
    // What an assistive application reads and changes: the text is the
    // view's value. Setting the value, or the selected text, of a view that
    // can be edited is an edit, as the user's is: the delegate may refuse it
    // and is told of it, and it is undone by itself.

    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .textArea }

    /// The text, a bullet for each character of a secure one.
    open override func accessibilityValue() -> Any? {
        if !isEditable, let value = _accessibility.value { return value }
        return _isSecure ? String(repeating: "\u{2022}", count: string.count) : string
    }

    /// Replaces the whole text. A view that cannot be edited keeps its text,
    /// and the value as what is read in its place.
    open override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard isEditable else { return super.setAccessibilityValue(accessibilityValue) }
        let text = (accessibilityValue as? NSAttributedString)?.string ?? accessibilityValue as? String ?? ""
        _editThroughAccessibility(text, in: NSRange(location: 0, length: _storage.length))
    }

    open override func accessibilitySelectedText() -> String? {
        _isSecure ? nil : (string as NSString).substring(with: selectedRange())
    }

    /// Replaces the selection, or inserts at the insertion point.
    open override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        guard isEditable else { return }
        _editThroughAccessibility(accessibilitySelectedText ?? "", in: selectedRange())
    }

    open override func accessibilitySelectedTextRange() -> NSRange { selectedRange() }
    open override func setAccessibilitySelectedTextRange(_ accessibilitySelectedTextRange: NSRange) {
        setSelectedRange(accessibilitySelectedTextRange)
    }

    private func _editThroughAccessibility(_ text: String, in range: NSRange) {
        // The marked text is committed first, which moves no text.
        unmarkText()
        _breakTypingUndo()
        insertText(text, replacementRange: range)
        _breakTypingUndo()
    }

    // MARK: Marked text
    //
    // Text an input method is still composing, as `NSTextInputClient` has
    // it. The platform's editor composes text itself and hands over only
    // what is committed, so marked text comes only from these calls, made by
    // app code and tests. It is in the text storage and reaches the editor
    // as text; the next `setMarkedText` or `insertText` replaces it, and
    // `unmarkText()` commits it. Its attributes (`markedTextAttributes`)
    // are not shown: the editor shows one font and colour.

    /// Whether the view has marked text.
    open func hasMarkedText() -> Bool { _markedRange.location != NSNotFound }

    /// The marked text's range, or a range whose location is `NSNotFound`.
    open func markedRange() -> NSRange { _markedRange }

    /// Commits the marked text: it stays, is no longer marked, and is one
    /// edit for undo, of the text that was there before the composition
    /// began. Without marked text, nothing happens.
    open func unmarkText() {
        guard hasMarkedText() else { return }
        let committed = _markedRange
        let original = _markingOriginal ?? ""
        _clearMarking()
        _registerUndo(location: committed.location, replaced: original, newLength: committed.length)
    }

    /// Replaces the marked text, or the selection when there is none, with
    /// text an input method is still composing, which becomes the marked
    /// text (empty text leaves none: the composition was removed); the
    /// selection is `selectedRange`, from the start of the new text. The
    /// delegate may refuse the change and is told of it, as for typing.
    ///
    /// Apple's protocol says `replacementRange` is "computed from the
    /// beginning of the marked text"; here, as in Apple's text view, a range
    /// whose location is not `NSNotFound` is a range of the whole text. A
    /// range other than the marked text's commits the marked text first.
    /// Marking registers nothing for undo; committing does.
    open func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? "\(string)"
        let length = _storage.length
        var range = replacementRange.location != NSNotFound ? replacementRange
            : hasMarkedText() ? _markedRange : self.selectedRange()
        range.location = min(max(0, range.location), length)
        range.length = min(max(0, range.length), length - range.location)
        if hasMarkedText(), range != _markedRange { unmarkText() }
        guard isEditable else {
            NSSound.beep()
            return
        }
        guard _beginEditingIfNeeded(), shouldChangeText(in: range, replacementString: text) else { return }
        if !hasMarkedText() {
            // A composition begins: the typing before it is undone apart.
            _breakTypingUndo()
            _markingOriginal = (_storage.string as NSString).substring(with: range)
        }
        _isEditingText = true
        defer { _isEditingText = false }
        _storage.replaceCharacters(in: range, with: text)
        _restyleStorage()
        if let field = _editorField, field.text != _storage.string { field.text = _storage.string }
        let newLength = (text as NSString).length
        if newLength > 0 {
            _markedRange = NSRange(location: range.location, length: newLength)
        } else {
            // Nothing is composed any more: what it replaced is gone, which
            // is an edit if there was something.
            let original = _markingOriginal ?? ""
            _clearMarking()
            if !original.isEmpty { _registerUndo(location: range.location, replaced: original, newLength: 0) }
        }
        didChangeText()
        let caret = min(max(0, selectedRange.location), newLength)
        setSelectedRange(NSRange(location: range.location + caret, length: min(max(0, selectedRange.length), newLength - caret)))
        _textDidChangeSize()
    }

    /// No attribute of marked text is shown.
    open func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    /// The text of the part of the range that is in the text, or nil when
    /// none is.
    open func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let length = _storage.length
        guard range.location >= 0, range.location < length || (range.location == length && range.length == 0) else {
            actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
            return nil
        }
        let inside = NSRange(location: range.location, length: min(max(0, range.length), length - range.location))
        actualRange?.pointee = inside
        return _storage.attributedSubstring(from: inside)
    }

    /// The rectangle, on the screen, of the range's characters on its first
    /// line; with no width at the insertion point an empty range is.
    open func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let layoutManager, let container = textContainer else { return .zero }
        let length = _storage.length
        let start = min(max(0, range.location), length)
        let clamped = NSRange(location: start, length: min(max(0, range.length), length - start))
        var line = NSRect.zero, characters = clamped
        if clamped.length > 0 {
            layoutManager.enumerateEnclosingRects(forGlyphRange: clamped, withinSelectedGlyphRange: clamped, in: container) { rect, stop in
                line = rect
                stop.pointee = true
            }
            // As high as the line is where the platform's editor shows it.
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: start, effectiveRange: nil)
            line.origin.y = fragment.minY
            line.size.height = fragment.height
            layoutManager.enumerateLineFragments(forGlyphRange: clamped) { _, _, _, onLine, stop in
                characters = NSIntersectionRange(clamped, onLine)
                stop.pointee = true
            }
        } else if start == length, !layoutManager.extraLineFragmentRect.isEmpty {
            line = layoutManager.extraLineFragmentUsedRect
            line.size.width = 0
        } else {
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: min(start, max(0, length - 1)), effectiveRange: nil)
            line = NSRect(x: fragment.minX + layoutManager.location(forGlyphAt: start).x, y: fragment.minY, width: 0, height: fragment.height)
        }
        actualRange?.pointee = characters.length > 0 ? characters : clamped
        return window.convertToScreen(convert(line.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), to: nil))
    }

    /// The character under a point on the screen, or `NSNotFound`.
    open func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        let index = characterIndexForInsertion(at: convert(window.convertPoint(fromScreen: point), from: nil))
        // The insertion point nearest is on one side of the character or the other.
        return [index, index - 1].first { candidate in
            candidate >= 0 && candidate < _storage.length
                && firstRect(forCharacterRange: NSRange(location: candidate, length: 1), actualRange: nil).contains(point)
        } ?? NSNotFound
    }

    /// Puts back what the marked text replaced, which is no longer marked,
    /// registering nothing: Escape during a composition, as an input method
    /// cancels it, and its context's `discardMarkedText()`.
    func _discardMarkedText() {
        guard hasMarkedText() else { return }
        let range = _markedRange
        let original = _markingOriginal ?? ""
        _clearMarking()
        _isEditingText = true
        defer { _isEditingText = false }
        _storage.replaceCharacters(in: range, with: original)
        _restyleStorage()
        if let field = _editorField, field.text != _storage.string { field.text = _storage.string }
        didChangeText()
        setSelectedRange(NSRange(location: range.location + (original as NSString).length, length: 0))
        _textDidChangeSize()
    }

    /// Forgets the marked text, which stays as plain text.
    func _clearMarking() {
        _markedRange = NSRange(location: NSNotFound, length: 0)
        _markingOriginal = nil
    }

    var _markedRange = NSRange(location: NSNotFound, length: 0)
    /// The text the composition replaced, for undo when it is committed.
    var _markingOriginal: String?

    open func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard isEditable else { return false }
        return delegate?.textView(self, shouldChangeTextIn: affectedCharRange, replacementString: replacementString) ?? true
    }

    /// Tells the delegate and observers that the text changed.
    open func didChangeText() {
        let notification = Notification(name: NSText.didChangeNotification, object: self)
        delegate?.textDidChange(notification)
        NotificationCenter.default.post(notification)
    }

    /// Typing from now on is undone apart from the typing before it.
    open func breakUndoCoalescing() { _breakTypingUndo() }

    // Undo state (Controls/TextUndo.swift).
    var _typingUndo: _NSTextTypingUndo?
    /// The name the edit being made is undone under; nil for typing.
    var _undoActionName: String?
    /// The view is making an edit, whose selection change is part of it.
    var _isEditingText = false
    /// The view is registering with its undo manager.
    var _isRegisteringUndo = false

    open var allowsUndo: Bool = false
    open var isAutomaticQuoteSubstitutionEnabled: Bool = false
    open var isAutomaticDashSubstitutionEnabled: Bool = false
    open var isAutomaticSpellingCorrectionEnabled: Bool = false
    open var isAutomaticTextReplacementEnabled: Bool = false
    open var isAutomaticTextCompletionEnabled: Bool = false
    open var isAutomaticLinkDetectionEnabled: Bool = false
    open var isAutomaticDataDetectionEnabled: Bool = false
    open var isContinuousSpellCheckingEnabled: Bool = false
    open var isGrammarCheckingEnabled: Bool = false
    open var smartInsertDeleteEnabled: Bool = true
    open var usesFindPanel: Bool = false
    open var usesFindBar: Bool = false
    open var isIncrementalSearchingEnabled: Bool = false
    open var usesRuler: Bool = false
    open var isRulerVisible: Bool = false
    open var usesInspectorBar: Bool = false
    open var displaysLinkToolTips: Bool = true
    open var allowsImageEditing: Bool = false
    open var allowsDocumentBackgroundColorChange: Bool = false

    open func toggleContinuousSpellChecking(_ sender: Any?) {
        isContinuousSpellCheckingEnabled.toggle()
    }

    open func toggleGrammarChecking(_ sender: Any?) { isGrammarCheckingEnabled.toggle() }
    open func toggleAutomaticSpellingCorrection(_ sender: Any?) { isAutomaticSpellingCorrectionEnabled.toggle() }
    open func toggleSmartInsertDelete(_ sender: Any?) { smartInsertDeleteEnabled.toggle() }
    open func toggleAutomaticQuoteSubstitution(_ sender: Any?) { isAutomaticQuoteSubstitutionEnabled.toggle() }
    open func toggleAutomaticDashSubstitution(_ sender: Any?) { isAutomaticDashSubstitutionEnabled.toggle() }
    open func toggleAutomaticLinkDetection(_ sender: Any?) { isAutomaticLinkDetectionEnabled.toggle() }
    open func toggleAutomaticDataDetection(_ sender: Any?) { isAutomaticDataDetectionEnabled.toggle() }
    open func toggleAutomaticTextReplacement(_ sender: Any?) { isAutomaticTextReplacementEnabled.toggle() }
    /// The system's substitutions panel, which Windows does not have.
    open func orderFrontSubstitutionsPanel(_ sender: Any?) { unimplemented() }

    open func performFindPanelAction(_ sender: Any?) { unimplemented() }

    /// The text finder of the view's find bar, made when it is first used
    /// (TextKit/TextFinder.swift).
    var _textFinder: NSTextFinder?

    /// Performs the text finder action the sender's tag names in the find
    /// bar of the scroll view that shows the view, when the view uses the
    /// find bar. The find panel is not there on Windows. A view that uses
    /// neither passes the action on.
    open override func performTextFinderAction(_ sender: Any?) {
        if usesFindBar {
            _performTextFinderAction(sender)
        } else if usesFindPanel {
            unimplemented("the find panel")
        } else {
            super.performTextFinderAction(sender)
        }
    }

    // MARK: Pasteboard

    /// The types the view can read from a pasteboard, most preferred first.
    open var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        isRichText ? [.rtfd, .rtf, .html, .string] : [.string]
    }

    /// The types the view can write to a pasteboard, most preferred first.
    open var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        isRichText ? [.rtfd, .rtf, .string] : [.string]
    }

    open func preferredPasteboardType(from availableTypes: [NSPasteboard.PasteboardType], restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?) -> NSPasteboard.PasteboardType? {
        readablePasteboardTypes.first { availableTypes.contains($0) && (allowedTypes?.contains($0) ?? true) }
    }

    /// Replaces the selection with the pasteboard's best readable type.
    @discardableResult
    open func readSelection(from pboard: NSPasteboard) -> Bool {
        guard let type = preferredPasteboardType(from: pboard.types ?? [], restrictedToTypesFrom: nil) else { return false }
        return readSelection(from: pboard, type: type)
    }

    /// Replaces the selection, as typing would, with the pasteboard's text
    /// of a type: plain text, the paths of file URLs, one per line, or the
    /// text of RTF or HTML. The editor shows one font and colour, so rich
    /// text's own formatting is not kept; reading RTFD traps.
    @discardableResult
    open func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let text: String?
        switch type {
        case .string:
            text = pboard.string(forType: .string)
        case .fileURL:
            let urls = pboard.readObjects(forClasses: [NSURL.self], options: nil)?.compactMap { $0 as? URL } ?? []
            // A file's path as app code sees one, in a Mac app's form (Docs/path-form.md).
            text = urls.isEmpty ? nil : urls.map { $0.isFileURL ? $0._wsuPath : $0.absoluteString }.joined(separator: "\n")
        case .rtf:
            text = pboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }?.string
        case .html:
            text = pboard.data(forType: .html).flatMap { NSAttributedString(html: $0, documentAttributes: nil) }?.string
        case .rtfd:
            unimplemented("reading RTFD into a text view")
        default:
            text = nil
        }
        guard let text, isEditable else { return false }
        insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return true
    }

    /// Writes the selected text. The text system holds plain text, so that
    /// is the one type written; asked for another, nothing is written.
    @discardableResult
    open func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        let range = selectedRange()
        guard range.length > 0 else { return false }
        return pboard.setString((_storage.string as NSString).substring(with: range), forType: .string)
    }

    @discardableResult
    open func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard types.contains(.string), selectedRange().length > 0 else { return false }
        pboard.declareTypes([.string], owner: nil)
        return writeSelection(to: pboard, type: .string)
    }

    open override func paste(_ sender: Any?) {
        _withUndoActionName("Paste") { _ = readSelection(from: .general) }
    }

    open func pasteAsPlainText(_ sender: Any?) {
        _withUndoActionName("Paste") { _ = readSelection(from: .general, type: .string) }
    }

    open func pasteAsRichText(_ sender: Any?) {
        _withUndoActionName("Paste") { _ = readSelection(from: .general, type: .rtf) }
    }

    /// Copies the selection to the general pasteboard, in the types the
    /// view writes (`writablePasteboardTypes`, with
    /// `writeSelection(to:types:)`). A secure field's editor copies nothing.
    open override func copy(_ sender: Any?) {
        guard selectedRanges.contains(where: { $0.rangeValue.length > 0 }), !_isSecure else { return }
        writeSelection(to: .general, types: writablePasteboardTypes)
    }

    open override func cut(_ sender: Any?) {
        guard selectedRange().length > 0, isEditable else { return }
        copy(sender)
        _withUndoActionName("Cut") { delete(sender) }
    }

    /// Deletes the selected text, as typing would, undone as "Delete".
    open override func delete(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        _withUndoActionName("Delete") { insertText("", replacementRange: selectedRange()) }
    }

    /// Whether the editor works on a secure field's text.
    var _isSecure: Bool { false }

    // MARK: Dropped text
    //
    // An editable text view takes a drop of a type it accepts as AppKit's
    // does: the dropped text goes in where it was dropped, and is selected.
    // These are the calls AppKit makes on a dragging destination, and that
    // app code forwarding a drag to the view makes. As AppKit's, a text view
    // registers for its drag types while it is editable and rich text
    // (`updateDragTypeRegistration()`); the platform's editor takes no drops
    // of its own.

    /// The types the view takes dropped: file URLs, whose paths it inserts,
    /// when it imports files (`importsGraphics`), then the types it can read.
    open var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let readable = readablePasteboardTypes
        return importsGraphics ? [.fileURL] + readable.filter { $0 != .fileURL } : readable
    }

    /// Registers the text views of the view's layout manager for their
    /// `acceptableDragTypes` while the view is editable and rich text, and
    /// unregisters them otherwise. A text view calls it when it is made and
    /// when it becomes, or stops being, editable or rich text, or importing
    /// files.
    open func updateDragTypeRegistration() {
        var views = layoutManager?.textContainers.compactMap(\.textView) ?? []
        if !views.contains(where: { $0 === self }) { views.append(self) }
        for view in views {
            view.unregisterDraggedTypes()
            if isEditable && isRichText { view.registerForDraggedTypes(view.acceptableDragTypes) }
        }
    }

    /// What a drop of `type` would do: copy, where the source allows it,
    /// else what the source leaves to the destination. A drag out of the
    /// view itself, which AppKit moves, is the platform editor's.
    open func dragOperation(for dragInfo: any NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        let allowed = dragInfo.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        if allowed.contains(.generic) { return .generic }
        return []
    }

    /// The type a drop would insert, or nil when the view takes none.
    private func _dropType(_ sender: any NSDraggingInfo) -> NSPasteboard.PasteboardType? {
        guard isEditable else { return nil }
        return sender.draggingPasteboard.availableType(from: acceptableDragTypes)
    }

    private func _dropOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let type = _dropType(sender) else { return [] }
        return dragOperation(for: sender, type: type)
    }

    open override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { _dropOperation(sender) }
    open override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { _dropOperation(sender) }
    open override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !_dropOperation(sender).isEmpty }

    /// Inserts the dropped text where it was dropped, as typing would, and
    /// selects it.
    open override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let type = _dropType(sender) else { return false }
        let location = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        let before = _storage.length
        setSelectedRange(NSRange(location: location, length: 0))
        guard readSelection(from: sender.draggingPasteboard, type: type) else { return false }
        setSelectedRange(NSRange(location: location, length: max(0, _storage.length - before)))
        return true
    }

    /// The place for an insertion point nearest `point`, in the view's
    /// coordinates: on the line at the point's height (the first line above
    /// the text, the end below it), between the characters nearest along
    /// the line, before a line's closing line break.
    ///
    /// Lines are the layout manager's (the editor's own, for a text view in
    /// a window); along a line, the characters' widths are measured in the
    /// typing attributes.
    open func characterIndexForInsertion(at point: NSPoint) -> Int {
        let length = _storage.length
        guard length > 0, let layoutManager else { return 0 }
        if _ownEditor == nil, let container = textContainer {
            // The layout manager's own lines.
            var fraction: CGFloat = 0
            let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            let index = layoutManager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            guard index < length else { return length }
            let character = (_storage.string as NSString).rangeOfComposedCharacterSequence(at: index)
            return fraction > 0.5 ? min(length, NSMaxRange(character)) : character.location
        }
        let y = point.y - textContainerOrigin.y
        func line(_ index: Int) -> NSRect { layoutManager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil) }
        /// The least index in `range` for which `test` holds, which holds
        /// for every index after it; `range.upperBound` when it holds for none.
        func first(in range: Range<Int>, where test: (Int) -> Bool) -> Int {
            var low = range.lowerBound, high = range.upperBound
            while low < high {
                let middle = (low + high) / 2
                if test(middle) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let hit = first(in: 0..<length) { line($0).maxY > y }
        guard hit < length else { return length }
        let rect = line(hit)
        let start = first(in: 0..<hit) { line($0).minY >= rect.minY }
        var end = first(in: hit..<length) { line($0).minY > rect.minY }
        let text = _storage.string as NSString
        if end > start, let scalar = Unicode.Scalar(text.character(at: end - 1)),
           CharacterSet.newlines.contains(scalar) {
            end -= 1
        }
        let attributes = typingAttributes
        func offset(_ index: Int) -> CGFloat {
            let prefix = text.substring(with: NSRange(location: start, length: index - start))
            return rect.minX + NSAttributedString(string: prefix, attributes: attributes).size().width
        }
        let x = point.x - textContainerOrigin.x
        let after = first(in: start..<end) { offset($0 + 1) > x }
        guard after < end else { return end }
        // Between the character's two edges, the nearer one, and never
        // inside a character made of several UTF-16 units.
        let character = text.rangeOfComposedCharacterSequence(at: after)
        let leading = character.location, trailing = min(end, character.location + character.length)
        return x - offset(leading) <= offset(trailing) - x ? leading : trailing
    }

    // MARK: Validation

    /// Whether a menu item for one of the view's actions should be enabled:
    /// copying needs a selection, cutting and deleting an editable one,
    /// pasting an editable view and something on the pasteboard it can
    /// read. Every other action the view responds to is enabled.
    open func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else { return false }
        let hasSelection = selectedRanges.contains { $0.rangeValue.length > 0 }
        switch action {
        case Selector("copy:"): return hasSelection && !_isSecure
        case Selector("cut:"), Selector("delete:"): return hasSelection && isEditable && !_isSecure
        case Selector("paste:"), Selector("pasteAsPlainText:"), Selector("pasteAsRichText:"):
            guard isEditable else { return false }
            let available = NSPasteboard.general.types ?? []
            return preferredPasteboardType(from: available, restrictedToTypesFrom: nil) != nil
        case Selector("selectAll:"): return isSelectable
        case Selector("performTextFinderAction:"): return _validateTextFinderAction(item.tag)
        default: return _objcResponds(self, to: action)
        }
    }

    // MARK: The platform's editor
    //
    // A text view in a window shows the platform's multi-line editor, which
    // holds the text, the selection, the insertion point and the scrolling.
    // The text storage keeps a copy of the text, brought up to date as the
    // user types. A field editor drives the field of the text field it
    // edits instead of an editor of its own.

    /// The text view's own editor, while it is in a window.
    var _ownEditor: (any PlatformField)?

    /// The editor the view drives.
    var _editorField: (any PlatformField)? { _ownEditor }

    /// The window that delivers keys to the view.
    var _keyWindow: NSWindow? { window }

    /// The font text is shown in: the view's, or AppKit's default, which
    /// the system font at 12 points stands in for.
    var _shownFont: NSFont { font ?? .systemFont(ofSize: 12) }

    /// An editing session is open: the delegate was told it began.
    var _editingBegan = false
    /// The delegate refused to let editing begin: the user's changes are
    /// undone until the session would end.
    var _refusesEdits = false
    /// A key from the platform's editor is being delivered.
    var _isHandlingPlatformKey = false
    /// The key being delivered is left to the platform's editor.
    var _passKeyToPlatform = false
    /// How the editing that is ending ended, when a command said.
    var _pendingMovement: Int?
    /// The editor is given the storage's text at the end of the turn.
    var _editorFollowsStorageSoon = false

    /// A text view that cannot be edited when it enters a window lays out
    /// and draws its text itself (TextKit/TextViewDrawing.swift), in a
    /// scroll view or not; any other shows the platform's editor. A scroll
    /// view's document view that the clip view placed as one that scrolls
    /// in its editor keeps the editor (`NSClipView._adoptDocumentView`).
    override func _elementDidAttach() {
        super._elementDidAttach()
        if !isEditable, !isFieldEditor, !_isScrollViewDocument {
            _drawsText = true
            needsDisplay = true
            // Laid out in-process now, where it was measured by the platform.
            _textDidChangeSize()
            return
        }
        _attachEditor()
    }

    /// Whether the view shows the platform's editor, or will once it is in
    /// a window: it has one, or it can be edited.
    var _showsEditor: Bool { _ownEditor != nil || isEditable || isFieldEditor }

    /// Whether its layout manager lays its text out, in a window or not:
    /// the view draws its text, or will once it is in a window. Its size,
    /// and moving and scrolling by lines and pages, follow that layout, as
    /// on a Mac.
    var _laysOutText: Bool { !_showsEditor }

    /// Shows the platform's editor in the view's element.
    func _attachEditor() {
        let editor = Platform.current.makeField(.textEditor)
        _ownEditor = editor
        _pushEditorState()
        editor.handlers.editingChanged = { [weak self] began in self?._userEditingChanged(began) }
        editor.handlers.textChanged = { [weak self] text in self?._userChangedText(text) }
        editor.handlers.selectionChanged = { [weak self] range in self?._userSelected(range) }
        editor.handlers.command = { [weak self] key in self?._platformCommand(key) ?? false }
        _installFocusFeedback(on: editor)
        _hostedElement = editor
    }

    override func _elementWillDetach() {
        _drawsText = false
        if let editor = _ownEditor {
            editor.handlers = ControlHandlers()
            editor.input = InputHandlers()
            if _hostedElement === editor { _hostedElement = nil }
        }
        _ownEditor = nil
        super._elementWillDetach()
    }

    override var _focusElement: (any PlatformElement)? { _editorField ?? _element }

    /// Shows everything about the view in its own editor: the text and
    /// selection; whether it can be edited and selected; the font and
    /// colour when either was set (otherwise the platform's); the
    /// alignment. The editor is plain: AppKit's text view has no border,
    /// and draws its background itself.
    func _pushEditorState() {
        guard let editor = _ownEditor else { return }
        if editor.text != _storage.string { editor.text = _storage.string }
        let selection = selectedRange()
        if editor.selection != selection { editor.selection = selection }
        if editor.isEditable != isEditable { editor.isEditable = isEditable }
        if !editor.isPlain { editor.isPlain = true }
        let reachable = isSelectable || isEditable
        if editor.isHitTestable != reachable { editor.isHitTestable = reachable }
        if editor.isFocusable != reachable { editor.isFocusable = reachable }
        let alignment = _NSControlMapping.alignment(self.alignment)
        if editor.alignment != alignment { editor.alignment = alignment }
        if font != nil || textColor !== NSColor.textColor {
            // A dynamic colour is the one the view's own appearance gives
            // it, which is not the system's in a dark window on a light
            // desktop.
            var color: PlatformColor?
            effectiveAppearance.performAsCurrentDrawingAppearance { color = (textColor ?? .textColor)._platformColor }
            if let color { editor.setFont(_shownFont._platformFont, color: color) }
        }
        let insets = _platformTextInsets
        if editor.textInsets != insets { editor.textInsets = insets }
        let wraps = _wrapsLines
        if editor.wrapsLines != wraps { editor.wrapsLines = wraps }
        let scrollers = _shownScrollers
        if editor.showsHorizontalScroller != scrollers.horizontal { editor.showsHorizontalScroller = scrollers.horizontal }
        if editor.showsVerticalScroller != scrollers.vertical { editor.showsVerticalScroller = scrollers.vertical }
    }

    /// Where the editor's text sits, as AppKit lays a text view out: the
    /// text container's inset on each side, and at each end of a line the
    /// container's line fragment padding as well. These replace the
    /// platform's own padding, whatever their values.
    var _platformTextInsets: PlatformInsets {
        let padding = Double(textContainer?.lineFragmentPadding ?? 0)
        let inset = textContainerInset
        return PlatformInsets(top: Double(inset.height), leading: Double(inset.width) + padding,
                              bottom: Double(inset.height), trailing: Double(inset.width) + padding)
    }

    /// Whether lines wrap. AppKit wraps them at the text container's width,
    /// which is the view's when the container tracks it, and a container as
    /// wide as can be does not wrap; `isHorizontallyResizable` only lets the
    /// view grow. The platform's editor wraps at its own width, so a
    /// container of a fixed width that does not track the view wraps at the
    /// view's width here.
    var _wrapsLines: Bool {
        guard let container = textContainer else { return true }
        return container.widthTracksTextView || container.size.width < CGFloat.greatestFiniteMagnitude / 2
    }

    /// The editor's own scroll bars. A scroll view's document view shows
    /// those the scroll view has, since the editor scrolls its text itself;
    /// any other text view shows none, as in AppKit.
    var _shownScrollers: (horizontal: Bool, vertical: Bool) {
        guard _isScrollViewDocument, let scrollView = enclosingScrollView else { return (false, false) }
        return (scrollView.hasHorizontalScroller, scrollView.hasVerticalScroller)
    }

    /// A view that draws its text and becomes editable moves to an editor;
    /// one that shows an editor keeps it when it stops being editable.
    open override var isEditable: Bool {
        didSet {
            guard isEditable != oldValue else { return }
            // A document view moves to where its new kind is shown, and
            // starts again there.
            if let clip = superview as? NSClipView, clip.documentView === self { clip._textDocumentEditingDidChange() }
            if isEditable, _drawsText {
                _drawsText = false
                needsDisplay = true
                _attachEditor()
            }
            _pushEditorState()
            updateDragTypeRegistration()
        }
    }

    open override var isRichText: Bool {
        didSet { if isRichText != oldValue { updateDragTypeRegistration() } }
    }

    open override var importsGraphics: Bool {
        didSet { if importsGraphics != oldValue { updateDragTypeRegistration() } }
    }

    open override var isSelectable: Bool {
        didSet { if isSelectable != oldValue { _pushEditorState() } }
    }

    /// Setting the font, or the colour, sets that of all the text and leaves
    /// the text's other attributes as they are.
    open override var font: NSFont? {
        didSet {
            _setForAllText(.font, _shownFont)
            if font !== oldValue { _pushEditorState() }
        }
    }

    open override var textColor: NSColor? {
        didSet {
            _setForAllText(.foregroundColor, textColor)
            if textColor !== oldValue { _pushEditorState() }
        }
    }

    private func _setForAllText(_ key: NSAttributedString.Key, _ value: Any?) {
        guard _storage.length > 0 else { return }
        let all = NSRange(location: 0, length: _storage.length)
        if let value { _storage.addAttribute(key, value: value, range: all) } else { _storage.removeAttribute(key, range: all) }
    }

    /// The editor's colour is the one the view's appearance gives it.
    override func _effectiveAppearanceDidChange() {
        _pushEditorState()
    }

    /// Text put in through the view is held in the view's one font and colour.
    func _restyleStorage() {
        guard _storage.length > 0 else { return }
        var attributes: [NSAttributedString.Key: Any] = [.font: _shownFont]
        if let textColor { attributes[.foregroundColor] = textColor }
        _storage.setAttributes(attributes, range: NSRange(location: 0, length: _storage.length))
    }

    open override var alignment: NSTextAlignment {
        didSet { if alignment != oldValue { _pushEditorState() } }
    }

    open override var drawsBackground: Bool {
        didSet { if drawsBackground != oldValue { needsDisplay = true } }
    }

    open override var backgroundColor: NSColor? {
        didSet { if backgroundColor !== oldValue { needsDisplay = true } }
    }

    /// The background, behind the editor, which draws none; and the text,
    /// for a view that draws it.
    open override func draw(_ dirtyRect: NSRect) {
        if drawsBackground, let backgroundColor {
            backgroundColor.setFill()
            NSBezierPath.fill(bounds)
        }
        if _drawsText { _drawText(in: dirtyRect) }
    }

    // MARK: A view that draws its text
    //
    // TextKit/TextViewDrawing.swift says what these do. Every other mouse
    // event and key goes on as for any view.

    /// The view lays out and draws its text, and handles the mouse itself.
    var _drawsText: Bool {
        get { _drawsTextStorage }
        set { _drawsTextStorage = newValue }
    }

    private var _drawsTextStorage = false
    /// Where a drag of the mouse began selecting, and by what unit.
    var _selectionAnchor: (range: NSRange, granularity: NSSelectionGranularity)?
    /// The link a press began on, followed if the mouse comes up on it.
    var _pressedLink: (link: Any, index: Int)?
    /// Where a vertical move of the insertion point keeps to.
    var _verticalMoveX: CGFloat?

    open override func mouseDown(with event: NSEvent) {
        guard _drawsText, isSelectable else { return super.mouseDown(with: event) }
        _textMouseDown(event)
    }

    open override func mouseDragged(with event: NSEvent) {
        guard _drawsText, isSelectable else { return super.mouseDragged(with: event) }
        _textMouseDragged(event)
    }

    open override func mouseUp(with event: NSEvent) {
        guard _drawsText, isSelectable else { return super.mouseUp(with: event) }
        _textMouseUp(event)
    }

    open override func resetCursorRects() {
        guard _drawsText else { return super.resetCursorRects() }
        _addTextCursorRects()
    }

    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if _drawsText, _performTextKeyEquivalent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The text view's standard context menu (`defaultMenu`), or its own
    /// menu when it has one, as the delegate leaves it.
    open override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = self.menu ?? Self.defaultMenu else { return nil }
        guard let delegate else { return menu }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        return delegate.textView(self, menu: menu, for: event, at: index)
    }

    /// Cut, Copy and Paste, then the Spelling and Grammar and the
    /// Substitutions submenus with their standard actions. A new menu each
    /// time.
    open override class var defaultMenu: NSMenu? { _standardTextMenu() }

    open override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, _drawsText { needsDisplay = true }
        return became
    }

    /// Clicks a link: the delegate may handle it; if it does not, the link
    /// opens with the system.
    open func clicked(onLink link: Any, at charIndex: Int) {
        if delegate?.textView(self, clickedOnLink: link, at: charIndex) == true { return }
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        if let url { NSWorkspace.shared.open(url) }
    }

    /// The text changed other than by the user: the editor shows it, the
    /// selection stays within it, and nobody is told.
    func _textDidChangeByProgram() {
        _clearMarking()
        _breakTypingUndo()
        _restyleStorage()
        if let field = _editorField, field.text != _storage.string { field.text = _storage.string }
        setSelectedRange(selectedRange())
        _textDidChangeSize()
    }

    // MARK: The user's edits

    func _userEditingChanged(_ began: Bool) {
        if began {
            _beginEditingIfNeeded()
        } else {
            _endEditingFromPlatform()
        }
    }

    /// At the first change of a session the delegate may refuse to let
    /// editing begin; if it lets it, it is told that it began.
    @discardableResult
    func _beginEditingIfNeeded() -> Bool {
        if _editingBegan { return true }
        if _refusesEdits { return false }
        guard _askShouldBeginEditing() else {
            _refusesEdits = true
            return false
        }
        _editingBegan = true
        _announceBeginEditing()
        return true
    }

    /// The platform ended the user's editing: the editor lost focus.
    func _endEditingFromPlatform() {
        _refusesEdits = false
        _endEditingSession()
    }

    /// Tells the delegate that editing ended, if it began.
    func _endEditingSession() {
        _refusesEdits = false
        guard _editingBegan else { return }
        _editingBegan = false
        let movement = _pendingMovement ?? _NSTextMovement.other
        _pendingMovement = nil
        _announceEndEditing(movement: movement)
    }

    func _askShouldBeginEditing() -> Bool { delegate?.textShouldBeginEditing(self) ?? true }
    func _askShouldEndEditing() -> Bool { delegate?.textShouldEndEditing(self) ?? true }

    func _announceBeginEditing() {
        let notification = Notification(name: NSText.didBeginEditingNotification, object: self)
        delegate?.textDidBeginEditing(notification)
        NotificationCenter.default.post(notification)
    }

    func _announceEndEditing(movement: Int) {
        let notification = Notification(name: NSText.didEndEditingNotification, object: self,
                                        userInfo: [_NSTextMovement.key: movement])
        delegate?.textDidEndEditing(notification)
        NotificationCenter.default.post(notification)
    }

    /// The user changed the text in the editor. The platform tells after
    /// the fact, so the change is found by comparing, offered to the
    /// delegate, and undone in the editor if the delegate refuses it.
    func _userChangedText(_ text: String) {
        // The user typed over a composition made through the API: it is
        // committed first.
        unmarkText()
        let old = _storage.string
        guard text != old else { return }
        let change = _NSTextChange(from: old, to: text)
        guard _beginEditingIfNeeded(), shouldChangeText(in: change.range, replacementString: change.replacement) else {
            _restoreEditor()
            return
        }
        let replaced = (old as NSString).substring(with: change.range)
        _isEditingText = true
        defer { _isEditingText = false }
        _storage.replaceCharacters(in: change.range, with: change.replacement)
        _restyleStorage()
        _registerUndo(location: change.range.location, replaced: replaced,
                      newLength: (change.replacement as NSString).length)
        didChangeText()
        if let field = _editorField { _userSelected(field.selection) }
        _textDidChangeSize()
    }

    /// Shows the storage's text and selection in the editor again.
    func _restoreEditor() {
        guard let field = _editorField else { return }
        field.text = _storage.string
        field.selection = selectedRange()
    }

    /// The user moved the selection. The delegate may change where it goes.
    func _userSelected(_ range: NSRange) {
        let old = selectedRange()
        guard range != old else { return }
        let new = delegate?.textView(self, willChangeSelectionFromCharacterRange: old, toCharacterRange: range) ?? range
        setSelectedRange(new)
    }

    /// A text view that resigns ends the editing session, if the delegate
    /// lets it.
    open override func resignFirstResponder() -> Bool {
        if _editingBegan, !_askShouldEndEditing() { return false }
        _endEditingSession()
        if _drawsText { needsDisplay = true }
        return super.resignFirstResponder()
    }

    // MARK: Keys and commands
    //
    // The platform's editor offers its view the keys that edit or move
    // before it acts on them (Return, Escape, Tab, the arrows, Home, End,
    // Page Up and Page Down). They go to `keyDown(with:)`, which interprets
    // them into commands, which go to `doCommand(by:)`: the delegate first,
    // then the view's method for the command. A command the editor itself
    // carries out (moving the insertion point, scrolling, or ending a
    // field's editing) hands the key back to the editor, and if the editor
    // has nothing to do with it the window does not deliver it again; every
    // other is done here, and the editor does not see the key. Keys that
    // type text, and Backspace, are the editor's and do not come through
    // `keyDown(with:)`.

    /// Delivers a key from the editor. True when AppKit took it.
    func _platformCommand(_ key: KeyEvent) -> Bool {
        guard let window = _keyWindow else { return false }
        let outerHandling = _isHandlingPlatformKey, outerPass = _passKeyToPlatform
        _isHandlingPlatformKey = true
        _passKeyToPlatform = false
        window._deliverKeyFromControl(key, to: self)
        let taken = !_passKeyToPlatform
        _isHandlingPlatformKey = outerHandling
        _passKeyToPlatform = outerPass
        return taken
    }

    /// Keys go to the view's input context (Controls/TextInput.swift),
    /// which knows what they are to marked text.
    open override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

    /// The delegate may perform the command; if it does not, the view's
    /// method for it does. A command the view has no method for is the
    /// editor's to carry out when it came from the editor, and otherwise
    /// goes up the responder chain.
    open override func doCommand(by selector: Selector) {
        if _delegatePerforms(selector) { return }
        if _objcResponds(self, to: selector) {
            _objcSend(self, selector, [nil])
        } else if _isHandlingPlatformKey {
            _passKeyToPlatform = true
        } else {
            super.doCommand(by: selector)
        }
    }

    func _delegatePerforms(_ selector: Selector) -> Bool {
        delegate?.textView(self, doCommandBy: selector) ?? false
    }

    /// A key that the editor handles itself goes back to it; called for
    /// itself, the command does `fallback`.
    func _performNatively(or fallback: () -> Void) {
        if _isHandlingPlatformKey {
            _passKeyToPlatform = true
        } else {
            fallback()
        }
    }

    open override func insertNewline(_ sender: Any?) {
        insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    open override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    open override func insertParagraphSeparator(_ sender: Any?) {
        insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// AppKit inserts the Unicode line separator.
    open override func insertLineBreak(_ sender: Any?) {
        insertText("\u{2028}", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    open override func insertTab(_ sender: Any?) {
        insertText("\t", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    open override func insertTabIgnoringFieldEditor(_ sender: Any?) {
        insertText("\t", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    open override func moveLeft(_ sender: Any?) {
        _performNatively { _moveInsertionPoint(forward: false, extending: false) }
    }

    open override func moveRight(_ sender: Any?) {
        _performNatively { _moveInsertionPoint(forward: true, extending: false) }
    }

    open override func moveLeftAndModifySelection(_ sender: Any?) {
        _performNatively { _moveInsertionPoint(forward: false, extending: true) }
    }

    open override func moveRightAndModifySelection(_ sender: Any?) {
        _performNatively { _moveInsertionPoint(forward: true, extending: true) }
    }

    open override func moveBackward(_ sender: Any?) { moveLeft(sender) }
    open override func moveForward(_ sender: Any?) { moveRight(sender) }

    open override func moveUp(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a line outside a key press, which needs the platform's line layout") }
            _moveByLine(down: false, extending: false)
        }
    }

    open override func moveDown(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a line outside a key press, which needs the platform's line layout") }
            _moveByLine(down: true, extending: false)
        }
    }

    open override func moveUpAndModifySelection(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a line outside a key press, which needs the platform's line layout") }
            _moveByLine(down: false, extending: true)
        }
    }

    open override func moveDownAndModifySelection(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a line outside a key press, which needs the platform's line layout") }
            _moveByLine(down: true, extending: true)
        }
    }

    open override func moveWordLeft(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a word outside a key press") }
            _moveByWord(forward: false)
        }
    }

    open override func moveWordRight(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a word outside a key press") }
            _moveByWord(forward: true)
        }
    }

    open override func moveToBeginningOfDocument(_ sender: Any?) {
        _performNatively { setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    open override func moveToEndOfDocument(_ sender: Any?) {
        _performNatively { setSelectedRange(NSRange(location: _storage.length, length: 0)) }
    }

    open override func moveToBeginningOfParagraph(_ sender: Any?) {
        _performNatively {
            let paragraph = (_storage.string as NSString).paragraphRange(for: NSRange(location: selectedRange().location, length: 0))
            setSelectedRange(NSRange(location: paragraph.location, length: 0))
        }
    }

    open override func moveToEndOfParagraph(_ sender: Any?) {
        _performNatively {
            let text = _storage.string as NSString
            let paragraph = text.paragraphRange(for: NSRange(location: NSMaxRange(selectedRange()), length: 0))
            var end = NSMaxRange(paragraph)
            // Before the paragraph's terminator, not after it.
            while end > paragraph.location, let scalar = Unicode.Scalar(text.character(at: end - 1)),
                  CharacterSet.newlines.contains(scalar) {
                end -= 1
            }
            setSelectedRange(NSRange(location: end, length: 0))
        }
    }

    /// Moves the insertion point a page up, and scrolls the text as far.
    open override func pageUp(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a page outside a key press") }
            _moveByPage(down: false)
        }
    }

    /// Moves the insertion point a page down, and scrolls the text as far.
    open override func pageDown(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("moving by a page outside a key press") }
            _moveByPage(down: true)
        }
    }

    /// Scrolls the text a page up, leaving the selection where it is.
    open override func scrollPageUp(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("scrolling the editor outside a key press") }
            _scrollByPage(down: false)
        }
    }

    /// Scrolls the text a page down, leaving the selection where it is.
    open override func scrollPageDown(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("scrolling the editor outside a key press") }
            _scrollByPage(down: true)
        }
    }

    /// Scrolls to the start of the text, leaving the selection where it is.
    open override func scrollToBeginningOfDocument(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("scrolling the editor outside a key press") }
            _scrollText(toY: bounds.minY)
        }
    }

    /// Scrolls to the end of the text, leaving the selection where it is.
    open override func scrollToEndOfDocument(_ sender: Any?) {
        _performNatively {
            guard _laysOutText else { unimplemented("scrolling the editor outside a key press") }
            _scrollText(toY: .greatestFiniteMagnitude)
        }
    }

    /// Deletes the selection, or the character before the insertion point.
    open override func deleteBackward(_ sender: Any?) {
        _performNatively {
            var range = selectedRange()
            if range.length == 0 {
                guard range.location > 0 else { return }
                range = (_storage.string as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
            }
            insertText("", replacementRange: range)
        }
    }

    /// Deletes the selection, or the character after the insertion point.
    open override func deleteForward(_ sender: Any?) {
        _performNatively {
            var range = selectedRange()
            if range.length == 0 {
                guard range.location < _storage.length else { return }
                range = (_storage.string as NSString).rangeOfComposedCharacterSequence(at: range.location)
            }
            insertText("", replacementRange: range)
        }
    }

    /// Moves the insertion point by one character, or collapses the
    /// selection to its edge; extending moves the selection's far end.
    private func _moveInsertionPoint(forward: Bool, extending: Bool) {
        let text = _storage.string as NSString
        let range = selectedRange()
        if !extending, range.length > 0 {
            setSelectedRange(NSRange(location: forward ? NSMaxRange(range) : range.location, length: 0))
            return
        }
        if forward {
            let end = NSMaxRange(range)
            guard end < text.length else { return }
            let next = NSMaxRange(text.rangeOfComposedCharacterSequence(at: end))
            setSelectedRange(extending ? NSRange(location: range.location, length: next - range.location)
                                       : NSRange(location: next, length: 0))
        } else {
            guard range.location > 0 else { return }
            let previous = text.rangeOfComposedCharacterSequence(at: range.location - 1).location
            setSelectedRange(extending ? NSRange(location: previous, length: NSMaxRange(range) - previous)
                                       : NSRange(location: previous, length: 0))
        }
    }

    // MARK: Changing text by program

    /// Replaces characters without asking or telling the delegate.
    open override func replaceCharacters(in range: NSRange, with string: String) {
        _storage.replaceCharacters(in: range, with: string)
        _textDidChangeByProgram()
    }

    /// The text holds one font, so a font for part of it is one for all of
    /// it in a plain-text view, as in AppKit; in a rich-text view, a font
    /// for part of the text needs rich text, which traps.
    open override func setFont(_ font: NSFont, range: NSRange) {
        guard !isRichText || (range.location == 0 && range.length >= _storage.length) else {
            unimplemented("a font for part of a text view's text")
        }
        self.font = font
    }

    open override func setTextColor(_ color: NSColor?, range: NSRange) {
        guard !isRichText || (range.location == 0 && range.length >= _storage.length) else {
            unimplemented("a colour for part of a text view's text")
        }
        textColor = color
    }

    /// Scrolls the text the least that shows the range. A text view's own
    /// editor scrolls its text itself, in a scroll view or not. A field
    /// editor's single-line field cannot be asked to, so the range is
    /// selected for the moment the platform scrolls to its selection. A
    /// view in no window shows nothing to scroll.
    open override func scrollRangeToVisible(_ range: NSRange) {
        if let editor = _ownEditor {
            editor.scrollRangeToVisible(range)
            return
        }
        if _laysOutText {
            _scrollTextRangeToVisible(range)
            return
        }
        guard let field = _editorField else { return }
        let selection = field.selection
        field.selection = range
        field.scrollSelectionToVisible()
        if field.selection != selection { field.selection = selection }
    }

    // MARK: Size

    /// Whether the view is a scroll view's document view whose scrolling
    /// is the platform's editor's own: such a view is always the size of
    /// the clip view.
    ///
    /// On a Mac the document view grows with its text, taller than the
    /// clip view, and the clip view scrolls over it, as a text view that
    /// draws its text does here (the clip view's scroll element holds it).
    /// A text view that shows the platform's editor is the editor's
    /// element, which scrolls its own text, so the view stays the visible
    /// area's size: on the axes it resizes on, its `minSize` is the clip
    /// view's size, which AppKit gives it too (an empty text view fills its
    /// scroll view), and it never needs more.
    var _isScrollViewDocument: Bool {
        guard !_elementIsPlacedByHost, let clip = superview as? NSClipView else { return false }
        return clip.documentView === self
    }

    /// The height the text takes at a width, from the platform: its
    /// editor's measure when it has one, else the text measured in the
    /// view's font. Empty text is one line.
    func _contentHeight(forWidth width: CGFloat) -> CGFloat {
        if let field = _editorField { return CGFloat(field.contentHeight(forWidth: Double(width))) }
        if _laysOutText, let height = _laidOutTextSize(width: width)?.height { return height }
        let run = TextRun(_storage.length > 0 ? _storage.string : " ", font: _shownFont._platformFont, color: .black)
        return Platform.current.measureText([run], options: TextLayoutOptions(), proposed: CGSize(width: width, height: .infinity)).height
    }

    /// The width the text takes on unwrapped lines.
    func _contentWidth() -> CGFloat {
        if _laysOutText, let width = _laidOutTextSize(width: .infinity)?.width { return width }
        let run = TextRun(_storage.string, font: _shownFont._platformFont, color: .black)
        return Platform.current.measureText([run], options: TextLayoutOptions(), proposed: CGSize(width: CGFloat.infinity, height: .infinity)).width
    }

    /// Makes the view as large as its text, plus the inset on both sides,
    /// along the axes it may resize on, within `minSize` and `maxSize`; a
    /// view that resizes on neither axis keeps its size. A scroll view's
    /// document view that shows the editor stays the size of its clip view,
    /// since the editor scrolls its text itself (see `_isScrollViewDocument`).
    open override func sizeToFit() {
        if _isScrollViewDocument, let clip = superview as? NSClipView {
            clip._fitTextDocument()
            return
        }
        _fitToText()
    }

    /// The text changed. As AppKit lays a text view out, one that resizes
    /// on an axis grows and shrinks with its text on it, within `minSize`
    /// and `maxSize`, as `sizeToFit()` sizes it. Field editors take their
    /// field's size, and a scroll view's document view that shows the
    /// editor the clip view's.
    func _textDidChangeSize() {
        guard !_isScrollViewDocument, !isFieldEditor, isVerticallyResizable || isHorizontallyResizable else { return }
        _fitToText()
    }

    /// A view that draws its text wraps it again when it gets a new width
    /// and its container tracks that width, and resizes with it.
    open override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if frame.width != oldWidth, _laysOutText, textContainer?.widthTracksTextView == true { _textDidChangeSize() }
    }

    /// The text storage was edited, through the view or not (a layout
    /// manager of the storage tells the views of its containers). A view
    /// without an editor resizes with its text at once; one with an editor
    /// is given the text at the end of the turn, when it differs, since an
    /// edit through the view has shown itself in the editor by then.
    func _storageWasEdited() {
        guard _ownEditor != nil else {
            // The view draws its text: its element says it too.
            _syncElementAccessibility()
            return _textDidChangeSize()
        }
        guard !_editorFollowsStorageSoon else { return }
        _editorFollowsStorageSoon = true
        let box = _UncheckedBox(_WeakView(self))
        Platform.current.post { (box.value.view as? NSTextView)?._showStorageInEditor() }
    }

    private func _showStorageInEditor() {
        _editorFollowsStorageSoon = false
        guard let editor = _ownEditor, editor.text != _storage.string else { return }
        editor.text = _storage.string
        setSelectedRange(selectedRange())
        _textDidChangeSize()
    }

    /// What `sizeToFit()` does for a view that is not a document view.
    func _fitToText() {
        var size = frame.size
        if isHorizontallyResizable {
            size.width = min(max(_contentWidth() + 2 * textContainerInset.width, minSize.width), maxSize.width)
        }
        if isVerticallyResizable {
            let height = _contentHeight(forWidth: max(0, size.width - 2 * textContainerInset.width))
            size.height = min(max(height + 2 * textContainerInset.height, minSize.height), maxSize.height)
        }
        setFrameSize(size)
    }
}

/// The unit a selection grows by as the mouse drags.
public enum NSSelectionGranularity: UInt, Sendable {
    case selectByCharacter = 0
    case selectByWord = 1
    case selectByParagraph = 2
}

/// The smallest replacement that turns one text into another: what the user
/// changed, found from the text before and after. Its range counts UTF-16
/// units and holds whole characters of both texts: two emoji can share a
/// first half, and a letter stays when only its accent is deleted.
struct _NSTextChange {
    var range: NSRange
    var replacement: String

    init(from old: String, to new: String) {
        let a = Array(old.utf16), b = Array(new.utf16)
        /// Whether a character begins, or the text ends, at `offset`.
        func isBoundary(_ offset: Int, of text: String) -> Bool {
            String.Index(String.Index(utf16Offset: offset, in: text), within: text) != nil
        }
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        while !isBoundary(prefix, of: old) || !isBoundary(prefix, of: new) { prefix -= 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        while !isBoundary(a.count - suffix, of: old) || !isBoundary(b.count - suffix, of: new) { suffix -= 1 }
        range = NSRange(location: prefix, length: a.count - prefix - suffix)
        replacement = String(decoding: b[prefix..<(b.count - suffix)], as: UTF16.self)
    }
}

/// Receives a text view's notifications and can change how it edits.
///
/// Every requirement is optional in Apple's protocol and has a default here.
/// `textView(_:doCommandBy:)` returns false by default, which tells the text
/// view to perform the command itself.
@preconcurrency @MainActor public protocol NSTextViewDelegate: NSTextDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool
    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange, toCharacterRange newSelectedCharRange: NSRange) -> NSRange
    func textViewDidChangeSelection(_ notification: Notification)
    func textViewDidChangeTypingAttributes(_ notification: Notification)
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu?
    func undoManager(for view: NSTextView) -> UndoManager?
}

extension NSTextViewDelegate {
    public func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool { true }
    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool { false }
    public func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange, toCharacterRange newSelectedCharRange: NSRange) -> NSRange { newSelectedCharRange }
    public func textViewDidChangeSelection(_ notification: Notification) {}
    public func textViewDidChangeTypingAttributes(_ notification: Notification) {}
    public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { false }
    public func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? { menu }
    public func undoManager(for view: NSTextView) -> UndoManager? { nil }
}
