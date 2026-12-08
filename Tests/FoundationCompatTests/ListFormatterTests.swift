import FoundationCompat
import XCTest

/// `ListFormatter` joins items with the locale's own list pattern.
final class ListFormatterTests: XCTestCase {
    func testAmericanEnglishJoinsWithASerialComma() {
        let formatter = ListFormatter()
        formatter.locale = Locale(identifier: "en_US")
        XCTAssertEqual(formatter.string(from: []), "")
        XCTAssertEqual(formatter.string(from: ["“Lid”"]), "“Lid”")
        XCTAssertEqual(formatter.string(from: ["“Lid”", "“Base”"]), "“Lid” and “Base”")
        XCTAssertEqual(formatter.string(from: ["“Lid”", "“Base”", "“Hinge”"]), "“Lid”, “Base”, and “Hinge”")
    }

    func testOtherLocalesUseTheirOwnPattern() {
        let formatter = ListFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        XCTAssertEqual(formatter.string(from: ["A", "B", "C"]), "A, B and C")
        formatter.locale = Locale(identifier: "de_DE")
        XCTAssertEqual(formatter.string(from: ["A", "B", "C"]), "A, B und C")
    }

    func testCurrentLocaleJoinsEveryString() {
        let joined = ListFormatter.localizedString(byJoining: ["First", "Second", "Third"])
        let first = joined.range(of: "First"), second = joined.range(of: "Second"), third = joined.range(of: "Third")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNotNil(third)
        if let first, let second, let third {
            XCTAssertTrue(first.upperBound <= second.lowerBound && second.upperBound <= third.lowerBound, joined)
        }
        let formatter = ListFormatter()
        XCTAssertEqual(formatter.string(from: ["First", "Second", "Third"]), joined)
    }

    func testItemsAreFormattedByTheItemFormatter() {
        let formatter = ListFormatter()
        formatter.locale = Locale(identifier: "en_US")
        XCTAssertEqual(formatter.string(from: [1, "two"]), "1 and two", "Without an item formatter an item is its description.")
        let numbers = NumberFormatter()
        numbers.locale = Locale(identifier: "en_US")
        numbers.numberStyle = .decimal
        formatter.itemFormatter = numbers
        XCTAssertEqual(formatter.string(from: [1000, 2.5]), "1,000 and 2.5")
        XCTAssertEqual(formatter.string(for: [3, 4000]), "3 and 4,000")
        XCTAssertNil(formatter.string(for: 3), "Only an array is a list.")
        let copy = formatter.copy() as? ListFormatter
        XCTAssertEqual(copy?.locale, formatter.locale)
        XCTAssertTrue(copy?.itemFormatter === numbers)
    }
}
