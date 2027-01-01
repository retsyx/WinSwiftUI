import ShimSupport
import WSUPlatform

/// The text view that edits a text field's text while the field is first
/// responder, as AppKit's field editor does.
///
/// It is a subview of the field while it works on it, and the window's first
/// responder, so `currentEditor()` and `window.firstResponder` agree as in
/// AppKit. It shows nothing of its own: it drives the field's platform
/// field, and its text storage keeps the field's text as the user types it.
/// What a text view tells its delegate, a field editor tells its field,
/// which relays it to the field's delegate as the control's notifications.
///
/// An editing session runs from the moment the field editor becomes first
/// responder until its end is announced: when the user presses Return, or
/// the field editor resigns. AppKit announces the end even when nothing was
/// typed, and so does this; the beginning is announced at the first change.
///
/// Typing is undone through the window's undo manager while the session lasts.
/// What it recorded is forgotten with the session, and when the program gives
/// the field another text: it would be put back into a text it does not fit.
final class _NSFieldEditor: NSTextView {
    weak var _control: NSTextField?

    /// The session's end is still to be announced.
    var _sessionOpen = false

    init(control: NSTextField) {
        _control = control
        super.init(frame: .zero)
        isFieldEditor = true
        isRichText = false
        // What is typed into a secure field is kept nowhere else.
        allowsUndo = !_isSecure
        drawsBackground = false
        // It covers the field it edits, whatever size the field takes.
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { unimplemented() }

    override var canBecomeKeyView: Bool { false }
    override var _ownsPlatformElement: Bool { false }
    override var _editorField: (any PlatformField)? { _control?._field }
    override var _focusElement: (any PlatformElement)? { _control?._field ?? _control?._element }
    override var _keyWindow: NSWindow? { window ?? _control?.window }
    override var _isSecure: Bool { _control is NSSecureTextField }

    /// The field is becoming first responder: the editor takes its text,
    /// and the field's selection or all of its text.
    func _beginSession(with field: any PlatformField, selectingAll: Bool) {
        _cancelPendingRemoval()
        isEditable = _control?.isEditable ?? true
        isSelectable = true
        _storage.replaceCharacters(in: NSRange(location: 0, length: _storage.length), with: field.text)
        _sessionOpen = true
        _editingBegan = false
        _refusesEdits = false
        _pendingMovement = nil
        let length = (field.text as NSString).length
        setSelectedRange(selectingAll ? NSRange(location: 0, length: length) : field.selection)
    }

    /// The field's value was set while it is being edited: the editor
    /// holds the new text, and nobody is told.
    func _controlTextChanged(_ text: String) {
        guard _storage.string != text else { return }
        _forgetUndo()
        _storage.replaceCharacters(in: NSRange(location: 0, length: _storage.length), with: text)
        setSelectedRange(selectedRange())
    }

    private func _forgetUndo() {
        _breakTypingUndo()
        (undoManager ?? _keyWindow?.undoManager)?.removeAllActions(withTarget: self)
    }

    /// The text changed by program: the field's value follows.
    override func _textDidChangeByProgram() {
        super._textDidChangeByProgram()
        _control?._takeValueFromEditor(_storage.string)
    }

    // MARK: What the field is told

    override func _askShouldBeginEditing() -> Bool {
        guard let control = _control else { return true }
        return control.textShouldBeginEditing(self)
    }

    override func _askShouldEndEditing() -> Bool {
        guard let control = _control else { return true }
        return control.textShouldEndEditing(self)
    }

    override func _announceBeginEditing() {
        _sessionOpen = true
        let notification = Notification(name: NSText.didBeginEditingNotification, object: self)
        NotificationCenter.default.post(notification)
        _control?.textDidBeginEditing(notification)
    }

    /// The text changed by the user's edit: the field's value follows, its
    /// delegate is told, and a continuous field sends its action.
    override func didChangeText() {
        _control?._takeValueFromEditor(_storage.string)
        let notification = Notification(name: NSText.didChangeNotification, object: self)
        NotificationCenter.default.post(notification)
        guard let control = _control else { return }
        control.textDidChange(notification)
        if control.isContinuous { control.sendAction(control.action, to: control.target) }
    }

    override func _delegatePerforms(_ selector: Selector) -> Bool {
        guard let control = _control, let delegate = control.delegate else { return false }
        return delegate.control(control, textView: self, doCommandBy: selector)
    }

    /// The platform's field closed the user's edit session: Return was
    /// pressed, or the field lost focus.
    override func _endEditingFromPlatform() {
        _refusesEdits = false
        _endSession(movement: _pendingMovement ?? _NSTextMovement.other)
    }

    /// Announces the end of the session, once.
    func _endSession(movement: Int) {
        _pendingMovement = nil
        _refusesEdits = false
        guard _sessionOpen else { return }
        _sessionOpen = false
        _editingBegan = false
        _forgetUndo()
        let notification = Notification(name: NSText.didEndEditingNotification, object: self,
                                        userInfo: [_NSTextMovement.key: movement])
        NotificationCenter.default.post(notification)
        _control?.textDidEndEditing(notification)
    }

    /// Resigning ends the session, if the field lets an edited text go;
    /// the editor leaves the field soon after, outside the change of first
    /// responder.
    override func resignFirstResponder() -> Bool {
        if _editingBegan, !_askShouldEndEditing() { return false }
        _endSession(movement: _pendingMovement ?? _NSTextMovement.other)
        _scheduleRemoval()
        return true
    }

    private var _removalScheduled = false

    private func _scheduleRemoval() {
        guard !_removalScheduled else { return }
        _removalScheduled = true
        let box = _UncheckedBox(_WeakView(self))
        Platform.current.post {
            guard let editor = box.value.view as? _NSFieldEditor, editor._removalScheduled else { return }
            editor._removalScheduled = false
            if editor.window?.firstResponder !== editor { editor.removeFromSuperview() }
        }
    }

    private func _cancelPendingRemoval() {
        _removalScheduled = false
    }

    // MARK: Commands

    /// Return ends the field's editing. From the field's own key, the
    /// platform ends it and the field sends its action; called for itself,
    /// the editing ends here and the field sends its action. A field whose
    /// delegate will not let edited text go keeps editing, with a beep.
    override func insertNewline(_ sender: Any?) {
        if _editingBegan, !_askShouldEndEditing() {
            NSSound.beep()
            return
        }
        if _isHandlingPlatformKey {
            _pendingMovement = _NSTextMovement.return
            _passKeyToPlatform = true
        } else if let control = _control {
            control._userPressedReturn()
        }
    }

    /// Tab moves to the next key view and Shift-Tab to the previous one.
    override func insertTab(_ sender: Any?) { _moveKeyView(after: true) }
    override func insertBacktab(_ sender: Any?) { _moveKeyView(after: false) }

    /// The user's own Tab moves in the platform's focus order, unless the app
    /// linked the field to a view (Runtime/KeyViews.swift). With nowhere else
    /// to go, the editing ends and begins again with all the text selected.
    private func _moveKeyView(after: Bool) {
        _pendingMovement = after ? _NSTextMovement.tab : _NSTextMovement.backtab
        guard let control = _control, let window = _keyWindow,
              !_isHandlingPlatformKey || control._hasLinkedKeyView(after: after) else {
            _passKeyToPlatform = _isHandlingPlatformKey
            return
        }
        defer { _pendingMovement = nil }
        let next = after ? control.nextValidKeyView : control.previousValidKeyView
        if let next, next !== control {
            if after { window.selectKeyView(following: control) } else { window.selectKeyView(preceding: control) }
        } else if let field = _editorField, !_editingBegan || _askShouldEndEditing() {
            _endSession(movement: after ? _NSTextMovement.tab : _NSTextMovement.backtab)
            if window.firstResponder === self { _beginSession(with: field, selectingAll: true) }
        }
    }

    /// One line has no line above or below: Up goes to the start of the
    /// text and Down to its end, as in AppKit's field editor.
    override func moveUp(_ sender: Any?) {
        _performNatively { setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    override func moveDown(_ sender: Any?) {
        _performNatively { setSelectedRange(NSRange(location: _storage.length, length: 0)) }
    }
}
