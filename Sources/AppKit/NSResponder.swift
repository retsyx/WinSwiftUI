import ShimSupport

/// An object that handles events and action messages, linked to the next
/// responder in the chain.
///
/// Every event and action method has a default implementation that passes the
/// message to the next responder, which is what AppKit's does.
@preconcurrency @MainActor open class NSResponder: NSObject {
    public override init() {
        _NSRegisterStandardActions()
        super.init()
    }

    /// Decoding from an archive is not supported: nib files do not exist here.
    public required init?(coder: NSCoder) { unimplemented() }

    open func encode(with coder: NSCoder) { unimplemented() }

    // MARK: The responder chain

    open weak var nextResponder: NSResponder?

    open var acceptsFirstResponder: Bool { false }
    open func becomeFirstResponder() -> Bool { true }
    open func resignFirstResponder() -> Bool { true }

    open var menu: NSMenu?

    /// The undo manager of the nearest responder that has one.
    open var undoManager: UndoManager? { nextResponder?.undoManager }

    /// Performs `action` on the first responder in the chain, starting with
    /// this one, that implements it.
    @discardableResult
    open func tryToPerform(_ action: Selector, with object: Any?) -> Bool {
        if _objcSend(self, action, [object]).wasHandled { return true }
        return nextResponder?.tryToPerform(action, with: object) ?? false
    }

    open func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? { nil }

