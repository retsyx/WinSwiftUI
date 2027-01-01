import Foundation
@testable import WSUAppKit
import WSUObjectiveC
import XCTest

/// AppKit's objects as the values of an attributed string's attributes.
/// Core Foundation compares the values of neighbouring runs with `CFEqual`,
/// which stops the process for two objects it reads as "not a type"
/// (`_wsuCFTypeInfo`).
final class AttributeValueTests: XCTestCase {
    /// Plain text, then two runs with `first` and `second` under `key`: the
    /// third append compares the two values.
    private func appendingThree(_ key: NSAttributedString.Key, _ first: Any, _ second: Any) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "")
        text.append(NSAttributedString(string: "plain "))
        text.append(NSAttributedString(string: "one", attributes: [key: first]))
        text.append(NSAttributedString(string: "two", attributes: [key: second]))
        return text
    }

    private func run(at location: Int, in text: NSAttributedString) -> NSRange {
        var range = NSRange()
        _ = text.attributes(at: location, effectiveRange: &range)
        return range
    }

    func testNeighbouringRunsWithDifferentFontsAndColoursStayApart() {
        let fonts = appendingThree(.font, NSFont.boldSystemFont(ofSize: 13), NSFont.systemFont(ofSize: 11))
        XCTAssertEqual(fonts.length, 12)
        XCTAssertEqual(run(at: 6, in: fonts), NSRange(location: 6, length: 3))
        let colours = appendingThree(.foregroundColor, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                                     NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        XCTAssertEqual(run(at: 6, in: colours), NSRange(location: 6, length: 3))
    }

    /// Equal values in different objects merge their runs: the comparison
    /// reaches the classes' own `isEqual`.
    func testNeighbouringRunsWithEqualFontsAndColoursMerge() {
        let fonts = appendingThree(.font, NSFont.systemFont(ofSize: 12), NSFont.systemFont(ofSize: 12))
        XCTAssertEqual(run(at: 6, in: fonts), NSRange(location: 6, length: 6))
        let colours = appendingThree(.foregroundColor, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                                     NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(run(at: 6, in: colours), NSRange(location: 6, length: 6))
    }

    /// An app's own class, as the lowering leaves it: without the word, a
    /// first property that reads as no type stops the process here.
    private final class Origin: NSObject { private let __objcTypeInformation: UInt64 = _objcTypeInformation
        let first: Int
        init(_ first: Int) { self.first = first }
        override func isEqual(_ object: Any?) -> Bool { (object as? Origin)?.first == first }
        override var hash: Int { first }
    }

    /// The same class as it is written: what its first property holds is
    /// what Core Foundation reads, here no type.
    private final class Plain: NSObject { let first = 0 }

    func testAnAppsOwnObjectsAreCompared() {
        let key = NSAttributedString.Key("origin")
        XCTAssertEqual(run(at: 6, in: appendingThree(key, Origin(0), Origin(1 << 20))), NSRange(location: 6, length: 3))
        XCTAssertEqual(run(at: 6, in: appendingThree(key, Origin(0), Origin(0))), NSRange(location: 6, length: 6))
    }

    func testNeighbouringRunsWithDifferentCursorsStayApart() {
        onMainActor {
            let cursors = appendingThree(.cursor, NSCursor.arrow, NSCursor.iBeam)
            XCTAssertEqual(run(at: 6, in: cursors), NSRange(location: 6, length: 3))
        }
    }

    /// The word is where Core Foundation reads an object's type, and names
    /// `CFType`.
    func testTheTypeWordIsWhereCoreFoundationReadsIt() {
        func type(of object: AnyObject) -> UInt64 {
            Unmanaged.passUnretained(object).toOpaque().load(fromByteOffset: 16, as: UInt64.self) >> 8 & 0x3FF
        }
        XCTAssertEqual(type(of: Plain()), 0)
        XCTAssertEqual(type(of: Origin(0)), 1)
        XCTAssertEqual(type(of: NSFont.systemFont(ofSize: 12)), 1)
        XCTAssertEqual(type(of: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)), 1)
        onMainActor {
            XCTAssertEqual(type(of: NSCursor.arrow), 1)
        }
    }
}
