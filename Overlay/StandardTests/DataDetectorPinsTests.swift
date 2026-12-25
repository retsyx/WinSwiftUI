// `NSDataDetector` as Mac code uses it, with the standard overlay's pins: the
// types of its results, which Windows Foundation deprecates
// (FoundationCompat/DataDetector.swift).

import FoundationCompat
import Foundation
import XCTest

final class DataDetectorPinsTests: XCTestCase {
    func testMacCodeFindsLinks() throws {
        let text = "See https://example.com/a, or write to me@example.com."
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        XCTAssertEqual(detector.checkingTypes, NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        XCTAssertEqual(matches.map(\.resultType), [.link, .link])
        XCTAssertEqual(matches.compactMap { $0.url?.absoluteString }, ["https://example.com/a", "mailto:me@example.com"])
        XCTAssertEqual(matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } },
                       ["https://example.com/a", "me@example.com"])
        let moved = matches[0].adjustingRanges(offset: 10)
        XCTAssertEqual(moved.range, NSRange(location: 14, length: 21))
        XCTAssertEqual(moved.url, matches[0].url)
    }

    func testARegularExpressionsResultsMoveToo() throws {
        let result = try XCTUnwrap(NSRegularExpression(pattern: "b(c)").firstMatch(in: "abc", range: NSRange(location: 0, length: 3)))
        XCTAssertEqual(result.resultType, .regularExpression)
        XCTAssertNil(result.url)
        XCTAssertEqual(result.adjustingRanges(offset: 2).range(at: 1), NSRange(location: 4, length: 1))
    }
}