    open func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        nextResponder?.validRequestor(forSendType: sendType, returnType: returnType)
    }

    /// Called when an event or action reaches the end of the chain. An
    /// unhandled key press beeps; anything else is dropped.
    open func noResponder(for eventSelector: Selector) {
        if eventSelector == _NSSelector.keyDown { NSSound.beep() }
    }

    // MARK: Events

    open func mouseDown(with event: NSEvent) { _forward(event, _NSSelector.mouseDown) { $0.mouseDown(with: event) } }
    open func rightMouseDown(with event: NSEvent) { _forward(event, _NSSelector.rightMouseDown) { $0.rightMouseDown(with: event) } }
    open func otherMouseDown(with event: NSEvent) { _forward(event, _NSSelector.otherMouseDown) { $0.otherMouseDown(with: event) } }
    open func mouseUp(with event: NSEvent) { _forward(event, _NSSelector.mouseUp) { $0.mouseUp(with: event) } }
    open func rightMouseUp(with event: NSEvent) { _forward(event, _NSSelector.rightMouseUp) { $0.rightMouseUp(with: event) } }
    open func otherMouseUp(with event: NSEvent) { _forward(event, _NSSelector.otherMouseUp) { $0.otherMouseUp(with: event) } }
    open func mouseMoved(with event: NSEvent) { _forward(event, _NSSelector.mouseMoved) { $0.mouseMoved(with: event) } }
    open func mouseDragged(with event: NSEvent) { _forward(event, _NSSelector.mouseDragged) { $0.mouseDragged(with: event) } }
    open func rightMouseDragged(with event: NSEvent) { _forward(event, _NSSelector.rightMouseDragged) { $0.rightMouseDragged(with: event) } }
    open func otherMouseDragged(with event: NSEvent) { _forward(event, _NSSelector.otherMouseDragged) { $0.otherMouseDragged(with: event) } }
    open func mouseEntered(with event: NSEvent) { _forward(event, _NSSelector.mouseEntered) { $0.mouseEntered(with: event) } }
    open func mouseExited(with event: NSEvent) { _forward(event, _NSSelector.mouseExited) { $0.mouseExited(with: event) } }
    open func scrollWheel(with event: NSEvent) { _forward(event, _NSSelector.scrollWheel) { $0.scrollWheel(with: event) } }
    open func keyDown(with event: NSEvent) { _forward(event, _NSSelector.keyDown) { $0.keyDown(with: event) } }
    open func keyUp(with event: NSEvent) { _forward(event, _NSSelector.keyUp) { $0.keyUp(with: event) } }
    open func flagsChanged(with event: NSEvent) { _forward(event, _NSSelector.flagsChanged) { $0.flagsChanged(with: event) } }
    open func cursorUpdate(with event: NSEvent) { _forward(event, _NSSelector.cursorUpdate) { $0.cursorUpdate(with: event) } }
    open func magnify(with event: NSEvent) { _forward(event, _NSSelector.magnify) { $0.magnify(with: event) } }
    open func rotate(with event: NSEvent) { _forward(event, _NSSelector.rotate) { $0.rotate(with: event) } }
    open func swipe(with event: NSEvent) { _forward(event, _NSSelector.swipe) { $0.swipe(with: event) } }
    open func smartMagnify(with event: NSEvent) { _forward(event, _NSSelector.smartMagnify) { $0.smartMagnify(with: event) } }
    open func beginGesture(with event: NSEvent) { _forward(event, _NSSelector.beginGesture) { $0.beginGesture(with: event) } }
    open func endGesture(with event: NSEvent) { _forward(event, _NSSelector.endGesture) { $0.endGesture(with: event) } }
    open func pressureChange(with event: NSEvent) { _forward(event, _NSSelector.pressureChange) { $0.pressureChange(with: event) } }
    open func tabletPoint(with event: NSEvent) { _forward(event, _NSSelector.tabletPoint) { $0.tabletPoint(with: event) } }
    open func tabletProximity(with event: NSEvent) { _forward(event, _NSSelector.tabletProximity) { $0.tabletProximity(with: event) } }
    open func quickLook(with event: NSEvent) { _forward(event, _NSSelector.quickLook) { $0.quickLook(with: event) } }

    private func _forward(_ event: NSEvent, _ selector: Selector, _ send: (NSResponder) -> Void) {
        if let next = nextResponder {
            send(next)
        } else {
            // The end of the chain: nobody took the event. The window tells
            // the platform so, which then does what it does with input no
            // one handled.
            NSApplication.shared._eventWentUnhandled = true
            noResponder(for: selector)
        }
    }

    /// Whether this responder handled a key equivalent. The default does not.
    open func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    /// Hands key events to the view's input context (Controls/TextInput.swift)
    /// or, for a responder without one, to the key bindings, which call back
    /// with `insertText(_:)` or `doCommand(by:)`. See Controls/KeyBindings.swift.
    open func interpretKeyEvents(_ eventArray: [NSEvent]) {
        for event in eventArray {
            if let context = (self as? NSView)?.inputContext {
                _ = context.handleEvent(event)
            } else {
                _NSKeyBindings.interpret(event, for: self)
            }
        }
    }

    open func flushBufferedKeyEvents() {}

    open func showContextHelp(_ sender: Any?) { nextResponder?.showContextHelp(sender) }
    open func helpRequested(_ eventPtr: NSEvent) { nextResponder?.helpRequested(eventPtr) }

    open func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        nextResponder?.validateProposedFirstResponder(responder, for: event) ?? true
    }

    @discardableResult
    open func presentError(_ error: Error) -> Bool { unimplemented() }
    open func willPresentError(_ error: Error) -> Error { error }

    // MARK: Standard key-binding actions
    //
    // AppKit declares these on NSResponder without implementing them: a
    // responder that does not override one lets it travel up the chain. With
    // no Objective-C runtime there is no way to ask whether a subclass
    // overrides a method, so each default implementation forwards to the next
    // responder instead. An action nobody overrides is dropped at the end of
    // the chain, as on macOS.

    open func insertText(_ insertString: Any) { nextResponder?.insertText(insertString) }

    /// Performs a key-binding command: this responder's method for it, if it
    /// has one, else the next responder's; at the end of the chain, a beep.
    open func doCommand(by selector: Selector) {
        if _objcResponds(self, to: selector) {
            _objcSend(self, selector, [nil])
        } else if let next = nextResponder {
            next.doCommand(by: selector)
        } else {
            NSSound.beep()
        }
    }

    open func insertNewline(_ sender: Any?) { nextResponder?.insertNewline(sender) }
    open func insertNewlineIgnoringFieldEditor(_ sender: Any?) { nextResponder?.insertNewlineIgnoringFieldEditor(sender) }
    open func insertParagraphSeparator(_ sender: Any?) { nextResponder?.insertParagraphSeparator(sender) }
    open func insertLineBreak(_ sender: Any?) { nextResponder?.insertLineBreak(sender) }
    open func insertTab(_ sender: Any?) { nextResponder?.insertTab(sender) }
    open func insertTabIgnoringFieldEditor(_ sender: Any?) { nextResponder?.insertTabIgnoringFieldEditor(sender) }
    open func insertBacktab(_ sender: Any?) { nextResponder?.insertBacktab(sender) }
    open func cancelOperation(_ sender: Any?) { nextResponder?.cancelOperation(sender) }
    /// Performs the text finder action the sender's tag names
    /// (`NSTextFinder.Action`). A text view that uses the find bar performs
    /// it (TextKit/TextFinder.swift).
    open func performTextFinderAction(_ sender: Any?) { nextResponder?.performTextFinderAction(sender) }
    open func complete(_ sender: Any?) { nextResponder?.complete(sender) }
    open func selectAll(_ sender: Any?) { nextResponder?.selectAll(sender) }
    open func selectLine(_ sender: Any?) { nextResponder?.selectLine(sender) }
    open func selectWord(_ sender: Any?) { nextResponder?.selectWord(sender) }
    open func selectParagraph(_ sender: Any?) { nextResponder?.selectParagraph(sender) }
    open func deleteBackward(_ sender: Any?) { nextResponder?.deleteBackward(sender) }
    open func deleteForward(_ sender: Any?) { nextResponder?.deleteForward(sender) }
    open func deleteWordBackward(_ sender: Any?) { nextResponder?.deleteWordBackward(sender) }
    open func deleteWordForward(_ sender: Any?) { nextResponder?.deleteWordForward(sender) }
    open func deleteToBeginningOfLine(_ sender: Any?) { nextResponder?.deleteToBeginningOfLine(sender) }
    open func deleteToEndOfLine(_ sender: Any?) { nextResponder?.deleteToEndOfLine(sender) }
    open func deleteToBeginningOfParagraph(_ sender: Any?) { nextResponder?.deleteToBeginningOfParagraph(sender) }
    open func deleteToEndOfParagraph(_ sender: Any?) { nextResponder?.deleteToEndOfParagraph(sender) }
    open func moveUp(_ sender: Any?) { nextResponder?.moveUp(sender) }
    open func moveDown(_ sender: Any?) { nextResponder?.moveDown(sender) }
    open func moveLeft(_ sender: Any?) { nextResponder?.moveLeft(sender) }
    open func moveRight(_ sender: Any?) { nextResponder?.moveRight(sender) }
    open func moveForward(_ sender: Any?) { nextResponder?.moveForward(sender) }
    open func moveBackward(_ sender: Any?) { nextResponder?.moveBackward(sender) }
    open func moveWordForward(_ sender: Any?) { nextResponder?.moveWordForward(sender) }
    open func moveWordBackward(_ sender: Any?) { nextResponder?.moveWordBackward(sender) }
    open func moveWordLeft(_ sender: Any?) { nextResponder?.moveWordLeft(sender) }
    open func moveWordRight(_ sender: Any?) { nextResponder?.moveWordRight(sender) }
    open func moveToBeginningOfLine(_ sender: Any?) { nextResponder?.moveToBeginningOfLine(sender) }
    open func moveToEndOfLine(_ sender: Any?) { nextResponder?.moveToEndOfLine(sender) }
    open func moveToBeginningOfParagraph(_ sender: Any?) { nextResponder?.moveToBeginningOfParagraph(sender) }
    open func moveToEndOfParagraph(_ sender: Any?) { nextResponder?.moveToEndOfParagraph(sender) }
    open func moveToBeginningOfDocument(_ sender: Any?) { nextResponder?.moveToBeginningOfDocument(sender) }
    open func moveToEndOfDocument(_ sender: Any?) { nextResponder?.moveToEndOfDocument(sender) }
    open func moveUpAndModifySelection(_ sender: Any?) { nextResponder?.moveUpAndModifySelection(sender) }
    open func moveDownAndModifySelection(_ sender: Any?) { nextResponder?.moveDownAndModifySelection(sender) }
    open func moveLeftAndModifySelection(_ sender: Any?) { nextResponder?.moveLeftAndModifySelection(sender) }
    open func moveRightAndModifySelection(_ sender: Any?) { nextResponder?.moveRightAndModifySelection(sender) }
    open func pageUp(_ sender: Any?) { nextResponder?.pageUp(sender) }
    open func pageDown(_ sender: Any?) { nextResponder?.pageDown(sender) }
    open func scrollPageUp(_ sender: Any?) { nextResponder?.scrollPageUp(sender) }
    open func scrollPageDown(_ sender: Any?) { nextResponder?.scrollPageDown(sender) }
    open func scrollLineUp(_ sender: Any?) { nextResponder?.scrollLineUp(sender) }
    open func scrollLineDown(_ sender: Any?) { nextResponder?.scrollLineDown(sender) }
    open func scrollToBeginningOfDocument(_ sender: Any?) { nextResponder?.scrollToBeginningOfDocument(sender) }
    open func scrollToEndOfDocument(_ sender: Any?) { nextResponder?.scrollToEndOfDocument(sender) }
    open func centerSelectionInVisibleArea(_ sender: Any?) { nextResponder?.centerSelectionInVisibleArea(sender) }
    open func indent(_ sender: Any?) { nextResponder?.indent(sender) }
    open func transpose(_ sender: Any?) { nextResponder?.transpose(sender) }
    open func capitalizeWord(_ sender: Any?) { nextResponder?.capitalizeWord(sender) }
    open func uppercaseWord(_ sender: Any?) { nextResponder?.uppercaseWord(sender) }
    open func lowercaseWord(_ sender: Any?) { nextResponder?.lowercaseWord(sender) }
    open func yank(_ sender: Any?) { nextResponder?.yank(sender) }
}

