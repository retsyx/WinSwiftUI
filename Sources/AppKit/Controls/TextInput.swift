// The text input system: what a view that takes text is to an input method
// (`NSTextInputClient`), and the context a view talks to it through
// (`NSTextInputContext`).
//
// On Windows the platform's text controls compose text themselves, with the
// input method the user chose, and hand over only what is committed. So no
// input method speaks to a client here: a context hands each key to the key
// bindings, and marked text comes only from calls an app or a test makes
// (NSText.swift, "Marked text"). For it, the keys an input method takes while
// it composes mean what they mean to one.

import ShimSupport

/// What a view that takes text does for the text input system.
@preconcurrency @MainActor public protocol NSTextInputClient: NSObjectProtocol {
    func insertText(_ string: Any, replacementRange: NSRange)
    func doCommand(by selector: Selector)
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange)
    func unmarkText()
    func selectedRange() -> NSRange
    func markedRange() -> NSRange
    func hasMarkedText() -> Bool
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString?
    func validAttributesForMarkedText() -> [NSAttributedString.Key]
    /// The rectangle, on the screen, of the first line of a range's characters.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect
    /// The character at a point on the screen, or `NSNotFound`.
    func characterIndex(for point: NSPoint) -> Int
}

/// The text input system, as the view that takes the text sees it.
@preconcurrency @MainActor open class NSTextInputContext: NSObject {
    /// The view, or other object, the context is of. It outlives the context
    /// it owns.
    private weak var _client: (any NSTextInputClient)?

    public init(client: any NSTextInputClient) {
        _client = client
        super.init()
    }

    /// The owner of this input context.
    open var client: any NSTextInputClient {
        guard let _client else { preconditionFailure("NSTextInputContext.client: the client is gone") }
        return _client
    }

    // MARK: Activating

    private static weak var _active: NSTextInputContext?

    /// The activated context: the one of the key window's first responder,
    /// unless an app activated another since.
    open class var current: NSTextInputContext? { _active }

    /// Makes this the current context. AppKit calls it as the client's view
    /// becomes the key window's first responder.
    open func activate() { Self._active = self }

    /// The context is current no more. AppKit calls it as the view stops
    /// being the key window's first responder.
    open func deactivate() {
        if Self._active === self { Self._active = nil }
    }

    /// The key window or its first responder changed: that view's context
    /// is the current one.
    static func _followFirstResponder() {
        let context = (NSApplication.shared.keyWindow?.firstResponder as? NSView)?.inputContext
        guard context !== _active else { return }
        _active?.deactivate()
        context?.activate()
    }

    // MARK: Input

    /// Does with a key-down what the text input system does: a command goes
    /// to the client's `doCommand(by:)`, text to its
    /// `insertText(_:replacementRange:)`. Returns whether it took the event;
    /// no other event is anything to it.
    ///
    /// While the client has marked text, Return and Enter commit it, Escape
    /// removes it, and any other key commits it and is then interpreted.
    open func handleEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let client = _client else { return false }
        if client.hasMarkedText() {
            switch event.keyCode {
            case _NSKey.returnKey, _NSKey.keypadEnter:
                client.unmarkText()
                return true
            case _NSKey.escape:
                if client is NSTextView {
                    discardMarkedText()
                } else {
                    // A composition is cancelled by leaving it no text.
                    client.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                         replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                return true
            default:
                client.unmarkText()
            }
        }
        switch _NSKeyBindings.meaning(of: event) {
        case .command(let selector): client.doCommand(by: selector)
        case .text(let text): client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        return true
    }

    /// Ends the composition without committing it. A text view has again
    /// what the marked text replaced. Another client "should clear its marked
    /// range when sending this message", as Apple documents: nothing else
    /// holds its composition here.
    ///
    /// What the platform's text control is composing itself, which is not
    /// the view's marked text, the platform offers no way to end.
    open func discardMarkedText() {
        (_client as? NSTextView)?._discardMarkedText()
    }

    /// Where the client's characters are on the screen changed. Nothing
    /// asked: the platform's text controls place an input method's window
    /// where they show the text themselves.
    open func invalidateCharacterCoordinates() {}

    // MARK: Input sources

    /// Whether the client draws the glyphs a font has for one character
    /// (`NSGlyphInfo`). No input method asks here.
    open var acceptsGlyphInfo: Bool = false

    /// The locales of the input sources the user may choose: every one,
    /// which the platform cannot restrict.
    open var allowedInputSourceLocales: [String]? {
        get { nil }
        set { if newValue != nil { unimplemented("NSTextInputContext.allowedInputSourceLocales") } }
    }
}

extension NSTextView: NSTextInputClient {}
