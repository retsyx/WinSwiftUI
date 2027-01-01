// A number read from text by a number formatter, whole or not at all.
//
// Apple's `NumberFormatter.number(from:)` gives nil for a string it cannot
// read to its end, but for space separators before and after the number,
// which its documentation says are ignored: "5o" and "1.2.3" are no numbers,
// and "1e3" is none where the locale writes its exponents another way.
// Windows Foundation gives the number it reads at the start and leaves the
// rest: 5, 1.2 and 1. Mac code tells numbers from other text by that nil
// (LAD reads what is typed into its fields so, and falls back to plain
// decimals). A lenient formatter guesses, and may leave text unread on a Mac
// too: it is Foundation's as it is.
//
// How the end is found: a copy of the formatter whose positive and negative
// suffixes end in a character no number has reads the text with that
// character after it. ICU takes the suffix only where the number stops, so
// the copy reads a number exactly when nothing else stands between the
// number and the end. A formatter that spells numbers out has no suffixes to
// set; what it reads is Foundation's.

import Foundation

extension NumberFormatter {
    /// `number(from:)` as Apple's reads: nil for a string the formatter does
    /// not read whole, leading and trailing space separators apart.
    ///
    /// Not Apple API. The standard overlay pins `number(from:)` to this.
    public func _wsuNumber(from string: String) -> NSNumber? {
        if isLenient { return number(from: string) }
        let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.generalCategory == .spaceSeparator }
        var scalars = Substring.UnicodeScalarView(string.unicodeScalars)
        while let first = scalars.first, isSpace(first) { scalars.removeFirst() }
        while let last = scalars.last, isSpace(last) { scalars.removeLast() }
        let text = String(scalars)
        guard let number = number(from: text) else { return nil }

        let end = "\u{F8FF}"
        guard let probe = copy() as? NumberFormatter else { return number }
        probe.positiveSuffix = (positiveSuffix ?? "") + end
        probe.negativeSuffix = (negativeSuffix ?? "") + end
        // A formatter with no suffixes to set reads as Foundation does.
        guard probe.positiveSuffix?.hasSuffix(end) == true, probe.negativeSuffix?.hasSuffix(end) == true else { return number }
        return probe.number(from: text + end) == nil ? nil : number
    }
}
