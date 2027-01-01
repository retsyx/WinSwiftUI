// Numbers, JSON and character sets as Mac code reads them, compiled the way
// an app is: each member below is a pin of the standard overlay
// (FoundationCompat's JSONReading.swift, NumberParsing.swift,
// CharacterCategories.swift and CharacterSetAlgebra.swift).
import ObjectiveC
import FoundationCompat

import Foundation
import XCTest

final class FoundationReadingPinsTests: XCTestCase {
    /// As LAD reads JSON an agent wrote, to refuse by name a number it could
    /// not write again.
    func testANumberOutOfRangeInJSONIsReadAsAMacReadsIt() throws {
        let value = try JSONSerialization.jsonObject(with: Data(#"{"depth":-1e999,"sizes":[1,2.5]}"#.utf8))
        let object = try XCTUnwrap(value as? [String: Any])
        let depth = try XCTUnwrap(object["depth"] as? NSNumber)
        XCTAssertFalse(depth.doubleValue.isFinite)
        XCTAssertEqual("\(depth)", "-inf")
        XCTAssertFalse(JSONSerialization.isValidJSONObject(value))
        XCTAssertEqual(object["sizes"] as? [Double], [1, 2.5])

        XCTAssertThrowsError(try JSONSerialization.jsonObject(with: Data(#"{"a":[1,1e999]}"#.utf8))) { error in
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            XCTAssertEqual(reason, "Number wound up as NaN around line 1, column 8.")
        }
        XCTAssertThrowsError(try JSONSerialization.jsonObject(with: Data("{\"a\":1,\n\"b\" 2}".utf8), options: [.fragmentsAllowed])) { error in
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            XCTAssertEqual(reason?.contains("line 2"), true, reason ?? "nil")
        }
    }

    /// As LAD reads what is typed into a field: the user's notation first,
    /// then plain decimals.
    func testAStringANumberFormatterDoesNotReadWholeIsNoNumber() {
        func typed(_ text: String, _ locale: String) -> Double? {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.locale = Locale(identifier: locale)
            return formatter.number(from: text)?.doubleValue ?? Double(text)
        }
        XCTAssertNil(typed("5o", "en_US"))
        XCTAssertNil(typed("1.2.3", "en_US"))
        XCTAssertEqual(typed("1e3", "ar_EG"), 1_000, "no number in that notation, so the plain one")
        XCTAssertEqual(typed("١٢٫٢٥", "ar_EG"), 12.25)
        XCTAssertEqual(typed("-1.234,5", "de_DE"), -1_234.5)
        XCTAssertEqual(typed(" 12.25 ", "en_US"), 12.25)
    }

    /// As LAD refuses control and format characters in a name, and takes the rest.
    func testTheControlCharactersAreUnicodesAndNoOthers() {
        let refused = CharacterSet.controlCharacters.union(.newlines)
        for value: UInt32 in [0x00, 0x0A, 0x7F, 0xAD, 0x200B, 0x200E, 0x2028, 0x2066, 0xFEFF, 0xE0001, 0xE0020] {
            XCTAssertTrue(refused.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }
        for value: UInt32 in [0x20, 0x41, 0xE0101, 0xE0120, 0xE0220, 0xEFF7F] {
            XCTAssertFalse(refused.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }
        XCTAssertEqual(NSCharacterSet.controlCharacters, CharacterSet.controlCharacters)
    }

    /// As LAD makes the characters a name may not hold: the control and
    /// format characters and the line breaks, less the few that ordinary text
    /// needs. The operations keep the members of every plane.
    func testSetsOfCharactersAreCombinedInEveryPlane() {
        let needed = CharacterSet(charactersIn: "\u{200C}\u{200D}\u{200E}\u{200F}\u{061C}")
            .union(CharacterSet(charactersIn: "\u{E0020}"..."\u{E007F}"))
        let refused = CharacterSet.controlCharacters.union(.newlines).subtracting(needed)
        for value: UInt32 in [0x00, 0x0A, 0x200B, 0x2028, 0xFEFF, 0x110BD, 0x13430, 0x1BCA0, 0x1D173, 0x1D17A, 0xE0001] {
            XCTAssertTrue(refused.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }
        for value: UInt32 in [0x200C, 0x200F, 0x061C, 0xE0020, 0xE007F, 0x41, 0x1F600, 0xE0101] {
            XCTAssertFalse(refused.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }

        let musical = CharacterSet(charactersIn: "\u{1D173}"..."\u{1D17A}"), mark: Unicode.Scalar = "\u{1D173}"
        var set = CharacterSet(charactersIn: "abc")
        set.formUnion(musical)
        XCTAssertTrue(set.contains(mark) && set.contains("a"))
        XCTAssertTrue(musical.isSubset(of: set) && set.isSuperset(of: musical))
        XCTAssertTrue(musical.isStrictSubset(of: set) && set.isStrictSuperset(of: musical))
        XCTAssertFalse(set.isDisjoint(with: musical))
        XCTAssertTrue(musical.isDisjoint(with: needed))
        XCTAssertEqual(set.intersection(musical), musical)
        XCTAssertEqual(set.symmetricDifference(musical), CharacterSet(charactersIn: "abc"))
        set.subtract(CharacterSet(charactersIn: "\u{E0020}"..."\u{E007F}"))
        XCTAssertTrue(set.contains(mark) && set.contains("a"))
        set.formSymmetricDifference(CharacterSet(charactersIn: "a").union(CharacterSet(charactersIn: "\u{1D173}\u{1F600}")))
        XCTAssertFalse(set.contains(mark) || set.contains("a"))
        XCTAssertTrue(set.contains("\u{1F600}") && set.contains("\u{1D174}") && set.contains("b"))
        set.formIntersection(musical)
        XCTAssertEqual(set, CharacterSet(charactersIn: "\u{1D174}"..."\u{1D17A}"))
    }
}
