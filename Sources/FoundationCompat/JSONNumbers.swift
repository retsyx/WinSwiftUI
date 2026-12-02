// Numbers in the JSON an app writes: Docs/mac-file-semantics.md, "Numbers in JSON".
//
// Apple's `JSONSerialization` writes a floating-point number as
// `snprintf(buffer, size, "%0.*g", DBL_DECIMAL_DIG, [number doubleValue])`:
// seventeen significant digits of its value as a double, the shorter of the
// fixed and the exponent notations, no trailing zeros (Itai Ferber of Apple's
// Foundation team, swift-corelibs-foundation issue 3727, formerly SR-7195).
// So `0.1` is written `0.10000000000000001`, `1.0` is `1`, `1e16` is
// `10000000000000000`, `1e-5` is `1.0000000000000001e-05`, `-0.0` is `-0`,
// and a `Float` of 7.6 is `7.5999999046325684` (published on Apple's
// developer forums, thread 110414). Windows Foundation writes the shortest
// text that reads back as the same double (`0.1`, `1e+16`, `1e-05`, `7.6`),
// and refuses a `CGFloat` (measured: Scripts/json-number-probe.swift).
// The value is the same; the bytes are not, and Mac code hashes them: LAD
// identifies a design of an earlier format by a hash of
// `JSONSerialization` output, and a design made on a Mac then had another
// identity here.
//
// So in app modules `JSONSerialization.data(withJSONObject:options:)` writes
// every floating-point number as Apple's does: a `Double`, a `Float`, a
// `CGFloat`, and an `NSNumber` that holds one of them. Integers, booleans and
// decimals are written as Windows Foundation writes them, which is as Apple's
// does (`3`, `true`, `9223372036854775807`, `18446744073709551615`, `7.6`).
// A number that is not finite is refused, as Apple refuses it: Windows
// Foundation throws (NSCocoaErrorDomain 3840), where Apple's raises an
// exception. Everything else in the text is Windows Foundation's.
//
// How: each such number in the object is replaced by a string that cannot
// occur in an app's own (a private-use character and a fresh UUID, with the
// number's index), Foundation writes the object, and each of those strings,
// with its quotes, is then replaced in the text by the number as Apple
// writes it. Nothing else in the text moves: keys are sorted by their own
// text, and a number is never a key.

import CRT

extension JSONSerialization {
    /// `data(withJSONObject:options:)`, with every floating-point number
    /// written as Apple's `JSONSerialization` writes it.
    ///
    /// Not Apple API. The standard overlay pins `data(withJSONObject:options:)`
    /// to this, and an app adapter that pins it too forwards here.
    public static func _wsuData(withJSONObject object: Any, options: WritingOptions = []) throws -> Data {
        var numbers: [String] = []
        let marker = "\u{F8FF}wsu-number-\(UUID().uuidString)-"
        guard let substituted = substitutingFloatingPointNumbers(in: object, marker: marker, numbers: &numbers) else {
            return try data(withJSONObject: object, options: options)
        }
        let written = try data(withJSONObject: substituted, options: options)
        // Every marker is found, or the text is Foundation's own: a marker
        // left in the text would stand where a number belongs.
        guard let restored = restoringNumbers(in: written, marker: marker, numbers: numbers) else {
            return try data(withJSONObject: object, options: options)
        }
        return restored
    }

    /// A floating-point number as Apple's `JSONSerialization` writes it:
    /// `%.17g` of its value as a double. Nil for a value that is not finite.
    ///
    /// Not Apple API.
    public static func _wsuAppleNumberText(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        var buffer = [CChar](repeating: 0, count: 40)
        let count = withVaList([value]) { vsnprintf(&buffer, buffer.count, "%.17g", $0) }
        guard count > 0, Int(count) < buffer.count else { return nil }
        // A decimal comma, if the C runtime's locale has been changed, is a point in JSON.
        return String(cString: buffer).replacingOccurrences(of: ",", with: ".")
    }

    /// `object` with every finite floating-point number replaced by
    /// `marker` and its index in `numbers`, where its text is put; nil when
    /// it holds none, so that an object without one is written untouched.
    private static func substitutingFloatingPointNumbers(in object: Any, marker: String, numbers: inout [String]) -> Any? {
        if let value = floatingPointValue(of: object) {
            guard let text = _wsuAppleNumberText(value) else { return nil }
            numbers.append(text)
            return marker + String(numbers.count - 1)
        }
        switch object {
        case let dictionary as [String: Any]:
            var changed: [String: Any]?
            for (key, value) in dictionary {
                guard let replaced = substitutingFloatingPointNumbers(in: value, marker: marker, numbers: &numbers) else { continue }
                if changed == nil { changed = dictionary }
                changed![key] = replaced
            }
            return changed
        case let array as [Any]:
            var changed: [Any]?
            for (index, value) in array.enumerated() {
                guard let replaced = substitutingFloatingPointNumbers(in: value, marker: marker, numbers: &numbers) else { continue }
                if changed == nil { changed = array }
                changed![index] = replaced
            }
            return changed
        default:
            return nil
        }
    }

    /// The value of a floating-point number: a `Double`, a `Float`, a
    /// `CGFloat`, or an `NSNumber` that holds one of them. Nil for anything
    /// else, a boolean or an integer in an `NSNumber` included.
    private static func floatingPointValue(of object: Any) -> Double? {
        switch object {
        case let value as Double where type(of: object) == Double.self: return value
        case let value as Float where type(of: object) == Float.self: return Double(value)
        case let value as CGFloat where type(of: object) == CGFloat.self: return Double(value)
        case let number as NSNumber where !(number is NSDecimalNumber):
            switch UInt8(bitPattern: number.objCType.pointee) {
            case UInt8(ascii: "d"), UInt8(ascii: "f"): return number.doubleValue
            default: return nil
            }
        default:
            return nil
        }
    }

    /// The written text with each marker, in its quotes, replaced by its
    /// number; nil unless every one was found.
    private static func restoringNumbers(in written: Data, marker: String, numbers: [String]) -> Data? {
        let bytes = [UInt8](written)
        let opening = [UInt8(ascii: "\"")] + Array(marker.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var restored = 0
        var index = 0
        while index < bytes.count {
            if bytes[index] == opening[0], bytes[index...].starts(with: opening) {
                var end = index + opening.count
                var number = 0
                while end < bytes.count, bytes[end] >= UInt8(ascii: "0"), bytes[end] <= UInt8(ascii: "9") {
                    number = number * 10 + Int(bytes[end] - UInt8(ascii: "0"))
                    end += 1
                }
                if end < bytes.count, bytes[end] == UInt8(ascii: "\""), number < numbers.count {
                    result.append(contentsOf: numbers[number].utf8)
                    restored += 1
                    index = end + 1
                    continue
                }
            }
            result.append(bytes[index])
            index += 1
        }
        return restored == numbers.count ? Data(result) : nil
    }
}
