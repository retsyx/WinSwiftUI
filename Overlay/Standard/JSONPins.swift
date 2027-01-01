// Numbers in the JSON an app writes, as a Mac writes them: every
// floating-point number with seventeen significant digits (`0.1` is
// `0.10000000000000001`), where Windows Foundation writes the shortest text
// that reads back alike. And the JSON an app reads, as a Mac reads a number
// out of a double's range and says where a mistake is. See
// Docs/mac-file-semantics.md, "Numbers in JSON", and
// FoundationCompat/JSONNumbers.swift and JSONReading.swift.
//
// An app adapter that changes what its app writes or reads does not pin
// these members a second time, which in one module would be a redeclaration:
// it pins the functions they forward to,
// `JSONSerialization._wsuData(withJSONObject:options:)` and
// `_wsuJSONObject(with:options:)`, and forwards to FoundationCompat's by
// module selector, as LAD's AgentMessages.swift does. Inside the app module
// the adapter's hides the imported one, so the numbers are written and read
// as a Mac has them either way.

import Foundation
import FoundationCompat

extension JSONSerialization {
    /// JSON for an object, with every floating-point number as Apple's
    /// `JSONSerialization` writes it.
    static func data(withJSONObject obj: Any, options opt: JSONSerialization.WritingOptions = []) throws -> Data {
        try _wsuData(withJSONObject: obj, options: opt)
    }

    /// The value of JSON data, with a number out of a double's range read,
    /// and a mistake placed, as Apple's `JSONSerialization` has them.
    static func jsonObject(with data: Data, options opt: JSONSerialization.ReadingOptions = []) throws -> Any {
        try _wsuJSONObject(with: data, options: opt)
    }
}
