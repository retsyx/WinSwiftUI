// Character sets that Apple defines by Unicode's general categories.
//
// `CharacterSet.controlCharacters` is "the characters in Unicode General
// Category Cc and Cf". Windows Foundation's has them all, and beside them
// 24 735 characters of plane 14 that are neither: the language tag and the
// tag characters (U+E0001, U+E0020 to U+E007F), which are format characters,
// repeated at the same places of every later row of the plane, over the
// variation selectors and over code points nothing is assigned to (measured:
// every scalar against the standard library's general category). Mac code
// that refuses control characters in a name (LAD's names of designs, parts
// and files) then refused what a Mac takes.
//
// The set here is made from the standard library's general categories, so it
// is as new as the toolchain's Unicode tables. The standard overlay pins
// `CharacterSet.controlCharacters` to it in app modules.

import Foundation

/// The characters of Unicode's general categories Cc and Cf.
public let _wsuControlCharacters: CharacterSet = {
    var set = CharacterSet()
    var start: Unicode.Scalar?
    var last: Unicode.Scalar?
    func close() {
        if let start, let last { set.insert(charactersIn: start...last) }
        start = nil
    }
    // The planes Unicode assigns characters in, but for private use: the
    // basic, supplementary, ideographic and special-purpose ones.
    for plane: UInt32 in [0, 1, 2, 3, 14] {
        for value in (plane << 16)...(plane << 16 | 0xFFFF) {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let category = scalar.properties.generalCategory
            if category == .control || category == .format {
                if start == nil { start = scalar }
                last = scalar
            } else {
                close()
            }
        }
        close()
    }
    return set
}()
