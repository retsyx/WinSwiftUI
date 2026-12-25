import WSUAccelerate
import XCTest

/// vImage's histogram of an 8-bit plane.
final class HistogramTests: XCTestCase {
    func testCountsThePixelsOfEachValue() {
        var bytes: [UInt8] = [0, 0, 7, 255, 7, 7, 200, 0, 9]
        var counts = [vImagePixelCount](repeating: 99, count: 256)
        let error = bytes.withUnsafeMutableBytes { memory -> vImage_Error in
            var buffer = vImage_Buffer(data: memory.baseAddress, height: 3, width: 3, rowBytes: 3)
            return vImageHistogramCalculation_Planar8(&buffer, &counts, vImage_Flags(kvImageNoFlags))
        }
        XCTAssertEqual(error, kvImageNoError)
        XCTAssertEqual(counts[0], 3)
        XCTAssertEqual(counts[7], 3)
        XCTAssertEqual(counts[9], 1)
        XCTAssertEqual(counts[200], 1)
        XCTAssertEqual(counts[255], 1)
        XCTAssertEqual(counts.reduce(0, +), 9, "Every other value has none: what the histogram held before is gone.")
    }

    /// A row may take more bytes than its pixels: the rest is not counted.
    func testReadsRowsTheirRowBytesApart() {
        let width = 5, height = 4, rowBytes = 8
        var bytes = [UInt8](repeating: 99, count: rowBytes * height)
        for row in 0..<height { for column in 0..<width { bytes[row * rowBytes + column] = UInt8(row) } }
        var counts = [vImagePixelCount](repeating: 0, count: 256)
        let error = bytes.withUnsafeMutableBytes { memory -> vImage_Error in
            var buffer = vImage_Buffer(data: memory.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                       rowBytes: rowBytes)
            return vImageHistogramCalculation_Planar8(&buffer, &counts, vImage_Flags(kvImageNoFlags))
        }
        XCTAssertEqual(error, kvImageNoError)
        XCTAssertEqual(Array(counts[0..<4]), [5, 5, 5, 5])
        XCTAssertEqual(counts[99], 0, "The bytes between the rows are no pixels.")
    }

    func testCountsALargePlaneOfEveryWidth() {
        // Widths around the four at a time the counting takes.
        for width in [1, 2, 3, 4, 5, 7, 8, 1023] {
            let height = 3
            var bytes = (0..<(width * height)).map { UInt8(truncatingIfNeeded: $0 &* 31) }
            var expected = [vImagePixelCount](repeating: 0, count: 256)
            for byte in bytes { expected[Int(byte)] += 1 }
            var counts = [vImagePixelCount](repeating: 0, count: 256)
            let error = bytes.withUnsafeMutableBytes { memory -> vImage_Error in
                var buffer = vImage_Buffer(data: memory.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                           rowBytes: width)
                return vImageHistogramCalculation_Planar8(&buffer, &counts, vImage_Flags(kvImageNoFlags))
            }
            XCTAssertEqual(error, kvImageNoError)
            XCTAssertEqual(counts, expected, "width \(width)")
        }
    }

    func testABufferWithoutPixelsCountsNothing() {
        var counts = [vImagePixelCount](repeating: 5, count: 256)
        var empty = vImage_Buffer()
        XCTAssertEqual(vImageHistogramCalculation_Planar8(&empty, &counts, vImage_Flags(kvImageNoFlags)), kvImageNoError)
        XCTAssertEqual(counts.reduce(0, +), 0)
        var bytes: [UInt8] = [3, 3, 3, 3]
        let error = bytes.withUnsafeMutableBytes { memory -> vImage_Error in
            var flat = vImage_Buffer(data: memory.baseAddress, height: 0, width: 4, rowBytes: 4)
            return vImageHistogramCalculation_Planar8(&flat, &counts, vImage_Flags(kvImageNoFlags))
        }
        XCTAssertEqual(error, kvImageNoError)
        XCTAssertEqual(counts.reduce(0, +), 0)
    }

    func testPixelsWithoutMemoryAreANullPointer() {
        var counts = [vImagePixelCount](repeating: 5, count: 256)
        var buffer = vImage_Buffer(data: nil, height: 2, width: 2, rowBytes: 2)
        XCTAssertEqual(vImageHistogramCalculation_Planar8(&buffer, &counts, vImage_Flags(kvImageNoFlags)), kvImageNullPointerArgument)
        XCTAssertEqual(counts[0], 5, "The histogram is left as it was.")
    }

    func testAFlagTheFunctionDoesNotKnowIsRefused() {
        var bytes: [UInt8] = [3]
        var counts = [vImagePixelCount](repeating: 5, count: 256)
        bytes.withUnsafeMutableBytes { memory in
            var buffer = vImage_Buffer(data: memory.baseAddress, height: 1, width: 1, rowBytes: 1)
            XCTAssertEqual(vImageHistogramCalculation_Planar8(&buffer, &counts, 1 << 30), kvImageUnknownFlagsBit)
            XCTAssertEqual(counts[3], 5)
            // kvImageDoNotTile, which the function takes: the caller does its own threading.
            XCTAssertEqual(vImageHistogramCalculation_Planar8(&buffer, &counts, 16), kvImageNoError)
            XCTAssertEqual(counts[3], 1)
        }
    }

    /// As an app calls it: the result of a C function may go unused.
    func testTheResultMayGoUnused() {
        var bytes: [UInt8] = [1, 1, 2]
        var counts = [vImagePixelCount](repeating: 0, count: 256)
        bytes.withUnsafeMutableBytes { memory in
            var pixels = vImage_Buffer(data: memory.baseAddress, height: 1, width: 3, rowBytes: 3)
            vImageHistogramCalculation_Planar8(&pixels, &counts, vImage_Flags(kvImageNoFlags))
        }
        XCTAssertEqual(Array(counts[0..<3]), [0, 2, 1])
    }

    func testTheTypesAreCs() {
        XCTAssertEqual(MemoryLayout<vImagePixelCount>.size, MemoryLayout<UInt>.size)
        XCTAssertEqual(MemoryLayout<vImage_Flags>.size, 4)
        XCTAssertEqual(vImage_Flags(kvImageNoFlags), 0)
        let error: vImage_Error = kvImageNoError
        XCTAssertEqual(error, 0)
        XCTAssertEqual(kvImageNullPointerArgument, -21772)
        XCTAssertEqual(kvImageUnknownFlagsBit, -21775)
    }
}
