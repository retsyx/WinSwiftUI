@testable import FoundationCompat
import XCTest

/// Numbers in the JSON an app writes, as Apple's `JSONSerialization` writes
/// them: Docs/mac-file-semantics.md, "Numbers in JSON". The expected texts
/// are `%.17g`, which is what Apple's uses (swift-corelibs-foundation issue
/// 3727), and the published outputs it cites.
final class JSONNumberTests: XCTestCase {
    private func written(_ object: Any, _ options: JSONSerialization.WritingOptions = []) throws -> String {
        String(decoding: try JSONSerialization._wsuData(withJSONObject: object, options: options), as: UTF8.self)
    }

    func testADoubleHasSeventeenSignificantDigits() throws {
        let cases: [(Double, String)] = [
            (0.1, "0.10000000000000001"), (4.18, "4.1799999999999997"), (2.0 / 3.0, "0.66666666666666663"),
            (1.0, "1"), (0.0, "0"), (-0.0, "-0"), (100.0, "100"), (-12.5, "-12.5"), (123.456, "123.456"),
            (1e16, "10000000000000000"), (1e17, "1e+17"), (1.5e300, "1.5000000000000001e+300"),
            (0.0001, "0.0001"), (0.00001, "1.0000000000000001e-05"), (1e-7, "9.9999999999999995e-08"),
            (5e-324, "4.9406564584124654e-324"), (.greatestFiniteMagnitude, "1.7976931348623157e+308"),
            (7.7087009966199993, "7.7087009966199993"), (7.7087009966200002, "7.7087009966200002"),
        ]
        for (value, text) in cases {
            XCTAssertEqual(try written([value]), "[\(text)]", "\(value)")
            XCTAssertEqual(try written(NSNumber(value: value), .fragmentsAllowed), text, "\(value) in an NSNumber")
        }
    }

    /// A `Float` is written by its value as a double, as Apple's
    /// `[number doubleValue]` does: 7.6 is `7.5999999046325684` on a Mac
    /// (Apple's developer forums, thread 110414).
    func testAFloatAndACGFloatAreWrittenAsDoubles() throws {
        XCTAssertEqual(try written([Float(7.6)]), "[7.5999999046325684]")
        XCTAssertEqual(try written([NSNumber(value: Float(7.6))]), "[7.5999999046325684]")
        XCTAssertEqual(try written([Float(1)]), "[1]")
        // Windows Foundation refuses a CGFloat; a Mac writes it.
        XCTAssertEqual(try written([CGFloat(0.1)]), "[0.10000000000000001]")
    }

    func testIntegersBooleansAndDecimalsAreAsTheyWere() throws {
        let object: [Any] = [1, -5, true, false, Int.max, UInt64.max, Int8(-5), NSNumber(value: 3), NSNumber(value: true),
                             Decimal(string: "7.6")!, NSDecimalNumber(string: "0.1"), "0.1", NSNull()]
        XCTAssertEqual(try written(object), #"[1,-5,true,false,9223372036854775807,18446744073709551615,-5,3,true,7.6,0.1,"0.1",null]"#)
        XCTAssertEqual(try written(object), String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    func testEverythingElseIsFoundationsOwn() throws {
        let object: [String: Any] = [
            "b": [1.5, ["c": 0.1, "d": "x"] as [String: Any]] as [Any], "a": 0.1, "e": "\u{F8FF}wsu-number-1", "f": [] as [Any],
        ]
        XCTAssertEqual(
            try written(object, [.sortedKeys]),
            #"{"a":0.10000000000000001,"b":[1.5,{"c":0.10000000000000001,"d":"x"}],"e":"\#u{F8FF}wsu-number-1","f":[]}"#)
        // Pretty printed, the numbers alone differ from Foundation's text.
        let pretty = try written(object, [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        let foundations = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
        XCTAssertTrue(pretty.contains(#""a" : 0.10000000000000001"#), pretty)
        XCTAssertEqual(pretty.replacingOccurrences(of: "0.10000000000000001", with: "0.1"), foundations)
        // Foundation's own containers.
        let bridged = NSDictionary(dictionary: ["x": NSArray(array: [0.1, 2])])
        XCTAssertEqual(try written(bridged), #"{"x":[0.10000000000000001,2]}"#)
        // An object without a floating-point number is Foundation's, untouched.
        XCTAssertEqual(try written(["k": [1, "v"]] as [String: Any]), #"{"k":[1,"v"]}"#)
    }

    /// Apple's refuses a number that is not finite (with an exception);
    /// Windows Foundation throws, and so does this.
    func testANumberThatIsNotFiniteIsRefused() {
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try written(["a": [value]] as [String: Any])) { error in
                XCTAssertEqual((error as NSError).code, 3840)
            }
        }
        XCTAssertThrowsError(try written([Float.nan]))
    }
}
