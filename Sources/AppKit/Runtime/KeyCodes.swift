import WSUPlatform

// Keys and modifiers: the platform's (Windows virtual-key codes and modifier
// keys) as AppKit's (Mac virtual key codes, `NSEvent.ModifierFlags`, and the
// private-use characters AppKit gives keys that type nothing).

enum _NSKey {
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    /// What `keyCode` is for a key the Mac keyboard has no code for. Zero
    /// would be the A key.
    static let unknown: UInt16 = 0xFFFF

    // MARK: Modifiers

    /// The platform's modifiers as AppKit's.
    ///
    /// Control stands for Command: it is the key Windows users press for the
    /// shortcuts that use Command on a Mac, and Mac code tests `.command`.
    /// Alt is Option. The Windows key, which seldom reaches an application,
    /// stands for Control. This is the only place the correspondence is
    /// written down.
    static func modifierFlags(_ modifiers: Modifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.command) }
        if modifiers.contains(.alt) { flags.insert(.option) }
        if modifiers.contains(.windows) { flags.insert(.control) }
        if modifiers.contains(.capsLock) { flags.insert(.capsLock) }
        return flags
    }

    /// The Mac key code of the modifier key that went down or up between two
    /// sets of modifiers: what a flags-changed event carries.
    static func keyCode(ofModifierChangedFrom old: Modifiers, to new: Modifiers) -> UInt16 {
        let changed = old.symmetricDifference(new)
        if changed.contains(.shift) { return 56 }
        if changed.contains(.control) { return 55 }   // Command
        if changed.contains(.alt) { return 58 }       // Option
        if changed.contains(.windows) { return 59 }   // Control
        if changed.contains(.capsLock) { return 57 }
        return unknown
    }

    // MARK: Key codes

    /// Mac virtual key codes by Windows virtual-key code.
    private static let macKeyCodes: [UInt32: UInt16] = {
        var codes: [UInt32: UInt16] = [
            0x08: 51,  // Backspace: the Mac's Delete
            0x09: 48,  // Tab
            0x0D: 36,  // Enter: Return
            0x1B: 53,  // Escape
            0x20: 49,  // Space
            0x21: 116, // Page Up
            0x22: 121, // Page Down
            0x23: 119, // End
            0x24: 115, // Home
            0x25: 123, // Left
            0x26: 126, // Up
            0x27: 124, // Right
            0x28: 125, // Down
            0x2D: 114, // Insert: the Mac's Help
            0x2E: 117, // Delete: the Mac's Forward Delete
            0x6A: 67, 0x6B: 69, 0x6D: 78, 0x6E: 65, 0x6F: 75,  // keypad * + - . /
            0xBA: 41, 0xBB: 24, 0xBC: 43, 0xBD: 27, 0xBE: 47, 0xBF: 44, 0xC0: 50,  // ; = , - . / `
            0xDB: 33, 0xDC: 42, 0xDD: 30, 0xDE: 39,  // [ \ ] '
        ]
        // Letters, in the order of the Mac's codes for A to Z.
        let letters: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (offset, code) in letters.enumerated() { codes[0x41 + UInt32(offset)] = code }
        // Digits 0 to 9 on the main keyboard, then on the keypad.
        let digits: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (offset, code) in digits.enumerated() { codes[0x30 + UInt32(offset)] = code }
        let keypad: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
        for (offset, code) in keypad.enumerated() { codes[0x60 + UInt32(offset)] = code }
        // F1 to F12.
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (offset, code) in functionKeys.enumerated() { codes[0x70 + UInt32(offset)] = code }
        return codes
    }()

    static func macKeyCode(forVirtualKey virtualKey: UInt32) -> UInt16 {
        macKeyCodes[virtualKey] ?? unknown
    }

    /// The characters AppKit reports for keys that type nothing on Windows:
    /// its function-key code points for the arrows and the navigation and
    /// function keys, and the control characters for Return, Tab, Escape and
    /// the two delete keys.
    private static let specialCharacters: [UInt32: UInt32] = {
        var characters: [UInt32: UInt32] = [
            0x08: 0x7F,    // Backspace types DEL on a Mac
            0x09: 0x09, 0x0D: 0x0D, 0x1B: 0x1B,
            0x26: 0xF700, 0x28: 0xF701, 0x25: 0xF702, 0x27: 0xF703,  // up, down, left, right
            0x2D: 0xF727, 0x2E: 0xF728, 0x24: 0xF729, 0x23: 0xF72B, 0x21: 0xF72C, 0x22: 0xF72D,
        ]
        for index in 0..<12 { characters[0x70 + UInt32(index)] = 0xF704 + UInt32(index) }
        return characters
    }()

    /// Whether AppKit sets the function flag for a key, as it does for the
    /// keys whose characters are function-key code points.
    static func isFunctionKey(_ virtualKey: UInt32) -> Bool {
        (specialCharacters[virtualKey] ?? 0) >= 0xF700
    }

    /// Whether AppKit sets the numeric-pad flag for a key: the keypad, and
    /// the arrows, which on the original keyboards were part of it.
    static func isNumericPadKey(_ virtualKey: UInt32) -> Bool {
        (0x60...0x6F).contains(virtualKey) || (0x25...0x28).contains(virtualKey)
    }

    /// The characters of a key event as AppKit reports them. Where the
    /// platform gives none (a navigation key, or a letter with Control down,
    /// which on a Mac is Command and leaves the letter as it is), the key's
    /// special character or its characters without modifiers are used.
    static func characters(of event: KeyEvent) -> (characters: String, ignoringModifiers: String) {
        if let scalar = specialCharacters[event.virtualKey].flatMap(Unicode.Scalar.init) {
            let text = String(Character(scalar))
            return (text, text)
        }
        let plain = event.charactersIgnoringModifiers
        let typed = event.characters.isEmpty || event.characters.unicodeScalars.allSatisfy({ $0.value < 0x20 })
            ? plain : event.characters
        return (typed, plain)
    }
}
