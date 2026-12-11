// The characters AppKit gives keys that type nothing: the arrows, the
// function keys and the navigation keys, as code points in Unicode's private
// use area, which a key event carries in `characters` and
// `charactersIgnoringModifiers`. The values are the ones Apple documents.
// Runtime/KeyCodes.swift makes the events of the keys a Windows keyboard has.

public let NSUpArrowFunctionKey = 0xF700
public let NSDownArrowFunctionKey = 0xF701
public let NSLeftArrowFunctionKey = 0xF702
public let NSRightArrowFunctionKey = 0xF703
public let NSF1FunctionKey = 0xF704
public let NSF2FunctionKey = 0xF705
public let NSF3FunctionKey = 0xF706
public let NSF4FunctionKey = 0xF707
public let NSF5FunctionKey = 0xF708
public let NSF6FunctionKey = 0xF709
public let NSF7FunctionKey = 0xF70A
public let NSF8FunctionKey = 0xF70B
public let NSF9FunctionKey = 0xF70C
public let NSF10FunctionKey = 0xF70D
public let NSF11FunctionKey = 0xF70E
public let NSF12FunctionKey = 0xF70F
public let NSF13FunctionKey = 0xF710
public let NSF14FunctionKey = 0xF711
public let NSF15FunctionKey = 0xF712
public let NSF16FunctionKey = 0xF713
public let NSF17FunctionKey = 0xF714
public let NSF18FunctionKey = 0xF715
public let NSF19FunctionKey = 0xF716
public let NSF20FunctionKey = 0xF717
public let NSF21FunctionKey = 0xF718
public let NSF22FunctionKey = 0xF719
public let NSF23FunctionKey = 0xF71A
public let NSF24FunctionKey = 0xF71B
public let NSF25FunctionKey = 0xF71C
public let NSF26FunctionKey = 0xF71D
public let NSF27FunctionKey = 0xF71E
public let NSF28FunctionKey = 0xF71F
public let NSF29FunctionKey = 0xF720
public let NSF30FunctionKey = 0xF721
public let NSF31FunctionKey = 0xF722
public let NSF32FunctionKey = 0xF723
public let NSF33FunctionKey = 0xF724
public let NSF34FunctionKey = 0xF725
public let NSF35FunctionKey = 0xF726
public let NSInsertFunctionKey = 0xF727
public let NSDeleteFunctionKey = 0xF728
public let NSHomeFunctionKey = 0xF729
public let NSBeginFunctionKey = 0xF72A
public let NSEndFunctionKey = 0xF72B
public let NSPageUpFunctionKey = 0xF72C
public let NSPageDownFunctionKey = 0xF72D
public let NSPrintScreenFunctionKey = 0xF72E
public let NSScrollLockFunctionKey = 0xF72F
public let NSPauseFunctionKey = 0xF730
public let NSSysReqFunctionKey = 0xF731
public let NSBreakFunctionKey = 0xF732
public let NSResetFunctionKey = 0xF733
public let NSStopFunctionKey = 0xF734
public let NSMenuFunctionKey = 0xF735
public let NSUserFunctionKey = 0xF736
public let NSSystemFunctionKey = 0xF737
public let NSPrintFunctionKey = 0xF738
public let NSClearLineFunctionKey = 0xF739
public let NSClearDisplayFunctionKey = 0xF73A
public let NSInsertLineFunctionKey = 0xF73B
public let NSDeleteLineFunctionKey = 0xF73C
public let NSInsertCharFunctionKey = 0xF73D
public let NSDeleteCharFunctionKey = 0xF73E
public let NSPrevFunctionKey = 0xF73F
public let NSNextFunctionKey = 0xF740
public let NSSelectFunctionKey = 0xF741
public let NSExecuteFunctionKey = 0xF742
public let NSUndoFunctionKey = 0xF743
public let NSRedoFunctionKey = 0xF744
public let NSFindFunctionKey = 0xF745
public let NSHelpFunctionKey = 0xF746
public let NSModeSwitchFunctionKey = 0xF747

