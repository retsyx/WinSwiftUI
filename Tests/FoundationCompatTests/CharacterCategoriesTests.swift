@testable import FoundationCompat
import Foundation
import XCTest

/// The control characters as Apple defines the set: Unicode's general
/// categories Cc and Cf (CharacterCategories.swift).
final class CharacterCategoriesTests: XCTestCase {
    func testTheSetIsTheControlAndFormatCharactersAndNoOthers() {
        var wrong: [UInt32] = []
        for value in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let category = scalar.properties.generalCategory
            if _wsuControlCharacters.contains(scalar) != (category == .control || category == .format) { wrong.append(value) }
        }
        XCTAssertEqual(wrong, [], "\(wrong.prefix(20).map { String($0, radix: 16) })")
    }

    func testWhatItHoldsAndWhatFoundationsHoldsBesides() {
        // Controls, the soft hyphen, direction marks and isolates, joiners,
        // the byte order mark, and the tags of flags.
        for value: UInt32 in [0x00, 0x1F, 0x7F, 0x9F, 0xAD, 0x061C, 0x200B, 0x200D, 0x200E, 0x2066, 0x2069, 0xFEFF, 0x110BD, 0x13430,
                              0x1D173, 0xE0001, 0xE0020, 0xE007F] {
            XCTAssertTrue(_wsuControlCharacters.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }
        // Spaces and line and paragraph separators are of other categories.
        for value: UInt32 in [0x20, 0xA0, 0x2028, 0x2029, 0x41, 0x0600 + 0x20] {
            XCTAssertFalse(_wsuControlCharacters.contains(Unicode.Scalar(value)!), String(value, radix: 16))
        }
        // Variation selectors and unassigned code points of plane 14, which
        // Windows Foundation's set holds.
        for value: UInt32 in [0xE0101, 0xE0120, 0xE017F, 0xE0201, 0xE0220, 0xEFF7F] {
            let scalar = Unicode.Scalar(value)!
            XCTAssertFalse(_wsuControlCharacters.contains(scalar), String(value, radix: 16))
            XCTAssertTrue(CharacterSet.controlCharacters.contains(scalar), "Foundation's no longer holds \(String(value, radix: 16)): is the pin still needed?")
        }
    }
}
