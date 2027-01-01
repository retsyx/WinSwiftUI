@testable import FoundationCompat
import Foundation
import XCTest

/// `CharacterSet`'s operations between two sets, for characters of every
/// plane (CharacterSetAlgebra.swift).
final class CharacterSetAlgebraTests: XCTestCase {
    /// What a set holds, plane by plane, as its bitmap says: 8192 bytes for
    /// each of the 17 planes, 64 characters to a word.
    private func planes(_ set: CharacterSet) -> [[UInt64]] {
        let bytes = set.bitmapRepresentation
        var planes = [[UInt64]](repeating: [UInt64](repeating: 0, count: 1024), count: 17)
        func words(at start: Int) -> [UInt64] {
            bytes.withUnsafeBytes { buffer in (0..<1024).map { buffer.loadUnaligned(fromByteOffset: start + $0 * 8, as: UInt64.self) } }
        }
        guard bytes.count >= 8192 else { return planes }
        planes[0] = words(at: 0)
        var index = 8192
        while index + 8192 < bytes.count {
            planes[Int(bytes[bytes.startIndex + index])] = words(at: index + 1)
            index += 8193
        }
        return planes
    }

    private func combined(_ a: [[UInt64]], _ b: [[UInt64]], _ rule: (UInt64, UInt64) -> UInt64) -> [[UInt64]] {
        zip(a, b).map { first, second in zip(first, second).map { rule($0, $1) } }
    }

    private func scalars(_ values: ClosedRange<UInt32>) -> ClosedRange<Unicode.Scalar> {
        Unicode.Scalar(values.lowerBound)!...Unicode.Scalar(values.upperBound)!
    }

    private var samples: [(name: String, set: CharacterSet)] {
        var mixed = CharacterSet(charactersIn: scalars(0x10...0x40))
        mixed.insert(charactersIn: scalars(0x1D170...0x1D175))
        mixed.insert(charactersIn: scalars(0xE0001...0xE0030))
        return [
            ("a string", CharacterSet(charactersIn: "abc\u{200C}\u{061C}")),
            ("a range", CharacterSet(charactersIn: scalars(0x2000...0x2FFF))),
            ("a range of plane 1", CharacterSet(charactersIn: scalars(0x1D173...0x1D17A))),
            ("a string of plane 1", CharacterSet(charactersIn: "\u{1D173}\u{1F600}")),
            ("a range of plane 14", CharacterSet(charactersIn: scalars(0xE0020...0xE007F))),
            ("ranges of three planes", mixed),
            ("a range across planes", CharacterSet(charactersIn: scalars(0xFFF0...0x1000F))),
            ("newlines", .newlines),
            ("whitespaces", .whitespaces),
            ("alphanumerics", .alphanumerics),
            ("an inverted string", CharacterSet(charactersIn: "abc").inverted),
            ("an inverted range of plane 14", CharacterSet(charactersIn: scalars(0xE0020...0xE007F)).inverted),
            ("the empty set", CharacterSet()),
        ]
    }

    func testEveryOperationIsRightInEveryPlane() {
        let samples = samples
        let held = samples.map { planes($0.set) }
        for (i, a) in samples.enumerated() {
            for (j, b) in samples.enumerated() {
                let pair = "\(a.name) and \(b.name)"
                XCTAssertEqual(planes(a.set._wsuUnion(b.set)), combined(held[i], held[j]) { $0 | $1 }, "union of \(pair)")
                XCTAssertEqual(planes(a.set._wsuIntersection(b.set)), combined(held[i], held[j]) { $0 & $1 }, "intersection of \(pair)")
                XCTAssertEqual(planes(a.set._wsuSubtracting(b.set)), combined(held[i], held[j]) { $0 & ~$1 }, "subtracting, \(pair)")
                XCTAssertEqual(planes(a.set._wsuSymmetricDifference(b.set)), combined(held[i], held[j]) { $0 ^ $1 },
                               "symmetric difference of \(pair)")
                let subset = !zip(held[i], held[j]).contains { first, second in zip(first, second).contains { $0 & ~$1 != 0 } }
                let disjoint = !zip(held[i], held[j]).contains { first, second in zip(first, second).contains { $0 & $1 != 0 } }
                XCTAssertEqual(a.set._wsuIsSubset(of: b.set), subset, "subset, \(pair)")
                XCTAssertEqual(a.set._wsuIsDisjoint(with: b.set), disjoint, "disjoint, \(pair)")
                XCTAssertEqual(a.set._wsuIsStrictSubset(of: b.set), subset && held[i] != held[j], "strict subset, \(pair)")
            }
        }
    }

