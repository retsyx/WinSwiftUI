import ShimSupport

// Undo in a text view, as AppKit's text view does it.
//
// A text view whose `allowsUndo` is true registers each edit with its undo
// manager (`undoManager`: the delegate's `undoManager(for:)`, or the
// responder chain's, which is the window's): typing, `insertText`,
// `insertNewline` and its relatives, the deletes, paste, cut and `delete:`,
// and the commit of marked text. Edits the program makes (`string`,
// `replaceCharacters(in:with:)`) are not registered, as in AppKit.
//
// Typing coalesces: consecutive typing, deleting and inserting at the same
// place is one group, "Typing", however many events it took, until
// something breaks it: `breakUndoCoalescing()`, the insertion point moving
// other than by the typing, a group the undo manager opens for something
// else (another registration, or an undo or a redo), text set by the
// program, or a composition beginning. Paste, cut and `delete:` stand alone,
// as "Paste", "Cut" and "Delete".
//
// One undo registration covers the whole run of typing: it records the
// range the typing has made and the text that range held before. Later
// typing that touches the range widens the record instead of registering
// again, so undoing puts the text back as it was before the run began, in
// one step. Undoing replaces the text by program, which registers nothing
// new; it records the inverse with the undo manager, which keeps it as the
// redo. The delegate and observers are told the text changed, so bindings
// follow; the delegate is not asked first (`shouldChangeText`), since an
// undo cannot be refused part way. The restored text is selected.
//
// The platform's editor keeps its own undo history: it records the user's
// typing as it records anything typed into it. The two stay consistent
// because the application's undo runs first: the menu bar sees Ctrl+Z and
// Ctrl+Y before the focused control (note 63 in Bridge/INTERFACE-RULINGS.md),
// and the Edit menu's Undo and Redo are enabled while the undo manager can
// undo or redo (Runtime/WindowActions.swift). An undo or a redo sets the
// editor's text by program, which the editor does not record as an edit of
// its own. The editor's own history is reached only when the window's undo
// manager has nothing to undo or redo (the item is disabled, and the key
// goes on to the focused control): then the editor may undo the typing it
// recorded since its text was last set, and that change reaches the text
// view as the user's edit, registered as such.

/// What one undo registration of a text view puts back: the text that was
/// in `length` UTF-16 units at `location`, before the edits it records.
final class _NSTextUndoRecord {
    var location: Int
    var length: Int
    var original: String

    init(location: Int, length: Int, original: String) {
        self.location = location
        self.length = length
        self.original = original
    }
}

/// The run of typing a text view is coalescing.
final class _NSTextTypingUndo {
    let record: _NSTextUndoRecord
    weak var manager: UndoManager?
    let observer: any NSObjectProtocol

    init(record: _NSTextUndoRecord, manager: UndoManager, observer: any NSObjectProtocol) {
        self.record = record
        self.manager = manager
        self.observer = observer
    }
}

extension NSTextView {
    /// Records an edit: `replaced` was the text at `location` before it,
    /// and `newLength` UTF-16 units of new text are there now. Typing (no
    /// `_undoActionName`) widens the run being coalesced when it touches
    /// it; anything else is registered on its own, under its name. Nothing
    /// is recorded unless the view allows undo and its undo manager records.
    func _registerUndo(location: Int, replaced: String, newLength: Int) {
        let replacedLength = (replaced as NSString).length
        guard replacedLength > 0 || newLength > 0 else { return }
        guard allowsUndo, let manager = undoManager, manager.isUndoRegistrationEnabled,
              !manager.isUndoing, !manager.isRedoing else {
            _breakTypingUndo()
            return
        }
        if _undoActionName == nil, let typing = _typingUndo, typing.manager === manager {
            let record = typing.record
            let end = record.location + record.length
            if location <= end, location + replacedLength >= record.location {
                // The run widens to cover this edit too. What the edit
                // replaced outside the run was text from before the run.
                let low = min(location, record.location)
                let high = max(location + replacedLength, end)
                let text = replaced as NSString
                let before = record.location > location ? text.substring(to: record.location - location) : ""
                let after = high > end ? text.substring(from: end - location) : ""
                record.original = before + record.original + after
                record.location = low
                record.length = (high - low) - replacedLength + newLength
                return
            }
        }
        _breakTypingUndo()
        let record = _NSTextUndoRecord(location: location, length: newLength, original: replaced)
        _isRegisteringUndo = true
        manager.registerUndo(withTarget: self) { [weak manager] view in
            MainActor.assumeIsolated { view._performUndo(of: record, with: manager) }
        }
        manager.setActionName(_undoActionName ?? "Typing")
        _isRegisteringUndo = false
        guard _undoActionName == nil else { return }
        // Any group the manager opens from now on, other than for this
        // view's own registration, ends the run.
        let observer = NotificationCenter.default.addObserver(forName: .NSUndoManagerDidOpenUndoGroup, object: manager,
                                                              queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self._isRegisteringUndo else { return }
                self._breakTypingUndo()
            }
        }
        _typingUndo = _NSTextTypingUndo(record: record, manager: manager, observer: observer)
    }

    /// Ends the run of typing being coalesced: later typing is undone apart.
    func _breakTypingUndo() {
        guard let typing = _typingUndo else { return }
        _typingUndo = nil
        NotificationCenter.default.removeObserver(typing.observer)
    }

    /// The selection changed. Unless an edit moved it, or it is the
    /// insertion point at the end of the run of typing (where the platform
    /// may report the caret after the text it typed), the run ends.
    func _selectionMovedForUndo(to ranges: [NSRange]) {
        guard !_isEditingText, let typing = _typingUndo else { return }
        let end = typing.record.location + typing.record.length
        if ranges.count == 1, ranges[0] == NSRange(location: end, length: 0) { return }
        _breakTypingUndo()
    }

    /// Runs `body`, whose edits are undone under `name` and not coalesced.
    /// An edit already named (cut deletes) keeps its name.
    func _withUndoActionName(_ name: String, _ body: () -> Void) {
        let outer = _undoActionName
        if outer == nil { _undoActionName = name }
        defer { _undoActionName = outer }
        body()
    }

    /// Puts back what a record holds, registering the inverse with the undo
    /// manager that is undoing (or redoing), which keeps it as the redo (or
    /// the undo). The text is replaced by program: nothing new is typed.
    func _performUndo(of record: _NSTextUndoRecord, with manager: UndoManager?) {
        _breakTypingUndo()
        _clearMarking()
        let length = _storage.length
        let location = min(max(0, record.location), length)
        let range = NSRange(location: location, length: min(max(0, record.length), length - location))
        let current = (_storage.string as NSString).substring(with: range)
        let restoredLength = (record.original as NSString).length
        if let manager {
            let inverse = _NSTextUndoRecord(location: location, length: restoredLength, original: current)
            manager.registerUndo(withTarget: self) { [weak manager] view in
                MainActor.assumeIsolated { view._performUndo(of: inverse, with: manager) }
            }
        }
        _isEditingText = true
        defer { _isEditingText = false }
        _storage.replaceCharacters(in: range, with: record.original)
        _restyleStorage()
        if let field = _editorField, field.text != _storage.string { field.text = _storage.string }
        didChangeText()
        setSelectedRange(NSRange(location: location, length: restoredLength))
        _textDidChangeSize()
    }
}
