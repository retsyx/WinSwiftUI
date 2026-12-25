import Foundation

extension Range where Bound == AttributedString.Index {
    /// The part of `string` that `range` is of its text as an `NSString`, in
    /// UTF-16 units; nil when it is not wholly inside. Windows Foundation has
    /// this for a `String` only.
    public init?<S: AttributedStringProtocol>(_ range: NSRange, in string: S) {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0 else { return nil }
        let units = string.utf16
        guard let start = units.index(units.startIndex, offsetBy: range.location, limitedBy: units.endIndex),
              let end = units.index(start, offsetBy: range.length, limitedBy: units.endIndex) else { return nil }
        self = start..<end
    }
}
