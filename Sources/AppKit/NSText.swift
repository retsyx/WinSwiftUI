import ShimSupport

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
    }

    /// A text view that displays `container`, which the caller has connected
    /// to a layout manager and a text storage.
    public init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        _storage = container?.layoutManager?.textStorage ?? NSTextStorage(string: "")
        textContainer = container
        super.init(frame: frameRect)
        container?._textView = self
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

    /// The text. Setting it is not an edit: the delegate is not told.
    open override var string: String {
        get { _storage.string }
        set {
            _storage.replaceCharacters(in: NSRange(location: 0, length: _storage.length), with: newValue)
            _textDidChangeByProgram()
        }
    }

    /// The platform's field has no inset: the text is shown from the
    /// editor's edges. The value is kept and used in measurements.
    open var textContainerInset: NSSize = .zero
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

    open var selectedTextAttributes: [NSAttributedString.Key: Any] = [:]
    open var markedTextAttributes: [NSAttributedString.Key: Any]?
    open var linkTextAttributes: [NSAttributedString.Key: Any]?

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
    open func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? "\(string)"
        let length = _storage.length
        let requested = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        let location = min(max(0, requested.location), length)
        let range = NSRange(location: location, length: min(max(0, requested.length), length - location))
        guard isEditable else {
            NSSound.beep()
            return
        }
        guard _beginEditingIfNeeded(), shouldChangeText(in: range, replacementString: text) else { return }
        _storage.replaceCharacters(in: range, with: text)
        if let field = _editorField {
            // As typing: the platform records it in its own undo history.
            field.selection = range
            field.insert(text)
        }
        didChangeText()
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
    }

    /// Typing a key that types text, as `interpretKeyEvents(_:)` sends it.
    open override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Whether an input method has uncommitted text in the view. Never:
    /// the platform's editor composes text itself and hands over only what
    /// is committed.
    open func hasMarkedText() -> Bool { false }
    open func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    /// There is never marked text to commit (see `hasMarkedText()`).
    open func unmarkText() {}

    /// Replaces `replacementRange`, or the marked text or selection when its
    /// location is `NSNotFound`, with text that an input method is still
    /// composing. `selectedRange` is relative to the start of the new text.
    open func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) { unimplemented() }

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

    open func breakUndoCoalescing() { unimplemented() }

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

    open func performFindPanelAction(_ sender: Any?) { unimplemented() }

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

    @discardableResult
    open func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { unimplemented() }
    @discardableResult
    open func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { unimplemented() }
    @discardableResult
    open func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { unimplemented() }

    open override func paste(_ sender: Any?) {
        _ = readSelection(from: .general)
    }

    open func pasteAsPlainText(_ sender: Any?) {
        _ = readSelection(from: .general, type: .string)
    }

    open func pasteAsRichText(_ sender: Any?) {
        _ = readSelection(from: .general, type: .rtf)
    }

    // MARK: Validation

    /// Whether a menu item or toolbar item for one of the view's actions
    /// should be enabled.
    open func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool { unimplemented() }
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
