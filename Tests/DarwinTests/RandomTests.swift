import WSUDarwin
import XCTest

final class RandomTests: XCTestCase {
    func testABufferIsFilledToItsEndAndNoFurther() {
        for count in [0, 1, 7, 8, 9, 64, 1_000] {
            var bytes = [UInt8](repeating: 0xA5, count: count + 1)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
            XCTAssertEqual(bytes[count], 0xA5, "byte \(count), past the end, is untouched")
            if count >= 64 {
                // 64 random bytes all equal to the fill byte: about 1 in 2^512.
                XCTAssertTrue(bytes.prefix(count).contains { $0 != 0xA5 }, "\(count) bytes changed")
            }
        }
        arc4random_buf(nil, 0)
    }

    func testUniformNumbersStayBelowTheBound() {
        XCTAssertEqual(arc4random_uniform(0), 0)
        XCTAssertEqual(arc4random_uniform(1), 0)
        var seen = Set<UInt32>()
        for _ in 0..<1_000 {
            let value = arc4random_uniform(6)
            XCTAssertLessThan(value, 6)
            seen.insert(value)
        }
        XCTAssertEqual(seen.count, 6, "every value below the bound comes up in 1000 draws")
    }

    func testNumbersVary() {
        let values = Set((0..<16).map { _ in arc4random() })
        XCTAssertGreaterThan(values.count, 1)
    }
}