/// Selector names for the event methods, in the form the lowering tool gives
/// `#selector(keyDown(with:))`. See Sources/ObjCLowering/Naming.swift.
enum _NSSelector {
    private static func event(_ base: String) -> Selector { Selector(base + "WithWith:") }

    static let mouseDown = event("mouseDown")
    static let rightMouseDown = event("rightMouseDown")
    static let otherMouseDown = event("otherMouseDown")
    static let mouseUp = event("mouseUp")
    static let rightMouseUp = event("rightMouseUp")
    static let otherMouseUp = event("otherMouseUp")
    static let mouseMoved = event("mouseMoved")
    static let mouseDragged = event("mouseDragged")
    static let rightMouseDragged = event("rightMouseDragged")
    static let otherMouseDragged = event("otherMouseDragged")
    static let mouseEntered = event("mouseEntered")
    static let mouseExited = event("mouseExited")
    static let scrollWheel = event("scrollWheel")
    static let keyDown = event("keyDown")
    static let keyUp = event("keyUp")
    static let flagsChanged = event("flagsChanged")
    static let cursorUpdate = event("cursorUpdate")
    static let magnify = event("magnify")
    static let rotate = event("rotate")
    static let swipe = event("swipe")
    static let smartMagnify = event("smartMagnify")
    static let beginGesture = event("beginGesture")
    static let endGesture = event("endGesture")
    static let pressureChange = event("pressureChange")
    static let tabletPoint = event("tabletPoint")
    static let tabletProximity = event("tabletProximity")
    static let quickLook = event("quickLook")
}