    /// The result's own `contains`, for every scalar, where Windows
    /// Foundation's result is wrong.
    func testTheCharactersOfANameAreRightForEveryScalar() {
        // Cc, Cf, Zl and Zp less the joiners, the direction marks and the tags of flags: what LAD's names may not hold.
        let needed = CharacterSet(charactersIn: "\u{200C}\u{200D}\u{200E}\u{200F}\u{061C}")._wsuUnion(CharacterSet(charactersIn: scalars(0xE0020...0xE007F)))
        let refused = _wsuControlCharacters._wsuUnion(.newlines)._wsuSubtracting(needed)
        var wrong: [UInt32] = []
        for value in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let category = scalar.properties.generalCategory
            let expected = ([.control, .format, .lineSeparator, .paragraphSeparator].contains(category) && !needed.contains(scalar))
            if refused.contains(scalar) != expected { wrong.append(value) }
        }
        XCTAssertEqual(wrong, [], "\(wrong.prefix(20).map { String($0, radix: 16) })")
        XCTAssertTrue(refused.contains(Unicode.Scalar(0x1D173)!))
        XCTAssertTrue(refused.contains(Unicode.Scalar(0xE0001)!))
        XCTAssertFalse(refused.contains(Unicode.Scalar(0xE0020)!))
    }

    func testWhatFoundationGetsWrong() {
        let musical = CharacterSet(charactersIn: scalars(0x1D173...0x1D17A)), tags = CharacterSet(charactersIn: scalars(0xE0020...0xE007F))
        let mark = Unicode.Scalar(0x1D173)!
        XCTAssertTrue(musical._wsuSubtracting(tags).contains(mark))
        XCTAssertEqual(musical._wsuSubtracting(tags), musical)
        XCTAssertFalse(musical.subtracting(tags).contains(mark), "Foundation's subtracting is right here now: is the pin still needed?")
        let letters = CharacterSet(charactersIn: "abc")
        XCTAssertTrue(letters._wsuUnion(musical).contains(mark))
        XCTAssertTrue(letters._wsuUnion(musical).contains("a"))
        XCTAssertFalse(letters.union(musical).contains(mark), "Foundation's union is right here now: is the pin still needed?")
        XCTAssertTrue(musical._wsuIsSubset(of: tags.inverted))
        XCTAssertFalse(musical.isSubset(of: tags.inverted), "Foundation's isSubset(of:) is right here now: is the pin still needed?")
    }

    /// A result that is remembered is the result, and sets that differ are
    /// different questions.
    func testAnOperationAskedAgainGivesTheSameSet() {
        let digits = CharacterSet.decimalDigits
        let first = digits._wsuUnion(CharacterSet(charactersIn: "-_"))
        let again = digits._wsuUnion(CharacterSet(charactersIn: "-_"))
        XCTAssertEqual(first, again)
        XCTAssertTrue(again.contains("-"))
        XCTAssertTrue(again.contains(Unicode.Scalar(0x1D7CE)!))     // a mathematical digit, in plane 1
        let other = digits._wsuUnion(CharacterSet(charactersIn: "+"))
        XCTAssertFalse(other.contains("-"))
        XCTAssertTrue(other.contains("+"))
        XCTAssertFalse(digits._wsuSubtracting(CharacterSet(charactersIn: "-_")).contains("-"))
        XCTAssertFalse(digits._wsuIntersection(CharacterSet(charactersIn: "5")).contains(Unicode.Scalar(0x1D7CE)!))
        XCTAssertTrue(digits._wsuIntersection(CharacterSet(charactersIn: "5")).contains("5"))
        // More questions than are remembered.
        for value: UInt32 in 0x1F600...0x1F690 {
            let scalar = Unicode.Scalar(value)!
            let set = digits._wsuUnion(CharacterSet(charactersIn: scalar...scalar))
            XCTAssertTrue(set.contains(scalar) && set.contains("7") && !set.contains("a"), String(value, radix: 16))
        }
        XCTAssertEqual(digits._wsuUnion(CharacterSet(charactersIn: "-_")), first)
    }
}