extension NSEvent {
    /// A key that types nothing, as the character AppKit gives it, or one
    /// of the control characters Return, Tab, Escape and the delete keys
    /// type.
    public struct SpecialKey: RawRepresentable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let upArrow = SpecialKey(rawValue: NSUpArrowFunctionKey)
        public static let downArrow = SpecialKey(rawValue: NSDownArrowFunctionKey)
        public static let leftArrow = SpecialKey(rawValue: NSLeftArrowFunctionKey)
        public static let rightArrow = SpecialKey(rawValue: NSRightArrowFunctionKey)
        public static let f1 = SpecialKey(rawValue: NSF1FunctionKey)
        public static let f2 = SpecialKey(rawValue: NSF2FunctionKey)
        public static let f3 = SpecialKey(rawValue: NSF3FunctionKey)
        public static let f4 = SpecialKey(rawValue: NSF4FunctionKey)
        public static let f5 = SpecialKey(rawValue: NSF5FunctionKey)
        public static let f6 = SpecialKey(rawValue: NSF6FunctionKey)
        public static let f7 = SpecialKey(rawValue: NSF7FunctionKey)
        public static let f8 = SpecialKey(rawValue: NSF8FunctionKey)
        public static let f9 = SpecialKey(rawValue: NSF9FunctionKey)
        public static let f10 = SpecialKey(rawValue: NSF10FunctionKey)
        public static let f11 = SpecialKey(rawValue: NSF11FunctionKey)
        public static let f12 = SpecialKey(rawValue: NSF12FunctionKey)
        public static let f13 = SpecialKey(rawValue: NSF13FunctionKey)
        public static let f14 = SpecialKey(rawValue: NSF14FunctionKey)
        public static let f15 = SpecialKey(rawValue: NSF15FunctionKey)
        public static let f16 = SpecialKey(rawValue: NSF16FunctionKey)
        public static let f17 = SpecialKey(rawValue: NSF17FunctionKey)
        public static let f18 = SpecialKey(rawValue: NSF18FunctionKey)
        public static let f19 = SpecialKey(rawValue: NSF19FunctionKey)
        public static let f20 = SpecialKey(rawValue: NSF20FunctionKey)
        public static let f21 = SpecialKey(rawValue: NSF21FunctionKey)
        public static let f22 = SpecialKey(rawValue: NSF22FunctionKey)
        public static let f23 = SpecialKey(rawValue: NSF23FunctionKey)
        public static let f24 = SpecialKey(rawValue: NSF24FunctionKey)
        public static let f25 = SpecialKey(rawValue: NSF25FunctionKey)
        public static let f26 = SpecialKey(rawValue: NSF26FunctionKey)
        public static let f27 = SpecialKey(rawValue: NSF27FunctionKey)
        public static let f28 = SpecialKey(rawValue: NSF28FunctionKey)
        public static let f29 = SpecialKey(rawValue: NSF29FunctionKey)
        public static let f30 = SpecialKey(rawValue: NSF30FunctionKey)
        public static let f31 = SpecialKey(rawValue: NSF31FunctionKey)
        public static let f32 = SpecialKey(rawValue: NSF32FunctionKey)
        public static let f33 = SpecialKey(rawValue: NSF33FunctionKey)
        public static let f34 = SpecialKey(rawValue: NSF34FunctionKey)
        public static let f35 = SpecialKey(rawValue: NSF35FunctionKey)
        public static let insert = SpecialKey(rawValue: NSInsertFunctionKey)
        public static let deleteForward = SpecialKey(rawValue: NSDeleteFunctionKey)
        public static let home = SpecialKey(rawValue: NSHomeFunctionKey)
        public static let begin = SpecialKey(rawValue: NSBeginFunctionKey)
        public static let end = SpecialKey(rawValue: NSEndFunctionKey)
        public static let pageUp = SpecialKey(rawValue: NSPageUpFunctionKey)
        public static let pageDown = SpecialKey(rawValue: NSPageDownFunctionKey)
        public static let printScreen = SpecialKey(rawValue: NSPrintScreenFunctionKey)
        public static let scrollLock = SpecialKey(rawValue: NSScrollLockFunctionKey)
        public static let pause = SpecialKey(rawValue: NSPauseFunctionKey)
        public static let sysReq = SpecialKey(rawValue: NSSysReqFunctionKey)
        public static let `break` = SpecialKey(rawValue: NSBreakFunctionKey)
        public static let reset = SpecialKey(rawValue: NSResetFunctionKey)
        public static let stop = SpecialKey(rawValue: NSStopFunctionKey)
        public static let menu = SpecialKey(rawValue: NSMenuFunctionKey)
        public static let user = SpecialKey(rawValue: NSUserFunctionKey)
        public static let system = SpecialKey(rawValue: NSSystemFunctionKey)
        public static let print = SpecialKey(rawValue: NSPrintFunctionKey)
        public static let clearLine = SpecialKey(rawValue: NSClearLineFunctionKey)
        public static let clearDisplay = SpecialKey(rawValue: NSClearDisplayFunctionKey)
        public static let insertLine = SpecialKey(rawValue: NSInsertLineFunctionKey)
        public static let deleteLine = SpecialKey(rawValue: NSDeleteLineFunctionKey)
        public static let insertCharacter = SpecialKey(rawValue: NSInsertCharFunctionKey)
        public static let deleteCharacter = SpecialKey(rawValue: NSDeleteCharFunctionKey)
        public static let prev = SpecialKey(rawValue: NSPrevFunctionKey)
        public static let next = SpecialKey(rawValue: NSNextFunctionKey)
        public static let select = SpecialKey(rawValue: NSSelectFunctionKey)
        public static let execute = SpecialKey(rawValue: NSExecuteFunctionKey)
        public static let undo = SpecialKey(rawValue: NSUndoFunctionKey)
        public static let redo = SpecialKey(rawValue: NSRedoFunctionKey)
        public static let find = SpecialKey(rawValue: NSFindFunctionKey)
        public static let help = SpecialKey(rawValue: NSHelpFunctionKey)
        public static let modeSwitch = SpecialKey(rawValue: NSModeSwitchFunctionKey)
        public static let enter = SpecialKey(rawValue: 0x0003)
        public static let backspace = SpecialKey(rawValue: 0x0008)
        public static let tab = SpecialKey(rawValue: 0x0009)
        public static let newline = SpecialKey(rawValue: 0x000A)
        public static let formFeed = SpecialKey(rawValue: 0x000C)
        public static let carriageReturn = SpecialKey(rawValue: 0x000D)
        public static let backTab = SpecialKey(rawValue: 0x0019)
        public static let delete = SpecialKey(rawValue: 0x007F)
        public static let lineSeparator = SpecialKey(rawValue: 0x2028)
        public static let paragraphSeparator = SpecialKey(rawValue: 0x2029)
    }

    /// The special key of a key event whose characters without modifiers
    /// are one of them alone, or nil.
    public var specialKey: SpecialKey? {
        guard type == .keyDown || type == .keyUp, let scalars = charactersIgnoringModifiers?.unicodeScalars,
              scalars.count == 1, let scalar = scalars.first else { return nil }
        let value = Int(scalar.value)
        let isSpecial = (NSUpArrowFunctionKey...NSModeSwitchFunctionKey).contains(value)
            || [0x03, 0x08, 0x09, 0x0A, 0x0C, 0x0D, 0x19, 0x7F, 0x2028, 0x2029].contains(value)
        return isSpecial ? SpecialKey(rawValue: value) : nil
    }
}
