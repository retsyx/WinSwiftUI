@testable import FoundationCompat
import Foundation
import XCTest

/// JSON read as Apple's `JSONSerialization` reads a number out of a double's
/// range and says where a mistake is (JSONReading.swift).
final class JSONReadingTests: XCTestCase {
    private func read(_ json: String, _ options: JSONSerialization.ReadingOptions = []) throws -> Any {
        try JSONSerialization._wsuJSONObject(with: Data(json.utf8), options: options)
    }

    /// What the reader says of a document it refuses.
    private func refusal(_ json: String, _ options: JSONSerialization.ReadingOptions = []) -> String? {
        do {
            _ = try read(json, options)
            return nil
        } catch {
            let error = error as NSError
            XCTAssertEqual(error.domain, NSCocoaErrorDomain)
            XCTAssertEqual(error.code, 3840)
            return error.userInfo[NSDebugDescriptionErrorKey] as? String
        }
    }

    private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    func testANumberBelowADoublesRangeIsNegativeInfinity() throws {
        let object = try XCTUnwrap(read(#"{"a":-1e999}"#) as? [String: Any])
        XCTAssertEqual(number(object["a"]), -.infinity)
        XCTAssertFalse(JSONSerialization.isValidJSONObject(object), "which cannot be written again")

        let nested = try XCTUnwrap(read(#"{"tool":{"sizes":[1,[2,-1e309]], "name":"-1e999"}}"#) as? [String: Any])
        let tool = try XCTUnwrap(nested["tool"] as? [String: Any]), sizes = try XCTUnwrap(tool["sizes"] as? [Any])
        XCTAssertEqual(number(sizes[0]), 1)
        XCTAssertEqual(number((sizes[1] as? [Any])?[1]), -.infinity)
        XCTAssertEqual(tool["name"] as? String, "-1e999", "a string that looks like one is a string")

        let list = try XCTUnwrap(read(#"[{"b":[]},{"b":[{"c":-1.8e308}]}, -1e999 , -1E+999,-18e307]"#) as? [Any])
        XCTAssertEqual(number((((list[1] as? [String: Any])?["b"] as? [Any])?[0] as? [String: Any])?["c"]), -.infinity)
        XCTAssertEqual(list[2...].map(number), [-.infinity, -.infinity, -.infinity])
    }

    func testANumberAboveADoublesRangeIsRefusedWithItsPlace() {
        XCTAssertEqual(refusal(#"{"a":[1,1e999]}"#), "Number wound up as NaN around line 1, column 8.")
        XCTAssertEqual(refusal("{\n  \"a\": 1.8e308\n}"), "Number wound up as NaN around line 2, column 7.")
        // The first one in the document, with numbers below the range before it.
        XCTAssertEqual(refusal("[-1e999,\n-1e999, 1e999, 2e999]"), "Number wound up as NaN around line 2, column 8.")
        XCTAssertEqual(refusal("[" + String(repeating: "9", count: 400) + "]"), "Number wound up as NaN around line 1, column 1.")
    }

    func testWhicheverMistakeComesFirstIsTheOneReported() {
        // A mistake before the number above the range, and one after it.
        XCTAssertEqual(refusal("[-1e999, x, 1e999]"), "Invalid value around line 1, column 9.")
        XCTAssertEqual(refusal("[-1e999, 1e999, x]"), "Number wound up as NaN around line 1, column 9.")
        // A mistake after a number below the range is where it is in the document.
        XCTAssertEqual(refusal("[-1e999,\n x]"), "Invalid value around line 2, column 1.")
        XCTAssertEqual(refusal("[-1e999, 1"), "Unexpected end of file during JSON parse.")
        // With no number below the range before them, too.
        XCTAssertEqual(refusal("[1e999, x]"), "Number wound up as NaN around line 1, column 1.")
        XCTAssertEqual(refusal("[x, 1e999]"), "Invalid value around line 1, column 1.")
        XCTAssertEqual(refusal("[1e999, 1"), "Number wound up as NaN around line 1, column 1.")
    }

    func testOtherMistakesAreNamedWithTheirLineAndColumn() {
        XCTAssertEqual(refusal("{\"a\":1,\n\"b\" 2}"), "Invalid value around line 2, column 4.")
        XCTAssertEqual(refusal("{\n\"a\":NaN}"), "Invalid value around line 2, column 4.")
        XCTAssertEqual(refusal("{\n\"a\":-Infinity}"), "Invalid value around line 2, column 5.")
        XCTAssertEqual(refusal("[\n" + String(repeating: "[", count: 100_000)),
                       "Too many nested arrays or dictionaries around line 2, column 512.")
        XCTAssertEqual(refusal("<html>"), "Invalid value around line 1, column 0.")
        XCTAssertEqual(refusal("[01]"), "Number with leading zero around line 1, column 2.")
        // Columns are bytes from the line's start.
        XCTAssertEqual(refusal("{\"é\":1,\n\"é\" 2}"), "Invalid value around line 2, column 5.")
        // What Foundation says without a place is as it says it.
        XCTAssertEqual(refusal("7"), "JSON text did not start with array or object and option to allow fragments not set.")
        XCTAssertEqual(refusal("{\"a\":1"), "Unexpected end of file during JSON parse.")
    }

    func testANumberWhereNoValueMayStandIsStillAMistake() {
        XCTAssertNotNil(refusal(#"[-1e999, {-1e999: 2}]"#))
        XCTAssertNotNil(refusal(#"{"a":1, -1e999: 2}"#))
        XCTAssertNotNil(refusal(#"[-1e999 -1e999]"#))
    }

    func testTheOptionsAreFoundations() throws {
        XCTAssertEqual(number(try read("-1e999", .fragmentsAllowed)), -.infinity)
        XCTAssertEqual(refusal("1e999", .fragmentsAllowed), "Number wound up as NaN around line 1, column 0.")
        // Foundation's mutable dictionary gives what it holds as Swift's own containers.
        let mutable = try XCTUnwrap(read(#"{"a":[-1e999, "b"], "c":-1e999}"#, [.mutableContainers]) as? NSMutableDictionary)
        let items = try XCTUnwrap(mutable["a"] as? [Any])
        XCTAssertEqual(number(items[0]), -.infinity)
        XCTAssertEqual(items[1] as? String, "b")
        XCTAssertEqual(number(mutable["c"]), -.infinity)
        mutable.setObject(3, forKey: "d" as NSString)
        XCTAssertEqual(mutable.count, 3)
        let list = try XCTUnwrap(read("[-1e999]", [.mutableContainers]) as? NSMutableArray)
        XCTAssertEqual(number(list[0]), -.infinity)
    }

    func testEverythingElseIsReadAsFoundationReadsIt() throws {
        for json in ["{}", "[]", #"{"a":[1e308,-1e308,-1.7e308,1e-999,-0.0,12345678901234567890123,true,null,"\u0000"]}"#,
                     String(repeating: "[", count: 512) + String(repeating: "]", count: 512), #"{"a":{"b":[1,2.5,"c"]}}"#] {
            let ours = try read(json) as? NSObject
            let foundations = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSObject
            XCTAssertNotNil(ours)
            XCTAssertEqual(ours, foundations, json.prefix(40).description)
        }
        // Text that is not UTF-8 is Foundation's to read and to refuse.
        let wide = try XCTUnwrap(#"{"a":-1e999}"#.data(using: .utf16))
        XCTAssertThrowsError(try JSONSerialization._wsuJSONObject(with: wide)) {
            XCTAssertEqual(($0 as NSError).userInfo[NSDebugDescriptionErrorKey] as? String, "Number -1e999 is not representable in Swift.")
        }
        XCTAssertEqual(number((try JSONSerialization._wsuJSONObject(with: XCTUnwrap(#"{"a":7}"#.data(using: .utf16))) as? [String: Any])?["a"]), 7)
    }
}
