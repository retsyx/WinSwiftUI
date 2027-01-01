// JSON an app reads: Docs/mac-file-semantics.md, "Numbers in JSON".
//
// Windows Foundation reads JSON as Apple's `JSONSerialization` does but for
// two things, which Mac code relies on and which are made Apple's here. The
// standard overlay pins `JSONSerialization.jsonObject(with:options:)` to
// `_wsuJSONObject(with:options:)` in app modules.
//
// A number out of a double's range. Windows Foundation refuses the document
// ("Number -1e999 is not representable in Swift."). Apple's reads a number
// below the range, `-1e999` or `-1.8e308`, as negative infinity, and refuses
// one above it, `1e999`, with "Number wound up as NaN around line 1, column
// 8.", the place being the number's first character. Neither is documented:
// both are what LAD's tests, which pass on a Mac, expect of it
// (CheckedJSONTests), and LAD's code says why they matter: an agent's JSON
// with such a number is read, and the value must then be refused by name
// before it is written, since Apple's writer raises an exception for it. So
// here a document Windows Foundation refuses for such a number is read with
// each of those numbers set aside, and read as Apple's reads it.
//
// Where a mistake is. Windows Foundation says "Invalid value around
// character 12.", counting bytes from the start; Apple's says "… around line
// 2, column 4.", which is the form LAD's tests look for. The words before
// the place are Windows Foundation's, whose reader was written after
// Apple's; Apple documents none of them. The line is counted from one and
// the column from nought, in bytes from the line's start, as the one message
// known exactly has them.

import Foundation

extension JSONSerialization {
    /// `jsonObject(with:options:)` as Apple's reads a number out of range and
    /// says where a mistake is.
    ///
    /// Not Apple API. The standard overlay pins `jsonObject(with:options:)`
    /// to this, and an app adapter that pins it too forwards here.
    public static func _wsuJSONObject(with data: Data, options: ReadingOptions = []) throws -> Any {
        do {
            return try jsonObject(with: data, options: options)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain, error.code == CocoaError.propertyListReadCorrupt.rawValue,
                  let description = error.userInfo[NSDebugDescriptionErrorKey] as? String else { throw error }
            let bytes = [UInt8](data)
            // Only text in UTF-8 is looked into: its bytes are its characters' places.
            guard !bytes.prefix(4).contains(0), bytes.prefix(2) != [0xFE, 0xFF], bytes.prefix(2) != [0xFF, 0xFE] else { throw error }
            let numbers = JSONNumbersOutOfRange(bytes: bytes, refusal: error)
            if description.hasPrefix("Number "), description.hasSuffix(" is not representable in Swift.") {
                return try numbers.read(options)
            }
            // Foundation looks at the whole document's shape before any of
            // its numbers; Apple's reader meets what comes first.
            let place = JSONMistake.offset(in: description)?.offset ?? bytes.count
            throw numbers.refusalOfNumber(before: place) ?? JSONMistake.withLineAndColumn(error, in: bytes)
        }
    }
}

/// The rewriting of where Windows Foundation says a mistake is.
private enum JSONMistake {
    /// "around line L, column C." for a byte's place in the text.
    static func place(of offset: Int, in bytes: [UInt8]) -> String {
        let before = bytes[..<min(max(offset, 0), bytes.count)]
        let line = 1 + before.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        let lineStart = before.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? 0
        return "around line \(line), column \(before.count - lineStart)."
    }

    /// The byte offset a description ends with ("… around character 12."),
    /// and the description before it.
    static func offset(in description: String) -> (words: String, offset: Int)? {
        let marker = " around character "
        guard description.hasSuffix("."), let found = description.range(of: marker, options: .backwards),
              let offset = Int(description[found.upperBound...].dropLast()) else { return nil }
        return (String(description[..<found.lowerBound]), offset)
    }

    static func error(_ original: NSError, describing description: String) -> NSError {
        var userInfo = original.userInfo
        userInfo[NSDebugDescriptionErrorKey] = description
        return NSError(domain: original.domain, code: original.code, userInfo: userInfo)
    }

    /// The error with its place as a line and a column, if it names one.
    static func withLineAndColumn(_ error: NSError, in bytes: [UInt8], mapping: (Int) -> Int = { $0 }) -> NSError {
        guard let description = error.userInfo[NSDebugDescriptionErrorKey] as? String,
              let (words, offset) = offset(in: description) else { return error }
        return self.error(error, describing: "\(words) \(place(of: mapping(offset), in: bytes))")
    }
}

/// A document that Windows Foundation refuses for a number out of a double's
/// range, read as Apple's reads it.
private struct JSONNumbersOutOfRange {
    /// A number in the text whose value as a double is not finite.
    struct Number {
        var range: Range<Int>
        var isNegative: Bool
    }

    let bytes: [UInt8]
    let refusal: NSError

