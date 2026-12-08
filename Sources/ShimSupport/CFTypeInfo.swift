/// The first stored property of a shim class whose instances can be the
/// values of an attributed string's attributes.
///
/// Windows Foundation's Core Foundation reads an object's type from the third
/// machine word of its memory, where its own types keep their information and
/// where a Swift class keeps its first stored property. A Swift object with no
/// type there (bits 8 to 17 zero) reads as "not a type", and `CFEqual` of two
/// such objects, which `NSAttributedString` calls on the values of
/// neighbouring runs, stops the process in `__HALT`. With this word, the one
/// Foundation's own classes carry for `CFType` (type 1 << 8, and 0x80), Core
/// Foundation sends comparisons, hashes and descriptions to the object's own
/// Swift `isEqual`, `hash` and `description`. Swift lays out a class's stored
/// properties in the order they are declared, after its superclass's, and
/// `NSObject` has none, so the word must be the class's first.
public let _wsuCFTypeInfo: UInt64 = 0x180
