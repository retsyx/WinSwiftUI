import Foundation
import WSUzlib
import XCTest

final class ZlibTests: XCTestCase {
    /// The calls LAD's `ProjectPackage` makes: `compress2` into a buffer sized
    /// by `compressBound`, then `uncompress2` back.
    func testCompressAndUncompressRoundTrip() throws {
        let original = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 / 7) })

        var capacity = compressBound(uLong(original.count))
        var compressed = Data(count: Int(capacity))
        let compressStatus = compressed.withUnsafeMutableBytes { destination in
            original.withUnsafeBytes { source in
                compress2(destination.bindMemory(to: Bytef.self).baseAddress!, &capacity,
                          source.bindMemory(to: Bytef.self).baseAddress!, uLong(original.count), Z_DEFAULT_COMPRESSION)
            }
        }
        XCTAssertEqual(compressStatus, Z_OK)
        compressed.count = Int(capacity)
        XCTAssertLessThan(compressed.count, original.count)

        var count = uLongf(original.count), sourceCount = uLong(compressed.count)
        var expanded = Data(count: original.count)
        let expandStatus = expanded.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                uncompress2(destination.bindMemory(to: Bytef.self).baseAddress!, &count,
                            source.bindMemory(to: Bytef.self).baseAddress!, &sourceCount)
            }
        }
        XCTAssertEqual(expandStatus, Z_OK)
        XCTAssertEqual(Int(count), original.count)
        XCTAssertEqual(Int(sourceCount), compressed.count)
        XCTAssertEqual(expanded, original)
    }

    func testCorruptInputIsRejected() {
        let garbage = Data(repeating: 0x5A, count: 64)
        var count = uLongf(1_024), sourceCount = uLong(garbage.count)
        var output = Data(count: 1_024)
        let status = output.withUnsafeMutableBytes { destination in
            garbage.withUnsafeBytes { source in
                uncompress2(destination.bindMemory(to: Bytef.self).baseAddress!, &count,
                            source.bindMemory(to: Bytef.self).baseAddress!, &sourceCount)
            }
        }
        XCTAssertEqual(status, Z_DATA_ERROR)
    }

    func testVersionIsTheVendoredOne() {
        XCTAssertEqual(String(cString: zlibVersion()), "1.3.1")
    }

    func testChecksum() {
        let bytes = Array("hello".utf8)
        XCTAssertEqual(crc32(0, bytes, uInt(bytes.count)), 0x3610_A686)
    }
}
