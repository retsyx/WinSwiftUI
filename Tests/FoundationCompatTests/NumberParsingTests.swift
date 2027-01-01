@testable import FoundationCompat
import Foundation
import XCTest

/// A number formatter reads a string whole or not at all, as Apple's does
/// (NumberParsing.swift).
final class NumberParsingTests: XCTestCase {
    private func formatter(_ locale: String, _ style: NumberFormatter.Style = .decimal) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = style
        formatter.locale = Locale(identifier: locale)
        return formatter
    }

    private func value(_ text: String, _ locale: String = "en_US", _ style: NumberFormatter.Style = .decimal) -> Double? {
        formatter(locale, style)._wsuNumber(from: text)?.doubleValue
    }

    func testAStringReadToItsEndIsItsNumber() {
        XCTAssertEqual(value("5"), 5)
        XCTAssertEqual(value("-1,234.5"), -1_234.5)
        XCTAssertEqual(value(".5"), 0.5)
        XCTAssertEqual(value("5."), 5)
        XCTAssertEqual(value("3.14159265358979323846"), 3.141592653589793, "with more digits than a double keeps")
        XCTAssertEqual(value("41,23", "de_DE"), 41.23)
        XCTAssertEqual(value("-1.234,5", "de_DE"), -1_234.5)
        XCTAssertEqual(value("-1\u{202F}234,5", "fr_FR"), -1_234.5)
        XCTAssertEqual(value("١٢٫٢٥", "ar_EG"), 12.25)
        XCTAssertEqual(value("\u{061C}-١٬٢٣٤٫٥", "ar_EG"), -1_234.5)
        XCTAssertEqual(value("\u{2212}۱٬۲۳۴٫۵", "fa_IR"), -1_234.5)
        XCTAssertEqual(value("5%", "en_US", .percent), 0.05)
        XCTAssertEqual(value("$5.00", "en_US", .currency), 5)
        XCTAssertEqual(value("1.5E-3", "en_US", .scientific), 0.0015)
    }

    func testAStringWithMoreInItIsNoNumber() {
        for text in ["5o", "12abc", "1.2.3", "5.x", "5 o", "5%", "-5x", "3.14159265358979323846x", "abc", "", " ", "-"] {
            XCTAssertNil(value(text), text)
            XCTAssertNil(value(text, "ar_EG"), text)
        }
        // A notation the locale does not write: its own exponent, another's separators.
        XCTAssertNil(value("1e3", "ar_EG"))
        XCTAssertNil(value("1,234.5", "de_DE"))
        XCTAssertNil(value("١٬٢٣٤٫٥", "en_US"))
        XCTAssertNil(value("5%x", "en_US", .percent))
        XCTAssertNil(value("$5.00x", "en_US", .currency))
        XCTAssertNil(value("1E3x", "en_US", .scientific))
        // What Foundation's own reading gives for these, which is why it is pinned.
        XCTAssertEqual(formatter("en_US").number(from: "5o")?.doubleValue, 5)
        XCTAssertEqual(formatter("ar_EG").number(from: "1e3")?.doubleValue, 1)
    }

    func testSpaceSeparatorsAroundTheNumberAreIgnored() {
        XCTAssertEqual(value(" 5 "), 5)
        XCTAssertEqual(value("\u{00A0}5\u{2003}"), 5)
        XCTAssertEqual(value("  -1,234.5  "), -1_234.5)
        XCTAssertNil(value("\t5\t"), "a tab is no space separator")
        XCTAssertNil(value("5\n"))
    }

    func testTheFormattersOwnSuffixIsPartOfTheNumber() {
        let weight = NumberFormatter()
        weight.locale = Locale(identifier: "en_US")
        weight.positiveFormat = "#,##0.00 kg"
        XCTAssertEqual(weight._wsuNumber(from: "5.00 kg")?.doubleValue, 5)
        XCTAssertNil(weight._wsuNumber(from: "5.00 kgx"))
        XCTAssertNil(weight._wsuNumber(from: "5.00"))
        XCTAssertEqual(weight.positiveSuffix, " kg", "the formatter itself is as it was")
    }

    func testALenientFormatterAndOneThatSpellsNumbersOutReadAsFoundationDoes() {
        let lenient = formatter("en_US")
        lenient.isLenient = true
        XCTAssertEqual(lenient._wsuNumber(from: "5o")?.doubleValue, lenient.number(from: "5o")?.doubleValue)
        XCTAssertEqual(lenient._wsuNumber(from: "5")?.doubleValue, 5)
        let spelled = formatter("en_US", .spellOut)
        XCTAssertEqual(spelled._wsuNumber(from: "five")?.doubleValue, 5)
        XCTAssertEqual(spelled._wsuNumber(from: "fivex")?.doubleValue, spelled.number(from: "fivex")?.doubleValue)
    }
}