    /// Apple's refusal of the first number above a double's range that
    /// starts before a place in the document, if there is one.
    func refusalOfNumber(before place: Int) -> NSError? {
        refusalOfNumber(before: place, among: numbersOutOfRange())
    }

    private func refusalOfNumber(before place: Int, among numbers: [Number]) -> NSError? {
        guard let number = numbers.first(where: { !$0.isNegative && $0.range.lowerBound < place }) else { return nil }
        return JSONMistake.error(refusal, describing: "Number wound up as NaN "
            + JSONMistake.place(of: number.range.lowerBound, in: bytes))
    }

    /// The numbers out of range that stand where a value may: outside
    /// strings, at the start of a token.
    private func numbersOutOfRange() -> [Number] {
        var found: [Number] = []
        var index = 0
        func isNumberByte(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || [UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."),
                                                                       UInt8(ascii: "e"), UInt8(ascii: "E")].contains(byte)
        }
        var atTokenStart = true
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                index += 1
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
                index += 1
                atTokenStart = false
            } else if atTokenStart, byte == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
                let start = index
                while index < bytes.count, isNumberByte(bytes[index]) { index += 1 }
                if let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)), value.isInfinite {
                    found.append(Number(range: start..<index, isNegative: value < 0))
                }
                atTokenStart = false
            } else {
                atTokenStart = [UInt8(ascii: "["), UInt8(ascii: ","), UInt8(ascii: ":"), UInt8(ascii: " "), UInt8(ascii: "\t"),
                                UInt8(ascii: "\n"), UInt8(ascii: "\r")].contains(byte)
                index += 1
            }
        }
        return found
    }

    func read(_ options: JSONSerialization.ReadingOptions) throws -> Any {
        let numbers = numbersOutOfRange()
        guard !numbers.isEmpty else { throw refusal }

        // Each such number gives way to a string no document holds, so that
        // Foundation reads the rest; the strings are numbers again after.
        let marker = "\u{F8FF}wsu-number-\(UUID().uuidString)-"
        var text: [UInt8] = []
        var replaced: [(original: Range<Int>, length: Int)] = []
        var copied = 0
        for (index, number) in numbers.enumerated() {
            text += bytes[copied..<number.range.lowerBound]
            let stand = Array("\"\(marker)\(index)\"".utf8)
            text += stand
            replaced.append((number.range, stand.count))
            copied = number.range.upperBound
        }
        text += bytes[copied...]

        /// A place in the text Foundation was given, in the document.
        func original(_ offset: Int) -> Int {
            var shift = 0
            for (range, length) in replaced {
                let start = range.lowerBound + shift
                if offset < start { break }
                if offset < start + length { return range.lowerBound }
                shift += length - range.count
            }
            return offset - shift
        }
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: Data(text), options: options)
        } catch let error as NSError {
            // Whichever comes first in the document is what Apple's reader meets.
            let description = error.userInfo[NSDebugDescriptionErrorKey] as? String
            let place = description.flatMap(JSONMistake.offset(in:)).map { original($0.offset) } ?? bytes.count
            throw refusalOfNumber(before: place, among: numbers)
                ?? JSONMistake.withLineAndColumn(error, in: bytes, mapping: original)
        }
        if let error = refusalOfNumber(before: bytes.count, among: numbers) { throw error }
        var isWhole = true
        let read = restoringNumbers(in: value, marker: marker, isWhole: &isWhole)
        guard isWhole else { throw refusal }
        return read
    }

    /// The value with each stand-in string the negative infinity its number
    /// is. A stand-in that is a dictionary's key stood where no number may.
    private func restoringNumbers(in value: Any, marker: String, isWhole: inout Bool) -> Any {
        switch value {
        case let text as String:
            return text.hasPrefix(marker) ? NSNumber(value: -Double.infinity) : value
        case let dictionary as NSMutableDictionary:
            for case let key as AnyHashable in dictionary.allKeys {
                if (key as? String)?.hasPrefix(marker) == true { isWhole = false }
                guard let item = dictionary.object(forKey: key) else { continue }
                dictionary.setObject(restoringNumbers(in: item, marker: marker, isWhole: &isWhole), forKey: key)
            }
            return dictionary
        case let array as NSMutableArray:
            for index in 0..<array.count {
                array.replaceObject(at: index, with: restoringNumbers(in: array.object(at: index), marker: marker, isWhole: &isWhole))
            }
            return array
        case let dictionary as [String: Any]:
            if dictionary.keys.contains(where: { $0.hasPrefix(marker) }) { isWhole = false }
            return dictionary.mapValues { restoringNumbers(in: $0, marker: marker, isWhole: &isWhole) }
        case let array as [Any]:
            return array.map { restoringNumbers(in: $0, marker: marker, isWhole: &isWhole) }
        default:
            return value
        }
    }
}
