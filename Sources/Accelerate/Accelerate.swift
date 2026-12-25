// WSUAccelerate: stands in for Apple's Accelerate.
//
// Of the framework, vImage's histogram of an 8-bit plane and the types it is
// called with. The names and types are C's, as Swift imports them: the
// constants of vImage's anonymous enumerations are `Int`.

/// A count of pixels, or of the pixels of one value.
public typealias vImagePixelCount = UInt
/// What a vImage function returns: `kvImageNoError`, or a negative error.
public typealias vImage_Error = Int
/// Options of a vImage function, as bits.
public typealias vImage_Flags = UInt32

/// An image's pixels in memory: `height` rows of `width` pixels, each row
/// starting `rowBytes` bytes after the one before, which may be more than
/// the row's pixels take. The buffer does not own the memory.
public struct vImage_Buffer {
    public var data: UnsafeMutableRawPointer!
    public var height: vImagePixelCount
    public var width: vImagePixelCount
    public var rowBytes: Int

    public init() {
        data = nil
        height = 0
        width = 0
        rowBytes = 0
    }

    public init(data: UnsafeMutableRawPointer!, height: vImagePixelCount, width: vImagePixelCount, rowBytes: Int) {
        self.data = data
        self.height = height
        self.width = width
        self.rowBytes = rowBytes
    }
}

/// No options.
public var kvImageNoFlags: Int { 0 }

/// The function did what it was asked.
public var kvImageNoError: Int { 0 }
/// A pointer the function needs is null.
public var kvImageNullPointerArgument: Int { -21772 }
/// A flag is set that the function does not know.
public var kvImageUnknownFlagsBit: Int { -21775 }

/// The flags the histogram takes besides none: not to split the work among
/// threads, and to print diagnostics. Neither changes the result.
private let histogramFlags: vImage_Flags = 16 | 256

/// Counts the pixels of each value in an 8-bit plane: on return
/// `histogram[v]`, of its 256 elements, is the number of pixels whose value
/// is `v`. Rows are read `rowBytes` apart, and only `width` bytes of each.
///
/// Returns `kvImageNullPointerArgument` when the buffer has pixels and no
/// memory, and `kvImageUnknownFlagsBit` for a flag it does not take; the
/// histogram is then left as it was. A buffer with no pixels counts nothing.
///
/// The result may go unused, as any C function's may.
@discardableResult
public func vImageHistogramCalculation_Planar8(_ src: UnsafePointer<vImage_Buffer>,
                                               _ histogram: UnsafeMutablePointer<vImagePixelCount>,
                                               _ flags: vImage_Flags) -> vImage_Error {
    let buffer = src.pointee
    guard flags & ~histogramFlags == 0 else { return kvImageUnknownFlagsBit }
    let width = Int(buffer.width), height = Int(buffer.height)
    guard width == 0 || height == 0 || buffer.data != nil else { return kvImageNullPointerArgument }
    // Four tables, so that neighbouring pixels of one value do not wait for each other's count.
    return withUnsafeTemporaryAllocation(of: vImagePixelCount.self, capacity: 4 * 256) { counts in
        counts.initialize(repeating: 0)
        let first = counts.baseAddress!, second = first + 256, third = first + 512, fourth = first + 768
        if width > 0, height > 0, let data = buffer.data {
            for row in 0..<height {
                let pixels = (data + row * buffer.rowBytes).assumingMemoryBound(to: UInt8.self)
                var column = 0
                while column + 4 <= width {
                    first[Int(pixels[column])] &+= 1
                    second[Int(pixels[column + 1])] &+= 1
                    third[Int(pixels[column + 2])] &+= 1
                    fourth[Int(pixels[column + 3])] &+= 1
                    column += 4
                }
                while column < width {
                    first[Int(pixels[column])] &+= 1
                    column += 1
                }
            }
        }
        for value in 0..<256 { histogram[value] = first[value] &+ second[value] &+ third[value] &+ fourth[value] }
        return kvImageNoError
    }
}
