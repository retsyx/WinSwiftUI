import WSUPlatform

// Key equivalents: an item's `keyEquivalent` and modifier mask as the
// platform's shortcut, and as a match for a key event.
//
// The modifiers are mapped as the core maps them the other way (see
// `_NSKey.modifierFlags`): Command is Control, Option is Alt, and Control is
// the Windows key. An upper-case letter takes Shift, as in AppKit. Keys are
// Windows virtual keys, placed as on a US keyboard; a punctuation character
// that the US keyboard types with Shift takes Shift.

enum _NSKeyEquivalent {
    /// The platform's modifiers for AppKit's.
    static func platformModifiers(_ flags: NSEvent.ModifierFlags) -> Modifiers {
        var result: Modifiers = []
        if flags.contains(.command) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.alt) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.windows) }
        return result
    }

    /// The platform's shortcut for a key equivalent, or nil for none or one
    /// the platform has no key for.
    static func shortcut(_ keyEquivalent: String, mask: NSEvent.ModifierFlags) -> KeyShortcut? {
        let scalars = keyEquivalent.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first, let (key, shift) = virtualKey(for: scalar) else { return nil }
        var modifiers = platformModifiers(mask)
        if shift { modifiers.insert(.shift) }
        return KeyShortcut(virtualKey: key, modifiers: modifiers)
    }

    /// The Windows virtual key that types a key equivalent's character, and
    /// whether it takes Shift.
    static func virtualKey(for scalar: Unicode.Scalar) -> (key: UInt32, shift: Bool)? {
        switch scalar.value {
        case 0x0D, 0x0A, 0x03: return (0x0D, false)   // Return, newline, Enter
        case 0x1B: return (0x1B, false)               // Escape
        case 0x09: return (0x09, false)               // Tab
        case 0x19: return (0x09, true)                // Back tab
        case 0x20: return (0x20, false)               // Space
        case 0x08, 0x7F: return (0x08, false)         // the Mac's Delete is Backspace
        case 0xF728: return (0x2E, false)             // Forward Delete
        case 0xF700: return (0x26, false)             // Up
        case 0xF701: return (0x28, false)             // Down
        case 0xF702: return (0x25, false)             // Left
        case 0xF703: return (0x27, false)             // Right
        case 0xF704...0xF71B: return (0x70 + scalar.value - 0xF704, false)  // F1 to F24
        case 0xF727: return (0x2D, false)             // Insert, the Mac's Help
        case 0xF729: return (0x24, false)             // Home
        case 0xF72B: return (0x23, false)             // End
        case 0xF72C: return (0x21, false)             // Page Up
        case 0xF72D: return (0x22, false)             // Page Down
        default: break
        }
        let character = Character(scalar)
        guard character.isASCII, let ascii = character.asciiValue else { return nil }
        if character.isLetter {
            return (UInt32(character.uppercased().unicodeScalars.first!.value), character.isUppercase)
        }
        if character.isNumber { return (UInt32(ascii), false) }
        for (code, plain, shifted) in usKeys {
            if character == plain { return (code, false) }
            if character == shifted { return (code, true) }
        }
        return nil
    }

    /// The US keyboard's punctuation keys: each key, its character, and its
    /// character with Shift.
    private static let usKeys: [(UInt32, Character, Character)] = [
        (0xBA, ";", ":"), (0xBB, "=", "+"), (0xBC, ",", "<"), (0xBD, "-", "_"), (0xBE, ".", ">"),
        (0xBF, "/", "?"), (0xC0, "`", "~"), (0xDB, "[", "{"), (0xDC, "\\", "|"), (0xDD, "]", "}"),
        (0xDE, "'", "\""),
        (0x31, "1", "!"), (0x32, "2", "@"), (0x33, "3", "#"), (0x34, "4", "$"), (0x35, "5", "%"),
        (0x36, "6", "^"), (0x37, "7", "&"), (0x38, "8", "*"), (0x39, "9", "("), (0x30, "0", ")"),
    ]

    /// Whether a key-down is an item's key equivalent: the same character,
    /// letters in either case, with exactly the item's modifiers (and Shift
    /// for an upper-case letter, or optionally for a character typed with it).
    static func event(_ event: NSEvent, matches keyEquivalent: String, mask: NSEvent.ModifierFlags) -> Bool {
        guard !keyEquivalent.isEmpty, let typed = event.charactersIgnoringModifiers, !typed.isEmpty else { return false }
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        var required = mask.intersection(relevant)
        let held = event.modifierFlags.intersection(relevant)
        let isLetter = keyEquivalent.count == 1 && keyEquivalent.first!.isLetter
        if isLetter, keyEquivalent.first!.isUppercase { required.insert(.shift) }
        guard typed.lowercased() == keyEquivalent.lowercased() else { return false }
        return held == required || (!isLetter && held == required.union(.shift))
    }
}

extension NSMenu {
    /// What `performKeyEquivalent(with:)` does. A menu whose delegate fills
    /// it in is filled in first, as AppKit does when the delegate cannot say
    /// whether it has the key equivalent. The item found is validated before
    /// it is performed; a disabled one leaves the key to others.
    func _performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let (menu, item) = _item(withKeyEquivalent: event) else { return false }
        if menu.autoenablesItems { item.isEnabled = menu._validate(item) }
        guard item.isEnabled else { return false }
        menu._perform(item)
        return true
    }

    /// The first item, depth first, whose key equivalent the event is.
    func _item(withKeyEquivalent event: NSEvent) -> (NSMenu, NSMenuItem)? {
        delegate?.menuNeedsUpdate(self)
        for item in items where !item.isSeparatorItem && !item.isHidden {
            if let submenu = item.submenu {
                if let found = submenu._item(withKeyEquivalent: event) { return found }
            } else if _NSKeyEquivalent.event(event, matches: item.keyEquivalent, mask: item.keyEquivalentModifierMask) {
                return (self, item)
            }
        }
        return nil
    }
}
