import Foundation
import XCTest

/// `CGRect.contains(_:)` compares edges, as Core Graphics does
/// (Overlay/Standard/GeometryPins.swift).
final class GeometryPinsTests: XCTestCase {
    func testARectangleWellInsideIsHeldFarFromTheOrigin() {
        // A line of text thousands of points down, and its highlight: the
        // union of the two is not exactly the line, though every edge is in.
        let line = CGRect(x: 22.640625, y: 5819.999999999981, width: 39.181640625, height: 14.4).insetBy(dx: -1, dy: -1)
        let highlight = CGRect(x: 22.640625, y: 5819.999999999981 + 10.8 - 10.8, width: 39.181640625,
                               height: 10.8 + 3.5999999999999996)
        XCTAssertNotEqual(line.union(highlight), line, "the case Windows Foundation gets wrong")
        XCTAssertTrue(line.contains(highlight))
    }

    func testEdgesAndSpecialRectangles() {
        let outer = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertTrue(outer.contains(outer), "a rectangle holds itself")
        XCTAssertTrue(outer.contains(CGRect(x: 10, y: 10, width: -4, height: -4)), "compared standardized")
        XCTAssertFalse(outer.contains(CGRect(x: 5, y: 5, width: 6, height: 1)))
        XCTAssertTrue(outer.contains(CGRect(x: 3, y: 3, width: 0, height: 0)), "an empty rectangle inside")
        XCTAssertFalse(outer.contains(.null))
        XCTAssertFalse(CGRect.null.contains(outer))
    }
}
