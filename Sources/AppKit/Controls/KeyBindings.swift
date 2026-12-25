// The key bindings `interpretKeyEvents(_:)` applies: which command a key
// with its modifiers is, as AppKit's standard bindings say, for the keys a
// Windows keyboard has. Modifiers are AppKit's, as the core maps them from
// the platform's (Control is Command, Alt is Option, the Windows key is
// Control).
//
// A key with a binding is sent as `doCommand(by:)`. A key without one that
// types text, with neither Command nor Control held, is sent as
// `insertText(_:)`. Anything else is the `noop:` command, which nothing
// implements, so it travels the responder chain and beeps at its end, as an
// unbound key does in AppKit. There is no input method here: the platform's
// text controls compose text themselves.

enum _NSKeyBindings {
    private struct Binding: Hashable {
        var character: UInt32
        var modifiers: UInt
    }

    private static let relevant: NSEvent.ModifierFlags = [.shift, .control, .option, .command]

    private static let table: [Binding: Selector] = {
        var table: [Binding: Selector] = [:]
        func bind(_ character: UInt32, _ modifiers: NSEvent.ModifierFlags, _ selector: String) {
            table[Binding(character: character, modifiers: modifiers.rawValue)] = Selector(selector)
        }
        func bind(_ character: UInt32, _ selector: String) {
            bind(character, [], selector)
        }
        let (up, down, left, right): (UInt32, UInt32, UInt32, UInt32) = (0xF700, 0xF701, 0xF702, 0xF703)
        let (home, end, pageUp, pageDown, forwardDelete): (UInt32, UInt32, UInt32, UInt32, UInt32) =
            (0xF729, 0xF72B, 0xF72C, 0xF72D, 0xF728)

        // Return, the keypad's Enter, Tab and Escape.
        for enter: UInt32 in [0x0D, 0x03] {
            bind(enter, "insertNewline:")
            bind(enter, .shift, "insertNewline:")
            bind(enter, .option, "insertNewlineIgnoringFieldEditor:")
        }
        bind(0x09, "insertTab:")
        bind(0x09, .shift, "insertBacktab:")
        bind(0x19, "insertBacktab:")
        bind(0x19, .shift, "insertBacktab:")
        bind(0x09, .option, "insertTabIgnoringFieldEditor:")
        bind(0x1B, "cancelOperation:")
        bind(0x2E, .command, "cancelOperation:")

        // Deleting.
        for backspace: UInt32 in [0x7F, 0x08] {
            bind(backspace, "deleteBackward:")
            bind(backspace, .shift, "deleteBackward:")
            bind(backspace, .option, "deleteWordBackward:")
            bind(backspace, .command, "deleteToBeginningOfLine:")
        }
        bind(forwardDelete, "deleteForward:")
        bind(forwardDelete, .option, "deleteWordForward:")

        // The arrows.
        bind(up, "moveUp:")
        bind(up, .shift, "moveUpAndModifySelection:")
        bind(up, .option, "moveToBeginningOfParagraph:")
        bind(up, [.option, .shift], "moveParagraphBackwardAndModifySelection:")
        bind(up, .command, "moveToBeginningOfDocument:")
        bind(up, [.command, .shift], "moveToBeginningOfDocumentAndModifySelection:")
        bind(up, .control, "scrollPageUp:")
        bind(down, "moveDown:")
        bind(down, .shift, "moveDownAndModifySelection:")
        bind(down, .option, "moveToEndOfParagraph:")
        bind(down, [.option, .shift], "moveParagraphForwardAndModifySelection:")
        bind(down, .command, "moveToEndOfDocument:")
        bind(down, [.command, .shift], "moveToEndOfDocumentAndModifySelection:")
        bind(down, .control, "scrollPageDown:")
        bind(left, "moveLeft:")
        bind(left, .shift, "moveLeftAndModifySelection:")
        bind(left, .option, "moveWordLeft:")
        bind(left, [.option, .shift], "moveWordLeftAndModifySelection:")
        bind(left, .command, "moveToLeftEndOfLine:")
        bind(left, [.command, .shift], "moveToLeftEndOfLineAndModifySelection:")
        bind(right, "moveRight:")
        bind(right, .shift, "moveRightAndModifySelection:")
        bind(right, .option, "moveWordRight:")
        bind(right, [.option, .shift], "moveWordRightAndModifySelection:")
        bind(right, .command, "moveToRightEndOfLine:")
        bind(right, [.command, .shift], "moveToRightEndOfLineAndModifySelection:")

        // Home, End, Page Up and Page Down.
        bind(home, "scrollToBeginningOfDocument:")
        bind(home, .shift, "moveToBeginningOfDocumentAndModifySelection:")
        bind(end, "scrollToEndOfDocument:")
        bind(end, .shift, "moveToEndOfDocumentAndModifySelection:")
        bind(pageUp, "scrollPageUp:")
        bind(pageUp, .shift, "pageUpAndModifySelection:")
        bind(pageUp, .option, "pageUp:")
        bind(pageDown, "scrollPageDown:")
        bind(pageDown, .shift, "pageDownAndModifySelection:")
        bind(pageDown, .option, "pageDown:")
        return table
    }()

    /// The command a key-down is bound to, if any.
    static func command(for event: NSEvent) -> Selector? {
        guard let scalar = (event.charactersIgnoringModifiers ?? event.characters)?.unicodeScalars.first else { return nil }
        let modifiers = event.modifierFlags.intersection(relevant)
        return table[Binding(character: scalar.value, modifiers: modifiers.rawValue)]
    }

    /// What a key-down is to a view that takes text.
    enum Meaning {
        case command(Selector)
        case text(String)
    }

    static func meaning(of event: NSEvent) -> Meaning {
        if let selector = command(for: event) { return .command(selector) }
        if event.modifierFlags.isDisjoint(with: [.command, .control]), let text = event.characters, types(text) { return .text(text) }
        return .command(Selector("noop:"))
    }

    /// What `interpretKeyEvents(_:)` does with one event for a responder
    /// that has no input context (Controls/TextInput.swift).
    @MainActor
    static func interpret(_ event: NSEvent, for responder: NSResponder) {
        guard event.type == .keyDown else { return }
        switch meaning(of: event) {
        case .command(let selector): responder.doCommand(by: selector)
        case .text(let text): responder.insertText(text)
        }
    }

    /// Whether characters are text: no control characters and none of the
    /// private-use code points AppKit gives keys that type nothing.
    static func types(_ characters: String) -> Bool {
        !characters.isEmpty && characters.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return value >= 0x20 && value != 0x7F && !(0x80...0x9F).contains(value) && !(0xF700...0xF8FF).contains(value)
        }
    }
}
