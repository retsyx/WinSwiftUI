@testable import WSUAppKit
import XCTest

/// The fonts of text under the user's control.
final class UserFontTests: XCTestCase {
    func testUserFontsAreTheSystemFontsAtTheMacsDefaultSizes() throws {
        XCTAssertEqual(try XCTUnwrap(NSFont.userFont(ofSize: 0)), NSFont.systemFont(ofSize: 12))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFont(ofSize: 14)), NSFont.systemFont(ofSize: 14))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFixedPitchFont(ofSize: 0)), NSFont.monospacedSystemFont(ofSize: 11, weight: .regular))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFixedPitchFont(ofSize: 13)), NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
    }
}
