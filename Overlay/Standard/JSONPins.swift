// Numbers in the JSON an app writes, as a Mac writes them: every
// floating-point number with seventeen significant digits (`0.1` is
// `0.10000000000000001`), where Windows Foundation writes the shortest text
// that reads back alike. See Docs/mac-file-semantics.md, "Numbers in JSON",
// and FoundationCompat/JSONNumbers.swift. Reading is Foundation's.
//
// An app adapter that changes what its app writes does not pin this member a
// second time, which in one module would be a redeclaration: it pins the
// function this forwards to, `JSONSerialization._wsuData(withJSONObject:options:)`,
// and forwards to FoundationCompat's by module selector, as LAD's
// AgentMessages.swift does. Inside the app module the adapter's hides the
// imported one, so the numbers are written as a Mac writes them either way.

import Foundation
import FoundationCompat

extension JSONSerialization {
    /// JSON for an object, with every floating-point number as Apple's
    /// `JSONSerialization` writes it.
    static func data(withJSONObject obj: Any, options opt: JSONSerialization.WritingOptions = []) throws -> Data {
        try _wsuData(withJSONObject: obj, options: opt)
    }
}
